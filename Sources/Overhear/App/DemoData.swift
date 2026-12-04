import AVFoundation
import Foundation

/// `Overhear --seed-demo`: fills an empty library with made-up meetings, for
/// screenshots and for trying the UI without recording anything. Refuses to
/// run unless OVERHEAR_HOME points somewhere, so it never touches real data.
enum DemoData {
    struct Script {
        var title: String
        var app: String?
        var daysAgo: Int
        var hour: Int
        var minute: Int
        var minutes: Int
        var lines: [(ChannelRole, Double, String)]
    }

    static func seed() throws {
        guard ProcessInfo.processInfo.environment["OVERHEAR_HOME"] != nil else {
            throw NSError(domain: "overhear", code: 64, userInfo: [
                NSLocalizedDescriptionKey: "set OVERHEAR_HOME to an empty folder first; demo data never goes into your real library",
            ])
        }
        let files = MeetingFiles(root: MeetingFiles.defaultRoot)
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        for script in scripts {
            try write(script, files: files)
        }
        print("Seeded \(scripts.count) demo meetings in \(files.root.path)")
    }

    private static func write(_ s: Script, files: MeetingFiles) throws {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -s.daysAgo, to: Date())!
        let start = calendar.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: day)!
        let id = MeetingFiles.newID(startedAt: start)
        try FileManager.default.createDirectory(at: files.folder(id), withIntermediateDirectories: true)

        // Silent audio of the right length, so the player shows real durations.
        let seconds = s.minutes * 60
        for name in ["mic", "system"] {
            let caf = files.url(id, "\(name).caf")
            try writeSilence(seconds: seconds, to: caf)
            try AudioCompressor.compress(caf, to: files.url(id, "\(name).m4a"))
            try FileManager.default.removeItem(at: caf)
        }

        let segments = s.lines.map { role, at, text in
            Segment(role: role, start: at, end: at + max(2, Double(text.split(separator: " ").count) * 0.38),
                    text: text, words: [])
        }
        let transcript = Transcript(source: ParakeetEngine.source, languageHint: nil, segments: segments)
        let meeting = Meeting(
            id: id, title: s.title, app: s.app, appBundleID: nil, startedAt: start,
            endedAt: start.addingTimeInterval(Double(seconds)), status: .done, error: nil,
            audio: [AudioSource(file: "mic.m4a", channel: 0, role: .mic),
                    AudioSource(file: "system.m4a", channel: 0, role: .system)],
            transcriptSource: transcript.source, exportedTo: nil)
        try files.save(meeting)
        let markdown = TranscriptFormatter.markdown(
            meeting: meeting, transcript: transcript, myName: "Me", othersName: "Call")
        try files.saveTranscript(transcript, markdown: markdown, for: id)
    }

    private static func writeSilence(seconds: Int, to url: URL) throws {
        let rate = Double(ChannelWriter.sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let block = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate))!
        block.frameLength = block.frameCapacity
        for _ in 0..<seconds { try file.write(from: block) }
    }

    static let scripts: [Script] = [
        Script(title: "Weekly product sync", app: "Zoom", daysAgo: 0, hour: 9, minute: 30, minutes: 32, lines: [
            (.system, 2, "Morning everyone. Let's start with the release. Where are we on the export bug?"),
            (.mic, 9, "Fixed yesterday. The file name had a colon in it, which Finder doesn't like. It's in the build that went out last night."),
            (.system, 18, "Great. Did anyone hear back from the two customers who reported it?"),
            (.mic, 23, "One of them, yes. She confirmed it works now. I'll ping the other one today."),
            (.system, 31, "Perfect. Next item, onboarding. We said we'd cut the first screen. Priya, you had numbers on that?"),
            (.system, 40, "Yes. About a third of new users drop on the permissions step, not on the first screen. So cutting the first screen won't move much."),
            (.mic, 52, "That matches what I saw in the support inbox. People don't understand why we ask for system audio."),
            (.system, 60, "So the fix is one sentence explaining it, right where we ask."),
            (.mic, 66, "I can draft that copy today and share it in the channel before lunch."),
            (.system, 73, "Sounds good. Let's decide on Thursday. Anything else? No? Okay, thanks all."),
        ]),
        Script(title: "Design review: settings window", app: "Google Chrome", daysAgo: 0, hour: 14, minute: 0, minutes: 41, lines: [
            (.system, 3, "Can you see my screen? This is the new settings window."),
            (.mic, 8, "Yes. I like that it's one page now. The export section is much clearer."),
            (.system, 15, "The open question is the language field. Free text or a picker?"),
            (.mic, 21, "Free text with examples underneath. A picker with twenty-five languages is worse than typing two letters."),
        ]),
        Script(title: "1:1 with Sam", app: "Microsoft Teams", daysAgo: 1, hour: 16, minute: 30, minutes: 24, lines: [
            (.system, 1, "Hey, how was your week?"),
            (.mic, 4, "Busy but good. I finally shipped the recorder rewrite."),
        ]),
        Script(title: "Microsoft Teams call", app: "Microsoft Teams", daysAgo: 1, hour: 9, minute: 0, minutes: 12, lines: [
            (.system, 2, "Quick standup today, I have a hard stop at quarter past."),
            (.mic, 6, "Nothing blocking on my side."),
        ]),
        Script(title: "Call with Marta", app: "WhatsApp", daysAgo: 2, hour: 19, minute: 12, minutes: 18, lines: [
            (.system, 2, "Ciao! Allora, sabato confermato?"),
            (.mic, 5, "Sì, confermato. Ci vediamo alle dieci in stazione."),
        ]),
        Script(title: "Customer interview: Northwind", app: "Zoom", daysAgo: 3, hour: 11, minute: 0, minutes: 47, lines: [
            (.system, 4, "We record every sales call, but nobody wants a bot joining the meeting."),
            (.mic, 9, "That's exactly why this runs on the Mac. Nothing joins the call and nothing leaves the laptop."),
        ]),
        Script(title: "Recording", app: nil, daysAgo: 4, hour: 10, minute: 15, minutes: 6, lines: [
            (.mic, 1, "Notes for the talk: start with the problem, then the demo, then numbers."),
        ]),
        Script(title: "Planning: Q1 roadmap", app: "Google Chrome", daysAgo: 6, hour: 15, minute: 0, minutes: 58, lines: [
            (.system, 3, "Let's go through the roadmap draft top to bottom."),
            (.mic, 8, "Before we do, can we agree on what we're not doing this quarter?"),
        ]),
    ]
}
