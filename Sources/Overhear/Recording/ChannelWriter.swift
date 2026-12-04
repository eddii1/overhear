import AVFoundation
import CoreAudio
import Foundation
import SpeechKit

/// Writes one captured channel to a 16 kHz mono 16-bit CAF file, keeping it on
/// the meeting's timeline.
///
/// Mic and system audio come from two independent clocks, and either can pause:
/// the system tap delivers nothing while the Mac plays nothing, and the mic
/// engine restarts when the input device changes. Every chunk carries the host
/// time of its first frame, so the writer places it where it belongs: gaps are
/// filled with silence and a writer that runs ahead is pulled back. Sample N of
/// both files is then the same instant, which is what lets the transcript
/// interleave both sides correctly.
final class ChannelWriter {
    static let sampleRate = 16000

    private let file: AVAudioFile
    private let format: AVAudioFormat
    private let startHostTime: UInt64
    private let queue: DispatchQueue
    private var framesWritten: Int64 = 0
    private var failed: Error?

    /// Gaps smaller than this are clock jitter, not missing audio: 100 ms.
    static let gapTolerance: Int64 = 1600
    /// Running ahead of the timeline by more than this drops samples to resync: 250 ms.
    static let aheadTolerance: Int64 = 4000

    init(url: URL, startHostTime: UInt64, label: String) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        format = file.processingFormat
        self.startHostTime = startHostTime
        queue = DispatchQueue(label: "overhear.writer.\(label)", qos: .userInitiated)
    }

    /// Called from the capture thread; the write itself happens on the writer's queue.
    func append(_ chunk: CapturedAudioChunk) {
        queue.async { [self] in
            guard failed == nil, !chunk.samples.isEmpty else { return }
            var samples = chunk.samples[...]
            if let hostTime = chunk.hostTime {
                let plan = Self.placement(
                    expectedFrame: Self.frame(of: hostTime, since: startHostTime), framesWritten: framesWritten)
                if plan.silence > 0 { write(zeros: plan.silence) }
                if plan.drop > 0 { samples = samples.dropFirst(min(plan.drop, samples.count)) }
            }
            write(samples)
        }
    }

    /// Flushes pending writes, pads with silence up to `endHostTime` so every channel
    /// of a meeting ends at the same instant, and returns the first write error, if any.
    func finish(endHostTime: UInt64? = nil) -> Error? {
        queue.sync {
            if let endHostTime, failed == nil {
                let missing = Self.frame(of: endHostTime, since: startHostTime) - framesWritten
                if missing > 0 { write(zeros: Int(missing)) }
            }
            return failed
        }
    }

    var seconds: Double { queue.sync { Double(framesWritten) / Double(Self.sampleRate) } }

    // MARK: - Timeline math (pure, unit-tested)

    /// Where a chunk whose first frame belongs at `expectedFrame` goes, given what is
    /// already written: silence to insert before it, or leading samples to drop.
    static func placement(expectedFrame: Int64, framesWritten: Int64) -> (silence: Int, drop: Int) {
        let gap = expectedFrame - framesWritten
        if gap > gapTolerance { return (Int(gap), 0) }
        if gap < -aheadTolerance { return (0, Int(-gap)) }
        return (0, 0)
    }

    static func frame(of hostTime: UInt64, since start: UInt64) -> Int64 {
        let deltaNanos: Double = hostTime >= start
            ? Double(AudioConvertHostTimeToNanos(hostTime - start))
            : -Double(AudioConvertHostTimeToNanos(start - hostTime))
        return Int64((deltaNanos / 1e9 * Double(sampleRate)).rounded())
    }

    // MARK: - Writing

    private func write(zeros count: Int) {
        // Write silence in 1 s blocks so a long gap never allocates a huge buffer.
        var remaining = count
        while remaining > 0 {
            let n = min(remaining, Self.sampleRate)
            write(ArraySlice(repeating: 0, count: n))
            remaining -= n
        }
    }

    private func write(_ samples: ArraySlice<Float>) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        do {
            try file.write(from: buffer)
            framesWritten += Int64(samples.count)
        } catch {
            failed = error
        }
    }
}
