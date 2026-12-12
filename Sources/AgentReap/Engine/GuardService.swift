import Foundation
import Darwin
import ProcessNative
import ServiceManagement
@preconcurrency import UserNotifications
import IOKit

struct GuardHeartbeat: Codable {
    var schema = 1
    var pid: Int32
    var birth: UInt64
    var boot: String
    var monotonic: UInt64
    var updated: Date
    var activeTasks: Int
    var sampleMS: Double
    var launchdManaged: Bool?
}

struct GuardHealth: Codable {
    var healthy: Bool
    var running: Bool
    var backgroundPermission: String
    var lastCheck: Date?
    var taskCount: Int
    var detail: String
    var unreadableRecords: Int
    var backgroundRunning: Bool
    var rulesCorrupted: Bool?
}

struct LoadItem: Codable, Identifiable {
    var id: String, name: String
    var cpu: Double, rss: UInt64
}

struct BatteryTelemetry: Codable {
    var systemWatts: Double?
    var batteryPercent: Int?
    var isPluggedIn: Bool
    var isCharging: Bool
    var remainingWh: Double?
    var estimatedMinutes: Int?
    var lightLoadMinutes: Int?

    init(properties: [String: Any]) {
        let power = properties["PowerTelemetryData"] as? [String: Any]
        let watts = (power?["SystemLoad"] as? NSNumber)?.doubleValue ?? 0
        systemWatts = (0..<1_000_000).contains(watts) && watts > 0 ? watts / 1000 : nil
        let percent = (properties["CurrentCapacity"] as? NSNumber)?.intValue
        batteryPercent = percent.flatMap { (0...100).contains($0) ? $0 : nil }
        isPluggedIn = (properties["ExternalConnected"] as? NSNumber)?.boolValue ?? false
        isCharging = (properties["IsCharging"] as? NSNumber)?.boolValue ?? false

        let battery = properties["BatteryData"] as? [String: Any]
        let capacity = (battery?["AppleRawCurrentCapacity"] as? NSNumber)
            ?? (properties["AppleRawCurrentCapacity"] as? NSNumber)
        let energy = (capacity?.doubleValue ?? 0) * ((properties["Voltage"] as? NSNumber)?.doubleValue ?? 0) / 1_000_000
        remainingWh = energy.isFinite && energy > 0 ? energy : nil

        let avg = (properties["AvgTimeToEmpty"] as? NSNumber)?.intValue ?? 0
        if !isPluggedIn && (1..<65535).contains(avg) {
            estimatedMinutes = avg
        } else if let remainingWh, let systemWatts {
            let minutes = (remainingWh / systemWatts * 60).rounded()
            estimatedMinutes = (5...2400).contains(minutes) ? Int(minutes) : nil
        }
        lightLoadMinutes = remainingWh.flatMap { Int(exactly: ($0 / 12 * 60).rounded()) }
    }
}

struct PowerSample: Codable {
    var timestamp: Date
    var watts: Double

    static let historyDuration: TimeInterval = 30 * 60
    static let interval: TimeInterval = 15

    static func recent(_ history: [PowerSample], at now: Date) -> [PowerSample] {
        Array(history.filter { (0...historyDuration).contains(now.timeIntervalSince($0.timestamp)) }.suffix(120))
    }
}

struct GuardMetrics: Codable {
    var updated = Date()
    var sampleSeconds: Double = 0
    var top: [LoadItem] = []
    var warnings: [String] = []
    var sleepAssertions: [String] = []
    var systemWatts: Double?
    var batteryTelemetry: BatteryTelemetry?
    var powerHistory: [PowerSample] = []
    var sleepResetCount: Int?
    var rulesCorrupted: Bool?
}

extension GuardMetrics {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        updated = try values.decode(Date.self, forKey: .updated)
        sampleSeconds = try values.decode(Double.self, forKey: .sampleSeconds)
        top = try values.decode([LoadItem].self, forKey: .top)
        warnings = try values.decode([String].self, forKey: .warnings)
        sleepAssertions = try values.decode([String].self, forKey: .sleepAssertions)
        systemWatts = try values.decodeIfPresent(Double.self, forKey: .systemWatts)
        batteryTelemetry = try values.decodeIfPresent(BatteryTelemetry.self, forKey: .batteryTelemetry)
        powerHistory = try values.decodeIfPresent([PowerSample].self, forKey: .powerHistory) ?? []
        sleepResetCount = try values.decodeIfPresent(Int.self, forKey: .sleepResetCount)
        rulesCorrupted = try values.decodeIfPresent(Bool.self, forKey: .rulesCorrupted)
    }
}

