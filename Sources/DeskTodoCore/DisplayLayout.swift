import CoreGraphics
import Foundation

/// User-selectable global font scale. Values are stored as a multiplier
/// (1.0 = 100%), bounded to 75%–200% and snapped to 5% steps.
public enum FontScale {
    public static let minimum: Double = 0.75
    public static let maximum: Double = 2.0
    public static let step: Double = 0.05
    public static let defaultValue: Double = 1.0
    public static let minimumPercent = 75
    public static let maximumPercent = 200
    public static let stepPercent = 5

    public static func clamped(_ value: Double) -> Double {
        let finite = value.isFinite ? value : defaultValue
        let bounded = min(maximum, max(minimum, finite))
        let stepped = (bounded / step).rounded() * step
        return min(maximum, max(minimum, (stepped * 100).rounded() / 100))
    }

    public static func normalized(_ value: Double?) -> Double {
        clamped(value ?? defaultValue)
    }

    public static func percent(for scale: Double) -> Int {
        Int((clamped(scale) * 100).rounded())
    }

    public static func scale(fromPercent percent: Double) -> Double {
        clamped(percent / 100)
    }

    public static func increased(_ scale: Double) -> Double {
        clamped(clamped(scale) + step)
    }

    public static func decreased(_ scale: Double) -> Double {
        clamped(clamped(scale) - step)
    }
}

/// Pure window-layout math shared by the app and unit tests. Screen frames
/// are AppKit visible frames (origin bottom-left, height positive).
public enum DisplayWindowLayout {
    public static let defaultSize = CGSize(width: 376, height: 620)
    public static let baseMinimumSize = CGSize(width: 320, height: 380)
    public static let edgeMargin: CGFloat = 8
    public static let defaultPositionMargin: CGFloat = 28

    /// Minimum usable card size adapts to the current font scale so larger
    /// text never forces overlapping controls; at 100% it is the original
    /// 320×380.
    public static func minimumSize(fontScale: Double) -> CGSize {
        let scale = CGFloat(FontScale.clamped(fontScale))
        let width = max(280, ceil(300 * scale + 20))
        let height = max(340, ceil(340 * scale + 40))
        return CGSize(width: width, height: height)
    }

    /// Largest card size allowed on a display: the display's visible area
    /// minus a small breathing margin. No fixed 560×900 cap.
    public static func maximumSize(visibleFrame: CGRect) -> CGSize {
        CGSize(
            width: max(1, visibleFrame.width - edgeMargin * 2),
            height: max(1, visibleFrame.height - edgeMargin * 2)
        )
    }

    public static func effectiveMinimumSize(fontScale: Double, visibleFrame: CGRect) -> CGSize {
        let desired = minimumSize(fontScale: fontScale)
        let maximum = maximumSize(visibleFrame: visibleFrame)
        return CGSize(
            width: min(desired.width, maximum.width),
            height: min(desired.height, maximum.height)
        )
    }

