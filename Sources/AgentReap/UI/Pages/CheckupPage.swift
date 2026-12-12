import SwiftUI

struct CheckupPage: View {
    @Environment(AppModel.self) private var model
    @State private var allowForceKill = false
    @State private var showProtected = false
    let contentWidth: CGFloat
    let windowWidth: CGFloat
    let scrolls: Bool

    private var inset: CGFloat { windowWidth >= 1190 ? 36 : 24 }
    private var pageWidth: CGFloat { contentWidth - 2 * inset }

    private var selectableItems: [CheckupItem] {
        (model.checkup.aiSuspects + model.checkup.nonAIHighDrain).filter(\.canSelectToClose)
    }

    private var selectedItems: [CheckupItem] {
        selectableItems.filter { model.selectedIDs.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageScroll(inset: inset, scrolls: scrolls) {
                PageHeader(title: "手动体检", subtitle: "查看当前能耗、预计可用时长和待处理进程。") {
                    scanAction
                }
                if model.rulesCorrupted { corruptionBanner }
                if !model.bannerMessage.isEmpty {
                    HStack {
                        Image(systemName: "info.circle")
                        Text(model.bannerMessage).font(.subheadline)
                        Spacer()
                        Button("知道了") { model.bannerMessage = "" }.buttonStyle(.quiet)
                    }
                    .padding(12)
                    .panelSurface(Theme.toolbar)
                }
                dashboard
                selectionBar
                results
            }
            protectedGroup
                .padding(.horizontal, inset)
                .padding(.top, 8)
                .padding(.bottom, 24)
        }
        // Close confirmation sheet
        .sheet(isPresented: Binding(get: { !model.closeConfirmItems.isEmpty }, set: { if !$0 { model.closeConfirmItems = [] } })) {
            closeConfirmSheet
        }
        // Close results sheet
        .sheet(isPresented: Binding(get: { model.closeResults != nil }, set: { if !$0 { model.closeResults = nil } })) {
            closeResultSheet
        }
        // Add to rule sheet
        .sheet(item: Binding(get: { model.ruleDraftItem }, set: { model.ruleDraftItem = $0 })) { item in
            AddRuleSheet(item: item) { newRule in
                model.addCustomRule(newRule)
                model.ruleDraftItem = nil
            } onCancel: {
                model.ruleDraftItem = nil
            }
        }
        // Ask AI sheet
        .sheet(item: Binding(get: { model.aiDiagnoseItem }, set: { model.aiDiagnoseItem = $0 })) { item in
            AIDiagnoseSheet(item: item)
        }
    }

