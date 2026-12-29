import Foundation
import Darwin

// 运维命令：install / upgrade / uninstall
// daemon 模板与 plist 由 build.sh 生成到 Embedded.swift，编译进二进制，运行时不依赖源码目录。

private struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func ensureRoot() throws {
    // 先非交互检测：凭证已缓存则直接通过
    let cached = run("/usr/bin/sudo", ["-n", "true"], capture: true)
    if cached.code == 0 { return }

    // 未缓存：自己读密码（termios 关回显，正确且可控），存全局供后续 sudo -S 复用
    guard let pwd = promptPassword() else { throw InstallError("读取密码失败（需要交互式终端）") }
    sudoPassword = pwd
    // 验证一次：用 -S 喂密码跑 sudo -v；-p "" 抑制 "Password:" 噪声
    let verify = sudoRun(["-v"], capture: true)
    if verify.code != 0 { throw InstallError("密码错误或权限不足") }
    say("已获取管理员权限")
}

// 关键提权步骤：失败立即中止并指出具体命令
func sudoCheck(_ args: [String]) throws {
    let r = sudoRun(args)
    if r.code != 0 { throw InstallError("管理员命令失败: \(args.joined(separator: " "))") }
}

func download(_ url: String, to path: String) throws {
    step("下载 \(url)")
    let r = run("/usr/bin/curl", ["-fsSL", "--max-time", "90", url, "-o", path])
    if r.code != 0 { throw InstallError("下载失败，请检查网络或 Release 是否存在") }
}

private func validateApp(at app: String) throws {
    guard let bundle = Bundle(path: app), bundle.bundleIdentifier == "com.local.turboguard.app",
          FileManager.default.isExecutableFile(atPath: app + "/Contents/MacOS/TurboGuard") else {
        throw InstallError("请提供完整的 TurboGuard.app")
    }
    guard bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
        throw InstallError("App 版本必须与 CLI \(version) 一致")
    }
    let intel = NSNumber(value: NSBundleExecutableArchitectureX86_64)
    guard bundle.executableArchitectures?.contains(intel) == true,
          run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app], capture: true).code == 0 else {
        throw InstallError("App 架构或签名校验失败，请重新获取完整的 Intel 版本")
    }
}

private var configuredDaemon: String {
    Embedded.daemonScript
        .replacingOccurrences(of: "__USER_HOME__", with: home)
        .replacingOccurrences(of: "__USER_UID__", with: String(getuid()))
}

// 先准备整套文件。下载、解包或版本检查失败时，现有服务仍在运行。
private func stageInstall(in directory: String, localApp: String?) throws {
    let cpu = run("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"], capture: true)
    guard cpu.code == 0 && cpu.out.localizedCaseInsensitiveContains("intel") else {
        throw InstallError("此方案仅适用于 Intel Mac")
    }
    let app = directory + "/TurboGuard.app"
    if let localApp {
        let source = URL(fileURLWithPath: localApp).resolvingSymlinksInPath().path
        try validateApp(at: source)
        try FileManager.default.copyItem(atPath: source, toPath: app)
    } else {
        let archive = directory + "/TurboGuard.app.tar.gz"
        try download(appTarURL, to: archive)
        let unpack = run("/usr/bin/tar", ["-xzf", archive, "-C", directory])
        guard unpack.code == 0 else { throw InstallError("解压 App 失败") }
    }
    try validateApp(at: app)

    try configuredDaemon.write(toFile: directory + "/daemon", atomically: true, encoding: .utf8)
    try Embedded.plist.write(toFile: directory + "/daemon.plist", atomically: true, encoding: .utf8)
}

