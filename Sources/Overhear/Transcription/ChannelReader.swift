import AVFoundation
import Foundation

/// Reads one channel of an audio file as 16 kHz mono Float32, in pieces, so a
/// two-hour meeting never has to sit in memory at once.
final class ChannelReader {
    static let sampleRate = 16000
    /// Energy frame length: 20 ms at 16 kHz. Must match `Chunker.Config.frameSeconds`.
    static let frameLength = 320

    private let file: AVAudioFile
    private let channel: Int
    let frameCount: Int64

    init(url: URL, channel: Int) throws {
        file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard Int(format.sampleRate) == Self.sampleRate else {
            throw ReaderError.unsupportedRate(format.sampleRate, url.lastPathComponent)
        }
        guard channel < Int(format.channelCount) else {
            throw ReaderError.missingChannel(channel, url.lastPathComponent)
        }
        self.channel = channel
        frameCount = file.length
    }

    var duration: Double { Double(frameCount) / Double(Self.sampleRate) }

    /// RMS per 20 ms frame over the whole channel, read sequentially in 10 s blocks.
    func energies() throws -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(Int(frameCount) / Self.frameLength + 1)
        file.framePosition = 0
        var carry: [Float] = []
        while file.framePosition < frameCount {
            let block = try read(count: Self.sampleRate * 10)
            if block.isEmpty { break }
            carry += block
            var start = 0
            while start + Self.frameLength <= carry.count {
                var sum: Float = 0
                for i in start..<(start + Self.frameLength) { sum += carry[i] * carry[i] }
                out.append((sum / Float(Self.frameLength)).squareRoot())
                start += Self.frameLength
            }
            carry.removeFirst(start)
        }
        return out
    }

    /// Samples between two times in seconds.
    func samples(_ range: ClosedRange<Double>) throws -> [Float] {
        let start = max(0, Int64(range.lowerBound * Double(Self.sampleRate)))
        let end = min(frameCount, Int64(range.upperBound * Double(Self.sampleRate)))
        guard end > start else { return [] }
        file.framePosition = start
        return try read(count: Int(end - start))
    }

    private func read(count: Int) throws -> [Float] {
        let remaining = Int(frameCount - file.framePosition)
        let n = min(count, remaining)
        guard n > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))
        else { return [] }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(n))
        guard let data = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength)))
    }

    enum ReaderError: Error, LocalizedError {
        case unsupportedRate(Double, String)
        case missingChannel(Int, String)

        var errorDescription: String? {
            switch self {
            case .unsupportedRate(let rate, let file): return "\(file) is \(Int(rate)) Hz; Overhear reads 16 kHz audio."
            case .missingChannel(let channel, let file): return "\(file) has no channel \(channel)."
            }
        }
    }
}
