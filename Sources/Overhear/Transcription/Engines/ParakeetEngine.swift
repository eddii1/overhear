import Foundation
import SpeechKit
import os

/// NVIDIA Parakeet TDT 0.6B v3 (CoreML INT8). About 1 GB in memory while loaded.
final class ParakeetEngine: SpeechEngine {
    static let source = "parakeet-tdt-v3"
    private static let log = Logger(subsystem: "overhear", category: "Parakeet")
    private var model: ParakeetASRModel?

    var sourceName: String { Self.source }

    func prepare(status: @escaping (String?) -> Void) throws {
        guard model == nil else { return }
        let dir = try ModelLocator.ensureInstalled { status($0) }
        status("Loading the speech model")
        let started = Date()
        model = try ParakeetASRModel.load(from: dir)
        Self.log.info("Speech model loaded in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        status(nil)
    }

    func transcribe(_ samples: [Float], language: String?) throws -> EngineOutput {
        guard let model else { throw EngineError.audio("Parakeet is not loaded") }
        let text = try autoreleasepool {
            try model.transcribeAudio(samples, sampleRate: ChannelReader.sampleRate, language: language)
        }
        let words = (model.lastWordConfidences ?? []).map { w in
            Word(text: w.word, start: w.startTime ?? 0, end: w.endTime ?? w.startTime ?? 0)
        }
        return EngineOutput(text: text, words: words)
    }
}
