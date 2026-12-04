// Vendored from soniqo/speech-swift (Apache-2.0), Sources/AudioCommon/Protocols.swift,
// at commit 55de65a2d9a33800dd9d4f7e3297e3d20dd9b9fe. Only the two types Overhear uses.
import Foundation

/// A timestamped chunk produced by a live audio capture source.
///
/// `hostTime` is the host-clock time of the first input frame before
/// resampling. Consumers use the shared host clock to align independently
/// captured streams (microphone and system audio) on one timeline.
public struct CapturedAudioChunk: Sendable, Equatable {
    /// Mono Float32 PCM at `sampleRate`.
    public let samples: [Float]
    /// Delivered sample rate after capture-side resampling.
    public let sampleRate: Int
    /// Mach host-clock time for the first captured input frame, when valid.
    public let hostTime: UInt64?

    public init(samples: [Float], sampleRate: Int, hostTime: UInt64?) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.hostTime = hostTime
    }
}

/// Per-word confidence and emission timing from a transcription.
public struct WordConfidence: Sendable {
    public let word: String
    /// Confidence score (0.0-1.0) derived from mean token log-probability.
    public let confidence: Float
    /// Seconds from the start of the audio to the encoder frame that emitted
    /// the word's first token (emission-aligned, can precede the true onset).
    public let startTime: Double?
    /// Seconds from the start of the audio to the end of the frame that
    /// emitted the word's last token.
    public let endTime: Double?

    public init(word: String, confidence: Float, startTime: Double? = nil, endTime: Double? = nil) {
        self.word = word
        self.confidence = confidence
        self.startTime = startTime
        self.endTime = endTime
    }
}
