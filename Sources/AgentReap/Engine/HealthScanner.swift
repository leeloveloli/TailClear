import Foundation
import Darwin
import ProcessNative

// MARK: - Manual Checkup Data Models

enum CheckupBucket: String, Codable {
    case aiSuspect = "aiSuspect"
    case nonAIHighDrain = "nonAIHighDrain"
    case normalProtected = "normalProtected"
}

enum ConfidenceLevel: String, Codable {
    case confirmed = "confirmed"
    case suspected = "suspected"
    case protected = "protected"

    var badgeText: String {
        switch self {
        case .confirmed: return "已确认残留"
        case .suspected: return "疑似异常"
        case .protected: return "受保护"
        }
    }
}

enum RiskLevel: String, Codable {
    case low = "low"
    case medium = "medium"
    case high = "high"

    var label: String {
        switch self {
        case .low: return "低风险"
        case .medium: return "中风险"
        case .high: return "高风险"
        }
    }
}

struct CheckupItem: Codable, Identifiable, Hashable {
    var id: String
    var pid: Int32
    var birth: UInt64
    var boot: String
    var ppid: Int32
    var name: String
    var displayName: String
    var sanitizedPath: String
    // Only the local confirmation flow needs the original executable path.
    var executablePath: String? = nil
    enum CodingKeys: String, CodingKey {
        case id, pid, birth, boot, ppid, name, displayName, sanitizedPath, bucket, confidence
        case toolID, toolName, cpuPercent, memoryBytes, elapsedSeconds, listeningPorts, hasEstablishedConn
        case holdsSleepLock, isOrphan, isHeadlessBrowser, isScreenCapture, duplicateCount, whatIsIt
        case whySuspect, riskLevel, riskAdvice, suggestedKeyword, canSelectToClose
    }
    var bucket: CheckupBucket
    var confidence: ConfidenceLevel
    var toolID: String?
    var toolName: String?
    var cpuPercent: Double
    var memoryBytes: UInt64
    var elapsedSeconds: Double
    var listeningPorts: [Int]
    var hasEstablishedConn: Bool
    var holdsSleepLock: Bool
    var isOrphan: Bool
    var isHeadlessBrowser: Bool
    var isScreenCapture: Bool
    var duplicateCount: Int
    var whatIsIt: String
    var whySuspect: String
    var riskLevel: RiskLevel
    var riskAdvice: String
    var suggestedKeyword: String
    var canSelectToClose: Bool
}

struct CheckupReport: Codable {
    var scannedAt: Date
    var systemWatts: Double?
    var batteryTelemetry: BatteryTelemetry?
    var sleepAssertions: [String]
    var aiSuspects: [CheckupItem]
    var nonAIHighDrain: [CheckupItem]
    var normalProtected: [CheckupItem]
    var rulesCorrupted: Bool
    var rulesError: String?
    var summaryText: String

    static let empty = CheckupReport(
        scannedAt: .distantPast, systemWatts: nil, sleepAssertions: [],
        aiSuspects: [], nonAIHighDrain: [], normalProtected: [],
        rulesCorrupted: false, rulesError: nil, summaryText: "点击「立即体检」开始扫描当前耗电与内存占用。"
    )
}

struct CloseOutcome: Identifiable, Hashable {
    var id: String
    var pid: Int32
    var displayName: String
    var exited: Bool
    var forcedKill: Bool
    var memoryBytes: UInt64
    var message: String
}

// MARK: - Unified Pre-Signal Safety Guard (shared by GuardService auto-close & manual close)

enum ProcessGuard {
    static let systemProtectedNames: Set<String> = [
        "launchd", "kernel_task", "windowserver", "loginwindow", "finder", "dock",
        "systemuiserver", "coreaudiod", "bluetoothd", "configd", "powerd", "mds",
        "ghostty", "terminal", "iterm2", "warp", "kitty", "alacritty", "wezterm-gui",
        "agentreap", "tailclear"
    ]

    static let userBrowserApps: Set<String> = [
        "google chrome", "safari", "arc", "microsoft edge", "firefox", "brave browser", "dia"
    ]

