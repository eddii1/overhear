import Foundation
import os

/// Runs the user's "after each transcript" command, for example to summarize
/// with an LLM, file the transcript into notes, or send it somewhere. The
/// command runs in the meeting's folder with details in environment variables;
/// its output goes to `hook.log` next to the transcript.
enum AfterTranscriptHook {
    /// Ten minutes: enough for a local LLM to summarize a long meeting.
    static let timeout: TimeInterval = 600
    private static let log = Logger(subsystem: "overhear", category: "Hook")

    struct Outcome: Sendable {
        var succeeded: Bool
        var summary: String
    }

    static func environment(_ meeting: Meeting, files: MeetingFiles) -> [String: String] {
        let iso = ISO8601DateFormatter()
        var env = [
            "OVERHEAR_MEETING_ID": meeting.id,
            "OVERHEAR_TITLE": meeting.title,
            "OVERHEAR_STARTED_AT": iso.string(from: meeting.startedAt),
            "OVERHEAR_MEETING_DIR": files.folder(meeting.id).path,
            "OVERHEAR_TRANSCRIPT": files.url(meeting.id, "transcript.md").path,
            "OVERHEAR_TRANSCRIPT_JSON": files.url(meeting.id, "transcript.json").path,
            "OVERHEAR_APP": meeting.app ?? "",
            "OVERHEAR_EXPORTED_TO": meeting.exportedTo ?? "",
        ]
        if let duration = meeting.duration { env["OVERHEAR_DURATION_SECONDS"] = String(Int(duration)) }
        return env
    }

    /// Blocks until the command finishes; call it off the main thread.
    static func run(_ command: String, meeting: Meeting, files: MeetingFiles) -> Outcome {
        let folder = files.folder(meeting.id)
        let line = "cd \(Shell.quote(folder.path)) && \(command)"
        let started = Date()
        let outcome: Outcome
        var logText = "$ \(command)\n"
        do {
            let result = try Shell.run(line, environment: environment(meeting, files: files), timeout: timeout)
            logText += result.stdout + (result.stderr.isEmpty ? "" : "\n[stderr]\n" + result.stderr)
            logText += "\n[exit \(result.status) after \(Int(Date().timeIntervalSince(started))) s]\n"
            let lastError = result.stderr.split(separator: "\n").last.map(String.init) ?? ""
            outcome = result.status == 0
                ? Outcome(succeeded: true, summary: "")
                : Outcome(succeeded: false, summary: "exit \(result.status)" + (lastError.isEmpty ? "" : ": \(lastError)"))
        } catch {
            logText += "\n[stopped after \(Int(timeout)) s]\n"
            outcome = Outcome(succeeded: false, summary: "did not finish within \(Int(timeout / 60)) minutes")
        }
        try? logText.write(to: files.url(meeting.id, "hook.log"), atomically: true, encoding: .utf8)
        log.info("Hook for \(meeting.id): \(outcome.succeeded ? "ok" : outcome.summary)")
        return outcome
    }
}