    public static func clamped(_ rect: CGRect, to visibleFrame: CGRect, fontScale: Double) -> CGRect {
        let maximum = maximumSize(visibleFrame: visibleFrame)
        let minimum = effectiveMinimumSize(fontScale: fontScale, visibleFrame: visibleFrame)
        let width = min(max(rect.width, minimum.width), maximum.width)
        let height = min(max(rect.height, minimum.height), maximum.height)
        let minX = visibleFrame.minX + edgeMargin
        let minY = visibleFrame.minY + edgeMargin
        let maxX = max(minX, visibleFrame.maxX - edgeMargin - width)
        let maxY = max(minY, visibleFrame.maxY - edgeMargin - height)
        let x = min(max(rect.origin.x, minX), maxX)
        let y = min(max(rect.origin.y, minY), maxY)
        return CGRect(
            x: x.rounded(),
            y: y.rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
    }

    /// Index of the display with the largest visible overlap with `rect`.
    public static func bestScreenIndex(for rect: CGRect, visibleFrames: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (index, visible) in visibleFrames.enumerated() {
            let intersection = rect.intersection(visible)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area >= 64 * 64 && (best == nil || area > best!.area) {
                best = (index, area)
            }
        }
        return best?.index
    }

    public static func defaultFrame(in visibleFrame: CGRect, fontScale: Double) -> CGRect {
        let maximum = maximumSize(visibleFrame: visibleFrame)
        let minimum = effectiveMinimumSize(fontScale: fontScale, visibleFrame: visibleFrame)
        let width = min(max(defaultSize.width, minimum.width), maximum.width)
        let height = min(max(defaultSize.height, minimum.height), maximum.height)
        let x = max(
            visibleFrame.minX + edgeMargin,
            visibleFrame.maxX - width - defaultPositionMargin
        )
        let y = max(
            visibleFrame.minY + edgeMargin,
            visibleFrame.maxY - height - defaultPositionMargin
        )
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    public static func initialFrame(
        saved: CGRect?,
        visibleFrames: [CGRect],
        mainVisibleFrame: CGRect?,
        fontScale: Double
    ) -> CGRect {
        let screens = visibleFrames.isEmpty ? [mainVisibleFrame].compactMap { $0 } : visibleFrames
        if let saved, let index = bestScreenIndex(for: saved, visibleFrames: screens) {
            return clamped(saved, to: screens[index], fontScale: fontScale)
        }
        if let fallback = mainVisibleFrame ?? screens.first {
            return defaultFrame(in: fallback, fontScale: fontScale)
        }
        return CGRect(origin: .zero, size: defaultSize)
    }

    /// Re-clamps an existing window frame after the display configuration
    /// changes (monitor unplugged, resolution changed, font scale changed).
    public static func refittedFrame(
        _ frame: CGRect,
        visibleFrames: [CGRect],
        mainVisibleFrame: CGRect?,
        fontScale: Double
    ) -> CGRect {
        guard !visibleFrames.isEmpty || mainVisibleFrame != nil else { return frame }
        let screens = visibleFrames.isEmpty ? [mainVisibleFrame].compactMap { $0 } : visibleFrames
        if let index = bestScreenIndex(for: frame, visibleFrames: screens) {
            return clamped(frame, to: screens[index], fontScale: fontScale)
        }
        let fallback = mainVisibleFrame ?? screens[0]
        var moved = frame
        moved.origin.x = fallback.midX - frame.width / 2
        moved.origin.y = fallback.midY - frame.height / 2
        return clamped(moved, to: fallback, fontScale: fontScale)
    }

    /// Bottom-right grip resize: width and height change independently and
    /// the top-left corner stays anchored. Maximum size follows the current
    /// display. `delta` is a size delta (positive width/height grow the
    /// window); use `resizedFrame(from:pointerDelta:...)` with raw pointer
    /// movement in y-up screen coordinates.
    public static func resizedFrame(
        from startFrame: CGRect,
        delta: CGSize,
        visibleFrame: CGRect,
        fontScale: Double
    ) -> CGRect {
        let effectiveMin = effectiveMinimumSize(fontScale: fontScale, visibleFrame: visibleFrame)
        let availableWidth = max(
            effectiveMin.width,
            visibleFrame.maxX - edgeMargin - startFrame.minX
        )
        let availableHeight = max(
            effectiveMin.height,
            startFrame.maxY - visibleFrame.minY - edgeMargin
        )
        let width = min(max(effectiveMin.width, startFrame.width + delta.width), availableWidth)
        let height = min(max(effectiveMin.height, startFrame.height + delta.height), availableHeight)
        return CGRect(
            x: startFrame.minX,
            y: startFrame.maxY - height,
            width: width.rounded(),
            height: height.rounded()
        )
    }

    /// Bottom-right grip resize driven by raw pointer movement in screen
    /// coordinates where y grows upward. Dragging the grip right widens the
    /// window, dragging it down (negative `pointerDelta.height`) makes the
    /// window taller so the bottom edge follows the pointer.
    public static func resizedFrame(
        from startFrame: CGRect,
        pointerDelta: CGSize,
        visibleFrame: CGRect,
        fontScale: Double
    ) -> CGRect {
        resizedFrame(
            from: startFrame,
            delta: CGSize(width: pointerDelta.width, height: -pointerDelta.height),
            visibleFrame: visibleFrame,
            fontScale: fontScale
        )
    }
}
