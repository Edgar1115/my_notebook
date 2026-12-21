import AppKit

/// Type scale for the card. Chinese glyphs come from the system font (PingFang
/// SC); the oversized day numeral uses New York for an editorial masthead feel.
enum Typography {
    static let dayNumber: NSFont = serif(size: 60, weight: .semibold)
    static let weekday = NSFont.systemFont(ofSize: 17, weight: .semibold)
    static let month = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let status = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    static let input = NSFont.systemFont(ofSize: 14.5, weight: .medium)
    static let row = NSFont.systemFont(ofSize: 14.5, weight: .medium)
    static let rowDone = NSFont.systemFont(ofSize: 14.5, weight: .regular)
    static let section = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    static let meta = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let pill = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let emptyTitle = NSFont.systemFont(ofSize: 16, weight: .semibold)
    static let emptyBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let banner = NSFont.systemFont(ofSize: 13.5, weight: .medium)

    // Weekly plan additions
    static let tab = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let weekRange = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let dayStripWeekday = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    static let dayStripNumber = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let sheetTitle = NSFont.systemFont(ofSize: 16, weight: .semibold)
    static let sheetLabel = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let sheetHint = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let statistic = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let statisticSmall = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    static let rowMeta = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let dayHeader = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let sectionLabel = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let emptySmall = NSFont.systemFont(ofSize: 12, weight: .regular)

    private static func serif(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif),
              let font = NSFont(descriptor: descriptor, size: size) else {
            return base
        }
        return font
    }
}