    static func protectedPIDs(in snapshot: [NativeProc]) -> Set<Int32> {
        let byPID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.pid, $0) })
        var protected: Set<Int32> = [0, 1, getpid()]
        // Protect our own ancestor chain.
        var cur = getpid()
        var visited = Set<Int32>()
        while cur > 1, visited.insert(cur).inserted, let p = byPID[cur] {
            protected.insert(cur)
            cur = p.parent
        }
        // Protect active retained TaskLease tasks & their observed members.
        for lease in TaskStore.list() where lease.active && lease.retained {
            protected.insert(lease.owner.pid)
            protected.insert(lease.child.pid)
            for m in lease.members { protected.insert(m.pid) }
        }
        // Protect system core, terminals, and interactive shell ancestors of live AI sessions.
        for p in snapshot {
            let base = (p.path as NSString).lastPathComponent.lowercased()
            if systemProtectedNames.contains(base) {
                protected.insert(p.pid)
            }
        }
        return protected
    }

    static func isRegularUserBrowser(path: String, command: String) -> Bool {
        let lowerPath = path.lowercased()
        if lowerPath.contains("/ms-playwright/") {
            return false
        }
        if let r = lowerPath.range(of: ".app/") {
            let app = (String(lowerPath[..<r.lowerBound]) as NSString).lastPathComponent
            return userBrowserApps.contains(app)
        }
        return false
    }

    /// Authoritative pre-signal check used immediately before ANY automatic or manual signal.
    static func refusalReason(
        pid: Int32,
        expectedBirth: UInt64,
        expectedBoot: String,
        expectedPath: String?,
        isAuto: Bool,
        config: RulesConfig,
        snapshot: [NativeProc]? = nil
    ) -> String? {
        guard pid > 1 else { return "禁止操作 PID ≤ 1" }
        guard expectedBirth > 0, expectedBoot != "unavailable", expectedBoot == NativeProcesses.boot else { return "系统已重启，记录失效" }
        guard ar_birth(pid) == expectedBirth else { return "进程身份已变更或已退出" }
        guard let curPath = ProcessTable.exePath(pid) else { return "无法核验当前进程映像" }
        let curBase = (curPath as NSString).lastPathComponent
        guard curPath == expectedPath else { return "进程已通过 exec 切换映像，已跳过" }

        guard let snap = snapshot ?? NativeProcesses.snapshotChecked(),
              snap.contains(where: { $0.pid == pid && $0.birth == expectedBirth && $0.path == curPath }) else {
            return "无法确认进程归属，已跳过"
        }
        let records = TaskStore.inspectAll()
        if records.unreadable > 0 { return "部分任务登记无法核对，已跳过" }
        let protectedTasks = records.leases.filter { $0.active && ($0.retained || isAuto) }
        if !protectedTasks.isEmpty {
            let token = NativeProcesses.tokenStatus(pid)
            guard token.readable else { return "无法核对任务标记，已跳过" }
            if protectedTasks.contains(where: { $0.token == token.value || $0.child.pid == pid || $0.members.contains(where: { $0.pid == pid }) }) {
                return "进程属于正在管理或保留的任务，请在任务列表中处理。"
            }
        }
        let protectedSet = protectedPIDs(in: snap)
        if protectedSet.contains(pid) { return "属于系统核心、终端祖先或已保留任务，禁止关闭" }

        let cmd = NativeProcesses.command(pid)
        let current = RuleStore.loadRules()
        if current.corrupted || current.config != config { return "规则已变化或损坏，请重新体检。" }
        if isRegularUserBrowser(path: curPath, command: cmd) { return "日常浏览器受保护，请在浏览器中关闭。" }
        if RuleStore.isIgnored(name: curBase, path: curPath, command: cmd, config: config) {
            return "进程在忽略白名单中"
        }
        if isAuto {
            guard !cmd.isEmpty else { return "无法重新核对进程命令，已跳过" }
            let byPID = Dictionary(uniqueKeysWithValues: snap.map { ($0.pid, $0) })
            if let proc = byPID[pid] {
                // Never auto-close an active main AI tool executable itself.
                if AIToolCatalog.matchTool(path: curPath, command: cmd) != nil && AIToolCatalog.helperKind(path: curPath, command: cmd) == nil {
                    return "属于活跃 AI 主程序本体，禁止自动关闭"
                }
                if let owner = AIToolCatalog.resolveOwnerTool(for: proc, byPID: byPID, commands: [pid: cmd]),
                   !AIToolCatalog.isMonitored(toolID: owner.id, config: config) {
                    return "所属 AI 工具已被用户取消勾选豁免"
                }
            }
        }
        return nil
    }
}

// MARK: - Manual Checkup Engine & Safe Closer

enum HealthScanner {
    static func protectedPIDs(in snapshot: [NativeProc]) -> Set<Int32> {
        ProcessGuard.protectedPIDs(in: snapshot)
    }

