import SwiftUI

struct ToolsPage: View {
    @Environment(AppModel.self) private var model
    @State private var chosenStopTask: TaskViewRecord?
    @State private var keepTask: TaskViewRecord?
    @State private var retainReason = ""

    var body: some View {
        PageScroll {
            PageHeader(
                title: "AI 工具监控",
                subtitle: "查看已识别的终端和桌面 AI 工具，并选择要监测的工具。"
            )

            // Master switch card
            HStack(spacing: 16) {
                Image(systemName: "cpu")
                    .font(.system(size: 17)).foregroundStyle(Theme.text)
                VStack(alignment: .leading, spacing: 4) {
                    Text("自动监测电脑里的全部 AI 工具").font(.headline)
                    Text("开启后自动监测已识别的 AI 工具。可以单独关闭某个工具的监测。")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.rulesConfig.monitorAllAITools },
                    set: { model.setMonitorAll($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            .padding(18)
            .panelSurface()

            // Discovered AI tools list
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("已发现的 AI 工具（\(model.discoveredTools.count)）").font(.title3.weight(.semibold))
                    Spacer()
                    Button("刷新识别") { model.refreshTools() }.buttonStyle(.quiet).controlSize(.small)
                }
                if model.discoveredTools.isEmpty {
                    Text("尚未在常见位置发现 AI 工具。").foregroundStyle(Theme.secondary).padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.discoveredTools) { tool in
                            HStack(spacing: 12) {
                                StatusDot(color: tool.running ? Theme.safe : Theme.muted)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(tool.name).font(.headline)
                                        ForEach(tool.surfaces, id: \.self) { s in
                                            Text(s).font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Theme.tint))
                                        }
                                        if !tool.defaultAutoSafe {
                                            Text("默认保守观察").font(.caption2)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Theme.tint))
                                        }
                                    }
                                    Text(tool.running
                                         ? "运行中 · \(tool.processCount) 个进程 · 内存 \(Fmt.bytes(Int64(tool.memoryBytes)))"
                                         : (tool.matchedBundles.isEmpty ? "已安装（当前未运行）" : "已安装：\(tool.matchedBundles.joined(separator: "、"))"))
                                        .font(.caption).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { tool.enabled },
                                    set: { model.toggleTool(id: tool.id, enabled: $0) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                            .padding(.vertical, 12)
                            .rowRule()
                        }
                    }
                }
            }

            // Managed CLI / ai-task leases
            VStack(alignment: .leading, spacing: 10) {
                Text("已登记的受管理任务（CLI / ai-task）").font(.title3.weight(.semibold))
                Text("用 ai-task 启动的临时任务结束或超时后，清尾会回收能确认归属的子进程。")
                    .font(.caption).foregroundStyle(Theme.secondary)

                if model.managedTasks.isEmpty {
                    Text("当前没有登记中的临时任务记录。").font(.subheadline).foregroundStyle(Theme.secondary)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .panelSurface(Theme.toolbar)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.managedTasks) { task in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(task.label).font(.headline)
                                    Text("\(task.cwd) · \(task.pids.count) 个已观察进程 · \(task.detail)").font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                                    if let reason = task.reason {
                                        Text("保留原因：\(reason)").font(.caption2).foregroundStyle(Theme.text)
                                    }
                                }
                                Spacer()
                                Text(taskStateLabel(task)).font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Capsule().fill(Theme.tint))
                                if task.finished == nil {
                                    Button(task.retained ? "保留中" : "保留") {
                                        keepTask = task; retainReason = task.reason ?? ""
                                    }.buttonStyle(.quiet).controlSize(.small).disabled(task.state != "running")
                                    Button("结束") { chosenStopTask = task }
                                        .buttonStyle(.quiet).controlSize(.small)
                                }
                            }
                            .padding(.vertical, 12)
                            .rowRule()
                        }
                    }
                }
            }
        }
        .confirmationDialog("结束这个受管理任务及其全部临时子进程？", isPresented: Binding(get: { chosenStopTask != nil }, set: { if !$0 { chosenStopTask = nil } })) {
            if let t = chosenStopTask {
                Button("结束 \(t.label)", role: .destructive) {
                    Task {
                        do {
                            let finished = try await Task.detached { try TaskCollector.stop(t.id) }.value
                            if !finished { model.bannerMessage = "未能确认任务全部退出，请检查任务状态。" }
                        } catch {
                            model.bannerMessage = "无法结束任务：\(error.localizedDescription)"
                        }
                        model.reloadLightweight()
                    }
                    chosenStopTask = nil
                }
            }
        }
        .sheet(item: $keepTask) { task in
            VStack(alignment: .leading, spacing: 14) {
                Text("保留为常驻任务").font(.title3.bold())
                Text("保留后将取消原有时限与自动回收，请注明用途：").font(.caption).foregroundStyle(.secondary)
                TextField("例如：正在调试的本地服务", text: $retainReason).textFieldStyle(.roundedBorder)
                HStack {
                    Button("取消") { keepTask = nil }
                    Spacer()
                    Button("确认保留") {
                        do {
                            try TaskStore.retain(task.id, reason: retainReason)
                        } catch {
                            model.bannerMessage = "无法保留任务：\(error.localizedDescription)"
                        }
                        keepTask = nil
                        model.reloadLightweight()
                    }.buttonStyle(.primary).disabled(retainReason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(24).frame(width: 420)
        }
    }

    private func taskStateLabel(_ t: TaskViewRecord) -> String {
        if t.retained { return "已保留" }
        switch t.state {
        case "finished": return "已回收"
        case "stopping": return "回收中"
        case "needsAttention": return "需人工核对"
        default: return "运行中"
        }
    }
}
