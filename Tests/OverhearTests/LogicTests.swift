import Foundation
import Testing
@testable import Overhear

private func energies(_ pattern: [(seconds: Double, level: Float)]) -> [Float] {
    pattern.flatMap { Array(repeating: $0.level, count: Int(($0.seconds / 0.02).rounded())) }
}

@Suite struct ChunkerTests {
    let chunker = Chunker()

    @Test func silenceGivesNoChunks() {
        #expect(chunker.chunks(energies: energies([(60, 0.0005)])).isEmpty)
        #expect(chunker.chunks(energies: energies([(60, 0.00008)])).isEmpty)
    }

    @Test func speechBetweenSilenceIsOneChunkWithPadding() {
        let chunks = chunker.chunks(energies: energies([(10, 0.0005), (5, 0.05), (10, 0.0005)]))
        #expect(chunks.count == 1)
        #expect(abs(chunks[0].lowerBound - 9.75) < 0.05)
        #expect(abs(chunks[0].upperBound - 15.25) < 0.05)
    }

    @Test func clicksShorterThanMinSoundAreDropped() {
        #expect(chunker.chunks(energies: energies([(5, 0.0005), (0.1, 0.05), (5, 0.0005)])).isEmpty)
    }

    @Test func longSpeechIsSplitUnderMaxAtQuietestPoint() throws {
        // 70 s of speech with a short dip at 20 s: the dip should be the first cut.
        let e = energies([(20, 0.05), (0.4, 0.004), (49.6, 0.05)])
        let chunks = chunker.chunks(energies: e)
        try #require(chunks.count >= 3)
        #expect(chunks.allSatisfy { $0.upperBound - $0.lowerBound <= chunker.config.maxChunk + 0.01 })
        #expect(abs(chunks[0].upperBound - 20.2) < 0.3)
        // Contiguous coverage: no audio between pieces is lost.
        for (a, b) in zip(chunks, chunks.dropFirst()) { #expect(b.lowerBound <= a.upperBound + 0.001) }
    }

    @Test func closePhrasesAreMergedWhileTheyFit() {
        let e = energies([(2, 0.0005), (2, 0.05), (2, 0.0005), (2, 0.05), (10, 0.0005), (2, 0.05), (2, 0.0005)])
        let chunks = chunker.chunks(energies: e)
        #expect(chunks.count == 2)
    }

    @Test func quietMicSpeechIsFound() {
        // Headset at low input volume: room at -82 dBFS, speech at -50 dBFS.
        #expect(chunker.chunks(energies: energies([(5, 0.00008), (3, 0.003), (5, 0.00008)])).count == 1)
    }

    @Test func continuousSpeechIsNotMistakenForNoise() {
        #expect(chunker.chunks(energies: energies([(25, 0.05)])).count == 1)
    }

    @Test func noisyRoomRaisesTheThreshold() {
        // Fan noise at 0.003 (above the absolute floor) is the room, not speech.
        #expect(chunker.chunks(energies: energies([(30, 0.003)])).isEmpty)
        // Speech on top of that noise is still found.
        #expect(chunker.chunks(energies: energies([(10, 0.003), (3, 0.05), (10, 0.003)])).count == 1)
    }
}

@Suite struct FormatterTests {
    func seg(_ role: ChannelRole, _ start: Double, _ end: Double, _ text: String) -> Segment {
        Segment(role: role, start: start, end: end, text: text, words: [])
    }

    @Test func turnsInterleaveByTimeAndJoinSameSpeaker() {
        let turns = TranscriptFormatter.turns(from: [
            seg(.system, 5, 8, "How are you?"),
            seg(.mic, 0, 3, "Hello."),
            seg(.mic, 9, 10, "Good."),
            seg(.mic, 11, 12, "Thanks."),
        ])
        #expect(turns.map(\.text) == ["Hello.", "How are you?", "Good. Thanks."])
        #expect(turns.map(\.role) == [.mic, .system, .mic])
    }

