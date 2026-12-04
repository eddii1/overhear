import AppKit
import Combine
import Foundation

/// Plain-file storage, one folder per meeting:
///
///     ~/Library/Application Support/Overhear/Meetings/2026-12-04_0900_ab12cd34/
///         meeting.json      metadata (Meeting)
///         mic.caf           recording in progress (16 kHz mono PCM, crash-safe)
///         system.caf
///         mic.m4a           after transcription (AAC, about 14 MB per hour)
///         system.m4a
///         transcript.json   segments with word timings (Transcript)
///         transcript.md     the readable transcript that gets exported
///
/// No database: everything is greppable, survives the app, and is easy to back up.
/// Thread-safe file access; use `MeetingStore` on the main actor for the UI.
struct MeetingFiles: Sendable {
    let root: URL

    static var defaultRoot: URL {
        if let override = ProcessInfo.processInfo.environment["OVERHEAR_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true).appendingPathComponent("Meetings")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overhear/Meetings", isDirectory: true)
    }

    func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    func url(_ id: String, _ file: String) -> URL { folder(id).appendingPathComponent(file) }

    static func newID(startedAt: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmm"
        let suffix = UUID().uuidString.prefix(8).lowercased()
        return "\(f.string(from: startedAt))_\(suffix)"
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func save(_ meeting: Meeting) throws {
        try FileManager.default.createDirectory(at: folder(meeting.id), withIntermediateDirectories: true)
        try Self.encoder.encode(meeting).write(to: url(meeting.id, "meeting.json"), options: .atomic)
    }

    func loadAll() -> [Meeting] {
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meeting.json")) else { return nil }
            return try? Self.decoder.decode(Meeting.self, from: data)
        }
    }

    func loadTranscript(_ id: String) -> Transcript? {
        guard let data = try? Data(contentsOf: url(id, "transcript.json")) else { return nil }
        return try? Self.decoder.decode(Transcript.self, from: data)
    }

    func saveTranscript(_ transcript: Transcript, markdown: String, for id: String) throws {
        try Self.encoder.encode(transcript).write(to: url(id, "transcript.json"), options: .atomic)
        try markdown.write(to: url(id, "transcript.md"), atomically: true, encoding: .utf8)
    }

    func markdown(_ id: String) -> String? {
        try? String(contentsOf: url(id, "transcript.md"), encoding: .utf8)
    }
}

/// The meeting list the UI observes. All mutations go through here so the
/// folder on disk and the published list never disagree.
@MainActor
final class MeetingStore: ObservableObject {
    @Published private(set) var meetings: [Meeting] = []
    let files: MeetingFiles

    init(files: MeetingFiles = MeetingFiles(root: MeetingFiles.defaultRoot)) {
        self.files = files
        try? FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        meetings = files.loadAll().sorted { $0.startedAt > $1.startedAt }
    }

    func meeting(_ id: String) -> Meeting? { meetings.first { $0.id == id } }

    /// Create the folder and metadata for a recording that starts now.
    func createRecording(app: String?, bundleID: String?, startedAt: Date = Date()) throws -> Meeting {
        let id = MeetingFiles.newID(startedAt: startedAt)
        let meeting = Meeting(
            id: id,
            title: Self.defaultTitle(app: app),
            app: app,
            appBundleID: bundleID,
            startedAt: startedAt,
            endedAt: nil,
            status: .recording,
            error: nil,
            audio: [
                AudioSource(file: "mic.caf", channel: 0, role: .mic),
                AudioSource(file: "system.caf", channel: 0, role: .system),
            ],
            transcriptSource: nil,
            exportedTo: nil)
        try files.save(meeting)
        upsert(meeting)
        return meeting
    }

    /// "Microsoft Teams call", or "Recording" when no call app was involved. The
    /// date is not part of the title: the UI shows it, and exports prefix it.
    nonisolated static func defaultTitle(app: String?) -> String {
        app.map { "\($0) call" } ?? "Recording"
    }

    func update(_ meeting: Meeting) {
        do {
            try files.save(meeting)
        } catch {
            NSLog("Overhear: cannot save meeting \(meeting.id): \(error)")
        }
        upsert(meeting)
    }

    func update(_ id: String, _ change: (inout Meeting) -> Void) {
        guard var m = meeting(id) else { return }
        change(&m)
        update(m)
    }

    /// Moves the meeting folder to the Trash (recoverable from Finder).
    func delete(_ id: String) {
        do {
            try FileManager.default.trashItem(at: files.folder(id), resultingItemURL: nil)
        } catch {
            NSLog("Overhear: cannot trash \(id): \(error)")
        }
        meetings.removeAll { $0.id == id }
    }

    /// After a crash or force quit: recordings that never ended get the time of
    /// their last audio write as end time and go back into the transcription queue.
    func recoverInterrupted() -> [String] {
        var recovered: [String] = []
        for m in meetings where m.status == .recording || m.status == .transcribing {
            var fixed = m
            if fixed.endedAt == nil {
                let dates = m.audio.compactMap {
                    try? files.url(m.id, $0.file).resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate
                }
                fixed.endedAt = dates.max() ?? m.startedAt
            }
            fixed.status = .queued
            update(fixed)
            recovered.append(m.id)
        }
        return recovered
    }

    private func upsert(_ meeting: Meeting) {
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[i] = meeting
        } else {
            meetings.append(meeting)
            meetings.sort { $0.startedAt > $1.startedAt }
        }
    }
}
