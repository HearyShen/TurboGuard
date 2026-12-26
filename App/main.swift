import SwiftUI

@main
struct TurboGuardApp: App {
    @StateObject private var service = TurboGuardService()

    var body: some Scene {
        MenuBarExtra {
            StatusBarView(service: service)
        } label: {
            Image(systemName: service.state.indicator.symbol)
        }
        .menuBarExtraStyle(.menu)
    }
}
