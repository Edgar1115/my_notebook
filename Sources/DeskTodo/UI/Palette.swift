import AppKit
import DeskTodoCore

/// Fixed "drafting paper" palette: warm neutral paper, blue-black ink and a
/// single cobalt accent. The card deliberately keeps its own light identity
/// regardless of the system appearance so it reads as a physical desk slip.
enum Palette {
    static let paper = NSColor(srgbRed: 0.965, green: 0.957, blue: 0.933, alpha: 1)          // #F6F4EE
    static let paperShade = NSColor(srgbRed: 0.925, green: 0.914, blue: 0.886, alpha: 1)     // #ECE9E2
    static let ink = NSColor(srgbRed: 0.090, green: 0.122, blue: 0.192, alpha: 1)            // #171F31
    static let inkSecondary = NSColor(srgbRed: 0.373, green: 0.408, blue: 0.475, alpha: 1)   // #5F6879
    static let inkTertiary = NSColor(srgbRed: 0.573, green: 0.604, blue: 0.655, alpha: 1)    // #929AA7
    static let accent = NSColor(srgbRed: 0.122, green: 0.267, blue: 0.902, alpha: 1)         // #1F44E6
    static let accentSoft = NSColor(srgbRed: 0.902, green: 0.922, blue: 0.996, alpha: 1)     // #E6EBFE
    static let danger = NSColor(srgbRed: 0.824, green: 0.278, blue: 0.231, alpha: 1)         // #D2473B

    static let hairline = ink.withAlphaComponent(0.10)
    static let border = ink.withAlphaComponent(0.10)
    static let rowHover = ink.withAlphaComponent(0.048)
    static let checkIdle = ink.withAlphaComponent(0.30)
    static let track = ink.withAlphaComponent(0.085)
    /// Slightly brighter paper used for inset cards in the weekly view.
    static let surface = NSColor(srgbRed: 0.988, green: 0.984, blue: 0.972, alpha: 1) // #FCFBF8
    static let selectedDay = accent.withAlphaComponent(0.10)
}

extension NSColor {
    convenience init?(hex: String) {
        guard let normalized = ColorHex.normalize(hex) else { return nil }
        guard let value = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    var hexString: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        let r = Int((min(1, max(0, rgb.redComponent)) * 255).rounded())
        let g = Int((min(1, max(0, rgb.greenComponent)) * 255).rounded())
        let b = Int((min(1, max(0, rgb.blueComponent)) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
