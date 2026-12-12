import SwiftUI
import AppKit
@preconcurrency import UserNotifications
import ServiceManagement

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let code = NativeCLI.handle(Array(args.dropFirst())) { exit(code) }
        if args.contains("--session-end") { CLI.sessionEnd(); return }
        if args.contains("--mcp") { CLI.mcp(); return }
        if args.contains("--scan") { CLI.printScan(); return }
        if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count { IconRenderer.render(to: args[i + 1]); return }
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["AGENTREAP_UI_CAPTURE"], environment["AGENTREAP_DATA"] != nil {
            exit(MainActor.assumeIsolated { renderIsolatedCapture(to: path, appearance: environment["AGENTREAP_UI_APPEARANCE"]) })
        }
        if args.count > 1 && !args[1].hasPrefix("-psn_") && !args[1].hasPrefix("-NS") && !args[1].hasPrefix("-Apple") {
            fputs(NativeCLI.help + "\n", stderr)
            exit(2)
        }
        do {
            let _: Void? = try TaskStore.lock("maintenance", nonblocking: true, shared: true) {
                AgentReapApp.main()
            }
            fputs("TailClear: installation or removal in progress.\n", stderr)
        } catch {
            fputs("TailClear: cannot open local data directory.\n", stderr)
        }
        exit(2)
    }
}

struct AgentReapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("TailClear 清尾", id: "main") {
            RootView()
                .environment(model)
                .onAppear {
                    model.start()
                    applyAppearance(model.rulesConfig.appearance)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1240, height: 900)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("立即体检") { model.runManualCheckup() }.keyboardShortcut("r")
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environment(model)
                .onAppear { model.start() }
        } label: {
            let n = model.checkup.aiSuspects.count
            Image(nsImage: MenuBarIcon.image)
            if n > 0 { Text("\(n)") }
        }
        .menuBarExtraStyle(.window)
    }
}

func applyAppearance(_ value: String) {
    let environment = ProcessInfo.processInfo.environment
    let captureAppearance = environment["AGENTREAP_DATA"] == nil ? nil : environment["AGENTREAP_UI_APPEARANCE"]
    switch captureAppearance == "light" || captureAppearance == "dark" ? captureAppearance : value {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: NSApp.appearance = nil
    }
}

@MainActor
private func renderIsolatedCapture(to path: String, appearance: String?) -> Int32 {
    let model = AppModel()
    let rules = RuleStore.loadRules()
    model.rulesConfig = rules.config
    model.rulesCorrupted = rules.corrupted
    model.rulesError = rules.errorMessage
    model.checkup = HealthScanner.runCheckup(sampleWindowSeconds: 0.15, includeSockets: false)

    let selection = [appearance, rules.config.appearance].compactMap { $0 }.first { ["light", "dark"].contains($0) }
    let dark = selection.map { $0 == "dark" }
        ?? (NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    let drawingAppearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let width: CGFloat = 1240
    let height: CGFloat = 900
    let view = RootView(scrolls: false)
        .environment(model)
        .environment(\.colorScheme, dark ? .dark : .light)
        .frame(width: width, height: height)
        .clipped()
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    var png: Data?
    drawingAppearance?.performAsCurrentDrawingAppearance {
        if let image = renderer.cgImage {
            png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
    }
    guard let png else {
        fputs("AgentReap: 无法渲染隔离截图\n", stderr)
        return 1
    }
    do {
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)
        let result: [String: Any] = [
            "title": "TailClear", "page": model.page.rawValue,
            "width": width, "height": height, "captureBytes": png.count,
            "appearance": dark ? "dark" : "light", "powerSamples": model.powerHistory.count
        ]
        let metadata = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try metadata.write(to: URL(fileURLWithPath: path + ".json"), options: .atomic)
        return 0
    } catch {
        fputs("AgentReap: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance(model.rulesConfig.appearance)
        model.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