    static func readSleepAssertions() -> (lines: [String], byPID: [Int32: String]) {
        let out = Shell.run("/usr/bin/pmset", ["-g", "assertions"], timeout: 3).out
        let lines = out.split(separator: "\n").map(String.init).filter {
            $0.contains("pid ") && !$0.contains("(powerd)") &&
            ($0.contains("NoIdleSleepAssertion") || $0.contains("NoDisplaySleepAssertion") || $0.contains("PreventUserIdleSystemSleep"))
        }
        var byPID: [Int32: String] = [:]
        let regex = try? NSRegularExpression(pattern: #"pid\s+(\d+)\(([^)]+)\)"#)
        for line in lines {
            let ns = line as NSString
            if let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
               let pid = Int32(ns.substring(with: m.range(at: 1))) {
                byPID[pid] = line.trimmingCharacters(in: .whitespaces)
            }
        }
        return (lines, byPID)
    }

    static func readSocketSummary() -> (listening: [Int32: [Int]], established: Set<Int32>) {
        let r = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-a", "-u", "\(getuid())", "-FpnT"], timeout: 6)
        var listening: [Int32: Set<Int>] = [:]
        var established = Set<Int32>()
        var currentPID: Int32 = 0
        var lastPort: Int? = nil
        for line in r.out.split(separator: "\n") {
            if line.hasPrefix("p") {
                currentPID = Int32(line.dropFirst()) ?? 0
                lastPort = nil
            } else if line.hasPrefix("n") {
                if let colon = line.lastIndex(of: ":"), let port = Int(line[line.index(after: colon)...]) {
                    lastPort = port
                } else {
                    lastPort = nil
                }
            } else if line.hasPrefix("TST=") {
                let st = line.dropFirst(4)
                if st == "LISTEN", let port = lastPort, currentPID > 1 {
                    listening[currentPID, default: []].insert(port)
                } else if st == "ESTABLISHED", currentPID > 1 {
                    established.insert(currentPID)
                }
            }
        }
        return (listening.mapValues { Array($0).sorted() }, established)
    }

    /// Executes a live full-machine checkup. Read-only on lineage.json (GuardService is sole writer).
    static func runCheckup(sampleWindowSeconds: Double = 0.6, includeSockets: Bool = true) -> CheckupReport {
        let rulesLoad = RuleStore.loadRules()
        let config = rulesLoad.config

        let t0 = ar_clock_ns()
        let first = NativeProcesses.snapshot()
        let firstByPID = Dictionary(uniqueKeysWithValues: first.map { ($0.pid, $0) })

        if sampleWindowSeconds > 0 {
            usleep(useconds_t(min(max(sampleWindowSeconds, 0.05), 3.0) * 1_000_000))
        }
        let t1 = ar_clock_ns()
        let elapsed = max(0.05, Double(t1 - t0) / 1e9)
        let second = NativeProcesses.snapshot()

        var cpuByPID: [Int32: Double] = [:]
        var commands: [Int32: String] = [:]
        for p in second {
            if let old = firstByPID[p.pid], old.birth == p.birth, p.cpu >= old.cpu {
                cpuByPID[p.pid] = Double(p.cpu - old.cpu) / 1e9 / elapsed * 100.0
            } else {
                cpuByPID[p.pid] = 0
            }
            commands[p.pid] = NativeProcesses.command(p.pid)
        }

        // Evaluate lineage strictly in memory; never overwrite GuardService's lineage.json from manual checkup.
        let prevLineage = RuleStore.loadLineage()
        let (memLineage, confirmedOrphans) = LineageEvaluator.evaluate(
            snapshot: second, commands: commands, previous: prevLineage, config: config
        )
        let orphanByKey = Dictionary(uniqueKeysWithValues: confirmedOrphans.map { (LineageEvaluator.processKey($0.proc.identity), $0) })

        let sleepInfo = readSleepAssertions()
        let sockets = includeSockets ? readSocketSummary() : (listening: [:], established: [])
        let telemetry = GuardService.batteryTelemetry()

        return buildReport(
            snapshot: second,
            commands: commands,
            cpuByPID: cpuByPID,
            lineage: memLineage,
            orphanByKey: orphanByKey,
            sleepAssertions: sleepInfo.lines,
            sleepLockPIDs: sleepInfo.byPID,
            listeningPorts: sockets.listening,
            establishedPIDs: sockets.established,
            systemWatts: telemetry?.systemWatts,
            batteryTelemetry: telemetry,
            rulesLoad: rulesLoad
        )
    }

    static func buildReport(
        snapshot: [NativeProc],
        commands: [Int32: String],
        cpuByPID: [Int32: Double],
        lineage: LineageState,
        orphanByKey: [String: LineageOrphanCandidate],
        sleepAssertions: [String],
        sleepLockPIDs: [Int32: String],
        listeningPorts: [Int32: [Int]],
        establishedPIDs: Set<Int32>,
        systemWatts: Double?,
        batteryTelemetry: BatteryTelemetry? = nil,
        rulesLoad: RulesLoadResult,
        nowEpoch: Double = Date().timeIntervalSince1970
    ) -> CheckupReport {
        let config = rulesLoad.config
        let protectedSet = protectedPIDs(in: snapshot)
        let byPID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.pid, $0) })

        var helperCounts: [String: Int] = [:]
        var procOwnerTool: [Int32: (id: String, name: String, defaultAutoSafe: Bool)] = [:]

        for p in snapshot {
            let cmd = commands[p.pid] ?? p.path
            var owner = AIToolCatalog.resolveOwnerTool(for: p, byPID: byPID, commands: commands).map { ($0.id, $0.name, $0.defaultAutoSafe) }
            if owner == nil, let lin = lineage.entries[LineageEvaluator.processKey(p.identity)] {
                owner = (lin.ownerToolID, lin.ownerToolName, true)
            }
            if let owner {
                procOwnerTool[p.pid] = owner
                if let helper = AIToolCatalog.helperKind(path: p.path, command: cmd) {
                    helperCounts["\(owner.0)::\(helper)", default: 0] += 1
                }
            }
        }

        var aiSuspects: [CheckupItem] = []
        var nonAIHighDrain: [CheckupItem] = []
        var normalProtected: [CheckupItem] = []

        let cpuWarn = max(35.0, min(config.builtinRedlines.cpuThresholdPercent, 60.0))
        let memWarnBytes = UInt64(max(512, config.builtinRedlines.memoryThresholdMB)) * 1024 * 1024

        for p in snapshot {
            let base = (p.path as NSString).lastPathComponent
            let cmd = commands[p.pid] ?? p.path
            let cpu = cpuByPID[p.pid] ?? 0
            let elapsedSec = max(0, nowEpoch - p.start)
            let key = LineageEvaluator.processKey(p.identity)
            let isProtected = protectedSet.contains(p.pid)
            let isIgnored = RuleStore.isIgnored(name: base, path: p.path, command: cmd, config: config)
            let holdsSleep = sleepLockPIDs[p.pid] != nil
            let ports = listeningPorts[p.pid] ?? []
            let hasConn = establishedPIDs.contains(p.pid)
            let isOrphan = p.parent == 1
            let helper = AIToolCatalog.helperKind(path: p.path, command: cmd)
            let directTool = AIToolCatalog.matchTool(path: p.path, command: cmd)
            let ownerTool = procOwnerTool[p.pid]
            let isAI = ownerTool != nil || helper != nil
            let isHeadless = helper?.contains("浏览器") == true
            let lowerBase = base.lowercased()
            let lowerCmd = cmd.lowercased()
            let isScreenCapture = lowerBase == "replayd" || lowerBase == "screencapture" || lowerCmd.contains("skycomputeruseservice")
            let orphanCandidate = orphanByKey[key]
            let isAntigravityOrphan = AntigravitySidecarRule.isConfirmedOrphanSidecar(
                proc: p, command: cmd, config: config, lineage: lineage, observedOrphanSeconds: isOrphan ? elapsedSec : 0
            )
            let dupCount: Int = {
                guard let helper, let owner = ownerTool else { return 1 }
                return helperCounts["\(owner.0)::\(helper)"] ?? 1
            }()

            let sanitizedPath = AIAssistDiagnoser.redactPath(p.path)
            let displayName = friendlyDisplayName(base: base, path: p.path, helper: helper, toolName: ownerTool?.1, isScreenCapture: isScreenCapture)

            let interestingNormal = directTool != nil || p.rss >= 300 * 1024 * 1024 || cpu >= 15.0 || holdsSleep || isIgnored

            if isProtected || isIgnored {
                if interestingNormal || isIgnored {
                    normalProtected.append(CheckupItem(
                        id: key, pid: p.pid, birth: p.birth, boot: NativeProcesses.boot, ppid: p.parent,
                        name: base, displayName: displayName, sanitizedPath: sanitizedPath, executablePath: p.path,
                        bucket: .normalProtected, confidence: .protected,
                        toolID: ownerTool?.0, toolName: ownerTool?.1,
                        cpuPercent: cpu, memoryBytes: p.rss, elapsedSeconds: elapsedSec,
                        listeningPorts: ports, hasEstablishedConn: hasConn, holdsSleepLock: holdsSleep,
                        isOrphan: isOrphan, isHeadlessBrowser: isHeadless, isScreenCapture: isScreenCapture,
                        duplicateCount: dupCount,
                        whatIsIt: isIgnored ? "已加入你的忽略白名单的进程（\(base)）。" : "系统核心、终端祖先或已保留任务（\(base)）。",
                        whySuspect: isIgnored ? "你已设为忽略，默认不再报警。" : "维持系统或当前窗口正常运行，禁止自动关闭。",
                        riskLevel: .high,
                        riskAdvice: "受保护项，请勿关闭。",
                        suggestedKeyword: base,
                        canSelectToClose: false
                    ))
                }
                continue
            }

            if let tool = ownerTool, !AIToolCatalog.isMonitored(toolID: tool.0, config: config) {
                if directTool != nil || p.rss >= 200 * 1024 * 1024 || cpu >= 20 {
                    normalProtected.append(CheckupItem(
                        id: key, pid: p.pid, birth: p.birth, boot: NativeProcesses.boot, ppid: p.parent,
                        name: base, displayName: displayName, sanitizedPath: sanitizedPath, executablePath: p.path,
                        bucket: .normalProtected, confidence: .protected,
                        toolID: tool.0, toolName: tool.1,
                        cpuPercent: cpu, memoryBytes: p.rss, elapsedSeconds: elapsedSec,
                        listeningPorts: ports, hasEstablishedConn: hasConn, holdsSleepLock: holdsSleep,
                        isOrphan: isOrphan, isHeadlessBrowser: isHeadless, isScreenCapture: isScreenCapture,
                        duplicateCount: dupCount,
                        whatIsIt: "属于 \(tool.1) 的进程。",
                        whySuspect: "你在「AI 工具监控」中取消了该工具的勾选，当前豁免检测。",
                        riskLevel: .medium,
                        riskAdvice: "如需重新纳入体检，请到「AI 工具监控」重新勾选。",
                        suggestedKeyword: base,
                        canSelectToClose: false
                    ))
                }
                continue
            }

            if isAI {
                let isConfirmed = orphanCandidate != nil || isAntigravityOrphan
                let isSuspiciousAI = isConfirmed
                    || isHeadless
                    || (isOrphan && helper != nil)
                    || (cpu >= cpuWarn)
                    || (helper != nil && dupCount >= 3 && p.rss >= 60 * 1024 * 1024)
                    || (helper != nil && !ports.isEmpty && !hasConn && elapsedSec >= 300)
                    || (holdsSleep && elapsedSec >= 1800)

                if isSuspiciousAI {
                    let (what, why, risk, advice) = explainAISuspect(
                        base: base, helper: helper, toolName: ownerTool?.1,
                        isConfirmedOrphan: isConfirmed, isAntigravityOrphan: isAntigravityOrphan,
                        isHeadless: isHeadless, cpu: cpu, rss: p.rss, elapsedSec: elapsedSec,
                        ports: ports, hasConn: hasConn, holdsSleep: holdsSleep, dupCount: dupCount,
                        isMainApp: directTool != nil && helper == nil
                    )
                    aiSuspects.append(CheckupItem(
                        id: key, pid: p.pid, birth: p.birth, boot: NativeProcesses.boot, ppid: p.parent,
                        name: base, displayName: displayName, sanitizedPath: sanitizedPath, executablePath: p.path,
                        bucket: .aiSuspect, confidence: isConfirmed ? .confirmed : .suspected,
                        toolID: ownerTool?.0, toolName: ownerTool?.1 ?? "未知 AI 工具",
                        cpuPercent: cpu, memoryBytes: p.rss, elapsedSeconds: elapsedSec,
                        listeningPorts: ports, hasEstablishedConn: hasConn, holdsSleepLock: holdsSleep,
                        isOrphan: isOrphan, isHeadlessBrowser: isHeadless, isScreenCapture: isScreenCapture,
                        duplicateCount: dupCount,
                        whatIsIt: what, whySuspect: why, riskLevel: risk, riskAdvice: advice,
                        suggestedKeyword: helper != nil ? base : (ownerTool?.1 ?? base),
                        canSelectToClose: true
                    ))
                    continue
                }

                if directTool != nil || p.rss >= 250 * 1024 * 1024 {
                    normalProtected.append(CheckupItem(
                        id: key, pid: p.pid, birth: p.birth, boot: NativeProcesses.boot, ppid: p.parent,
                        name: base, displayName: displayName, sanitizedPath: sanitizedPath, executablePath: p.path,
                        bucket: .normalProtected, confidence: .protected,
                        toolID: ownerTool?.0, toolName: ownerTool?.1,
                        cpuPercent: cpu, memoryBytes: p.rss, elapsedSeconds: elapsedSec,
                        listeningPorts: ports, hasEstablishedConn: hasConn, holdsSleepLock: holdsSleep,
                        isOrphan: isOrphan, isHeadlessBrowser: isHeadless, isScreenCapture: isScreenCapture,
                        duplicateCount: dupCount,
                        whatIsIt: "正在正常运行的 \(ownerTool?.1 ?? base) 进程。",
                        whySuspect: "当前负载正常且主程序在线，不属于残留。",
                        riskLevel: .medium,
                        riskAdvice: "正在使用中，无需关闭。",
                        suggestedKeyword: base,
                        canSelectToClose: false
                    ))
                }
                continue
            }

            let customMatched = config.customRules.first { RuleStore.matchesCustomRule($0, name: base, path: p.path, command: cmd, isAI: false) }
            let isNonAIDrain = isScreenCapture
                || cpu >= cpuWarn
                || p.rss >= memWarnBytes
                || (holdsSleep && elapsedSec >= 1800)
                || customMatched != nil

            if isNonAIDrain {
                let (what, why, risk, advice) = explainNonAIDrain(
                    base: base, path: p.path, isScreenCapture: isScreenCapture,
                    cpu: cpu, rss: p.rss, elapsedSec: elapsedSec,
                    holdsSleep: holdsSleep, matchedRuleName: customMatched?.name
                )
                nonAIHighDrain.append(CheckupItem(
                    id: key, pid: p.pid, birth: p.birth, boot: NativeProcesses.boot, ppid: p.parent,
                    name: base, displayName: displayName, sanitizedPath: sanitizedPath, executablePath: p.path,
                    bucket: .nonAIHighDrain, confidence: .suspected,
                    toolID: nil, toolName: nil,
                    cpuPercent: cpu, memoryBytes: p.rss, elapsedSeconds: elapsedSec,
                    listeningPorts: ports, hasEstablishedConn: hasConn, holdsSleepLock: holdsSleep,
                    isOrphan: isOrphan, isHeadlessBrowser: false, isScreenCapture: isScreenCapture,
                    duplicateCount: 1,
                    whatIsIt: what, whySuspect: why, riskLevel: risk, riskAdvice: advice,
                    suggestedKeyword: base,
                    canSelectToClose: true
                ))
            }
        }

        aiSuspects.sort {
            if ($0.confidence == .confirmed) != ($1.confidence == .confirmed) { return $0.confidence == .confirmed }
            if abs($0.cpuPercent - $1.cpuPercent) > 5 { return $0.cpuPercent > $1.cpuPercent }
            return $0.memoryBytes > $1.memoryBytes
        }
        nonAIHighDrain.sort {
            if $0.isScreenCapture != $1.isScreenCapture { return $0.isScreenCapture }
            if abs($0.cpuPercent - $1.cpuPercent) > 5 { return $0.cpuPercent > $1.cpuPercent }
            return $0.memoryBytes > $1.memoryBytes
        }
        normalProtected.sort { $0.memoryBytes > $1.memoryBytes }

        let summary: String
        if aiSuspects.isEmpty && nonAIHighDrain.isEmpty {
            summary = "目前很干净：没有发现明显的 AI 残留或异常高耗电进程。"
        } else {
            summary = "发现 \(aiSuspects.count) 项疑似 AI 残留、\(nonAIHighDrain.count) 项高耗电非 AI 进程（只查内存/CPU/能耗，不碰硬盘）。"
        }

        return CheckupReport(
            scannedAt: Date(),
            systemWatts: systemWatts,
            batteryTelemetry: batteryTelemetry,
            sleepAssertions: sleepAssertions,
            aiSuspects: Array(aiSuspects.prefix(40)),
            nonAIHighDrain: Array(nonAIHighDrain.prefix(25)),
            normalProtected: Array(normalProtected.prefix(25)),
            rulesCorrupted: rulesLoad.corrupted,
            rulesError: rulesLoad.errorMessage,
            summaryText: summary
        )
    }

    // MARK: - Beginner-Friendly Plain-Chinese Explanations

    private static func friendlyDisplayName(base: String, path: String, helper: String?, toolName: String?, isScreenCapture: Bool) -> String {
        if isScreenCapture { return "录屏/截屏服务（\(base)）" }
        if let helper, let toolName { return "\(toolName) · \(helper)" }
        if let helper { return helper }
        if let r = path.range(of: ".app/") {
            let app = (String(path[..<r.lowerBound]) as NSString).lastPathComponent
            if app.lowercased() != base.lowercased() { return "\(app)（\(base)）" }
            return app
        }
        return base
    }

    private static func explainAISuspect(
        base: String, helper: String?, toolName: String?, isConfirmedOrphan: Bool,
        isAntigravityOrphan: Bool, isHeadless: Bool, cpu: Double, rss: UInt64,
        elapsedSec: Double, ports: [Int], hasConn: Bool, holdsSleep: Bool,
        dupCount: Int, isMainApp: Bool
    ) -> (what: String, why: String, risk: RiskLevel, advice: String) {
        let owner = toolName ?? "AI 工具"
        let memStr = Fmt.bytes(Int64(rss))
        let durStr = Fmt.duration(elapsedSec)

        let what: String
        if isAntigravityOrphan {
            what = "反重力（Antigravity）以前留下的后台插件进程（\(helper ?? base)）。"
        } else if isHeadless {
            what = "\(owner) 启动的自动化无头浏览器（不会显示窗口，但在后台吃内存和电）。"
        } else if let helper {
            what = "\(owner) 拉起的后台组件：\(helper)（进程名 \(base)）。"
        } else {
            what = "\(owner) 相关的运行进程（\(base)）。"
        }

        var reasons: [String] = []
        if isAntigravityOrphan {
            reasons.append("原来的主程序已经重启或退出，它变成了无主孤儿，且没有任何活跃连接，已挂机 \(durStr)")
        } else if isConfirmedOrphan {
            reasons.append("启动它的 \(owner) 主程序已经彻底关闭，但它还赖在后台占着 \(memStr) 内存")
        }
        if isHeadless {
            reasons.append("后台无头浏览器常在对话结束或切换后忘记关闭，当前占着 \(memStr) 内存、已运行 \(durStr)")
        }
        if cpu >= 50 {
            reasons.append("当前 CPU 飙到 \(Int(cpu.rounded()))%（100% 表示跑满一颗核心），持续这样会让电脑明显发热掉电")
        }
        if dupCount >= 3 {
            reasons.append("同款组件在后台重复开了 \(dupCount) 份，容易把内存越堆越高")
        }
        if !ports.isEmpty && !hasConn && elapsedSec >= 300 {
            reasons.append("它占着本地端口 \(ports.prefix(3).map(String.init).joined(separator: "/"))，但没有任何程序连着它")
        }
        if holdsSleep {
            reasons.append("它正在阻止 Mac 自动休眠，合盖或放着不用也会持续掉电")
        }
        if reasons.isEmpty {
            reasons.append("已运行 \(durStr)，当前占着 \(memStr) 内存，疑似任务结束后未收尾")
        }
        let why = reasons.joined(separator: "；") + "。"

        let risk: RiskLevel
        let advice: String
        if isConfirmedOrphan || isAntigravityOrphan {
            risk = .low
            advice = "原主程序已退出，请确认没有其他任务在使用这个组件。"
        } else if isHeadless && !isMainApp {
            risk = .low
            advice = "关闭它可能中断网页自动化任务，请先确认任务已结束。"
        } else if isMainApp {
            risk = .high
            advice = "高风险：这是 AI 主程序本体，关闭会直接退出该软件，请先确认没有正在跑的对话。"
        } else {
            risk = .medium
            advice = "中风险：所属 AI 主程序还在开着，关闭可能打断它后台正在跑的工具或脚本，建议确认用完了再关。"
        }
        return (what, why, risk, advice)
    }

    private static func explainNonAIDrain(
        base: String, path: String, isScreenCapture: Bool,
        cpu: Double, rss: UInt64, elapsedSec: Double,
        holdsSleep: Bool, matchedRuleName: String?
    ) -> (what: String, why: String, risk: RiskLevel, advice: String) {
        let memStr = Fmt.bytes(Int64(rss))
        let durStr = Fmt.duration(elapsedSec)

        let what: String
        if isScreenCapture {
            what = "系统录屏/截屏相关服务（\(base)），常见于 AI 桌面操作（Computer Use）或录屏工具。"
        } else if let r = path.range(of: ".app/") {
            let app = (String(path[..<r.lowerBound]) as NSString).lastPathComponent
            what = "非 AI 应用「\(app)」的进程（\(base)）。"
        } else {
            what = "非 AI 后台进程（\(base)）。"
        }

        var reasons: [String] = []
        if isScreenCapture {
            reasons.append("录屏/持续截屏会同时拉高显卡和 WindowServer 耗电，即使 CPU 数字看起来不高也会让电脑发烫")
        }
        if cpu >= 50 {
            reasons.append("当前占用了 \(Int(cpu.rounded()))% CPU，是明显的高耗电源头")
        }
        if rss >= 1024 * 1024 * 1024 {
            reasons.append("当前吃掉了 \(memStr) 内存（已运行 \(durStr)）")
        }
        if holdsSleep {
            reasons.append("它正在阻止电脑自动休眠")
        }
        if let matchedRuleName {
            reasons.append("命中了你添加的自定义规则「\(matchedRuleName)」")
        }
        if reasons.isEmpty {
            reasons.append("资源占用偏高（CPU \(Int(cpu))%，内存 \(memStr)），仅供你人工确认")
        }
        let why = reasons.joined(separator: "；") + "。"

        let risk: RiskLevel = isScreenCapture ? .medium : .high
        let advice = "非 AI 进程默认绝不自动关闭。如果你现在没在用它，可以勾选关掉；如果它经常偷偷耗电，可点「加入规则」先设为仅提醒。"
        return (what, why, risk, advice)
    }

    // MARK: - Safe Batch Close (Fresh Pre-Signal Guard + exePath Recheck + errno Verification)

    static func close(items: [CheckupItem], allowForceKill: Bool, source: String = "手动体检", ruleName: String = "人工勾选关闭") -> [CloseOutcome] {
        let config = RuleStore.loadRules().config
        var results: [CloseOutcome] = []

        for item in items {
            let identity = ProcessIdentity(pid: item.pid, birth: item.birth, boot: item.boot)
            guard item.canSelectToClose else {
                results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: "受保护进程，已拒绝关闭"))
                continue
            }
            if !identity.alive {
                let probe = kill(item.pid, 0)
                if probe == -1 && errno == ESRCH {
                    results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: true, forcedKill: false, memoryBytes: item.memoryBytes, message: "操作前该进程已自行退出"))
                    RuleStore.appendLog(ActionLogEntry(source: source, ruleName: ruleName, processName: item.name, pid: item.pid, toolName: item.toolName, memoryBytes: item.memoryBytes, outcome: "已确认退出", detail: "操作前已自行退出"))
                } else {
                    results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: "无法核验进程身份或已发生 PID 复用，已跳过"))
                    RuleStore.appendLog(ActionLogEntry(source: source, ruleName: ruleName, processName: item.name, pid: item.pid, toolName: item.toolName, memoryBytes: 0, outcome: "身份变更跳过", detail: "发信号前身份不匹配"))
                }
                continue
            }

            if let refused = ProcessGuard.refusalReason(
                pid: item.pid, expectedBirth: item.birth, expectedBoot: item.boot,
                expectedPath: item.executablePath, isAuto: false, config: config
            ) {
                results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: refused))
                RuleStore.appendLog(ActionLogEntry(source: source, ruleName: ruleName, processName: item.name, pid: item.pid, toolName: item.toolName, memoryBytes: 0, outcome: "安全跳过", detail: refused))
                continue
            }

            guard ProcessTable.exePath(item.pid) == item.executablePath, identity.alive else {
                results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: "进程已变化，未发出退出请求"))
                continue
            }
            let rcTerm = kill(item.pid, SIGTERM)
            if rcTerm != 0 && errno != ESRCH {
                let msg = "发送温和退出信号失败（errno \(errno)）"
                results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: msg))
                RuleStore.appendLog(ActionLogEntry(source: source, ruleName: ruleName, processName: item.name, pid: item.pid, toolName: item.toolName, memoryBytes: 0, outcome: "发送失败", detail: msg))
                continue
            }

            let termDeadline = ar_clock_ns() + 2_500_000_000
            while identity.alive && ar_clock_ns() < termDeadline { usleep(80_000) }

            var forced = false
            if identity.alive && allowForceKill {
                if let refusedBeforeKill = ProcessGuard.refusalReason(
                    pid: item.pid, expectedBirth: item.birth, expectedBoot: item.boot,
                    expectedPath: item.executablePath, isAuto: false, config: config
                ) {
                    results.append(CloseOutcome(id: item.id, pid: item.pid, displayName: item.displayName, exited: false, forcedKill: false, memoryBytes: 0, message: "升级强杀前复核未通过：\(refusedBeforeKill)"))
                    RuleStore.appendLog(ActionLogEntry(source: source, ruleName: ruleName, processName: item.name, pid: item.pid, toolName: item.toolName, memoryBytes: 0, outcome: "安全跳过", detail: refusedBeforeKill))
                    continue
                }
                let rcKill = ProcessTable.exePath(item.pid) == item.executablePath && identity.alive ? kill(item.pid, SIGKILL) : -1
                if rcKill == 0 {
                    forced = true
                    let killDeadline = ar_clock_ns() + 1_200_000_000
                    while identity.alive && ar_clock_ns() < killDeadline { usleep(80_000) }
                }
            }

            let exited = !identity.alive && (kill(item.pid, 0) == -1 && errno == ESRCH || ar_birth(item.pid) != item.birth)
            let outcomeText = exited ? (forced ? "已强杀退出" : "已确认退出") : "仍存活"
            let detail = exited
                ? (forced ? "温和退出超时，已强制结束并核验消失" : "温和退出并核验消失，约释放 \(Fmt.bytes(Int64(item.memoryBytes)))")
                : "已发送关闭信号但进程仍存活，可勾选允许强制结束重试"

            RuleStore.appendLog(ActionLogEntry(
                source: source, ruleName: ruleName, processName: item.name, pid: item.pid,
                toolName: item.toolName, memoryBytes: exited ? item.memoryBytes : 0,
                outcome: outcomeText, detail: detail
            ))
            results.append(CloseOutcome(
                id: item.id, pid: item.pid, displayName: item.displayName,
                exited: exited, forcedKill: forced, memoryBytes: exited ? item.memoryBytes : 0, message: detail
            ))
        }
        return results
    }
}
