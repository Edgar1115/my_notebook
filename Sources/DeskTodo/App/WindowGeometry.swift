import AppKit

enum WindowGeometry {
    static let defaultSize = NSSize(width: 376, height: 620)
    static let minSize = NSSize(width: 320, height: 380)
    static let maxSize = NSSize(width: 560, height: 900)
    private static let margin: CGFloat = 28
    private static let edgeMargin: CGFloat = 8

    /// Restores a saved frame onto the best matching screen, or places the card
    /// near the top-right of the main screen on first launch.
    static func initialFrame(saved: FrameState?, screens: [NSScreen], mainScreen: NSScreen?) -> NSRect {
        let availableScreens = screens.isEmpty ? [mainScreen].compactMap { $0 } : screens
        if let saved, let target = bestScreen(for: saved.rect, screens: availableScreens) {
            return clamped(saved.rect, to: target)
        }
        let fallback = mainScreen ?? availableScreens.first
        guard let fallback else {
            return NSRect(origin: .zero, size: defaultSize)
        }
        return defaultFrame(on: fallback)
    }

    /// Default position: top-right corner of the given screen's visible frame.
    static func defaultFrame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let width = min(defaultSize.width, max(minSize.width, visible.width - edgeMargin * 2))
        let height = min(defaultSize.height, max(minSize.height, visible.height - edgeMargin * 2))
        let x = max(visible.minX + edgeMargin, visible.maxX - width - margin)
        let y = max(visible.minY + edgeMargin, visible.maxY - height - margin)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    private static func bestScreen(for rect: NSRect, screens: [NSScreen]) -> NSScreen? {
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in screens {
            let intersection = rect.intersection(screen.visibleFrame)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area >= 64 * 64 && (best == nil || area > best!.area) {
                best = (screen, area)
            }
        }
        return best?.screen
    }

    private static func clamped(_ rect: NSRect, to screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let maxWidth = max(minSize.width, min(maxSize.width, visible.width - edgeMargin * 2))
        let maxHeight = max(minSize.height, min(maxSize.height, visible.height - edgeMargin * 2))
        let width = min(max(minSize.width, rect.width), maxWidth)
        let height = min(max(minSize.height, rect.height), maxHeight)
        let maxX = max(visible.minX + edgeMargin, visible.maxX - width - edgeMargin)
        let maxY = max(visible.minY + edgeMargin, visible.maxY - height - edgeMargin)
        let x = min(max(rect.origin.x, visible.minX + edgeMargin), maxX)
        let y = min(max(rect.origin.y, visible.minY + edgeMargin), maxY)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }
}
