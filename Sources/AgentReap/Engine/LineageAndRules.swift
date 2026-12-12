import Foundation
import Darwin
import ProcessNative

// MARK: - Persistent Rules & Redline Config (strict fail-closed on corruption or out-of-bounds)

enum RuleScope: String, Codable, CaseIterable {
    case aiOnly = "aiOnly"
    case anyProcess = "anyProcess"

    var title: String {
        switch self {
        case .aiOnly: return "仅 AI 相关进程"
        case .anyProcess: return "全部进程（含非 AI）"
        }
    }
}

enum RuleAction: String, Codable, CaseIterable {
    case notifyOnly = "notifyOnly"
    case autoClose = "autoClose"

    var title: String {
        switch self {
        case .notifyOnly: return "仅提醒"
        case .autoClose: return "自动关闭"
        }
    }
}

enum RuleTriggerKind: String, Codable, CaseIterable {
    case sustainedHighCPU = "sustainedHighCPU"
    case highMemoryMB = "highMemoryMB"
    case parentExited = "parentExited"
    case sleepLock = "sleepLock"

    var title: String {
        switch self {
        case .sustainedHighCPU: return "持续高 CPU"
        case .highMemoryMB: return "内存占用过高"
        case .parentExited: return "原父程序已退出"
        case .sleepLock: return "长期阻止休眠"
        }
    }
}

struct CustomRule: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var matchKeyword: String
    var scope: RuleScope = .anyProcess
    var triggerKind: RuleTriggerKind = .sustainedHighCPU
    var thresholdValue: Double = 80
    var durationMinutes: Int = 5
    var action: RuleAction = .notifyOnly
    var enabled: Bool = true
    var createdAt: Date = Date()

    var summaryText: String {
        switch triggerKind {
        case .sustainedHighCPU:
            return "匹配「\(matchKeyword)」且单核 CPU ≥ \(Int(thresholdValue))% 持续 \(durationMinutes) 分钟"
        case .highMemoryMB:
            return "匹配「\(matchKeyword)」且内存 ≥ \(Int(thresholdValue)) MB 持续 \(durationMinutes) 分钟"
        case .parentExited:
            return "匹配「\(matchKeyword)」且原父程序退出超过 \(durationMinutes) 分钟"
        case .sleepLock:
            return "匹配「\(matchKeyword)」且阻止系统休眠超过 \(durationMinutes) 分钟"
        }
    }

    var isValid: Bool {
        guard durationMinutes >= 1 && durationMinutes <= 10_080 else { return false }
        guard thresholdValue.isFinite && thresholdValue >= 1 && thresholdValue <= 262_144 else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !matchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct IgnoredEntry: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var pattern: String
    var note: String = ""
    var createdAt: Date = Date()
}

struct BuiltinRedlines: Codable, Hashable {
    var autoReapOrphanAIHelpers: Bool = false
    var autoReapAntigravitySidecars: Bool = false
    var alertSustainedHighCPU: Bool = true
    var alertSleepAssertions: Bool = true
    var alertSystemWatts: Double = 30.0
    var cpuThresholdPercent: Double = 80.0
    var memoryThresholdMB: Int = 1024
    /// "auto", "claude", "codex", "copy-only"
    var aiAssistCLI: String = "copy-only"

    var isValid: Bool {
        alertSystemWatts.isFinite && alertSystemWatts >= 5 && alertSystemWatts <= 500
            && cpuThresholdPercent.isFinite && cpuThresholdPercent >= 10 && cpuThresholdPercent <= 1600
            && memoryThresholdMB >= 64 && memoryThresholdMB <= 262_144
    }
}

struct RulesConfig: Codable, Hashable {
    var schema: Int = 2
    var monitorAllAITools: Bool = true
    var disabledToolIDs: [String] = []
    var enabledToolIDs: [String] = []
    var builtinRedlines: BuiltinRedlines = BuiltinRedlines()
    var customRules: [CustomRule] = []
    var ignoredPatterns: [IgnoredEntry] = []
    var appearance: String = "system"

    var isValid: Bool {
        schema == 2 && builtinRedlines.isValid && customRules.allSatisfy(\.isValid)
    }
}

struct RulesLoadResult {
    var config: RulesConfig
    var corrupted: Bool
    var errorMessage: String?
}

// MARK: - Persistent Lineage (AI RAM Guard pattern: privacy-safe, live-parent protected)

struct LineageEntry: Codable, Hashable {
    var childKey: String
    var childPID: Int32
    var childBirth: UInt64
    var childName: String
    var helperKind: String
    var ownerKey: String
    var ownerPID: Int32
    var ownerBirth: UInt64
    var ownerToolID: String
    var ownerToolName: String
    var firstSeen: Date
    var lastSeen: Date
    var orphanSince: Date?
}

