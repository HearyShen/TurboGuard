import Foundation

// TurboGuard 核心纯逻辑：命令信箱的 KV 解析、config/state 的语义判断、版本比较。
// 无副作用、不碰文件系统；CLI / App / 单元测试共用同一份实现。

enum TurboCore {

    /// 解析 key=value 行，忽略无等号的行；同名 key 后者覆盖前者。
    static func parseKV(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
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
        if let boot = kv["AUTO_BOOT"], let wake = kv["AUTO_WAKE"] {
            return boot == "1" && wake == "1"
        }
        return nil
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

    /// 远端版本号是否比本地新（按数字逐段比较，容忍前导 v）。
    /// 远端为空或非法时视为不更新，避免把本地较新的版本「升级」成旧版。
    static func isRemoteNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0) ?? 0 }
        }
        let r = parts(remote)
        let l = parts(local)
        let n = max(r.count, l.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
