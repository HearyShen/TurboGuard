import Foundation
import Darwin

// 运维命令：install / upgrade / uninstall
// daemon 模板与 plist 由 build.sh 生成到 Embedded.swift，编译进二进制，运行时不依赖源码目录。

func ensureRoot() {
    // 先非交互检测：凭证已缓存则直接通过
    let cached = run("/usr/bin/sudo", ["-n", "true"], capture: true)
    if cached.code == 0 { return }

    // 未缓存：自己读密码（termios 关回显，正确且可控），存全局供后续 sudo -S 复用
    guard let pwd = promptPassword() else { die("读取密码失败（需要交互式终端）") }
    sudoPassword = pwd
    // 验证一次：用 -S 喂密码跑 sudo -v；-p "" 抑制 "Password:" 噪声
    let verify = sudoRun(["-v"], capture: true)
    if verify.code != 0 { die("密码错误或权限不足") }
    say("已获取管理员权限")
}

// 关键提权步骤：失败立即中止并指出具体命令
func sudoCheck(_ args: [String]) {
    let r = sudoRun(args)
    if r.code != 0 { die("管理员命令失败: \(args.joined(separator: " "))") }
}

func download(_ url: String, to path: String) {
    step("下载 \(url)")
    let r = run("/usr/bin/curl", ["-fsSL", "--max-time", "90", url, "-o", path])
    if r.code != 0 { die("下载失败，请检查网络或 Release 是否存在") }
}

func installDaemon() {
    step("安装 root daemon 与 LaunchDaemon")
    let tmp = NSTemporaryDirectory() + "tg-daemon-\(UUID().uuidString)"
    let daemonInjected = Embedded.daemonScript
        .replacingOccurrences(of: "__USER_HOME__", with: home)
        .replacingOccurrences(of: "__USER_UID__", with: String(getuid()))
    do {
        try daemonInjected.write(toFile: tmp, atomically: true, encoding: .utf8)
    } catch { die("写入临时 daemon 失败: \(error)") }
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    sudoCheck(["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0755", tmp, daemonPath])

    let tmpPlist = NSTemporaryDirectory() + "tg-plist-\(UUID().uuidString)"
    do { try Embedded.plist.write(toFile: tmpPlist, atomically: true, encoding: .utf8) }
    catch { die("写入临时 plist 失败: \(error)") }
    defer { try? FileManager.default.removeItem(atPath: tmpPlist) }
    sudoCheck(["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0644", tmpPlist, plistPath])
}

// root 拥有的运行目录：state / result-<id> / config。用户只读，root daemon 只写这里。
func prepareRootSupport() {
    step("准备运行目录（root 所有）与配置")
    sudoCheck(["/bin/mkdir", "-p", rootIPC])
    sudoCheck(["/usr/sbin/chown", "root:wheel", rootSupport, rootIPC])
    sudoCheck(["/bin/chmod", "0755", rootSupport, rootIPC])
    if !FileManager.default.fileExists(atPath: configFile) {
        // 旧版 config 在用户目录：安装时迁移一次，保持用户的自动禁用开关不变
        var val = true
        if let legacy = try? String(contentsOfFile: legacyConfigFile, encoding: .utf8),
           let auto = TurboCore.autoDisable(fromConfig: legacy) {
            val = auto
        }
        let tmp = NSTemporaryDirectory() + "tg-config-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        do { try "AUTO_DISABLE=\(val ? 1 : 0)\n".write(toFile: tmp, atomically: true, encoding: .utf8) }
        catch { die("写入临时配置失败: \(error)") }
        sudoCheck(["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0644", tmp, configFile])
        say("  配置: \(configFile)（AUTO_DISABLE=\(val ? 1 : 0)）")
    }
}

