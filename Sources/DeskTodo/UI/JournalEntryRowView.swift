import AppKit
import DeskTodoCore

/// One rapid-log entry row inside a daily/monthly/future log, collection or
/// index jump target. Layout is measured from live fonts so the row wraps at
/// any width/font scale; actions flow onto extra lines instead of overflowing.
final class JournalEntryRowView: NSView, NSTextFieldDelegate {
    let entry: JournalEntry
    let isNested: Bool
    var extraDetail: String?
    var showsCollectionAction: Bool
    var showsRemoveCollectionAction: Bool
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }

    var onComplete: ((UUID) -> Void)?
    var onReopen: ((UUID) -> Void)?
    var onCancel: ((UUID) -> Void)?
    var onEditCommit: ((UUID, String) -> Bool)?
    var onDelete: ((UUID) -> Void)?
    var onMigrate: ((UUID) -> Void)?
    var onPlan: ((UUID) -> Void)?
    var onAddToCollection: ((UUID) -> Void)?
    var onAssignEvent: ((UUID) -> Void)?
    var onRemoveFromCollection: ((UUID) -> Void)?
    var onMove: ((UUID) -> Void)?
    var onRequestLayout: (() -> Void)?

    private let symbolLabel = NSTextField(labelWithString: "")
    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let editField = InputTextField()
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let completeButton = PillButton(title: "完成")
    private let reopenButton = PillButton(title: "重开")
    private let cancelButton = PillButton(title: "取消")
    private let migrateButton = PillButton(title: "迁移")
    private let planButton = PillButton(title: "计划")
    private let moveButton = PillButton(title: "移到")
    private let confirmEditButton = PillButton(title: "✓", prominent: true)
    private let cancelEditButton = PillButton(title: "×")
    private let collectionButton = PillButton(title: "合集")
    private let eventButton = PillButton(title: "归属事件")
    private let removeCollectionButton = PillButton(title: "移出合集")
    private let deleteButton = PillButton(title: "删除")

    private var visibleButtons: [PillButton] = []
    private var titleClick: NSClickGestureRecognizer?
    private var allButtons: [PillButton] {
        [
            completeButton, reopenButton, cancelButton, migrateButton, planButton,
            moveButton, confirmEditButton, cancelEditButton, collectionButton,
            eventButton, removeCollectionButton, deleteButton
        ]
    }
    private var textFrame: NSRect = .zero
    private var detailFrame: NSRect = .zero
    private var isEditing = false
    private var isCancellingEdit = false
    /// Height before entering edit mode; keeps the card from shrinking while
    /// action buttons are temporarily replaced by ✓ / ×.
    private var editingBaselineHeight: CGFloat = 0
    private var outsideClickMonitor: Any?
    private(set) var requiredHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init(
        entry: JournalEntry,
        extraDetail: String? = nil,
        showsCollectionAction: Bool = false,
        showsRemoveCollectionAction: Bool = false,
        isNested: Bool = false
    ) {
        self.entry = entry
        self.isNested = isNested
        self.extraDetail = extraDetail
        self.showsCollectionAction = showsCollectionAction
        self.showsRemoveCollectionAction = showsRemoveCollectionAction
        super.init(frame: .zero)
        symbolLabel.font = Typography.row
        symbolLabel.textColor = Palette.accent
        symbolLabel.alignment = .left
        symbolLabel.maximumNumberOfLines = 1
        symbolLabel.lineBreakMode = .byClipping
        symbolLabel.setAccessibilityLabel("条目符号")
        addSubview(symbolLabel)

        textLabel.maximumNumberOfLines = 0
        textLabel.lineBreakMode = .byWordWrapping
        // `wrappingLabelWithString:` is selectable by default; a click would
        // enter the field editor and hide the rendered title.
        textLabel.isSelectable = false
        textLabel.isEditable = false
        textLabel.refusesFirstResponder = true
        textLabel.toolTip = "点击名称直接编辑"
        addSubview(textLabel)
        let clickRecognizer = NSClickGestureRecognizer(target: self, action: #selector(titleClicked(_:)))
        clickRecognizer.numberOfClicksRequired = 1
        textLabel.addGestureRecognizer(clickRecognizer)
        titleClick = clickRecognizer

        configureInlineTextField(
            editField,
            font: Typography.editorField,
            textColor: Palette.ink,
            placeholder: "条目内容"
        )
        editField.delegate = self
        editField.isHidden = true
        editField.setAccessibilityLabel("编辑条目")
        addSubview(editField)

        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.isSelectable = false
        detailLabel.isEditable = false
        detailLabel.refusesFirstResponder = true
        detailLabel.font = Typography.sheetHint
        detailLabel.textColor = Palette.inkTertiary
        addSubview(detailLabel)

        configureButtons()
        configureContent()
        applyWritableState()
        needsLayout = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        if !isWritable, isEditing {
            cancelEditing()
        }
        titleClick?.isEnabled = isWritable
        editField.isEnabled = isWritable
        textLabel.toolTip = isWritable ? "点击名称直接编辑" : "数据写保护中，当前不可编辑"
        for button in allButtons {
            button.isEnabled = isWritable
        }
    }

    deinit {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
    }

    private func configureButtons() {
        let all = [
            completeButton, reopenButton, cancelButton, migrateButton, planButton,
            moveButton, confirmEditButton, cancelEditButton, collectionButton,
            eventButton, removeCollectionButton, deleteButton
        ]
        for button in all {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            addSubview(button)
        }
        completeButton.action = #selector(completePressed)
        completeButton.toolTip = "标记任务为已完成（×）"
        reopenButton.action = #selector(reopenPressed)
        reopenButton.toolTip = "恢复为未完成"
        cancelButton.action = #selector(cancelPressed)
        cancelButton.toolTip = "取消任务（~）并保留记录"
        migrateButton.action = #selector(migratePressed)
        migrateButton.toolTip = "迁移未完成任务（>）到其他日期或未来日志"
        planButton.action = #selector(planPressed)
        planButton.toolTip = "计划到未来日志（<）"
        moveButton.action = #selector(movePressed)
        moveButton.toolTip = "移动这条记录到其他日志"
        confirmEditButton.action = #selector(confirmEditPressed)
        confirmEditButton.toolTip = "确认修改（✓）"
        confirmEditButton.refusesFirstResponder = true
        cancelEditButton.action = #selector(cancelEditPressed)
        cancelEditButton.toolTip = "取消修改（×）"
        cancelEditButton.refusesFirstResponder = true
        collectionButton.action = #selector(collectionPressed)
        collectionButton.toolTip = "加入合集（引用同一条记录）"
        eventButton.action = #selector(eventPressed)
        eventButton.toolTip = "把这条任务归到某个事件下面，或取消归属"
        removeCollectionButton.action = #selector(removeCollectionPressed)
        removeCollectionButton.toolTip = "从当前合集移出（不删除原记录）"
        deleteButton.action = #selector(deletePressed)
        deleteButton.toolTip = "删除记录"
        deleteButton.appearance = NSAppearance(named: .aqua)
    }

    private func applyTextLabelAttributes() {
        let isDone = entry.kind == .task && (entry.state == .completed || entry.state == .cancelled)
        let font = isDone ? Typography.rowDone : Typography.row
        let color = isDone ? Palette.inkTertiary : Palette.ink
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Typography.spacing(3)
        style.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if entry.kind == .task && entry.state == .completed {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = Palette.inkTertiary
        }
        textLabel.attributedStringValue = NSAttributedString(string: entry.text, attributes: attributes)
    }

    private func configureContent() {
        var symbol = entry.kind.symbol
        if entry.kind == .task {
            symbol += entry.state.signifier
        }
        symbolLabel.stringValue = symbol
        switch entry.kind {
        case .task:
            switch entry.state {
            case .open:
                symbolLabel.textColor = Palette.accent
            case .completed:
                symbolLabel.textColor = Palette.inkTertiary
            case .cancelled, .migrated, .scheduled:
                symbolLabel.textColor = Palette.inkTertiary
            }
        case .event:
            symbolLabel.textColor = Palette.inkSecondary
        case .note:
            symbolLabel.textColor = Palette.inkSecondary
        }

        applyTextLabelAttributes()
        textLabel.isHidden = isEditing
        editField.isHidden = !isEditing

        detailLabel.stringValue = detailText()
        detailLabel.isHidden = detailLabel.stringValue.isEmpty

        for button in [
            completeButton, reopenButton, cancelButton, migrateButton, planButton,
            moveButton, confirmEditButton, cancelEditButton, collectionButton,
            eventButton, removeCollectionButton, deleteButton
        ] {
            button.isHidden = true
        }
        confirmEditButton.isHidden = !isEditing
        cancelEditButton.isHidden = !isEditing
        var buttons: [PillButton] = []
        if entry.kind == .task {
            switch entry.state {
            case .open:
                buttons = [completeButton, cancelButton, migrateButton, planButton]
            case .completed:
                buttons = [reopenButton]
            case .cancelled:
                buttons = [reopenButton]
            case .migrated, .scheduled:
                buttons = []
            }
        }
        if showsCollectionAction && entry.state != .migrated && entry.state != .scheduled {
            buttons.append(collectionButton)
        }
        if entry.kind == .task && entry.state != .migrated && entry.state != .scheduled {
            buttons.append(eventButton)
        }
        if showsRemoveCollectionAction {
            buttons.append(removeCollectionButton)
        }
        if onMove != nil {
            buttons.append(moveButton)
        }
        buttons.append(deleteButton)
        reopenButton.titleText = entry.state == .cancelled ? "恢复" : "重开"
        visibleButtons = buttons
        for button in buttons { button.isHidden = false }
    }

    private func detailText() -> String {
        var parts: [String] = []
        if let extraDetail, !extraDetail.isEmpty {
            parts.append(extraDetail)
        }
        if let legacy = entry.legacyDetail {
            parts.append("旧版记录：\(legacy.summary)")
        }
        return parts.joined(separator: " · ")
    }

    override func layout() {
        super.layout()
        if bounds.width > 1 {
            _ = updateLayout(width: bounds.width)
        }
    }

    /// Measures and lays out the row for `width`; returns its required height.
    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let rowWidth = max(80, width)
        let insetX = Typography.spacing(12)
        let insetTop = Typography.spacing(10)
        let insetBottom = Typography.spacing(8)
        let symbolTextWidth = Draw.textSize("•×", font: Typography.row).width
        let symbolWidth = ceil(symbolTextWidth) + Typography.spacing(8)
        let contentWidth = max(40, rowWidth - insetX * 2 - symbolWidth)

        let textFont = entry.kind == .task && (entry.state == .completed || entry.state == .cancelled)
            ? Typography.rowDone
            : Typography.row
        symbolLabel.font = Typography.row
        detailLabel.font = Typography.sheetHint
        editField.font = textFont
        editField.textColor = entry.kind == .task && (entry.state == .completed || entry.state == .cancelled)
            ? Palette.inkTertiary
            : Palette.ink
        editField.placeholderAttributedString = NSAttributedString(
            string: "条目内容",
            attributes: [
                .font: textFont,
                .foregroundColor: Palette.inkTertiary
            ]
        )
        applyTextLabelAttributes()
        symbolLabel.frame = NSRect(
            x: insetX,
            y: insetTop - 1,
            width: symbolWidth,
            height: ceil(Typography.lineHeight(Typography.row)) + 2
        )

        let measuredTextHeight = max(
            ceil(Typography.lineHeight(textFont)),
            Draw.wrappedTextSize(
                entry.text,
                font: textFont,
                width: max(30, contentWidth - Typography.spacing(4)),
                lineSpacing: Typography.spacing(3)
            ).height
        )
        let confirmSize = confirmEditButton.intrinsicContentSize
        let cancelSize = cancelEditButton.intrinsicContentSize
        let editButtonGap = Typography.spacing(4)
        let confirmW = max(Typography.spacing(26), ceil(confirmSize.width))
        let cancelW = max(Typography.spacing(26), ceil(cancelSize.width))
        let editButtonH = max(
            Typography.spacing(26),
            ceil(max(confirmSize.height, cancelSize.height))
        )
        let trailingReserve = isEditing
            ? cancelW + editButtonGap + confirmW + Typography.spacing(8)
            : 0
        let editorWidth = max(40, contentWidth - trailingReserve)
        let editHeight = max(
            ceil(Typography.lineHeight(textFont)),
            sizeThatFitsEditor(width: editorWidth)
        )
        let textHeight = isEditing ? editHeight : measuredTextHeight
        textFrame = NSRect(
            x: insetX + symbolWidth,
            y: insetTop,
            width: contentWidth,
            height: textHeight + 4
        )
        textLabel.frame = textFrame
        editField.frame = NSRect(
            x: textFrame.minX,
            y: textFrame.minY,
            width: isEditing ? editorWidth : contentWidth,
            height: max(ceil(Typography.lineHeight(textFont)) + 4, textHeight)
        )
        if isEditing {
            let lineBox = ceil(Typography.lineHeight(textFont)) + 4
            let buttonY = textFrame.minY + max(0, (lineBox - editButtonH) / 2)
            confirmEditButton.frame = NSRect(
                x: textFrame.maxX - confirmW,
                y: buttonY,
                width: confirmW,
                height: editButtonH
            )
            cancelEditButton.frame = NSRect(
                x: confirmEditButton.frame.minX - editButtonGap - cancelW,
                y: buttonY,
                width: cancelW,
                height: editButtonH
            )
        } else {
            confirmEditButton.frame = .zero
            cancelEditButton.frame = .zero
        }

        var cursorY = textFrame.maxY
        let detail = detailLabel.stringValue
        if !detail.isEmpty {
            let detailHeight = max(
                ceil(Typography.lineHeight(Typography.sheetHint)),
                Draw.wrappedTextSize(
                    detail,
                    font: Typography.sheetHint,
                    width: max(30, rowWidth - insetX * 2 - Typography.spacing(4)),
                    lineSpacing: Typography.spacing(2)
                ).height
            )
            detailFrame = NSRect(
                x: insetX,
                y: cursorY + Typography.spacing(3),
                width: max(40, rowWidth - insetX * 2),
                height: detailHeight + 4
            )
            detailLabel.frame = detailFrame
            cursorY = detailFrame.maxY
        } else {
            detailLabel.frame = .zero
        }

        let buttonsBottom = JournalUI.flowButtons(
            visibleButtons,
            x: insetX,
            startY: cursorY + Typography.spacing(7),
            maxWidth: max(40, rowWidth - insetX * 2)
        )
        cursorY = buttonsBottom
        let naturalHeight = max(Typography.spacing(44), cursorY + insetBottom)
        requiredHeight = isEditing
            ? max(naturalHeight, editingBaselineHeight)
            : naturalHeight
        if abs(frame.height - requiredHeight) > 0.5 || abs(frame.width - rowWidth) > 0.5 {
            frame = NSRect(x: frame.minX, y: frame.minY, width: rowWidth, height: requiredHeight)
        }
        needsDisplay = true
        return requiredHeight
    }

    private func sizeThatFitsEditor(width: CGFloat) -> CGFloat {
        let font = entry.kind == .task && (entry.state == .completed || entry.state == .cancelled)
            ? Typography.rowDone
            : Typography.row
        let current = editField.stringValue.isEmpty ? entry.text : editField.stringValue
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let rect = (current as NSString).boundingRect(
            with: NSSize(width: max(30, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        return ceil(rect.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Draw.fillRoundedRect(
            bounds.insetBy(dx: 1, dy: 1),
            radius: Typography.spacing(10),
            color: Palette.surface
        )
        Draw.strokeRoundedRect(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius: Typography.spacing(10),
            color: isNested ? Palette.accent.withAlphaComponent(0.28) : Palette.hairline,
            lineWidth: 1
        )
        if isNested {
            let barWidth = max(2, Typography.spacing(2))
            let barRect = NSRect(
                x: Typography.spacing(5),
                y: Typography.spacing(8),
                width: barWidth,
                height: max(0, bounds.height - Typography.spacing(16))
            )
            Draw.fillRoundedRect(barRect, radius: barWidth / 2, color: Palette.accent.withAlphaComponent(0.55))
        }
    }

    // MARK: - Editing

    func beginEditing() {
        guard isWritable, !isEditing else { return }
        editingBaselineHeight = max(requiredHeight, bounds.height)
        isEditing = true
        isCancellingEdit = false
        configureContent()
        editField.stringValue = entry.text
        let textFont = entry.kind == .task && (entry.state == .completed || entry.state == .cancelled)
            ? Typography.rowDone
            : Typography.row
        editField.font = textFont
        needsLayout = true
        onRequestLayout?()
        updateLayout(width: bounds.width)
        installOutsideClickMonitor()
        if let window {
            window.makeFirstResponder(editField)
            if let editor = editField.currentEditor() {
                editor.selectedRange = NSRange(location: (entry.text as NSString).length, length: 0)
            }
        }
    }

    /// Local monitors see clicks even when they land on non-focusable labels or
    /// the card background, which would not otherwise resign the field editor.
    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isEditing else { return event }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            self.handleEditingClick(at: localPoint)
            return event
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    private func handleEditingClick(at localPoint: NSPoint) {
        guard isEditing else { return }
        if editField.frame.contains(localPoint)
            || confirmEditButton.frame.contains(localPoint)
            || cancelEditButton.frame.contains(localPoint) {
            return
        }
        finishEditing(commit: true)
    }

    private func finishEditing(commit: Bool) {
        guard isEditing else { return }
        if !isWritable {
            cancelEditing()
            return
        }
        if !commit {
            isCancellingEdit = true
            isEditing = false
            editingBaselineHeight = 0
            removeOutsideClickMonitor()
            configureContent()
            resignEditingFocusIfNeeded()
            onRequestLayout?()
            updateLayout(width: bounds.width)
            return
        }
        editField.validateEditing()
        let normalized = JournalValidation.normalizeLine(editField.stringValue)
        if normalized.isEmpty || normalized == entry.text {
            isCancellingEdit = true
            isEditing = false
            editingBaselineHeight = 0
            removeOutsideClickMonitor()
            configureContent()
            resignEditingFocusIfNeeded()
            onRequestLayout?()
            updateLayout(width: bounds.width)
            return
        }
        let accepted = onEditCommit?(entry.id, normalized) ?? false
        if accepted {
            isCancellingEdit = true
            isEditing = false
            editingBaselineHeight = 0
            removeOutsideClickMonitor()
            configureContent()
            resignEditingFocusIfNeeded()
            // Parent reloads rows on success; leaving editing off is enough if
            // the callback only persisted.
        }
    }

    private func cancelEditing() {
        guard isEditing else { return }
        isCancellingEdit = true
        isEditing = false
        editingBaselineHeight = 0
        removeOutsideClickMonitor()
        configureContent()
        resignEditingFocusIfNeeded()
        onRequestLayout?()
        updateLayout(width: bounds.width)
    }

    private func resignEditingFocusIfNeeded() {
        guard let window,
              let editor = editField.currentEditor(),
              window.firstResponder === editor else { return }
        window.makeFirstResponder(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === editField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
            commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            if textView.hasMarkedText() { return false }
            finishEditing(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelEditing()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Covers focus loss that bypasses the local click monitor, such as
        // switching windows. Defer so an explicit × / ✓ click wins first.
        guard isEditing else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing, self.isWritable else { return }
            self.finishEditing(commit: true)
        }
    }

    // MARK: - Actions

    @objc private func completePressed() { guard isWritable else { return }; onComplete?(entry.id) }
    @objc private func reopenPressed() { guard isWritable else { return }; onReopen?(entry.id) }
    @objc private func cancelPressed() { guard isWritable else { return }; onCancel?(entry.id) }
    @objc private func migratePressed() { guard isWritable else { return }; onMigrate?(entry.id) }
    @objc private func planPressed() { guard isWritable else { return }; onPlan?(entry.id) }
    @objc private func movePressed() { guard isWritable else { return }; onMove?(entry.id) }
    @objc private func titleClicked(_ sender: NSClickGestureRecognizer) { beginEditing() }
    @objc private func confirmEditPressed() { finishEditing(commit: true) }
    @objc private func cancelEditPressed() { cancelEditing() }
    @objc private func collectionPressed() { guard isWritable else { return }; onAddToCollection?(entry.id) }
    @objc private func eventPressed() { guard isWritable else { return }; onAssignEvent?(entry.id) }
    @objc private func removeCollectionPressed() { guard isWritable else { return }; onRemoveFromCollection?(entry.id) }
    @objc private func deletePressed() { guard isWritable else { return }; onDelete?(entry.id) }

    // MARK: - Debug / test hooks

    var debugTextLabel: NSTextField { textLabel }
    var debugDetailLabel: NSTextField { detailLabel }
    var debugEditField: InputTextField { editField }
    var debugCompleteButton: NSButton { completeButton }
    var debugReopenButton: NSButton { reopenButton }
    var debugCancelButton: NSButton { cancelButton }
    var debugMigrateButton: NSButton { migrateButton }
    var debugPlanButton: NSButton { planButton }
    var debugMoveButton: NSButton { moveButton }
    var debugConfirmEditButton: NSButton { confirmEditButton }
    var debugCancelEditButton: NSButton { cancelEditButton }
    var debugTitleHasClickGesture: Bool {
        textLabel.gestureRecognizers.contains { $0 is NSClickGestureRecognizer }
    }
    func debugClickTitle() { beginEditing() }
    var debugHasOutsideClickMonitor: Bool { outsideClickMonitor != nil }
    func debugSimulateEditingClick(atLocalPoint point: NSPoint) {
        handleEditingClick(at: point)
    }
    var debugCollectionButton: NSButton { collectionButton }
    var debugEventButton: NSButton { eventButton }
    var debugRemoveCollectionButton: NSButton { removeCollectionButton }
    var debugDeleteButton: NSButton { deleteButton }
    var debugVisibleButtons: [NSButton] { visibleButtons }
    var debugIsNested: Bool { isNested }
    var debugIsEditing: Bool { isEditing }
    var debugTextFrame: NSRect { textFrame }
    var debugDetailFrame: NSRect { detailFrame }
}
