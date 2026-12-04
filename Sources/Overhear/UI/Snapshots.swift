import AppKit
import SwiftUI

/// Renders every view to PNG offscreen, light and dark, for checking the UI
/// without screen recording: `Overhear --snapshot DIR`.
@MainActor
enum Snapshots {
    static func render(to dir: URL) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let controller = AppController()
        let teams = MicUser(bundleID: "com.microsoft.teams2", name: "Microsoft Teams")
        let selection = controller.store.meetings.first(where: { $0.status == .done })?.id

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            controller.stopPreview()
            controller.simulateCall(teams)
            save(DetectionPopup(controller: controller), dark: dark, to: dir.appendingPathComponent("popup-\(suffix).png"))
            controller.dismissDetection()

            controller.previewRecording(startedAt: Date().addingTimeInterval(-754), app: teams)
            save(RecordingPill(controller: controller), dark: dark, to: dir.appendingPathComponent("pill-\(suffix).png"))
            controller.previewRecording(
                startedAt: Date().addingTimeInterval(-3723), app: teams,
                warning: "Call audio is silent. Check System Settings > Privacy & Security > Screen & System Audio Recording.")
            save(RecordingPill(controller: controller), dark: dark, to: dir.appendingPathComponent("pill-warning-\(suffix).png"))

            save(GeneralSettings(settings: controller.settings, shortcutRegistered: true), dark: dark,
                 to: dir.appendingPathComponent("settings-general-\(suffix).png"))
            save(TranscriptionSettings(settings: controller.settings), dark: dark,
                 to: dir.appendingPathComponent("settings-transcription-\(suffix).png"))
            save(AutomationSettings(settings: controller.settings), dark: dark,
                 to: dir.appendingPathComponent("settings-automation-\(suffix).png"))
            save(LibraryView(controller: controller, store: controller.store, selection: .constant(selection)),
                 dark: dark, size: NSSize(width: 1040, height: 680), to: dir.appendingPathComponent("library-\(suffix).png"),
                 settle: 1.5)
        }
        // The split view's sidebar material does not render offscreen; render its rows on a plain list.
        let recent = Array(controller.store.meetings.prefix(8))
        for dark in [false, true] {
            let rows = List {
                Section(LibraryView.dayTitle(recent.first?.startedAt ?? Date())) {
                    ForEach(recent) { MeetingRow(meeting: $0, progress: $0.status == .transcribing ? 0.42 : nil) }
                }
            }
            .listStyle(.sidebar)
            .frame(width: 290, height: 520)
            save(rows, dark: dark, to: dir.appendingPathComponent("sidebar-\(dark ? "dark" : "light").png"))
        }
        print("Snapshots in \(dir.path)")
    }

    private static func save<V: View>(_ view: V, dark: Bool, size: NSSize? = nil, to url: URL, settle: TimeInterval = 0.3) {
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size ?? NSSize(width: 600, height: 400)),
            styleMask: size == nil ? [.borderless] : [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        if size == nil { window.setContentSize(hosting.fittingSize) }
        window.backgroundColor = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        // Render the whole layer tree: cacheDisplay skips layer-backed tables (List, Form).
        guard let root = window.contentView?.superview ?? window.contentView, let layer = root.layer else { return }
        let scale = window.backingScaleFactor
        let width = Int(root.bounds.width * scale), height = Int(root.bounds.height * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        context.setFillColor(window.backgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        guard let image = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
