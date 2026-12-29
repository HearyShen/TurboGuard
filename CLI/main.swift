import Foundation
import Darwin

// TurboGuard CLI —— 控制命令走 IPC 文件协议；运维命令内嵌 daemon/plist、按需下载 App。
// 设计为无外部依赖，swiftc 直接编译。
//
// IPC 目录划分（安全边界）：
//   - 用户目录 ~/Library/Application Support/TurboGuard/ipc：只放用户写给 root 的 cmd-<id> 命令文件
//   - root 目录 /Library/Application Support/TurboGuard：存放 root daemon 产出的 config / ipc/state / ipc/result-<id>，用户只读

let version = Embedded.version
let label = "com.local.turboguard"
let kextID = "com.rugarciap.DisableTurboBoost"
let releasesURL = "https://github.com/HearyShen/TurboGuard/releases"
let appTarURL = "\(releasesURL)/download/v\(version)/TurboGuard.app.tar.gz"
let latestVersionURL = "\(releasesURL)/latest/download/latest-version"

let home = NSHomeDirectory()
let userSupport = home + "/Library/Application Support/TurboGuard"
let userIPC = userSupport + "/ipc"
let legacyConfigFile = userSupport + "/config"

let rootSupport = "/Library/Application Support/TurboGuard"
let rootIPC = rootSupport + "/ipc"
let configFile = rootSupport + "/config"

let logFile = "/var/log/turboguard.log"
let daemonPath = "/usr/local/sbin/turboguard-daemon"
let plistPath = "/Library/LaunchDaemons/com.local.turboguard.plist"
let cliPath = "/usr/local/bin/turboguard"
let appPath = "/Applications/TurboGuard.app"

func say(_ s: String) { print(s) }
func step(_ s: String) { print("\n==> \(s)") }
func die(_ s: String) -> Never { fputs("错误: \(s)\n", stderr); exit(1) }

func run(_ path: String, _ args: [String], capture: Bool = false,
         mergeErrors: Bool = true) -> (code: Int32, out: String) {
    let p = Process()
    p.launchPath = path
    p.arguments = args
    var data = Data()
    if capture {
        // 只有捕获模式才把 stdout/stderr 接到 pipe 并读取。
        // 非捕获模式下子进程继承终端，pipe 没有写端，readDataToEndOfFile 会永久阻塞。
        let pipe = Pipe()
        p.standardOutput = pipe
        if mergeErrors { p.standardError = pipe }
        do { try p.run() } catch { return (-1, "\(error)") }
        data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
    } else {
        // 显式把标准流接到当前终端，否则 Swift Process 启动的 sudo 可能拿不到 TTY，
        // 无法显示 Password: 提示、也读不到输入，表现为卡在提权。
        p.standardInput = FileHandle.standardInput
        p.standardOutput = FileHandle.standardOutput
        p.standardError = FileHandle.standardError
        do { try p.run() } catch { return (-1, "\(error)") }
        p.waitUntilExit()
    }
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

// 提权密码：ensureRoot 读一次，后续所有 sudo 命令通过 -S 复用，避免依赖 TTY 凭证缓存
var sudoPassword = ""

// 从终端读密码，自己用 termios 关闭回显（不依赖 sudo 的 TTY 交互）
func promptPassword() -> String? {
    var old = termios()
    guard tcgetattr(STDIN_FILENO, &old) == 0 else { return nil }
    var noEcho = old
    noEcho.c_lflag &= ~tcflag_t(ECHO)
    guard tcsetattr(STDIN_FILENO, TCSANOW, &noEcho) == 0 else { return nil }
    defer { _ = tcsetattr(STDIN_FILENO, TCSANOW, &old) }
    fputs("密码: ", stdout)
    fflush(stdout)
    var buf = [CChar](repeating: 0, count: 512)
    let ok = fgets(&buf, Int32(buf.count), stdin)
    fputs("\n", stdout)
    guard ok != nil else { return nil }
    return String(cString: buf).trimmingCharacters(in: .newlines)
}

// 统一的 sudo 执行：用 -S 从 stdin 喂已缓存的密码
func sudoRun(_ args: [String], capture: Bool = false) -> (code: Int32, out: String) {
    let p = Process()
    p.launchPath = "/usr/bin/sudo"
    // -S 从 stdin 读密码；-p "" 抑制 "Password:" 噪声（密码由我们自己的 termios 提示）
    p.arguments = ["-S", "-p", ""] + args
    let input = Pipe()
    p.standardInput = input
    var data = Data()
    if capture {
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { return (-1, "\(error)") }
        input.fileHandleForWriting.write((sudoPassword + "\n").data(using: .utf8)!)
        input.fileHandleForWriting.closeFile()
        data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
    } else {
        p.standardOutput = FileHandle.standardOutput
        p.standardError = FileHandle.standardError
        do { try p.run() } catch { return (-1, "\(error)") }
        input.fileHandleForWriting.write((sudoPassword + "\n").data(using: .utf8)!)
        input.fileHandleForWriting.closeFile()
        p.waitUntilExit()
    }
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func readConfigAuto() -> Bool? {
    if let s = try? String(contentsOfFile: configFile, encoding: .utf8) {
        return TurboCore.autoDisable(fromConfig: s)
    }
    // 兼容旧版：config 还在用户目录
    if let s = try? String(contentsOfFile: legacyConfigFile, encoding: .utf8) {
        return TurboCore.autoDisable(fromConfig: s)
    }
    return nil
}

// 已存在的回执可能来自系统时钟回拨前的进程。
func newCommandID() -> Int {
    let ms = Int(Date().timeIntervalSince1970 * 1000)
    return TurboCore.commandID(milliseconds: ms, pid: getpid()) { id in
        FileManager.default.fileExists(atPath: userIPC + "/cmd-\(id)") ||
        FileManager.default.fileExists(atPath: rootIPC + "/result-\(id)")
    }
}

// 写命令信箱（独立文件 cmd-<id>）并等待同 id 回执 result-<id>（守护进程通常 5 秒轮询一次）
func send(_ cmd: String, timeout: TimeInterval = 45) -> (ok: Bool, message: String) {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: userIPC, withIntermediateDirectories: true)
    let id = newCommandID()
    let cmdPath = userIPC + "/cmd-\(id)"
    let resultPath = rootIPC + "/result-\(id)"
    let content = TurboCore.makeCommand(id: id, cmd: cmd)
    do { try content.write(toFile: cmdPath, atomically: true, encoding: .utf8) }
    catch { return (false, "写命令失败: \(error)") }
    defer { try? fm.removeItem(atPath: cmdPath) }

    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        Thread.sleep(forTimeInterval: 0.2)
        if let s = try? String(contentsOfFile: resultPath, encoding: .utf8) {
            let result = TurboCore.parseResult(s)
            if result.id == id { return (result.ok, result.message) }
        }
    }
    return (false, "超时，操作结果待确认，请先用 turboguard status 核实状态")
}

