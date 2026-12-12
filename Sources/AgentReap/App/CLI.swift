import Foundation

/// Command-line helpers of the same binary:
/// `--session-end` (hook), `--mcp` (read-only stdio MCP server), `--scan` (debug summary).
enum CLI {
    static func scanNow() -> Workspace {
        let state = Store.loadState()
        let r = Scanner.scan(prefs: state.prefs, marks: state.marks, withStats: false)
        Store.saveMarks(r.marks)
        return r.workspace
    }

    static func sessionEnd() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        if (json["reason"] as? String) == "clear" { return }
        guard let id = ProcessInfo.processInfo.environment["AGENTREAP_TOKEN"],
              let task = TaskStore.list().first(where: { $0.token == id && $0.active }) else { return }
        if !task.owner.alive { _ = try? TaskCollector.cleanup(task.id) }
    }

    /// Minimal read-only MCP server over stdio (newline-delimited JSON-RPC).
    static func mcp() {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            autoreleasepool {
                guard let data = line.data(using: .utf8),
                      let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let method = msg["method"] as? String else { return }
                let id = msg["id"]
                let params = msg["params"] as? [String: Any] ?? [:]
                switch method {
                case "initialize":
                    reply(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                               "capabilities": ["tools": [String: Any]()],
                               "serverInfo": ["name": "tailclear", "version": NativeCLI.version]])
                case "ping":
                    reply(id, [String: Any]())
                case "tools/list":
                    reply(id, ["tools": [
                        ["name": "running_for_repo",
                         "description": "Lists dev servers, watchers, simulators and Docker stacks already running for a project folder, with their ports.",
                         "inputSchema": ["type": "object", "properties": ["path": ["type": "string", "description": "Absolute path of the project or worktree"]], "required": ["path"]]],
                        ["name": "list_sessions",
                         "description": "Lists AI agent sessions on this Mac and what each one still has running.",
                         "inputSchema": ["type": "object", "properties": [String: Any]()]]
                    ]])
                case "tools/call":
                    let name = params["name"] as? String ?? ""
                    let args = params["arguments"] as? [String: Any] ?? [:]
                    let text: String
                    switch name {
                    case "running_for_repo": text = runningFor(path: args["path"] as? String ?? "")
                    case "list_sessions": text = listSessions()
                    default: text = "Unknown tool \(name)."
                    }
                    reply(id, ["content": [["type": "text", "text": text]]])
                default:
                    if id != nil { error(id, code: -32601, message: "Method not found") }
                }
            }
        }
    }

    static func runningFor(path: String) -> String {
        guard path.hasPrefix("/") else { return "An absolute project path is required." }
        let canonical = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        let root = Scanner.sessionRoot(canonical)
        let ws = scanNow()
        let matches = ws.allResources.filter { r in
            guard let cwd = r.cwd else { return false }
            return !root.isEmpty && Scanner.inside(cwd, root)
        }
        guard !matches.isEmpty else { return "Nothing is running for \(root.isEmpty ? "that path" : root)." }
        return matches.map { r in
            let url = r.ports.first.map { " http://localhost:\($0)" } ?? ""
            return "- \(r.title)\(url)"
        }.joined(separator: "\n") + "\nReuse a running server instead of starting a new one."
    }

    static func listSessions() -> String {
        let ws = scanNow()
        guard !ws.sessions.isEmpty else { return "No agent sessions with running resources." }
        return ws.sessions.map { s in
            let state: String
            switch s.state {
            case .active: state = "active"
            case .idle(let since): state = "idle \(Fmt.duration(Date().timeIntervalSince(since)))"
            case .ended: state = "ended"
            }
            let rs = s.resources.map(\.title).joined(separator: ", ")
            return "- \(s.project) (\(s.agent.rawValue), \(state)\(s.pinned ? ", pinned" : "")): \(rs.isEmpty ? "nothing running" : rs)"
        }.joined(separator: "\n")
    }

    static func printScan() {
        let report = HealthScanner.runCheckup(sampleWindowSeconds: 0.3, includeSockets: false)
        print(report.summaryText)
        for item in report.aiSuspects {
            print("  [AI \(item.confidence.badgeText)] \(item.displayName) PID=\(item.pid) CPU=\(Int(item.cpuPercent))% MEM=\(Fmt.bytes(Int64(item.memoryBytes)))")
        }
        for item in report.nonAIHighDrain {
            print("  [非AI高耗电] \(item.displayName) PID=\(item.pid) CPU=\(Int(item.cpuPercent))% MEM=\(Fmt.bytes(Int64(item.memoryBytes)))")
        }
    }

    private static func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) else { return }
        print(s)
    }
    private static func reply(_ id: Any?, _ result: Any) { send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]) }
    private static func error(_ id: Any?, code: Int, message: String) {
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }
}
