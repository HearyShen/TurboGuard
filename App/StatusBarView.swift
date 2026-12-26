import SwiftUI

struct StatusBarView: View {
    @ObservedObject var service: TurboGuardService

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(service.state.kextLoaded == true ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.state.indicator.text)
                        .font(.system(size: 13, weight: .medium))
                    Text(service.state.cpu)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 8)

            if !service.lastMessage.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                    Text(service.lastMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                .padding(.bottom, 6)
            }

            Divider()

            Button("禁用睿频") {
                Task { await service.send("disable") }
            }
            Button("恢复睿频") {
                Task { await service.send("enable") }
            }

            Divider()

            Toggle("自动禁用睿频", isOn: Binding(
                get: { service.state.autoDisable },
                set: { v in Task { await service.send(v ? "set-auto on" : "set-auto off") } }
            ))

            Divider()

            Button("查看日志…") { service.openLog() }
            Button(service.updateMenuItemTitle) {
                Task { await service.checkForUpdates() }
            }
            Button("关于 \(Constants.appName) \(Constants.appVersion)…") { service.openAbout() }

            Divider()

            Button("从菜单栏退出") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, 4)
        .disabled(service.busy)
    }
}
