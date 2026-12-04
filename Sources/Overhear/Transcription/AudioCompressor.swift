import AVFoundation
import Foundation

/// Shrinks a finished recording: 16 kHz mono PCM (115 MB per hour) to AAC
/// at 32 kbit/s (about 14 MB per hour), still plenty for listening back and
/// for re-transcribing.
enum AudioCompressor {
    static let bitRate = 32000

    /// Writes `source` (CAF) as `target` (M4A). The source is left in place.
    static func compress(_ source: URL, to target: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: bitRate,
        ]
        try? FileManager.default.removeItem(at: target)
        let output = try AVAudioFile(
            forWriting: target, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        let block: AVAudioFrameCount = 16000 * 10
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { return }
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: block)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }
}
