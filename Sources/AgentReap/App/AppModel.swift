import SwiftUI
import AppKit

enum Page: String, CaseIterable, Identifiable {
    case checkup, tools, rules, guardLog, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .checkup: return "手动体检"
        case .tools: return "AI 工具监控"
        case .rules: return "自动规则"
        case .guardLog: return "防护与记录"
        case .settings: return "设置"
        }
    }

    var sidebarPage: Page { self }

    var symbol: String {
        switch self {
        case .checkup: return "waveform.path.ecg"
        case .tools: return "cpu"
        case .rules: return "slider.horizontal.3"
        case .guardLog: return "checkmark.shield"
        case .settings: return "gearshape"
        }
    }

    static let sidebar: [Page] = [.checkup, .tools, .rules, .guardLog, .settings]
}

@MainActor
@Observable
final class AppModel {
    var page: Page = .checkup
    var health: GuardHealth = GuardService.health()
    var metrics: GuardMetrics = GuardService.loadMetrics()
    var checkup: CheckupReport = .empty
    private var liveBattery: (date: Date, value: BatteryTelemetry?)?
    private var localPowerHistory: [PowerSample] = []

    var batteryTelemetry: BatteryTelemetry? {
        let now = Date()
        var samples: [(date: Date, value: BatteryTelemetry?)] = [
            (checkup.scannedAt, checkup.batteryTelemetry)
        ]
        if let telemetry = metrics.batteryTelemetry,
           (0...(2 * PowerSample.interval)).contains(now.timeIntervalSince(metrics.updated)) {
            samples.append((metrics.updated, telemetry))
        }
        if let liveBattery { samples.append(liveBattery) }
        return samples.max { $0.date < $1.date }?.value
    }

    var powerHistory: [PowerSample] {
        PowerSample.recent((metrics.powerHistory + localPowerHistory).sorted { $0.timestamp < $1.timestamp }, at: Date())
    }

    var scanning: Bool = false
    var selectedIDs: Set<String> = []
    var discoveredTools: [AIToolProfile] = []
    var managedTasks: [TaskViewRecord] = []
    var rulesConfig: RulesConfig = RulesConfig()
    var rulesCorrupted: Bool = false
    var rulesError: String? = nil
    var actionLogs: [ActionLogEntry] = []
    var bannerMessage: String = ""

    // Sheets
    var closeConfirmItems: [CheckupItem] = []
    var closeResults: [CloseOutcome]? = nil
    var ruleDraftItem: CheckupItem? = nil
    var aiDiagnoseItem: CheckupItem? = nil
    var aiDiagnoseResult: AIDiagnosisResult? = nil
    var aiDiagnosing: Bool = false
    private var aiDiagnoseRequestID: UUID? = nil

    private var started = false
    private var timer: Timer?
    private var lastLightweightRefresh: Date = .distantPast
    private var activeObserver: NSObjectProtocol?