func prepareSupport() {
    step("准备命令投递目录与日志")
    // 用户目录只用于放 cmd-<id> 命令文件，不放任何 daemon 产出
    try? FileManager.default.createDirectory(atPath: userIPC, withIntermediateDirectories: true)
    sudoCheck(["/usr/bin/touch", logFile, "/var/log/turboguard-error.log"])
    sudoCheck(["/usr/sbin/chown", "root:wheel", logFile, "/var/log/turboguard-error.log"])
    sudoCheck(["/bin/chmod", "0644", logFile, "/var/log/turboguard-error.log"])
}

func takeOverOldSolution() {
    step("接管旧的 tbs-boot-wake-update 方案并停止旧 daemon")
    _ = sudoRun(["/bin/launchctl", "bootout", "system/\(label)"])
    _ = sudoRun(["/bin/launchctl", "bootout", "system/com.local.disable-turbo-boost"])
    let oldPlist = "/Library/LaunchDaemons/com.local.disable-turbo-boost.plist"
    if FileManager.default.fileExists(atPath: oldPlist) {
        sudoCheck(["/bin/mv", oldPlist, oldPlist + ".disabled"])
        say("  旧 plist 已改名 .disabled（未删除）")
    }
    let oldDaemon = "/usr/local/sbin/disable-turbo-boost-boot"
    if FileManager.default.fileExists(atPath: oldDaemon) {
        sudoCheck(["/bin/mv", oldDaemon, oldDaemon + ".disabled"])
        say("  旧 daemon 脚本已改名 .disabled")
    }
}

func installApp(from tarPath: String? = nil) {
    step("安装菜单栏 App 到 /Applications")
    // 运行中的 App 先退出，避免覆盖运行中 bundle 出现半替换
    _ = run("/usr/bin/pkill", ["-f", "TurboGuard.app/Contents/MacOS/TurboGuard"])
    Thread.sleep(forTimeInterval: 0.3)

    let tmpDir = NSTemporaryDirectory() + "tg-app-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: tmpDir) }

    let archive: String
    if let provided = tarPath {
        archive = provided
    } else {
        let p = tmpDir + "/TurboGuard.app.tar.gz"
        download(appTarURL, to: p)
        archive = p
    }
    let r = run("/usr/bin/tar", ["-xzf", archive, "-C", tmpDir])
    if r.code != 0 { die("解压 App 失败") }
    let extracted = tmpDir + "/TurboGuard.app"
    guard FileManager.default.fileExists(atPath: extracted) else { die("分发包内未找到 TurboGuard.app") }
    _ = run("/bin/rm", ["-rf", appPath])
    let cp = run("/bin/cp", ["-R", extracted, appPath])
    if cp.code != 0 { die("复制 App 到 /Applications 失败") }
    _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appPath])
}

// 判断两个路径是否指向同一文件（处理相对路径、软链接与 argv[0] 写法差异，避免 install 覆盖自身报错）
func sameFile(_ a: String, _ b: String) -> Bool {
    var ia = stat()
    var ib = stat()
    guard lstat(a, &ia) == 0, lstat(b, &ib) == 0 else { return false }
    return ia.st_dev == ib.st_dev && ia.st_ino == ib.st_ino
}

func installCLI() {
    step("安装 CLI 到 /usr/local/bin")
    let selfPath = CommandLine.arguments[0]
    if sameFile(selfPath, cliPath) { say("  已在 \(cliPath)"); return }
    sudoCheck(["/usr/bin/install", "-m", "0755", selfPath, cliPath])
    say("  已安装: \(cliPath)")
}

func loadDaemon() {
    step("加载 LaunchDaemon")
    _ = sudoRun(["/bin/launchctl", "bootstrap", "system", plistPath])
    // bootout 后立即 bootstrap 偶尔需要一点时间落定，重试几次再判定失败
    for _ in 0..<6 {
        Thread.sleep(forTimeInterval: 0.5)
        let check = sudoRun(["/bin/launchctl", "print", "system/\(label)"], capture: true)
        if check.code == 0 { return }
    }
    die("LaunchDaemon 加载失败")
}

