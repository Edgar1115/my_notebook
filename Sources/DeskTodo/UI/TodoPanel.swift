import AppKit
import CoreGraphics

/// Borderless, non-activating panel that can become key for text input.
/// Default (desktop) mode sits above the wallpaper and desktop icons but below
/// every normal window, on each Space — a desktop widget, not a topmost window.
/// Clicking the card lifts it above ordinary windows for as long as the user
/// stays with it (like a sticky note); pinned mode keeps it on top until the
/// user explicitly turns that off.
final class TodoPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Called on left/right mouse-down anywhere in the card, before AppKit
    /// dispatches the click to the subviews or starts a drag.
    var onMouseDown: (() -> Void)?

    init(frame: NSRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isMovable = true
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        level = .floating
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            onMouseDown?()
            if !NSApp.isActive {
                if #available(macOS 14.0, *) {
                    NSApp.activate()
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            if !isKeyWindow {
                makeKey()
            }
        }
        super.sendEvent(event)
    }

    /// Always-on-top when pinned; otherwise just above desktop icons and
    /// wallpaper, beneath all normal application windows.
    static func level(pinned: Bool) -> NSWindow.Level {
        if pinned { return .floating }
        let desktop = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        return NSWindow.Level(rawValue: desktop)
    }

    func applyLevel(pinned: Bool) {
        level = Self.level(pinned: pinned)
    }
}