    func start() {
        guard !started else { return }
        started = true
        reloadState()
        runManualCheckup()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reloadLightweight() }
        }
        let refreshTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let hasVisibleWindow = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized }
                if !hasVisibleWindow && Date().timeIntervalSince(self.lastLightweightRefresh) < 30 {
                    return
                }
                self.reloadLightweight()
            }
        }
        refreshTimer.tolerance = 1.5
        timer = refreshTimer
    }

    func go(_ target: Page) {
        page = target
        reloadLightweight()
    }

    func reloadState() {
        Task.detached(priority: .userInitiated) {
            let loaded = RuleStore.loadRules()
            await MainActor.run {
                self.rulesConfig = loaded.config
                self.rulesCorrupted = loaded.corrupted
                self.rulesError = loaded.errorMessage
                applyAppearance(loaded.config.appearance)
                self.reloadLightweight()
                self.refreshTools()
            }
        }
    }

    func reloadLightweight() {
        lastLightweightRefresh = Date()
        let lastBatteryRead = max(liveBattery?.date ?? .distantPast, checkup.scannedAt)
        Task.detached(priority: .utility) {
            let inspected = TaskStore.inspectAll()
            let h = GuardService.health(inspected: inspected)
            let m = GuardService.loadMetrics()
            let now = Date()
            let hasRecentGuardReading = m.batteryTelemetry != nil
                && (0...(2 * PowerSample.interval)).contains(now.timeIntervalSince(m.updated))
            let localReading = !hasRecentGuardReading && now.timeIntervalSince(lastBatteryRead) >= PowerSample.interval
                ? (date: now, value: GuardService.batteryTelemetry()) : nil
            let visible = inspected.leases.filter { $0.internalTask != true }
            let t = (visible.filter(\.active) + visible.filter { !$0.active }.prefix(25)).map(TaskViewRecord.init)
            let logs = RuleStore.loadActionLogs()
            await MainActor.run {
                self.health = h
                self.metrics = m
                if let localReading, localReading.date > (self.liveBattery?.date ?? .distantPast) {
                    self.liveBattery = localReading
                    if let watts = localReading.value?.systemWatts {
                        self.localPowerHistory.append(PowerSample(timestamp: localReading.date, watts: watts))
                    }
                    self.localPowerHistory = PowerSample.recent(self.localPowerHistory, at: now)
                }
                self.managedTasks = t
                self.actionLogs = logs
            }
        }
    }

    func runManualCheckup() {
        guard !scanning else { return }
        scanning = true
        let environment = ProcessInfo.processInfo.environment
        let isIsolatedCapture = environment["AGENTREAP_DATA"] != nil && environment["AGENTREAP_UI_CAPTURE"] != nil
        Task.detached(priority: .userInitiated) {
            let report = HealthScanner.runCheckup(sampleWindowSeconds: isIsolatedCapture ? 0.15 : 0.6, includeSockets: !isIsolatedCapture)
            let snap = NativeProcesses.snapshot()
            var cmds: [Int32: String] = [:]
            for p in snap { cmds[p.pid] = NativeProcesses.command(p.pid) }
            let cfg = RuleStore.loadRules().config
            let tools = AIToolCatalog.discover(snapshot: snap, commands: cmds, config: cfg)
            await MainActor.run {
                self.checkup = report
                self.discoveredTools = tools
                self.rulesCorrupted = report.rulesCorrupted
                self.rulesError = report.rulesError
                self.selectedIDs = self.selectedIDs.intersection(
                    Set((report.aiSuspects + report.nonAIHighDrain).filter(\.canSelectToClose).map(\.id))
                )
                self.scanning = false
                self.reloadLightweight()
            }
        }
    }

    func refreshTools() {
        let cfg = rulesConfig
        Task.detached(priority: .utility) {
            let snap = NativeProcesses.snapshot()
            var cmds: [Int32: String] = [:]
            for p in snap { cmds[p.pid] = NativeProcesses.command(p.pid) }
            let tools = AIToolCatalog.discover(snapshot: snap, commands: cmds, config: cfg)
            await MainActor.run {
                self.discoveredTools = tools
            }
        }
    }

    func saveRules(onSuccess: (@MainActor () -> Void)? = nil, _ mutate: @escaping @Sendable (inout RulesConfig) -> Void) {
        if rulesCorrupted {
            bannerMessage = "规则文件已损坏，请先在「自动规则」页重置备份后再修改。"
            return
        }
        Task.detached(priority: .userInitiated) {
            do {
                let saved = try RuleStore.updateRules(mutate)
                await MainActor.run {
                    self.rulesConfig = saved
                    self.rulesCorrupted = false
                    self.rulesError = nil
                    applyAppearance(saved.appearance)
                    self.refreshTools()
                    onSuccess?()
                }
            } catch {
                await MainActor.run {
                    self.bannerMessage = "保存规则失败：\(error.localizedDescription)"
                    self.reloadState()
                }
            }
        }
    }

    func resetCorruptedRules() {
        do {
            try RuleStore.resetCorruptedRules()
            bannerMessage = "已备份损坏的旧规则文件并恢复默认安全配置。"
            reloadState()
        } catch {
            bannerMessage = "重置失败：\(error.localizedDescription)"
        }
    }

    func toggleTool(id: String, enabled: Bool) {
        saveRules { cfg in
            if cfg.monitorAllAITools {
                if enabled {
                    cfg.disabledToolIDs.removeAll { $0 == id }
                } else if !cfg.disabledToolIDs.contains(id) {
                    cfg.disabledToolIDs.append(id)
                }
            } else {
                if enabled {
                    if !cfg.enabledToolIDs.contains(id) { cfg.enabledToolIDs.append(id) }
                } else {
                    cfg.enabledToolIDs.removeAll { $0 == id }
                }
            }
        }
    }

    func setMonitorAll(_ on: Bool) {
        let currentEnabled = discoveredTools.filter(\.enabled).map(\.id)
        saveRules { cfg in
            cfg.monitorAllAITools = on
            if !on && cfg.enabledToolIDs.isEmpty {
                cfg.enabledToolIDs = currentEnabled
            }
        }
    }

    func ignoreItem(_ item: CheckupItem) {
        saveRules(onSuccess: {
            self.selectedIDs.remove(item.id)
            self.bannerMessage = "已忽略「\(item.displayName)」。"
            self.runManualCheckup()
        }) { cfg in
            let pat = item.suggestedKeyword
            if !cfg.ignoredPatterns.contains(where: { $0.pattern.lowercased() == pat.lowercased() }) {
                cfg.ignoredPatterns.append(IgnoredEntry(pattern: pat, note: item.displayName))
            }
        }
    }

    func addCustomRule(_ rule: CustomRule) {
        saveRules(onSuccess: {
            self.bannerMessage = "已新增规则「\(rule.name)」（\(rule.action.title)）。"
        }) { cfg in
            cfg.customRules.insert(rule, at: 0)
        }
    }

    func executeClose(items: [CheckupItem], allowForceKill: Bool) {
        closeConfirmItems = []
        Task.detached(priority: .userInitiated) {
            let outcomes = HealthScanner.close(items: items, allowForceKill: allowForceKill)
            await MainActor.run {
                self.closeResults = outcomes
                self.selectedIDs.removeAll()
                self.reloadLightweight()
                self.runManualCheckup()
            }
        }
    }

    func askAI(about item: CheckupItem) {
        aiDiagnoseRequestID = nil
        aiDiagnoseItem = item
        aiDiagnoseResult = nil
        aiDiagnosing = false
    }

    func sendDiagnosis(_ item: CheckupItem) {
        let reqID = UUID()
        aiDiagnoseRequestID = reqID
        aiDiagnosing = true
        let cliPref = rulesConfig.builtinRedlines.aiAssistCLI
        Task.detached(priority: .userInitiated) {
            let res = AIAssistDiagnoser.diagnose(item: item, preferredCLI: cliPref)
            await MainActor.run {
                guard self.aiDiagnoseRequestID == reqID else { return }
                self.aiDiagnoseResult = res
                self.aiDiagnosing = false
            }
        }
    }

    func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        bannerMessage = "已复制脱敏摘要到剪贴板。"
    }

    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "TailClear 清尾" }) {
            w.makeKeyAndOrderFront(nil)
        }
    }
}