struct LineageState: Codable {
    var schema: Int = 1
    var boot: String = NativeProcesses.boot
    var entries: [String: LineageEntry] = [:]
}

// MARK: - Action & Alert Log

struct ActionLogEntry: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var timestamp: Date = Date()
    var source: String
    var ruleName: String
    var processName: String
    var pid: Int32
    var toolName: String?
    var memoryBytes: UInt64
    var outcome: String
    var detail: String
}

// MARK: - Cross-Rule Restart-Loop Circuit Breaker (tracks distinct confirmed-exited identities)

struct CircuitBreakerEvent: Codable, Hashable {
    var processKey: String
    var timestamp: Date
}

struct CircuitBreakerState: Codable {
    var schema: Int = 2
    /// shared target signature -> distinct confirmed-exited identities in last 10m
    var recentExited: [String: [CircuitBreakerEvent]] = [:]
    /// shared target signature -> paused until Date
    var pausedUntil: [String: Date] = [:]

    /// Records a confirmed exit of a specific process identity; trips only when >= 2 distinct identities
    /// for the same target signature were killed and respawned within 10 minutes.
    mutating func recordConfirmedExit(signature: String, processKey: String, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-600)
        var list = (recentExited[signature] ?? []).filter { $0.timestamp > cutoff }
        if !list.contains(where: { $0.processKey == processKey }) {
            list.append(CircuitBreakerEvent(processKey: processKey, timestamp: now))
        }
        recentExited[signature] = list
        if list.count >= 2 {
            pausedUntil[signature] = now.addingTimeInterval(1800)
        }
    }

    func isPaused(signature: String, now: Date = Date()) -> Bool {
        if let until = pausedUntil[signature], until > now { return true }
        let cutoff = now.addingTimeInterval(-600)
        let distinct = Set((recentExited[signature] ?? []).filter { $0.timestamp > cutoff }.map(\.processKey))
        return distinct.count >= 2
    }

    mutating func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-600)
        for (k, v) in recentExited {
            let kept = v.filter { $0.timestamp > cutoff }
            if kept.isEmpty { recentExited.removeValue(forKey: k) } else { recentExited[k] = kept }
        }
        for (k, until) in pausedUntil where until <= now {
            pausedUntil.removeValue(forKey: k)
        }
    }
}

// MARK: - MemBot-style Sleep-Aware Per-Rule & Per-Condition Activity Tracker

struct ActivityTracker {
    var lastSampleMonotonic: Double?
    var globalHighCPUSince: [String: Double] = [:]
    var orphanObservedSince: [String: Double] = [:]
    var sleepLockObservedSince: [String: Double] = [:]
    /// Per-(ruleID::processKey) onset monotonic time so every rule uses its own exact threshold.
    var ruleConditionSince: [String: Double] = [:]
    var sleepResetCount: Int = 0

    /// Resets all duration timers whenever sample gap exceeds 120s (Mac woke from sleep) or clock jumped backward.
    mutating func beginTick(nowMonotonic: Double, aliveKeys: Set<String>, activeRuleIDs: Set<String>? = nil) {
        if let prev = lastSampleMonotonic, nowMonotonic - prev > 120.0 || nowMonotonic < prev {
            globalHighCPUSince.removeAll()
            orphanObservedSince.removeAll()
            sleepLockObservedSince.removeAll()
            ruleConditionSince.removeAll()
            sleepResetCount += 1
        }
        lastSampleMonotonic = nowMonotonic
        globalHighCPUSince = globalHighCPUSince.filter { aliveKeys.contains($0.key) }
        orphanObservedSince = orphanObservedSince.filter { aliveKeys.contains($0.key) }
        sleepLockObservedSince = sleepLockObservedSince.filter { aliveKeys.contains($0.key) }
        ruleConditionSince = ruleConditionSince.filter { entry in
            guard let sep = entry.key.range(of: "::") else { return false }
            let ruleID = String(entry.key[..<sep.lowerBound])
            let processKey = String(entry.key[sep.upperBound...])
            if let activeRuleIDs, !activeRuleIDs.contains(ruleID) { return false }
            return aliveKeys.contains(processKey)
        }
    }

    mutating func updateGlobalHighCPU(key: String, cpu: Double, threshold: Double, nowMonotonic: Double) -> Double {
        if cpu >= threshold {
            let start = globalHighCPUSince[key] ?? nowMonotonic
            globalHighCPUSince[key] = start
            return max(0, nowMonotonic - start)
        }
        globalHighCPUSince.removeValue(forKey: key)
        return 0
    }

