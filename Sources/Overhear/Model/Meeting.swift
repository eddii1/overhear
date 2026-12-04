import Foundation

/// Which side of the call a stretch of audio belongs to.
/// `mic` is you (the microphone); `system` is everyone else (what the Mac plays).
enum ChannelRole: String, Codable, CaseIterable, Sendable {
    case mic
    case system
}

/// One audio source used to (re)transcribe a meeting: a file plus the channel
/// inside it. Native recordings have one mono file per role; Anarlog imports
/// have one stereo file with mic on channel 0 and system on channel 1.
struct AudioSource: Codable, Hashable, Sendable {
    var file: String
    var channel: Int
    var role: ChannelRole
}

enum MeetingStatus: String, Codable, Sendable {
    /// Audio is being captured right now.
    case recording
    /// Waiting for the transcriber.
    case queued
    /// The local model is running on it.
    case transcribing
    /// Transcript written.
    case done
    /// Transcription failed or there is nothing to transcribe; see `error`.
    case failed
}

/// The metadata of one meeting, stored as `meeting.json` in its folder.
struct Meeting: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    /// Display name of the app that held the call ("Microsoft Teams"), if known.
    var app: String?
    var appBundleID: String?
    var startedAt: Date
    var endedAt: Date?
    var status: MeetingStatus
    var error: String?
    var audio: [AudioSource]
    /// Where the transcript came from, for example "parakeet-tdt-v3" or "anarlog:cloud".
    var transcriptSource: String?
    /// Path of the last export of `transcript.md`, if any.
    var exportedTo: String?

    var duration: TimeInterval? {
        endedAt.map { $0.timeIntervalSince(startedAt) }
    }
}

/// A word with absolute timing in seconds from the start of the meeting.
struct Word: Codable, Hashable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// A stretch of speech on one channel, produced from one transcribed chunk.
struct Segment: Codable, Hashable, Sendable {
    var role: ChannelRole
    var start: Double
    var end: Double
    var text: String
    var words: [Word]
}

/// The contents of `transcript.json`.
struct Transcript: Codable, Sendable {
    var version: Int = 1
    var source: String
    var languageHint: String?
    var segments: [Segment]
}
