import AppKit

/// Borderless application window that can become key and main. It behaves
/// like a normal macOS app window: regular window level, participates in
/// Dock / ⌘Tab / Mission Control and stays where the user leaves it.
/// Pinning optionally keeps it above other windows.
final class TodoPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(frame: NSRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isMovable = true
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        animationBehavior = .documentWindow
        collectionBehavior = [.managed, .fullScreenAuxiliary]
        level = .normal
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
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

    /// Normal window level by default; always-on-top when pinned.
    static func level(pinned: Bool) -> NSWindow.Level {
        pinned ? .floating : .normal
    }

    func applyLevel(pinned: Bool) {
        level = Self.level(pinned: pinned)
    }
}
