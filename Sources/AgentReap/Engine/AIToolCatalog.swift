import Foundation

/// Built-in and dynamically discovered AI tools on this Mac (both CLI and GUI).
struct AIToolProfile: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var surfaces: [String]
    var installed: Bool
    var running: Bool
    var discoveredDynamically: Bool
    var processCount: Int
    var memoryBytes: UInt64
    var cpuPercent: Double
    var enabled: Bool
    var defaultAutoSafe: Bool
    var matchedBundles: [String]
}

enum AIToolCatalog {
    struct ToolSpec {
        let id: String
        let name: String
        let surfaces: [String]
        let bundleIDs: [String]
        let appNames: [String]
        let cliNames: [String]
        let exeSubstrings: [String]
        let runtimeCmdSubstrings: [String] // Only matched for script runtimes (node/python/bun/deno)
        let defaultAutoSafe: Bool
    }

    private static let scriptRuntimes: Set<String> = [
        "node", "bun", "deno", "python", "python3", "python3.11", "python3.12", "python3.13", "python3.14", "uv", "npx"
    ]

    /// Commands that frequently carry arbitrary search strings as arguments and must never be classified as AI helpers.
    private static let nonHelperUtilities: Set<String> = [
        "rg", "grep", "egrep", "fgrep", "ag", "fd", "find", "cat", "head", "tail", "less", "more",
        "vim", "nvim", "vi", "nano", "sed", "awk", "git", "ls", "cp", "mv", "rm", "tar", "zip",
        "man", "ps", "lsof", "top", "htop", "curl", "wget", "ssh", "scp", "open"
    ]

