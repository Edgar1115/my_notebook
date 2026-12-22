import AppKit
import DeskTodoCore

/// One task row. The title is drawn directly (wrapping to multiple lines) and
/// becomes a real text field only while editing, keeping the common case light.
final class TodoRowView: NSView, NSTextFieldDelegate {
    static var textLeading: CGFloat { Typography.spacing(46) }
    static var deleteColumn: CGFloat {
        max(IconButton.defaultSide + Typography.spacing(8), Typography.spacing(36))
    }
    private static var contentInset: CGFloat { Typography.spacing(8) }
    private static var minHeight: CGFloat {
        max(Typography.spacing(50), firstLineHeight + Typography.spacing(26))
    }
    private static var firstLineHeight: CGFloat {
        ceil(max(Typography.lineHeight(Typography.row), Typography.lineHeight(Typography.rowDone)))
    }
    private static var verticalPadding: CGFloat { Typography.spacing(26) }

    let item: TodoItem
    var onToggle: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onCommitEdit: ((UUID, String) -> Void)?

    private let checkButton = CheckButton(frame: .zero)
    private let deleteButton: IconButton
    private var editField: InputTextField?
    private var titleRect: NSRect = .zero
    private var isHovered = false
    private var isEditing = false
    private var hoverTracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init(item: TodoItem, frame: NSRect) {
        self.item = item
        self.deleteButton = IconButton(
            symbol: "trash",
            symbolSize: 11.5,
            symbolWeight: .medium,
            normalTint: Palette.inkTertiary,
            hoverTint: Palette.danger,
            hoverBackground: Palette.danger.withAlphaComponent(0.10),
            pressedBackground: Palette.danger.withAlphaComponent(0.16),
            label: "删除：\(item.title)"
        )
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Metrics

    static func titleWidth(forRowWidth width: CGFloat) -> CGFloat {
        max(40, width - textLeading - deleteColumn)
    }

    static func height(for item: TodoItem, rowWidth: CGFloat) -> CGFloat {
        let textHeight = Draw.titleHeight(
            item.title,
            isDone: item.isDone,
            width: titleWidth(forRowWidth: rowWidth)
        )
        return max(minHeight, ceil(textHeight) + Self.verticalPadding)
    }

    // MARK: - Setup

    private func setup() {
        checkButton.isChecked = item.isDone
        checkButton.taskTitle = item.title
        checkButton.target = self
        checkButton.action = #selector(checkPressed)
        addSubview(checkButton)

        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.isHidden = true
        deleteButton.isEnabled = false
        addSubview(deleteButton)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let textWidth = Self.titleWidth(forRowWidth: bounds.width)
        let textHeight = Draw.titleHeight(item.title, isDone: item.isDone, width: textWidth)
        let top = max(Typography.spacing(11), ((bounds.height - textHeight) / 2).rounded())
        titleRect = NSRect(x: Self.textLeading, y: top, width: textWidth, height: textHeight + 1)

        let centerY = top + min(textHeight, Self.firstLineHeight) / 2
        let checkSide = checkButton.intrinsicContentSize
        checkButton.frame = NSRect(
            x: Self.contentInset,
            y: (centerY - checkSide.height / 2).rounded(),
            width: checkSide.width,
            height: checkSide.height
        )
        let deleteSide = deleteButton.intrinsicContentSize
        deleteButton.frame = NSRect(
            x: bounds.width - Self.contentInset - deleteSide.width,
            y: (centerY - deleteSide.height / 2).rounded(),
            width: deleteSide.width,
            height: deleteSide.height
        )
        if let editField {
            let font = item.isDone ? Typography.rowDone : Typography.row
            let fieldHeight = ceil(Typography.lineHeight(font)) + 6
            editField.frame = NSRect(
                x: Self.textLeading,
                y: top - 2,
                width: max(60, bounds.width - Self.textLeading - Typography.spacing(6)),
                height: max(Typography.spacing(24), fieldHeight)
            )
        }
    }

    // MARK: - Hover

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
        updateHoverUI()
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        updateHoverUI()
    }

    private func updateHoverUI() {
        let showDelete = isHovered && !isEditing
        deleteButton.isHidden = !showDelete
        deleteButton.isEnabled = showDelete
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isEditing {
            Draw.fillRoundedRect(bounds, radius: 10, color: isEditing ? Palette.paperShade : Palette.rowHover)
        }
        guard !isEditing else { return }
        (item.title as NSString).draw(
            with: titleRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: Draw.titleAttributes(isDone: item.isDone)
        )
    }

    // MARK: - Debug hooks

    var debugCheckButton: NSButton { checkButton }
    var debugDeleteButton: NSButton { deleteButton }
    var debugEditField: NSTextField? { editField }

    func setHoveredForDebug(_ hovered: Bool) {
        isHovered = hovered
        updateHoverUI()
    }

    func beginEditingForDebug() {
        beginEditing()
    }

    // MARK: - Mouse & menu

    override func mouseDown(with event: NSEvent) {
        guard !isEditing else { return }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 && titleRect.insetBy(dx: -6, dy: -4).contains(point) {
            beginEditing()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !isEditing else { return nil }
        let menu = NSMenu()
        let editItem = NSMenuItem(title: "编辑", action: #selector(editFromMenu), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)

        let toggleItem = NSMenuItem(
            title: item.isDone ? "标记为未完成" : "标记为已完成",
            action: #selector(toggleFromMenu),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())
        let deleteItem = NSMenuItem(title: "删除", action: #selector(deleteFromMenu), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func checkPressed() {
        onToggle?(item.id)
    }

    @objc private func deletePressed() {
        onDelete?(item.id)
    }

    @objc private func editFromMenu() {
        beginEditing()
    }

    @objc private func toggleFromMenu() {
        onToggle?(item.id)
    }

    @objc private func deleteFromMenu() {
        onDelete?(item.id)
    }

    // MARK: - Inline editing

    private func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        let font = item.isDone ? Typography.rowDone : Typography.row
        let field = InputTextField(frame: .zero)
        configureInlineTextField(field, font: font, textColor: Palette.ink)
        field.stringValue = item.title
        field.delegate = self
        addSubview(field)
        editField = field
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let length = (item.title as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
        updateHoverUI()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if textView.hasMarkedText() { return false }
            finishEditing(commit: true, resignFocus: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishEditing(commit: false, resignFocus: true)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if isEditing {
            // AppKit is already moving focus elsewhere (click-away); pulling
            // focus here would interrupt the new responder transition.
            finishEditing(commit: true, resignFocus: false)
        }
    }

    private func finishEditing(commit: Bool, resignFocus: Bool) {
        guard isEditing, let field = editField else { return }
        let newValue = field.stringValue
        let titleBeforeEdit = item.title
        let id = item.id

        isEditing = false
        editField = nil
        field.delegate = nil

        if resignFocus,
           let responder = window?.firstResponder,
           responder === field || responder === field.currentEditor() {
            window?.makeFirstResponder(nil)
        }
        field.removeFromSuperview()
        needsLayout = true
        updateHoverUI()

        guard commit else { return }
        let normalized = TodoStore.normalizeTitle(newValue)
        guard !normalized.isEmpty, normalized != titleBeforeEdit else { return }
        let callback = onCommitEdit
        callback?(id, normalized)
    }
}
