import AppKit
import CoreText

// MARK: - Check button

/// A rounded-square checkbox whose hit target and drawn box follow the font
/// scale. The completion state is drawn directly instead of using the stock
/// macOS checkbox.
final class CheckButton: NSButton {
    static var side: CGFloat { max(24, Typography.spacing(28)) }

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

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.side, height: Self.side)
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

    private func refreshAccessibility() {
        setAccessibilityLabel(isChecked ? "标记为未完成：\(taskTitle)" : "标记为已完成：\(taskTitle)")
        setAccessibilityValue(NSNumber(value: isChecked ? 1 : 0))
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(20, min(bounds.width, bounds.height) * (20 / 28))
        let k = side / 20
        let box = NSRect(
            x: (bounds.midX - side / 2).rounded(),
            y: (bounds.midY - side / 2).rounded(),
            width: side,
            height: side
        )
        let path = NSBezierPath(roundedRect: box, xRadius: 6.5 * k, yRadius: 6.5 * k)

        if isChecked {
            let fill = isHighlighted
                ? (Palette.accent.blended(withFraction: 0.16, of: .black) ?? Palette.accent)
                : Palette.accent
            fill.setFill()
            path.fill()

            let check = NSBezierPath()
            check.move(to: NSPoint(x: box.minX + 5.1 * k, y: box.minY + 10.3 * k))
            check.line(to: NSPoint(x: box.minX + 8.5 * k, y: box.minY + 13.8 * k))
            check.line(to: NSPoint(x: box.minX + 14.9 * k, y: box.minY + 6.7 * k))
            check.lineWidth = 2.0 * k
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
            path.lineWidth = 1.5 * k
            path.stroke()
        }
    }
}

// MARK: - Icon button

