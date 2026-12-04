import Foundation

/// One line of the readable transcript: who spoke, from when, and what.
struct Turn: Hashable, Sendable {
    var role: ChannelRole
    var start: Double
    var end: Double
    var text: String
}

/// Turns segments into readable turns and the markdown file that gets exported.
/// Pure logic, unit-tested.
enum TranscriptFormatter {
    /// Consecutive segments of the same speaker are joined when the pause between
    /// them is at most `joinGap` seconds and the joined turn stays under `maxTurn`
    /// seconds, so every line still carries a useful timestamp.
    static func turns(from segments: [Segment], joinGap: Double = 2, maxTurn: Double = 60) -> [Turn] {
        let sorted = segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start == $1.start ? $0.role == .mic && $1.role == .system : $0.start < $1.start }
        var turns: [Turn] = []
        for s in sorted {
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if var last = turns.last, last.role == s.role,
               s.start - last.end <= joinGap, s.end - last.start <= maxTurn {
                last.end = max(last.end, s.end)
                last.text += " " + text
                turns[turns.count - 1] = last
            } else {
                turns.append(Turn(role: s.role, start: s.start, end: s.end, text: text))
            }
        }
        return turns
    }

    /// "[mm:ss]" under an hour, "[h:mm:ss]" from one hour.
    static func timestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func markdown(meeting: Meeting, transcript: Transcript, myName: String, othersName: String) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_GB")
        day.dateFormat = "EEE yyyy-MM-dd HH:mm"
        let time = DateFormatter()
        time.dateFormat = "HH:mm"

        var when = day.string(from: meeting.startedAt)
        if let end = meeting.endedAt {
            let seconds = end.timeIntervalSince(meeting.startedAt)
            when += "-\(time.string(from: end)) (\(seconds < 60 ? "under 1 min" : Formatters.minutes(seconds)))"
        }
        let app = meeting.app.map { ", \($0)" } ?? ""
        let source = transcript.source.hasPrefix("anarlog")
            ? "Transcript imported from Anarlog (\(transcript.source))"
            : "Local transcription (\(SpeechEngines.displayName(source: transcript.source)))"

        var out = "# \(meeting.title)\n\n"
        out += "Overhear meeting \(meeting.id), \(when)\(app). \(source). "
        out += "\(myName) = microphone, \(othersName) = everyone else on the call.\n\n"
        let lines = turns(from: transcript.segments).map { turn in
            let who = turn.role == .mic ? myName : othersName
            return "[\(timestamp(turn.start))] \(who): \(turn.text)"
        }
        out += lines.isEmpty ? "_No speech was found in the recording._\n" : lines.joined(separator: "\n") + "\n"
        return out
    }
}
