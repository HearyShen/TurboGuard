import Foundation

enum Constants {
    static let kextID = "com.rugarciap.DisableTurboBoost"
    static let label = "com.local.turboguard"
    static let appName = "TurboGuard"

    // 版本号单一来源是 VERSION，由 build.sh 注入 Info.plist，这里只读不硬编码
    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    static let releasesURL = "https://github.com/HearyShen/TurboGuard/releases"
    static let latestVersionURL = "https://github.com/HearyShen/TurboGuard/releases/latest/download/latest-version"
    static let cliPath = "/usr/local/bin/turboguard"

    // 用户目录：只放 App/CLI 写给 root daemon 的命令文件 cmd-<id>
    static let appSupport = NSHomeDirectory() + "/Library/Application Support/TurboGuard"
    static let ipcDir = appSupport + "/ipc"
    static let legacyConfigFile = appSupport + "/config"

    // root 目录：daemon 产出的 state / result-<id> / config，用户只读
    static let rootSupport = "/Library/Application Support/TurboGuard"
    static let rootIPC = rootSupport + "/ipc"
    static let stateFile = rootIPC + "/state"
    static let configFile = rootSupport + "/config"

    static let logFile = "/var/log/turboguard.log"
}