    mutating func updateOrphan(key: String, isOrphan: Bool, nowMonotonic: Double) -> Double {
        if isOrphan {
            let start = orphanObservedSince[key] ?? nowMonotonic
            orphanObservedSince[key] = start
            return max(0, nowMonotonic - start)
        }
        orphanObservedSince.removeValue(forKey: key)
        return 0
    }

    mutating func updateSleepLock(key: String, holdsLock: Bool, nowMonotonic: Double) -> Double {
        if holdsLock {
            let start = sleepLockObservedSince[key] ?? nowMonotonic
            sleepLockObservedSince[key] = start
            return max(0, nowMonotonic - start)
        }
        sleepLockObservedSince.removeValue(forKey: key)
        return 0
    }

    mutating func updateRuleMatch(ruleID: String, processKey: String, matched: Bool, nowMonotonic: Double) -> Double {
        let ck = "\(ruleID)::\(processKey)"
        if matched {
            let start = ruleConditionSince[ck] ?? nowMonotonic
            ruleConditionSince[ck] = start
            return max(0, nowMonotonic - start)
        }
        ruleConditionSince.removeValue(forKey: ck)
        return 0
    }
}

// MARK: - Pure Lineage Evaluation (AI RAM Guard Core Rule)

struct LineageOrphanCandidate: Hashable {
    var proc: NativeProc
    var entry: LineageEntry
    var orphanMinutes: Double

    static func == (lhs: LineageOrphanCandidate, rhs: LineageOrphanCandidate) -> Bool {
        lhs.proc.identity == rhs.proc.identity
    }
    func hash(into hasher: inout Hasher) { hasher.combine(proc.identity) }
}

enum LineageEvaluator {
    static func processKey(_ id: ProcessIdentity) -> String {
        "\(id.boot):\(id.pid):\(id.birth)"
    }

    /// Updates persistent lineage and returns ONLY verified orphan helpers whose original AI parent is confirmed dead.
    /// `ownerAliveCheck` defaults to checking both snapshot and kernel `ar_birth` so transient snapshot misses never cause false positives.
    static func evaluate(
        snapshot: [NativeProc],
        commands: [Int32: String],
        previous: LineageState,
        config: RulesConfig,
        now: Date = Date(),
        ownerAliveCheck: ((ProcessIdentity) -> Bool)? = nil
    ) -> (updated: LineageState, confirmedOrphans: [LineageOrphanCandidate]) {
        let byPID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.pid, $0) })
        let aliveKeys = Set(snapshot.map { processKey($0.identity) })

        var state = previous.boot == NativeProcesses.boot ? previous : LineageState(schema: 1, boot: NativeProcesses.boot, entries: [:])
        state.entries = state.entries.filter { aliveKeys.contains($0.key) }

        func findLiveAIOwner(of proc: NativeProc) -> (owner: NativeProc, toolID: String, toolName: String)? {
            var cur = proc.parent
            var seen = Set<Int32>([proc.pid])
            var hops = 0
            while cur > 1, hops < 64, seen.insert(cur).inserted, let parent = byPID[cur] {
                if parent.start > proc.start + 1.0 { break }
                if let m = AIToolCatalog.matchTool(path: parent.path, command: commands[cur] ?? parent.path) {
                    return (parent, m.id, m.name)
                }
                cur = parent.parent
                hops += 1
            }
            return nil
        }

        var confirmedOrphans: [LineageOrphanCandidate] = []

        for proc in snapshot {
            let cmd = commands[proc.pid] ?? proc.path
            guard let helper = AIToolCatalog.helperKind(path: proc.path, command: cmd) else { continue }
            if AIToolCatalog.matchTool(path: proc.path, command: cmd) != nil { continue }

            let key = processKey(proc.identity)
            if let liveOwner = findLiveAIOwner(of: proc) {
                let ownerKey = processKey(liveOwner.owner.identity)
                let existing = state.entries[key]
                state.entries[key] = LineageEntry(
                    childKey: key, childPID: proc.pid, childBirth: proc.birth,
                    childName: PathName.lastComponent(proc.path),
                    helperKind: helper,
                    ownerKey: ownerKey, ownerPID: liveOwner.owner.pid, ownerBirth: liveOwner.owner.birth,
                    ownerToolID: liveOwner.toolID, ownerToolName: liveOwner.toolName,
                    firstSeen: existing?.firstSeen ?? now, lastSeen: now, orphanSince: nil
                )
            } else if var existing = state.entries[key] {
                let ownerIdentity = ProcessIdentity(pid: existing.ownerPID, birth: existing.ownerBirth, boot: state.boot)
                let ownerStillAlive = aliveKeys.contains(existing.ownerKey)
                    || (ownerAliveCheck?(ownerIdentity) ?? ownerIdentity.alive)
                let isOrphan = proc.parent == 1
                if !ownerStillAlive && isOrphan {
                    if existing.orphanSince == nil { existing.orphanSince = now }
                    existing.lastSeen = now
                    state.entries[key] = existing
                    if AIToolCatalog.isMonitored(toolID: existing.ownerToolID, config: config) {
                        let mins = max(0, now.timeIntervalSince(existing.orphanSince ?? now) / 60.0)
                        confirmedOrphans.append(LineageOrphanCandidate(proc: proc, entry: existing, orphanMinutes: mins))
                    }
                } else {
                    existing.orphanSince = nil
                    existing.lastSeen = now
                    state.entries[key] = existing
                }
            }
        }

        return (state, confirmedOrphans)
    }
}

