import Foundation

enum Constants {
    static let kextID = "com.rugarciap.DisableTurboBoost"
    static let label = "com.local.turboguard"

    static let appSupport = NSHomeDirectory() + "/Library/Application Support/TurboGuard"
    static let ipcDir = appSupport + "/ipc"
    static let commandFile = ipcDir + "/command"
    static let resultFile = ipcDir + "/result"
    static let stateFile = ipcDir + "/state"
    static let configFile = appSupport + "/config"

    static let logFile = "/var/log/turboguard.log"
}
