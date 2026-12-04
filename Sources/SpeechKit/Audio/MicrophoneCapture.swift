// Derived from soniqo/speech-swift (Apache-2.0), Sources/AudioCommon/AudioIO.swift,
// at commit 55de65a2d9a33800dd9d4f7e3297e3d20dd9b9fe.
// Overhear changes: capture only (no TTS player, no echo cancellation), and the
// engine restarts itself when the input device changes mid-recording.
#if os(macOS)
import AVFoundation
import Foundation
import os

/// Captures the default microphone as mono Float32 at a target rate, with the
/// host timestamp of each hardware buffer preserved.
public final class MicrophoneCapture {
    private static let log = Logger(subsystem: "overhear", category: "MicrophoneCapture")

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var targetSampleRate = 16000
    private var onChunk: ((CapturedAudioChunk) -> Void)?

    private var levelLock = os_unfair_lock()
    private var _audioLevel: Float = 0

    /// Number of times the engine was rebuilt after an input-device change.
    public private(set) var restarts = 0

    public init() {}

    deinit { stop() }

    /// RMS level (0.0-1.0) of the most recent buffer, for UI meters.
    public var audioLevel: Float {
        os_unfair_lock_lock(&levelLock)
        defer { os_unfair_lock_unlock(&levelLock) }
        return _audioLevel
    }

    /// Start capturing. `onChunk` runs on the audio thread: keep it fast.
    public func start(
        targetSampleRate: Int = 16000,
        onChunk: @escaping (CapturedAudioChunk) -> Void
    ) throws {
        stop()
        self.targetSampleRate = targetSampleRate
        self.onChunk = onChunk
        try startEngine()
    }

    public func stop() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = nil
        stopEngine()
        onChunk = nil
    }

    // MARK: - Engine

    private func startEngine() throws {
        guard let onChunk else { return }
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw MicrophoneCaptureError.noInputDevice
        }
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: 1, interleaved: false),
              let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(targetSampleRate), channels: 1, interleaved: false),
              let resampler = AVAudioConverter(from: monoFormat, to: targetFormat)
        else {
            throw MicrophoneCaptureError.formatUnavailable
        }
        let rate = targetSampleRate

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, when in
            guard let self, let src = buffer.floatChannelData else { return }
            let frameLen = Int(buffer.frameLength)
            guard frameLen > 0,
                  let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameCapacity)
            else { return }
            mono.frameLength = buffer.frameLength
            memcpy(mono.floatChannelData![0], src[0], frameLen * MemoryLayout<Float>.size)

            guard let samples = Self.resample(mono, with: resampler, to: targetFormat), !samples.isEmpty else {
                return
            }
            var sum: Float = 0
            for s in samples { sum += s * s }
            let rms = (sum / Float(samples.count)).squareRoot()
            os_unfair_lock_lock(&self.levelLock)
            self._audioLevel = rms
            os_unfair_lock_unlock(&self.levelLock)

            onChunk(CapturedAudioChunk(
                samples: samples, sampleRate: rate, hostTime: when.isHostTimeValid ? when.hostTime : nil))
        }

        try engine.start()
        self.engine = engine
        Self.log.info("Microphone started: \(hwFormat.sampleRate) Hz -> \(rate) Hz")

        // AVAudioEngine stops itself when the input device changes (headset
        // plugged in, AirPods connect). Rebuild it so the recording continues;
        // the writer pads the gap from host timestamps.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Self.log.notice("Input configuration changed, restarting microphone")
            self.stopEngine()
            if let observer = self.configObserver {
                NotificationCenter.default.removeObserver(observer)
                self.configObserver = nil
            }
            do {
                try self.startEngine()
                self.restarts += 1
            } catch {
                Self.log.error("Microphone restart failed: \(error.localizedDescription)")
            }
        }
    }

    private func stopEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        os_unfair_lock_lock(&levelLock)
        _audioLevel = 0
        os_unfair_lock_unlock(&levelLock)
    }

    /// Resample one callback while keeping the converter's fractional carry,
    /// so the mic clock does not drift against the system-audio clock.
    static func resample(
        _ input: AVAudioPCMBuffer, with converter: AVAudioConverter, to targetFormat: AVAudioFormat
    ) -> [Float]? {
        let ratio = targetFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up) + 16)
        guard capacity > 0, let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }
        var error: NSError?
        var consumed = false
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil else { return nil }
        let count = Int(output.frameLength)
        guard count > 0, let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: count))
    }
}

public enum MicrophoneCaptureError: Error, LocalizedError {
    case noInputDevice
    case formatUnavailable

    public var errorDescription: String? {
        switch self {
        case .noInputDevice: return "No microphone is available."
        case .formatUnavailable: return "Cannot create the microphone audio format."
        }
    }
}
#endif
