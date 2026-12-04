import AVFoundation
import CoreAudio
import Foundation
import SpeechKit

/// Captures one meeting: your microphone into `mic.caf` and everything the Mac
/// plays (the other participants) into `system.caf`, both 16 kHz mono on one
/// shared timeline.
///
/// The microphone is required. System audio is best effort: if macOS refuses the
/// tap, recording continues microphone-only and `systemAudioProblem` says why.
final class Recorder {
    private let mic = MicrophoneCapture()
    private let tap = SystemAudioTap()
    private var micWriter: ChannelWriter?
    private var systemWriter: ChannelWriter?
    private(set) var systemAudioProblem: String?

    var micLevel: Float { mic.audioLevel }
    var systemLevel: Float { tap.audioLevel }

    /// True when the tap has run for 20 s and delivered only digital silence: the
    /// usual sign that the "System Audio Recording" permission is off.
    var systemAudioLooksBlocked: Bool {
        tap.framesCaptured > UInt64(ChannelWriter.sampleRate * 20) && tap.nonSilentFrames == 0
    }

    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(micURL: URL, systemURL: URL) throws {
        let start = AudioGetCurrentHostTime()
        let micWriter = try ChannelWriter(url: micURL, startHostTime: start, label: "mic")
        let systemWriter = try ChannelWriter(url: systemURL, startHostTime: start, label: "system")
        self.micWriter = micWriter
        self.systemWriter = systemWriter

        try mic.start(targetSampleRate: ChannelWriter.sampleRate) { micWriter.append($0) }
        do {
            try tap.startTimestamped(targetSampleRate: ChannelWriter.sampleRate) { systemWriter.append($0) }
            systemAudioProblem = nil
        } catch {
            systemAudioProblem = error.localizedDescription
        }
    }

    /// Stops capture and closes both files. Returns a write error if one happened.
    func stop() -> Error? {
        let end = AudioGetCurrentHostTime()
        mic.stop()
        tap.stop()
        let micError = micWriter?.finish(endHostTime: end)
        let systemError = systemWriter?.finish(endHostTime: end)
        let error = micError ?? systemError
        // Releasing the writers closes the AVAudioFiles and finalizes the CAF headers.
        micWriter = nil
        systemWriter = nil
        return error
    }
}