    @Test func longMonologueKeepsTimestamps() {
        let segments = (0..<5).map { seg(.system, Double($0) * 25, Double($0) * 25 + 24, "part \($0)") }
        #expect(TranscriptFormatter.turns(from: segments).count >= 3)
    }

    @Test func timestamps() {
        #expect(TranscriptFormatter.timestamp(65) == "01:05")
        #expect(TranscriptFormatter.timestamp(3725) == "1:02:05")
    }

    @Test func markdownHasHeaderAndNamedLines() {
        let start = Date(timeIntervalSince1970: 1_796_198_400)
        let meeting = Meeting(
            id: "2026-12-02_0900_abcd1234", title: "Standup", app: "Microsoft Teams", appBundleID: nil,
            startedAt: start, endedAt: start.addingTimeInterval(600), status: .done, error: nil, audio: [],
            transcriptSource: nil, exportedTo: nil)
        let md = TranscriptFormatter.markdown(
            meeting: meeting,
            transcript: Transcript(source: "parakeet-tdt-v3", segments: [seg(.mic, 1, 2, "Hi"), seg(.system, 3, 4, "Morning")]),
            myName: "Ana", othersName: "Call")
        #expect(md.hasPrefix("# Standup\n"))
        #expect(md.contains("(10 min), Microsoft Teams. Local transcription (Parakeet TDT v3)."))
        #expect(md.contains("[00:01] Ana: Hi\n[00:03] Call: Morning\n"))
    }
}

@Suite struct EchoFilterTests {
    func seg(_ role: ChannelRole, _ start: Double, _ end: Double, _ text: String) -> Segment {
        Segment(role: role, start: start, end: end, text: text, words: [])
    }

    @Test func micCopyOfCallSpeechIsRemoved() {
        let out = EchoFilter.removeEcho(from: [
            seg(.system, 10, 15, "So the pipeline goes to test on Friday"),
            seg(.mic, 10.3, 15.2, "so the pipeline goes to test on friday."),
        ])
        #expect(out.count == 1 && out[0].role == .system)
    }

    @Test func realReplyIsKept() {
        let out = EchoFilter.removeEcho(from: [
            seg(.system, 10, 15, "Can you push it to test on Friday?"),
            seg(.mic, 15.5, 18, "Yes, I will do it tomorrow morning"),
        ])
        #expect(out.count == 2)
    }

    @Test func sameWordsAtAnotherTimeAreKept() {
        let out = EchoFilter.removeEcho(from: [
            seg(.system, 10, 15, "the pipeline goes to test"),
            seg(.mic, 60, 64, "the pipeline goes to test"),
        ])
        #expect(out.count == 2)
    }
}

@Suite struct ChannelWriterTests {
    @Test func smallJitterIsIgnored() {
        #expect(ChannelWriter.placement(expectedFrame: 16_800, framesWritten: 16_000) == (0, 0))
        #expect(ChannelWriter.placement(expectedFrame: 15_000, framesWritten: 16_000) == (0, 0))
    }

    @Test func gapIsFilledWithSilence() {
        // System audio paused for 3 s: 48 000 frames of silence keep the channels aligned.
        #expect(ChannelWriter.placement(expectedFrame: 64_000, framesWritten: 16_000) == (48_000, 0))
    }

    @Test func runningAheadDropsSamples() {
        #expect(ChannelWriter.placement(expectedFrame: 10_000, framesWritten: 16_000) == (0, 6_000))
    }
}

@MainActor @Suite struct DetectorTests {
    let teams = MicUser(bundleID: "com.microsoft.teams2", name: "Microsoft Teams")

