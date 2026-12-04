import AppKit
import Combine

/// The menu bar item: a waveform when idle, a red dot and the elapsed time while
/// recording. Its menu starts and stops recordings and lists recent meetings.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem = {
        // A named item keeps the spot you drag it to (Cmd-drag). On first launch it
        // starts at the right end of the app icons instead of the far left, where
        // menu bar managers such as Hidden Bar would hide it.
        let name = "Overhear"
        let key = "NSStatusItem Preferred Position \(name)"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(0, forKey: key) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = name
        return item
    }()
    private let controller: AppController
    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    var openSettings: (() -> Void)?

    init(controller: AppController) {
        self.controller = controller
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        refresh()
        controller.$recording.sink { [weak self] _ in
            DispatchQueue.main.async { self?.recordingChanged() }
        }.store(in: &cancellables)
        controller.$transcribingID.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }.store(in: &cancellables)
    }

    private func recordingChanged() {
        timer?.invalidate()
        timer = nil
        if controller.recording != nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    private func refresh() {
        guard let button = item.button else { return }
        if let recording = controller.recording {
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
                .withSymbolConfiguration(config)
            button.title = " " + Self.elapsed(since: recording.startedAt)
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        } else {
            // waveform.circle while a transcript is being made. Fall back to the plain
            // waveform so the item can never end up without an image.
            let symbol = controller.transcribingID != nil ? "waveform.circle" : "waveform"
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Overhear")
                ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "Overhear")
            image?.isTemplate = true
            button.image = image
            button.title = ""
        }
    }

    static func elapsed(since start: Date) -> String {
        let s = max(0, Int(Date().timeIntervalSince(start)))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let recording = controller.recording {
            let stop = NSMenuItem(
                title: "Stop Recording   \(Self.elapsed(since: recording.startedAt))",
                action: #selector(toggleRecording), keyEquivalent: "r")
            stop.keyEquivalentModifierMask = [.control, .option, .command]
            stop.target = self
            stop.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
            menu.addItem(stop)
            if let app = recording.app {
                menu.addItem(disabled("Recording \(app.name)"))
            }
        } else {
            let start = NSMenuItem(title: "Start Recording", action: #selector(toggleRecording), keyEquivalent: "r")
            start.keyEquivalentModifierMask = [.control, .option, .command]
            start.target = self
            start.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
            menu.addItem(start)
        }

        let open = NSMenuItem(title: "Open Overhear", action: #selector(openLibrary), keyEquivalent: "o")
        open.target = self
        open.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        menu.addItem(open)

        if let status = controller.modelStatus {
            menu.addItem(disabled(status + "…"))
        } else if controller.queueCount > 0 {
            let n = controller.queueCount
            let percent = controller.transcribingID.flatMap { controller.progress[$0] }.map { " (\(Int($0 * 100))%)" } ?? ""
            let row = NSMenuItem(title: "Transcribing \(n) meeting\(n == 1 ? "" : "s")\(percent)…",
                                 action: #selector(openMeeting(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = controller.transcribingID
            row.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: nil)
            menu.addItem(row)
        }

        menu.addItem(.separator())
        let recent = controller.store.meetings.filter { $0.status != .recording }.prefix(6)
        if !recent.isEmpty {
            menu.addItem(disabled("Recent"))
            for meeting in recent {
                let row = NSMenuItem(title: Self.menuTitle(meeting), action: #selector(openMeeting(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = meeting.id
                if meeting.status != .done {
                    row.image = NSImage(systemSymbolName: meeting.status == .failed ? "exclamationmark.triangle" : "clock",
                                        accessibilityDescription: nil)
                }
                menu.addItem(row)
            }
        }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit Overhear", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    static func menuTitle(_ meeting: Meeting) -> String {
        var parts = [Calendar.current.isDateInToday(meeting.startedAt)
            ? "Today " + Formatters.time.string(from: meeting.startedAt)
            : Formatters.shortDayTime.string(from: meeting.startedAt)]
        if let app = meeting.app { parts.append(app) }
        if let d = meeting.duration { parts.append(Formatters.minutes(d)) }
        // A title the user gave (or imported) says more than the app name.
        if meeting.title != MeetingStore.defaultTitle(app: meeting.app) {
            let title = meeting.title.count > 40 ? String(meeting.title.prefix(39)) + "…" : meeting.title
            return "\(parts[0]) · \(title)"
        }
        return parts.joined(separator: " · ")
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func toggleRecording() { controller.toggleRecording() }
    @objc private func openLibrary() { controller.showLibrary?(nil) }
    @objc private func showSettings() { openSettings?() }
    @objc private func openMeeting(_ sender: NSMenuItem) {
        controller.showLibrary?(sender.representedObject as? String)
    }
}
