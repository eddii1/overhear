import AppKit
import Foundation

/// `Overhear --mcp`: a Model Context Protocol server on stdin/stdout, so Claude
/// Code, Claude Desktop, Cursor and other MCP clients can list, search and read
/// meetings, and start or stop a recording. It reads the meeting folders
/// directly; the menu bar app does not need to be running except to record.
///
/// Messages are JSON-RPC 2.0, one per line. Nothing but protocol messages is
/// written to stdout; diagnostics go to stderr.
final class MCPServer {
    static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private let files: MeetingFiles
    private let out = FileHandle.standardOutput

    init(files: MeetingFiles = MeetingFiles(root: MeetingFiles.defaultRoot)) {
        self.files = files
    }

    func serve() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = handle(line: line) { send(response) }
        }
    }

    // MARK: - JSON-RPC

    /// Returns the response for one message, or nil for notifications.
    func handle(line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return Self.error(id: NSNull(), code: -32700, message: "Parse error") }
        let id = message["id"]
        guard let method = message["method"] as? String else {
            return id == nil ? nil : Self.error(id: id!, code: -32600, message: "Invalid request")
        }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id else { return nil }  // notifications, such as notifications/initialized

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return Self.result(id: id, [
                "protocolVersion": Self.protocolVersions.contains(requested) ? requested : Self.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "overhear", "version": Self.version],
                "instructions": """
                    Overhear records the user's meetings on their Mac and transcribes them locally. \
                    Each transcript line is "[mm:ss] Name: text", where the user's own name marks their microphone \
                    and the other name (default "Call") is everyone else on the call. \
                    Use list_meetings or search_transcripts to find a meeting, then get_transcript to read it.
                    """,
            ])
        case "ping":
            return Self.result(id: id, [String: Any]())
        case "tools/list":
            return Self.result(id: id, ["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try call(name, arguments)
                return Self.result(id: id, ["content": [["type": "text", "text": text]]])
            } catch {
                return Self.result(id: id, [
                    "content": [["type": "text", "text": error.localizedDescription]],
                    "isError": true,
                ])
            }
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tools

    static let tools: [[String: Any]] = [
        tool("list_meetings",
             "List recorded meetings, newest first: id, title, call app, start time, length and transcript status.",
             properties: [
                "limit": ["type": "integer", "description": "How many to return (default 20, at most 200)."],
                "since": ["type": "string", "description": "Only meetings on or after this date, YYYY-MM-DD."],
                "query": ["type": "string", "description": "Only meetings whose title or app contains this text."],
             ], readOnly: true),
        tool("get_transcript",
             "The full transcript of one meeting as markdown, one line per turn: [mm:ss] Speaker: text.",
             properties: ["id": ["type": "string", "description": "Meeting id from list_meetings, or \"latest\"."]],
             required: ["id"], readOnly: true),
        tool("search_transcripts",
             "Find transcript lines containing all the given words (case-insensitive), across every meeting.",
             properties: [
                "query": ["type": "string", "description": "Words to look for."],
                "limit": ["type": "integer", "description": "Maximum lines to return (default 30)."],
             ], required: ["query"], readOnly: true),
        tool("recording_status",
             "Whether a recording is running now, and which meetings are waiting to be transcribed.",
             properties: [:], readOnly: true),
        tool("start_recording",
             "Start recording now in the Overhear menu bar app (it must be installed). Records the microphone and the Mac's audio.",
             properties: [:], readOnly: false),
        tool("stop_recording",
             "Stop the current recording. The transcript is made on the Mac right after.",
             properties: [:], readOnly: false),
    ]

    private static func tool(_ name: String, _ description: String, properties: [String: Any],
                             required: [String] = [], readOnly: Bool) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return [
            "name": name,
            "description": description,
            "inputSchema": schema,
            "annotations": ["readOnlyHint": readOnly, "openWorldHint": false],
        ]
    }

    struct ToolError: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    func call(_ name: String, _ arguments: [String: Any]) throws -> String {
        switch name {
        case "list_meetings": return try listMeetings(arguments)
        case "get_transcript": return try transcript(arguments)
        case "search_transcripts": return try search(arguments)
        case "recording_status": return status()
        case "start_recording": return try control("start")
        case "stop_recording": return try control("stop")
        default: throw ToolError("Unknown tool \(name)")
        }
    }

    private func meetings() -> [Meeting] {
        files.loadAll().sorted { $0.startedAt > $1.startedAt }
    }

    private func listMeetings(_ arguments: [String: Any]) throws -> String {
        let limit = min(max(Self.int(arguments["limit"]) ?? 20, 1), 200)
        var list = meetings()
        if let since = arguments["since"] as? String, !since.isEmpty {
            guard let date = Self.day.date(from: since) else { throw ToolError("since must be YYYY-MM-DD") }
            list = list.filter { $0.startedAt >= date }
        }
        if let query = (arguments["query"] as? String)?.lowercased(), !query.isEmpty {
            list = list.filter { ($0.title + " " + ($0.app ?? "")).lowercased().contains(query) }
        }
        let rows: [[String: Any]] = list.prefix(limit).map(summary)
        return Self.json(["count": list.count, "meetings": rows])
    }

    private func summary(_ m: Meeting) -> [String: Any] {
        var row: [String: Any] = [
            "id": m.id, "title": m.title, "started": Self.local.string(from: m.startedAt), "status": m.status.rawValue,
        ]
        if let app = m.app { row["app"] = app }
        if let d = m.duration { row["minutes"] = Int((d / 60).rounded()) }
        if let error = m.error { row["error"] = error }
        return row
    }

    private func transcript(_ arguments: [String: Any]) throws -> String {
        guard var id = arguments["id"] as? String, !id.isEmpty else { throw ToolError("id is required") }
        if id == "latest" {
            guard let latest = meetings().first(where: { $0.status == .done }) else { throw ToolError("No transcripts yet") }
            id = latest.id
        }
        guard let meeting = files.loadAll().first(where: { $0.id == id }) else {
            throw ToolError("No meeting with id \(id). Use list_meetings to find ids.")
        }
        guard let markdown = files.markdown(id) else {
            throw ToolError("\(meeting.title) has no transcript yet (status: \(meeting.status.rawValue)).")
        }
        return markdown
    }

    private func search(_ arguments: [String: Any]) throws -> String {
        let words = (arguments["query"] as? String ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { throw ToolError("query is required") }
        let limit = min(max(Self.int(arguments["limit"]) ?? 30, 1), 200)
        var hits: [[String: Any]] = []
        for meeting in meetings() where hits.count < limit {
            guard let markdown = files.markdown(meeting.id) else { continue }
            for line in markdown.split(separator: "\n") where line.hasPrefix("[") {
                let lower = line.lowercased()
                if words.allSatisfy({ lower.contains($0) }) {
                    hits.append(["id": meeting.id, "title": meeting.title,
                                 "started": Self.local.string(from: meeting.startedAt), "line": String(line)])
                    if hits.count == limit { break }
                }
            }
        }
        return Self.json(["matches": hits])
    }

    private func status() -> String {
        let all = meetings()
        var result: [String: Any] = ["recording": false]
        if let current = all.first(where: { $0.status == .recording }) {
            result["recording"] = true
            result["meeting"] = summary(current)
            result["elapsed_minutes"] = Int(Date().timeIntervalSince(current.startedAt) / 60)
        }
        result["waiting_for_transcript"] = all.filter { $0.status == .queued || $0.status == .transcribing }.map(summary)
        return Self.json(result)
    }

    private func control(_ action: String) throws -> String {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil else {
            throw ToolError("The Overhear app is not installed, so it cannot record.")
        }
        NSWorkspace.shared.open(URL(string: "overhear://\(action)")!)
        Thread.sleep(forTimeInterval: 1.5)
        return status()
    }

    // MARK: - Helpers

    static let bundleID = "io.github.eddii1.overhear"
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func int(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? Double).map { Int($0) } ?? (value as? String).flatMap { Int($0) }
    }

    private static func json(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func result(id: Any, _ result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        out.write(data)
    }
}