    private var scanAction: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                model.runManualCheckup()
            } label: {
                Label(model.scanning ? "正在体检…" : "立即体检", systemImage: "viewfinder")
                    .frame(minWidth: 103, minHeight: 38)
            }
            .buttonStyle(.primary)
            .disabled(model.scanning)

            Text(model.checkup.scannedAt == .distantPast ? "尚未完成体检" :
                 "上次体检 · \(model.checkup.scannedAt.formatted(date: .omitted, time: .standard))")
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
        }
        .fixedSize()
    }

    private var corruptionBanner: some View {
        HStack(spacing: 12) {
            StatusDot(color: Theme.risk)
            VStack(alignment: .leading, spacing: 4) {
                Text("规则文件损坏，已暂停自动关闭").font(.headline)
                Text(model.rulesError ?? "可前往「自动规则」备份原文件并恢复默认配置。")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button("前往修复") { model.go(.rules) }.buttonStyle(.quiet)
        }
        .padding(12)
        .panelSurface(Theme.toolbar)
    }

    private var dashboard: some View {
        let telemetry = model.batteryTelemetry
        let history = model.powerHistory
        return Group {
            if pageWidth >= 620 {
                HStack(alignment: .top, spacing: 16) {
                    powerCard(telemetry, history: history)
                        .frame(width: (pageWidth - 16) * 1.12 / 2.12)
                    runtimeCard(telemetry)
                }
            } else {
                VStack(spacing: 12) {
                    powerCard(telemetry, history: history)
                    runtimeCard(telemetry)
                }
            }
        }
    }

    private func powerCard(_ telemetry: BatteryTelemetry?, history: [PowerSample]) -> some View {
        let watts = telemetry?.systemWatts
        let highLoad = watts.map { $0 >= model.rulesConfig.builtinRedlines.alertSystemWatts } ?? false
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                metricTitle("当前能耗", symbol: "bolt")
                Spacer()
                HStack(spacing: 4) {
                    StatusDot(color: watts == nil ? Theme.muted : highLoad ? Theme.warning : Theme.safe)
                    Text(watts == nil ? "功耗不可用" : highLoad ? "高负载" : "实时采样")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Theme.tint, in: Capsule())
            }
            HStack(alignment: .bottom, spacing: windowWidth >= 1190 ? 24 : 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        metricNumber(watts.map { String(format: "%.1f", $0) } ?? "—")
                        metricUnit("W")
                    }
                    .accessibilityLabel("当前能耗 \(watts.map { String(format: "%.1f 瓦", $0) } ?? "不可用")")
                    if let telemetry {
                        Label(powerSource(telemetry), systemImage: telemetry.isPluggedIn ? "powerplug" : "battery.75percent")
                    } else {
                        Text("电池数据不可用")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize()
                Rectangle().fill(Theme.border).frame(width: 1, height: 80)
                PowerSparkline(history: history)
            }
        }
        .padding(.horizontal, windowWidth >= 1190 ? 24 : 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 188, alignment: .topLeading)
        .panelSurface()
    }

    private func runtimeCard(_ telemetry: BatteryTelemetry?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            metricTitle("预计可用时长", symbol: "clock")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let minutes = telemetry?.estimatedMinutes {
                    metricNumber(String(minutes / 60))
                    metricUnit("小时").padding(.trailing, 6)
                    metricNumber(String(minutes % 60))
                    metricUnit("分")
                } else {
                    metricNumber("—")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(telemetry?.estimatedMinutes.map(runtimeText) ?? "预计可用时长不可用")
            VStack(alignment: .leading, spacing: 3) {
                let energy = telemetry?.remainingWh.map { String(format: "%.1f Wh", $0) }
                let context = telemetry?.isPluggedIn == true ? "按当前功耗估算拔电续航" : "当前电池供电时长"
                Text(energy.map { "剩余 \($0) · \(context)" } ?? "剩余电量数据不可用")
                    .foregroundStyle(Theme.muted)
                if let minutes = telemetry?.lightLoadMinutes {
                    Text("轻载 12 W 约 ") + Text(runtimeText(minutes)).fontWeight(.semibold)
                }
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, windowWidth >= 1190 ? 24 : 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 188, alignment: .topLeading)
        .panelSurface()
    }

    private func metricTitle(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 14, weight: .semibold))
            .frame(minHeight: 22)
    }

    private func metricNumber(_ text: String) -> some View {
        let size: CGFloat = windowWidth >= 1190 ? 64 : pageWidth < 380 ? 46 : 54
        return Text(text).font(.system(size: size, weight: .semibold)).monospacedDigit().tracking(-2.5)
            .foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func metricUnit(_ text: String) -> some View {
        Text(text).font(.system(size: 19)).foregroundStyle(Theme.secondary).fixedSize()
    }

    private func powerSource(_ telemetry: BatteryTelemetry) -> String {
        let source = telemetry.isPluggedIn ? (telemetry.isCharging ? "插电充电中" : "已接电源") : "电池供电"
        return telemetry.batteryPercent.map { "\(source) · 电量 \($0)%" } ?? source
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Label("已勾选 \(selectedItems.count) 项", systemImage: "checkmark.square")
                .font(.system(size: 13, weight: .semibold))
            Rectangle().fill(Theme.border).frame(width: 1, height: 18)
            let confirmed = model.checkup.aiSuspects.filter { $0.confidence == .confirmed && $0.canSelectToClose }
            Button("全选已确认 AI 残留") {
                model.selectedIDs.formUnion(confirmed.map(\.id))
            }
            .buttonStyle(.quiet).disabled(confirmed.isEmpty)
            if !selectedItems.isEmpty {
                Button("清空") { model.selectedIDs.removeAll() }.buttonStyle(.quiet)
            }
            Spacer(minLength: 0)
            Button("关闭已选（\(selectedItems.count)）") {
                allowForceKill = false
                model.closeConfirmItems = selectedItems
            }
            .buttonStyle(.primary)
            .disabled(selectedItems.isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
        .panelSurface(Theme.toolbar)
    }

    private var results: some View {
        let ai = sectionBlock(
            title: "疑似 AI 残留", subtitle: "已退出的 AI 工具可能留下这些进程。", symbol: "cpu",
            items: model.checkup.aiSuspects, emptyText: "暂未发现疑似 AI 残留进程。"
        )
        let nonAI = sectionBlock(
            title: "高耗电 / 异常非 AI 进程", subtitle: "默认仅提醒，可加入规则持续观察。", symbol: "bolt",
            items: model.checkup.nonAIHighDrain, emptyText: "暂未发现明显的高耗电非 AI 进程。"
        )
        return Group {
            if windowWidth >= 960 {
                let gap: CGFloat = windowWidth >= 1190 ? 24 : 16
                HStack(alignment: .top, spacing: 0) {
                    ai.padding(.trailing, gap).frame(width: pageWidth * 0.6, alignment: .leading)
                    nonAI.padding(.leading, gap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Theme.border).frame(width: 1)
                        }
                }
                .frame(minHeight: 400, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 20) { ai; nonAI }
            }
        }
    }

    private func sectionBlock(title: String, subtitle: String, symbol: String, items: [CheckupItem], emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Theme.secondary).frame(width: 16, height: 21)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 17, weight: .semibold))
                        CountBadge(count: items.count)
                    }
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            .frame(minHeight: 48, alignment: .topLeading)

            if items.isEmpty {
                Text(emptyText).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .rowRule()
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        CheckupItemCard(
                            item: item,
                            selected: model.selectedIDs.contains(item.id),
                            onToggleSelect: {
                                if model.selectedIDs.contains(item.id) { model.selectedIDs.remove(item.id) }
                                else { model.selectedIDs.insert(item.id) }
                            },
                            onAddRule: { model.ruleDraftItem = item },
                            onIgnore: { model.ignoreItem(item) },
                            onAskAI: { model.askAI(about: item) }
                        )
                        .rowRule()
                    }
                }
            }
        }
    }

    private var protectedGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showProtected.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield")
                    Text("正常运行与受保护").fontWeight(.semibold)
                    CountBadge(count: model.checkup.normalProtected.count)
                    Text("正在使用、系统核心或已忽略").font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    Image(systemName: showProtected ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showProtected ? "已展开" : "已收拢")

            if showProtected {
                if model.checkup.normalProtected.isEmpty {
                    Text("暂无受保护或免检条目。").font(.caption).foregroundStyle(Theme.muted)
                        .padding(12)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.checkup.normalProtected) { item in
                                CheckupItemCard(item: item, selected: false, onToggleSelect: {}, onAddRule: nil,
                                                onIgnore: nil, onAskAI: { model.askAI(about: item) })
                                    .rowRule()
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .frame(maxHeight: 220)
                }
            }
        }
        .panelSurface(Theme.toolbar)
    }

    private var closeConfirmSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("确认关闭选中的 \(model.closeConfirmItems.count) 个进程？").font(.title2.bold())
            Text("系统会先逐一核对进程出生身份（防止误伤新进程），发送温和退出信号并确认真正消失。已保存到硬盘的文件不会受影响，但进程内存中未保存的状态不可恢复。")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.closeConfirmItems) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName).font(.subheadline.weight(.semibold))
                                Text("PID \(item.pid) · \(Fmt.bytes(Int64(item.memoryBytes))) · \(item.riskLevel.label)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.confidence.badgeText).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Theme.tint))
                        }
                        .padding(10)
                        .panelSurface(radius: 8)
                    }
                }
            }.frame(maxHeight: 240)
            Toggle("若温和退出 2.5 秒无响应，允许强制结束（SIGKILL）", isOn: $allowForceKill)
                .font(.subheadline)
            HStack {
                Button("取消") { model.closeConfirmItems = [] }
                Spacer()
                Button("确认关闭") {
                    model.executeClose(items: model.closeConfirmItems, allowForceKill: allowForceKill)
                }
                .buttonStyle(.primary)
            }
        }
        .padding(24).frame(width: 520)
    }

    private var closeResultSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("关闭结果核验回执").font(.title2.bold())
            if let results = model.closeResults {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(results) { r in
                            HStack(alignment: .top, spacing: 10) {
                                StatusDot(color: r.exited ? Theme.safe : Theme.warning).padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(r.displayName)（PID \(r.pid)）").font(.subheadline.weight(.semibold))
                                    Text(r.message).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .panelSurface(radius: 8)
                        }
                    }
                }.frame(maxHeight: 260)
            }
            HStack {
                Spacer()
                Button("完成") { model.closeResults = nil }.buttonStyle(.primary)
            }
        }
        .padding(24).frame(width: 480)
    }
}

