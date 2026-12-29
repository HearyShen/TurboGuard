import Foundation
import AppKit
import Darwin

struct TurboState {
    var kextLoaded: Bool?
    var autoDisable = true
    var cpu = ""

    var indicator: (text: String, symbol: String) {
        guard let kextLoaded else { return ("睿频状态未知", "questionmark.circle") }
        return kextLoaded ? ("睿频已禁用", "bolt.slash.fill") : ("睿频开启", "bolt.fill")
    }
}

@MainActor
final class TurboGuardService: ObservableObject {
    @Published var state = TurboState()
    @Published var lastMessage = ""
    @Published var busy = false
    @Published var availableUpdate: String?

    private var lastCommandID = 0
    private var stateSource: DispatchSourceFileSystemObject?
    private var isCheckingUpdate = false
    private var backgroundCheck: Task<Void, Never>?

    private static let lastCheckKey = "TurboGuard.lastUpdateCheckAt"
    private static let latestVersionKey = "TurboGuard.latestKnownVersion"
    private static let checkInterval: TimeInterval = 86_400

    var updateMenuItemTitle: String {
        if let version = availableUpdate { return "发现新版本 \(version)…" }
        return "检查更新…"
    }

    init() {
        ensureDirs()
        state.cpu = Self.cpu()
        refresh()
        if !FileManager.default.fileExists(atPath: Constants.stateFile) {
            // 只在初次缺文件时查一次。慢查询结束前 daemon 可能已发布更新。
            Task { [weak self] in
                let value = await Task.detached(priority: .utility) { Self.kextLoaded() }.value
                if !FileManager.default.fileExists(atPath: Constants.stateFile) {
                    self?.state.kextLoaded = value
                }
            }
        }
        watchStateFile()
        loadCachedUpdate()
        cleanupStaleUpgradeScripts()
        backgroundCheck = Task { [weak self] in await self?.backgroundUpdateCheckIfDue() }
    }

    deinit {
        stateSource?.cancel()
    }

    private func ensureDirs() {
        try? FileManager.default.createDirectory(atPath: Constants.ipcDir, withIntermediateDirectories: true)
    }