    static let builtInSpecs: [ToolSpec] = [
        ToolSpec(id: "openai-codex", name: "OpenAI / Codex", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.openai.codex", "com.openai.chat"],
                 appNames: ["ChatGPT", "Codex", "ChatGPT 美东"],
                 cliNames: ["codex", "codex-code-mode-host"],
                 exeSubstrings: ["/chatgpt.app/", "/codex.app/", "codex-cli", "skycomputeruseservice"],
                 runtimeCmdSubstrings: ["@openai/codex", "codex-app-tools"],
                 defaultAutoSafe: true),
        ToolSpec(id: "claude", name: "Claude", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.anthropic.claudefordesktop", "com.anthropic.claude-code-url-handler"],
                 appNames: ["Claude"],
                 cliNames: ["claude"],
                 exeSubstrings: ["/claude.app/"],
                 runtimeCmdSubstrings: ["@anthropic-ai/claude-code"],
                 defaultAutoSafe: true),
        ToolSpec(id: "antigravity", name: "Antigravity / Gemini", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.google.antigravity", "com.google.antigravity-ide"],
                 appNames: ["Antigravity", "Antigravity IDE"],
                 cliNames: ["agy", "gemini"],
                 exeSubstrings: ["/antigravity.app/", "/antigravity ide.app/"],
                 runtimeCmdSubstrings: ["@google/gemini-cli", "sidecar_sdk/register_loader.js"],
                 defaultAutoSafe: true),
        ToolSpec(id: "workbuddy", name: "WorkBuddy", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.tencent.workbuddy.mac", "com.workbuddy.workbuddy-ai"],
                 appNames: ["WorkBuddy", "WorkBuddy AI"],
                 cliNames: ["workbuddy"],
                 exeSubstrings: ["/workbuddy.app/", "/workbuddy ai.app/"],
                 runtimeCmdSubstrings: ["@genie/agent-harness"],
                 defaultAutoSafe: true),
        ToolSpec(id: "codebuddy", name: "CodeBuddy", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.tencent.codebuddycn", "com.tencent.codebuddy"],
                 appNames: ["CodeBuddy CN", "CodeBuddy"],
                 cliNames: ["codebuddy", "buddycn"],
                 exeSubstrings: ["/codebuddy cn.app/", "/codebuddy.app/"],
                 runtimeCmdSubstrings: ["@tencent/codebuddy"],
                 defaultAutoSafe: true),
        ToolSpec(id: "cursor", name: "Cursor", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.todesktop.230313mzl4w4u92"],
                 appNames: ["Cursor"],
                 cliNames: ["cursor"],
                 exeSubstrings: ["/cursor.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: true),
        ToolSpec(id: "deepseek-harness", name: "DeepSeek Harness", surfaces: ["GUI"],
                 bundleIDs: ["com.deepseek.dsh"],
                 appNames: ["DeepSeek Harness"],
                 cliNames: ["dsh"],
                 exeSubstrings: ["/deepseek harness.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: true),
        ToolSpec(id: "doubao", name: "豆包 Doubao", surfaces: ["GUI"],
                 bundleIDs: ["com.bytedance.doubao", "com.volcengine.doubao"],
                 appNames: ["Doubao", "豆包"],
                 cliNames: [],
                 exeSubstrings: ["/doubao.app/", "/豆包.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: false),
        ToolSpec(id: "cherry-studio", name: "Cherry Studio", surfaces: ["GUI"],
                 bundleIDs: ["com.kangfenmao.CherryStudio"],
                 appNames: ["Cherry Studio"],
                 cliNames: [],
                 exeSubstrings: ["/cherry studio.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: true),
        ToolSpec(id: "qianwen-quark", name: "千问 / 夸克 AI", surfaces: ["GUI"],
                 bundleIDs: ["com.alibaba.qianwen", "com.quark.desktop", "com.uc.quark"],
                 appNames: ["Qianwen", "通义千问", "Quark", "夸克"],
                 cliNames: [],
                 exeSubstrings: ["/qianwen.app/", "/quark.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: false),
        ToolSpec(id: "local-llm", name: "本地模型服务（Ollama / vMLX / LM Studio）", surfaces: ["CLI", "GUI"],
                 bundleIDs: ["com.electron.ollama", "ai.elementlabs.lmstudio", "com.vmlx.app"],
                 appNames: ["Ollama", "LM Studio", "vMLX"],
                 cliNames: ["ollama", "vmlx", "llama-server"],
                 exeSubstrings: ["/ollama.app/", "/lm studio.app/", "/vmlx.app/"],
                 runtimeCmdSubstrings: [],
                 defaultAutoSafe: false),
        ToolSpec(id: "pi-agent", name: "Pi / Aider / OpenCode", surfaces: ["CLI"],
                 bundleIDs: [],
                 appNames: [],
                 cliNames: ["pi", "aider", "opencode"],
                 exeSubstrings: [],
                 runtimeCmdSubstrings: ["opencode", "aider-chat"],
                 defaultAutoSafe: true)
    ]

    private static let dynamicAppIndicators: [String] = [
        "windsurf", "trae", "cline", "kilo", "goose", "anythingllm", "openwebui",
        "hermes", "genoffice", "copilot", "jan.app", "poe.app", "perplexity", "kimi", "yuanbao"
    ]

    struct AppBundleInfo {
        let name: String
        let bundleID: String
        let path: String
    }

    static func scanInstalledApps(extraDirs: [String] = []) -> [AppBundleInfo] {
        let fm = FileManager.default
        let dirs = extraDirs.isEmpty ? ["/Applications", Shell.home + "/Applications"] : extraDirs
        var result: [AppBundleInfo] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let full = dir + "/" + item
                let plistPath = full + "/Contents/Info.plist"
                let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any]
                let bundleID = (dict?["CFBundleIdentifier"] as? String ?? "").lowercased()
                let display = (dict?["CFBundleDisplayName"] as? String)
                    ?? (dict?["CFBundleName"] as? String)
                    ?? String(item.dropLast(4))
                result.append(AppBundleInfo(name: display, bundleID: bundleID, path: full))
            }
        }
        return result
    }

    static func isMonitored(toolID: String, config: RulesConfig) -> Bool {
        if config.monitorAllAITools {
            return !config.disabledToolIDs.contains(toolID)
        }
        return config.enabledToolIDs.contains(toolID)
    }

    /// Strict AI tool matching based on executable path, .app bundle, or runtime package (never arbitrary CLI args).
    static func matchTool(path: String, command: String) -> (id: String, name: String, defaultAutoSafe: Bool, dynamic: Bool)? {
        let lowerPath = path.lowercased()
        let lowerCmd = command.lowercased()
        let base = PathName.lastComponent(path).lowercased()
        if nonHelperUtilities.contains(base) { return nil }

        let appBundleName: String? = {
            guard let r = path.range(of: ".app/") else { return nil }
            let prefix = String(path[..<r.lowerBound])
            return PathName.lastComponent(prefix).lowercased()
        }()

        if base == "agentreap" || appBundleName == "agentreap" { return nil }
        let isRuntime = scriptRuntimes.contains(base) || base.hasPrefix("python3.")

        for spec in builtInSpecs {
            if let appBundleName, spec.appNames.contains(where: { $0.lowercased() == appBundleName }) {
                return (spec.id, spec.name, spec.defaultAutoSafe, false)
            }
            if spec.cliNames.contains(where: { $0 == base }) {
                return (spec.id, spec.name, spec.defaultAutoSafe, false)
            }
            if spec.exeSubstrings.contains(where: { lowerPath.contains($0) }) {
                return (spec.id, spec.name, spec.defaultAutoSafe, false)
            }
            if isRuntime, spec.runtimeCmdSubstrings.contains(where: { lowerCmd.contains($0) }) {
                return (spec.id, spec.name, spec.defaultAutoSafe, false)
            }
        }

        if let appBundleName, dynamicAppIndicators.contains(where: { appBundleName.contains($0) || lowerPath.contains("/\($0).app/") }) {
            let slug = slugify(appBundleName)
            let title = PathName.lastComponent(path.range(of: ".app/").map { String(path[..<$0.lowerBound]) } ?? path)
            return ("discovered:\(slug)", title + "（自动发现）", true, true)
        }
        return nil
    }

    /// Strict AI helper classification: requires verified runtime/browser/helper executable, never plain search utilities.
    static func helperKind(path: String, command: String) -> String? {
        let base = PathName.lastComponent(path).lowercased()
        if nonHelperUtilities.contains(base) || base == "agentreap" { return nil }

        let lowerPath = path.lowercased()
        let lowerCmd = command.lowercased()
        let isRuntime = scriptRuntimes.contains(base) || base.hasPrefix("python3.")
        let isBrowserBin = base.contains("chrom") || base.contains("playwright") || base.contains("webkit") || base.contains("firefox") || base == "agent-browser"

        // 1) Headless / automation browsers (never match normal user Chrome without headless/automation flags).
        if isBrowserBin || isRuntime {
            if lowerPath.contains("agent-browser") || (isRuntime && lowerCmd.contains("agent-browser")) {
                return "自动化浏览器（agent-browser）"
            }
            if lowerPath.contains("ms-playwright") || (isBrowserBin && lowerCmd.contains("ms-playwright")) {
                return "自动化浏览器（Playwright）"
            }
            if isBrowserBin && (lowerCmd.contains("--headless") || lowerCmd.contains("--enable-automation")) {
                return "无头浏览器"
            }
        }

        // 2) Antigravity sidecars (verified executable path).
        if lowerPath.contains("/antigravity helper") && lowerCmd.contains("sidecar_sdk/register_loader.js") {
            if lowerCmd.contains("agy_monitor") { return "反重力监控插件（agy-monitor）" }
            if lowerCmd.contains("swarm_board") { return "反重力协作插件（swarm_board）" }
            return "AI 应用插件（sidecar）"
        }

        // 3) Dedicated helper binaries or script-runtime MCP servers.
        if base == "codex-code-mode-host" || base == "codex-app-tools" || base == "mcp-server" {
            return base == "mcp-server" ? "MCP 工具插件" : "Codex 辅助进程"
        }
        if isRuntime {
            let mcpMarkers = ["@modelcontextprotocol/", "mcp-server", "desktop-commander", "fastmcp", "mcp_server", "/mcp/"]
            if mcpMarkers.contains(where: { lowerCmd.contains($0) }) {
                return "MCP 工具插件"
            }
            if lowerCmd.contains("codex-app-tools") || lowerCmd.contains("cua-repl") {
                return "Codex 辅助进程"
            }
            if lowerCmd.contains("@genie/agent-harness") {
                return "WorkBuddy 引擎服务"
            }
        }
        return nil
    }

    /// Resolves owner AI tool for a process (direct match, ancestor match, or dynamic unknown-app helper host).
    static func resolveOwnerTool(
        for proc: NativeProc,
        byPID: [Int32: NativeProc],
        commands: [Int32: String]
    ) -> (id: String, name: String, defaultAutoSafe: Bool, dynamic: Bool)? {
        let cmd = commands[proc.pid] ?? proc.path
        if let direct = matchTool(path: proc.path, command: cmd) { return direct }

        var cur = proc.parent
        var hops = 0
        var seen = Set<Int32>([proc.pid])
        while cur > 1, hops < 32, seen.insert(cur).inserted, let parent = byPID[cur] {
            if parent.start > proc.start + 1.0 { break }
            if let m = matchTool(path: parent.path, command: commands[cur] ?? parent.path) {
                return m
            }
            cur = parent.parent
            hops += 1
        }

        // Dynamic discovery: an unlisted desktop app spawning a recognized AI helper.
        if helperKind(path: proc.path, command: cmd) != nil {
            cur = proc.parent; hops = 0; seen = [proc.pid]
            let excludedHosts: Set<String> = ["AgentReap", "Ghostty", "Terminal", "iTerm2", "Warp", "Finder", "Google Chrome", "Safari", "Arc", "Firefox"]
            while cur > 1, hops < 16, seen.insert(cur).inserted, let parent = byPID[cur] {
                if parent.start > proc.start + 1.0 { break }
                if let r = parent.path.range(of: ".app/") {
                    let appName = PathName.lastComponent(String(parent.path[..<r.lowerBound]))
                    if !excludedHosts.contains(appName) {
                        return ("discovered:\(slugify(appName))", appName + "（自动发现）", true, true)
                    }
                }
                cur = parent.parent
                hops += 1
            }
        }
        return nil
    }

    static func discover(
        snapshot: [NativeProc],
        commands: [Int32: String],
        cpuByPID: [Int32: Double] = [:],
        config: RulesConfig,
        installedApps: [AppBundleInfo]? = nil
    ) -> [AIToolProfile] {
        let apps = installedApps ?? scanInstalledApps()
        let byPID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.pid, $0) })

        var profiles: [String: AIToolProfile] = [:]
        for spec in builtInSpecs {
            var matchedBundles: [String] = []
            for app in apps {
                let nameMatch = spec.appNames.contains { $0.lowercased() == app.name.lowercased() }
                let idMatch = spec.bundleIDs.contains { app.bundleID == $0 || app.bundleID.hasPrefix($0 + ".") }
                if nameMatch || idMatch { matchedBundles.append(app.name) }
            }
            let cliInstalled = spec.cliNames.contains { Shell.which($0) != nil }
            let installed = !matchedBundles.isEmpty || cliInstalled
            var surfaces: [String] = []
            if cliInstalled || (spec.surfaces.contains("CLI") && !spec.cliNames.isEmpty) { surfaces.append("CLI") }
            if !matchedBundles.isEmpty || (spec.surfaces.contains("GUI") && !spec.appNames.isEmpty) { surfaces.append("GUI") }
            if surfaces.isEmpty { surfaces = spec.surfaces }

            profiles[spec.id] = AIToolProfile(
                id: spec.id, name: spec.name, surfaces: surfaces,
                installed: installed, running: false, discoveredDynamically: false,
                processCount: 0, memoryBytes: 0, cpuPercent: 0,
                enabled: isMonitored(toolID: spec.id, config: config),
                defaultAutoSafe: spec.defaultAutoSafe,
                matchedBundles: Array(Set(matchedBundles)).sorted()
            )
        }

        for app in apps {
            let lowerName = app.name.lowercased()
            let lowerID = app.bundleID.lowercased()
            let alreadyBuiltIn = builtInSpecs.contains { spec in
                spec.appNames.contains { $0.lowercased() == lowerName }
                    || spec.bundleIDs.contains { lowerID == $0 || lowerID.hasPrefix($0 + ".") }
            }
            if alreadyBuiltIn { continue }
            if dynamicAppIndicators.contains(where: { lowerName.contains($0) || lowerID.contains($0) }) {
                let id = "discovered:\(slugify(app.name))"
                if profiles[id] == nil {
                    profiles[id] = AIToolProfile(
                        id: id, name: app.name + "（自动发现）", surfaces: ["GUI"],
                        installed: true, running: false, discoveredDynamically: true,
                        processCount: 0, memoryBytes: 0, cpuPercent: 0,
                        enabled: isMonitored(toolID: id, config: config),
                        defaultAutoSafe: true, matchedBundles: [app.name]
                    )
                }
            }
        }

        for proc in snapshot {
            if let m = resolveOwnerTool(for: proc, byPID: byPID, commands: commands) {
                var prof = profiles[m.id] ?? AIToolProfile(
                    id: m.id, name: m.name, surfaces: ["GUI"],
                    installed: true, running: false, discoveredDynamically: m.dynamic,
                    processCount: 0, memoryBytes: 0, cpuPercent: 0,
                    enabled: isMonitored(toolID: m.id, config: config),
                    defaultAutoSafe: m.defaultAutoSafe, matchedBundles: []
                )
                prof.installed = true
                prof.running = true
                prof.processCount += 1
                prof.memoryBytes &+= proc.rss
                prof.cpuPercent += cpuByPID[proc.pid] ?? 0
                profiles[m.id] = prof
            }
        }

        return profiles.values
            .filter { $0.installed || $0.running }
            .sorted {
                if $0.running != $1.running { return $0.running && !$1.running }
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.name < $1.name
            }
    }

    static func slugify(_ raw: String) -> String {
        let lower = raw.lowercased()
        let allowed = CharacterSet.alphanumerics
        let parts = lower.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        return parts.split(separator: "-").joined(separator: "-")
    }
}
