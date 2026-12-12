import Foundation
import AppKit

struct TurboState {
    var kextLoaded = false
    var autoBoot = true
    var autoWake = true
    var cpu = ""
}

@MainActor
final class TurboGuardService: ObservableObject {
    @Published var state = TurboState()
    @Published var lastMessage = ""
    @Published var busy = false

    private var nextID = 1
    private var timer: Timer?

    init() {
        ensureDirs()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit { timer?.invalidate() }

    private func ensureDirs() {
        try? FileManager.default.createDirectory(atPath: Constants.ipcDir, withIntermediateDirectories: true)
    }

    func refresh() {
        var s = TurboState()
        s.kextLoaded = Self.kextLoaded()
        s.cpu = Self.cpu()
        let cfg = Self.readConfig()
        s.autoBoot = cfg["AUTO_BOOT"] ?? true
        s.autoWake = cfg["AUTO_WAKE"] ?? true
        state = s
    }

    // 免 root：kmutil showloaded 普通用户可读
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
