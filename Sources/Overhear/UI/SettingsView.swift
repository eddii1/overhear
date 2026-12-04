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
            Section("Storage") {
                LabeledContent("Meetings") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(MeetingFiles.defaultRoot)
                    }
                }
                LabeledContent("Speech model") {
                    Text(ModelLocator.isInstalled ? "Parakeet TDT v3, on this Mac" : "Installed on first transcription")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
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
