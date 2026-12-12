import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AppMark(size: 22)
                Text("TailClear 清尾").font(.headline)
                Spacer()
                StatusDot(color: model.health.healthy ? Theme.safe : Theme.warning)
            }

            Text(model.health.detail).font(.caption).foregroundStyle(Theme.muted)

            HStack {
                reading("当前能耗", model.batteryTelemetry?.systemWatts.map { String(format: "%.1f W", $0) })
                Spacer(minLength: 12)
                reading(model.batteryTelemetry?.isPluggedIn == true ? "拔电预计可用" : "预计可用时长",
                        model.batteryTelemetry?.estimatedMinutes.map(runtimeText))
            }
            .padding(12)
            .panelSurface()

            HStack(spacing: 12) {
                reading("疑似 AI 残留", String(model.checkup.aiSuspects.count))
                Spacer(minLength: 0)
                reading("高耗电非 AI", String(model.checkup.nonAIHighDrain.count))
                Spacer(minLength: 0)
                reading("受管理任务", String(model.health.taskCount))
            }
            .padding(.horizontal, 4)

            HStack(spacing: 8) {
                Button("打开手动体检") {
                    model.go(.checkup)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.primary)
                Button(model.scanning ? "体检中…" : "立即体检") {
                    model.runManualCheckup()
                }
                .buttonStyle(.quiet)
                .disabled(model.scanning)
            }

            Button("退出界面") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
                .rowRule()
        }
        .foregroundStyle(Theme.text)
        .padding(16)
        .frame(width: 320)
        .background(Theme.bg)
    }

    private func reading(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Text(value ?? "—").font(.system(size: 16, weight: .semibold)).monospacedDigit()
        }
    }
}
