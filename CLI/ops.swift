import Foundation

// 运维命令：install / upgrade / uninstall
// daemon 模板与 plist 由 build.sh 生成到 Embedded.swift，编译进二进制，运行时不依赖源码目录。

func ensureRoot() {
    // 先非交互检测：凭证已缓存则直接通过，避免不必要的密码提示
    let cached = run("/usr/bin/sudo", ["-n", "true"], capture: true)
    if cached.code == 0 { return }

    // 未缓存：自己读密码（readpassphrase 会正确关闭回显），再用 sudo -S 从管道喂入。
    // 不用 sudo 自身的 tty 交互——Swift Process 启动的 sudo 拿不到终端控制，
    // 会导致密码明文显示、回车无效而卡死。
    guard let pwd = readpassphrase("密码: ", nil, 0, 0) else { die("读取密码失败") }
    let password = String(cString: pwd)

    let p = Process()
    p.launchPath = "/usr/bin/sudo"
    p.arguments = ["-S", "-v"]
    let input = Pipe()
    let output = Pipe()
    p.standardInput = input
    p.standardOutput = output
    p.standardError = output
    do { try p.run() } catch { die("启动 sudo 失败: \(error)") }
    input.fileHandleForWriting.write((password + "\n").data(using: .utf8)!)
    input.fileHandleForWriting.closeFile()
    p.waitUntilExit()
    if p.terminationStatus != 0 { die("密码错误或权限不足") }
    say("已获取管理员权限")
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
    _ = run("/usr/bin/sudo", ["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0755", tmp, daemonPath])
    try? FileManager.default.removeItem(atPath: tmp)

    let tmpPlist = NSTemporaryDirectory() + "tg-plist-\(UUID().uuidString)"
    do { try Embedded.plist.write(toFile: tmpPlist, atomically: true, encoding: .utf8) }
    catch { die("写入临时 plist 失败: \(error)") }
    _ = run("/usr/bin/sudo", ["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0644", tmpPlist, plistPath])
    try? FileManager.default.removeItem(atPath: tmpPlist)
}

func prepareSupport() {
    step("准备配置与日志")
    try? FileManager.default.createDirectory(atPath: ipcDir, withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: configFile) {
        try? "AUTO_DISABLE=1\n".write(toFile: configFile, atomically: true, encoding: .utf8)
    }
    _ = run("/usr/bin/sudo", ["/usr/bin/touch", logFile, "/var/log/turboguard-error.log"])
    _ = run("/usr/bin/sudo", ["/usr/sbin/chown", "root:wheel", logFile, "/var/log/turboguard-error.log"])
    _ = run("/usr/bin/sudo", ["/bin/chmod", "0644", logFile, "/var/log/turboguard-error.log"])
}

func takeOverOldSolution() {
    step("接管旧的 tbs-boot-wake-update 方案")
    _ = run("/usr/bin/sudo", ["/bin/launchctl", "bootout", "system/\(label)"])
    _ = run("/usr/bin/sudo", ["/bin/launchctl", "bootout", "system/com.local.disable-turbo-boost"])
    let oldPlist = "/Library/LaunchDaemons/com.local.disable-turbo-boost.plist"
    if FileManager.default.fileExists(atPath: oldPlist) {
        _ = run("/usr/bin/sudo", ["/bin/mv", oldPlist, oldPlist + ".disabled"])
        say("  旧 plist 已改名 .disabled（未删除）")
    }
    let oldDaemon = "/usr/local/sbin/disable-turbo-boost-boot"
    if FileManager.default.fileExists(atPath: oldDaemon) {
        _ = run("/usr/bin/sudo", ["/bin/mv", oldDaemon, oldDaemon + ".disabled"])
        say("  旧 daemon 脚本已改名 .disabled")
    }
}

func installApp(from tarPath: String? = nil) {
    step("安装菜单栏 App 到 /Applications")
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

func installCLI() {
    step("安装 CLI 到 /usr/local/bin")
    let selfPath = CommandLine.arguments[0]
    if selfPath == cliPath { say("  已在 \(cliPath)"); return }
    _ = run("/usr/bin/sudo", ["/usr/bin/install", "-m", "0755", selfPath, cliPath])
    say("  已安装: \(cliPath)")
}

func loadDaemon() {
    step("加载 LaunchDaemon")
    _ = run("/usr/bin/sudo", ["/bin/launchctl", "bootstrap", "system", plistPath])
    Thread.sleep(forTimeInterval: 1)
    let check = run("/usr/bin/sudo", ["/bin/launchctl", "print", "system/\(label)"], capture: true)
    if check.code != 0 { die("LaunchDaemon 加载失败") }
}

func opInstall() {
    step("请求管理员权限")
    ensureRoot()
    installDaemon()
    prepareSupport()
    takeOverOldSolution()
    installApp()
    installCLI()
    loadDaemon()
    say("""
\n安装完成 ✓
  - CLI:      \(cliPath)（turboguard status/disable/enable/auto-disable）
  - 菜单栏:   \(appPath)（从 Launchpad 打开）
  - 日志:     \(logFile)
下一步：从 Launchpad 打开 TurboGuard，并关闭 Turbo Boost Switcher 的 "Open at Login"。
""")
}

func opUpgrade() {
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
    _ = run("/usr/bin/sudo", ["/usr/bin/install", "-m", "0755", newCLI, cliPath])
    // 用新二进制重装 daemon 与 App（新二进制内嵌最新模板）
    // 不以 root 跑整个进程：仅必要的 sudo 步骤提权，避免把 config 等文件写成 root 属主
    let r = run(cliPath, ["install"], capture: false)
    if r.code != 0 { die("升级后重装失败，可运行 turboguard install 重试") }
}

func opUninstall() {
    step("请求管理员权限")
    ensureRoot()
    step("停止并删除 daemon 与 plist")
    _ = run("/usr/bin/sudo", ["/bin/launchctl", "bootout", "system/\(label)"])
    _ = run("/usr/bin/sudo", ["/bin/rm", "-f", plistPath, daemonPath])
    step("关闭并删除菜单栏 App")
    _ = run("/usr/bin/pkill", ["-f", "TurboGuard.app/Contents/MacOS/TurboGuard"])
    _ = run("/bin/rm", ["-rf", appPath])
    step("删除配置与运行时文件")
    try? FileManager.default.removeItem(atPath: appSupport)
    _ = run("/usr/bin/sudo", ["/bin/rm", "-f", logFile, "/var/log/turboguard-error.log"])
    step("删除 CLI 自身")
    _ = run("/usr/bin/sudo", ["/bin/rm", "-f", cliPath])
    say("""
\n已彻底卸载 TurboGuard（含 CLI 自身）。
  - KEXT 与 Turbo Boost Switcher.app 未删除
  - 如需立即恢复睿频: sudo kmutil unload -b \(kextID)
  - 以后重装: 重新跑一次 bootstrap 一句话命令
""")
}
