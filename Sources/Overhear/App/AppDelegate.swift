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
        controller.showSettings = { [weak self] in self?.showSettings() }
        controller.showLibrary = { [weak self] id in self?.showLibrary(select: id) }
        NSApp.mainMenu = Self.mainMenu(settingsTarget: self)
        controller.onRecordingChanged = { [weak self] in self?.updatePill() }
        controller.onDetectedCallChanged = { [weak self] in self?.updatePopup() }
        hotKey = HotKey { [weak self] in
            DispatchQueue.main.async { self?.controller.toggleRecording() }
        }
        controller.launch()
        // A menu bar app is easy to miss: the first launch opens the library once,
        // so a new user sees what Overhear is and where Settings live.
        if !UserDefaults.standard.bool(forKey: "firstLaunchDone") {
            UserDefaults.standard.set(true, forKey: "firstLaunchDone")
            showLibrary(select: nil)
        }
    }

    /// The menus shown while an Overhear window is open: app (About, Settings, Hide,
    /// Quit), Edit (so copy and paste work in text fields) and Window.
    private static func mainMenu(settingsTarget: AnyObject) -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        _ = submenu("Overhear", [
            item("About Overhear", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettingsAction(_:)), ",", target: settingsTarget),
            .separator(),
            item("Hide Overhear", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Overhear", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        let window = submenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window
        return main
    }

    @objc func showSettingsAction(_ sender: Any?) { showSettings() }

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
            let tabs = SettingsTabs()
            let settings = controller.settings
            tabs.addTab("General", "gearshape",
                        GeneralSettings(settings: settings, shortcutRegistered: hotKey?.isRegistered ?? false))
            tabs.addTab("Transcription", "waveform", TranscriptionSettings(settings: settings))
            tabs.addTab("Automation", "bolt", AutomationSettings(settings: settings))
            tabs.selectedTabViewItemIndex = min(max(UserDefaults.standard.integer(forKey: "settingsTab"), 0), 2)
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable]
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        showWindow(settingsWindow)
        DispatchQueue.main.async { [weak self] in self?.settingsWindow?.makeFirstResponder(nil) }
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

/// The Settings window's toolbar tabs. Remembers the last tab, resizes to each
/// tab's height with the top edge fixed, and opens tabs with nothing focused.
final class SettingsTabs: NSTabViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
    }

    func addTab<V: View>(_ label: String, _ symbol: String, _ view: V) {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        host.title = label  // the window title follows the selected tab
        let item = NSTabViewItem(viewController: host)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        addTabViewItem(item)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        UserDefaults.standard.set(selectedTabViewItemIndex, forKey: "settingsTab")
        guard let window = view.window, let size = tabViewItem?.viewController?.preferredContentSize,
              size.height > 0 else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let target = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - size.height,
                                                            width: size.width, height: size.height))
        if abs(target.height - window.frame.height) > 1 || abs(target.width - window.frame.width) > 1 {
            window.setFrame(target, display: true, animate: window.isVisible)
        }
        DispatchQueue.main.async { window.makeFirstResponder(nil) }
    }
}
