import SwiftUI

@main
struct TurboGuardApp: App {
    @StateObject private var service = TurboGuardService()

    var body: some Scene {
        MenuBarExtra {
            StatusBarView(service: service)
        } label: {
            Image(systemName: service.state.kextLoaded ? "bolt.slash.fill" : "bolt.fill")
        }
        .menuBarExtraStyle(.menu)
    }
}
