import AppKit
import DeskTodoCore

/// Type scale for the card. Every font is derived from a single user-adjustable
/// scale (`FontScale`, 75%–200%) so changing it updates the live UI without a
/// restart. Chinese glyphs come from the system font (PingFang SC); the
/// oversized day numeral uses New York for an editorial masthead feel.
enum Typography {
    static let didChangeNotification = Notification.Name("DeskTodoTypographyDidChange")

    /// Current multiplier; 1.0 = 100%.
    private(set) static var scale: CGFloat = CGFloat(FontScale.defaultValue)

    static var scalePercent: Int { Int((scale * 100).rounded()) }

    /// Applies a new scale (clamped and snapped to 5% steps).
    @discardableResult
    static func applyScale(_ raw: CGFloat) -> CGFloat {
        let next = CGFloat(FontScale.clamped(Double(raw)))
        guard next != scale else { return scale }
        scale = next
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
        return scale
    }

    /// Point size scaled from a base 100% size.
    static func size(_ base: CGFloat) -> CGFloat {
        max(1, base * scale)
    }

    /// Font-relative metric for spacing, icons and control chrome. Grows
    /// more gently than the text itself so large type still fits compact
    /// cards; text area heights are always measured from the real font.
    static func spacing(_ base: CGFloat) -> CGFloat {
        (base * (0.65 + 0.35 * scale)).rounded()
    }

    // MARK: - System fonts

    static func system(_ baseSize: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size(baseSize), weight: weight)
    }

    static func monospacedDigit(_ baseSize: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size(baseSize), weight: weight)
    }

    private static func serif(size baseSize: CGFloat, weight: NSFont.Weight) -> NSFont {
        let pointSize = size(baseSize)
        let base = NSFont.systemFont(ofSize: pointSize, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif),
              let font = NSFont(descriptor: descriptor, size: pointSize) else {
            return base
        }
        return font
    }

    /// Measured line height for a font (ascender to descender plus leading).
    static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    static func lineHeight(baseSize: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        lineHeight(system(baseSize, weight: weight))
    }

    // MARK: - Card fonts (computed from the live scale)

    static var dayNumber: NSFont { serif(size: 60, weight: .semibold) }
    static var weekday: NSFont { system(17, weight: .semibold) }
    static var month: NSFont { system(11.5, weight: .medium) }
    static var status: NSFont { system(11.5, weight: .semibold) }
    static var input: NSFont { system(14.5, weight: .medium) }
    static var row: NSFont { system(14.5, weight: .medium) }
    static var rowDone: NSFont { system(14.5, weight: .regular) }
    static var section: NSFont { system(11.5, weight: .semibold) }
    static var meta: NSFont { system(11.5, weight: .medium) }
    static var pill: NSFont { system(11.5, weight: .medium) }
    static var emptyTitle: NSFont { system(16, weight: .semibold) }
    static var emptyBody: NSFont { system(12.5, weight: .regular) }
    static var banner: NSFont { system(13.5, weight: .medium) }

    // Weekly plan additions
    static var tab: NSFont { system(12.5, weight: .semibold) }
    static var weekRange: NSFont { system(12, weight: .semibold) }
    static var weekRangeCompact: NSFont { system(11, weight: .semibold) }
    static var dayStripWeekday: NSFont { system(10.5, weight: .medium) }
    static var dayStripNumber: NSFont { system(13.5, weight: .semibold) }
    static var sheetTitle: NSFont { system(16, weight: .semibold) }
    static var sheetLabel: NSFont { system(12, weight: .medium) }
    static var sheetHint: NSFont { system(11, weight: .regular) }
    static var statistic: NSFont { system(13, weight: .semibold) }
    static var statisticSmall: NSFont { system(10.5, weight: .medium) }
    static var rowMeta: NSFont { system(11.5, weight: .medium) }
    static var dayHeader: NSFont { system(12.5, weight: .semibold) }
    static var sectionLabel: NSFont { system(11, weight: .semibold) }
    static var emptySmall: NSFont { system(12, weight: .regular) }

    // Timer, execution records and sheets
    static var timerTitle: NSFont { system(11.5, weight: .semibold) }
    static var timerStatus: NSFont { monospacedDigit(10.5, weight: .medium) }
    static var detailTitle: NSFont { system(12.5, weight: .medium) }
    static var detailRow: NSFont { system(12.5, weight: .medium) }
    static var detailHeading: NSFont { system(12.5, weight: .semibold) }
    static var detailSummary: NSFont { system(11.5, weight: .regular) }
    static var editorField: NSFont { system(13, weight: .regular) }
    static var editorPopup: NSFont { system(13, weight: .regular) }
    static var editorCheckbox: NSFont { system(12.5, weight: .regular) }
    static var reviewText: NSFont { system(13, weight: .regular) }
    static var templateTitle: NSFont { system(13, weight: .medium) }
    static var errorBanner: NSFont { system(11, weight: .medium) }
    static var weekdayToggle: NSFont { system(12, weight: .medium) }

    // Time statistics page
    static var statsRange: NSFont { system(13, weight: .semibold) }
    static var statsDonutTotal: NSFont { system(17, weight: .semibold) }
    static var statsDonutCaption: NSFont { system(10.5, weight: .medium) }
    static var statsLegendName: NSFont { system(13, weight: .medium) }
    static var statsLegendMeta: NSFont { system(11.5, weight: .regular) }
    static var statsDetailTitle: NSFont { system(13, weight: .semibold) }
    static var statsDetailMeta: NSFont { system(11.5, weight: .regular) }
    static var statsEmptyTitle: NSFont { system(15, weight: .semibold) }
    static var statsEmptyBody: NSFont { system(12, weight: .regular) }
}