// MARK: - Native Antigravity Orphan Sidecar Rule (strict port from ~/.local/bin/agentreap)

enum AntigravitySidecarRule {
    static let expectedHelperPath = "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper"

    static var allowedDirectories: Set<String> {
        [
            Shell.home + "/.gemini/config/plugins/agy-monitor/sidecars/agy_monitor",
            Shell.home + "/.gemini/antigravity/builtin/plugins/swarm/sidecars/swarm_board"
        ]
    }

    /// Strict check: exact helper path + loader command + PPID==1 + no TTY + allowed cwd + NO ESTABLISHED TCP + not ignored + no live recorded host.
    static func isConfirmedOrphanSidecar(
        proc: NativeProc,
        command: String,
        config: RulesConfig,
        lineage: LineageState,
        observedOrphanSeconds: Double
    ) -> Bool {
        guard proc.parent == 1,
              proc.path == expectedHelperPath,
              command.contains("sidecar_sdk/register_loader.js"),
              command.contains("main.mjs"),
              observedOrphanSeconds >= 300 else { return false }

        let base = PathName.lastComponent(proc.path)
        if RuleStore.isIgnored(name: base, path: proc.path, command: command, config: config) { return false }

        // Ensure no controlling terminal via proc_bsdinfo.
        guard ProcessTable.hasNoTTY(proc.pid) else { return false }

        // Ensure no live original host in lineage.
        let key = LineageEvaluator.processKey(proc.identity)
        if let entry = lineage.entries[key] {
            let hostID = ProcessIdentity(pid: entry.ownerPID, birth: entry.ownerBirth, boot: lineage.boot)
            if hostID.alive { return false }
        }

        guard let cwd = ProcessTable.cwd(of: proc.pid), allowedDirectories.contains(cwd) else { return false }

        // Fail closed if lsof cannot verify socket state.
        let sock = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(proc.pid)", "-i"], timeout: 5)
        if sock.code != 0 && sock.code != 1 { return false }
        if !sock.err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if sock.out.contains("ESTABLISHED") { return false }
        return true
    }
}

// MARK: - Storage for Rules, Lineage, Action Log & Circuit Breaker

enum RuleStore {
    static var rulesPath: String { TaskStore.root + "/rules.json" }
    static var lineagePath: String { TaskStore.root + "/lineage.json" }
    static var logPath: String { TaskStore.root + "/action-log.json" }
    static var breakerPath: String { TaskStore.root + "/circuit-breaker.json" }