/// Borderless SF Symbol button with hover/pressed wash. Used for pin, hide and
/// per-row action controls.
final class IconButton: NSButton {
    static var defaultSide: CGFloat { max(24, Typography.spacing(28)) }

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

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.defaultSide, height: Self.defaultSide)
    }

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
            Draw.fillRoundedRect(bounds, radius: Typography.spacing(9), color: background)
        }
        let tint = (isHovered || isHighlighted) ? hoverTint : normalTint
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        Draw.symbol(
            symbolName,
            pointSize: Typography.size(min(symbolSize, min(bounds.width, bounds.height) * 0.55)),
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

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { isHovered = false }
            needsDisplay = true
        }
    }

    /// Marks the currently displayed weekly page button with an obvious
    /// selected treatment (soft accent fill, accent text and outline).
    var isActivePage: Bool = false {
        didSet {
            guard oldValue != isActivePage else { return }
            setAccessibilityValue(isActivePage ? 1 : 0)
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

    static func height(for title: String) -> CGFloat {
        let textHeight = Draw.textSize(title, font: Typography.pill).height
        return max(Typography.spacing(26), textHeight + Typography.spacing(8))
    }

    override var intrinsicContentSize: NSSize {
        let textSize = Draw.textSize(titleText, font: Typography.pill)
        let horizontalPadding = Typography.spacing(isProminent ? 24 : 20)
        return NSSize(
            width: ceil(textSize.width) + horizontalPadding,
            height: Self.height(for: titleText)
        )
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
        let inside = isPointerInsideBounds
        if isHovered != inside {
            isHovered = inside
            needsDisplay = true
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    /// Layout shifts (opening/closing inline palettes, scrolling) can move a
    /// button away from a stationary pointer without delivering mouseExited.
    /// Verify the real pointer position so hover never lingers on another row.
    private var isPointerInsideBounds: Bool {
        guard let window, window.isVisible else { return false }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point)
    }

    private var showsHover: Bool {
        isEnabled && isHovered && isPointerInsideBounds
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = Draw.textSize(titleText, font: Typography.pill)
        let origin = NSPoint(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded()
        )
        let radius = min(Typography.spacing(8), bounds.height / 2)
        if !isEnabled {
            let fill = isProminent
                ? Palette.accent.withAlphaComponent(0.28)
                : Palette.ink.withAlphaComponent(0.045)
            Draw.fillRoundedRect(bounds, radius: radius, color: fill)
            Draw.text(
                titleText,
                at: origin,
                font: Typography.pill,
                color: isProminent
                    ? NSColor.white.withAlphaComponent(0.85)
                    : Palette.inkTertiary
            )
            return
        }
        let hovered = showsHover
        if isProminent {
            let base = Palette.accent
            let fill: NSColor
            if isHighlighted {
                fill = base.blended(withFraction: 0.18, of: .black) ?? base
            } else if hovered {
                fill = base.blended(withFraction: 0.08, of: .black) ?? base
            } else {
                fill = base
            }
            Draw.fillRoundedRect(bounds, radius: radius, color: fill)
            Draw.text(titleText, at: origin, font: Typography.pill, color: .white)
            return
        }
        if isActivePage {
            let fill: NSColor
            if isHighlighted {
                fill = Palette.accent.withAlphaComponent(0.18)
            } else if hovered {
                fill = Palette.accentSoft.blended(withFraction: 0.12, of: Palette.accent) ?? Palette.accentSoft
            } else {
                fill = Palette.accentSoft
            }
            Draw.fillRoundedRect(bounds, radius: radius, color: fill)
            Draw.strokeRoundedRect(
                bounds.insetBy(dx: 0.5, dy: 0.5),
                radius: radius,
                color: Palette.accent.withAlphaComponent(0.45),
                lineWidth: 1
            )
        } else if hovered || isHighlighted {
            let alpha: CGFloat = isHighlighted ? 0.17 : 0.10
            Draw.fillRoundedRect(bounds, radius: radius, color: Palette.accent.withAlphaComponent(alpha))
        }
        let tint: NSColor
        if isActivePage {
            tint = Palette.accent
        } else if hovered || isHighlighted {
            tint = Palette.accent
        } else {
            tint = Palette.inkSecondary
        }
        Draw.text(titleText, at: origin, font: Typography.pill, color: tint)
    }

    var debugShowsHover: Bool { showsHover }
    func debugSetHovered(_ hovered: Bool) { isHovered = hovered }
}

// MARK: - Sheet popup button

/// Custom-drawn popup field used by the sheet forms. A stock `NSPopUpButton`
/// keeps a fixed control height that does not grow with the global font scale
/// and top-aligns its bezel inside a taller row, leaving uneven top/bottom
/// margins around the title. This control draws the field itself, measures
/// the live typography, and centers the selected title vertically.
final class SheetPopupButton: NSButton {
    private(set) var itemTitles: [String] = []
    private(set) var selectedIndex: Int = -1
    /// Optional action appended after a separator below the normal items.
    var trailingItemTitle: String?
    var onTrailingAction: (() -> Void)?
    private var isHovered = false
    private var isMenuOpen = false
    private var hoverTracking: NSTrackingArea?

    static var fieldHeight: CGFloat {
        max(
            Typography.spacing(26),
            ceil(Typography.lineHeight(Typography.editorPopup)) + Typography.spacing(8)
        )
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityRole(.popUpButton)
        font = Typography.editorPopup
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var numberOfItems: Int { itemTitles.count }
    var indexOfSelectedItem: Int { selectedIndex }
    var titleText: String {
        itemTitles.indices.contains(selectedIndex) ? itemTitles[selectedIndex] : ""
    }

    func removeAllItems() {
        itemTitles.removeAll()
        selectedIndex = -1
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func addItem(withTitle title: String) {
        itemTitles.append(title)
        if selectedIndex < 0 {
            selectedIndex = 0
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func addItems(withTitles titles: [String]) {
        for title in titles {
            itemTitles.append(title)
        }
        if selectedIndex < 0, !itemTitles.isEmpty {
            selectedIndex = 0
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func selectItem(at index: Int) {
        guard itemTitles.indices.contains(index) else { return }
        selectedIndex = index
        setAccessibilityValue(titleText)
        needsDisplay = true
    }

    func selectItem(withTitle title: String) {
        if let index = itemTitles.firstIndex(of: title) {
            selectItem(at: index)
        }
    }

    /// Leading text margin inside the field.
    private var leadingInset: CGFloat { Typography.spacing(10) }
    /// Trailing space reserved for the chevron indicator.
    private var chevronZone: CGFloat { Typography.spacing(24) }

    private var titleMaxWidth: CGFloat {
        max(10, bounds.width - leadingInset - chevronZone)
    }

    private func displayLine(for title: String, color: NSColor) -> CTLine? {
        guard !title.isEmpty else { return nil }
        let fontsAndColors: [NSAttributedString.Key: Any] = [
            .font: Typography.editorPopup,
            .foregroundColor: color
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: title, attributes: fontsAndColors)
        )
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard width > Double(titleMaxWidth) else { return line }
        let ellipsis = CTLineCreateWithAttributedString(
            NSAttributedString(string: "…", attributes: fontsAndColors)
        )
        return CTLineCreateTruncatedLine(line, Double(titleMaxWidth), .end, ellipsis) ?? ellipsis
    }

    /// Ink bounds of the selected title in the button's coordinate space.
    /// The title is centered by its glyph outline so the visible top and
    /// bottom margins are equal regardless of font scale or content.
    func titleInkRect(for title: String) -> NSRect {
        guard let line = displayLine(for: title, color: Palette.ink) else { return .zero }
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let baselineX = leadingInset - ink.minX
        let baselineY = (bounds.height - ink.height) / 2 - ink.minY
        return NSRect(
            x: baselineX + ink.minX,
            y: baselineY + ink.minY,
            width: ink.width,
            height: ink.height
        )
    }

    override var intrinsicContentSize: NSSize {
        let widest = itemTitles
            .map { Draw.textSize($0, font: Typography.editorPopup).width }
            .max() ?? 0
        return NSSize(
            width: ceil(widest) + leadingInset + chevronZone,
            height: Self.fieldHeight
        )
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

    override func mouseDown(with event: NSEvent) {
        showMenu()
    }

    override func performClick(_ sender: Any?) {
        showMenu()
    }

    private func showMenu() {
        guard isEnabled, !itemTitles.isEmpty, window != nil else { return }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .aqua)
        menu.autoenablesItems = false
        for (index, title) in itemTitles.enumerated() {
            let item = NSMenuItem(
                title: title,
                action: #selector(menuItemChosen(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = index
            item.state = index == selectedIndex ? .on : .off
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: Typography.editorPopup,
                    .foregroundColor: Palette.ink
                ]
            )
            menu.addItem(item)
        }
        if let trailingItemTitle, !trailingItemTitle.isEmpty {
            menu.addItem(.separator())
            let trailingItem = NSMenuItem(
                title: trailingItemTitle,
                action: #selector(trailingItemChosen(_:)),
                keyEquivalent: ""
            )
            trailingItem.target = self
            trailingItem.attributedTitle = NSAttributedString(
                string: trailingItemTitle,
                attributes: [
                    .font: Typography.editorPopup,
                    .foregroundColor: Palette.accent
                ]
            )
            menu.addItem(trailingItem)
        }
        isMenuOpen = true
        needsDisplay = true
        if let superview {
            // Anchor the menu just below the field's bottom-left corner.
            let corner = isFlipped
                ? NSPoint(x: 0, y: bounds.height)
                : NSPoint(x: 0, y: 0)
            let anchor = convert(corner, to: superview)
            let offset = superview.isFlipped ? Typography.spacing(3) : -Typography.spacing(3)
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: anchor.x, y: anchor.y + offset),
                in: superview
            )
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: self)
        }
        isMenuOpen = false
        needsDisplay = true
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        let index = sender.tag
        guard itemTitles.indices.contains(index) else { return }
        selectedIndex = index
        setAccessibilityValue(titleText)
        needsDisplay = true
        if let action {
            _ = sendAction(action, to: target)
        }
    }

    @objc private func trailingItemChosen(_ sender: NSMenuItem) {
        let callback = onTrailingAction
        // Let the popup menu finish dismissing before showing inline UI.
        DispatchQueue.main.async {
            callback?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let fieldRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(Typography.spacing(7), fieldRect.height / 2)
        let fill: NSColor
        if !isEnabled {
            fill = Palette.paperShade
        } else if isMenuOpen {
            fill = Palette.accentSoft
        } else if isHovered {
            fill = Palette.surface
        } else {
            fill = NSColor.white
        }
        Draw.fillRoundedRect(fieldRect, radius: radius, color: fill)
        let borderColor = (isHovered || isMenuOpen)
            ? Palette.ink.withAlphaComponent(0.32)
            : Palette.ink.withAlphaComponent(0.20)
        Draw.strokeRoundedRect(
            fieldRect,
            radius: radius,
            color: borderColor,
            lineWidth: 1
        )

        // Selected title, optically centered by glyph outline inside the field.
        let titleColor = isEnabled ? Palette.ink : Palette.inkTertiary
        if let line = displayLine(for: titleText, color: titleColor),
           let context = NSGraphicsContext.current?.cgContext {
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let baselineX = leadingInset - ink.minX
            context.saveGState()
            if isFlipped {
                // NSButton is a flipped view (y grows downward), so flip the
                // text matrix and place the baseline from the top edge.
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                let baselineY = (bounds.height + ink.height) / 2 + ink.minY
                context.textPosition = CGPoint(x: baselineX, y: baselineY)
            } else {
                context.textMatrix = .identity
                let baselineY = (bounds.height - ink.height) / 2 - ink.minY
                context.textPosition = CGPoint(x: baselineX, y: baselineY)
            }
            CTLineDraw(line, context)
            context.restoreGState()
        }

        // Double chevron on the trailing side.
        let centerX = bounds.maxX - chevronZone / 2 - 1
        let centerY = bounds.midY
        let halfWidth = Typography.size(3.4)
        let halfHeight = Typography.size(2.2)
        let gap = Typography.spacing(2.2)
        let path = NSBezierPath()
        // Upper chevron (points up in the default y-up coordinate space).
        path.move(to: NSPoint(x: centerX - halfWidth, y: centerY + gap / 2))
        path.line(to: NSPoint(x: centerX, y: centerY + gap / 2 + halfHeight))
        path.line(to: NSPoint(x: centerX + halfWidth, y: centerY + gap / 2))
        // Lower chevron (points down).
        path.move(to: NSPoint(x: centerX - halfWidth, y: centerY - gap / 2))
        path.line(to: NSPoint(x: centerX, y: centerY - gap / 2 - halfHeight))
        path.line(to: NSPoint(x: centerX + halfWidth, y: centerY - gap / 2))
        path.lineWidth = max(1, Typography.size(1.3))
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        (isEnabled ? Palette.inkSecondary : Palette.inkTertiary).setStroke()
        path.stroke()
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
            let inset = Typography.spacing(2)
            Draw.fillRoundedRect(
                bounds.insetBy(dx: inset, dy: inset),
                radius: Typography.spacing(8),
                color: Palette.accent.withAlphaComponent(alpha)
            )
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
            y: ((bounds.height - size.height) / 2 - Typography.spacing(1)).rounded()
        )
        Draw.text(titleText, at: origin, font: Typography.tab, color: tint)
        if isSelected {
            let underlineWidth = min(bounds.width - Typography.spacing(16), size.width + Typography.spacing(4))
            let underlineHeight = max(2, Typography.spacing(2.5))
            let underline = NSRect(
                x: ((bounds.width - underlineWidth) / 2).rounded(),
                y: bounds.height - underlineHeight - Typography.spacing(1.5),
                width: underlineWidth,
                height: underlineHeight
            )
            Draw.fillRoundedRect(underline, radius: underlineHeight / 2, color: Palette.accent)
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

/// Rounded input strip with a drawn plus icon and return-key hint. Height,
/// text metrics and chrome all derive from the live font scale.
final class InputContainerView: NSView {
    static let placeholder = "写下一件要做的事…"

    static var preferredHeight: CGFloat {
        max(Typography.spacing(44), Typography.lineHeight(Typography.input) + Typography.spacing(16))
    }

    static var leftInset: CGFloat { Typography.spacing(38) }
    static var rightReserve: CGFloat { Typography.spacing(42) }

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
        configureField()
        addSubview(textField)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTypographyChange() {
        let hadFocus = textField.currentEditor() != nil
        let selected = textField.currentEditor()?.selectedRange
        configureField()
        if hadFocus { needsLayout = true }
        if let selected, let editor = textField.currentEditor() {
            editor.selectedRange = selected
        }
        needsLayout = true
        needsDisplay = true
    }

    private func configureField() {
        configureInlineTextField(
            textField,
            font: Typography.input,
            textColor: Palette.ink,
            placeholder: Self.placeholder
        )
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let fieldHeight = ceil(Typography.lineHeight(Typography.input))
        textField.frame = NSRect(
            x: Self.leftInset,
            y: ((bounds.height - fieldHeight) / 2).rounded(),
            width: max(20, bounds.width - Self.leftInset - Self.rightReserve),
            height: fieldHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(Typography.spacing(12), bounds.height / 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Palette.paperShade.setFill()
        path.fill()
        (isFocused ? Palette.accent.withAlphaComponent(0.75) : Palette.ink.withAlphaComponent(0.06)).setStroke()
        path.lineWidth = isFocused ? 1.4 : 1.0
        path.stroke()

        // Plus icon aligned with the first text line.
        let plusSize = Typography.spacing(5.5)
        let plusCenter = NSPoint(x: Typography.spacing(22), y: bounds.midY)
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: plusCenter.x - plusSize, y: plusCenter.y))
        plus.line(to: NSPoint(x: plusCenter.x + plusSize, y: plusCenter.y))
        plus.move(to: NSPoint(x: plusCenter.x, y: plusCenter.y - plusSize))
        plus.line(to: NSPoint(x: plusCenter.x, y: plusCenter.y + plusSize))
        plus.lineWidth = max(1.4, Typography.spacing(1.8))
        plus.lineCapStyle = .round
        Palette.accent.setStroke()
        plus.stroke()

        // Return-key hint, scaled to stay inside the container.
        let hintSide = min(Typography.spacing(22), max(14, bounds.height - Typography.spacing(12)))
        let k = hintSide / 22
        let hint = NSRect(
            x: bounds.width - Typography.spacing(12) - hintSide,
            y: ((bounds.height - hintSide) / 2).rounded(),
            width: hintSide,
            height: hintSide
        )
        Draw.fillRoundedRect(hint, radius: 6 * k, color: Palette.paper.withAlphaComponent(0.9))
        Draw.strokeRoundedRect(
            hint.insetBy(dx: 0.5, dy: 0.5),
            radius: 5.5 * k,
            color: Palette.ink.withAlphaComponent(0.10),
            lineWidth: 1
        )

        let arrow = NSBezierPath()
        let ax = hint.minX
        let ay = hint.minY
        arrow.move(to: NSPoint(x: ax + 15 * k, y: ay + 5.5 * k))
        arrow.line(to: NSPoint(x: ax + 15 * k, y: ay + 10.5 * k))
        arrow.curve(
            to: NSPoint(x: ax + 11 * k, y: ay + 14.5 * k),
            controlPoint1: NSPoint(x: ax + 15 * k, y: ay + 12.8 * k),
            controlPoint2: NSPoint(x: ax + 13.3 * k, y: ay + 14.5 * k)
        )
        arrow.line(to: NSPoint(x: ax + 6.5 * k, y: ay + 14.5 * k))
        arrow.move(to: NSPoint(x: ax + 9 * k, y: ay + 12 * k))
        arrow.line(to: NSPoint(x: ax + 6.5 * k, y: ay + 14.5 * k))
        arrow.line(to: NSPoint(x: ax + 9 * k, y: ay + 17 * k))
        arrow.lineWidth = 1.4 * k
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        Palette.inkTertiary.setStroke()
        arrow.stroke()
    }
}
