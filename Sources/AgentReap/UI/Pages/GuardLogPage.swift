import SwiftUI
import ServiceManagement
@preconcurrency import UserNotifications

struct GuardLogPage: View {
    @Environment(AppModel.self) private var model
    @State private var actionNotice = ""
    @State private var notificationsAllowed = false

    var body: some View {
        PageScroll {
            PageHeader(
                title: "防护状态与处理记录",
                subtitle: "核对后台守护是否真正生效、谁在阻止系统休眠，以及每一次关闭与核验回执。"
            )

            // Daemon health card
            HStack(spacing: 16) {
                StatusDot(color: model.health.healthy ? Theme.safe : Theme.warning)
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.health.detail).font(.headline)
                    Text("系统权限：\(model.health.backgroundPermission) · 最近心跳：\(model.health.lastCheck?.formatted(date: .omitted, time: .standard) ?? "尚未上报")")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button("启动守护") {
                    Task.detached { try? GuardService.ensure(); await MainActor.run { model.reloadLightweight() } }
                }.buttonStyle(.quiet)
                Button("系统后台授权") {
                    Task {
                        do { try GuardService.registerBackground() } catch { actionNotice = error.localizedDescription }
                        SMAppService.openSystemSettingsLoginItems()
                        model.reloadLightweight()
                    }
                }.buttonStyle(.primary)
            }
            .padding(18)
            .panelSurface()

            if !actionNotice.isEmpty {
                Text(actionNotice).font(.caption).foregroundStyle(Theme.secondary)
            }

            if !notificationsAllowed {
                HStack {
                    Text("系统通知未开启，高负载与休眠锁弹窗将无法弹出（仍可在本页查看）。").font(.caption).foregroundStyle(Theme.secondary)
                    Spacer()
                    Button("允许通知") {
                        Task {
                            notificationsAllowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                        }
                    }.buttonStyle(.quiet).controlSize(.small)
                }
                .padding(12)
                .panelSurface(Theme.toolbar)
            }

            // Sleep assertions
            if !model.metrics.sleepAssertions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前正在阻止电脑自动休眠（\(model.metrics.sleepAssertions.count)）").font(.title3.weight(.semibold))
                    ForEach(model.metrics.sleepAssertions, id: \.self) { line in
                        Text(line).font(.caption.monospaced()).textSelection(.enabled)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .panelSurface()
                    }
                }
            }

            // Action & verification logs
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("处理与核验记录（最近 \(model.actionLogs.count) 条）").font(.title3.weight(.semibold))
                    Spacer()
                    Button("刷新") { model.reloadLightweight() }.buttonStyle(.quiet).controlSize(.small)
                }
                if model.actionLogs.isEmpty {
                    Text("还没有关闭或拦截记录。每一次手动关闭、自动红线清理或防互杀熔断，都会在这里留下核验回执。")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .panelSurface(Theme.toolbar)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.actionLogs.prefix(60)) { log in
                            HStack(alignment: .top, spacing: 12) {
                                StatusDot(color: log.outcome.contains("退出") ? Theme.safe : Theme.warning)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text("\(log.processName)（PID \(log.pid)）").font(.headline)
                                        Text(log.source).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Theme.tint))
                                        Text(log.outcome).font(.caption2.weight(.semibold))
                                            .foregroundStyle(Theme.secondary)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(Theme.tint.opacity(0.7)))
                                    }
                                    Text("规则：\(log.ruleName) · \(log.detail)").font(.caption).foregroundStyle(Theme.secondary)
                                    Text(log.timestamp.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                if log.memoryBytes > 0 {
                                    Text("释放约 \(Fmt.bytes(Int64(log.memoryBytes)))").font(.caption).monospacedDigit().foregroundStyle(Theme.text)
                                }
                            }
                            .padding(.vertical, 12)
                            .rowRule()
                        }
                    }
                }
            }
        }
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }
    }
}
