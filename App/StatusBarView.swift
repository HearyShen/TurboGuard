import SwiftUI

struct StatusBarView: View {
    @ObservedObject var service: TurboGuardService

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(service.state.kextLoaded ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.state.kextLoaded ? "睿频已禁用" : "睿频开启")
                        .font(.system(size: 13, weight: .medium))
                    Text("\(service.state.cpu) · \(service.lastMessage)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 8)

            Divider()

            Button("重新禁用睿频") {
                Task { await service.send("reload") }
            }
            .keyboardShortcut("R", modifiers: .command)
            Button("恢复睿频") {
                Task { await service.send("enable") }
            }

            Divider()

            Toggle("开机自动禁用", isOn: Binding(
                get: { service.state.autoBoot },
                set: { v in Task { await service.send(v ? "set-autoboot on" : "set-autoboot off") } }
            ))
            Toggle("唤醒后自动禁用", isOn: Binding(
                get: { service.state.autoWake },
                set: { v in Task { await service.send(v ? "set-autowake on" : "set-autowake off") } }
            ))

            Divider()

            Button("查看日志…") { service.openLog() }
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .padding(.horizontal, 4)
        .disabled(service.busy)
    }
}
