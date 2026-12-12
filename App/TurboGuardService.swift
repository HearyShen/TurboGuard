import Foundation
import AppKit
import Darwin

struct TurboState {
    var kextLoaded = false
    var autoDisable = true
    var cpu = ""
}

@MainActor
final class TurboGuardService: ObservableObject {
    @Published var state = TurboState()
    @Published var lastMessage = ""
    @Published var busy = false

    private var nextID = 1
    private var stateSource: DispatchSourceFileSystemObject?
    private var stateFD: Int32 = -1

    init() {
        ensureDirs()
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

    // 事件驱动：daemon 每次重载 KEXT 后写 state 文件，这里收到写事件才刷新
    // 取代原来的 2 秒 Timer 轮询（那会每 2 秒跑一次 kmutil，实测约 40% 单核）
    private func watchStateFile() {
        // 文件不存在时先建空文件，否则 open 失败无法监听
        if !FileManager.default.fileExists(atPath: Constants.stateFile) {
            try? "".write(toFile: Constants.stateFile, atomically: true, encoding: .utf8)
        }
        stateFD = open(Constants.stateFile, O_EVTONLY)
        guard stateFD >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: stateFD,
            eventMask: [.write, .extend],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.refresh() }
        }
        src.resume()
        stateSource = src
    }

    func refresh() {
        var s = TurboState()
        // 状态来自 daemon 写出的 state 文件（它已用 kmutil 校验过 KEXT 是否生效）
        // 只有首次启动、state 还没内容时才用 kmutil 兜底一次
        if let kext = Self.readState() {
            s.kextLoaded = kext
        } else {
            s.kextLoaded = Self.kextLoaded()
        }
        s.cpu = Self.cpu()
        let cfg = Self.readConfig()
        if let auto = cfg["AUTO_DISABLE"] {
            s.autoDisable = auto
        } else if let boot = cfg["AUTO_BOOT"], let wake = cfg["AUTO_WAKE"] {
            s.autoDisable = (boot && wake)
        }
        state = s
    }

    // 读 daemon 写出的权威状态；文件为空或格式不对时返回 nil，让调用方兜底
    static func readState() -> Bool? {
        guard let text = try? String(contentsOfFile: Constants.stateFile, encoding: .utf8) else { return nil }
        let kv = parseKV(text)
        guard let val = kv["kext"] else { return nil }
        return val == "on"
    }

    // 仅首次兜底：免 root 的 kmutil showloaded，普通用户可读
    static func kextLoaded() -> Bool {
        let task = Process()
        task.launchPath = "/usr/bin/kmutil"
        task.arguments = ["showloaded"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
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
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func readConfig() -> [String: Bool] {
        var r: [String: Bool] = [:]
        guard let s = try? String(contentsOfFile: Constants.configFile, encoding: .utf8) else { return r }
        for line in s.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { r[String(kv[0])] = (String(kv[1]) == "1") }
        }
        return r
    }

    static func parseKV(_ s: String) -> [String: String] {
        var r: [String: String] = [:]
        for line in s.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { r[String(kv[0])] = String(kv[1]) }
        }
        return r
    }

    func send(_ cmd: String) async {
        busy = true
        defer { busy = false }
        let id = nextID
        nextID += 1
        let content = "id=\(id)\ncmd=\(cmd)\n"
        try? content.write(toFile: Constants.commandFile, atomically: true, encoding: .utf8)

        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let result = try? String(contentsOfFile: Constants.resultFile, encoding: .utf8) {
                let kv = Self.parseKV(result)
                if Int(kv["id"] ?? "") == id {
                    let ok = kv["ok"] == "true"
                    lastMessage = kv["message"] ?? (ok ? "已执行" : "执行失败")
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
