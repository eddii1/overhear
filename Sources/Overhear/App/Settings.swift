import Foundation
import ServiceManagement

/// User preferences, stored in UserDefaults (domain io.github.eddii1.overhear).
@MainActor
final class Settings: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Label for your side of the transcript.
    @Published var myName: String { didSet { defaults.set(myName, forKey: "myName") } }
    /// Label for everyone else on the call.
    @Published var othersName: String { didSet { defaults.set(othersName, forKey: "othersName") } }
    /// Show the "record this meeting?" popup when a call app takes the microphone.
    @Published var detectMeetings: Bool { didSet { defaults.set(detectMeetings, forKey: "detectMeetings") } }
    /// Stop recording when the call app releases the microphone.
    @Published var autoStop: Bool { didSet { defaults.set(autoStop, forKey: "autoStop") } }
    /// Copy each finished transcript into `exportFolder`.
    @Published var exportEnabled: Bool { didSet { defaults.set(exportEnabled, forKey: "exportEnabled") } }
    @Published var exportFolder: String { didSet { defaults.set(exportFolder, forKey: "exportFolder") } }
    /// Comma-separated ISO codes that restrict the model's languages ("en", "en,it").
    /// Empty lets the model detect the language of each chunk.
    @Published var languageHint: String { didSet { defaults.set(languageHint, forKey: "languageHint") } }
    /// "parakeet", "apple" or "command"; see `EngineChoice`.
    @Published var engineID: String { didSet { defaults.set(engineID, forKey: "engine") } }
    /// The command for the "command" engine, with {input} and optionally {language}.
    @Published var engineCommand: String { didSet { defaults.set(engineCommand, forKey: "engineCommand") } }
    /// Shell command run after each finished transcript. Empty: nothing runs.
    @Published var afterTranscriptCommand: String {
        didSet { defaults.set(afterTranscriptCommand, forKey: "afterTranscriptCommand") }
    }

    var engine: EngineChoice { EngineChoice(id: engineID, command: engineCommand) }

    // Neutral defaults: the full user name cannot tell first name from surname.
    nonisolated static let defaultMyName = "Me"
    nonisolated static let defaultOthersName = "Call"

    init() {
        defaults.register(defaults: [
            "myName": Self.defaultMyName,
            "othersName": Self.defaultOthersName,
            "detectMeetings": true,
            "autoStop": true,
            "exportEnabled": false,
            "exportFolder": NSHomeDirectory() + "/Documents",
            "languageHint": "",
            "engine": EngineChoice.parakeetID,
            "engineCommand": "",
            "afterTranscriptCommand": "",
        ])
        myName = defaults.string(forKey: "myName")!
        othersName = defaults.string(forKey: "othersName")!
        detectMeetings = defaults.bool(forKey: "detectMeetings")
        autoStop = defaults.bool(forKey: "autoStop")
        exportEnabled = defaults.bool(forKey: "exportEnabled")
        exportFolder = defaults.string(forKey: "exportFolder")!
        languageHint = defaults.string(forKey: "languageHint")!
        engineID = defaults.string(forKey: "engine")!
        engineCommand = defaults.string(forKey: "engineCommand")!
        afterTranscriptCommand = defaults.string(forKey: "afterTranscriptCommand")!
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Overhear: launch at login change failed: \(error)")
            }
        }
    }
}
