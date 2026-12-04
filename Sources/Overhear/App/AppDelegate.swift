import AppKit
import Combine
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private let controller = AppController()
    private var statusItem: StatusItemController?
    private var hotKey: HotKey?
    private var pill: FloatingPanel<RecordingPill>?
    private var popup: FloatingPanel<DetectionPopup>?
    private var popupTimeout: Timer?
    private var libraryWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private let librarySelection = LibrarySelection()

    /// Opening Overhear.app again (Finder, Spotlight, Raycast) while it runs opens the library.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLibrary(select: nil)
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        statusItem = StatusItemController(controller: controller)
        statusItem?.openSettings = { [weak self] in self?.showSettings() }
        controller.showLibrary = { [weak self] id in self?.showLibrary(select: id) }
        controller.onRecordingChanged = { [weak self] in self?.updatePill() }
        controller.onDetectedCallChanged = { [weak self] in self?.updatePopup() }
        hotKey = HotKey { [weak self] in
            DispatchQueue.main.async { self?.controller.toggleRecording() }
        }
        controller.launch()
    }

    /// overhear://start, overhear://stop, overhear://toggle, overhear://library,
    /// overhear://simulate-call?bundle=com.microsoft.teams2 (shows the detection popup).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "overhear" {
            switch url.host {
            case "start": Task { await controller.startRecording(app: nil) }
            case "stop": controller.stopRecording()
            case "toggle": controller.toggleRecording()
            case "library":
                // overhear://library?id=<meeting id> opens that meeting, so notes can link to it.
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "id" }?.value
                showLibrary(select: id)
            case "settings": showSettings()
            case "simulate-call":
                let bundle = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "bundle" }?.value ?? "com.microsoft.teams2"
                controller.simulateCall(MicUser(bundleID: bundle, name: MeetingApps.name(for: bundle) ?? bundle))
            default: break
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.recording != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A meeting is being recorded"
        alert.informativeText = "Quitting stops the recording. It will be transcribed next time Overhear opens."
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        controller.stopRecording()
        return .terminateNow
    }

    // MARK: - Floating panels

    private func updatePill() {
        if controller.recording != nil {
            if pill == nil {
                pill = FloatingPanel(rootView: RecordingPill(controller: controller), autosaveName: "RecordingPill")
            }
            pill?.placeTopCenterIfNew()
            pill?.orderFrontRegardless()
        } else {
            pill?.orderOut(nil)
            pill = nil
        }
    }

    private func updatePopup() {
        popupTimeout?.invalidate()
        if controller.detectedCall != nil {
            if popup == nil {
                popup = FloatingPanel(rootView: DetectionPopup(controller: controller))
            }
            popup?.setContentSize(popup?.contentView?.fittingSize ?? .zero)
            popup?.placeTopRight()
            popup?.orderFrontRegardless()
            NSSound(named: "Tink")?.play()
            popupTimeout = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller.dismissDetection() }
            }
        } else {
            popup?.orderOut(nil)
            popup = nil
        }
    }

    // MARK: - Windows

    private func showLibrary(select id: String?) {
        if let id { librarySelection.id = id }
        if libraryWindow == nil {
            let root = LibraryRoot(controller: controller, selection: librarySelection)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "Overhear"
            window.contentViewController = NSHostingController(rootView: root)
            window.setFrameAutosaveName("Library")
            if window.frame.width < 820 { window.setContentSize(NSSize(width: 1040, height: 680)) }
            window.center()
            window.isReleasedWhenClosed = false
            window.delegate = self
            libraryWindow = window
        }
        if librarySelection.id == nil { librarySelection.id = controller.store.meetings.first?.id }
        showWindow(libraryWindow)
        // AppKit gives the first text field focus when the window becomes key, which
        // selects the meeting title as if it were being renamed. Start with nothing focused.
        DispatchQueue.main.async { [weak self] in self?.libraryWindow?.makeFirstResponder(nil) }
    }

    private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Overhear Settings"
            window.contentViewController = NSHostingController(rootView: SettingsView(settings: controller.settings))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        showWindow(settingsWindow)
    }

    /// A menu bar app has no Dock icon; it becomes a regular app while a window is
    /// open so the window can take focus and show up in Cmd-Tab.
    private func showWindow(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            let anyVisible = [self.libraryWindow, self.settingsWindow].contains { $0?.isVisible == true }
            if !anyVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }

    // MARK: - Notifications

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.content.userInfo["meetingID"] as? String
        await MainActor.run { self.showLibrary(select: id) }
    }
}

/// Lets the menu and notifications choose which meeting the library shows.
@MainActor
final class LibrarySelection: ObservableObject {
    @Published var id: String?
}

private struct LibraryRoot: View {
    @ObservedObject var controller: AppController
    @ObservedObject var selection: LibrarySelection

    var body: some View {
        LibraryView(controller: controller, store: controller.store, selection: $selection.id)
    }
}
