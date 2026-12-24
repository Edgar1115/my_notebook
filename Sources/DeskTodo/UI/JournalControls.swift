import AppKit
import DeskTodoCore

/// Rounded single-line rapid-log input strip with an explicit record button.
/// Return submits; on success the text clears while focus stays available.
final class JournalEntryInputBar: NSView, NSTextFieldDelegate {
    static func preferredHeight() -> CGFloat {
        max(Typography.spacing(44), ceil(Typography.lineHeight(Typography.input)) + Typography.spacing(16))
    }

    let textField = InputTextField()
    let submitButton = PillButton(title: "记录", prominent: true)
    /// When true the page's validation receives empty input so it can show
    /// its own "名称不能为空" feedback (used by collection forms).
    var passesEmptyToCommit = false
    var placeholder: String = "写下一件事、事件或笔记…" {
        didSet { applyPlaceholder() }
    }
    /// Return true when the text was accepted and should clear.
    var onCommit: ((String) -> Bool)?
    var onTextChanged: ((String) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }

    private var isFocused = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureInlineTextField(
            textField,
            font: Typography.input,
            textColor: Palette.ink,
            placeholder: placeholder
        )
        textField.delegate = self
        textField.setAccessibilityLabel("快速记录输入")
        addSubview(textField)
        submitButton.appearance = NSAppearance(named: .aqua)
        submitButton.target = self
        submitButton.action = #selector(submitPressed)
        submitButton.toolTip = "记录（回车）"
        addSubview(submitButton)
        applyWritableState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        textField.isEnabled = isWritable
        textField.isEditable = isWritable
        submitButton.isEnabled = isWritable
        if !isWritable {
            isFocused = false
            if textField.currentEditor() != nil {
                window?.makeFirstResponder(nil)
            }
        }
        needsDisplay = true
    }

    private func applyPlaceholder() {
        configureInlineTextField(
            textField,
            font: Typography.input,
            textColor: Palette.ink,
            placeholder: placeholder
        )
        needsLayout = true
        needsDisplay = true
    }

    func applyTypographyChange() {
        let hadFocus = textField.currentEditor() != nil
        let selected = textField.currentEditor()?.selectedRange
        applyPlaceholder()
        if hadFocus { needsLayout = true }
        if let selected, let editor = textField.currentEditor() {
            editor.selectedRange = selected
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.preferredHeight())
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let inset = Typography.spacing(12)
        let gap = Typography.spacing(8)
        let buttonSize = submitButton.intrinsicContentSize
        let buttonWidth = max(Typography.spacing(44), buttonSize.width)
        let buttonHeight = max(Typography.spacing(30), buttonSize.height)
        // Borderless NSTextField draws from the top of its frame; match the
        // frame to one line box so centering the frame centers the text.
        // Keep the field inside the remaining width after the explicit submit
        // button: forcing a 100pt minimum inside narrow cards makes the field
        // and button overlap at 75% font scale.
        let fieldHeight = ceil(Typography.lineHeight(Typography.input))
        let availableFieldWidth = bounds.width - inset * 2 - buttonWidth - gap
        let fieldWidth = max(20, availableFieldWidth)
        textField.frame = NSRect(
            x: inset,
            y: ((bounds.height - fieldHeight) / 2).rounded(),
            width: fieldWidth,
            height: fieldHeight
        )
        let buttonX = min(
            bounds.width - inset - buttonWidth,
            textField.frame.maxX + gap
        )
        submitButton.frame = NSRect(
            x: max(inset, buttonX),
            y: ((bounds.height - buttonHeight) / 2).rounded(),
            width: buttonWidth,
            height: buttonHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard isWritable else { return }
        window?.makeFirstResponder(textField)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(Typography.spacing(12), bounds.height / 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Palette.paperShade.setFill()
        path.fill()
        (isFocused ? Palette.accent.withAlphaComponent(0.75) : Palette.ink.withAlphaComponent(0.06)).setStroke()
        path.lineWidth = isFocused ? 1.4 : 1.0
        path.stroke()
    }

    @objc private func submitPressed() {
        submit()
    }

    @discardableResult
    private func submit() -> Bool {
        guard isWritable else { return false }
        let raw = textField.stringValue
        guard passesEmptyToCommit || !JournalValidation.normalizeLine(raw).isEmpty else { return false }
        let accepted = onCommit?(raw) ?? false
        if accepted {
            textField.stringValue = ""
        }
        return accepted
    }

    func focus() {
        guard isWritable else { return }
        window?.makeFirstResponder(textField)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === textField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
            commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            if textView.hasMarkedText() { return false }
            _ = submit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if textField.stringValue.isEmpty {
                if let onCancel {
                    onCancel()
                } else {
                    window?.makeFirstResponder(nil)
                }
            } else {
                textField.stringValue = ""
                onTextChanged?("")
            }
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === textField else { return }
        onTextChanged?(textField.stringValue)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === textField else { return }
        isFocused = true
        needsDisplay = true
        onFocusChanged?(true)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === textField else { return }
        isFocused = false
        needsDisplay = true
        onFocusChanged?(false)
    }

    // MARK: - Debug hooks

    func debugSubmit() -> Bool { submit() }
    var debugTextField: InputTextField { textField }
    var debugSubmitButton: NSButton { submitButton }
}

enum JournalCollectionCreationResult {
    case created(JournalCollection)
    case failure(String)
}

/// Compact optional collection selector used when creating a new entry.
/// The first option leaves the entry unassigned; active collections follow.
/// The popup menu also offers an inline "新建合集" form so a collection can
/// be created and selected without leaving the current log page.
final class JournalCollectionPicker: NSView {
    let label = JournalUI.singleLineLabel("合集", font: Typography.sheetHint, color: Palette.inkSecondary)
    let popup = SheetPopupButton(frame: .zero)
    let creatorBar = JournalEntryInputBar()
    let cancelCreateButton = PillButton(title: "取消")
    let createErrorLabel = JournalUI.wrappingLabel(
        "",
        font: Typography.sheetHint,
        color: Palette.danger
    )
    private(set) var activeCollections: [JournalCollection] = []
    private(set) var selectedCollectionID: UUID?
    private(set) var isCreating = false
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }

    var onRequestLayout: (() -> Void)?
    var onCollectionCreated: ((JournalCollection) -> Void)?
    private var createCollection: ((String) -> JournalCollectionCreationResult)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        popup.appearance = NSAppearance(named: .aqua)
        popup.target = self
        popup.action = #selector(changed)
        popup.setAccessibilityLabel("选择合集")
        popup.trailingItemTitle = "＋ 新建合集"
        popup.onTrailingAction = { [weak self] in self?.beginCreatingCollection() }
        label.setAccessibilityLabel("合集")
        addSubview(label)
        addSubview(popup)

        creatorBar.placeholder = "新合集名称"
        creatorBar.submitButton.titleText = "创建"
        creatorBar.passesEmptyToCommit = true
        creatorBar.onCommit = { [weak self] raw in
            self?.commitCreation(raw) ?? false
        }
        creatorBar.onTextChanged = { [weak self] _ in
            self?.clearCreationErrorIfNeeded()
        }
        creatorBar.onCancel = { [weak self] in
            self?.cancelCreatingCollection()
        }
        creatorBar.isHidden = true
        addSubview(creatorBar)

        cancelCreateButton.appearance = NSAppearance(named: .aqua)
        cancelCreateButton.target = self
        cancelCreateButton.action = #selector(cancelCreationPressed)
        cancelCreateButton.isHidden = true
        addSubview(cancelCreateButton)

        createErrorLabel.maximumNumberOfLines = 0
        createErrorLabel.lineBreakMode = .byWordWrapping
        createErrorLabel.isHidden = true
        addSubview(createErrorLabel)

        refresh(collections: [])
        applyWritableState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        popup.isEnabled = isWritable
        creatorBar.isWritable = isWritable
        cancelCreateButton.isEnabled = isWritable
        if !isWritable, isCreating {
            cancelCreatingCollection()
        }
        updatePopupTooltip()
    }

    func configureCollectionCreation(store: BulletJournalStore) {
        createCollection = { [weak store] raw in
            guard let store else { return .failure("保存失败") }
            guard store.isWritable else {
                return .failure(store.writeProtection?.title ?? "数据写保护中")
            }
            if let issue = JournalValidation.collectionNameIssue(raw, in: store.collections) {
                return .failure(issue)
            }
            guard let created = store.addCollection(name: raw) else {
                return .failure(store.lastSaveError ?? "创建合集失败")
            }
            return .created(created)
        }
    }

    func refresh(collections: [JournalCollection]) {
        activeCollections = collections.filter { !$0.isArchived }
        popup.removeAllItems()
        popup.addItem(withTitle: "不加入合集")
        for collection in activeCollections {
            popup.addItem(withTitle: collection.name)
        }
        selectCollection(id: selectedCollectionID)
        updatePopupTooltip()
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private func updatePopupTooltip() {
        guard isWritable else {
            popup.toolTip = "数据写保护中，暂不可新建合集或记录条目"
            return
        }
        popup.toolTip = activeCollections.isEmpty
            ? "还没有合集；点击可在菜单中「新建合集」"
            : "可选：把这条新记录引用加入一个合集；也可新建合集"
    }

    func selectCollection(id: UUID?) {
        if let id, let index = activeCollections.firstIndex(where: { $0.id == id }) {
            selectedCollectionID = id
            popup.selectItem(at: index + 1)
        } else {
            selectedCollectionID = nil
            popup.selectItem(at: 0)
        }
        updatePopupTooltip()
    }

    @objc private func changed() {
        guard isWritable else { return }
        let index = popup.selectedIndex
        if index > 0, activeCollections.indices.contains(index - 1) {
            selectedCollectionID = activeCollections[index - 1].id
        } else {
            selectedCollectionID = nil
        }
    }

    // MARK: - Inline collection creation

    func beginCreatingCollection() {
        guard isWritable else { return }
        guard !isCreating else {
            creatorBar.focus()
            return
        }
        isCreating = true
        creatorBar.textField.stringValue = ""
        createErrorLabel.stringValue = ""
        setCreationViewsHidden(false)
        needsLayout = true
        onRequestLayout?()
        creatorBar.needsLayout = true
        creatorBar.layoutSubtreeIfNeeded()
        creatorBar.focus()
    }

    func cancelCreatingCollection() {
        guard isCreating else { return }
        isCreating = false
        creatorBar.textField.stringValue = ""
        createErrorLabel.stringValue = ""
        setCreationViewsHidden(true)
        needsLayout = true
        onRequestLayout?()
    }

    @objc private func cancelCreationPressed() {
        cancelCreatingCollection()
    }

    private func setCreationViewsHidden(_ hidden: Bool) {
        creatorBar.isHidden = hidden
        cancelCreateButton.isHidden = hidden
        createErrorLabel.isHidden = hidden || createErrorLabel.stringValue.isEmpty
        if hidden {
            creatorBar.frame = .zero
            cancelCreateButton.frame = .zero
            createErrorLabel.frame = .zero
        }
    }

    private func clearCreationErrorIfNeeded() {
        guard !createErrorLabel.stringValue.isEmpty else { return }
        createErrorLabel.stringValue = ""
        createErrorLabel.isHidden = true
        needsLayout = true
        onRequestLayout?()
    }

    private func commitCreation(_ raw: String) -> Bool {
        guard isWritable else { return false }
        guard let createCollection else {
            createErrorLabel.stringValue = "当前无法创建合集"
            createErrorLabel.isHidden = false
            needsLayout = true
            onRequestLayout?()
            return false
        }
        switch createCollection(raw) {
        case .failure(let message):
            createErrorLabel.stringValue = message
            createErrorLabel.isHidden = false
            needsLayout = true
            onRequestLayout?()
            return false
        case .created(let collection):
            if !activeCollections.contains(where: { $0.id == collection.id }) {
                activeCollections.append(collection)
                popup.addItem(withTitle: collection.name)
            }
            selectCollection(id: collection.id)
            isCreating = false
            createErrorLabel.stringValue = ""
            setCreationViewsHidden(true)
            needsLayout = true
            onCollectionCreated?(collection)
            onRequestLayout?()
            return true
        }
    }

    func applyTypographyChange() {
        label.font = Typography.sheetHint
        popup.invalidateIntrinsicContentSize()
        createErrorLabel.font = Typography.sheetHint
        creatorBar.applyTypographyChange()
        cancelCreateButton.invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    /// Lays out the selector (and its expanded inline creation form) inside
    /// `maxWidth` and returns the size the parent should assign to this view.
    func updateLayout(maxWidth: CGFloat) -> NSSize {
        let limit = max(80, maxWidth)
        let labelFont = Typography.sheetHint
        label.font = labelFont
        let cellW = ceil(label.cell?.cellSize.width ?? 0)
        let labelW = max(ceil(Draw.textSize("合集", font: labelFont).width) + 2, cellW + 2)
        let labelH = ceil(Typography.lineHeight(labelFont)) + 1
        let gap = Typography.spacing(6)
        let available = max(40, limit - labelW - gap)
        let desired = ceil(popup.intrinsicContentSize.width)
        let popupW = min(max(Typography.spacing(92), desired), available)
        let popupH = max(Typography.spacing(26), SheetPopupButton.fieldHeight)
        let height = max(labelH, popupH)
        label.frame = NSRect(
            x: 0,
            y: (height - labelH) / 2,
            width: labelW,
            height: labelH
        )
        popup.frame = NSRect(
            x: labelW + gap,
            y: (height - popupH) / 2,
            width: popupW,
            height: popupH
        )
        let baseWidth = labelW + gap + popupW
        guard isCreating else {
            return NSSize(width: baseWidth, height: height)
        }

        createErrorLabel.font = Typography.sheetHint
        let createTop = height + Typography.spacing(8)
        let barH = JournalEntryInputBar.preferredHeight()
        creatorBar.frame = NSRect(x: 0, y: createTop, width: limit, height: barH)
        creatorBar.needsLayout = true
        creatorBar.layoutSubtreeIfNeeded()
        var cursorY = creatorBar.frame.maxY + Typography.spacing(5)
        let errorText = createErrorLabel.stringValue
        if !errorText.isEmpty {
            let errH = max(
                ceil(Typography.lineHeight(Typography.sheetHint)),
                JournalUI.wrappedHeight(errorText, font: Typography.sheetHint, width: limit)
            )
            createErrorLabel.isHidden = false
            createErrorLabel.frame = NSRect(x: 0, y: cursorY, width: limit, height: errH)
            cursorY += errH + Typography.spacing(4)
        } else {
            createErrorLabel.frame = .zero
        }
        let cancelSize = cancelCreateButton.intrinsicContentSize
        let cancelH = max(Typography.spacing(24), ceil(cancelSize.height))
        let cancelW = min(limit, max(Typography.spacing(48), ceil(cancelSize.width)))
        cancelCreateButton.frame = NSRect(x: 0, y: cursorY, width: cancelW, height: cancelH)
        cursorY += cancelH
        return NSSize(width: limit, height: cursorY)
    }

    // MARK: - Debug hooks

    var debugPopup: SheetPopupButton { popup }
    var debugLabel: NSTextField { label }
    var debugSelectedCollectionID: UUID? { selectedCollectionID }
    var debugIsCreating: Bool { isCreating }
    var debugCreatorBar: JournalEntryInputBar { creatorBar }
    var debugCancelCreateButton: NSButton { cancelCreateButton }
    var debugCreateErrorLabel: NSTextField { createErrorLabel }
    var debugTrailingItemTitle: String? { popup.trailingItemTitle }
}

/// Optional "归属事件" selector for tasks. The first option leaves the task
/// independent; every existing event follows, labelled with its location.
final class JournalEventPicker: NSView {
    let label = JournalUI.singleLineLabel("归属事件", font: Typography.sheetHint, color: Palette.inkSecondary)
    let popup = SheetPopupButton(frame: .zero)
    var isWritable: Bool = true {
        didSet {
            popup.isEnabled = isWritable
            updatePopupTooltip()
        }
    }
    private(set) var events: [JournalEventOption] = []
    private(set) var selectedEventID: UUID?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        popup.appearance = NSAppearance(named: .aqua)
        popup.target = self
        popup.action = #selector(changed)
        popup.setAccessibilityLabel("归属事件")
        label.setAccessibilityLabel("归属事件")
        addSubview(label)
        addSubview(popup)
        refresh(events: [])
        popup.isEnabled = isWritable
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh(events: [JournalEventOption]) {
        self.events = events
        popup.removeAllItems()
        popup.addItem(withTitle: "不归属事件")
        for event in events {
            popup.addItem(withTitle: event.title)
        }
        if let id = selectedEventID, let index = events.firstIndex(where: { $0.id == id }) {
            popup.selectItem(at: index + 1)
        } else {
            selectedEventID = nil
            popup.selectItem(at: 0)
        }
        updatePopupTooltip()
        needsLayout = true
        needsDisplay = true
    }

    private func updatePopupTooltip() {
        guard isWritable else {
            popup.toolTip = "数据写保护中，暂不可修改任务归属"
            return
        }
        popup.toolTip = events.isEmpty
            ? "还没有事件；先用 ○ 记录一个事件，再把任务归到它下面"
            : "可选：把这条任务归到某个事件下面，或选择不归属事件"
    }

    func selectEvent(id: UUID?) {
        if let id, let index = events.firstIndex(where: { $0.id == id }) {
            selectedEventID = id
            popup.selectItem(at: index + 1)
        } else {
            selectedEventID = nil
            popup.selectItem(at: 0)
        }
    }

    @objc private func changed() {
        guard isWritable else { return }
        let index = popup.selectedIndex
        if index > 0, events.indices.contains(index - 1) {
            selectedEventID = events[index - 1].id
        } else {
            selectedEventID = nil
        }
    }

    func applyTypographyChange() {
        label.font = Typography.sheetHint
        popup.invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    func updateLayout(maxWidth: CGFloat) -> NSSize {
        let limit = max(80, maxWidth)
        let labelFont = Typography.sheetHint
        label.font = labelFont
        let cellW = ceil(label.cell?.cellSize.width ?? 0)
        let labelW = max(
            ceil(Draw.textSize("归属事件", font: labelFont).width) + 2,
            cellW + 2
        )
        let labelH = ceil(Typography.lineHeight(labelFont)) + 1
        let gap = Typography.spacing(6)
        let popupH = max(Typography.spacing(26), SheetPopupButton.fieldHeight)
        let desired = ceil(popup.intrinsicContentSize.width)
        let inlineAvailable = limit - labelW - gap
        let needsStack = desired > inlineAvailable
        if needsStack {
            // At compact widths put the label above the full-width popup so
            // longer event titles (with dates) still fit without clipping.
            let popupW = min(max(40, desired), limit)
            let stackGap = Typography.spacing(4)
            label.frame = NSRect(x: 0, y: 0, width: labelW, height: labelH)
            popup.frame = NSRect(
                x: 0,
                y: labelH + stackGap,
                width: popupW,
                height: popupH
            )
            return NSSize(width: max(labelW, popupW), height: labelH + stackGap + popupH)
        }
        let popupW = max(Typography.spacing(100), desired)
        let height = max(labelH, popupH)
        label.frame = NSRect(x: 0, y: (height - labelH) / 2, width: labelW, height: labelH)
        popup.frame = NSRect(
            x: labelW + gap,
            y: (height - popupH) / 2,
            width: min(popupW, max(40, inlineAvailable)),
            height: popupH
        )
        return NSSize(width: labelW + gap + min(popupW, max(40, inlineAvailable)), height: height)
    }

    var debugPopup: SheetPopupButton { popup }
    var debugLabel: NSTextField { label }
    var debugSelectedEventID: UUID? { selectedEventID }
    var debugEventCount: Int { events.count }
}

/// Symbol/type selector + rapid-log input bar shared by daily, monthly and
/// collection pages. Prefixes in the text override the selected type.
final class JournalRapidLogPanel: NSView {
    let kindButtons: [PillButton]
    let kindHintLabel = JournalUI.wrappingLabel(
        "",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let recordDateLabel = JournalUI.singleLineLabel(
        "记录日期",
        font: Typography.sheetHint,
        color: Palette.inkSecondary
    )
    let recordDatePicker = NSDatePicker()
    let collectionPicker = JournalCollectionPicker()
    let eventPicker = JournalEventPicker()
    let inputBar = JournalEntryInputBar()
    var onSubmit: ((RapidLogInput) -> Bool)?
    var onRequestLayout: (() -> Void)?
    var onCollectionCreated: ((JournalCollection) -> Void)?
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }
    private(set) var selectedKind: JournalEntryKind = .task
    let showsRecordDate: Bool
    private var recordCalendar: Calendar = .weeklyPlan()
    private(set) var selectedRecordDate: LocalDate

    override var isFlipped: Bool { true }

    static func explanation(for kind: JournalEntryKind) -> String {
        switch kind {
        case .task:
            return "任务：要做的事，可完成、取消、迁移或计划"
        case .event:
            return "事件：安排在特定日期发生，任务可归其下"
        case .note:
            return "笔记：想法或信息，只记录，不追踪完成"
        }
    }

    init(
        placeholder: String = "写下一件事、事件或笔记…",
        showsRecordDate: Bool = false,
        calendar: Calendar = .weeklyPlan(),
        initialDate: LocalDate? = nil
    ) {
        let titles = ["• 任务", "○ 事件", "– 笔记"]
        kindButtons = titles.map { PillButton(title: $0) }
        self.showsRecordDate = showsRecordDate
        self.recordCalendar = calendar
        self.selectedRecordDate = initialDate ?? LocalDate(date: Date(), calendar: calendar)
        super.init(frame: .zero)
        inputBar.placeholder = placeholder

        recordDateLabel.setAccessibilityLabel("记录日期")
        addSubview(recordDateLabel)

        recordDatePicker.datePickerStyle = .textFieldAndStepper
        recordDatePicker.datePickerMode = .single
        recordDatePicker.datePickerElements = [.yearMonthDay]
        recordDatePicker.locale = Locale(identifier: "en_GB")
        recordDatePicker.calendar = calendar
        recordDatePicker.timeZone = calendar.timeZone
        recordDatePicker.font = Typography.editorField
        recordDatePicker.appearance = NSAppearance(named: .aqua)
        recordDatePicker.dateValue = selectedRecordDate.date(in: calendar)
        recordDatePicker.target = self
        recordDatePicker.action = #selector(recordDateChanged)
        recordDatePicker.setAccessibilityLabel("记录日期")
        recordDatePicker.toolTip = "选择这条任务/事件的记录日期（默认当前查看的日期）"
        addSubview(recordDatePicker)

        collectionPicker.setAccessibilityLabel("条目合集")
        collectionPicker.onRequestLayout = { [weak self] in
            self?.needsLayout = true
            self?.onRequestLayout?()
        }
        collectionPicker.onCollectionCreated = { [weak self] collection in
            self?.onCollectionCreated?(collection)
        }
        addSubview(collectionPicker)

        eventPicker.setAccessibilityLabel("归属事件")
        addSubview(eventPicker)

        for (index, button) in kindButtons.enumerated() {
            button.appearance = NSAppearance(named: .aqua)
            button.tag = index
            button.target = self
            button.action = #selector(kindPressed(_:))
            button.toolTip = ["默认记录为任务（•）", "默认记录为事件（○）", "默认记录为笔记（–）"][index]
            addSubview(button)
        }
        kindHintLabel.setAccessibilityLabel("条目类型说明")
        addSubview(kindHintLabel)
        inputBar.onCommit = { [weak self] raw in
            guard let self, self.isWritable else { return false }
            guard let parsed = RapidLogParser.parse(raw, defaultKind: self.selectedKind) else {
                return false
            }
            return self.onSubmit?(parsed) ?? false
        }
        addSubview(inputBar)
        updateKindButtons()
        updateKindHint()
        updateRecordDateVisibility()
        updateEventVisibility()
        applyWritableState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        inputBar.isWritable = isWritable
        for button in kindButtons { button.isEnabled = isWritable }
        recordDatePicker.isEnabled = isWritable
        collectionPicker.isWritable = isWritable
        eventPicker.isWritable = isWritable
    }

    private func updateKindButtons() {
        for (index, button) in kindButtons.enumerated() {
            button.isActivePage = index == kindIndex(selectedKind)
        }
    }

    private func updateKindHint() {
        kindHintLabel.font = Typography.sheetHint
        kindHintLabel.textColor = Palette.inkTertiary
        kindHintLabel.stringValue = Self.explanation(for: selectedKind)
    }

    private func updateRecordDateVisibility() {
        let visible = showsRecordDate && selectedKind != .note
        recordDateLabel.isHidden = !visible
        recordDatePicker.isHidden = !visible
        if !visible {
            recordDateLabel.frame = .zero
            recordDatePicker.frame = .zero
        }
    }

    private func updateEventVisibility() {
        let visible = selectedKind == .task
        eventPicker.isHidden = !visible
        if !visible {
            eventPicker.frame = .zero
        }
    }

    private func kindIndex(_ kind: JournalEntryKind) -> Int {
        switch kind {
        case .task: return 0
        case .event: return 1
        case .note: return 2
        }
    }

    // MARK: - Date & collection selection

    func configureRecordDate(calendar: Calendar, date: LocalDate) {
        recordCalendar = calendar
        recordDatePicker.calendar = calendar
        recordDatePicker.timeZone = calendar.timeZone
        setRecordDate(date)
    }

    func setRecordDate(_ date: LocalDate) {
        selectedRecordDate = date
        recordDatePicker.dateValue = date.date(in: recordCalendar)
    }

    /// The date chosen for task/event entries on pages that expose the date
    /// selector; nil means the page's own current date/location is used.
    var recordDateForSubmission: LocalDate? {
        guard showsRecordDate, selectedKind != .note else { return nil }
        return selectedRecordDate
    }

    var selectedCollectionID: UUID? {
        collectionPicker.selectedCollectionID
    }

    func configureCollectionCreation(store: BulletJournalStore) {
        collectionPicker.configureCollectionCreation(store: store)
    }

    func refreshCollections(_ collections: [JournalCollection]) {
        collectionPicker.refresh(collections: collections)
        needsLayout = true
    }

    func selectCollection(id: UUID?) {
        collectionPicker.selectCollection(id: id)
    }

    var selectedEventID: UUID? {
        selectedKind == .task ? eventPicker.selectedEventID : nil
    }

    func selectEvent(id: UUID?) {
        eventPicker.selectEvent(id: id)
    }

    func refreshEvents(store: BulletJournalStore) {
        eventPicker.refresh(events: JournalDetailText.eventOptions(for: store))
        needsLayout = true
    }

    @objc private func recordDateChanged() {
        guard isWritable else { return }
        selectedRecordDate = LocalDate(date: recordDatePicker.dateValue, calendar: recordCalendar)
    }

    @objc private func kindPressed(_ sender: NSButton) {
        guard isWritable, sender.tag >= 0, sender.tag < JournalEntryKind.allCases.count else { return }
        selectedKind = JournalEntryKind.allCases[sender.tag]
        updateKindButtons()
        updateKindHint()
        updateRecordDateVisibility()
        updateEventVisibility()
        needsLayout = true
        onRequestLayout?()
    }

    func applyTypographyChange() {
        for button in kindButtons { button.invalidateIntrinsicContentSize() }
        updateKindHint()
        recordDateLabel.font = Typography.sheetHint
        recordDatePicker.font = Typography.editorField
        recordDatePicker.invalidateIntrinsicContentSize()
        collectionPicker.applyTypographyChange()
        eventPicker.applyTypographyChange()
        inputBar.applyTypographyChange()
        needsLayout = true
    }

    /// Lays out the selector row, its dynamic explanation, optional record
    /// date / collection selectors, and input bar; returns required height.
    func updateLayout(width: CGFloat) -> CGFloat {
        let top = Typography.spacing(2)
        let buttonsBottom = JournalUI.flowButtons(
            kindButtons,
            x: 0,
            startY: top,
            maxWidth: width
        )
        updateKindHint()
        let hintText = kindHintLabel.stringValue
        let inlineGap = Typography.spacing(10)
        let singleRow = kindButtons.allSatisfy { abs($0.frame.minY - kindButtons[0].frame.minY) < 0.5 }
        let buttonsMaxX = kindButtons.map { $0.frame.maxX }.max() ?? 0
        let inlineWidth = width - buttonsMaxX - inlineGap
        let oneLineWidth = ceil(Draw.textSize(hintText, font: Typography.sheetHint).width)
            + Typography.spacing(6)
        var hintBottom: CGFloat
        if singleRow, inlineWidth >= oneLineWidth {
            // Wide windows keep the explanatory line beside the selectors.
            let rowTop = kindButtons.map { $0.frame.minY }.min() ?? top
            let rowBottom = kindButtons.map { $0.frame.maxY }.max() ?? buttonsBottom
            let h = JournalUI.wrappedHeight(hintText, font: Typography.sheetHint, width: inlineWidth)
            let y = rowTop + max(0, (rowBottom - rowTop - h) / 2)
            kindHintLabel.frame = NSRect(
                x: buttonsMaxX + inlineGap,
                y: y,
                width: inlineWidth,
                height: h
            )
            hintBottom = max(buttonsBottom, kindHintLabel.frame.maxY)
        } else {
            // At compact widths it moves to its own full-width line below.
            let h = max(
                ceil(Typography.lineHeight(Typography.sheetHint)),
                JournalUI.wrappedHeight(hintText, font: Typography.sheetHint, width: width)
            )
            kindHintLabel.frame = NSRect(
                x: 0,
                y: buttonsBottom + Typography.spacing(4),
                width: width,
                height: h
            )
            hintBottom = kindHintLabel.frame.maxY
        }

        // Meta row: optional record date + collection selector.
        let metaTop = hintBottom + Typography.spacing(8)
        let metaGap = Typography.spacing(10)
        let dateVisible = showsRecordDate && selectedKind != .note
        updateRecordDateVisibility()
        var metaBottom = metaTop
        if dateVisible {
            recordDateLabel.font = Typography.sheetHint
            recordDatePicker.font = Typography.editorField
            let dateCellW = ceil(recordDateLabel.cell?.cellSize.width ?? 0)
            let dateLabelW = max(
                ceil(Draw.textSize("记录日期", font: Typography.sheetHint).width) + 2,
                dateCellW + 2
            )
            let dateLabelH = ceil(Typography.lineHeight(Typography.sheetHint)) + 1
            let pickerIntrinsic = recordDatePicker.intrinsicContentSize
            let pickerH = max(SheetPopupButton.fieldHeight, ceil(pickerIntrinsic.height))
            let maxPickerW = max(80, width - dateLabelW - Typography.spacing(6))
            let pickerW = min(max(Typography.spacing(116), ceil(pickerIntrinsic.width)), maxPickerW)
            let dateUnitW = dateLabelW + Typography.spacing(6) + pickerW
            let dateRowH = max(dateLabelH, pickerH)
            let remaining = width - dateUnitW - metaGap
            let collectionFullSize = collectionPicker.updateLayout(maxWidth: width)
            if !collectionPicker.isCreating, collectionFullSize.width <= remaining + 0.5 {
                recordDateLabel.frame = NSRect(
                    x: 0,
                    y: metaTop + (dateRowH - dateLabelH) / 2,
                    width: dateLabelW,
                    height: dateLabelH
                )
                recordDatePicker.frame = NSRect(
                    x: dateLabelW + Typography.spacing(6),
                    y: metaTop + (dateRowH - pickerH) / 2,
                    width: pickerW,
                    height: pickerH
                )
                collectionPicker.frame = NSRect(
                    x: dateUnitW + metaGap,
                    y: metaTop + (dateRowH - collectionFullSize.height) / 2,
                    width: collectionFullSize.width,
                    height: collectionFullSize.height
                )
                metaBottom = metaTop + max(dateRowH, collectionFullSize.height)
            } else {
                recordDateLabel.frame = NSRect(
                    x: 0,
                    y: metaTop + (dateRowH - dateLabelH) / 2,
                    width: dateLabelW,
                    height: dateLabelH
                )
                recordDatePicker.frame = NSRect(
                    x: dateLabelW + Typography.spacing(6),
                    y: metaTop + (dateRowH - pickerH) / 2,
                    width: pickerW,
                    height: pickerH
                )
                let collectionTop = metaTop + dateRowH + Typography.spacing(6)
                collectionPicker.frame = NSRect(
                    x: 0,
                    y: collectionTop,
                    width: collectionPicker.isCreating ? width : collectionFullSize.width,
                    height: collectionFullSize.height
                )
                metaBottom = collectionTop + collectionFullSize.height
            }
        } else {
            let collectionSize = collectionPicker.updateLayout(maxWidth: width)
            collectionPicker.frame = NSRect(
                x: 0,
                y: metaTop,
                width: collectionSize.width,
                height: collectionSize.height
            )
            metaBottom = metaTop + collectionSize.height
        }

        updateEventVisibility()
        if selectedKind == .task {
            let eventSize = eventPicker.updateLayout(maxWidth: width)
            let eventGap = Typography.spacing(10)
            let canShareWithCollection = !collectionPicker.isCreating
                && collectionPicker.frame.maxX + eventGap + eventSize.width <= width + 0.5
            if canShareWithCollection {
                let eventTop = collectionPicker.frame.minY
                    + max(0, (collectionPicker.frame.height - eventSize.height) / 2)
                eventPicker.frame = NSRect(
                    x: collectionPicker.frame.maxX + eventGap,
                    y: eventTop,
                    width: eventSize.width,
                    height: eventSize.height
                )
                metaBottom = max(metaBottom, eventPicker.frame.maxY)
            } else {
                let eventTop = metaBottom + Typography.spacing(6)
                eventPicker.frame = NSRect(
                    x: 0,
                    y: eventTop,
                    width: eventSize.width,
                    height: eventSize.height
                )
                metaBottom = eventTop + eventSize.height
            }
        } else {
            eventPicker.frame = .zero
        }

        let barY = metaBottom + Typography.spacing(8)
        inputBar.frame = NSRect(
            x: 0,
            y: barY,
            width: width,
            height: JournalEntryInputBar.preferredHeight()
        )
        inputBar.needsLayout = true
        inputBar.layoutSubtreeIfNeeded()
        return inputBar.frame.maxY + Typography.spacing(2)
    }

    func focusInput() {
        guard isWritable else { return }
        inputBar.focus()
    }

    var debugInputBar: JournalEntryInputBar { inputBar }
    var debugKindHintLabel: NSTextField { kindHintLabel }
    var debugRecordDateLabel: NSTextField { recordDateLabel }
    var debugRecordDatePicker: NSDatePicker { recordDatePicker }
    var debugCollectionPicker: JournalCollectionPicker { collectionPicker }
    var debugEventPicker: JournalEventPicker { eventPicker }
    var debugSelectedEventID: UUID? { selectedEventID }
    var debugRecordDateForSubmission: LocalDate? { recordDateForSubmission }
}
