import Foundation
import AppKit
import Darwin
import ProcessNative
import ServiceManagement

enum NativeCLI {
    static let version = "0.2.4-preview.1"
    static let help = """
    TailClear 清尾
    ai-task run --timeout SECONDS [--label NAME] -- COMMAND [ARGS...]
    ai-task run --tool NAME -- COMMAND [ARGS...]
    ai-task status | doctor | checkup [--fast] [--json] | tools [--json] | rules
    ai-task retain TASK-ID REASON | stop TASK-ID | sweep [--dry-run]
    ai-task --mcp | --version | --help
    """
    static var signalNumber: Int32 = 0
    static var executable: String {
        Bundle.main.executablePath
            ?? ProcessTable.exePath(getpid())
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func printJSON<T: Encodable>(_ object: T) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(object) { print(String(decoding: data, as: UTF8.self)) }
    }

    static func pointers<T>(_ args: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> T) -> T {
        var values = args.map { strdup($0) } + [nil]
        defer { for v in values { if let v { free(v) } } }
        return values.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }

    static func handle(_ args: [String]) -> Int32? {
        guard let first = args.first else { return nil }
        do {
            switch first {
            case "--bootstrap":
                guard args.count >= 4, let fd = Int32(args[1]), let detached = Int32(args[2]) else { return 2 }
                return pointers(Array(args.dropFirst(3))) { ar_bootstrap(fd, detached, $0) }
            case "run": return try run(Array(args.dropFirst()))
            case "--daemon":
                let idle = args.firstIndex(of: "--idle-exit").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 0
                return try GuardService.serve(idleExit: idle)
            case "sweep":
                if args.contains("--dry-run") {
                    printJSON(TaskStore.list().filter { $0.active && !$0.owner.alive }.map { $0.id })
                } else { print("completed \(TaskCollector.sweep()) task(s)") }; return 0
            case "status": printJSON(TaskStore.list().filter { $0.internalTask != true }.map(TaskViewRecord.init)); return 0
            case "doctor", "--doctor":
                let health = GuardService.health(); printJSON(health); return health.healthy ? 0 : 1
            case "stop", "retain":
                guard args.count >= 2 else { return 2 }
                if first == "stop" {
                    guard try TaskCollector.stop(args[1]) else {
                        fputs("TailClear: cleanup not confirmed. Check status.\n", stderr)
                        return 75
                    }
                }
                else { try TaskStore.retain(args[1], reason: args.dropFirst(2).joined(separator: " ")) }; return 0
            case "monitor": printJSON(GuardService.loadMetrics()); return 0
            case "checkup":
                let fast = args.contains("--fast")
                let report = HealthScanner.runCheckup(sampleWindowSeconds: fast ? 0.1 : 0.6, includeSockets: !fast)
                if args.contains("--json") { printJSON(report) } else { print(report.summaryText) }
                return 0
            case "tools":
                let cfg = RuleStore.loadRules().config
                let snap = NativeProcesses.snapshot()
                var cmds: [Int32: String] = [:]
                for p in snap { cmds[p.pid] = NativeProcesses.command(p.pid) }
                let tools = AIToolCatalog.discover(snapshot: snap, commands: cmds, config: cfg)
                if args.contains("--json") { printJSON(tools) } else {
                    for t in tools { print("\(t.enabled ? "[✓]" : "[ ]") \(t.name) (\(t.surfaces.joined(separator: "/"))) running=\(t.running)") }
                }
                return 0
            case "rules":
                let load = RuleStore.loadRules()
                struct RulesExport: Codable { let corrupted: Bool; let error: String?; let config: RulesConfig }
                printJSON(RulesExport(corrupted: load.corrupted, error: load.errorMessage, config: load.config))
                return load.corrupted ? 1 : 0
            case "--v2-selftest":
                return runV2SelfTest()
            case "--register-service":
                try GuardService.registerBackground(); printJSON(GuardService.health()); return 0
            case "--unregister-service": try GuardService.unregisterBackground(); return 0
            case "--verify-service-stopped": try GuardService.verifyStopped(); return 0
            case "--stop-daemon": try TaskStore.prepare(); try Data().write(to: URL(fileURLWithPath: TaskStore.root + "/stop-service")); return 0
            case "--help", "-h", "help": print(help); return 0
            case "--version": print("TailClear " + version); return 0
            case "--maintenance":
                guard args.count == 2 else { return 2 }
                let status = try TaskStore.lock("maintenance", nonblocking: true) {
                    // Older previews do not hold the shared maintenance lock while the UI runs.
                    let root = ProcessInfo.processInfo.environment["AGENTREAP_INSTALL_ROOT"]
                        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
                    let targets = ["TailClear.app", "AgentReap.app"].map {
                        URL(fileURLWithPath: root).appendingPathComponent($0).resolvingSymlinksInPath().path
                    }
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "local.agentreap.app")
                    if running.contains(where: { app in
                        guard app.processIdentifier != getpid(), !app.isTerminated, app.activationPolicy != .prohibited,
                              let url = app.bundleURL else { return false }
                        return targets.contains(url.resolvingSymlinksInPath().path)
                    }) {
                        fputs("Quit TailClear from the menu bar before updating or uninstalling.\n", stderr)
                        return Int32(4)
                    }
                    let script = Process()
                    script.executableURL = URL(fileURLWithPath: "/bin/bash")
                    script.arguments = [args[1], "--locked"]
                    try script.run()
                    script.waitUntilExit()
                    return script.terminationStatus
                }
                guard let status else {
                    fputs("TailClear: quit TailClear from the menu bar and wait for any installation or task startup to finish.\n", stderr)
                    return 4
                }
                return status
            case "--has-active-tasks":
                let records = TaskStore.inspectAll()
                if records.unreadable > 0 {
                    fputs("TailClear: cannot verify every task. Check doctor before continuing.\n", stderr)
                    return 2
                }
                return records.leases.contains(where: { $0.active }) ? 0 : 1
            case "--native-selftest": return args.contains("--extended") ? NativeTests.extended() : NativeTests.run()
            case "browser":
                guard args.count > 2, args[1] == "--" else { return 2 }
                let command = Array(args.dropFirst(2))
                let attached = command.contains("connect") || command.contains("--cdp") || command.contains("--auto-connect") || command.contains { $0.hasPrefix("--cdp=") }
                if !attached && getenv("AGENT_BROWSER_IDLE_TIMEOUT_MS") == nil && getenv("AGENT_BROWSER_CDP") == nil { setenv("AGENT_BROWSER_IDLE_TIMEOUT_MS", "900000", 1) }
                return pointers(command) { execvp($0[0]!, $0); return 127 }
            default: return nil
            }
        } catch { fputs("TailClear: \(error.localizedDescription)\n", stderr); return 2 }
    }

    static func run(_ args: [String]) throws -> Int32 {
        guard let separator = args.firstIndex(of: "--"), separator + 1 < args.count else { throw TaskStore.error("run [--timeout seconds] [--label name] [--tool codex] -- command args") }
        var label = "临时任务", timeout: Double?, interactive = false, internalCommand = false
        var i = 0
        while i < separator {
            switch args[i] {
            case "--timeout": i += 1; guard i < separator, let n = Double(args[i]), n >= 0.2, n <= 604800 else { throw TaskStore.error("Invalid timeout") }; timeout = n
            case "--label": i += 1; guard i < separator else { throw TaskStore.error("Missing label") }; label = String(args[i].prefix(80))
            case "--tool": i += 1; guard i < separator else { throw TaskStore.error("Missing tool") }; label = args[i]; interactive = true
            case "--interactive": interactive = true
            case "--internal": internalCommand = true
            default: throw TaskStore.error("Unknown argument \(args[i])")
            }; i += 1
        }
        if !interactive && timeout == nil { throw TaskStore.error("Temporary tasks require --timeout") }
        let launched = try TaskStore.lock("maintenance", nonblocking: true, shared: true) {
            if !internalCommand && ProcessInfo.processInfo.environment["AGENTREAP_NO_DAEMON"] != "1" { try GuardService.ensure() }
            let id = UUID().uuidString, token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
            var gate: Int32 = -1
            let pid = pointers(Array(args[(separator + 1)...])) { ar_spawn(executable, $0, token, interactive ? 0 : 1, &gate) }
            guard pid > 1 else { throw TaskStore.error("Could not start task: \(String(cString: strerror(errno)))") }
            var gateOpen = true
            defer { if gateOpen { close(gate) } }
            let child = NativeProcesses.identity(pid)
            guard child.birth != 0, NativeProcesses.boot != "unavailable" else { throw TaskStore.error("Cannot establish child identity") }
            let lease = TaskLease(
                id: id, token: token, label: label, cwd: FileManager.default.currentDirectoryPath,
                owner: NativeProcesses.identity(getpid()), child: child,
                deadline: timeout.map { ar_clock_ns() + UInt64($0 * 1e9) }, internalTask: internalCommand
            )
            try TaskStore.create(lease)
            signal(SIGPIPE, SIG_IGN)
            for sig in [SIGTERM, SIGHUP] { signal(sig) { NativeCLI.signalNumber = $0 } }
            if interactive { signal(SIGINT, SIG_IGN); signal(SIGQUIT, SIG_IGN) } else { signal(SIGINT) { NativeCLI.signalNumber = $0 } }
            var byte: UInt8 = 49
            guard Darwin.write(gate, &byte, 1) == 1 else { throw TaskStore.error("Task launch gate failed") }
            close(gate); gateOpen = false
            return lease
        }
        guard let lease = launched else { throw TaskStore.error("Installation or removal is in progress") }
        let id = lease.id, pid = lease.child.pid
        var status: Int32 = 0, code: Int32 = 0, forced = false
        var lastKnown = lease
        while true {
            var shouldBreak = false
            autoreleasepool {
                let wait = waitpid(pid, &status, WNOHANG)
                if wait == pid {
                    code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f); shouldBreak = true; return
                }
                if wait < 0 && errno != EINTR { code = 1; shouldBreak = true; return }
                if signalNumber != 0 { code = 128 + signalNumber; forced = true; shouldBreak = true; return }
                if let current = TaskStore.load(id) { lastKnown = current }
                if lastKnown.stopRequested { code = 143; forced = true; shouldBreak = true; return }
                if let deadline = lastKnown.deadline, ar_clock_ns() >= deadline {
                    // Commit timeout under the same locks as retain, then act on the winner.
                    do {
                        let expired = try TaskStore.markExpiredIfDue(id)
                        guard expired || (lastKnown.state == "stopping" && lastKnown.exitCode == 124) else { return }
                    } catch {
                        // If the record vanished, enforce the last confirmed launch deadline.
                        if let current = TaskStore.load(id), current.retained { lastKnown = current; return }
                    }
                    code = 124; forced = true; shouldBreak = true; return
                }
            }
            if shouldBreak { break }
            usleep(200_000)
        }
        let cleaned: Bool
        do {
            try TaskStore.update(id) {
                if $0.exitCode == 124 { code = 124 }
                $0.exitCode = code
                if forced && !$0.retained { $0.stopRequested = true }
            }
            cleaned = try TaskCollector.cleanup(id)
        } catch {
            fputs("TailClear: task record unavailable. Check doctor.\n", stderr)
            if !lastKnown.retained {
                if !TaskCollector.collect(lease, record: { _ in }) {
                    fputs("TailClear: cleanup not confirmed.\n", stderr)
                }
            }
            _ = waitpid(pid, &status, WNOHANG)
            return code == 0 ? 75 : code
        }
        _ = waitpid(pid, &status, WNOHANG)
        var final = TaskStore.load(id)
        if !cleaned {
            let until = ar_clock_ns() + 6_000_000_000
            while let current = final, current.active, !current.retained,
                  current.state != "needsAttention", ar_clock_ns() < until {
                usleep(100_000)
                final = TaskStore.load(id)
            }
            if final == nil || (final?.active == true && final?.retained != true) {
                fputs("TailClear: cleanup not confirmed. Check status and doctor.\n", stderr)
                if code == 0 { code = 75 }
            }
        }
        if internalCommand, final?.active == false {
            unlink(TaskStore.tasks + "/" + id + ".json")
            unlink(TaskStore.root + "/locks/" + id + ".lock")
            unlink(TaskStore.root + "/locks/cleanup-" + id + ".lock")
        }
        return code
    }

    /// Deterministic unit tests for all v2 rules, lineage, sleep reset, circuit breaker, and redaction.
    static func runV2SelfTest() -> Int32 {
        var passed: [String] = []

        // 1) AI tool auto-discovery + opt-out
        var cfg = RulesConfig()
        cfg.monitorAllAITools = true
        cfg.disabledToolIDs = ["local-llm"]
        let fakeApps = [
            AIToolCatalog.AppBundleInfo(name: "Claude", bundleID: "com.anthropic.claudefordesktop", path: "/Applications/Claude.app"),
            AIToolCatalog.AppBundleInfo(name: "Windsurf", bundleID: "com.exafunction.windsurf", path: "/Applications/Windsurf.app"),
            AIToolCatalog.AppBundleInfo(name: "vMLX", bundleID: "com.vmlx.app", path: "/Applications/vMLX.app")
        ]
        let discovered = AIToolCatalog.discover(snapshot: [], commands: [:], config: cfg, installedApps: fakeApps)
        guard discovered.contains(where: { $0.id == "claude" && $0.enabled }) else { fputs("FAIL: claude discovery\n", stderr); return 1 }
        guard discovered.contains(where: { $0.id == "discovered:windsurf" && $0.discoveredDynamically && $0.enabled }) else { fputs("FAIL: dynamic windsurf discovery\n", stderr); return 1 }
        guard discovered.contains(where: { $0.id == "local-llm" && !$0.enabled }) else { fputs("FAIL: opt-out disable\n", stderr); return 1 }
        guard PathName.lastComponent("/Applications/\u{0301}Windsurf Preview.app/Contents/MacOS/Windsurf") == "Windsurf",
              PathName.parentDirectory("foo//bar//") == "foo",
              PathName.parentDirectory("/Applications/\u{0301}Windsurf Preview.app/Contents/MacOS/Windsurf") == "/Applications/\u{0301}Windsurf Preview.app/Contents/MacOS" else {
            fputs("FAIL: PathName UTF-8 slash boundary\n", stderr); return 1
        }
        let combiningPath = "/Applications/\u{0301}Windsurf Preview.app/Contents/MacOS/Windsurf"
        let combiningBundlePrefix = "/Applications/\u{0301}Windsurf Preview"
        let combiningMatch = AIToolCatalog.matchTool(path: combiningPath, command: combiningPath)
        let expectedCombiningID = "discovered:\u{0301}windsurf-preview"
        guard PathName.lastComponent(combiningBundlePrefix) == (combiningBundlePrefix as NSString).lastPathComponent,
              combiningMatch?.id == expectedCombiningID,
              !AIToolCatalog.isMonitored(toolID: expectedCombiningID, config: RulesConfig(disabledToolIDs: [expectedCombiningID])) else {
            fputs("FAIL: combining accent bundle opt-out (got \(combiningMatch?.id ?? "nil"))\n", stderr); return 1
        }
        passed.append("tool-auto-discovery-and-optout")

        // 2) AI RAM Guard lineage: live parent protects helper; dead parent + orphan flags confirmed leftover;
        //    non-helper utilities (e.g. grep playwright) must NOT be misclassified.
        guard AIToolCatalog.helperKind(path: "/usr/bin/grep", command: "grep playwright /tmp/a.txt") == nil else {
            fputs("FAIL: grep utility misclassified as helper\n", stderr); return 1
        }
        guard ProcessGuard.isRegularUserBrowser(path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", command: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome") else {
            fputs("FAIL: regular Chrome must be protected\n", stderr); return 1
        }
        let parentProc = NativeProc(pid: 50001, parent: 1, group: 50001, birth: 1000, cpu: 0, rss: 100_000_000, start: 1000, path: "/Applications/Claude.app/Contents/MacOS/Claude", token: "")
        let helperAliveParent = NativeProc(pid: 50002, parent: 50001, group: 50002, birth: 2000, cpu: 0, rss: 80_000_000, start: 1005, path: "/opt/homebrew/bin/node", token: "")
        let cmds1: [Int32: String] = [50001: "/Applications/Claude.app/Contents/MacOS/Claude", 50002: "node /tmp/mcp-server.js"]
        let step1 = LineageEvaluator.evaluate(snapshot: [parentProc, helperAliveParent], commands: cmds1, previous: LineageState(), config: RulesConfig(), now: Date(timeIntervalSince1970: 2000), ownerAliveCheck: { _ in false })
        guard step1.confirmedOrphans.isEmpty, step1.updated.entries.count == 1 else { fputs("FAIL: live parent must protect helper\n", stderr); return 1 }

        // Even if parent missing from snapshot, kernel ownerAliveCheck==true must still protect helper!
        let helperOrphan = NativeProc(pid: 50002, parent: 1, group: 50002, birth: 2000, cpu: 0, rss: 80_000_000, start: 1005, path: "/opt/homebrew/bin/node", token: "")
        let stepProtectedByKernel = LineageEvaluator.evaluate(snapshot: [helperOrphan], commands: [50002: "node /tmp/mcp-server.js"], previous: step1.updated, config: RulesConfig(), now: Date(timeIntervalSince1970: 2100), ownerAliveCheck: { _ in true })
        guard stepProtectedByKernel.confirmedOrphans.isEmpty else { fputs("FAIL: kernel-alive owner must protect helper\n", stderr); return 1 }

        let missing = LineageEvaluator.evaluate(snapshot: [helperAliveParent], commands: cmds1, previous: step1.updated,
                                                config: RulesConfig(), now: Date(), ownerAliveCheck: { _ in false })
        guard missing.confirmedOrphans.isEmpty else { fputs("FAIL: missing parent is not an exit\n", stderr); return 1 }
        let step2 = LineageEvaluator.evaluate(snapshot: [helperOrphan], commands: [50002: "node /tmp/mcp-server.js"], previous: step1.updated, config: RulesConfig(), now: Date(timeIntervalSince1970: 2200), ownerAliveCheck: { _ in false })
        guard step2.confirmedOrphans.count == 1, step2.confirmedOrphans[0].entry.ownerToolID == "claude" else { fputs("FAIL: dead parent orphan detection\n", stderr); return 1 }
        passed.append("lineage-live-parent-and-orphan")

        // 3) MemBot 120s sleep reset + per-rule independent thresholds
        var tracker = ActivityTracker()
        tracker.beginTick(nowMonotonic: 100, aliveKeys: ["k1"])
        _ = tracker.updateGlobalHighCPU(key: "k1", cpu: 95, threshold: 80, nowMonotonic: 100)
        _ = tracker.updateRuleMatch(ruleID: "r1", processKey: "k1", matched: true, nowMonotonic: 100)
        tracker.beginTick(nowMonotonic: 150, aliveKeys: ["k1"])
        guard tracker.updateGlobalHighCPU(key: "k1", cpu: 95, threshold: 80, nowMonotonic: 150) == 50 else { fputs("FAIL: sustained CPU before sleep\n", stderr); return 1 }
        guard tracker.updateRuleMatch(ruleID: "r1", processKey: "k1", matched: true, nowMonotonic: 150) == 50 else { fputs("FAIL: per-rule duration\n", stderr); return 1 }
        tracker.beginTick(nowMonotonic: 400, aliveKeys: ["k1"])
        guard tracker.sleepResetCount == 1,
              tracker.updateGlobalHighCPU(key: "k1", cpu: 95, threshold: 80, nowMonotonic: 400) == 0,
              tracker.updateRuleMatch(ruleID: "r1", processKey: "k1", matched: true, nowMonotonic: 400) == 0 else { fputs("FAIL: sleep reset failed\n", stderr); return 1 }
        passed.append("sleep-reset-120s")

        // 4) Cross-rule circuit breaker requires 2 DISTINCT confirmed-exited identities (not retries on same PID)
        var breaker = CircuitBreakerState()
        let t0 = Date(timeIntervalSince1970: 10000)
        breaker.recordConfirmedExit(signature: "target:claude:node", processKey: "boot:100:1", now: t0)
        breaker.recordConfirmedExit(signature: "target:claude:node", processKey: "boot:100:1", now: t0.addingTimeInterval(30))
        guard !breaker.isPaused(signature: "target:claude:node", now: t0.addingTimeInterval(40)) else { fputs("FAIL: same identity must not trip breaker\n", stderr); return 1 }
        breaker.recordConfirmedExit(signature: "target:claude:node", processKey: "boot:101:2", now: t0.addingTimeInterval(60))
        guard breaker.isPaused(signature: "target:claude:node", now: t0.addingTimeInterval(90)) else { fputs("FAIL: distinct respawned identity must trip breaker\n", stderr); return 1 }
        passed.append("restart-loop-circuit-breaker")

        // 5) Strict AI diagnoser redaction strips username, customer dirs, tokens, ports
        let redacted = AIAssistDiagnoser.redactPath("/Users/secretuser/client-acme/run?token=abc123456&api_key=sk-1234567890abcdef")
        guard !redacted.contains("secretuser"), !redacted.contains("abc123456"), !redacted.contains("sk-1234567890abcdef") else {
            fputs("FAIL: redaction leaked sensitive string: \(redacted)\n", stderr); return 1
        }
        let dummyItem = CheckupItem(
            id: "x", pid: 10, birth: 1, boot: "b", ppid: 1, name: "node", displayName: "node",
            sanitizedPath: "~/client-acme-secret/bin/node", bucket: .aiSuspect, confidence: .suspected,
            toolID: "claude", toolName: "Claude", cpuPercent: 50, memoryBytes: 100_000_000, elapsedSeconds: 600,
            listeningPorts: [39123], hasEstablishedConn: false, holdsSleepLock: false, isOrphan: true,
            isHeadlessBrowser: false, isScreenCapture: false, duplicateCount: 1,
            whatIsIt: "w", whySuspect: "y", riskLevel: .low, riskAdvice: "a", suggestedKeyword: "node", canSelectToClose: true
        )
        let prompt = AIAssistDiagnoser.buildRedactedSummary(for: dummyItem)
        guard !prompt.contains("client-acme-secret"), !prompt.contains("39123") else {
            fputs("FAIL: external AI prompt leaked folder or port\n", stderr); return 1
        }
        guard AIAssistDiagnoser.redactForExternalAI("/Users/example/customer-tool") == "未识别的程序",
              AIAssistDiagnoser.redactForExternalAI("node") == "node" else {
            fputs("FAIL: invalid external summary name\n", stderr)
            return 1
        }
        passed.append("ai-diagnoser-redaction")
        var rule = CustomRule(name: "fixture", matchKeyword: "worker", action: .autoClose)
        guard !RuleStore.matchesCustomRule(rule, name: "client", path: "/tmp/client", command: "client worker", isAI: false),
              !RuleStore.matchesCustomRule(rule, name: "worker2", path: "/tmp/worker2", command: "worker2", isAI: false),
              RuleStore.matchesCustomRule(rule, name: "worker", path: "/tmp/worker", command: "worker", isAI: false),
              ProcessGuard.isRegularUserBrowser(path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", command: "Chrome --enable-automation") else {
            fputs("FAIL: automatic rule targeted the wrong app\n", stderr)
            return 1
        }
        rule.action = .notifyOnly
        guard RuleStore.matchesCustomRule(rule, name: "client", path: "/tmp/client", command: "client worker", isAI: false) else { return 1 }
        passed.append("exact-auto-close")

        // 6) Synthetic checkup produces 3-part Chinese explanation & separates AI vs Non-AI
        let replayProc = NativeProc(pid: 50003, parent: 1, group: 50003, birth: 3000, cpu: 0, rss: 150_000_000, start: 1000, path: "/usr/libexec/replayd", token: "")
        let report = HealthScanner.buildReport(
            snapshot: [helperOrphan, replayProc],
            commands: [50002: "node /tmp/mcp-server.js", 50003: "/usr/libexec/replayd"],
            cpuByPID: [50002: 2.0, 50003: 18.0],
            lineage: step2.updated,
            orphanByKey: [LineageEvaluator.processKey(helperOrphan.identity): step2.confirmedOrphans[0]],
            sleepAssertions: [], sleepLockPIDs: [:], listeningPorts: [:], establishedPIDs: [],
            systemWatts: 22.5,
            rulesLoad: RulesLoadResult(config: RulesConfig(), corrupted: false, errorMessage: nil),
            nowEpoch: 2200
        )
        guard report.aiSuspects.count == 1,
              report.nonAIHighDrain.count == 1,
              !report.aiSuspects[0].whatIsIt.isEmpty,
              !report.aiSuspects[0].whySuspect.isEmpty,
              !report.aiSuspects[0].riskAdvice.isEmpty,
              report.nonAIHighDrain[0].isScreenCapture else {
            fputs("FAIL: checkup report buckets/explanations\n", stderr); return 1
        }
        passed.append("checkup-buckets-and-chinese-explanations")

        var batteryProperties: [String: Any] = [
            "PowerTelemetryData": ["SystemLoad": 24000],
            "CurrentCapacity": 75, "ExternalConnected": true, "IsCharging": true,
            "BatteryData": ["AppleRawCurrentCapacity": 4000], "AppleRawCurrentCapacity": 2000,
            "Voltage": 12000, "AvgTimeToEmpty": 90
        ]
        let plugged = BatteryTelemetry(properties: batteryProperties)
        guard plugged.systemWatts == 24, plugged.batteryPercent == 75,
              plugged.isPluggedIn, plugged.isCharging, plugged.remainingWh == 48,
              plugged.estimatedMinutes == 120, plugged.lightLoadMinutes == 240 else {
            fputs("FAIL: plugged battery power and unplugged runtime estimate\n", stderr); return 1
        }
        batteryProperties["ExternalConnected"] = false
        batteryProperties["IsCharging"] = false
        let onBattery = BatteryTelemetry(properties: batteryProperties)
        batteryProperties["AvgTimeToEmpty"] = 65535
        batteryProperties["BatteryData"] = nil
        let fallback = BatteryTelemetry(properties: batteryProperties)
        batteryProperties["PowerTelemetryData"] = ["SystemLoad": 1]
        let outOfRange = BatteryTelemetry(properties: batteryProperties)
        let unavailable = BatteryTelemetry(properties: [:])
        guard !onBattery.isPluggedIn, !onBattery.isCharging, onBattery.estimatedMinutes == 90,
              fallback.remainingWh == 24, fallback.estimatedMinutes == 60, fallback.lightLoadMinutes == 120,
              outOfRange.estimatedMinutes == nil, unavailable.systemWatts == nil, unavailable.estimatedMinutes == nil else {
            fputs("FAIL: on-battery estimate, capacity fallback or missing readings\n", stderr); return 1
        }
        passed.append("battery-telemetry-and-runtime")

        let now = Date()
        let history = (0...125).map { PowerSample(timestamp: now.addingTimeInterval(Double($0 - 125) * 15), watts: 10) }
        let recent = PowerSample.recent(history, at: now)
        let legacyMetrics = Data(#"{"updated":0,"sampleSeconds":15,"top":[],"warnings":[],"sleepAssertions":[],"systemWatts":23}"#.utf8)
        let decoded = try? JSONDecoder().decode(GuardMetrics.self, from: legacyMetrics)
        guard recent.count == 120, recent.first?.timestamp == now.addingTimeInterval(-1785),
              PowerSample.recent(history, at: now.addingTimeInterval(1801)).isEmpty,
              decoded?.powerHistory.isEmpty == true, decoded?.systemWatts == 23 else {
            fputs("FAIL: rolling power history or old metrics decoding\n", stderr); return 1
        }
        passed.append("rolling-power-history")

        struct V2SelfTestResult: Codable { let ok: Bool; let passed: [String] }
        printJSON(V2SelfTestResult(ok: true, passed: passed))
        return 0
    }
}

struct TaskViewRecord: Codable, Identifiable {
    var id: String, label: String, cwd: String, state: String, detail: String
    var created: Date, finished: Date?
    var retained: Bool
    var reason: String?
    var exitCode: Int32?
    var pids: [Int32]
    init(_ lease: TaskLease) {
        id = lease.id; label = lease.label; cwd = lease.cwd; state = lease.state; detail = lease.detail
        created = lease.created; finished = lease.finished; retained = lease.retained; reason = lease.retainedReason
        exitCode = lease.exitCode; pids = lease.remaining
    }
}
