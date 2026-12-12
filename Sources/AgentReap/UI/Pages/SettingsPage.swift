import SwiftUI

struct SettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        PageScroll {
            PageHeader(title: "设置", subtitle: "调整外观、提醒阈值和 AI 诊断方式。")

            VStack(alignment: .leading, spacing: 14) {
                Text("界面与告警阈值").font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 12) {
                    Picker("外观主题", selection: Binding(
                        get: { model.rulesConfig.appearance },
                        set: { val in model.saveRules { $0.appearance = val } }
                    )) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }.pickerStyle(.segmented).frame(width: 280)

                    Stepper("高 CPU 提醒阈值：\(Int(model.rulesConfig.builtinRedlines.cpuThresholdPercent))%（单核）",
                            value: Binding(get: { model.rulesConfig.builtinRedlines.cpuThresholdPercent },
                                           set: { val in model.saveRules { $0.builtinRedlines.cpuThresholdPercent = val } }),
                            in: 40...300, step: 10)

                    Stepper("非 AI 大内存提醒阈值：\(model.rulesConfig.builtinRedlines.memoryThresholdMB) MB",
                            value: Binding(get: { model.rulesConfig.builtinRedlines.memoryThresholdMB },
                                           set: { val in model.saveRules { $0.builtinRedlines.memoryThresholdMB = val } }),
                            in: 512...8192, step: 256)

                    Stepper("整机功耗提醒阈值：\(Int(model.rulesConfig.builtinRedlines.alertSystemWatts)) W",
                            value: Binding(get: { model.rulesConfig.builtinRedlines.alertSystemWatts },
                                           set: { val in model.saveRules { $0.builtinRedlines.alertSystemWatts = val } }),
                            in: 15...90, step: 5)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelSurface()
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("「问 AI 这是什么」辅助诊断入口").font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 10) {
                    Picker("调用方式", selection: Binding(
                        get: { model.rulesConfig.builtinRedlines.aiAssistCLI },
                        set: { val in model.saveRules { $0.builtinRedlines.aiAssistCLI = val } }
                    )) {
                        Text("自动检测本机 CLI（Claude / Codex）").tag("auto")
                        Text("仅使用 Claude CLI").tag("claude")
                        Text("仅使用 Codex CLI").tag("codex")
                        Text("仅生成脱敏摘要（手动复制）").tag("copy-only")
                    }.frame(width: 340)
                    Text("日常体检在本机完成。选择 Claude 或 Codex 后，你可以先查看摘要，再决定是否交给该工具。工具可能联网并使用你的额度。")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelSurface()
            }

            Text("TailClear 清尾  \(NativeCLI.version)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
