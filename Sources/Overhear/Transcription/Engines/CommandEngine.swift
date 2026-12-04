import Foundation

/// Any speech-to-text program as an engine. For each stretch of speech Overhear
/// writes a 16 kHz mono WAV and runs the command with `{input}` replaced by its
/// path and `{language}` by the first language code (or "auto"). Whatever the
/// command prints is the text. Example with whisper.cpp:
///
///     whisper-cli -m ~/models/ggml-large-v3-turbo.bin -l {language} -nt -np -f {input}
final class CommandEngine: SpeechEngine {
    static let sourcePrefix = "command:"
    /// A 30 s chunk should never take this long, even on a slow model.
    static let timeout: TimeInterval = 300

    let command: String
    let sourceName: String
    private let scratch: URL

    init(command: String) throws {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EngineError.emptyCommand }
        guard trimmed.contains("{input}") else { throw EngineError.missingInputPlaceholder }
        self.command = trimmed
        sourceName = Self.sourcePrefix + Self.programName(trimmed)
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("overhear-\(UUID().uuidString)")
    }

    deinit { try? FileManager.default.removeItem(at: scratch) }

    func prepare(status: @escaping (String?) -> Void) throws {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        _ = Shell.loginPath
    }

    func transcribe(_ samples: [Float], language: String?) throws -> EngineOutput {
        let wav = scratch.appendingPathComponent("chunk.wav")
        try SpeechEngines.writeWAV(samples, to: wav)
        defer { try? FileManager.default.removeItem(at: wav) }

        let line = Self.expand(command, input: wav.path, language: language)
        let result: Shell.Result
        do {
            result = try Shell.run(line, environment: ["OVERHEAR_INPUT": wav.path], timeout: Self.timeout)
        } catch is Shell.TimedOut {
            throw EngineError.commandTimedOut(seconds: Int(Self.timeout))
        }
        guard result.status == 0 else {
            let tail = result.stderr.split(separator: "\n").suffix(3).joined(separator: " ")
            throw EngineError.commandFailed(status: result.status, message: tail.isEmpty ? "no output" : tail)
        }
        return EngineOutput(text: Self.cleanText(result.stdout), words: [])
    }

    // MARK: - Pure helpers (unit-tested)

    static func expand(_ command: String, input: String, language: String?) -> String {
        command
            .replacingOccurrences(of: "{input}", with: Shell.quote(input))
            .replacingOccurrences(of: "{language}", with: Shell.quote(language ?? "auto"))
    }

    /// "whisper-cli" for "/opt/homebrew/bin/whisper-cli -m ... -f {input}".
    static func programName(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        let program: Substring
        if let quote = trimmed.first, quote == "'" || quote == "\"",
           let close = trimmed.dropFirst().firstIndex(of: quote) {
            program = trimmed[trimmed.index(after: trimmed.startIndex)..<close]
        } else {
            program = trimmed.split(whereSeparator: \.isWhitespace).first ?? Substring(trimmed)
        }
        return (String(program) as NSString).lastPathComponent
    }

    /// Joins the printed lines and drops non-speech tags such as "[BLANK_AUDIO]",
    /// "(music)" and "[00:00:00.000 --> 00:00:04.000]" timestamps.
    static func cleanText(_ output: String) -> String {
        output
            .split(whereSeparator: \.isNewline)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("["), let close = s.firstIndex(of: "]"), s[s.startIndex...close].contains("-->") {
                    s = String(s[s.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                }
                return s
            }
            .filter { s in
                !s.isEmpty && !((s.hasPrefix("[") && s.hasSuffix("]")) || (s.hasPrefix("(") && s.hasSuffix(")")))
            }
            .joined(separator: " ")
    }
}
