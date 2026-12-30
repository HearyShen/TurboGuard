import Foundation

// Turboguard 纯逻辑单元测试。不依赖 XCTest，直接编译成可执行文件运行，
// 退出码 0 = 全通过，非 0 = 有失败。CI 与本地 test.sh 都跑它。

var passed = 0
var failed = 0

func check(_ name: String, _ actual: () -> Bool) {
    if actual() {
        passed += 1
        print("  ✓ \(name)")
    } else {
        failed += 1
        print("  ✗ \(name)")
    }
}

print("Core 单元测试")

// parseKV
check("parseKV 基本解析") {
    TurboCore.parseKV("a=1\nb=2\n") == ["a": "1", "b": "2"]
}
check("parseKV 值含等号") {
    TurboCore.parseKV("cmd=set-auto on\n")["cmd"] == "set-auto on"
}
check("parseKV 忽略无等号行") {
    TurboCore.parseKV("badline\nx=1\n").count == 1
}
check("parseKV 同名后者覆盖") {
    TurboCore.parseKV("k=1\nk=2\n")["k"] == "2"
}
check("parseKV 空输入") {
    TurboCore.parseKV("").isEmpty
}
check("parseKV 空值") {
    TurboCore.parseKV("message=\n")["message"] == ""
}

// autoDisable —— 新格式
check("autoDisable 新格式 on") {
    TurboCore.autoDisable(fromConfig: "AUTO_DISABLE=1\n") == true
}
check("autoDisable 新格式 off") {
    TurboCore.autoDisable(fromConfig: "AUTO_DISABLE=0\n") == false
}
// autoDisable —— 旧格式兼容
check("autoDisable 旧格式双开") {
    TurboCore.autoDisable(fromConfig: "AUTO_BOOT=1\nAUTO_WAKE=1\n") == true
}
check("autoDisable 旧格式一开一关") {
    TurboCore.autoDisable(fromConfig: "AUTO_BOOT=1\nAUTO_WAKE=0\n") == false
}
check("autoDisable 旧格式双关") {
    TurboCore.autoDisable(fromConfig: "AUTO_BOOT=0\nAUTO_WAKE=0\n") == false
}
check("autoDisable 新格式优先于旧格式") {
    TurboCore.autoDisable(fromConfig: "AUTO_DISABLE=0\nAUTO_BOOT=1\nAUTO_WAKE=1\n") == false
}
check("autoDisable 空配置返回 nil") {
    TurboCore.autoDisable(fromConfig: "") == nil
}
check("autoDisable 无关配置返回 nil") {
    TurboCore.autoDisable(fromConfig: "FOO=1\n") == nil
}

check("autoDisable 处理 CRLF、无换行和单独的旧键") {
    TurboCore.autoDisable(fromConfig: "AUTO_DISABLE=1\r\n") == true &&
    TurboCore.autoDisable(fromConfig: "AUTO_DISABLE=0") == false &&
    TurboCore.autoDisable(fromConfig: "AUTO_WAKE=0\n") == false
}
check("扩展名称精确匹配") {
    TurboCore.containsExtension("target.name", in: " 123 target.name (1.0)") &&
    !TurboCore.containsExtension("target.name", in: " 123 target.nameHelper (1.0)")
}
check("命令编号包含完整 PID 并避开旧回执") {
    let first = TurboCore.commandID(milliseconds: 123, pid: 99) { _ in false }
    let second = TurboCore.commandID(milliseconds: 123, pid: 1099) { _ in false }
    let next = TurboCore.commandID(milliseconds: 123, pid: 99) { $0 == first }
    return first != second && next > first
}

// kextLoaded
check("kextLoaded on") {
    TurboCore.kextLoaded(fromState: "kext=on\n") == true
}
check("kextLoaded off") {
    TurboCore.kextLoaded(fromState: "kext=off\n") == false
}
check("kextLoaded 查询失败或非法值返回 nil") {
    TurboCore.kextLoaded(fromState: "kext=unknown\n") == nil &&
    TurboCore.kextLoaded(fromState: "kext=invalid\n") == nil
}
check("kextLoaded 格式不对返回 nil") {
    TurboCore.kextLoaded(fromState: "bogus\n") == nil
}
check("kextLoaded 空输入返回 nil") {
    TurboCore.kextLoaded(fromState: "") == nil
}