    @Test func startsAfterDebounceAndEndsAfterGrace() {
        let detector = MeetingDetector()
        var seen: Set<MicUser> = []
        var events: [String] = []
        detector.probe = { seen }
        detector.onStart = { events.append("start \($0.name)") }
        detector.onEnd = { events.append("end \($0.name)") }
        let t0 = Date()

        seen = [teams]
        detector.poll(now: t0)
        #expect(events.isEmpty)
        detector.poll(now: t0.addingTimeInterval(2))
        #expect(events == ["start Microsoft Teams"])

        seen = []
        detector.poll(now: t0.addingTimeInterval(10))
        #expect(events.count == 1)  // a short drop is not the end of the call
        seen = [teams]
        detector.poll(now: t0.addingTimeInterval(15))
        seen = []
        detector.poll(now: t0.addingTimeInterval(20))
        detector.poll(now: t0.addingTimeInterval(41))
        #expect(events == ["start Microsoft Teams", "end Microsoft Teams"])
    }

    @Test func micTestShorterThanDebounceIsIgnored() {
        let detector = MeetingDetector()
        var seen: Set<MicUser> = [teams]
        var started = false
        detector.probe = { seen }
        detector.onStart = { _ in started = true }
        let t0 = Date()
        detector.poll(now: t0)
        seen = []
        detector.poll(now: t0.addingTimeInterval(1.5))
        seen = [teams]
        detector.poll(now: t0.addingTimeInterval(3))
        #expect(!started)
    }

    @Test func catalog() {
        #expect(MeetingApps.name(for: "com.microsoft.teams2") == "Microsoft Teams")
        #expect(MeetingApps.name(for: "com.apple.WebKit.GPU") == "Safari")
        #expect(MeetingApps.name(for: "com.hnc.Discord") == nil)
        #expect(MeetingApps.name(for: "com.apple.Sound-Settings.extension") == nil)
    }
}

@Suite struct ImportAndStorageTests {
    @Test func anarlogWordsBecomeSegmentsPerChannel() {
        let words: [AnarlogImporter.ChannelWord] = [
            .init(role: .mic, word: Word(text: "Hello", start: 0, end: 0.4)),
            .init(role: .mic, word: Word(text: "there", start: 0.5, end: 0.9)),
            .init(role: .system, word: Word(text: "Hi", start: 1.0, end: 1.2)),
            .init(role: .mic, word: Word(text: "Later", start: 5, end: 5.4)),
        ]
        let segments = AnarlogImporter.segments(from: words)
        #expect(segments.map(\.text) == ["Hello there", "Hi", "Later"])
        #expect(segments.map(\.role) == [.mic, .system, .mic])
    }

    @Test func meetingRoundTripsThroughDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhear-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = MeetingFiles(root: root)
        let meeting = Meeting(
            id: MeetingFiles.newID(startedAt: Date()), title: "T", app: nil, appBundleID: nil,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), endedAt: nil, status: .queued, error: nil,
            audio: [AudioSource(file: "mic.caf", channel: 0, role: .mic)], transcriptSource: nil, exportedTo: nil)
        try files.save(meeting)
        #expect(files.loadAll() == [meeting])
    }

    func meeting(title: String) -> Meeting {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 4, 9, 0)
        return Meeting(
            id: "x", title: title, app: nil, appBundleID: nil, startedAt: Calendar.current.date(from: c)!,
            endedAt: nil, status: .done, error: nil, audio: [], transcriptSource: nil, exportedTo: nil)
    }

    @Test func exportNameIsPrefixedWithDateAndTime() {
        #expect(AppController.exportFileName(meeting(title: "Microsoft Teams call")) == "2026-12-04 0900 Microsoft Teams call.md")
        #expect(AppController.exportFileName(meeting(title: "Sync: plan/scope")) == "2026-12-04 0900 Sync plan-scope.md")
    }

    @Test func exportNameKeepsDatedTitles() {
        #expect(AppController.exportFileName(meeting(title: "2026-11-18 Team - Standup")) == "2026-11-18 Team - Standup.md")
    }
}
