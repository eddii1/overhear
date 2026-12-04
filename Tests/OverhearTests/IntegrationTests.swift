import Foundation
import Testing
@testable import Overhear

@Suite struct EngineTests {
    @Test func commandPlaceholdersAreQuoted() {
        let line = CommandEngine.expand("whisper-cli -l {language} -f {input}", input: "/tmp/it's.wav", language: nil)
        #expect(line == "whisper-cli -l 'auto' -f '/tmp/it'\\''s.wav'")
        #expect(CommandEngine.expand("x {input} {language}", input: "/a", language: "it") == "x '/a' 'it'")
    }

    @Test func programNameIsTheFirstWordsBasename() {
        #expect(CommandEngine.programName("/opt/homebrew/bin/whisper-cli -m m.bin -f {input}") == "whisper-cli")
        #expect(CommandEngine.programName("'/Applications/My Tool/run' {input}") == "run")
        #expect(CommandEngine.programName("mlx_whisper {input}") == "mlx_whisper")
    }

    @Test func commandOutputDropsTagsAndTimestamps() {
        let out = """

         Hello there.
        [BLANK_AUDIO]
        [00:00:00.000 --> 00:00:02.000]   General Kenobi.
        (music)
        """
        #expect(CommandEngine.cleanText(out) == "Hello there. General Kenobi.")
    }

    @Test func commandEngineNeedsInputPlaceholder() throws {
        #expect(throws: (any Error).self) { try CommandEngine(command: "whisper-cli -f file.wav") }
        #expect(throws: (any Error).self) { try CommandEngine(command: "  ") }
        let engine = try CommandEngine(command: "whisper-cli -f {input}")
        #expect(engine.sourceName == "command:whisper-cli")
    }

    @Test func commandEngineRunsARealCommand() throws {
        let engine = try CommandEngine(command: "test -s {input} && echo ' heard {language}'")
        try engine.prepare { _ in }
        let output = try engine.transcribe([Float](repeating: 0.1, count: 16000), language: "it")
        #expect(output.text == "heard it")
    }

    @Test func failingCommandReportsItsError() throws {
        let engine = try CommandEngine(command: "echo 'model not found' >&2; exit 3; {input}")
        try engine.prepare { _ in }
        #expect(throws: (any Error).self) { try engine.transcribe([0, 0, 0], language: nil) }
    }

    @Test func appleTokensBecomeWords() {
        let words = AppleSpeechEngine.words(from: [
            ("Hel", 0.0, 0.2), ("lo", 0.2, 0.4), (" world", 0.5, 0.9), (".", 0.9, 0.95), (" Again", 1.2, 1.5),
        ])
        #expect(words.map(\.text) == ["Hello", "world.", "Again"])
        #expect(words[1].start == 0.5 && words[1].end == 0.95)
    }

    @Test func choicesAndNames() {
        #expect(EngineChoice(id: "apple", command: "") == .apple)
        #expect(EngineChoice(id: "command", command: "x {input}") == .command("x {input}"))
        #expect(EngineChoice(id: "something-old", command: "") == .parakeet)
        #expect(SpeechEngines.firstLanguage(" it, en") == "it")
        #expect(SpeechEngines.firstLanguage("") == nil)
        #expect(SpeechEngines.displayName(source: "command:whisper-cli") == "whisper-cli")
        #expect(SpeechEngines.displayName(source: "apple-speech") == "Apple Speech")
        #expect(SpeechEngines.displayName(source: "parakeet-tdt-v3") == "Parakeet TDT v3")
    }
}

@Suite struct MCPTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhear-mcp-\(UUID().uuidString)")

    func server() throws -> MCPServer {
        let files = MeetingFiles(root: root)
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        let meeting = Meeting(
            id: "2026-12-01_0900_abcd1234", title: "Standup", app: "Zoom", appBundleID: nil,
            startedAt: Date(timeIntervalSince1970: 1_796_000_000), endedAt: Date(timeIntervalSince1970: 1_796_000_600),
            status: .done, error: nil, audio: [], transcriptSource: "parakeet-tdt-v3", exportedTo: nil)
        try files.save(meeting)
        let transcript = Transcript(source: "parakeet-tdt-v3", languageHint: nil, segments: [])
        try files.saveTranscript(transcript, markdown: "# Standup\n\n[00:05] Me: The budget review moves to Friday.\n", for: meeting.id)
        return MCPServer(files: files)
    }

    func call(_ server: MCPServer, _ json: String) -> [String: Any] {
        server.handle(line: json) ?? [:]
    }

    @Test func initializeNegotiatesVersion() throws {
        let s = try server()
        let reply = call(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        let result = reply["result"] as? [String: Any]
        #expect(result?["protocolVersion"] as? String == "2025-03-26")
        let old = call(s, #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect((old["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.protocolVersions[0])
    }

    @Test func notificationsGetNoReply() throws {
        let s = try server()
        #expect(s.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func searchAndReadTranscripts() throws {
        let s = try server()
        let search = call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_transcripts","arguments":{"query":"BUDGET friday"}}}"#)
        let text = (((search["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(text.contains("[00:05] Me: The budget review moves to Friday."))
        let latest = call(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_transcript","arguments":{"id":"latest"}}}"#)
        let md = (((latest["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        #expect(md.hasPrefix("# Standup"))
    }

    @Test func badCallsAreToolErrorsNotCrashes() throws {
        let s = try server()
        let missing = call(s, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_transcript","arguments":{"id":"nope"}}}"#)
        #expect((missing["result"] as? [String: Any])?["isError"] as? Bool == true)
        let unknown = call(s, #"{"jsonrpc":"2.0","id":6,"method":"nope"}"#)
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
        let garbage = call(s, "not json")
        #expect((garbage["error"] as? [String: Any])?["code"] as? Int == -32700)
    }
}

@Suite struct HookTests {
    @Test func hookSeesMeetingDetailsAndRunsInItsFolder() throws {
        let files = MeetingFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("overhear-hook-\(UUID().uuidString)"))
        let meeting = Meeting(
            id: "2026-12-01_0900_abcd1234", title: "Plan: Q1", app: "Zoom", appBundleID: nil,
            startedAt: Date(), endedAt: Date().addingTimeInterval(120), status: .done, error: nil,
            audio: [], transcriptSource: nil, exportedTo: nil)
        try FileManager.default.createDirectory(at: files.folder(meeting.id), withIntermediateDirectories: true)
        let ok = AfterTranscriptHook.run(#"printf '%s|%s|%s' "$OVERHEAR_TITLE" "$OVERHEAR_DURATION_SECONDS" "$PWD" > out.txt"#,
                                         meeting: meeting, files: files)
        #expect(ok.succeeded)
        let written = try String(contentsOf: files.url(meeting.id, "out.txt"), encoding: .utf8)
        #expect(written.hasPrefix("Plan: Q1|120|"))
        #expect(written.hasSuffix(meeting.id))
        let failed = AfterTranscriptHook.run("echo boom >&2; exit 4", meeting: meeting, files: files)
        #expect(!failed.succeeded && failed.summary == "exit 4: boom")
        #expect(try String(contentsOf: files.url(meeting.id, "hook.log"), encoding: .utf8).contains("[exit 4"))
    }
}