check("状态查询区分扩展未知与同步失败") {
    let reply = TurboCore.statusReply(ok: false, message: "kext=unknown auto=0")
    return reply != nil && reply?.loaded == nil && reply?.warning == nil
}
check("状态查询在同步失败时保留实测状态和原因") {
    let known = TurboCore.statusReply(ok: false, message: "kext=on auto=0 菜单状态同步失败")
    let unknown = TurboCore.statusReply(ok: false, message: "kext=unknown auto=1 菜单状态同步失败")
    return known?.loaded == true && known?.warning == "菜单状态同步失败" &&
        unknown?.loaded == nil && unknown?.warning == "菜单状态同步失败" &&
        TurboCore.statusReply(ok: false, message: "超时") == nil
}

// parseResult
check("parseResult 成功回信") {
    let r = TurboCore.parseResult("id=42\nok=true\nmessage=睿频已禁用\n")
    return r.id == 42 && r.ok && r.message == "睿频已禁用"
}
check("parseResult 失败回信") {
    let r = TurboCore.parseResult("id=7\nok=false\nmessage=禁用失败\n")
    return r.id == 7 && !r.ok && r.message == "禁用失败"
}
check("parseResult 缺 message 用默认") {
    let r = TurboCore.parseResult("id=1\nok=true\n")
    return r.id == 1 && r.ok && r.message == "已执行"
}
check("parseResult 无 id") {
    TurboCore.parseResult("ok=false\n").id == nil
}

// makeCommand
check("makeCommand 格式") {
    TurboCore.makeCommand(id: 99, cmd: "disable") == "id=99\ncmd=disable\n"
}
check("makeCommand 带参数命令") {
    TurboCore.makeCommand(id: 3, cmd: "set-auto off") == "id=3\ncmd=set-auto off\n"
}

// Release 资产与用户在菜单中确认的版本都必须完整且可比较。
check("releaseVersion 兼容前缀及行尾空白") {
    TurboCore.releaseVersion(" v1.2.3\r\n") == "1.2.3"
}
check("releaseVersion 拒绝缺段、多段、非数字、负数和溢出") {
    ["", " ", "unavailable", "1.2", "1..2", "1.2.", "1.2.3.4", "vV1.2.3",
     "1.2.3v", "1.2.-3", "+1.2.3", "1.2.3\n4", "1.2.99999999999999999999"].allSatisfy {
        TurboCore.releaseVersion($0) == nil
    }
}
check("releaseVersion 拒绝前导零并接受单个零") {
    TurboCore.releaseVersion("1.1.013") == nil &&
    TurboCore.releaseVersion("0.1.0\r\n") == "0.1.0"
}
check("isRemoteNewer 远端格式错误时拒绝升级") {
    !TurboCore.isRemoteNewer("2.error.0", than: "1.1.8")
}

// isRemoteNewer —— 版本比较（upgrade 不降级）
check("isRemoteNewer 1.2.0 > 1.1.8") {
    TurboCore.isRemoteNewer("1.2.0", than: "1.1.8")
}
check("isRemoteNewer 相等不升级") {
    !TurboCore.isRemoteNewer("1.1.8", than: "1.1.8")
}
check("isRemoteNewer 数字逐段比较 1.10.0 > 1.9.9") {
    TurboCore.isRemoteNewer("1.10.0", than: "1.9.9")
}
check("isRemoteNewer 1.1.8 > 1.1.7") {
    TurboCore.isRemoteNewer("1.1.8", than: "1.1.7")
}
check("isRemoteNewer 远端更旧不升级") {
    !TurboCore.isRemoteNewer("1.1.7", than: "1.1.8")
}
check("isRemoteNewer 容忍 v 前缀") {
    TurboCore.isRemoteNewer("v1.2.0", than: "1.1.8")
}
check("isRemoteNewer 空远端视为不升级") {
    !TurboCore.isRemoteNewer("", than: "1.1.8")
}
check("isRemoteNewer 短版本号补零比较") {
    TurboCore.isRemoteNewer("1.2", than: "1.1.8") && !TurboCore.isRemoteNewer("1.1", than: "1.1.8")
}

print("\n结果: \(passed) 通过, \(failed) 失败")
if failed > 0 { exit(1) }
