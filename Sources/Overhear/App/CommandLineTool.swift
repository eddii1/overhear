import Foundation
import SQLite3

/// Command-line entry points in the same binary:
///
///     Overhear --probe-mic                          list apps using the microphone right now
///     Overhear --import-anarlog                     copy Anarlog (Hyprnote) meetings into Overhear (idempotent)
///     Overhear --transcribe MEETING_ID [--engine parakeet|apple|command] [--command CMD] [--language CODES]
///                                                   transcribe one meeting and print the result
///     Overhear --record-test SECONDS                record like the app does and report what each channel got
///     Overhear --mcp                                MCP server on stdio for Claude and other AI tools
///     Overhear --seed-demo                          made-up meetings for screenshots (needs OVERHEAR_HOME)
///     Overhear --snapshot DIR                       render every view to PNG
enum CommandLineTool {
    static func run(_ arguments: [String]) -> Int32 {
        do {
            switch arguments.first {
            case "--probe-mic":
                probeMic()
            case "--import-anarlog":
                try AnarlogImporter().run()
            case "--mcp":
                MCPServer().serve()
            case "--seed-demo":
                try DemoData.seed()
            case "--snapshot":
                guard let dir = value(after: "--snapshot", in: arguments) else { throw usage }
                MainActor.assumeIsolated { Snapshots.render(to: URL(fileURLWithPath: dir)) }
            case "--record-test":
                try recordTest(seconds: Double(value(after: "--record-test", in: arguments) ?? "5") ?? 5)
            case "--transcribe":
                guard let id = value(after: "--transcribe", in: arguments) else { throw usage }
                let engine = EngineChoice(
                    id: value(after: "--engine", in: arguments) ?? UserDefaults.standard.string(forKey: "engine") ?? "",
                    command: value(after: "--command", in: arguments) ?? UserDefaults.standard.string(forKey: "engineCommand") ?? "")
                try transcribe(id, languageHint: value(after: "--language", in: arguments), engine: engine)
            default:
                throw usage
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("overhear: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static let usage = NSError(domain: "overhear", code: 64, userInfo: [
        NSLocalizedDescriptionKey: "usage: Overhear [--probe-mic | --import-anarlog | --record-test SECONDS | --mcp | --seed-demo | --snapshot DIR | --transcribe ID [--language CODES] [--engine parakeet|apple|command] [--command CMD]]",
    ])

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    private static func probeMic() {
        let entries = AudioProcesses.inputUsers()
        if entries.isEmpty { print("No process has audio input running.") }
        for entry in entries {
            let parent = AudioProcesses.parentApp(of: entry.pid)
            let meeting = MeetingApps.name(for: parent?.bundleID ?? entry.bundleID)
            print("pid \(entry.pid)  \(entry.bundleID)  parent=\(parent?.bundleID ?? "-")  meeting=\(meeting ?? "no")")
        }
    }

    /// Records for `seconds` into a new meeting folder (status queued, not transcribed)
    /// and prints per-channel duration, peak and how much was above silence.
    private static func recordTest(seconds: Double) throws {
        let files = MeetingFiles(root: MeetingFiles.defaultRoot)
        let started = Date()
        var meeting = Meeting(
            id: MeetingFiles.newID(startedAt: started), title: "Record test", app: nil, appBundleID: nil,
            startedAt: started, endedAt: nil, status: .recording, error: nil,
            audio: [AudioSource(file: "mic.caf", channel: 0, role: .mic),
                    AudioSource(file: "system.caf", channel: 0, role: .system)],
            transcriptSource: nil, exportedTo: nil)
        try files.save(meeting)
        let recorder = Recorder()
        try recorder.start(micURL: files.url(meeting.id, "mic.caf"), systemURL: files.url(meeting.id, "system.caf"))
        if let problem = recorder.systemAudioProblem { print("system audio: \(problem)") }
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        if let error = recorder.stop() { print("write error: \(error.localizedDescription)") }
        meeting.endedAt = Date()
        meeting.status = .queued
        try files.save(meeting)
        print("meeting \(meeting.id)")
        for source in meeting.audio {
            let reader = try ChannelReader(url: files.url(meeting.id, source.file), channel: 0)
            let e = try reader.energies()
            let loud = e.filter { $0 > 0.002 }.count
            print(String(format: "%@: %.2f s, peak RMS %.4f, %.1f s above silence",
                         source.role.rawValue, reader.duration, e.max() ?? 0, Double(loud) * 0.02))
        }
    }

    private static func transcribe(_ id: String, languageHint: String?, engine: EngineChoice) throws {
        let files = MeetingFiles(root: MeetingFiles.defaultRoot)
        guard let meeting = files.loadAll().first(where: { $0.id == id }) else {
            throw NSError(domain: "overhear", code: 2, userInfo: [NSLocalizedDescriptionKey: "No meeting \(id)"])
        }
        let done = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        let started = Date()
        let transcriber = Transcriber { event in
            switch event {
            case .finished(_, let transcript):
                outcome.set(.success(transcript))
                done.signal()
            case .failed(_, let message):
                outcome.set(.failure(NSError(domain: "overhear", code: 3, userInfo: [NSLocalizedDescriptionKey: message])))
                done.signal()
            case .status(let message?): FileHandle.standardError.write(Data("\(message)\n".utf8))
            default: break
            }
        }
        transcriber.enqueue(.init(id: id, folder: files.folder(id), audio: meeting.audio, languageHint: languageHint,
                                   engine: engine))
        done.wait()
        let transcript = try outcome.get()
        let markdown = TranscriptFormatter.markdown(meeting: meeting, transcript: transcript, myName: "Me", othersName: "Call")
        print(markdown)
        FileHandle.standardError.write(Data(String(
            format: "%d segments in %.1f s\n", transcript.segments.count, Date().timeIntervalSince(started)).utf8))
    }
}

/// Hands the transcriber's result from its queue to the waiting command-line thread.
private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Transcript, Error>?

    func set(_ value: Result<Transcript, Error>) { lock.withLock { result = value } }

    func get() throws -> Transcript {
        guard let result = lock.withLock({ result }) else {
            throw NSError(domain: "overhear", code: 4, userInfo: [NSLocalizedDescriptionKey: "No result"])
        }
        return try result.get()
    }
}

/// One-time copy of Anarlog's meetings: transcript words from its SQLite
/// database (opened read-only), audio cloned from its session folders (APFS
/// clone, no extra disk). Anarlog's data is never modified. Re-running skips
/// meetings already imported.
struct AnarlogImporter {
    var anarlogDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("anarlog", isDirectory: true)
    let files = MeetingFiles(root: MeetingFiles.defaultRoot)

