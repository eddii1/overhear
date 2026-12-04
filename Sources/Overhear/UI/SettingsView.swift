import AppKit
import SwiftUI

// Settings is a standard macOS toolbar-tab window (built in AppDelegate.showSettings):
// General for everyday choices, Transcription for names and the model, Automation
// for the power-user hooks. Each tab is short enough for a 13-inch screen.

struct GeneralSettings: View {
    @ObservedObject var settings: Settings
    var shortcutRegistered: Bool
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Recording") {
                Toggle(isOn: $settings.detectMeetings) {
                    Text("Ask to record when a call starts")
                    Text("When Zoom, Teams, a browser or another app starts using the microphone.")
                }
                Toggle("Stop recording when the call ends", isOn: $settings.autoStop)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in settings.launchAtLogin = value }
                LabeledContent {
                    Text("⌃⌥⌘R")
                } label: {
                    Text("Keyboard shortcut")
                    if shortcutRegistered {
                        Text("Starts or stops recording from any app.")
                    } else {
                        Text("In use by another app.").foregroundStyle(.orange)
                    }
                }
            }
            Section("Files") {
                LabeledContent("Meetings folder") {
                    Button("Show in Finder") { NSWorkspace.shared.open(MeetingFiles.defaultRoot) }
                }
                Toggle(isOn: $settings.exportEnabled) {
                    Text("Save a copy of each transcript")
                    Text("As Markdown, in the export folder.")
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        Text((settings.exportFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(settings.exportFolder)
                        Button("Choose…") { chooseFolder() }
                    }
                } label: {
                    Text("Export folder")
                    Text("Export in the library also saves here.")
                }
            }
        }
        .settingsTab()
        .onAppear { launchAtLogin = settings.launchAtLogin }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: settings.exportFolder)
        if panel.runModal() == .OK, let url = panel.url {
            settings.exportFolder = url.path
        }
    }
}

struct TranscriptionSettings: View {
    @ObservedObject var settings: Settings

    var body: some View {
        Form {
            Section {
                TextField("You", text: $settings.myName)
                TextField("Everyone on the call", text: $settings.othersName)
            } header: {
                Text("Speaker labels")
            } footer: {
                Text("How each side is named in transcripts.").settingsFooter()
            }
            Section {
                Picker(selection: $settings.engineID) {
                    Text("Parakeet TDT v3").tag(EngineChoice.parakeetID)
                    Text(Self.appleSpeechAvailable ? "Apple Speech" : "Apple Speech (macOS 26)")
                        .tag(EngineChoice.appleID)
                        .disabled(!Self.appleSpeechAvailable)
                    Text("Custom command").tag(EngineChoice.commandID)
                } label: {
                    Text("Speech model")
                    Text(engineSubtitle)
                }
                TextField("Languages", text: $settings.languageHint, prompt: Text("Automatic"))
                    .help("Leave empty to detect each part, or enter codes such as en or en,it.")
                if settings.engineID == EngineChoice.commandID {
                    CommandField(
                        title: "Command",
                        text: $settings.engineCommand,
                        example: "whisper-cli -m ~/models/ggml-large-v3-turbo.bin -l {language} -nt -np -f {input}",
                        help: "{input} is a 16 kHz WAV file. {language} is the first language code, or auto.",
                        warning: { text in
                            !text.isEmpty && !text.contains("{input}") ? "Add {input} where the audio file goes." : nil
                        })
                }
            } header: {
                Text("Model")
            } footer: {
                Text("Applies to new recordings. To redo an old one, use Transcribe Again in the library.").settingsFooter()
            }
        }
        .settingsTab()
    }

    private var engineSubtitle: String {
        switch settings.engineID {
        case EngineChoice.appleID:
            "Built into macOS, nothing to download. Uses one language: \(appleLanguage)."
        case EngineChoice.commandID:
            "Runs your command on each stretch of speech. What it prints becomes the text."
        default:
            ModelLocator.isInstalled
                ? "Recommended. 25 European languages, detected automatically. Installed."
                : "Recommended. 25 European languages, detected automatically. Downloads 640 MB before the first transcript."
        }
    }

    private var appleLanguage: String {
        let code = SpeechEngines.firstLanguage(settings.languageHint) ?? AppleSpeechEngine.defaultLanguage
        let name = Locale.current.localizedString(forIdentifier: code) ?? code
        return SpeechEngines.firstLanguage(settings.languageHint) == nil ? "\(name), your system language" : name
    }

    static var appleSpeechAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
}

struct AutomationSettings: View {
    @ObservedObject var settings: Settings

    var body: some View {
        Form {
            Section {
                CommandField(
                    title: "Run this command",
                    text: $settings.afterTranscriptCommand,
                    example: "claude -p 'Summarize with decisions and action items' < \"$OVERHEAR_TRANSCRIPT\" > summary.md",
                    help: "Variables: OVERHEAR_TRANSCRIPT, OVERHEAR_TRANSCRIPT_JSON, OVERHEAR_TITLE, OVERHEAR_APP, "
                        + "OVERHEAR_MEETING_ID, OVERHEAR_STARTED_AT, OVERHEAR_DURATION_SECONDS, OVERHEAR_MEETING_DIR, "
                        + "OVERHEAR_EXPORTED_TO",
                    warning: { _ in nil })
            } header: {
                Text("After each transcript")
            } footer: {
                Text("Runs in the meeting folder. Output goes to hook.log.").settingsFooter()
            }
            Section {
                LabeledContent {
                    CopyButton(text: Self.claudeCodeCommand)
                } label: {
                    Text("Claude Code")
                    Text("Paste into Terminal.")
                }
                LabeledContent {
                    CopyButton(text: Self.mcpConfig)
                } label: {
                    Text("Claude Desktop, Cursor")
                    Text("Paste into the app's MCP config.")
                }
            } header: {
                Text("AI tools")
            } footer: {
                Text("Lets AI tools search and read your meetings. Everything stays on this Mac.").settingsFooter()
            }
        }
        .settingsTab()
    }

    static var binaryPath: String { Bundle.main.executablePath ?? "/Applications/Overhear.app/Contents/MacOS/Overhear" }
    static var claudeCodeCommand: String { "claude mcp add --scope user overhear -- \(Shell.quote(binaryPath)) --mcp" }
    static var mcpConfig: String {
        """
        {
          "mcpServers": {
            "overhear": {
              "command": "\(binaryPath)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }
}

// MARK: - Building blocks

private extension View {
    func settingsTab() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: 500)
            .fixedSize(horizontal: false, vertical: true)
    }

    func settingsFooter() -> some View {
        font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A shell command field: label above, full width, left-aligned, with an example
/// underneath that can be selected and copied, and an optional live warning.
private struct CommandField: View {
    var title: String
    @Binding var text: String
    var example: String
    var help: String
    var warning: (String) -> String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            TextField(title, text: $text, prompt: Text("None"), axis: .vertical)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .lineLimit(2...5)
                .font(.system(size: 11.5, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .help(help)
            if let message = warning(text) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            (Text("Example: ") + Text(example).font(.system(size: 10.5, design: .monospaced)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Copy" that confirms with "Copied" for a moment, without changing width.
private struct CopyButton: View {
    var text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .frame(minWidth: 70)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
