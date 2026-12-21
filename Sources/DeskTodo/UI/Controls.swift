import AppKit

// MARK: - Check button

/// A 28pt hit target with a 20pt rounded-square box. The completion state is
/// drawn directly instead of using the stock macOS checkbox.
final class CheckButton: NSButton {
    var isChecked: Bool = false {
        didSet {
            guard oldValue != isChecked else { return }
            needsDisplay = true
            refreshAccessibility()
        }
    }

    var taskTitle: String = "" {
        didSet { refreshAccessibility() }
    }

    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.checkBox)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    private func refreshAccessibility() {
        setAccessibilityLabel(isChecked ? "标记为未完成：\(taskTitle)" : "标记为已完成：\(taskTitle)")
        setAccessibilityValue(NSNumber(value: isChecked ? 1 : 0))
    }

    override func draw(_ dirtyRect: NSRect) {
        let side: CGFloat = 20
        let box = NSRect(
            x: ((bounds.width - side) / 2).rounded(),
            y: ((bounds.height - side) / 2).rounded(),
            width: side,
            height: side
        )
        let path = NSBezierPath(roundedRect: box, xRadius: 6.5, yRadius: 6.5)

        if isChecked {
            let fill = isHighlighted
                ? (Palette.accent.blended(withFraction: 0.16, of: .black) ?? Palette.accent)
                : Palette.accent
            fill.setFill()
            path.fill()

            let check = NSBezierPath()
            check.move(to: NSPoint(x: box.minX + 5.1, y: box.minY + 10.3))
            check.line(to: NSPoint(x: box.minX + 8.5, y: box.minY + 13.8))
            check.line(to: NSPoint(x: box.minX + 14.9, y: box.minY + 6.7))
            check.lineWidth = 2.0
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor.white.setStroke()
            check.stroke()
        } else {
            if isHighlighted {
                Palette.ink.withAlphaComponent(0.10).setFill()
                path.fill()
            } else if isHovered {
                Palette.accent.withAlphaComponent(0.08).setFill()
                path.fill()
            }
            (isHovered ? Palette.accent : Palette.checkIdle).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}

// MARK: - Icon button

/// Borderless SF Symbol button with hover/pressed wash. Used for pin, hide and
/// per-row delete controls.
final class IconButton: NSButton {
    var symbolName: String {
        didSet { needsDisplay = true }
    }
    var symbolSize: CGFloat
    var symbolWeight: NSFont.Weight
    var normalTint: NSColor {
        didSet { needsDisplay = true }
    }
    var hoverTint: NSColor
    var hoverBackground: NSColor?
    var pressedBackground: NSColor?
    private var a11yLabel: String
    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    init(
        symbol: String,
        symbolSize: CGFloat,
        symbolWeight: NSFont.Weight = .semibold,
        normalTint: NSColor,
        hoverTint: NSColor,
        hoverBackground: NSColor? = nil,
        pressedBackground: NSColor? = nil,
        label: String
    ) {
        self.symbolName = symbol
        self.symbolSize = symbolSize
        self.symbolWeight = symbolWeight
        self.normalTint = normalTint
        self.hoverTint = hoverTint
        self.hoverBackground = hoverBackground
        self.pressedBackground = pressedBackground
        self.a11yLabel = label
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setLabel(_ label: String) {
        a11yLabel = label
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let background: NSColor?
        if isHighlighted {
            background = pressedBackground ?? hoverBackground
        } else if isHovered {
            background = hoverBackground
        } else {
            background = nil
        }
        if let background {
            Draw.fillRoundedRect(bounds, radius: 9, color: background)
        }
        let tint = (isHovered || isHighlighted) ? hoverTint : normalTint
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        Draw.symbol(
            symbolName,
            pointSize: symbolSize,
            weight: symbolWeight,
            color: tint.withAlphaComponent(alpha),
            in: bounds,
            accessibility: a11yLabel
        )
    }
}

// MARK: - Pill button

/// Compact text button with a rounded hover wash. Used for "清除已完成" and
/// the weekly plan actions. Set `isProminent` for the filled accent style.
final class PillButton: NSButton {
    var titleText: String = "" {
        didSet {
            setAccessibilityLabel(titleText)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var isProminent: Bool = false {
        didSet {
            needsDisplay = true
            invalidateIntrinsicContentSize()
        }
    }

    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.button)
    }

    convenience init(title: String, prominent: Bool = false) {
        self.init(frame: .zero)
        titleText = title
        isProminent = prominent
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let width = Draw.textSize(titleText, font: Typography.pill).width
        return NSSize(width: width + (isProminent ? 24 : 20), height: 26)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = Draw.textSize(titleText, font: Typography.pill)
        let origin = NSPoint(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded()
        )
        if isProminent {
            let base = Palette.accent
            let fill: NSColor
            if isHighlighted {
                fill = base.blended(withFraction: 0.18, of: .black) ?? base
            } else if isHovered {
                fill = base.blended(withFraction: 0.08, of: .black) ?? base
            } else {
                fill = base
            }
            Draw.fillRoundedRect(bounds, radius: 8, color: fill)
            Draw.text(titleText, at: origin, font: Typography.pill, color: .white)
            return
        }
        if isHovered || isHighlighted {
            let alpha: CGFloat = isHighlighted ? 0.17 : 0.10
            Draw.fillRoundedRect(bounds, radius: 8, color: Palette.accent.withAlphaComponent(alpha))
        }
        let tint = (isHovered || isHighlighted) ? Palette.accent : Palette.inkSecondary
        Draw.text(titleText, at: origin, font: Typography.pill, color: tint)
    }
}

// MARK: - Tab button

/// Top-level tab in the card header ("待办" / "周计划").
final class TabButton: NSButton {
    var titleText: String = "" {
        didSet {
            setAccessibilityLabel(titleText)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var isSelected: Bool = false {
        didSet {
            guard oldValue != isSelected else { return }
            setAccessibilityValue(isSelected ? 1 : 0)
            needsDisplay = true
        }
    }

    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.radioButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isHighlighted {
            let alpha: CGFloat = isHighlighted ? 0.14 : 0.07
            Draw.fillRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 8, color: Palette.accent.withAlphaComponent(alpha))
        }
        let tint: NSColor
        if isSelected {
            tint = Palette.accent
        } else if isHovered {
            tint = Palette.ink
        } else {
            tint = Palette.inkSecondary
        }
        let size = Draw.textSize(titleText, font: Typography.tab)
        let origin = NSPoint(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2 - 1).rounded()
        )
        Draw.text(titleText, at: origin, font: Typography.tab, color: tint)
        if isSelected {
            let underlineWidth = min(bounds.width - 16, size.width + 4)
            let underline = NSRect(
                x: ((bounds.width - underlineWidth) / 2).rounded(),
                y: bounds.height - 4,
                width: underlineWidth,
                height: 2.5
            )
            Draw.fillRoundedRect(underline, radius: 1.25, color: Palette.accent)
        }
    }
}

// MARK: - Text fields

/// Text field that accepts the very first click in an inactive panel.
final class InputTextField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

func configureInlineTextField(
    _ field: InputTextField,
    font: NSFont,
    textColor: NSColor,
    placeholder: String? = nil
) {
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.focusRingType = .none
    field.font = font
    field.textColor = textColor
    field.isEditable = true
    field.isSelectable = true
    field.isEnabled = true
    field.usesSingleLineMode = true
    field.maximumNumberOfLines = 1
    field.lineBreakMode = .byClipping
    if let cell = field.cell as? NSTextFieldCell {
        cell.isScrollable = true
        cell.wraps = false
        cell.usesSingleLineMode = true
    }
    if let placeholder {
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: font,
                .foregroundColor: Palette.inkTertiary
            ]
        )
    }
}