// root 拥有的运行目录：state / result-<id> / config。用户只读，root daemon 只写这里。
func prepareRootSupport() throws {
    step("准备运行目录（root 所有）与配置")
    try sudoCheck(["/usr/sbin/chown", "root:wheel", rootSupport, rootIPC])
    try sudoCheck(["/bin/chmod", "0755", rootSupport, rootIPC])
    if !FileManager.default.fileExists(atPath: configFile) {
        // 旧版 config 在用户目录：安装时迁移一次，保持用户的自动禁用开关不变
        var val = true
        if let legacy = try? String(contentsOfFile: legacyConfigFile, encoding: .utf8),
           let auto = TurboCore.autoDisable(fromConfig: legacy) {
            val = auto
        }
        let tmp = NSTemporaryDirectory() + "tg-config-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try "AUTO_DISABLE=\(val ? 1 : 0)\n".write(toFile: tmp, atomically: true, encoding: .utf8)
        try sudoCheck(["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0644", tmp, configFile])
        say("  配置: \(configFile)（AUTO_DISABLE=\(val ? 1 : 0)）")
    }
}

func prepareSupport() throws {
    step("准备命令投递目录与日志")
    // 用户目录只用于放 cmd-<id> 命令文件，不放任何 daemon 产出
    try FileManager.default.createDirectory(atPath: userIPC, withIntermediateDirectories: true)
    try sudoCheck(["/usr/bin/touch", logFile, "/var/log/turboguard-error.log"])
    try sudoCheck(["/usr/sbin/chown", "root:wheel", logFile, "/var/log/turboguard-error.log"])
    try sudoCheck(["/bin/chmod", "0644", logFile, "/var/log/turboguard-error.log"])
}

// 判断两个路径是否指向同一文件（处理相对路径、软链接与 argv[0] 写法差异，避免 install 覆盖自身报错）
func sameFile(_ a: String, _ b: String) -> Bool {
    var ia = stat()
    var ib = stat()
    guard lstat(a, &ia) == 0, lstat(b, &ib) == 0 else { return false }
    return ia.st_dev == ib.st_dev && ia.st_ino == ib.st_ino
}

private var currentCLIPath: String {
    Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
}

func installCLI() throws {
    step("安装 CLI 到 /usr/local/bin")
    let selfPath = currentCLIPath
    if sameFile(selfPath, cliPath) { say("  已在 \(cliPath)"); return }
    try sudoCheck(["/usr/bin/install", "-S", "-m", "0755", selfPath, cliPath])
    say("  已安装: \(cliPath)")
}

func loadDaemon(name: String, plist: String) throws {
    step("加载 LaunchDaemon \(name)")
    var registered = false
    // bootout 后立即 bootstrap 偶尔需要一点时间落定，重试几次再判定失败
    for _ in 0..<6 {
        if !registered {
            registered = sudoRun(["/bin/launchctl", "bootstrap", "system", plist], capture: true).code == 0
        }
        Thread.sleep(forTimeInterval: 0.5)
        if registered && sudoRun(["/bin/launchctl", "print", "system/\(name)"], capture: true).code == 0 {
            return
        }
    }
    throw InstallError("LaunchDaemon \(name) 加载失败")
}

// launchctl 能查询到已登记但已退出的服务。用本次请求的回执确认进程在工作。
private func daemonResponds(attempts: Int = 1) -> Bool {
    for _ in 0..<attempts {
        let reply = send("status", timeout: 15)
        // 查询扩展失败时 daemon 仍会明确回复 kext=unknown。
        switch reply.message.split(separator: " ").first {
        case "kext=on", "kext=off", "kext=unknown": return true
        default: continue
        }
    }
    return false
}

private func serviceRegistered(_ name: String) throws -> Bool {
    let result = sudoRun(["/bin/launchctl", "print", "system/\(name)"], capture: true)
    switch result.code {
    case 0: return true
    case 113: return false  // launchctl: Could not find specified service
    default: throw InstallError("无法查询服务 \(name)，退出码 \(result.code)")
    }
}

private func stopServiceIfLoaded(_ name: String) throws -> Bool {
    guard try serviceRegistered(name) else { return false }
    try sudoCheck(["/bin/launchctl", "bootout", "system/\(name)"])
    // bootout 返回后，launchd 可能仍在移除任务。
    for _ in 0..<6 {
        if try !serviceRegistered(name) { return true }
        Thread.sleep(forTimeInterval: 0.2)
    }
    throw InstallError("服务 \(name) 仍处于注册状态，请稍后重试")
}

