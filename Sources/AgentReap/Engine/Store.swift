import Foundation

/// Lightweight state persistence for MCP/CLI session markers.
/// No disk-cleaning snapshots or recycle bins are stored in v2.
enum Store {
    static let dir = TaskStore.root + "/ui"

    struct State: Codable {
        var prefs = Prefs()
        var marks: [String: AgentMark] = [:]

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            prefs = c.value(.prefs, or: Prefs())
            marks = c.value(.marks, or: [:])
        }
    }

    private static func url(_ name: String) -> URL { URL(fileURLWithPath: dir + "/" + name) }

    private static func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(T.self, from: data)
    }

    private static func save<T: Encodable>(_ value: T, _ name: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(value) { try? data.write(to: url(name), options: .atomic) }
    }

    static func loadState() -> State { load("state.json", as: State.self) ?? State() }
    static func saveMarks(_ marks: [String: AgentMark]) { try? TaskStore.lock("ui-state") { var s = loadState(); s.marks = marks; save(s, "state.json") } }
}