// MARK: - Input container

/// Rounded input strip with a drawn plus icon and return-key hint.
final class InputContainerView: NSView {
    let textField = InputTextField()
    var onClick: (() -> Void)?
    var isFocused: Bool = false {
        didSet {
            guard oldValue != isFocused else { return }
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureInlineTextField(
            textField,
            font: Typography.input,
            textColor: Palette.ink,
            placeholder: "写下一件要做的事…"
        )
        addSubview(textField)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let fieldHeight: CGFloat = 22
        textField.frame = NSRect(
            x: 38,
            y: ((bounds.height - fieldHeight) / 2).rounded(),
            width: max(20, bounds.width - 38 - 42),
            height: fieldHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 12
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Palette.paperShade.setFill()
        path.fill()
        (isFocused ? Palette.accent.withAlphaComponent(0.75) : Palette.ink.withAlphaComponent(0.06)).setStroke()
        path.lineWidth = isFocused ? 1.4 : 1.0
        path.stroke()

        // Plus icon aligned with the first text line.
        let plusCenter = NSPoint(x: 22, y: bounds.midY)
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: plusCenter.x - 5.5, y: plusCenter.y))
        plus.line(to: NSPoint(x: plusCenter.x + 5.5, y: plusCenter.y))
        plus.move(to: NSPoint(x: plusCenter.x, y: plusCenter.y - 5.5))
        plus.line(to: NSPoint(x: plusCenter.x, y: plusCenter.y + 5.5))
        plus.lineWidth = 1.8
        plus.lineCapStyle = .round
        Palette.accent.setStroke()
        plus.stroke()

        // Return-key hint.
        let hint = NSRect(x: bounds.width - 34, y: ((bounds.height - 22) / 2).rounded(), width: 22, height: 22)
        Draw.fillRoundedRect(hint, radius: 6, color: Palette.paper.withAlphaComponent(0.9))
        Draw.strokeRoundedRect(hint.insetBy(dx: 0.5, dy: 0.5), radius: 5.5, color: Palette.ink.withAlphaComponent(0.10), lineWidth: 1)

        let arrow = NSBezierPath()
        let ax = hint.minX
        let ay = hint.minY
        arrow.move(to: NSPoint(x: ax + 15, y: ay + 5.5))
        arrow.line(to: NSPoint(x: ax + 15, y: ay + 10.5))
        arrow.curve(
            to: NSPoint(x: ax + 11, y: ay + 14.5),
            controlPoint1: NSPoint(x: ax + 15, y: ay + 12.8),
            controlPoint2: NSPoint(x: ax + 13.3, y: ay + 14.5)
        )
        arrow.line(to: NSPoint(x: ax + 6.5, y: ay + 14.5))
        arrow.move(to: NSPoint(x: ax + 9, y: ay + 12))
        arrow.line(to: NSPoint(x: ax + 6.5, y: ay + 14.5))
        arrow.line(to: NSPoint(x: ax + 9, y: ay + 17))
        arrow.lineWidth = 1.4
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        Palette.inkTertiary.setStroke()
        arrow.stroke()
    }
}
