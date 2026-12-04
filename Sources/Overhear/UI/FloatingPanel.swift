import AppKit
import SwiftUI

/// A small always-on-top panel that never steals focus from the call app and
/// follows you across Spaces and full-screen calls.
final class FloatingPanel<Content: View>: NSPanel {
    init(rootView: Content, autosaveName: String? = nil) {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        // Overhear is never the active app during a call; tooltips must still show.
        allowsToolTipsWhenApplicationIsInactive = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]
        contentView = hosting
        setContentSize(hosting.fittingSize)
        if let autosaveName { setFrameAutosaveName(autosaveName) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Places the panel at the top-right of the screen with the menu bar,
    /// just under the menu bar, like a system notification.
    func placeTopRight(margin: CGFloat = 12) {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = frame.size
        setFrameOrigin(NSPoint(x: visible.maxX - size.width - margin, y: visible.maxY - size.height - margin))
    }

    /// Places the panel centered under the menu bar, unless the user moved it before.
    func placeTopCenterIfNew(margin: CGFloat = 8) {
        guard let screen = NSScreen.main else { return }
        if let name = frameAutosaveName as String?, !name.isEmpty,
           UserDefaults.standard.string(forKey: "NSWindow Frame \(name)") != nil {
            // Keep the saved position, but bring it back if it is off every screen.
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { return }
        }
        let visible = screen.visibleFrame
        let size = frame.size
        setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - margin))
    }
}