// 网络和授权可能跨越另一次完整的维护操作。下载的 CLI 也沿用原请求的起点。
private func installationSnapshot() -> String {
    [cliPath, appPath, daemonPath, plistPath].map { path in
        var info = stat()
        guard lstat(path, &info) == 0 else { return "-" }
        return "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }.joined(separator: ",")
}

private let snapshotKey = "TURBOGUARD_UPGRADE_BASE"
private let initialInstallation = ProcessInfo.processInfo.environment[snapshotKey] ?? installationSnapshot()

private func checkInstallationSnapshot() throws {
    guard initialInstallation == installationSnapshot() else {
        throw InstallError("等待期间安装已发生变化，本次操作已取消，请重新确认")
    }
}

private func lockPath(_ path: String) throws -> Int32 {
    let lock = open(path, O_RDONLY | O_CLOEXEC)
    guard lock >= 0 else { throw InstallError("无法打开安装路径 \(path)") }
    var held = stat()
    var current = stat()
    // 卸载会在最后移除目录。打开后若目录已被替换，旧描述符上的锁不再有效。
    guard flock(lock, LOCK_EX | LOCK_NB) == 0,
          fstat(lock, &held) == 0, stat(path, &current) == 0,
          held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
        close(lock)
        throw InstallError("另一个安装或卸载正在进行，请稍后重试")
    }
    return lock
}

private func maintenanceLocks() throws -> [Int32] {
    try checkInstallationSnapshot()
    if !FileManager.default.fileExists(atPath: rootSupport) {
        try sudoCheck(["/bin/mkdir", "-p", rootSupport])
    }
    // 卸载最后会移除目录。继续锁住 CLI，直至成功移除或退出重试。
    var locks = [try lockPath(rootSupport)]
    do {
        if FileManager.default.fileExists(atPath: cliPath) {
            locks.append(try lockPath(cliPath))
        }
        try checkInstallationSnapshot()
        return locks
    } catch {
        for fd in locks { close(fd) }
        throw error
    }
}

// 先备份和切换组件，最后才提交 CLI 版本。失败时按变更的逆序恢复。
private func activateInstall(from directory: String) throws {
    let fm = FileManager.default
    let suffix = ".backup-" + UUID().uuidString
    let legacyLabel = "com.local.disable-turbo-boost"
    let legacyPlist = "/Library/LaunchDaemons/\(legacyLabel).plist"
    let legacyDaemon = "/usr/local/sbin/disable-turbo-boost-boot"
    var undo: [() throws -> Void] = []

    do {
        step("停止已加载的服务并接管旧方案")
        for (name, plist) in [(label, plistPath), (legacyLabel, legacyPlist)] {
            if try stopServiceIfLoaded(name) {
                undo.append { try loadDaemon(name: name, plist: plist) }
            }
        }
        for path in [legacyPlist, legacyDaemon] where fm.fileExists(atPath: path) {
            try sudoCheck(["/bin/mv", path, path + ".disabled"])
            undo.append { try sudoCheck(["/bin/mv", path + ".disabled", path]) }
        }

        step("安装 root daemon 与 LaunchDaemon")
        let files = [("daemon", daemonPath, "0755"), ("daemon.plist", plistPath, "0644")]
        for (name, destination, mode) in files {
            let backup = destination + suffix
            let existed = fm.fileExists(atPath: destination)
            undo.append {
                if fm.fileExists(atPath: backup) {
                    try sudoCheck(["/bin/mv", "-f", backup, destination])
                } else if !existed {
                    try sudoCheck(["/bin/rm", "-f", destination])
                }
            }
            try sudoCheck(["/usr/bin/install", "-b", "-B", suffix, "-o", "root", "-g", "wheel",
                           "-m", mode, directory + "/" + name, destination])
        }
        undo.append { _ = try stopServiceIfLoaded(label) }
        try loadDaemon(name: label, plist: plistPath)
        guard daemonResponds() else { throw InstallError("新服务未响应状态请求，安装中止") }

        step("安装菜单栏 App 到 /Applications")
        if fm.fileExists(atPath: appPath) {
            let stopped = run("/usr/bin/pkill", ["-f", "TurboGuard.app/Contents/MacOS/TurboGuard"])
            if stopped.code == 0 {
                Thread.sleep(forTimeInterval: 0.3)
                undo.append { _ = run("/usr/bin/open", [appPath]) }
            }
            try fm.moveItem(atPath: appPath, toPath: appPath + suffix)
            undo.append { try fm.moveItem(atPath: appPath + suffix, toPath: appPath) }
        }
        try fm.moveItem(atPath: directory + "/TurboGuard.app", toPath: appPath)
        undo.append { try fm.removeItem(atPath: appPath) }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appPath])
        try installCLI()
    } catch {
        for restore in undo.reversed() {
            do { try restore() }
            catch { fputs("恢复失败: \(error.localizedDescription)\n", stderr) }
        }
        throw error
    }
    _ = sudoRun(["/bin/rm", "-f", daemonPath + suffix, plistPath + suffix])
    try? fm.removeItem(atPath: appPath + suffix)
}