    struct ImportError: LocalizedError {
        var errorDescription: String?
    }

    func run() throws {
        let db = try openReadOnly(anarlogDir.appendingPathComponent("app.db").path)
        defer { sqlite3_close(db) }

        let sessions = try query(db, """
            SELECT id, created_at, started_at, ended_at, source_apps_json, title
            FROM sessions WHERE deleted_at IS NULL AND kind = 'meeting' ORDER BY created_at
            """)
        var imported = 0, skipped = 0, withoutWords = 0
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)

        for row in sessions {
            let sessionID = row[0]
            // Anarlog sometimes kept a live and a batch transcript of the same audio: take the fuller one.
            let transcripts = try query(db, """
                SELECT started_at_ms, ended_at_ms, words_json, provider, model FROM transcripts
                WHERE session_id = ? AND deleted_at IS NULL
                ORDER BY json_array_length(words_json) DESC LIMIT 1
                """, bind: [sessionID])
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let startMs = transcripts.first.flatMap { Double($0[0]) }
                ?? (iso.date(from: row[2]) ?? iso.date(from: row[1]))!.timeIntervalSince1970 * 1000
            let startedAt = Date(timeIntervalSince1970: startMs / 1000)
            let id = MeetingFiles.newID(startedAt: startedAt).split(separator: "_").prefix(2).joined(separator: "_")
                + "_" + sessionID.prefix(8)
            if FileManager.default.fileExists(atPath: files.folder(id).path) {
                skipped += 1
                continue
            }

            let words = transcripts.first.map { parseWords($0[2]) } ?? []
            let segments = Self.segments(from: words)
            let app = appName(row[4])
            let audioURL = anarlogDir.appendingPathComponent("sessions/\(sessionID)/audio.mp3")
            let hasAudio = FileManager.default.fileExists(atPath: audioURL.path)
            let lastWordEnd = segments.map(\.end).max() ?? 0
            let endedAt: Date = {
                if let ms = transcripts.first.flatMap({ Double($0[1]) }), ms > startMs {
                    return Date(timeIntervalSince1970: ms / 1000)
                }
                if let ended = iso.date(from: row[3]) { return ended }
                return startedAt.addingTimeInterval(max(lastWordEnd, 1))
            }()
            let provider = transcripts.first.map { [$0[3], $0[4]].filter { !$0.isEmpty }.joined(separator: "/") } ?? ""
            let source = "anarlog:" + (provider.isEmpty ? "local" : provider)

            var meeting = Meeting(
                id: id,
                title: Self.title(row[5], app: app),
                app: app,
                appBundleID: nil,
                startedAt: startedAt,
                endedAt: endedAt,
                status: segments.isEmpty ? .failed : .done,
                error: segments.isEmpty ? "Imported from Anarlog without a transcript." : nil,
                audio: [],
                transcriptSource: segments.isEmpty ? nil : source,
                exportedTo: nil)
            try FileManager.default.createDirectory(at: files.folder(id), withIntermediateDirectories: true)
            if hasAudio {
                try FileManager.default.copyItem(at: audioURL, to: files.url(id, "audio.mp3"))
                meeting.audio = [
                    AudioSource(file: "audio.mp3", channel: 0, role: .mic),
                    AudioSource(file: "audio.mp3", channel: 1, role: .system),
                ]
            }
            if !segments.isEmpty {
                let transcript = Transcript(source: source, languageHint: nil, segments: segments)
                let markdown = TranscriptFormatter.markdown(
                    meeting: meeting, transcript: transcript,
                    myName: UserDefaults.standard.string(forKey: "myName") ?? Settings.defaultMyName,
                    othersName: UserDefaults.standard.string(forKey: "othersName") ?? Settings.defaultOthersName)
                try files.saveTranscript(transcript, markdown: markdown, for: id)
            } else {
                withoutWords += 1
            }
            try files.save(meeting)
            imported += 1
        }
        print("Imported \(imported) meetings (\(withoutWords) without a transcript), skipped \(skipped) already imported.")
    }

