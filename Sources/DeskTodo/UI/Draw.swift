import AppKit

/// Small drawing helpers shared by the custom views.
enum Draw {
    static func textSize(_ string: String, font: NSFont, kern: CGFloat = 0) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .kern: kern]
        let size = (string as NSString).size(withAttributes: attributes)
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    static func text(
        _ string: String,
        at point: NSPoint,
        font: NSFont,
        color: NSColor,
        kern: CGFloat = 0
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: kern
        ]
        (string as NSString).draw(at: point, withAttributes: attributes)
    }

    static func centeredText(
        _ string: String,
        centerX: CGFloat,
        top: CGFloat,
        font: NSFont,
        color: NSColor,
        kern: CGFloat = 0
    ) {
        let size = textSize(string, font: font, kern: kern)
        text(
            string,
            at: NSPoint(x: (centerX - size.width / 2).rounded(), y: top),
            font: font,
            color: color,
            kern: kern
        )
    }

    static func wrappedTextSize(
        _ string: String,
        font: NSFont,
        width: CGFloat,
        lineSpacing: CGFloat = 0
    ) -> CGSize {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        let rect = (string as NSString).boundingRect(
            with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    static func titleAttributes(isDone: Bool) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Typography.spacing(3)
        style.lineBreakMode = .byWordWrapping
        let font = isDone ? Typography.rowDone : Typography.row
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isDone ? Palette.inkTertiary : Palette.ink,
            .paragraphStyle: style
        ]
        if isDone {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = Palette.inkTertiary
        }
        return attributes
    }

    static func titleHeight(_ title: String, isDone: Bool, width: CGFloat) -> CGFloat {
        let rect = (title as NSString).boundingRect(
            with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: titleAttributes(isDone: isDone)
        )
        return ceil(rect.height)
    }

    static func symbolImage(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        accessibility: String? = nil
    ) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibility) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return base.withSymbolConfiguration(config)
    }

    static func symbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .semibold,
        color: NSColor,
        in rect: NSRect,
        accessibility: String? = nil
    ) {
        guard let image = symbolImage(
            name,
            pointSize: pointSize,
            weight: weight,
            color: color,
            accessibility: accessibility
        ) else {
            return
        }
        let size = image.size
        let target = NSRect(
            x: (rect.midX - size.width / 2).rounded(),
            y: (rect.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
        image.draw(
            in: target,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }

    static func fillRoundedRect(_ rect: NSRect, radius: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    static func strokeRoundedRect(_ rect: NSRect, radius: CGFloat, color: NSColor, lineWidth: CGFloat) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = lineWidth
        path.stroke()
    }
}