func opInstall() {
    step("请求管理员权限")
    ensureRoot()
    installDaemon()
    prepareRootSupport()
    prepareSupport()
    takeOverOldSolution()
    installApp()
    installCLI()
    loadDaemon()
    say("""
    \n安装完成 ✓
      - CLI:      \(cliPath)（turboguard status/disable/enable/auto-disable）
      - 菜单栏:   \(appPath)（从 Launchpad 打开）
      - 配置:     \(configFile)
      - 日志:     \(logFile)
    下一步：从 Launchpad 打开 TurboGuard，并关闭 Turbo Boost Switcher 的 "Open at Login"。
    """)
}

func opUpgrade() {
    // 先检查是否已是最新（不提权、不下载大文件）——只有一行文本文件
    step("检查更新（当前版本 \(version)）")
    let tmpCheck = NSTemporaryDirectory() + "tg-ver-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: tmpCheck) }
    let check = run("/usr/bin/curl", ["-fsSL", "--max-time", "15", latestVersionURL, "-o", tmpCheck])
    if check.code == 0 {
        let latest = (try? String(contentsOfFile: tmpCheck, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !latest.isEmpty && latest == version {
            say("已是最新版本 \(version)，无需升级")
            return
        }
        if !TurboCore.isRemoteNewer(latest, than: version) {
            // 远端不高于本地（含拿不到有效版本号）：不降级、不重装
            say("本地版本 \(version) 不低于远端 \(latest)，跳过升级")
            return
        }
        say("发现新版本 \(latest)，开始升级")
    } else {
        // 拿不到版本信息时不阻塞升级，继续走完整流程（老 Release 没有该文件）
        say("无法获取版本信息，继续升级")
    }

    step("请求管理员权限")
    ensureRoot()
    // 下载最新 CLI 二进制，原子替换自身（新二进制会完成后续 daemon/App 安装）
    let tmpDir = NSTemporaryDirectory() + "tg-upgrade-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: tmpDir) }
    download("\(releaseBase)/turboguard", to: tmpDir + "/turboguard")
    let newCLI = tmpDir + "/turboguard"
    let isMachO = run("/usr/bin/file", [newCLI], capture: true).out.contains("Mach-O")
    guard isMachO else { die("下载到的 CLI 不是可执行文件，升级中止") }
    _ = run("/bin/chmod", ["+x", newCLI])
    step("替换 CLI 并重新执行 install")
    sudoCheck(["/usr/bin/install", "-m", "0755", newCLI, cliPath])
    // 用新二进制重装 daemon 与 App；若失败，重新运行 install 即可恢复一致状态
    let r = run(cliPath, ["install"], capture: false)
    if r.code != 0 { die("升级后重装失败，可运行 turboguard install 重试") }
}

func opUninstall() {
    step("请求管理员权限")
    ensureRoot()
    step("停止并删除 daemon 与 plist")
    _ = sudoRun(["/bin/launchctl", "bootout", "system/\(label)"])
    sudoCheck(["/bin/rm", "-f", plistPath, daemonPath])
    step("关闭并删除菜单栏 App")
    _ = run("/usr/bin/pkill", ["-f", "TurboGuard.app/Contents/MacOS/TurboGuard"])
    _ = run("/bin/rm", ["-rf", appPath])
    step("删除配置与运行时文件")
    try? FileManager.default.removeItem(atPath: userSupport)
    sudoCheck(["/bin/rm", "-rf", rootSupport])
    _ = sudoRun(["/bin/rm", "-f", logFile, "/var/log/turboguard-error.log"])
    step("删除 CLI 自身")
    _ = sudoRun(["/bin/rm", "-f", cliPath])
    say("""
    \n已彻底卸载 TurboGuard（含 CLI 自身）。
      - KEXT 与 Turbo Boost Switcher.app 未删除
      - 如需立即恢复睿频: sudo kmutil unload -b \(kextID)
      - 以后重装: 重新跑一次 bootstrap 一句话命令
    """)
}