    // 事件驱动：daemon 每次重载 KEXT 后原地覆盖写 root 目录下的 state，这里收到写事件才刷新
    // 取代原来的 2 秒 Timer 轮询（那会每 2 秒跑一次 kmutil，实测约 40% 单核）
    private func watchStateFile() {
        let fd = open(Constants.stateFile, O_EVTONLY)
        guard fd >= 0 else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.watchStateFile()
            }
            return
        }
        let invalidated: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: invalidated.union([.write, .extend]),
            queue: .main
        )
        src.setCancelHandler { close(fd) }
        // 监听绑定的是文件本身。文件被替换时重新打开，注册后再次读取最新快照。
        src.setRegistrationHandler { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.stateSource else { return }
                if !source.data.isDisjoint(with: invalidated) {
                    source.cancel()
                    self.stateSource = nil
                    self.watchStateFile()
                }
                self.refresh()
            }
        }
        stateSource = src
        src.resume()
    }

    func refresh() {
        var s = state
        s.kextLoaded = Self.readState()
        s.autoDisable = Self.readConfig() ?? true
        state = s
    }

    // daemon 明确写出的 unknown 直接显示为未知。
    static func readState() -> Bool? {
        guard let text = try? String(contentsOfFile: Constants.stateFile, encoding: .utf8) else {
            return nil
        }
        return TurboCore.kextLoaded(fromState: text)
    }

    // 优先读 root 配置，兼容旧版仍留在用户目录的 config
    static func readConfig() -> Bool? {
        if let s = try? String(contentsOfFile: Constants.configFile, encoding: .utf8) {
            return TurboCore.autoDisable(fromConfig: s)
        }
        if let s = try? String(contentsOfFile: Constants.legacyConfigFile, encoding: .utf8) {
            return TurboCore.autoDisable(fromConfig: s)
        }
        return nil
    }

    // 仅首次兜底：免 root 的 kmutil showloaded，普通用户可读
    nonisolated static func kextLoaded() -> Bool? {
        let task = Process()
        task.launchPath = "/usr/bin/kmutil"
        task.arguments = ["showloaded"]
        let pipe = Pipe()
        task.standardOutput = pipe
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let out = String(data: data, encoding: .utf8) ?? ""
        return TurboCore.containsExtension(Constants.kextID, in: out)
    }

    static func cpu() -> String {
        let task = Process()
        task.launchPath = "/usr/sbin/sysctl"
        task.arguments = ["-n", "machdep.cpu.brand_string"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // 保持本进程内递增，同时避免复用磁盘上的旧回执。
    private func newCommandID() -> Int {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        lastCommandID = TurboCore.commandID(milliseconds: ms, pid: getpid(), after: lastCommandID) { id in
            FileManager.default.fileExists(atPath: Constants.ipcDir + "/cmd-\(id)") ||
            FileManager.default.fileExists(atPath: Constants.rootIPC + "/result-\(id)")
        }
        return lastCommandID
    }

    func send(_ cmd: String) async {
        guard !busy else { return }
        ensureDirs()
        busy = true
        lastMessage = ""   // 新操作开始时清掉上一次的错误提示
        defer { busy = false }
        let id = newCommandID()
        let content = "id=\(id)\ncmd=\(cmd)\n"
        let cmdPath = Constants.ipcDir + "/cmd-\(id)"
        let resultPath = Constants.rootIPC + "/result-\(id)"
        do {
            try content.write(toFile: cmdPath, atomically: true, encoding: .utf8)
        } catch {
            lastMessage = "写命令失败: \(error.localizedDescription)"
            return
        }
        defer { try? FileManager.default.removeItem(atPath: cmdPath) }

        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let result = try? String(contentsOfFile: resultPath, encoding: .utf8) {
                let r = TurboCore.parseResult(result)
                if r.id == id {
                    // 成功结果已由菜单头部状态（睿频已禁用/开启）与开关体现，不再重复文案；
                    // 只在失败时给出提示，避免出现「睿频已禁用」写两遍之类的冗余。
                    lastMessage = r.ok ? "" : r.message
                    refresh()
                    return
                }
            }
        }
        lastMessage = "超时，操作结果待确认，请先用 turboguard status 核实状态"
        refresh()
    }

    func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: Constants.logFile))
    }

    func openAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: Constants.appName,
            .applicationVersion: Constants.appVersion,
            .version: ""
        ])
    }

    // MARK: - 检查更新（只检查、提示、引导；升级仍由 CLI 在终端里完成）

    private func loadCachedUpdate() {
        guard let text = UserDefaults.standard.string(forKey: Self.latestVersionKey),
              let cached = TurboCore.releaseVersion(text) else { return }
        availableUpdate = TurboCore.isRemoteNewer(cached, than: Constants.appVersion) ? cached : nil
    }

    // 启动时静默检查：每天最多一次，失败不打扰；不轮询、不常驻请求。
    private func backgroundUpdateCheckIfDue() async {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: Self.lastCheckKey)
        if last > 0 && now - last < Self.checkInterval { return }
        defaults.set(now, forKey: Self.lastCheckKey)
        guard let remote = await Self.fetchLatestVersion(), !Task.isCancelled else { return }
        applyRemoteVersion(remote)
    }

    private func applyRemoteVersion(_ remote: String) {
        UserDefaults.standard.set(remote, forKey: Self.latestVersionKey)
        availableUpdate = TurboCore.isRemoteNewer(remote, than: Constants.appVersion) ? remote : nil
    }

    func checkForUpdates() async {
        guard !isCheckingUpdate else { return }
        // 缓存只用于菜单标题。手动请求优先，忽略仍在途的启动请求。
        backgroundCheck?.cancel()
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
        guard let remote = await Self.fetchLatestVersion() else {
            availableUpdate = nil
            UserDefaults.standard.removeObject(forKey: Self.latestVersionKey)
            showAlert(title: "无法检查更新", message: "请检查网络连接后重试。")
            return
        }
        applyRemoteVersion(remote)
        if let version = availableUpdate {
            promptForUpdate(version: version)
        } else {
            showAlert(title: "已是最新版本", message: "TurboGuard \(Constants.appVersion) 已是最新版本。")
        }
    }

    private static func fetchLatestVersion() async -> String? {
        guard let url = URL(string: Constants.latestVersionURL) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return TurboCore.releaseVersion(text)
        } catch {
            return nil
        }
    }

    private func promptForUpdate(version: String) {
        let alert = NSAlert()
        alert.messageText = "发现新版本 \(version)"
        alert.informativeText = "当前版本 \(Constants.appVersion)。点击「立即升级」会打开终端运行 turboguard upgrade（需输入一次管理员密码），完成后自动打开新版。"
        alert.addButton(withTitle: "立即升级")
        alert.addButton(withTitle: "稍后")
        alert.addButton(withTitle: "前往下载")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            startTerminalUpgrade(version: version)
        case .alertThirdButtonReturn:
            if let url = URL(string: "\(Constants.releasesURL)/tag/v\(version)") {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // 一键升级：生成一次性 .command 脚本交给 Terminal 执行已安装的 CLI upgrade，
    // App 不接触 sudo/密码；脚本退出时自删，成功则重新打开新版 App。
    static func upgradeScript(version: String) -> String {
        """
        #!/bin/zsh
        trap '/bin/rm -f -- "$0"' EXIT
        if [[ ! -x \(Constants.cliPath) ]] || ! \(Constants.cliPath) help | /usr/bin/grep -q -- '--expect-version'; then
          /bin/echo "请从发布页下载已确认的版本，当前 CLI 无法核对目标版本。"
          /usr/bin/open "\(Constants.releasesURL)/tag/v\(version)"
          read -k 1 "?按任意键关闭…"
          exit 1
        fi
        /bin/echo "TurboGuard 升级中…（按提示输入管理员密码）"
        \(Constants.cliPath) upgrade --expect-version "\(version)"
        rc=$?
        if [[ $rc -eq 0 && "$(\(Constants.cliPath) version)" == "\(version)" ]]; then
          if ! /usr/bin/open -a "/Applications/TurboGuard.app"; then
            /bin/echo "已安装 \(version)，请从「应用程序」手动打开 TurboGuard。"
            read -k 1 "?按任意键关闭…"
            exit 1
          fi
        else
          /bin/echo "未能确认已安装 \(version)，请重新检查更新。"
          read -k 1 "?按任意键关闭…"
          exit 1
        fi
        exit $rc
        """
    }

    private func startTerminalUpgrade(version: String) {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("turboguard-upgrade-\(UUID().uuidString).command")
        let script = Self.upgradeScript(version: version)
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            showAlert(title: "无法启动升级", message: "创建升级脚本失败：\(error.localizedDescription)")
            return
        }
        if !NSWorkspace.shared.open(scriptURL) {
            try? FileManager.default.removeItem(at: scriptURL)
            showAlert(title: "无法打开终端", message: "请在终端运行 turboguard upgrade --expect-version \(version)。")
        }
    }

    // 清理上次生成后未被终端删除（例如弹窗后直接退出）的一次性升级脚本
    private func cleanupStaleUpgradeScripts() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: fm.temporaryDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-86_400)
        for url in items where url.lastPathComponent.hasPrefix("turboguard-upgrade-") && url.pathExtension == "command" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }
}