    /// A word tagged with its channel. Anarlog: channel 0 is the mic, any other channel the call.
    struct ChannelWord {
        var role: ChannelRole
        var word: Word
    }

    /// Anarlog words have start/end in ms from the transcript start.
    private func parseWords(_ json: String) -> [ChannelWord] {
        struct Raw: Decodable {
            var text: String
            var start_ms: Double
            var end_ms: Double
            var channel: Int?
        }
        guard let raw = try? JSONDecoder().decode([Raw].self, from: Data(json.utf8)) else { return [] }
        return raw.map {
            ChannelWord(
                role: ($0.channel ?? 1) == 0 ? .mic : .system,
                word: Word(text: $0.text.trimmingCharacters(in: .whitespaces), start: $0.start_ms / 1000, end: $0.end_ms / 1000))
        }
    }

    /// Groups words into segments per channel, splitting at pauses over 1 s or every 28 s.
    static func segments(from words: [ChannelWord]) -> [Segment] {
        var segments: [Segment] = []
        for role in ChannelRole.allCases {
            let roleWords = words
                .filter { $0.role == role && !$0.word.text.isEmpty }
                .map(\.word)
                .sorted { $0.start < $1.start }
            var current: [Word] = []
            func flush() {
                guard let first = current.first, let last = current.last else { return }
                segments.append(Segment(
                    role: role, start: first.start, end: max(last.end, first.start),
                    text: current.map(\.text).joined(separator: " "), words: current))
                current = []
            }
            for word in roleWords {
                if let last = current.last, let first = current.first,
                   word.start - last.end > 1.0 || word.end - first.start > 28 {
                    flush()
                }
                current.append(word)
            }
            flush()
        }
        return segments.sorted { $0.start < $1.start }
    }

    /// Anarlog's own title when it has a real one, otherwise "<App> call".
    static func title(_ anarlogTitle: String, app: String?) -> String {
        let t = anarlogTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "Untitled note" ? MeetingStore.defaultTitle(app: app) : t
    }

    private func appName(_ json: String) -> String? {
        struct App: Decodable { var name: String? }
        return (try? JSONDecoder().decode([App].self, from: Data(json.utf8)))?.first?.name
    }

    // MARK: - SQLite

    private func openReadOnly(_ path: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw ImportError(errorDescription: "Cannot open Anarlog's database at \(path)")
        }
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private func query(_ db: OpaquePointer, _ sql: String, bind: [String] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ImportError(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in bind.enumerated() {
            sqlite3_bind_text(statement, Int32(i + 1), value, -1, transient)
        }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let count = sqlite3_column_count(statement)
            rows.append((0..<count).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
            })
        }
        return rows
    }
}