private func checkInstallationOwner(_ script: String) throws {
    // 服务只监听安装用户的信箱。其他账户的超时不能作为重装依据。
    for line in script.split(separator: "\n") {
        if line.hasPrefix("USER_UID=") && line != "USER_UID=\"\(getuid())\"" ||
           line.hasPrefix("USER_HOME=") && line != "USER_HOME=\"\(home)\"" {
            throw InstallError("服务属于其他安装账户，请由原安装用户升级或修复")
        }
    }
}

private func checkCurrentInstallation() throws {
    if sameFile(currentCLIPath, cliPath) {
        let appValid = (try? validateApp(at: appPath)) != nil
        let daemon = try? String(contentsOfFile: daemonPath, encoding: .utf8)
        if let daemon { try checkInstallationOwner(daemon) }
        let plist = try? String(contentsOfFile: plistPath, encoding: .utf8)
        let filesValid = FileManager.default.isExecutableFile(atPath: daemonPath)
            && daemon == configuredDaemon && plist == Embedded.plist
        // 重载最后一次才成功时，加上下一次轮询会超过一次 15 秒探测。
        if !appValid || !filesValid || !daemonResponds(attempts: 2) {
            say("安装不完整或服务未响应，重试安装 \(version)")
            try opInstall(localApp: appValid ? appPath : nil)
            return
        }
    }
    say("已是最新版本 \(version)，无需升级")
}

func opInstall(localApp: String? = nil) throws {
    let directory = NSTemporaryDirectory() + "tg-install-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    try checkInstallationSnapshot()
    try stageInstall(in: directory, localApp: localApp)

    step("请求管理员权限")
    try ensureRoot()
    let locks = try maintenanceLocks()
    defer { for fd in locks { close(fd) } }
    let parents = [daemonPath, cliPath].map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
    try sudoCheck(["/bin/mkdir", "-p", rootIPC] + parents)
    try prepareRootSupport()
    try prepareSupport()
    try activateInstall(from: directory)
    say("""
    \n安装完成 ✓
      - CLI:      \(cliPath)（turboguard status/disable/enable/auto-disable）
      - 菜单栏:   \(appPath)（从 Launchpad 打开）
      - 配置:     \(configFile)
      - 日志:     \(logFile)
    下一步：从 Launchpad 打开 TurboGuard，并关闭 Turbo Boost Switcher 的 "Open at Login"。
    """)
}

