import Foundation
import os

/// Runs the chosen speech engine on finished recordings, one at a time, in the
/// background. The engine (Parakeet takes about 1 GB in memory) is loaded for the
/// first job and released when the queue empties, so it costs nothing between meetings.
final class Transcriber: @unchecked Sendable {
    struct Job: Sendable {
        var id: String
        var folder: URL
        var audio: [AudioSource]
        var languageHint: String?
        var engine: EngineChoice = .parakeet
    }

    enum Event: Sendable {
        case started(id: String)
        case progress(id: String, fraction: Double)
        case finished(id: String, transcript: Transcript)
        case failed(id: String, message: String)
        case status(String?)
    }

    private static let log = Logger(subsystem: "overhear", category: "Transcriber")

    private let queue = DispatchQueue(label: "overhear.transcriber", qos: .utility)
    private var engine: (choice: EngineChoice, instance: SpeechEngine)?
    private let lock = NSLock()
    private var pending = Set<String>()
    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    var pendingCount: Int { lock.withLock { pending.count } }

    func enqueue(_ job: Job) {
        let isNew = lock.withLock { pending.insert(job.id).inserted }
        guard isNew else { return }
        queue.async { [self] in
            run(job)
            let empty = lock.withLock {
                pending.remove(job.id)
                return pending.isEmpty
            }
            if empty {
                engine = nil
                Self.log.info("Queue empty, speech engine released")
            }
        }
    }

    private func run(_ job: Job) {
        onEvent(.started(id: job.id))
        do {
            let transcript = try transcribe(job)
            onEvent(.finished(id: job.id, transcript: transcript))
        } catch {
            Self.log.error("Transcription of \(job.id) failed: \(error.localizedDescription)")
            onEvent(.failed(id: job.id, message: error.localizedDescription))
        }
        onEvent(.status(nil))
    }

    private func loadedEngine(_ choice: EngineChoice) throws -> SpeechEngine {
        if let engine, engine.choice == choice { return engine.instance }
        engine = nil
        let instance = try SpeechEngines.make(choice)
        try instance.prepare { [onEvent] message in onEvent(.status(message)) }
        engine = (choice, instance)
        return instance
    }

    private func transcribe(_ job: Job) throws -> Transcript {
        let engine = try loadedEngine(job.engine)
        let hint = job.languageHint?.trimmingCharacters(in: .whitespaces)
        // Parakeet takes the whole hint ("en,it"); the other engines take one language.
        let language = job.engine == .parakeet ? (hint?.isEmpty == false ? hint : nil) : SpeechEngines.firstLanguage(hint)
        let readers = try job.audio.compactMap { source -> (AudioSource, ChannelReader)? in
            let url = job.folder.appendingPathComponent(source.file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (source, try ChannelReader(url: url, channel: source.channel))
        }
        guard !readers.isEmpty else { throw TranscriberError.noAudio }

        let totalSeconds = readers.reduce(0) { $0 + $1.1.duration }
        var doneSeconds = 0.0
        var segments: [Segment] = []
        let started = Date()

        for (source, reader) in readers {
            let chunks = Chunker().chunks(energies: try reader.energies())
            Self.log.info("\(job.id) \(source.role.rawValue): \(chunks.count) chunks over \(reader.duration, format: .fixed(precision: 0)) s")
            var covered = 0.0
            for chunk in chunks {
                let samples = try reader.samples(chunk)
                guard samples.count >= ChannelReader.sampleRate / 4 else { continue }
                let output = try engine.transcribe(samples, language: language)
                let cleaned = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.rangeOfCharacter(from: .alphanumerics) != nil {
                    let words = output.words.map { w in
                        Word(text: w.text, start: chunk.lowerBound + w.start, end: chunk.lowerBound + w.end)
                    }
                    let start = words.first?.start ?? chunk.lowerBound
                    let end = max(words.last?.end ?? chunk.upperBound, start)
                    segments.append(Segment(role: source.role, start: start, end: end, text: cleaned, words: words))
                }
                covered = chunk.upperBound
                onEvent(.progress(id: job.id, fraction: min(1, (doneSeconds + covered) / max(totalSeconds, 1))))
            }
            doneSeconds += reader.duration
        }

        let audioMinutes = totalSeconds / 60
        Self.log.info("\(job.id) [\(engine.sourceName)]: \(audioMinutes, format: .fixed(precision: 1)) min of audio in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        segments = EchoFilter.removeEcho(from: segments).sorted { $0.start < $1.start }
        return Transcript(source: engine.sourceName, languageHint: hint, segments: segments)
    }

    enum TranscriberError: Error, LocalizedError {
        case noAudio
        var errorDescription: String? { "The recording has no audio files." }
    }
}
