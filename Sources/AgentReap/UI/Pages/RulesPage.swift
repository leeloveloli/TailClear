import SwiftUI

struct RulesPage: View {
    @Environment(AppModel.self) private var model
    @State private var showNewRuleSheet = false
    @State private var draftName = ""
    @State private var draftKeyword = ""
    @State private var draftScope: RuleScope = .anyProcess
    @State private var draftTrigger: RuleTriggerKind = .sustainedHighCPU
    @State private var draftThreshold: Double = 80
    @State private var draftDuration: Int = 5
    @State private var draftAction: RuleAction = .notifyOnly

    var body: some View {
        PageScroll {
            PageHeader(
                title: "自动规则",
                subtitle: "首次使用时只提醒。自定义规则设为自动关闭时，必须完整匹配进程名或可执行文件路径。"
            )

            if model.rulesCorrupted {
                VStack(alignment: .leading, spacing: 10) {
                    Label("规则文件损坏（已触发安全熔断）", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(Theme.text)
                    Text(model.rulesError ?? "rules.json 无法解析，所有自动关闭动作已暂停，原文件已保留。").font(.caption)
                    Button("备份旧文件并恢复默认安全规则") {
                        model.resetCorruptedRules()
                    }.buttonStyle(.primary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelSurface(Theme.toolbar)
            }

            // Built-in AI redlines
            VStack(alignment: .leading, spacing: 10) {
                Text("后台组件与耗电提醒").font(.title3.weight(.semibold))
                redlineRow(
                    title: "AI 原父进程退出后自动回收孤儿组件",
                    detail: "记录到启动它的 AI 应用退出，且组件独立运行超过 2 分钟后，请求组件退出。",
                    isOn: Binding(get: { model.rulesConfig.builtinRedlines.autoReapOrphanAIHelpers },
                                  set: { val in model.saveRules { $0.builtinRedlines.autoReapOrphanAIHelpers = val } })
                )
                redlineRow(
                    title: "反重力（Antigravity）孤儿插件自动回收",
                    detail: "仅处理命令和目录匹配、没有活跃网络连接且独立运行超过 5 分钟的指定插件。",
                    isOn: Binding(get: { model.rulesConfig.builtinRedlines.autoReapAntigravitySidecars },
                                  set: { val in model.saveRules { $0.builtinRedlines.autoReapAntigravitySidecars = val } })
                )
                redlineRow(
                    title: "持续单核高负载提醒（不自动杀）",
                    detail: "任意进程持续占满 CPU ≥ \(Int(model.rulesConfig.builtinRedlines.cpuThresholdPercent))% 超过 1 分钟即发出提醒。电脑休眠唤醒后重新计时。",
                    isOn: Binding(get: { model.rulesConfig.builtinRedlines.alertSustainedHighCPU },
                                  set: { val in model.saveRules { $0.builtinRedlines.alertSustainedHighCPU = val } })
                )
                redlineRow(
                    title: "长期阻止系统休眠提醒",
                    detail: "应用持有 macOS 休眠锁超过 1 小时即提醒核对，避免合盖或闲置时悄悄把电耗光。",
                    isOn: Binding(get: { model.rulesConfig.builtinRedlines.alertSleepAssertions },
                                  set: { val in model.saveRules { $0.builtinRedlines.alertSleepAssertions = val } })
                )
            }

            // User custom rules
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("我的自定义检测规则（\(model.rulesConfig.customRules.count)）").font(.title3.weight(.semibold))
                    Spacer()
                    Button("新增自定义规则") {
                        draftName = ""
                        draftKeyword = ""
                        draftScope = .anyProcess
                        draftTrigger = .sustainedHighCPU
                        draftThreshold = 80
                        draftDuration = 5
                        draftAction = .notifyOnly
                        showNewRuleSheet = true
                    }.buttonStyle(.primary).controlSize(.small)
                }
                Text("你在手动体检中发现的非 AI 高耗电进程，也可以加到这里定期巡检。").font(.caption).foregroundStyle(Theme.secondary)

                if model.rulesConfig.customRules.isEmpty {
                    Text("暂无自定义规则。你可以在「手动体检」结果里点击任意条目旁的「加入自动规则」，或点击右上角手动新增。")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .panelSurface(Theme.toolbar)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.rulesConfig.customRules) { rule in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(rule.name).font(.headline)
                                        Text(rule.scope.title).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Theme.tint))
                                        Text(rule.action.title).font(.caption2.weight(.semibold))
                                            .foregroundStyle(Theme.secondary)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(Theme.tint))
                                    }
                                    Text(rule.summaryText).font(.caption).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { rule.action },
                                    set: { newAct in
                                        model.saveRules { cfg in
                                            if let idx = cfg.customRules.firstIndex(where: { $0.id == rule.id }) {
                                                cfg.customRules[idx].action = newAct
                                            }
                                        }
                                    }
                                )) {
                                    ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag($0) }
                                }.labelsHidden().frame(width: 105)
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { on in
                                        model.saveRules { cfg in
                                            if let idx = cfg.customRules.firstIndex(where: { $0.id == rule.id }) {
                                                cfg.customRules[idx].enabled = on
                                            }
                                        }
                                    }
                                )).labelsHidden().toggleStyle(.switch)
                                Button(role: .destructive) {
                                    model.saveRules { cfg in cfg.customRules.removeAll { $0.id == rule.id } }
                                } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12)
                            .rowRule()
                        }
                    }
                }
            }

            // Ignored whitelist
            VStack(alignment: .leading, spacing: 10) {
                Text("忽略白名单（\(model.rulesConfig.ignoredPatterns.count)）").font(.title3.weight(.semibold))
                if model.rulesConfig.ignoredPatterns.isEmpty {
                    Text("暂无忽略项。白名单内的进程不会被自动关闭，也不在体检中标红。").font(.caption).foregroundStyle(Theme.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.rulesConfig.ignoredPatterns) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.pattern).font(.subheadline.weight(.medium))
                                    if !entry.note.isEmpty { Text(entry.note).font(.caption2).foregroundStyle(Theme.secondary) }
                                }
                                Spacer()
                                Button("恢复监测") {
                                    model.saveRules { cfg in cfg.ignoredPatterns.removeAll { $0.id == entry.id } }
                                }.buttonStyle(.quiet).controlSize(.small)
                            }
                            .padding(12)
                            .panelSurface()
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showNewRuleSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新增自定义检测规则").font(.title3.bold())
                Form {
                    TextField("规则名称（例如：监控录屏服务）", text: $draftName)
                    TextField("进程名或路径关键词（例如：replayd）", text: $draftKeyword)
                    Picker("适用范围", selection: $draftScope) {
                        ForEach(RuleScope.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("触发条件", selection: $draftTrigger) {
                        ForEach(RuleTriggerKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if draftTrigger == .sustainedHighCPU {
                        Stepper("CPU 阈值：\(Int(draftThreshold))%", value: $draftThreshold, in: 30...400, step: 10)
                    } else if draftTrigger == .highMemoryMB {
                        Stepper("内存阈值：\(Int(draftThreshold)) MB", value: $draftThreshold, in: 256...16384, step: 256)
                    }
                    Stepper("持续时长：\(draftDuration) 分钟", value: $draftDuration, in: 1...240, step: 1)
                    Picker("触发动作", selection: $draftAction) {
                        ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                HStack {
                    Button("取消") { showNewRuleSheet = false }
                    Spacer()
                    Button("保存") {
                        model.addCustomRule(CustomRule(
                            name: draftName.trimmingCharacters(in: .whitespaces),
                            matchKeyword: draftKeyword.trimmingCharacters(in: .whitespaces),
                            scope: draftScope, triggerKind: draftTrigger,
                            thresholdValue: draftThreshold, durationMinutes: draftDuration,
                            action: draftAction, enabled: true
                        ))
                        draftName = ""; draftKeyword = ""; draftAction = .notifyOnly
                        showNewRuleSheet = false
                    }.buttonStyle(.primary)
                    .disabled(draftName.trimmingCharacters(in: .whitespaces).isEmpty || draftKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(24).frame(width: 480)
        }
    }

    private func redlineRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
        .padding(14)
        .panelSurface()
    }
}
