import AppKit
import Combine
import Foundation
import UserNotifications

/// The app's single source of truth: what is recording, what is being
/// transcribed, and the actions every piece of UI calls.
///
///     detector --call started--> popup --Record--> startRecording
///     detector --call ended----> stopRecording (auto-stop)
///     stopRecording --> transcriber queue --> finish (files, compress, export, notify)
@MainActor
final class AppController: ObservableObject {
    struct ActiveRecording {
        var meetingID: String
        var startedAt: Date
        /// The call app this recording belongs to; drives auto-stop.
        var app: MicUser?
    }

    let settings = Settings()
    let store = MeetingStore()
    let detector = MeetingDetector()
    private var recorder: Recorder?
    private var transcriber: Transcriber!

    @Published private(set) var recording: ActiveRecording?
    @Published private(set) var transcribingID: String?
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var modelStatus: String?
    @Published private(set) var systemAudioWarning: String?
    /// The call app the detection popup is asking about.
    @Published private(set) var detectedCall: MicUser?

    /// Hooks for the window layer (set by AppDelegate).
    var showLibrary: ((String?) -> Void)?
    var showSettings: (() -> Void)?
    var onRecordingChanged: (() -> Void)?
    var onDetectedCallChanged: (() -> Void)?

    init() {
        transcriber = Transcriber { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        detector.onStart = { [weak self] user in self?.callStarted(user) }
        detector.onEnd = { [weak self] user in self?.callEnded(user) }
    }

    func launch() {
        detector.start()
        // Anything a crash interrupted, plus anything still waiting, goes back in the queue.
        _ = store.recoverInterrupted()
        for meeting in store.meetings where meeting.status == .queued {
            enqueue(meeting)
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        if recording != nil { stopRecording() } else { Task { await startRecording(app: nil) } }
    }

    func startRecording(app: MicUser?) async {
        guard recording == nil else { return }
        dismissDetection()
        guard await Recorder.requestMicrophoneAccess() else {
            showAlert("Overhear needs the microphone",
                      "Allow it in System Settings > Privacy & Security > Microphone, then try again.",
                      openURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            return
        }
        // If no app was given, attach the call app that holds the mic right now, if any.
        let app = app ?? detector.active.first
        do {
            let meeting = try store.createRecording(app: app?.name, bundleID: app?.bundleID)
            let recorder = Recorder()
            try recorder.start(
                micURL: store.files.url(meeting.id, "mic.caf"),
                systemURL: store.files.url(meeting.id, "system.caf"))
            self.recorder = recorder
            systemAudioWarning = recorder.systemAudioProblem.map { "Call audio is not being recorded: \($0)" }
            recording = ActiveRecording(meetingID: meeting.id, startedAt: meeting.startedAt, app: app)
            onRecordingChanged?()
        } catch {
            showAlert("Recording could not start", error.localizedDescription)
        }
    }

    func stopRecording() {
        guard let active = recording, let recorder else { return }
        let writeError = recorder.stop()
        self.recorder = nil
        recording = nil
        systemAudioWarning = nil
        store.update(active.meetingID) {
            $0.endedAt = Date()
            $0.status = .queued
            if let writeError { $0.error = "Some audio could not be saved: \(writeError.localizedDescription)" }
        }
        if let meeting = store.meeting(active.meetingID) { enqueue(meeting) }
        onRecordingChanged?()
    }

    var micLevel: Float { recorder?.micLevel ?? 0 }
    var systemLevel: Float { recorder?.systemLevel ?? 0 }

    /// Called every second by the recording UI.
    func checkSystemAudio() {
        guard let recorder, systemAudioWarning == nil, recorder.systemAudioLooksBlocked else { return }
        systemAudioWarning = "Call audio is silent. Allow Overhear in System Settings > Privacy & Security > Screen & System Audio Recording."
    }

    // MARK: - Detection

    private func callStarted(_ user: MicUser) {
        if var active = recording {
            if active.app == nil {
                // Recording started by hand before joining: now we know which call it is.
                active.app = user
                recording = active
                store.update(active.meetingID) {
                    if $0.app == nil {
                        $0.app = user.name
                        $0.appBundleID = user.bundleID
                        if $0.title == MeetingStore.defaultTitle(app: nil) {
                            $0.title = MeetingStore.defaultTitle(app: user.name)
                        }
                    }
                }
            }
            return
        }
        guard settings.detectMeetings else { return }
        detectedCall = user
        onDetectedCallChanged?()
    }

    private func callEnded(_ user: MicUser) {
        if detectedCall == user { dismissDetection() }
        if let active = recording, active.app == user, settings.autoStop {
            stopRecording()
        }
    }

    /// Puts the UI in the recording state without capturing audio (for `--snapshot`).
    func previewRecording(startedAt: Date, app: MicUser?, warning: String? = nil) {
        recording = ActiveRecording(meetingID: "preview", startedAt: startedAt, app: app)
        systemAudioWarning = warning
    }

    func stopPreview() {
        if recorder == nil { recording = nil }
        systemAudioWarning = nil
    }

    /// Shows the detection popup as if `user` had taken the microphone (for testing the UI).
    func simulateCall(_ user: MicUser) {
        guard recording == nil else { return }
        detectedCall = user
        onDetectedCallChanged?()
    }

    func dismissDetection() {
        guard detectedCall != nil else { return }
        detectedCall = nil
        onDetectedCallChanged?()
    }

    // MARK: - Transcription

    func enqueue(_ meeting: Meeting) {
        transcriber.enqueue(.init(
            id: meeting.id,
            folder: store.files.folder(meeting.id),
            audio: meeting.audio,
            languageHint: settings.languageHint,
            engine: settings.engine))
    }

    func retranscribe(_ id: String) {
        store.update(id) {
            $0.status = .queued
            $0.error = nil
        }
        if let meeting = store.meeting(id) { enqueue(meeting) }
    }

    var queueCount: Int { transcriber.pendingCount }

    private func handle(_ event: Transcriber.Event) {
        switch event {
        case .started(let id):
            transcribingID = id
            progress[id] = 0
            store.update(id) { $0.status = .transcribing }
        case .progress(let id, let fraction):
            progress[id] = fraction
        case .status(let message):
            modelStatus = message
        case .failed(let id, let message):
            transcribingID = nil
            progress[id] = nil
            store.update(id) {
                $0.status = .failed
                $0.error = message
            }
        case .finished(let id, let transcript):
            transcribingID = nil
            progress[id] = nil
            finish(id, transcript: transcript)
        }
    }

    /// Writes the transcript, compresses the audio, exports, and notifies.
    private func finish(_ id: String, transcript: Transcript) {
        guard let meeting = store.meeting(id) else { return }
        let files = store.files
        let myName = settings.myName, othersName = settings.othersName
        let exportFolder = settings.exportEnabled ? settings.exportFolder : nil
        let hook = settings.afterTranscriptCommand.trimmingCharacters(in: .whitespacesAndNewlines)

        Task.detached(priority: .utility) {
            var updated = meeting
            do {
                let markdown = TranscriptFormatter.markdown(
                    meeting: meeting, transcript: transcript, myName: myName, othersName: othersName)
                try files.saveTranscript(transcript, markdown: markdown, for: id)
                updated.audio = Self.compressAudio(meeting, files: files)
                updated.status = .done
                updated.error = nil
                updated.transcriptSource = transcript.source
                if let exportFolder {
                    updated.exportedTo = try Self.export(markdown, meeting: meeting, to: exportFolder)
                }
            } catch {
                updated.status = .failed
                updated.error = error.localizedDescription
            }
            let final = updated
            await MainActor.run {
                self.store.update(final)
                if final.status == .done { self.notifyDone(final) }
            }
            if final.status == .done, !hook.isEmpty {
                let outcome = AfterTranscriptHook.run(hook, meeting: final, files: files)
                if !outcome.succeeded {
                    await MainActor.run { self.notifyHookFailed(final, outcome.summary) }
                }
            }
        }
    }

    /// Converts each recorded CAF to M4A and deletes the CAF. Leaves a file as
    /// is if conversion fails, so audio is never lost.
    nonisolated private static func compressAudio(_ meeting: Meeting, files: MeetingFiles) -> [AudioSource] {
        meeting.audio.map { source in
            guard source.file.hasSuffix(".caf") else { return source }
            let caf = files.url(meeting.id, source.file)
            let m4aName = String(source.file.dropLast(4)) + ".m4a"
            do {
                try AudioCompressor.compress(caf, to: files.url(meeting.id, m4aName))
                try FileManager.default.removeItem(at: caf)
                return AudioSource(file: m4aName, channel: source.channel, role: source.role)
            } catch {
                NSLog("Overhear: keeping \(source.file), compression failed: \(error)")
                return source
            }
        }
    }

    /// "2026-12-04 0900 Microsoft Teams call.md". Titles that already start with a
    /// date (such as "2026-11-18 Team - Standup") are kept as they are.
    nonisolated static func exportFileName(_ meeting: Meeting) -> String {
        let cleaned = meeting.title
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespaces)
        if cleaned.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
            return cleaned + ".md"
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return "\(f.string(from: meeting.startedAt)) \(cleaned.isEmpty ? "Recording" : cleaned).md"
    }

    nonisolated private static func export(_ markdown: String, meeting: Meeting, to folder: String) throws -> String {
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(exportFileName(meeting))
        try markdown.write(to: target, atomically: true, encoding: .utf8)
        return target.path
    }

    /// Re-exports the current transcript (after a rename, or when export was off).
    func exportNow(_ id: String) {
        guard let meeting = store.meeting(id), let markdown = store.files.markdown(id) else { return }
        do {
            let path = try Self.export(markdown, meeting: meeting, to: settings.exportFolder)
            store.update(id) { $0.exportedTo = path }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } catch {
            showAlert("Export failed", error.localizedDescription)
        }
    }

    /// Renames, and rewrites the transcript header so the title stays in sync.
    func rename(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, var meeting = store.meeting(id), meeting.title != title else { return }
        meeting.title = title
        store.update(meeting)
        if let transcript = store.files.loadTranscript(id) {
            let markdown = TranscriptFormatter.markdown(
                meeting: meeting, transcript: transcript, myName: settings.myName, othersName: settings.othersName)
            try? markdown.write(to: store.files.url(id, "transcript.md"), atomically: true, encoding: .utf8)
        }
    }

    private func notifyDone(_ meeting: Meeting) {
        // Asked here, with the first transcript, rather than at launch: the reason is obvious now.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = "Transcript ready"
        content.body = meeting.title
        content.sound = .default
        content.userInfo = ["meetingID": meeting.id]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: meeting.id, content: content, trigger: nil))
    }

    private func notifyHookFailed(_ meeting: Meeting, _ summary: String) {
        let content = UNMutableNotificationContent()
        content.title = "After-transcript command failed"
        content.body = "\(meeting.title): \(summary). Details in hook.log."
        content.userInfo = ["meetingID": meeting.id]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: meeting.id + ".hook", content: content, trigger: nil))
    }

    // MARK: - Helpers

    func showAlert(_ title: String, _ message: String, openURL: String? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if openURL != nil {
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
        }
        let response = alert.runModal()
        if let openURL, response == .alertFirstButtonReturn, let url = URL(string: openURL) {
            NSWorkspace.shared.open(url)
        }
    }
}