    /// Strict fail-closed loader: ONLY returns defaults when root dir is valid (or creatable) AND rules.json truly returns ENOENT.
    static func loadRules() -> RulesLoadResult {
        var rootSt = stat()
        if lstat(TaskStore.root, &rootSt) == 0 {
            if (rootSt.st_mode & S_IFMT) != S_IFDIR {
                return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "数据目录路径无效（非目录），已暂停所有自动关闭动作")
            }
        } else if errno != ENOENT {
            return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "无法访问数据目录（errno \(errno)），已暂停所有自动关闭动作")
        }

        var st = stat()
        if lstat(rulesPath, &st) != 0 {
            if errno == ENOENT {
                return RulesLoadResult(config: RulesConfig(), corrupted: false, errorMessage: nil)
            }
            return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "无法访问规则文件 rules.json（errno \(errno)），已暂停所有自动关闭动作")
        }
        if (st.st_mode & S_IFMT) != S_IFREG {
            return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "规则文件 rules.json 不是常规文件，已暂停自动关闭")
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: rulesPath)) else {
            return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "无法读取规则文件 rules.json，已暂停所有自动关闭动作")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cfg = try? decoder.decode(RulesConfig.self, from: data), cfg.isValid else {
            return RulesLoadResult(config: RulesConfig(), corrupted: true, errorMessage: "规则文件 rules.json 已损坏或包含越界数值，已保留原文件并暂停自动关闭")
        }
        return RulesLoadResult(config: cfg, corrupted: false, errorMessage: nil)
    }

    /// Lock-protected atomic read-modify-write so concurrent updates never clobber each other or overwrite a newly corrupted file.
    @discardableResult
    static func updateRules(_ mutate: (inout RulesConfig) -> Void) throws -> RulesConfig {
        try TaskStore.prepare()
        guard let saved = try TaskStore.lock("rules-store", { () throws -> RulesConfig in
            let current = loadRules()
            if current.corrupted {
                throw TaskStore.error(current.errorMessage ?? "规则文件已损坏，请先重置备份")
            }
            var next = current.config
            mutate(&next)
            guard next.isValid else {
                throw TaskStore.error("规则参数超出安全范围，拒绝保存")
            }
            try writeRulesLocked(next)
            return next
        }) else {
            throw TaskStore.error("无法获取规则锁")
        }
        return saved
    }

    static func saveRules(_ config: RulesConfig) throws {
        guard config.isValid else { throw TaskStore.error("规则参数超出安全范围") }
        try TaskStore.prepare()
        _ = try TaskStore.lock("rules-store") {
            try writeRulesLocked(config)
        }
    }

    private static func writeRulesLocked(_ config: RulesConfig) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        let tmp = rulesPath + "." + UUID().uuidString + ".tmp"
        try data.write(to: URL(fileURLWithPath: tmp), options: .atomic)
        chmod(tmp, 0o600)
        guard rename(tmp, rulesPath) == 0 else {
            unlink(tmp)
            throw TaskStore.error("保存规则失败")
        }
    }

    /// Atomic backup + reset inside rules lock; aborts if backup fails so corrupted file is never silently lost.
    static func resetCorruptedRules() throws {
        try TaskStore.prepare()
        _ = try TaskStore.lock("rules-store") {
            let fm = FileManager.default
            if fm.fileExists(atPath: rulesPath) {
                let bak = rulesPath + ".corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).bak"
                try fm.moveItem(atPath: rulesPath, toPath: bak)
            }
            try writeRulesLocked(RulesConfig())
        }
    }

    static func loadLineage() -> LineageState {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: lineagePath)) else { return LineageState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LineageState.self, from: data)) ?? LineageState()
    }

    static func saveLineage(_ state: LineageState) {
        try? TaskStore.prepare()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        _ = try? TaskStore.lock("lineage-store") {
            try data.write(to: URL(fileURLWithPath: lineagePath), options: .atomic)
            chmod(lineagePath, 0o600)
        }
    }

    static func loadActionLogs() -> [ActionLogEntry] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ActionLogEntry].self, from: data)) ?? []
    }

    static func appendLog(_ entry: ActionLogEntry) {
        try? TaskStore.prepare()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        _ = try? TaskStore.lock("action-log") {
            var logs = loadActionLogs()
            logs.insert(entry, at: 0)
            if logs.count > 200 { logs = Array(logs.prefix(200)) }
            if let data = try? encoder.encode(logs) {
                try? data.write(to: URL(fileURLWithPath: logPath), options: .atomic)
                chmod(logPath, 0o600)
            }
        }
    }

    static func loadBreaker() -> CircuitBreakerState {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: breakerPath)) else { return CircuitBreakerState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(CircuitBreakerState.self, from: data)) ?? CircuitBreakerState()
    }

    static func saveBreaker(_ state: CircuitBreakerState) {
        try? TaskStore.prepare()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        _ = try? TaskStore.lock("circuit-breaker") {
            try data.write(to: URL(fileURLWithPath: breakerPath), options: .atomic)
            chmod(breakerPath, 0o600)
        }
    }

    static func isIgnored(name: String, path: String, command: String, config: RulesConfig) -> Bool {
        let hay = (name + " " + path + " " + command).lowercased()
        return config.ignoredPatterns.contains {
            let p = $0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !p.isEmpty && hay.contains(p)
        }
    }

    static func matchesCustomRule(_ rule: CustomRule, name: String, path: String, command: String, isAI: Bool) -> Bool {
        guard rule.enabled else { return false }
        if rule.scope == .aiOnly && !isAI { return false }
        let kw = rule.matchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return false }
        if rule.action == .autoClose {
            // A keyword in another app's arguments is not evidence of its identity.
            return name.lowercased() == kw || path.lowercased() == kw
        }
        return (name + " " + path + " " + command).lowercased().contains(kw)
    }
}
