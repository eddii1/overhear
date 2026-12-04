import AVFoundation
import Foundation
import Speech
import os

/// Apple's on-device SpeechTranscriber (macOS 26 and later). Nothing to download
/// with the app: macOS installs the language model once, on first use. It needs
/// one language per meeting (no automatic detection): the first code of the
/// Languages setting, otherwise the language macOS is displayed in. Not the
/// region locale: someone in Italy using macOS in English speaks English more
/// often than their it_IT number format suggests.
final class AppleSpeechEngine: SpeechEngine {
    static let source = "apple-speech"
    private static let log = Logger(subsystem: "overhear", category: "AppleSpeech")
    var sourceName: String { Self.source }

    private var locale: Locale?
    private var preparedFor: String?
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("overhear-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: scratch) }

    func prepare(status: @escaping (String?) -> Void) throws {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    func transcribe(_ samples: [Float], language: String?) throws -> EngineOutput {
        guard #available(macOS 26, *) else { throw EngineError.appleSpeechNeedsMacOS26 }
        let wav = scratch.appendingPathComponent("chunk.wav")
        try SpeechEngines.writeWAV(samples, to: wav)
        defer { try? FileManager.default.removeItem(at: wav) }
        let requested = language ?? Self.defaultLanguage
        return try Blocking.run { [self] in
            let locale = try await self.ensureLocale(requested)
            return try await Self.transcribe(file: wav, locale: locale)
        }
    }

    /// The first preferred language, such as "en-IT": the language the user reads macOS in.
    static var defaultLanguage: String { Locale.preferredLanguages.first ?? "en-US" }

    @available(macOS 26, *)
    private func ensureLocale(_ requested: String) async throws -> Locale {
        if let locale, preparedFor == requested { return locale }
        guard SpeechTranscriber.isAvailable else {
            throw EngineError.appleSpeechUnavailable("this Mac does not support on-device transcription")
        }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: requested)) else {
            throw EngineError.appleSpeechUnavailable("no model for \(requested)")
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        locale = supported
        preparedFor = requested
        Self.log.info("Apple Speech uses \(supported.identifier, privacy: .public) for \(requested, privacy: .public)")
        return supported
    }

    @available(macOS 26, *)
    private static func transcribe(file: URL, locale: Locale) async throws -> EngineOutput {
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var tokens: [(String, Double, Double)] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    let piece = String(result.text[run.range].characters)
                    if let range = run.audioTimeRange {
                        tokens.append((piece, range.start.seconds, range.end.seconds))
                    } else {
                        tokens.append((piece, tokens.last?.2 ?? 0, tokens.last?.2 ?? 0))
                    }
                }
            }
            return tokens
        }
        let audio = try AVAudioFile(forReading: file)
        if let last = try await analyzer.analyzeSequence(from: audio) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let tokens = try await collect.value
        let words = Self.words(from: tokens)
        return EngineOutput(text: tokens.map(\.0).joined(), words: words)
    }

    /// Joins sub-word tokens into words: a token that starts with whitespace begins a new word.
    static func words(from tokens: [(String, Double, Double)]) -> [Word] {
        var words: [Word] = []
        for (piece, start, end) in tokens {
            let startsWord = piece.first?.isWhitespace ?? true
            let text = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if startsWord || words.isEmpty {
                words.append(Word(text: text, start: start, end: end))
            } else {
                words[words.count - 1].text += text
                words[words.count - 1].end = end
            }
        }
        return words
    }
}

/// Runs async work from a synchronous caller on a background queue (never the
/// main thread or a Swift concurrency thread, which would deadlock).
enum Blocking {
    static func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var outcome: Result<T, Error>?
        Task.detached {
            do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
            done.signal()
        }
        done.wait()
        return try outcome!.get()
    }
}
