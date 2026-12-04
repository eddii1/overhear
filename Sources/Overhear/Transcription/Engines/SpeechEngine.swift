import AVFoundation
import Foundation

/// Which speech-to-text engine transcribes new meetings. Stored in Settings and
/// copied into each transcription job, so changing it affects the next job only.
enum EngineChoice: Hashable, Sendable {
    /// NVIDIA Parakeet TDT 0.6B v3 on CoreML. Built in, 25 European languages.
    case parakeet
    /// Apple's on-device SpeechTranscriber (macOS 26 and later). No download.
    case apple
    /// Any command that reads a WAV file and prints the text: whisper.cpp, mlx-whisper, ...
    case command(String)

    static let parakeetID = "parakeet"
    static let appleID = "apple"
    static let commandID = "command"

    init(id: String, command: String) {
        switch id {
        case Self.appleID: self = .apple
        case Self.commandID: self = .command(command)
        default: self = .parakeet
        }
    }

    var id: String {
        switch self {
        case .parakeet: Self.parakeetID
        case .apple: Self.appleID
        case .command: Self.commandID
        }
    }
}

/// What an engine returns for one chunk of audio. Word times are seconds from
/// the start of the chunk; engines that cannot time words return none.
struct EngineOutput {
    var text: String
    var words: [Word]
}

/// A speech-to-text engine. Called from the transcriber's serial queue only, so
/// implementations may block and keep state without locking.
protocol SpeechEngine: AnyObject {
    /// Stored in `Transcript.source`, for example "parakeet-tdt-v3" or "command:whisper-cli".
    var sourceName: String { get }
    /// Installs or loads whatever the engine needs. `status` shows progress in the menu.
    func prepare(status: @escaping (String?) -> Void) throws
    /// Transcribes 16 kHz mono samples (at most about 30 s).
    func transcribe(_ samples: [Float], language: String?) throws -> EngineOutput
}

enum SpeechEngines {
    static func make(_ choice: EngineChoice) throws -> SpeechEngine {
        switch choice {
        case .parakeet:
            return ParakeetEngine()
        case .apple:
            guard #available(macOS 26, *) else { throw EngineError.appleSpeechNeedsMacOS26 }
            return AppleSpeechEngine()
        case .command(let command):
            return try CommandEngine(command: command)
        }
    }

    /// The name shown in transcript headers for a `Transcript.source`.
    static func displayName(source: String) -> String {
        if source.hasPrefix("parakeet") { return "Parakeet TDT v3" }
        if source == AppleSpeechEngine.source { return "Apple Speech" }
        if source.hasPrefix(CommandEngine.sourcePrefix) { return String(source.dropFirst(CommandEngine.sourcePrefix.count)) }
        return source
    }

    /// Writes samples to a 16 kHz mono 16-bit WAV, for engines that read files.
    static func writeWAV(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(ChannelReader.sampleRate),
                                   channels: 1, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: ChannelReader.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw EngineError.audio("could not allocate \(samples.count) samples")
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }

    /// First code of a hint such as "en,it", or nil for automatic.
    static func firstLanguage(_ hint: String?) -> String? {
        hint?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum EngineError: LocalizedError {
    case appleSpeechNeedsMacOS26
    case appleSpeechUnavailable(String)
    case emptyCommand
    case missingInputPlaceholder
    case commandFailed(status: Int32, message: String)
    case commandTimedOut(seconds: Int)
    case audio(String)

    var errorDescription: String? {
        switch self {
        case .appleSpeechNeedsMacOS26:
            "Apple Speech needs macOS 26 or later. Choose another model in Settings."
        case .appleSpeechUnavailable(let why):
            "Apple Speech is not available: \(why)"
        case .emptyCommand:
            "No transcription command is set. Add one in Settings > Model."
        case .missingInputPlaceholder:
            "The transcription command must contain {input}, the path of the audio file."
        case .commandFailed(let status, let message):
            "The transcription command failed (exit \(status)): \(message)"
        case .commandTimedOut(let seconds):
            "The transcription command did not finish within \(seconds) s."
        case .audio(let message):
            "Audio error: \(message)"
        }
    }
}
