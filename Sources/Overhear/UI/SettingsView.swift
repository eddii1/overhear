import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Recording") {
                Toggle("Offer to record when a call app uses the microphone", isOn: $settings.detectMeetings)
                Toggle("Stop when the call app releases the microphone", isOn: $settings.autoStop)
                Toggle("Open Overhear at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in settings.launchAtLogin = value }
                LabeledContent("Start or stop recording") {
                    Text("⌃⌥⌘R").foregroundStyle(.secondary)
                }
            }
            Section("Transcript") {
                TextField("Your name", text: $settings.myName)
                TextField("Everyone else", text: $settings.othersName)
                TextField("Languages", text: $settings.languageHint, prompt: Text("Automatic"))
                Text("Leave empty to detect the language of each part, or list codes such as en or en,it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Model") {
                Picker("Transcribe with", selection: $settings.engineID) {
                    Text("Parakeet TDT v3 (built in)").tag(EngineChoice.parakeetID)
                    Text("Apple Speech (macOS 26)").tag(EngineChoice.appleID)
                        .disabled(!Self.appleSpeechAvailable)
                    Text("Custom command").tag(EngineChoice.commandID)
                }
                switch settings.engineID {
                case EngineChoice.appleID:
                    Text("Apple's on-device model, nothing to download. It needs one language: \(appleLanguageNote).")
                        .font(.caption).foregroundStyle(.secondary)
                case EngineChoice.commandID:
                    CommandField(title: "Command", text: $settings.engineCommand,
                                 example: "whisper-cli -m ~/models/ggml-large-v3-turbo.bin -l {language} -nt -np -f {input}")
                    Text("Runs for each stretch of speech. {input} is a 16 kHz WAV file, {language} the first language code or auto. Whatever it prints is the text.")
                        .font(.caption).foregroundStyle(.secondary)
                default:
                    Text("NVIDIA's 0.6B model on the Neural Engine. 25 European languages, detected automatically. 640 MB, downloaded once.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Export") {
                Toggle("Copy each transcript to a folder", isOn: $settings.exportEnabled)
                HStack {
                    Text(settings.exportFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                }
                .disabled(!settings.exportEnabled)
            }
            Section("Automation") {
                CommandField(title: "After each transcript, run", text: $settings.afterTranscriptCommand,
                             example: "claude -p 'Summarize with decisions and action items' < \"$OVERHEAR_TRANSCRIPT\" > summary.md")
                Text("Runs in the meeting's folder. $OVERHEAR_TRANSCRIPT, $OVERHEAR_TITLE, $OVERHEAR_MEETING_ID and more are set. Output goes to hook.log.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Claude and other AI tools") {
                    Menu("Connect…") {
                        Button("Copy Claude Code command") { copy(Self.claudeCodeCommand) }
                        Button("Copy MCP config (Claude Desktop, Cursor)") { copy(Self.mcpConfig) }
                    }
                    .fixedSize()
                }
            }
            Section("Storage") {
                LabeledContent("Meetings") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(MeetingFiles.defaultRoot)
                    }
                }
                LabeledContent("Parakeet model") {
                    Text(ModelLocator.isInstalled ? "On this Mac" : "Downloaded on first transcription")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { launchAtLogin = settings.launchAtLogin }
    }

    private var appleLanguageNote: String {
        if let first = SpeechEngines.firstLanguage(settings.languageHint) {
            return "\(Locale.current.localizedString(forIdentifier: first) ?? first), the first in Languages"
        }
        let code = AppleSpeechEngine.defaultLanguage
        return "\(Locale.current.localizedString(forIdentifier: code) ?? code), your system language. Set Languages to change it"
    }

    static var appleSpeechAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    static var binaryPath: String { Bundle.main.executablePath ?? "/Applications/Overhear.app/Contents/MacOS/Overhear" }
    static var claudeCodeCommand: String { "claude mcp add --scope user overhear -- \(Shell.quote(binaryPath)) --mcp" }
    static var mcpConfig: String {
        """
        "overhear": {
          "command": "\(binaryPath)",
          "args": ["--mcp"]
        }
        """
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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

/// A label above a full-width, left-aligned monospaced field for shell commands.
private struct CommandField: View {
    var title: String
    @Binding var text: String
    var example: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            TextField(title, text: $text, prompt: Text(example), axis: .vertical)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .lineLimit(2...5)
                .font(.system(size: 11.5, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
        }
    }
}
