import Foundation

// TurboGuard 核心纯逻辑：命令信箱的 KV 解析、config/state 的语义判断、版本比较。
// 无副作用、不碰文件系统；CLI / App / 单元测试共用同一份实现。

enum TurboCore {

    /// 解析 key=value 行，忽略无等号的行；同名 key 后者覆盖前者。
    static func parseKV(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            // 保留空值：omittingEmptySubsequences: false 让 "message=" 也能解析出空字符串
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                result[String(parts[0])] = String(parts[1])
            }
        }
        return result
    }

    /// 从 config 文本判断「自动禁用」是否开启。
    /// 优先新格式 AUTO_DISABLE；兼容旧格式 AUTO_BOOT + AUTO_WAKE（两者都为 1 才算开，
    /// 与 Daemon/turboguard-daemon.sh 的 read_config 语义一致）。
    /// 无法判断时返回 nil。
    static func autoDisable(fromConfig text: String) -> Bool? {
        let kv = parseKV(text)
        if let v = kv["AUTO_DISABLE"] { return v == "1" }
        guard kv["AUTO_BOOT"] != nil || kv["AUTO_WAKE"] != nil else { return nil }
        return (kv["AUTO_BOOT"] ?? "1") == "1" && (kv["AUTO_WAKE"] ?? "1") == "1"
    }

    static func containsExtension(_ identifier: String, in listing: String) -> Bool {
        listing.split { $0.isWhitespace || $0 == "(" }.contains { $0 == identifier }
    }

    // 毫秒和完整 PID 保持数字协议，避开仍有请求或回执的编号。
    static func commandID(milliseconds: Int, pid: Int32, after previous: Int = 0,
                          occupied: (Int) -> Bool) -> Int {
        var id = max(milliseconds * 1_000_000 + Int(pid), previous + 1)
        while occupied(id) { id += 1 }
        return id
    }

    /// 从 state 文本判断 KEXT 是否已加载（即睿频是否被禁用）。
    /// 查询失败或内容无效时返回 nil，只有明确的 off 才表示已卸载。
    static func kextLoaded(fromState text: String) -> Bool? {
        switch parseKV(text)["kext"] {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    /// status 回执中的扩展状态和菜单同步结果需要分别处理。
    static func statusReply(ok: Bool, message: String) -> (loaded: Bool?, warning: String?)? {
        let fields = message.split(separator: " ")
        guard let first = fields.first, ["kext=on", "kext=off", "kext=unknown"].contains(first) else {
            return nil
        }
        let loaded = kextLoaded(fromState: String(first))
        let detail = fields.dropFirst().drop(while: { $0.hasPrefix("auto=") }).joined(separator: " ")
        // 扩展查询失败本身也会返回 ok=false，仍然说明 daemon 可以应答。
        if ok || (loaded == nil && detail.isEmpty) { return (loaded, nil) }
        return (loaded, detail.isEmpty ? "服务报告状态同步失败" : detail)
    }

    /// 从 result 文本解析回信：编号、是否成功、消息。
    static func parseResult(_ text: String) -> (id: Int?, ok: Bool, message: String) {
        let kv = parseKV(text)
        let id = Int(kv["id"] ?? "")
        let ok = kv["ok"] == "true"
        let message = kv["message"] ?? (ok ? "已执行" : "执行失败")
        return (id, ok, message)
    }

    /// 构造写给 daemon 的命令内容（文件名为 cmd-<id>）。
    static func makeCommand(id: Int, cmd: String) -> String {
        "id=\(id)\ncmd=\(cmd)\n"
    }

    private static func parseVersion(_ text: String) -> (value: String, parts: [Int])? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        var parts: [Int] = []
        for part in value.split(separator: ".", omittingEmptySubsequences: false) {
            guard part.allSatisfy(\.isNumber), let number = Int(part) else { return nil }
            parts.append(number)
        }
        return (value, parts)
    }

    /// Release 资产和菜单确认的版本使用完整的三段版本号。
    static func releaseVersion(_ text: String) -> String? {
        guard let parsed = parseVersion(text), parsed.parts.count == 3 else { return nil }
        // 发布标签使用规范的三段十进制数字，避免字符串等值与数值等值走不同分支。
        let canonical = parsed.parts.map(String.init).joined(separator: ".")
        return parsed.value == canonical ? canonical : nil
    }

    /// 逐段比较，兼容旧的短版本号。
    static func isRemoteNewer(_ remote: String, than local: String) -> Bool {
        guard let r = parseVersion(remote)?.parts, let l = parseVersion(local)?.parts else { return false }
        let n = max(r.count, l.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
