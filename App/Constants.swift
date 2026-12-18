import Foundation

enum Constants {
    static let kextID = "com.rugarciap.DisableTurboBoost"
    static let label = "com.local.turboguard"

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