enum GuardService {
    static var service: SMAppService { .agent(plistName: "local.agentreap.guard.plist") }
    static var legacyURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/local.agentreap.guard.plist") }
    static var usesLegacy: Bool { Bundle.main.object(forInfoDictionaryKey: "ARServiceMode") as? String == "legacy" || FileManager.default.fileExists(atPath: legacyURL.path) }
    static var permission: SMAppService.Status { usesLegacy ? SMAppService.statusForLegacyPlist(at: legacyURL) : service.status }

    @discardableResult
    static func launchctl(_ args: [String]) throws -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); let deadline = ar_clock_ns() + 10_000_000_000
        while p.isRunning && ar_clock_ns() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); usleep(100_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        p.waitUntilExit()
        // launchctl print returns 113 for a missing service in an existing GUI domain.
        if args.first == "print", p.terminationReason == .exit, p.terminationStatus == 113 { return false }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            throw TaskStore.error("launchctl \(args.first ?? "") failed (\(p.terminationStatus))")
        }
        return true
    }

    static var launchTarget: String { "gui/\(getuid())/local.agentreap.guard" }

    static func unloadLegacy() throws {
        if try launchctl(["print", launchTarget]) {
            try launchctl(["bootout", launchTarget])
        }
    }

    static func verifyStopped() throws {
        let until = ar_clock_ns() + 10_000_000_000
        while ar_clock_ns() < until {
            if try TaskStore.lock("service", nonblocking: true, { true }) == true,
               try !launchctl(["print", launchTarget]) { return }
            usleep(200_000)
        }
        throw TaskStore.error("Background service is still registered or running. Check TailClear before continuing.")
    }

    static func registerBackground() throws {
        if Bundle.main.object(forInfoDictionaryKey: "ARServiceMode") as? String != "legacy" { try service.register(); return }
        try? service.unregister()
        try unloadLegacy()
        let config: [String: Any] = [
            "Label": "local.agentreap.guard", "ProgramArguments": [NativeCLI.executable, "--daemon"],
            "RunAtLoad": true, "KeepAlive": true, "ProcessType": "Background", "Nice": 10, "ThrottleInterval": 10,
            "AssociatedBundleIdentifiers": ["local.agentreap.app"]
        ]
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0).write(to: legacyURL, options: .atomic)
        try launchctl(["bootstrap", "gui/\(getuid())", legacyURL.path])
    }

    static func unregisterBackground() throws {
        if usesLegacy {
            try unloadLegacy()
            if FileManager.default.fileExists(atPath: legacyURL.path) {
                try TaskStore.prepare()
                let backup = TaskStore.root + "/removed-launchagent-\(UUID().uuidString).plist"
                try FileManager.default.moveItem(atPath: legacyURL.path, toPath: backup)
            }
        } else { try service.unregister() }
    }

    static func heartbeat() -> GuardHeartbeat? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: TaskStore.root + "/heartbeat.json")) else { return nil }
        return try? JSONDecoder().decode(GuardHeartbeat.self, from: d)
    }

    static func health(inspected: (leases: [TaskLease], unreadable: Int)? = nil) -> GuardHealth {
        let h = heartbeat()
        let running = h.map { $0.boot == NativeProcesses.boot && ar_birth($0.pid) == $0.birth && ar_clock_ns() >= $0.monotonic && ar_clock_ns() - $0.monotonic < 30_000_000_000 } ?? false
        let permission: String
        if ProcessInfo.processInfo.environment["AGENTREAP_DATA"] != nil { permission = "isolated" }
        else {
            switch Self.permission {
            case .enabled: permission = "enabled"
            case .requiresApproval: permission = "requiresApproval"
            case .notRegistered: permission = "notRegistered"
            case .notFound: permission = "notFound"
            @unknown default: permission = "unknown"
            }
        }
        let taskSnapshot = inspected ?? TaskStore.inspectAll()
        let unreadable = taskSnapshot.unreadable
        let rulesLoad = RuleStore.loadRules()
        let backgroundRunning = running && h?.launchdManaged == true
        let healthy = running && unreadable == 0 && !rulesLoad.corrupted && (permission == "isolated" || (permission == "enabled" && backgroundRunning))
        let detail: String
        if unreadable > 0 {
            detail = "有 \(unreadable) 份任务登记无法读取，已保留并停止猜测清理"
        } else if rulesLoad.corrupted {
            detail = "规则文件 rules.json 损坏，已暂停自动关闭以策安全"
        } else if running {
            detail = permission == "isolated" ? "隔离验收服务正常" : (permission == "enabled" && backgroundRunning) ? "防护运行正常" : "临时监督运行中，系统后台服务尚未接管"
        } else {
            detail = "防护未运行或心跳过期"
        }
        return .init(
            healthy: healthy, running: running, backgroundPermission: permission,
            lastCheck: h?.updated, taskCount: taskSnapshot.leases.filter { $0.active && $0.internalTask != true }.count,
            detail: detail, unreadableRecords: unreadable, backgroundRunning: backgroundRunning,
            rulesCorrupted: rulesLoad.corrupted
        )
    }

    static func ensure() throws {
        if health().running { return }
        _ = try TaskStore.lock("start-service") {
            if health().running { return }
            guard ar_launch_daemon(NativeCLI.executable, 60) > 1 else { throw TaskStore.error("Could not start guard") }
            let deadline = ar_clock_ns() + 5_000_000_000
            while ar_clock_ns() < deadline { if health().running { return }; usleep(50_000) }
            throw TaskStore.error("Guard did not become ready")
        }
    }

    static func loadMetrics() -> GuardMetrics {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: TaskStore.root + "/metrics.json")),
              let m = try? JSONDecoder().decode(GuardMetrics.self, from: d) else { return .init() }
        return m
    }

    /// In isolated AGENTREAP_DATA test mode, global auto-close is disabled by default unless specific
    /// fixture PIDs are explicitly whitelisted via AGENTREAP_TEST_ALLOW_AUTOCLOSE_PIDS.
    private static func isolatedAllowedAutoClosePIDs() -> Set<Int32>? {
        let env = ProcessInfo.processInfo.environment
        guard env["AGENTREAP_DATA"] != nil else { return nil } // nil => production mode
        guard let raw = env["AGENTREAP_TEST_ALLOW_AUTOCLOSE_PIDS"], !raw.isEmpty else { return Set<Int32>() }
        return Set(raw.split(separator: ",").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) })
    }

    static func serve(idleExit: Int) throws -> Int32 {
        try TaskStore.prepare()
        let result: Int32? = try TaskStore.lock("service", nonblocking: true) {
            unlink(TaskStore.root + "/stop-service")
            struct CachedTokenEntry {
                let path: String
                let value: String
                let expiresAtNS: UInt64?
            }
            let emptyTokenTTLNS: UInt64 = 15_000_000_000
            var previous: [Int32: NativeProc] = [:]
            var tokenCache: [ProcessIdentity: CachedTokenEntry] = [:]
            var lastSample = ar_clock_ns(), lastMetric = ar_clock_ns(), lastActive = ar_clock_ns(), lastPrune = ar_clock_ns()
            var lastHeartbeat: UInt64 = 0
            var lastHeartbeatTasks: Int = -1
            var lastAssertionsMono: Double = -999
            var lastAssertions: [String] = []
            var lastAssertionPIDs: [Int32: String] = [:]
            var lastAlert: [String: UInt64] = [:]
            var tracker = ActivityTracker()
            var observedParents = Set<ProcessIdentity>()
            var powerHistory = loadMetrics().powerHistory

            let metricInterval: Double = ProcessInfo.processInfo.environment["AGENTREAP_TEST_METRIC_INTERVAL"].flatMap(Double.init) ?? PowerSample.interval

            while true {
                var shouldBreak = false
                var sleepSeconds: TimeInterval = 5
                try autoreleasepool {
                    if FileManager.default.fileExists(atPath: TaskStore.root + "/stop-service") {
                        unlink(TaskStore.root + "/stop-service"); shouldBreak = true; return
                    }
                    let tick = ar_clock_ns()
                    let records = TaskStore.inspectAll()
                    let allTasks = records.leases
                    let tasks = allTasks.filter(\.active)
                    guard var rows = NativeProcesses.snapshotChecked() else {
                        // Preserve ownership records and skip all actions on failed sampling.
                        return
                    }

                    if !tasks.isEmpty {
                        let minBirth = tasks.map(\.child.birth).min() ?? 0
                        for i in rows.indices where rows[i].birth >= minBirth {
                            let id = rows[i].identity
                            let currentPath = rows[i].path
                            if let cached = tokenCache[id],
                               cached.path == currentPath,
                               (cached.expiresAtNS == nil || tick < cached.expiresAtNS!) {
                                rows[i].token = cached.value
                            } else {
                                let res = NativeProcesses.tokenStatus(rows[i].pid)
                                if res.readable && !res.value.isEmpty {
                                    tokenCache[id] = CachedTokenEntry(path: currentPath, value: res.value, expiresAtNS: nil)
                                    rows[i].token = res.value
                                } else {
                                    // Re-check empty or unreadable env after a short TTL, and immediately if exec changes path.
                                    tokenCache[id] = CachedTokenEntry(path: currentPath, value: "", expiresAtNS: tick + emptyTokenTTLNS)
                                }
                            }
                        }
                        if tokenCache.count > rows.count + 64 {
                            let alive = Set(rows.map(\.identity))
                            tokenCache = tokenCache.filter { alive.contains($0.key) }
                        }
                    } else if !tokenCache.isEmpty {
                        tokenCache.removeAll(keepingCapacity: false)
                    }

                    for task in tasks {
                        let members = TaskCollector.matching(task, rows).map(\.identity).sorted { $0.pid < $1.pid }
                        if members != task.members {
                            try? TaskStore.update(task.id) { current in
                                guard current.active, current.state == "running" else { return }
                                current.members = members
                                current.remaining = members.map(\.pid)
                            }
                        }
                    }
                    _ = TaskCollector.sweep(activeTasks: tasks)
                    if !tasks.isEmpty { lastActive = tick }
                    if idleExit > 0 && tasks.isEmpty && Double(tick - lastActive) / 1e9 > Double(idleExit) { shouldBreak = true; return }

                    if Double(tick - lastMetric) / 1e9 >= metricInterval || previous.isEmpty {
                        let elapsed = Double(tick - lastSample) / 1e9
                        let rulesLoad = RuleStore.loadRules()
                        let config = rulesLoad.config
                        let nowMonotonic = Double(tick) / 1e9
                        let nowDate = Date()
                        let byPID = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
                        let aliveKeys = Set(rows.map { LineageEvaluator.processKey($0.identity) })
                        let isolatedAllow = isolatedAllowedAutoClosePIDs()

                        let activeRuleIDs = Set(config.customRules.filter(\.enabled).map(\.id))
                        tracker.beginTick(nowMonotonic: nowMonotonic, aliveKeys: aliveKeys, activeRuleIDs: activeRuleIDs)

                        var groups: [String: LoadItem] = [:]
                        var cpuByPID: [Int32: Double] = [:]
                        var commands: [Int32: String] = [:]
                        let hasCustomRules = config.customRules.contains(where: \.enabled)

                        for p in rows {
                            let name = appName(p.path)
                            let old = previous[p.pid]
                            let cpu = old.map { $0.birth == p.birth && p.cpu >= $0.cpu && elapsed > 0 ? Double(p.cpu - $0.cpu) / 1e9 / elapsed * 100 : 0 } ?? 0
                            cpuByPID[p.pid] = cpu
                            var g = groups[name] ?? LoadItem(id: name, name: name, cpu: 0, rss: 0)
                            g.cpu += cpu; g.rss += p.rss; groups[name] = g

                            // Narrow argv reads strictly to relevant candidates to keep daemon overhead tiny.
                            let base = PathName.lastComponent(p.path).lowercased()
                            let maybeHelperOrAI = base == "node" || base == "bun" || base == "deno" || base.hasPrefix("python")
                                || base.contains("chrom") || base.contains("helper") || base.contains("codex") || base.contains("claude")
                                || base.contains("mcp") || base.contains("browser")
                            if maybeHelperOrAI || cpu >= 25 || (hasCustomRules && (isolatedAllow == nil || isolatedAllow!.contains(p.pid))) {
                                commands[p.pid] = NativeProcesses.command(p.pid)
                            }
                        }

                        // Monotonic-scheduled sleep assertions (refresh every 60s, invalidate if stale > 90s).
                        if nowMonotonic - lastAssertionsMono >= 60 || lastAssertionsMono < 0 {
                            let parsed = HealthScanner.readSleepAssertions()
                            lastAssertions = parsed.lines
                            lastAssertionPIDs = parsed.byPID
                            lastAssertionsMono = nowMonotonic
                        } else if nowMonotonic - lastAssertionsMono > 90 {
                            lastAssertions = []
                            lastAssertionPIDs = [:]
                        }

                        let top = groups.values.sorted { $0.cpu > $1.cpu }
                        var warnings: [String] = []
                        if rulesLoad.corrupted {
                            warnings.append(rulesLoad.errorMessage ?? "规则文件损坏，已暂停自动关闭")
                        }

                        let telemetry = batteryTelemetry()
                        let watts = telemetry?.systemWatts
                        if let watts { powerHistory.append(PowerSample(timestamp: nowDate, watts: watts)) }
                        powerHistory = PowerSample.recent(powerHistory, at: nowDate)
                        if let watts, watts >= config.builtinRedlines.alertSystemWatts {
                            warnings.append(String(format: "整机功耗 %.1f W（总负载，建议打开手动体检确认来源）", watts))
                        }
                        if config.builtinRedlines.alertSleepAssertions {
                            for line in lastAssertions {
                                if line.range(of: #"\s(?:0[1-9]|[1-9][0-9]):[0-5][0-9]:[0-5][0-9]\s"#, options: .regularExpression) != nil {
                                    warnings.append("有应用持有阻止休眠锁超过 1 小时，请核对是否忘记关闭")
                                    break
                                }
                            }
                        }

                        // Track global high-CPU, orphan duration, and sleep-lock duration per process identity.
                        observedParents.formIntersection(rows.map(\.identity))
                        var orphanDurByKey: [String: Double] = [:]
                        var sleepDurByKey: [String: Double] = [:]
                        for p in rows {
                            let key = LineageEvaluator.processKey(p.identity)
                            let cpu = cpuByPID[p.pid] ?? 0
                            let highDur = tracker.updateGlobalHighCPU(key: key, cpu: cpu, threshold: config.builtinRedlines.cpuThresholdPercent, nowMonotonic: nowMonotonic)
                            if config.builtinRedlines.alertSustainedHighCPU && highDur >= 60 {
                                warnings.append("\(appName(p.path)) 持续高负载（\(Int(cpu.rounded()))% CPU 已超 1 分钟），请打开手动体检核对")
                            }
                            if p.parent > 1, let parent = byPID[p.parent], parent.birth <= p.birth {
                                observedParents.insert(p.identity)
                            }
                            let isOrphanNow = p.parent == 1
                            orphanDurByKey[key] = tracker.updateOrphan(key: key, isOrphan: isOrphanNow, nowMonotonic: nowMonotonic)
                            let holdsLockNow = lastAssertionPIDs[p.pid] != nil
                            sleepDurByKey[key] = tracker.updateSleepLock(key: key, holdsLock: holdsLockNow, nowMonotonic: nowMonotonic)
                        }

                        // Sole writer of lineage.json.
                        let prevLineage = RuleStore.loadLineage()
                        let (updatedLineage, confirmedOrphans) = LineageEvaluator.evaluate(
                            snapshot: rows, commands: commands, previous: prevLineage, config: config, now: nowDate
                        )
                        RuleStore.saveLineage(updatedLineage)

                        // Automatic redline & custom rule execution: strictly fail-closed when rules.json is corrupted.
                        if !rulesLoad.corrupted && records.unreadable == 0 {
                            var breaker = RuleStore.loadBreaker()
                            breaker.prune(now: nowDate)
                            var autoCloseBudget = 3 // Cap per tick so heartbeat never expires.

                            func canAutoCloseInCurrentMode(_ pid: Int32) -> Bool {
                                guard autoCloseBudget > 0 else { return false }
                                if let allow = isolatedAllow { return allow.contains(pid) }
                                return true
                            }

                            // A) Built-in Redline 1: Verified orphan AI helper (original AI parent dead >= 2 min).
                            if config.builtinRedlines.autoReapOrphanAIHelpers {
                                for cand in confirmedOrphans where cand.orphanMinutes >= 2.0 && canAutoCloseInCurrentMode(cand.proc.pid) {
                                    // Re-verify parent PID & original owner dead via kernel immediately before acting.
                                    let ownerID = ProcessIdentity(pid: cand.entry.ownerPID, birth: cand.entry.ownerBirth, boot: updatedLineage.boot)
                                    guard !ownerID.alive, let curPPID = ProcessTable.parentPID(cand.proc.pid), curPPID <= 1 else { continue }
                                    let sig = "target:\(cand.entry.ownerToolID):\(cand.entry.childName.lowercased())"
                                    if breaker.isPaused(signature: sig, now: nowDate) {
                                        recordDeduplicatedNotice(
                                            key: "breaker:\(sig)", lastAlert: &lastAlert, nowMonotonicNS: tick,
                                            entry: ActionLogEntry(source: "自动红线", ruleName: "防互杀熔断", processName: cand.entry.childName, pid: cand.proc.pid, toolName: cand.entry.ownerToolName, memoryBytes: 0, outcome: "熔断暂停", detail: "10 分钟内同类组件反复被拉起，已暂停自动关闭 30 分钟")
                                        )
                                        warnings.append("检测到 \(cand.entry.ownerToolName) 的 \(cand.entry.childName) 反复被拉起，已熔断暂停自动关闭")
                                        continue
                                    }
                                    autoCloseBudget -= 1
                                    autoCloseVerifiedProcess(
                                        proc: cand.proc, baseName: cand.entry.childName, toolName: cand.entry.ownerToolName,
                                        source: "自动红线", ruleName: "AI 原父进程退出后回收孤儿组件",
                                        signature: sig, config: config, snapshot: rows, breaker: &breaker, now: nowDate
                                    )
                                }
                            }

                            // B) Built-in Redline 2: Native Antigravity orphan sidecars (agy-monitor / swarm_board).
                            if config.builtinRedlines.autoReapAntigravitySidecars && AIToolCatalog.isMonitored(toolID: "antigravity", config: config) {
                                for p in rows where canAutoCloseInCurrentMode(p.pid) {
                                    guard p.parent == 1, p.path == AntigravitySidecarRule.expectedHelperPath else { continue }
                                    let cmd = commands[p.pid] ?? NativeProcesses.command(p.pid)
                                    let key = LineageEvaluator.processKey(p.identity)
                                    let orphanSec = orphanDurByKey[key] ?? 0
                                    guard AntigravitySidecarRule.isConfirmedOrphanSidecar(
                                        proc: p, command: cmd, config: config, lineage: updatedLineage, observedOrphanSeconds: orphanSec
                                    ) else { continue }
                                    let base = PathName.lastComponent(p.path)
                                    let sig = "target:antigravity:\(base.lowercased())"
                                    if breaker.isPaused(signature: sig, now: nowDate) {
                                        recordDeduplicatedNotice(
                                            key: "breaker:\(sig)", lastAlert: &lastAlert, nowMonotonicNS: tick,
                                            entry: ActionLogEntry(source: "自动红线", ruleName: "防互杀熔断", processName: "Antigravity 孤儿插件", pid: p.pid, toolName: "Antigravity / Gemini", memoryBytes: 0, outcome: "熔断暂停", detail: "反重力插件被反复拉起，已暂停自动关闭 30 分钟")
                                        )
                                        continue
                                    }
                                    autoCloseBudget -= 1
                                    autoCloseVerifiedProcess(
                                        proc: p, baseName: base, toolName: "Antigravity / Gemini",
                                        source: "自动红线", ruleName: "反重力孤儿 sidecar 清理",
                                        signature: sig, config: config, snapshot: rows, breaker: &breaker, now: nowDate
                                    )
                                }
                            }

                            // C) User custom rules (every rule tracks its OWN threshold & real observed duration).
                            for rule in config.customRules where rule.enabled {
                                let reqSec = Double(max(1, rule.durationMinutes) * 60)
                                for p in rows {
                                    let base = PathName.lastComponent(p.path)
                                    let cmd = commands[p.pid] ?? p.path
                                    if RuleStore.isIgnored(name: base, path: p.path, command: cmd, config: config) { continue }
                                    let owner = AIToolCatalog.resolveOwnerTool(for: p, byPID: byPID, commands: commands)
                                    if let owner, !AIToolCatalog.isMonitored(toolID: owner.id, config: config) { continue }
                                    let isAI = owner != nil || AIToolCatalog.helperKind(path: p.path, command: cmd) != nil
                                    guard RuleStore.matchesCustomRule(rule, name: base, path: p.path, command: cmd, isAI: isAI) else { continue }

                                    let key = LineageEvaluator.processKey(p.identity)
                                    let conditionMetNow: Bool
                                    let sustainedSec: Double
                                    switch rule.triggerKind {
                                    case .sustainedHighCPU:
                                        conditionMetNow = (cpuByPID[p.pid] ?? 0) >= rule.thresholdValue
                                        sustainedSec = tracker.updateRuleMatch(ruleID: rule.id, processKey: key, matched: conditionMetNow, nowMonotonic: nowMonotonic)
                                    case .highMemoryMB:
                                        conditionMetNow = Double(p.rss) / (1024 * 1024) >= rule.thresholdValue
                                        sustainedSec = tracker.updateRuleMatch(ruleID: rule.id, processKey: key, matched: conditionMetNow, nowMonotonic: nowMonotonic)
                                    case .parentExited:
                                        conditionMetNow = p.parent == 1 && observedParents.contains(p.identity)
                                        sustainedSec = orphanDurByKey[key] ?? 0
                                    case .sleepLock:
                                        conditionMetNow = lastAssertionPIDs[p.pid] != nil
                                        sustainedSec = sleepDurByKey[key] ?? 0
                                    }
                                    guard conditionMetNow && sustainedSec >= reqSec else { continue }

                                    if rule.action == .notifyOnly {
                                        let msg = "命中自定义规则「\(rule.name)」：\(base)（PID \(p.pid)），请核对处理"
                                        warnings.append(msg)
                                        recordDeduplicatedNotice(
                                            key: "rule-notify:\(rule.id):\(key)", lastAlert: &lastAlert, nowMonotonicNS: tick,
                                            entry: ActionLogEntry(source: "自定义规则", ruleName: rule.name, processName: base, pid: p.pid, toolName: owner?.name, memoryBytes: p.rss, outcome: "仅提醒", detail: rule.summaryText)
                                        )
                                    } else {
                                        guard canAutoCloseInCurrentMode(p.pid) else { continue }
                                        let sig = "target:\(owner?.id ?? "nonai"):\(base.lowercased())"
                                        if breaker.isPaused(signature: sig, now: nowDate) {
                                            recordDeduplicatedNotice(
                                                key: "breaker:\(sig)", lastAlert: &lastAlert, nowMonotonicNS: tick,
                                                entry: ActionLogEntry(source: "自定义规则", ruleName: rule.name, processName: base, pid: p.pid, toolName: owner?.name, memoryBytes: 0, outcome: "熔断暂停", detail: "检测到同类进程反复被拉起，已熔断暂停自动关闭 30 分钟")
                                            )
                                            warnings.append("自定义规则「\(rule.name)」目标 \(base) 反复被拉起，已熔断暂停自动关闭")
                                            continue
                                        }
                                        autoCloseBudget -= 1
                                        autoCloseVerifiedProcess(
                                            proc: p, baseName: base, toolName: owner?.name ?? "自定义非 AI 规则",
                                            source: "自定义规则", ruleName: rule.name,
                                            signature: sig, config: config, snapshot: rows, breaker: &breaker, now: nowDate,
                                            requiresOrphan: rule.triggerKind == .parentExited
                                        )
                                    }
                                }
                            }

                            RuleStore.saveBreaker(breaker)
                        }

                        var seenWarnings = Set<String>()
                        let uniqueWarnings = warnings.filter { seenWarnings.insert($0).inserted }
                        let m = GuardMetrics(
                            updated: nowDate, sampleSeconds: elapsed, top: Array(top.prefix(12)),
                            warnings: uniqueWarnings, sleepAssertions: lastAssertions, systemWatts: watts,
                            batteryTelemetry: telemetry, powerHistory: powerHistory,
                            sleepResetCount: tracker.sleepResetCount, rulesCorrupted: rulesLoad.corrupted
                        )
                        try? TaskStore.write(m, to: TaskStore.root + "/metrics.json", durable: false)

                        for w in uniqueWarnings {
                            let key = w.hasPrefix("整机功耗") ? "system-power" : (w.components(separatedBy: "（").first ?? w)
                            let prev = lastAlert[key]
                            if prev == nil || tick < prev! || tick - prev! > 3_600_000_000_000 {
                                lastAlert[key] = tick
                                notify(w)
                            }
                        }
                        lastAlert = lastAlert.filter { tick >= $0.value && tick - $0.value <= 7_200_000_000_000 }
                        previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
                        lastSample = tick
                        lastMetric = tick
                    }

                    let now = ar_clock_ns()
                    if lastHeartbeat == 0 || now < lastHeartbeat || Double(now - lastHeartbeat) / 1e9 >= 5.0 || tasks.count != lastHeartbeatTasks || idleExit > 0 {
                        try TaskStore.write(GuardHeartbeat(
                            pid: getpid(), birth: ar_birth(getpid()), boot: NativeProcesses.boot,
                            monotonic: now, updated: Date(), activeTasks: tasks.count, sampleMS: Double(now - tick) / 1e6,
                            launchdManaged: ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "local.agentreap.guard"
                        ), to: TaskStore.root + "/heartbeat.json", durable: false)
                        lastHeartbeat = now
                        lastHeartbeatTasks = tasks.count
                    }

                    if now - lastPrune > 60_000_000_000 {
                        for task in allTasks.filter({ !$0.active }).dropFirst(200) {
                            unlink(TaskStore.tasks + "/" + task.id + ".json")
                            unlink(TaskStore.root + "/locks/" + task.id + ".lock")
                            unlink(TaskStore.root + "/locks/cleanup-" + task.id + ".lock")
                        }
                        lastPrune = now
                    }
                    sleepSeconds = tasks.isEmpty ? 5 : 1
                }
                if shouldBreak { break }
                Thread.sleep(forTimeInterval: sleepSeconds)
            }
            return 0
        }
        return result ?? 0
    }

    private static func recordDeduplicatedNotice(key: String, lastAlert: inout [String: UInt64], nowMonotonicNS: UInt64, entry: ActionLogEntry) {
        let prev = lastAlert[key]
        if prev == nil || nowMonotonicNS < prev! || nowMonotonicNS - prev! > 1_800_000_000_000 {
            lastAlert[key] = nowMonotonicNS
            RuleStore.appendLog(entry)
        }
    }

    private static func autoCloseVerifiedProcess(
        proc: NativeProc, baseName: String, toolName: String?,
        source: String, ruleName: String, signature: String,
        config: RulesConfig, snapshot: [NativeProc],
        breaker: inout CircuitBreakerState, now: Date, requiresOrphan: Bool = true
    ) {
        if let refused = ProcessGuard.refusalReason(
            pid: proc.pid, expectedBirth: proc.birth, expectedBoot: NativeProcesses.boot,
            expectedBaseName: baseName, isAuto: true, config: config, snapshot: snapshot
        ) {
            RuleStore.appendLog(ActionLogEntry(
                source: source, ruleName: ruleName, processName: baseName, pid: proc.pid,
                toolName: toolName, memoryBytes: 0, outcome: "安全跳过", detail: refused
            ))
            return
        }

        let id = proc.identity
        // Re-verify kernel birth identity immediately before kill to guard against PID reuse.
        if requiresOrphan && ProcessTable.parentPID(proc.pid) != 1 { return }
        guard ProcessTable.exePath(proc.pid) == proc.path, id.alive else { return }
        let rc = kill(proc.pid, SIGTERM)
        if rc != 0 && errno != ESRCH {
            RuleStore.appendLog(ActionLogEntry(
                source: source, ruleName: ruleName, processName: baseName, pid: proc.pid,
                toolName: toolName, memoryBytes: 0, outcome: "发送失败", detail: "发送 SIGTERM 失败（errno \(errno)）"
            ))
            return
        }

        let deadline = ar_clock_ns() + 1_500_000_000
        while id.alive && ar_clock_ns() < deadline { usleep(80_000) }
        let exited = !id.alive && (kill(proc.pid, 0) == -1 && errno == ESRCH || ar_birth(proc.pid) != proc.birth)
        if exited {
            breaker.recordConfirmedExit(signature: signature, processKey: LineageEvaluator.processKey(id), now: now)
        }
        RuleStore.appendLog(ActionLogEntry(
            source: source, ruleName: ruleName, processName: baseName, pid: proc.pid,
            toolName: toolName, memoryBytes: exited ? proc.rss : 0,
            outcome: exited ? "已确认退出" : "仍存活",
            detail: exited ? "后台按红线温和结束并确认消失" : "已发温和退出信号但仍存活，等待人工核对"
        ))
    }

    static func appName(_ path: String) -> String {
        if let r = path.range(of: ".app/") { return PathName.lastComponent(String(path[..<r.lowerBound])) }
        return PathName.lastComponent(path)
    }

    static func notify(_ text: String) {
        guard ProcessInfo.processInfo.environment["AGENTREAP_DATA"] == nil, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent(); content.title = "TailClear 清尾 · 耗电与残留提醒"; content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "resource-load-\(abs(text.hashValue))", content: content, trigger: nil))
    }

    static func batteryTelemetry() -> BatteryTelemetry? {
        let object = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard object != 0 else { return nil }
        defer { IOObjectRelease(object) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(object, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = properties?.takeRetainedValue() as? [String: Any] else { return nil }
        return BatteryTelemetry(properties: values)
    }
}
