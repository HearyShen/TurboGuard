import Foundation
import AppKit
import Darwin

struct TurboState {
    var kextLoaded: Bool?
    var autoDisable = true
    var cpu = ""

    var indicator: (text: String, symbol: String) {
        guard let kextLoaded else { return ("睿频状态未知", "questionmark.circle") }
        return kextLoaded ? ("睿频已禁用", "bolt.slash.fill") : ("睿频开启", "bolt.fill")
    }
}

@MainActor
final class TurboGuardService: ObservableObject {
    @Published var state = TurboState()
    @Published var lastMessage = ""
    @Published var busy = false

    private var lastCommandID = 0
    private var stateSource: DispatchSourceFileSystemObject?
    private var stateFD: Int32 = -1

    init() {
        ensureDirs()
        state.cpu = Self.cpu()
        refresh()
        watchStateFile()
    }

    deinit {
        stateSource?.cancel()
        if stateFD >= 0 { close(stateFD) }
    }

    private func ensureDirs() {
        try? FileManager.default.createDirectory(atPath: Constants.ipcDir, withIntermediateDirectories: true)
    }

    // 事件驱动：daemon 每次重载 KEXT 后原地覆盖写 root 目录下的 state，这里收到写事件才刷新
    // 取代原来的 2 秒 Timer 轮询（那会每 2 秒跑一次 kmutil，实测约 40% 单核）
    private func watchStateFile() {
        stateFD = open(Constants.stateFile, O_EVTONLY)
        guard stateFD >= 0 else {
            // state 在 root 目录、由 daemon 创建；尚未创建（如 daemon 还没启动）时低频重试
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.watchStateFile()
            }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: stateFD,
            eventMask: [.write, .extend],
            queue: .main
        )
        let readSnapshot: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        // 初次读取和监听生效之间可能发生写入，尤其是等待 daemon 创建文件时。
        src.setRegistrationHandler(handler: readSnapshot)
        src.setEventHandler(handler: readSnapshot)
        src.resume()
        stateSource = src
    }

    func refresh() {
        var s = state
        s.kextLoaded = Self.readState()
        if let auto = Self.readConfig() {
            s.autoDisable = auto
        }
        state = s
    }

    // 文件尚未创建时才兜底，daemon 明确写出的 unknown 直接显示为未知。
    static func readState() -> Bool? {
        guard let text = try? String(contentsOfFile: Constants.stateFile, encoding: .utf8) else {
            return kextLoaded()
        }
        return TurboCore.kextLoaded(fromState: text)
    }

    // 优先读 root 配置，兼容旧版仍留在用户目录的 config
    static func readConfig() -> Bool? {
        if let s = try? String(contentsOfFile: Constants.configFile, encoding: .utf8),
           let auto = TurboCore.autoDisable(fromConfig: s) {
            return auto
        }
        if let s = try? String(contentsOfFile: Constants.legacyConfigFile, encoding: .utf8) {
            return TurboCore.autoDisable(fromConfig: s)
        }
        return nil
    }

    // 仅首次兜底：免 root 的 kmutil showloaded，普通用户可读
    static func kextLoaded() -> Bool? {
        let task = Process()
        task.launchPath = "/usr/bin/kmutil"
        task.arguments = ["showloaded"]
        let pipe = Pipe()
        task.standardOutput = pipe
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.contains(Constants.kextID)
    }

    static func cpu() -> String {
        let task = Process()
        task.launchPath = "/usr/sbin/sysctl"
        task.arguments = ["-n", "machdep.cpu.brand_string"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // 与 CLI 相同的 id 生成：毫秒时间戳 + pid 尾数，进程重启也不会与旧命令/旧回执撞号
    private func newCommandID() -> Int {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let id = ms * 1000 + Int(getpid() % 1000)
        lastCommandID = max(id, lastCommandID + 1)
        return lastCommandID
    }

    func send(_ cmd: String) async {
        busy = true
        lastMessage = ""   // 新操作开始时清掉上一次的错误提示
        defer { busy = false }
        let id = newCommandID()
        let content = "id=\(id)\ncmd=\(cmd)\n"
        let cmdPath = Constants.ipcDir + "/cmd-\(id)"
        let resultPath = Constants.rootIPC + "/result-\(id)"
        do {
            try content.write(toFile: cmdPath, atomically: true, encoding: .utf8)
        } catch {
            lastMessage = "写命令失败: \(error.localizedDescription)"
            return
        }
        defer { try? FileManager.default.removeItem(atPath: cmdPath) }

        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let result = try? String(contentsOfFile: resultPath, encoding: .utf8) {
                let r = TurboCore.parseResult(result)
                if r.id == id {
                    // 成功结果已由菜单头部状态（睿频已禁用/开启）与开关体现，不再重复文案；
                    // 只在失败时给出提示，避免出现「睿频已禁用」写两遍之类的冗余。
                    lastMessage = r.ok ? "" : r.message
                    refresh()
                    return
                }
            }
        }
        lastMessage = "超时：守护进程未响应，请确认已安装并运行"
        refresh()
    }

    func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: Constants.logFile))
    }
}