func opUpgrade(expectedVersion: String? = nil) throws {
    if let daemon = try? String(contentsOfFile: daemonPath, encoding: .utf8) {
        try checkInstallationOwner(daemon)
    }
    // 先检查是否已是最新（不提权、不下载大文件）——只有一行文本文件
    try checkInstallationSnapshot()
    step("检查更新（当前版本 \(version)）")
    let tmpCheck = NSTemporaryDirectory() + "tg-ver-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: tmpCheck) }
    var requestedVersion: String?
    let check = run("/usr/bin/curl", ["-sSL", "--max-time", "15", "--write-out", "%{http_code}",
                                     latestVersionURL, "-o", tmpCheck], capture: true, mergeErrors: false)
    if check.code == 0 && check.out == "200" {
        guard let text = try? String(contentsOfFile: tmpCheck, encoding: .utf8),
              let latest = TurboCore.releaseVersion(text) else {
            throw InstallError("无法解析 latest-version，请稍后重试")
        }
        if let expectedVersion, latest != expectedVersion {
            throw InstallError("最新版本已变为 \(latest)，请在菜单中重新检查更新")
        }
        if latest == version {
            // 旧版 upgrade 先覆盖系统 CLI，下载中断后 App 可能仍是上一版。
            return try checkCurrentInstallation()
        }
        if !TurboCore.isRemoteNewer(latest, than: version) {
            say("本地版本 \(version) 不低于远端 \(latest)，跳过升级")
            return
        }
        requestedVersion = latest
        say("发现新版本 \(latest)，开始升级")
    } else if check.code == 0 && check.out == "404" && expectedVersion == nil {
        // 兼容尚未提供 latest-version 的旧 Release，下载后仍需核对 CLI 版本。
        say("旧版 Release 缺少版本文件，继续检查 CLI")
    } else {
        throw InstallError("无法获取最新版本，请稍后重试")
    }

    let tmpDir = NSTemporaryDirectory() + "tg-upgrade-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(atPath: tmpDir) }
    let release = requestedVersion.map { "download/v\($0)" } ?? "latest/download"
    let newCLI = tmpDir + "/turboguard"
    try download("\(releasesURL)/\(release)/turboguard", to: newCLI)
    let isMachO = run("/usr/bin/file", [newCLI], capture: true).out.contains("Mach-O")
    guard isMachO else { throw InstallError("下载到的 CLI 格式有误，升级中止") }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: newCLI)
    let candidate = run(newCLI, ["version"], capture: true)
    guard candidate.code == 0, let downloaded = TurboCore.releaseVersion(candidate.out),
          requestedVersion == nil || requestedVersion == downloaded else {
        throw InstallError("下载的 CLI 版本校验失败，请重试")
    }
    if downloaded == version {
        return try checkCurrentInstallation()
    }
    guard TurboCore.isRemoteNewer(downloaded, than: version) else {
        say("本地版本 \(version) 不低于下载版本 \(downloaded)，跳过升级")
        return
    }
    // 从临时目录运行配套安装器，由它在最后一步替换系统 CLI。
    try checkInstallationSnapshot()
    let r = run("/usr/bin/env", ["\(snapshotKey)=\(initialInstallation)", newCLI, "install"])
    if r.code != 0 { throw InstallError("升级失败，可运行 turboguard upgrade 重试") }
}

func opUninstall() throws {
    try checkInstallationSnapshot()
    step("请求管理员权限")
    try ensureRoot()
    let locks = try maintenanceLocks()
    defer { for fd in locks { close(fd) } }
    step("停止并删除 daemon 与 plist")
    _ = try stopServiceIfLoaded(label)
    try sudoCheck(["/bin/rm", "-f", plistPath, daemonPath])
    step("关闭并删除菜单栏 App")
    let stopped = run("/usr/bin/pkill", ["-f", "TurboGuard.app/Contents/MacOS/TurboGuard"])
    guard stopped.code == 0 || stopped.code == 1 else { throw InstallError("关闭菜单栏 App 失败") }
    if FileManager.default.fileExists(atPath: appPath) {
        try FileManager.default.removeItem(atPath: appPath)
    }
    step("删除配置与运行时文件")
    if FileManager.default.fileExists(atPath: userSupport) {
        try FileManager.default.removeItem(atPath: userSupport)
    }
    try sudoCheck(["/bin/rm", "-f", logFile, "/var/log/turboguard-error.log"])
    try sudoCheck(["/bin/rm", "-rf", rootIPC, configFile])
    try sudoCheck(["/bin/rm", "-rf", rootSupport])
    step("删除 CLI 自身")
    try sudoCheck(["/bin/rm", "-f", cliPath])
    say("""
    \n已彻底卸载 TurboGuard（含 CLI 自身）。
      - KEXT 与 Turbo Boost Switcher.app 未删除
      - 如需立即恢复睿频: sudo kmutil unload -b \(kextID)
      - 以后重装: 重新跑一次 bootstrap 一句话命令
    """)
}
