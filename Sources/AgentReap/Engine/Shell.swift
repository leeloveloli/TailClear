import Foundation
import Darwin

/// Runs command-line tools with hard bounded timeouts and non-blocking pipe draining.
enum Shell {
    struct Result {
        let code: Int32
        let out: String
        let err: String
        var ok: Bool { code == 0 }
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static let path: String = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        home + "/.docker/bin", "/Applications/Docker.app/Contents/Resources/bin",
        home + "/.local/bin", home + "/Library/Android/sdk/platform-tools"
    ].joined(separator: ":")

    static func which(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        for dir in path.split(separator: ":") {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String], cwd: String? = nil, timeout: TimeInterval = 30, input: String? = nil, minimalEnv: Bool = false) -> Result {
        guard let exe = which(tool) else { return Result(code: 127, out: "", err: "\(tool) not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: NativeCLI.executable)
        p.arguments = ["run", "--internal", "--timeout", String(max(0.2, timeout)), "--label", "system-query", "--", exe] + args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env: [String: String]
        if minimalEnv {
            let base = ProcessInfo.processInfo.environment
            env = ["PATH": path, "HOME": home, "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory(), "GIT_TERMINAL_PROMPT": "0"]
            if let data = base["AGENTREAP_DATA"] { env["AGENTREAP_DATA"] = data }
            if let noDaemon = base["AGENTREAP_NO_DAEMON"] { env["AGENTREAP_NO_DAEMON"] = noDaemon }
            // Preserve local proxy variables if configured so CLI network calls still reach user's proxy.
            for k in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy"] {
                if let v = base[k] { env[k] = v }
            }
        } else {
            env = ProcessInfo.processInfo.environment
            env["PATH"] = path; env["GIT_TERMINAL_PROMPT"] = "0"
        }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        var inputFile: URL?
        if let input {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("agentreap-input-" + UUID().uuidString)
            do {
                try input.data(using: .utf8)!.write(to: file, options: .atomic)
                chmod(file.path, 0o600)
                p.standardInput = try FileHandle(forReadingFrom: file)
                inputFile = file
            } catch { return Result(code: -1, out: "", err: error.localizedDescription) }
        } else { p.standardInput = FileHandle.nullDevice }
        defer { if let file = inputFile { try? FileManager.default.removeItem(at: file) } }
        do { try p.run() } catch { return Result(code: -1, out: "", err: error.localizedDescription) }
        try? out.fileHandleForWriting.close(); try? err.fileHandleForWriting.close()
        let ofd = out.fileHandleForReading.fileDescriptor, efd = err.fileHandleForReading.fileDescriptor
        _ = fcntl(ofd, F_SETFL, O_NONBLOCK); _ = fcntl(efd, F_SETFL, O_NONBLOCK)
        var stdout = Data(), stderr = Data()
        let hardEnd = ProcessInfo.processInfo.systemUptime + timeout + 3.0
        func drain(_ fd: Int32, _ target: inout Data) {
            var buf = [UInt8](repeating: 0, count: 8192)
            var chunks = 0
            while chunks < 16 {
                let n = read(fd, &buf, buf.count)
                if n <= 0 { break }
                if target.count < 4 * 1024 * 1024 { target.append(contentsOf: buf.prefix(n)) }
                chunks += 1
            }
        }
        while p.isRunning && ProcessInfo.processInfo.systemUptime < hardEnd {
            drain(ofd, &stdout); drain(efd, &stderr); usleep(20_000)
        }
        if p.isRunning {
            p.terminate()
            let termEnd = ProcessInfo.processInfo.systemUptime + 0.5
            while p.isRunning && ProcessInfo.processInfo.systemUptime < termEnd { usleep(20_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        p.waitUntilExit()
        drain(ofd, &stdout); drain(efd, &stderr)
        try? out.fileHandleForReading.close(); try? err.fileHandleForReading.close()
        let code: Int32 = (p.terminationStatus == 0 && ProcessInfo.processInfo.systemUptime >= hardEnd) ? 124 : p.terminationStatus
        return Result(code: code, out: String(decoding: stdout, as: UTF8.self), err: String(decoding: stderr, as: UTF8.self))
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
