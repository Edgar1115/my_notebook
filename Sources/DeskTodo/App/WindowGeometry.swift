import AppKit
import DeskTodoCore

/// Screen-aware window geometry wrapper around `DisplayWindowLayout`.
/// There is no fixed maximum card size: the limit is the current display's
/// visible area, and the minimum adapts to the global font scale.
enum WindowGeometry {
    static let defaultSize = DisplayWindowLayout.defaultSize
    static let edgeMargin = DisplayWindowLayout.edgeMargin

    /// Minimum size at 100% font scale; use `minimumSize(fontScale:)` for
    /// dynamic limits at other scales.
    static let minSize = DisplayWindowLayout.minimumSize(fontScale: 1.0)

    static func minimumSize(fontScale: CGFloat = Typography.scale) -> CGSize {
        DisplayWindowLayout.minimumSize(fontScale: Double(fontScale))
    }

    static func maximumSize(for screen: NSScreen?) -> CGSize {
        guard let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else {
            return CGSize(width: 1280, height: 800)
        }
        return DisplayWindowLayout.maximumSize(visibleFrame: visible)
    }

    /// Restores a saved frame onto the best matching screen, or places the card
    /// near the top-right of the main screen on first launch.
    static func initialFrame(
        saved: FrameState?,
        screens: [NSScreen],
        mainScreen: NSScreen?,
        fontScale: CGFloat = Typography.scale
    ) -> NSRect {
        let visibleFrames = screens.map(\.visibleFrame)
        let rect = DisplayWindowLayout.initialFrame(
            saved: saved?.rect,
            visibleFrames: visibleFrames,
            mainVisibleFrame: mainScreen?.visibleFrame,
            fontScale: Double(fontScale)
        )
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    /// Default position: top-right corner of the given screen's visible frame.
    static func defaultFrame(
        on screen: NSScreen,
        fontScale: CGFloat = Typography.scale
    ) -> NSRect {
        let rect = DisplayWindowLayout.defaultFrame(
            in: screen.visibleFrame,
            fontScale: Double(fontScale)
        )
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    /// Re-clamps an existing frame onto the current display arrangement
    /// (monitor change, resolution change or font scale change).
    static func refittedFrame(
        _ frame: NSRect,
        screens: [NSScreen] = NSScreen.screens,
        mainScreen: NSScreen? = NSScreen.main,
        fontScale: CGFloat = Typography.scale
    ) -> NSRect {
        let rect = DisplayWindowLayout.refittedFrame(
            frame,
            visibleFrames: screens.map(\.visibleFrame),
            mainVisibleFrame: mainScreen?.visibleFrame,
            fontScale: Double(fontScale)
        )
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    /// One bottom-right grip drag step against the current display.
    /// `delta` is a size delta (positive height grows the window).
    static func resizedFrame(
        from startFrame: NSRect,
        delta: CGSize,
        screen: NSScreen?,
        fontScale: CGFloat = Typography.scale
    ) -> NSRect {
        let rect = DisplayWindowLayout.resizedFrame(
            from: startFrame,
            delta: delta,
            visibleFrame: usableVisibleFrame(on: screen),
            fontScale: Double(fontScale)
        )
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    /// One live bottom-right grip drag step against the current display.
    /// `pointerDelta` is raw pointer movement in AppKit screen coordinates
    /// (y grows upward), so dragging downward enlarges the window.
    static func resizedFrame(
        from startFrame: NSRect,
        pointerDelta: CGSize,
        screen: NSScreen?,
        fontScale: CGFloat = Typography.scale
    ) -> NSRect {
        let rect = DisplayWindowLayout.resizedFrame(
            from: startFrame,
            pointerDelta: pointerDelta,
            visibleFrame: usableVisibleFrame(on: screen),
            fontScale: Double(fontScale)
        )
        return NSRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    private static func usableVisibleFrame(on screen: NSScreen?) -> NSRect {
        screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }
}
