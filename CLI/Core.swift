import Foundation

// TurboGuard 核心纯逻辑：命令信箱的 KV 解析、config/state 的语义判断。
// 无副作用、不碰文件系统，便于单元测试；CLI 与测试共用同一份实现。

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
    /// 优先新格式 AUTO_DISABLE；兼容旧格式 AUTO_BOOT + AUTO_WAKE（两者都为 1 才算开）。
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
    /// 格式不对返回 nil。
    static func kextLoaded(fromState text: String) -> Bool? {
        guard let value = parseKV(text)["kext"] else { return nil }
        return value == "on"
    }

    /// 从 result 文本解析回信：编号、是否成功、消息。
    static func parseResult(_ text: String) -> (id: Int?, ok: Bool, message: String) {
        let kv = parseKV(text)
        let id = Int(kv["id"] ?? "")
        let ok = kv["ok"] == "true"
        let message = kv["message"] ?? (ok ? "已执行" : "执行失败")
        return (id, ok, message)
    }

    /// 构造写给 daemon 的命令信箱内容。
    static func makeCommand(id: Int, cmd: String) -> String {
        "id=\(id)\ncmd=\(cmd)\n"
    }
}