private struct PowerSparkline: View {
    let history: [PowerSample]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(history.count >= 2 ? "近 30 分钟功耗" : "近 30 分钟 · 采样不足")
                .font(.system(size: 11))
            Canvas { context, size in
                let width = max(0, size.width - 4)
                let height = size.height - 4
                let grid = Path { path in
                    for fraction in [0.0, 0.5, 1.0] {
                        let y = height * fraction + 2
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                context.stroke(grid, with: .color(Theme.chartGrid), lineWidth: 1)

                guard history.count >= 2 else {
                    let baseline = Path { path in
                        path.move(to: CGPoint(x: 0, y: height / 2 + 2))
                        path.addLine(to: CGPoint(x: size.width, y: height / 2 + 2))
                    }
                    context.stroke(baseline, with: .color(Theme.muted), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    return
                }
                let now = Date()
                let low = history.map(\.watts).min() ?? 0
                let high = history.map(\.watts).max() ?? 0
                let spread = max(2, high - low)
                let midpoint = (low + high) / 2
                let points = history.map { sample in
                    let age = max(0, now.timeIntervalSince(sample.timestamp))
                    let x = max(0, 1 - age / PowerSample.historyDuration)
                    let y = 0.5 - (sample.watts - midpoint) / spread * 0.9
                    return CGPoint(x: width * x + 2, y: height * y + 2)
                }
                let line = Path { path in
                    path.move(to: points[0])
                    for index in points.indices.dropFirst() {
                        if history[index].timestamp.timeIntervalSince(history[index - 1].timestamp) <= 3 * PowerSample.interval {
                            path.addLine(to: points[index])
                        } else {
                            path.move(to: points[index])
                        }
                    }
                }
                context.stroke(line, with: .color(Theme.text), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
                if let last = points.last {
                    context.fill(Path(ellipseIn: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)), with: .color(Theme.text))
                }
            }
            .frame(height: 48)
            HStack {
                Text("30 分钟前")
                Spacer(minLength: 4)
                Text("现在")
            }
            .font(.system(size: 10.5))
        }
        .foregroundStyle(Theme.muted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(history.count >= 2 ? "近 30 分钟功耗曲线，\(history.count) 个读数" : "近 30 分钟功耗采样不足")
    }
}

private struct CheckupItemCard: View {
    let item: CheckupItem
    let selected: Bool
    let onToggleSelect: () -> Void
    let onAddRule: (() -> Void)?
    let onIgnore: (() -> Void)?
    let onAskAI: () -> Void

    private var riskColor: Color {
        switch item.riskLevel {
        case .low: return Theme.safe
        case .medium: return Theme.warning
        case .high: return Theme.risk
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if item.canSelectToClose {
                Button(action: onToggleSelect) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain).foregroundStyle(selected ? Theme.text : Theme.muted)
                .accessibilityLabel("勾选 \(item.displayName)")
                .accessibilityValue(selected ? "已勾选" : "未勾选")
            } else {
                Image(systemName: item.bucket == .normalProtected ? "shield" : "eye")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        processName.fixedSize()
                        Spacer(minLength: 8)
                        processTags
                    }
                    VStack(alignment: .leading, spacing: 2) { processName; processTags }
                }
                Text("PID \(item.pid)  ·  \(String(format: "%.1f%% CPU", item.cpuPercent))  ·  \(Fmt.bytes(Int64(item.memoryBytes)))  ·  \(Fmt.duration(item.elapsedSeconds))")
                    .monospacedDigit().font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                Text(item.sanitizedPath)
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle).help(item.sanitizedPath)

                VStack(alignment: .leading, spacing: 2) {
                    explanation("它是谁", item.whatIsIt)
                    explanation("嫌疑原因", item.whySuspect)
                    explanation("关闭建议", item.riskAdvice)
                }
                .font(.system(size: 12))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { actions }
                    VStack(alignment: .leading, spacing: 4) { actions }
                }
                .buttonStyle(QuietButtonStyle(compact: true))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }

    private var processName: some View {
        Text(item.displayName).font(.system(size: 14, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var processTags: some View {
        HStack(spacing: 5) {
            Text(item.confidence.badgeText)
            StatusDot(color: riskColor)
            Text(item.riskLevel.label)
        }
        .font(.system(size: 11)).foregroundStyle(Theme.muted)
        .fixedSize()
    }

    private func explanation(_ label: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).fontWeight(.semibold).frame(width: 48, alignment: .leading)
            Text(detail).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var actions: some View {
        Button("问 AI 这是什么", action: onAskAI).fixedSize()
        if let onAddRule { Button("加入自动规则", action: onAddRule).fixedSize() }
        if let onIgnore { Button("忽略（白名单）", action: onIgnore).fixedSize() }
    }
}

private struct AddRuleSheet: View {
    let item: CheckupItem
    let onSave: (CustomRule) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var keyword: String
    @State private var scope: RuleScope
    @State private var triggerKind: RuleTriggerKind
    @State private var threshold: Double
    @State private var durationMinutes: Int
    @State private var action: RuleAction = .notifyOnly

    init(item: CheckupItem, onSave: @escaping (CustomRule) -> Void, onCancel: @escaping () -> Void) {
        self.item = item
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: "监测 \(item.displayName)")
        _keyword = State(initialValue: item.suggestedKeyword)
        _scope = State(initialValue: item.bucket == .aiSuspect ? .aiOnly : .anyProcess)
        if item.holdsSleepLock {
            _triggerKind = State(initialValue: .sleepLock)
            _threshold = State(initialValue: 80)
            _durationMinutes = State(initialValue: 30)
        } else if item.cpuPercent >= 50 {
            _triggerKind = State(initialValue: .sustainedHighCPU)
            _threshold = State(initialValue: 80)
            _durationMinutes = State(initialValue: 5)
        } else if item.isOrphan {
            _triggerKind = State(initialValue: .parentExited)
            _threshold = State(initialValue: 80)
            _durationMinutes = State(initialValue: 5)
        } else {
            _triggerKind = State(initialValue: .highMemoryMB)
            _threshold = State(initialValue: max(512, Double(item.memoryBytes / (1024 * 1024))))
            _durationMinutes = State(initialValue: 10)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("把「\(item.displayName)」加入自动检测规则").font(.title3.bold())
            Text("默认采用「仅提醒」模式以保证安全；观察几次确认不会误伤后，你随时可以在「自动规则」页切换为自动关闭。")
                .font(.caption).foregroundStyle(.secondary)

            Form {
                TextField("规则名称", text: $name)
                TextField("匹配关键词（进程名或路径片段）", text: $keyword)
                Picker("适用范围", selection: $scope) {
                    ForEach(RuleScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("触发条件", selection: $triggerKind) {
                    ForEach(RuleTriggerKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if triggerKind == .sustainedHighCPU {
                    Stepper("CPU 阈值：\(Int(threshold))%（单核）", value: $threshold, in: 30...400, step: 10)
                } else if triggerKind == .highMemoryMB {
                    Stepper("内存阈值：\(Int(threshold)) MB", value: $threshold, in: 256...16384, step: 256)
                }
                Stepper("持续时长：\(durationMinutes) 分钟", value: $durationMinutes, in: 1...240, step: 1)
                Picker("触发动作", selection: $action) {
                    ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }

            if action == .autoClose {
                Text("自动关闭须完整匹配进程名或可执行文件路径。同名进程都可能收到退出请求。").font(.caption).foregroundStyle(Theme.secondary)
            }

            HStack {
                Button("取消", action: onCancel)
                Spacer()
                Button("保存规则") {
                    onSave(CustomRule(
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        matchKeyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
                        scope: scope, triggerKind: triggerKind,
                        thresholdValue: threshold, durationMinutes: durationMinutes,
                        action: action, enabled: true
                    ))
                }
                .buttonStyle(.primary)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || keyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24).frame(width: 500)
    }
}

private struct AIDiagnoseSheet: View {
    @Environment(AppModel.self) private var model
    let item: CheckupItem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("AI 辅助诊断：\(item.displayName)").font(.title3.bold())
                Spacer()
                if let cli = model.aiDiagnoseResult?.usedCLI {
                    Text("已调用 \(cli)").font(.caption).padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Theme.tint))
                }
            }
            Text("下方摘要包含已知程序名、资源用量和连接状态。所选工具会沿用本机账号和权限，可能联网并消耗额度。")
                .font(.caption).foregroundStyle(.secondary)

            if model.aiDiagnosing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在分析这个进程…")
                }
                .padding(.vertical, 20)
            } else if let res = model.aiDiagnoseResult {
                ScrollView {
                    Text(res.answerText)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .panelSurface()
                }.frame(maxHeight: 280)

                HStack {
                    Button("复制脱敏摘要（可贴给任意 AI）") {
                        model.copyToPasteboard(res.redactedPrompt)
                    }.buttonStyle(.quiet)
                    Spacer()
                    Button("关闭") { model.aiDiagnoseItem = nil }.buttonStyle(.primary)
                }
            } else {
                let prompt = AIAssistDiagnoser.buildRedactedSummary(for: item)
                ScrollView {
                    Text(prompt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 300)
                HStack {
                    Button("关闭") { model.aiDiagnoseItem = nil }
                    Button("复制摘要") { model.copyToPasteboard(prompt) }
                    Spacer()
                    if let tool = AIAssistDiagnoser.resolveCLI(preferred: model.rulesConfig.builtinRedlines.aiAssistCLI) {
                        Button("发送给 \(tool.name)") { model.sendDiagnosis(item) }.buttonStyle(.primary)
                    }
                }
            }
        }
        .padding(24).frame(width: 560)
    }
}
