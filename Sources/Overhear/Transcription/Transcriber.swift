import Foundation
import SpeechKit
import os

/// Runs the local speech model on finished recordings, one at a time, in the
/// background. The model (about 1 GB in memory) is loaded for the first job and
/// released when the queue empties, so it costs nothing between meetings.
final class Transcriber: @unchecked Sendable {
    struct Job: Sendable {
        var id: String
        var folder: URL
        var audio: [AudioSource]
        var languageHint: String?
    }

    enum Event: Sendable {
        case started(id: String)
        case progress(id: String, fraction: Double)
        case finished(id: String, transcript: Transcript)
        case failed(id: String, message: String)
        case status(String?)
    }

    static let sourceName = "parakeet-tdt-v3"
    private static let log = Logger(subsystem: "overhear", category: "Transcriber")

    private let queue = DispatchQueue(label: "overhear.transcriber", qos: .utility)
    private var model: ParakeetASRModel?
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
                model = nil
                Self.log.info("Queue empty, speech model released")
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

    private func loadedModel() throws -> ParakeetASRModel {
        if let model { return model }
        let dir = try ModelLocator.ensureInstalled { [onEvent] message in onEvent(.status(message)) }
        onEvent(.status("Loading the speech model"))
        let started = Date()
        let model = try ParakeetASRModel.load(from: dir)
        Self.log.info("Speech model loaded in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        self.model = model
        onEvent(.status(nil))
        return model
    }

    private func transcribe(_ job: Job) throws -> Transcript {
        let model = try loadedModel()
        let hint = job.languageHint?.trimmingCharacters(in: .whitespaces)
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
                let text = try autoreleasepool {
                    try model.transcribeAudio(samples, sampleRate: ChannelReader.sampleRate, language: hint?.isEmpty == false ? hint : nil)
                }
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.rangeOfCharacter(from: .alphanumerics) != nil {
                    let words = (model.lastWordConfidences ?? []).map { w in
                        Word(text: w.word,
                             start: chunk.lowerBound + (w.startTime ?? 0),
                             end: chunk.lowerBound + (w.endTime ?? w.startTime ?? 0))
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
        Self.log.info("\(job.id): \(audioMinutes, format: .fixed(precision: 1)) min of audio in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        segments = EchoFilter.removeEcho(from: segments).sorted { $0.start < $1.start }
        return Transcript(source: Self.sourceName, languageHint: hint, segments: segments)
    }

    enum TranscriberError: Error, LocalizedError {
        case noAudio
        var errorDescription: String? { "The recording has no audio files." }
    }
}