func currentKextState(daemonInstalled: Bool) -> Bool? {
    // 手动查询让 daemon 同步刷新菜单栏。预留一次 5 秒轮询和查询时间。
    if daemonInstalled {
        let reply = send("status", timeout: 8)
        if let status = TurboCore.statusReply(ok: reply.ok, message: reply.message) {
            if let warning = status.warning { fputs("提示: \(warning)\n", stderr) }
            return status.loaded
        }
    }
    // daemon 未安装或无法响应时，普通用户也可直接查询一次。
    let result = run("/usr/bin/kmutil", ["showloaded"], capture: true)
    guard result.code == 0 else { return nil }
    return TurboCore.containsExtension(kextID, in: result.out)
}

func cmdStatus() {
    let cpu = run("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"], capture: true).out
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let installed = FileManager.default.fileExists(atPath: daemonPath)
    let kext = currentKextState(daemonInstalled: installed)
    let auto = readConfigAuto() ?? (installed ? true : nil)
    say("TurboGuard \(version)")
    say("  CPU:        \(cpu.isEmpty ? "未知" : cpu)")
    say("  睿频状态:   \(kext == true ? "已禁用" : kext == false ? "开启" : "未知")")
    say("  自动禁用:   \(auto == true ? "开启" : auto == false ? "关闭" : "未知")")
    say("  daemon:     \(installed ? "已安装" : "未安装")")
}

func cmdControl(_ cmd: String) {
    let r = send(cmd)
    say(r.message)
    if !r.ok { exit(1) }
}

func cmdLogs() {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: logFile, isDirectory: &isDirectory) else {
        die("日志文件不存在，daemon 可能未安装")
    }
    guard !isDirectory.boolValue else { die("读取日志失败: \(logFile) 是目录") }
    let r = run("/usr/bin/tail", ["-n", "40", logFile], capture: true)
    guard r.code == 0 else { die("读取日志失败: \(r.out)") }
    say(r.out.isEmpty ? "(日志为空)" : r.out)
}

func usage() {
    say("""
    TurboGuard \(version) —— Intel Mac 睿频管理

    用法: turboguard <命令>

    查看:
      status              显示睿频状态、自动禁用开关、daemon 安装状态
      logs                查看最近 40 行运行日志

    控制（离线，写命令信箱）:
      disable             禁用睿频
      enable              恢复睿频
      auto-disable on|off 开/关自动禁用（开机与唤醒）

    运维（需管理员权限）:
      install [--app 路径] 安装/修复 daemon + 菜单栏 App，可指定本地 TurboGuard.app
      upgrade [--expect-version X.Y.Z] 升级到最新版，可核对菜单已确认的版本
      uninstall           卸载整套（含 CLI 自身）

      help                显示本帮助
      version             显示版本号
    """)
}

// 先让安装流程完成回滚和临时目录清理，再以失败状态退出。
func runMaintenance(_ operation: () throws -> Void) {
    do { try operation() } catch { die(error.localizedDescription) }
}

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "help"
// 解析完成后才允许投递命令、请求授权或启动运维操作。
if args.contains("-h") || args.contains("--help") {
    usage()
    exit(0)
}
if args.count > 1 && !["auto-disable", "install", "upgrade"].contains(cmd) {
    die("参数错误，请运行 turboguard help 查看用法")
}
switch cmd {
case "status":   cmdStatus()
case "disable":  cmdControl("disable")
case "enable":   cmdControl("enable")
case "auto-disable":
    guard args.count == 2, ["on", "off"].contains(args[1]) else { die("用法: turboguard auto-disable on|off") }
    cmdControl("set-auto \(args[1])")
case "logs":     cmdLogs()
case "install":
    guard args.count == 1 || (args.count == 3 && args[1] == "--app") else {
        die("用法: turboguard install [--app 路径/TurboGuard.app]")
    }
    runMaintenance { try opInstall(localApp: args.count == 3 ? args[2] : nil) }
case "upgrade":
    if args.count == 1 {
        runMaintenance { try opUpgrade() }
    } else if args.count == 3, args[1] == "--expect-version", let expected = TurboCore.releaseVersion(args[2]) {
        runMaintenance { try opUpgrade(expectedVersion: expected) }
    } else {
        die("用法: turboguard upgrade [--expect-version X.Y.Z]")
    }
case "uninstall": runMaintenance(opUninstall)
case "version":  say(version)
case "help":     usage()
default:
    fputs("未知命令: \(cmd)\n", stderr)
    usage()
    exit(1)
}
