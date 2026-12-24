import AppKit
import DeskTodoCore

/// One month card in the Future Log, holding a compact input and its rows.
final class FutureMonthSectionView: NSView {
    let month: JournalMonth
    let store: BulletJournalStore

    var onAdd: ((JournalMonth, RapidLogInput, UUID?, UUID?) -> Bool)?
    var onComplete: ((UUID) -> Void)?
    var onReopen: ((UUID) -> Void)?
    var onCancel: ((UUID) -> Void)?
    var onEditCommit: ((UUID, String) -> Bool)?
    var onDelete: ((UUID) -> Void)?
    var onMigrate: ((UUID) -> Void)?
    var onPlan: ((UUID) -> Void)?
    var onAddToCollection: ((UUID) -> Void)?
    var onAssignEvent: ((UUID) -> Void)?
    var onMove: ((UUID) -> Void)?
    var onCollectionCreated: (() -> Void)?
    var onRequestLayout: (() -> Void)?

    let titleLabel = JournalUI.wrappingLabel(font: Typography.weekRange, color: Palette.ink)
    let countLabel = JournalUI.singleLineLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let emptyLabel = JournalUI.wrappingLabel(
        "这个月还没有安排。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let inputBar = JournalEntryInputBar()
    let collectionPicker = JournalCollectionPicker()
    let eventPicker = JournalEventPicker()
    private(set) var rows: [JournalEntryRowView] = []
    private var titleFrame: NSRect = .zero
    private weak var inlinePalette: JournalInlinePalette?
    private var paletteAnchorEntryID: UUID?

    override var isFlipped: Bool { true }

    init(month: JournalMonth, store: BulletJournalStore) {
        self.month = month
        self.store = store
        super.init(frame: .zero)
        titleLabel.stringValue = month.title
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        addSubview(titleLabel)
        addSubview(countLabel)
        addSubview(emptyLabel)
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.lineBreakMode = .byWordWrapping
        inputBar.placeholder = "在 \(month.title) 记录…"
        inputBar.submitButton.titleText = "添加到本月"
        inputBar.onCommit = { [weak self] raw in
            guard let self, self.store.isWritable else { return false }
            guard let parsed = RapidLogParser.parse(raw, defaultKind: .task) else { return false }
            let eventID = parsed.kind == .task ? self.eventPicker.selectedEventID : nil
            return self.onAdd?(
                self.month,
                parsed,
                self.collectionPicker.selectedCollectionID,
                eventID
            ) ?? false
        }
        collectionPicker.setAccessibilityLabel("条目合集")
        collectionPicker.configureCollectionCreation(store: store)
        collectionPicker.onRequestLayout = { [weak self] in
            self?.needsLayout = true
            self?.onRequestLayout?()
        }
        collectionPicker.onCollectionCreated = { [weak self] _ in
            self?.onCollectionCreated?()
        }
        addSubview(collectionPicker)
        eventPicker.setAccessibilityLabel("归属事件")
        addSubview(eventPicker)
        addSubview(inputBar)
        refreshCollections()
        rebuildRows()
        applyWritableState()
    }

    func applyWritableState() {
        let writable = store.isWritable
        inputBar.isWritable = writable
        collectionPicker.isWritable = writable
        eventPicker.isWritable = writable
        for row in rows { row.isWritable = writable }
    }

    func refreshCollections() {
        collectionPicker.refresh(collections: store.collections)
        refreshEvents()
        applyWritableState()
        needsLayout = true
    }

    func setInlinePalette(_ palette: JournalInlinePalette?, anchorEntryID: UUID?) {
        if inlinePalette !== palette {
            inlinePalette?.removeFromSuperview()
            inlinePalette = palette
            if let palette {
                addSubview(palette)
            }
        }
        paletteAnchorEntryID = anchorEntryID
    }

    func refreshEvents() {
        eventPicker.refresh(events: JournalDetailText.eventOptions(for: store))
        needsLayout = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        refreshEvents()
        let entries = store.futureEntries(in: month)
        for entry in entries {
            let row = JournalEntryRowView(
                entry: entry,
                extraDetail: JournalDetailText.make(for: entry, store: store),
                showsCollectionAction: true
            )
            row.isWritable = store.isWritable
            row.onComplete = { [weak self] id in self?.onComplete?(id) }
            row.onReopen = { [weak self] id in self?.onReopen?(id) }
            row.onCancel = { [weak self] id in self?.onCancel?(id) }
            row.onEditCommit = { [weak self] id, text in self?.onEditCommit?(id, text) ?? false }
            row.onDelete = { [weak self] id in self?.onDelete?(id) }
            row.onMigrate = { [weak self] id in self?.onMigrate?(id) }
            row.onPlan = { [weak self] id in self?.onPlan?(id) }
            row.onAddToCollection = { [weak self] id in self?.onAddToCollection?(id) }
            row.onAssignEvent = { [weak self] id in self?.onAssignEvent?(id) }
            row.onMove = { [weak self] id in self?.onMove?(id) }
            row.onRequestLayout = { [weak self] in self?.onRequestLayout?() }
            addSubview(row)
            rows.append(row)
        }
        countLabel.stringValue = entries.isEmpty ? "" : "\(entries.count) 条"
        emptyLabel.isHidden = !entries.isEmpty
        applyWritableState()
        needsLayout = true
    }

    func applyTypographyChange() {
        titleLabel.font = Typography.weekRange
        countLabel.font = Typography.sheetHint
        emptyLabel.font = Typography.sheetHint
        collectionPicker.applyTypographyChange()
        eventPicker.applyTypographyChange()
        inputBar.applyTypographyChange()
        needsDisplay = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let pad = Typography.spacing(10)
        let inner = max(60, width - pad * 2)
        var y = pad
        let countSize = Draw.textSize(countLabel.stringValue, font: Typography.sheetHint)
        let countWidth = countLabel.stringValue.isEmpty
            ? 0
            : min(inner, ceil(countSize.width) + Typography.spacing(8) + 4)
        let titleWidth = max(40, inner - countWidth - (countWidth > 0 ? Typography.spacing(8) : 0))
        let titleH = max(
            ceil(Typography.lineHeight(Typography.weekRange)),
            JournalUI.wrappedHeight(month.title, font: Typography.weekRange, width: titleWidth)
        )
        titleFrame = NSRect(x: pad, y: y, width: titleWidth, height: titleH + 4)
        titleLabel.frame = titleFrame
        if countWidth > 0 {
            countLabel.isHidden = false
            countLabel.frame = NSRect(
                x: max(pad, width - pad - countWidth),
                y: y + max(0, (titleH - countSize.height) / 2),
                width: countWidth,
                height: ceil(countSize.height) + 4
            )
        } else {
            countLabel.isHidden = true
            countLabel.frame = .zero
        }
        let titleRowHeight = max(titleFrame.height, countLabel.isHidden ? 0 : countLabel.frame.height)
        y += titleRowHeight + Typography.spacing(6)
        if rows.isEmpty {
            emptyLabel.font = Typography.sheetHint
            let h = max(
                ceil(Typography.lineHeight(Typography.sheetHint)),
                JournalUI.wrappedHeight(emptyLabel.stringValue, font: Typography.sheetHint, width: inner)
            )
            emptyLabel.frame = NSRect(x: pad, y: y, width: inner, height: h + 4)
            y += h + 4 + Typography.spacing(8)
        } else {
            emptyLabel.frame = .zero
            for row in rows {
                let h = row.updateLayout(width: inner)
                row.frame = NSRect(x: pad, y: y, width: inner, height: h)
                y += h
                if let inlinePalette, row.entry.id == paletteAnchorEntryID {
                    y += Typography.spacing(4)
                    let paletteHeight = inlinePalette.updateLayout(width: inner)
                    inlinePalette.frame = NSRect(x: pad, y: y, width: inner, height: paletteHeight)
                    y += paletteHeight + Typography.spacing(7)
                } else {
                    y += Typography.spacing(7)
                }
            }
            y += Typography.spacing(2)
        }
        let pickerTop = y
        let pickerSize = collectionPicker.updateLayout(maxWidth: inner)
        collectionPicker.frame = NSRect(x: pad, y: pickerTop, width: pickerSize.width, height: pickerSize.height)
        var pickerBottom = pickerTop + pickerSize.height
        let eventSize = eventPicker.updateLayout(maxWidth: inner)
        let eventGap = Typography.spacing(10)
        if !collectionPicker.isCreating,
           pickerSize.width + eventGap + eventSize.width <= inner + 0.5 {
            let eventX = pad + pickerSize.width + eventGap
            let eventY = pickerTop + max(0, (pickerSize.height - eventSize.height) / 2)
            eventPicker.frame = NSRect(x: eventX, y: eventY, width: eventSize.width, height: eventSize.height)
            pickerBottom = max(pickerBottom, eventY + eventSize.height)
        } else {
            let eventY = pickerTop + pickerSize.height + Typography.spacing(6)
            eventPicker.frame = NSRect(x: pad, y: eventY, width: eventSize.width, height: eventSize.height)
            pickerBottom = eventY + eventSize.height
        }
        y = pickerBottom + Typography.spacing(6)
        let barHeight = JournalEntryInputBar.preferredHeight()
        inputBar.frame = NSRect(x: pad, y: y, width: inner, height: barHeight)
        inputBar.needsLayout = true
        inputBar.layoutSubtreeIfNeeded()
        y += barHeight + pad
        frame = NSRect(x: frame.minX, y: frame.minY, width: width, height: y)
        needsDisplay = true
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Draw.fillRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Typography.spacing(12), color: Palette.surface)
        Draw.strokeRoundedRect(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius: Typography.spacing(12),
            color: Palette.hairline,
            lineWidth: 1
        )
        Palette.hairline.setFill()
        NSRect(
            x: Typography.spacing(10),
            y: titleFrame.maxY + Typography.spacing(3),
            width: max(0, bounds.width - Typography.spacing(20)),
            height: 1
        ).fill()
    }

    var debugRows: [JournalEntryRowView] { rows }
    var debugInputBar: JournalEntryInputBar { inputBar }
    var debugCollectionPicker: JournalCollectionPicker { collectionPicker }
    var debugEventPicker: JournalEventPicker { eventPicker }
}

/// Future Log: six upcoming month cards. Entries can be added directly in any
/// month and moved into the monthly log or a daily log without duplication.
final class FutureLogView: NSView, JournalDocumentPage {
    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var anchorMonth: JournalMonth

    var onRequestLayout: (() -> Void)?
    var confirmDelete: ((JournalEntry) -> Bool)?

    let pageTitleLabel = JournalUI.singleLineLabel("未来日志", font: Typography.sheetTitle, color: Palette.ink)
    let legendLabel = JournalUI.wrappingLabel(
        "按月份安排将来的任务、事件和笔记；用「移到」可把到期的条目移入某天或月日志。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let rangeLabel = JournalUI.wrappingLabel(font: Typography.weekRange, color: Palette.ink)
    let prevButton = PillButton(title: "‹ 前六个月")
    let currentButton = PillButton(title: "回到本月")
    let nextButton = PillButton(title: "后六个月 ›")
    let feedbackLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.danger)
    private(set) var sections: [FutureMonthSectionView] = []
    private(set) var palette: JournalInlinePalette? {
        didSet {
            if oldValue !== palette { oldValue?.removeFromSuperview() }
        }
    }
    private var paletteAnchorEntryID: UUID?

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "journal-future" }

    init(store: BulletJournalStore, calendar: Calendar = .weeklyPlan(), anchorMonth: JournalMonth? = nil) {
        self.store = store
        self.calendar = calendar
        self.anchorMonth = anchorMonth ?? JournalMonth(date: store.today)
        super.init(frame: .zero)
        configureUI()
        rebuildSections()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureUI() {
        for label in [pageTitleLabel, legendLabel, rangeLabel, feedbackLabel] {
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            addSubview(label)
        }
        feedbackLabel.isHidden = true
        for button in [prevButton, currentButton, nextButton] {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            addSubview(button)
        }
        prevButton.action = #selector(previousRange)
        currentButton.action = #selector(goCurrentRange)
        nextButton.action = #selector(nextRange)
    }

    private func monthsInRange() -> [JournalMonth] {
        (0..<6).map { anchorMonth.adding(months: $0, calendar: calendar) }
    }

    private func rebuildSections() {
        sections.forEach { $0.removeFromSuperview() }
        sections.removeAll()
        for month in monthsInRange() {
            let section = FutureMonthSectionView(month: month, store: store)
            section.onAdd = { [weak self] month, input, collectionID, eventID in
                self?.addEntry(
                    month: month,
                    input: input,
                    collectionID: collectionID,
                    eventID: eventID
                ) ?? false
            }
            section.onComplete = { [weak self] id in
                self?.applyMutation({ self?.store.toggleTaskCompletion(id: id) ?? false }, fallback: "无法完成任务")
            }
            section.onReopen = { [weak self] id in
                self?.applyMutation({ self?.store.reopenEntry(id: id) ?? false }, fallback: "无法恢复任务")
            }
            section.onCancel = { [weak self] id in
                self?.applyMutation({ self?.store.cancelEntry(id: id) ?? false }, fallback: "无法取消任务")
            }
            section.onEditCommit = { [weak self] id, text in self?.editEntry(id: id, text: text) ?? false }
            section.onDelete = { [weak self] id in self?.deleteEntry(id: id) }
            section.onMigrate = { [weak self] id in self?.beginPalette(action: .migrate, entryID: id) }
            section.onPlan = { [weak self] id in self?.beginPalette(action: .plan, entryID: id) }
            section.onAddToCollection = { [weak self] id in self?.beginPalette(action: .addToCollection, entryID: id) }
            section.onAssignEvent = { [weak self] id in self?.beginPalette(action: .assignEvent, entryID: id) }
            section.onMove = { [weak self] id in self?.beginPalette(action: .move, entryID: id) }
            section.onCollectionCreated = { [weak self] in
                self?.refreshCollectionsInSections()
            }
            section.onRequestLayout = { [weak self] in self?.onRequestLayout?() }
            addSubview(section)
            sections.append(section)
            section.applyWritableState()
        }
    }

    private func refreshSectionRows() {
        for section in sections {
            section.rebuildRows()
        }
    }

    private func refreshCollectionsInSections() {
        for section in sections {
            section.refreshCollections()
        }
    }

    @objc private func previousRange() {
        show(anchorMonth: anchorMonth.adding(months: -6, calendar: calendar))
    }

    @objc private func nextRange() {
        show(anchorMonth: anchorMonth.adding(months: 6, calendar: calendar))
    }

    @objc private func goCurrentRange() {
        show(anchorMonth: JournalMonth(date: store.today))
    }

    func show(anchorMonth newAnchor: JournalMonth) {
        anchorMonth = newAnchor
        palette = nil
        setFeedback(nil, isError: true)
        rebuildSections()
        onRequestLayout?()
    }

    /// Ensures a jumped-to Future Log month is visible in the range.
    func reveal(month: JournalMonth) {
        let months = monthsInRange()
        if !months.contains(month) {
            show(anchorMonth: month)
        }
    }

    private func setFeedback(_ message: String?, isError: Bool = true) {
        feedbackLabel.stringValue = message ?? ""
        feedbackLabel.isHidden = (message ?? "").isEmpty
        feedbackLabel.textColor = isError ? Palette.danger : Palette.accent
    }

    private func addEntry(
        month: JournalMonth,
        input: RapidLogInput,
        collectionID: UUID?,
        eventID: UUID?
    ) -> Bool {
        guard store.isWritable else {
            setFeedback(store.writeProtection?.title ?? "数据写保护中，无法新增记录", isError: true)
            onRequestLayout?()
            return false
        }
        let references = collectionID.map { [$0] } ?? []
        guard store.addEntry(
            kind: input.kind,
            text: input.text,
            location: .future(month),
            collectionIds: references,
            eventId: eventID
        ) != nil else {
            setFeedback(store.lastSaveError ?? "记录失败", isError: true)
            onRequestLayout?()
            return false
        }
        var notices: [String] = []
        if let name = collectionID.flatMap({ store.collection(id: $0)?.name }) {
            notices.append("已加入合集「\(name)」")
        }
        if let eventID, let parentEvent = store.entry(id: eventID), parentEvent.kind == .event {
            notices.append("已归属事件「\(parentEvent.text)」")
        }
        setFeedback(notices.isEmpty ? nil : notices.joined(separator: " · "), isError: false)
        refreshSectionRows()
        onRequestLayout?()
        return true
    }

    private func applyMutation(_ operation: () -> Bool, fallback: String) {
        if operation() {
            palette = nil
            setFeedback(nil, isError: true)
            refreshSectionRows()
        } else {
            setFeedback(store.lastSaveError ?? fallback, isError: true)
        }
        onRequestLayout?()
    }

    private func editEntry(id: UUID, text: String) -> Bool {
        guard store.updateEntry(id: id, text: text) else {
            setFeedback(store.lastSaveError ?? "编辑失败", isError: true)
            onRequestLayout?()
            return false
        }
        setFeedback(nil)
        refreshSectionRows()
        onRequestLayout?()
        return true
    }

    private func deleteEntry(id: UUID) {
        guard let entry = store.entry(id: id) else { return }
        let confirmed = confirmDelete?(entry) ?? JournalUI.confirmDeleteEntry(entry, parentWindow: window)
        guard confirmed else { return }
        applyMutation({ store.deleteEntry(id: id) }, fallback: "删除失败")
    }

    private func beginPalette(action: JournalInlinePalette.Action, entryID: UUID) {
        guard store.isWritable, let entry = store.entry(id: entryID) else { return }
        if self.palette?.action == action && paletteAnchorEntryID == entryID {
            self.palette = nil
            paletteAnchorEntryID = nil
            onRequestLayout?()
            return
        }
        let collections = action == .addToCollection
            ? store.collections.filter { !$0.isArchived }
            : []
        let eventOptions = action == .assignEvent
            ? JournalDetailText.eventOptions(for: store)
            : []
        let refMonth = entry.location.month ?? anchorMonth
        let palette = JournalInlinePalette(
            action: action,
            entry: entry,
            collections: collections,
            eventOptions: eventOptions,
            assignedEventID: entry.eventId,
            referenceMonth: refMonth,
            defaultDate: anchorMonth.firstDay,
            calendar: calendar
        )
        palette.onCancel = { [weak self] in
            self?.palette = nil
            self?.onRequestLayout?()
        }
        palette.onPickDate = { [weak self] day in
            self?.deliver(entryID: entryID, to: .daily(day), action: action)
        }
        palette.onPickMonthly = { [weak self] month in
            self?.deliver(entryID: entryID, to: .monthly(month), action: action)
        }
        palette.onPickFuture = { [weak self] month in
            self?.deliver(entryID: entryID, to: .future(month), action: action)
        }
        palette.onCompleteCollections = { [weak self] selectedIDs in
            self?.commitCollectionEdit(entryID: entryID, selectedIDs: selectedIDs)
        }
        palette.onLayoutRequest = { [weak self] in self?.onRequestLayout?() }
        palette.onPickEvent = { [weak self] eventID in
            self?.assignEvent(entryID: entryID, eventID: eventID)
        }
        paletteAnchorEntryID = entryID
        self.palette = palette
        onRequestLayout?()
    }

    private func commitCollectionEdit(entryID: UUID, selectedIDs: Set<UUID>) {
        guard let entry = store.entry(id: entryID) else { return }
        let active = store.collections.filter { !$0.isArchived }
        let activeIDs = Set(active.map(\.id))
        let desired = selectedIDs.intersection(activeIDs)
        let current = Set(entry.collectionIds).intersection(activeIDs)
        let toAdd = desired.subtracting(current)
        let toRemove = current.subtracting(desired)
        if toAdd.isEmpty && toRemove.isEmpty {
            palette = nil
            onRequestLayout?()
            return
        }
        var addedNames: [String] = []
        var removedNames: [String] = []
        for collection in active where toRemove.contains(collection.id) {
            guard store.removeEntryFromCollection(entryID: entryID, collectionID: collection.id) else {
                setFeedback(store.lastSaveError ?? "无法从所选合集移出", isError: true)
                onRequestLayout?()
                return
            }
            removedNames.append(collection.name)
        }
        for collection in active where toAdd.contains(collection.id) {
            guard store.addEntryToCollection(entryID: entryID, collectionID: collection.id) else {
                setFeedback(store.lastSaveError ?? "无法加入所选合集", isError: true)
                onRequestLayout?()
                return
            }
            addedNames.append(collection.name)
        }
        palette = nil
        var parts: [String] = []
        if !addedNames.isEmpty {
            parts.append("已加入合集：\(addedNames.joined(separator: "、"))")
        }
        if !removedNames.isEmpty {
            parts.append("已从合集移出：\(removedNames.joined(separator: "、"))")
        }
        setFeedback(parts.joined(separator: "；"), isError: false)
        refreshSectionRows()
        onRequestLayout?()
    }

    private func assignEvent(entryID: UUID, eventID: UUID?) {
        guard let entry = store.entry(id: entryID) else { return }
        if entry.eventId == eventID {
            palette = nil
            setFeedback(
                eventID == nil ? "该任务未归属任何事件" : "该任务已归属此事件",
                isError: false
            )
            onRequestLayout?()
            return
        }
        guard store.setTaskEvent(id: entryID, eventID: eventID) else {
            setFeedback(store.lastSaveError ?? "无法更新事件归属", isError: true)
            onRequestLayout?()
            return
        }
        let eventName = eventID.flatMap { store.entry(id: $0)?.text }
        palette = nil
        setFeedback(
            eventName.map { "已归属事件「\($0)」" } ?? "已取消事件归属",
            isError: false
        )
        refreshSectionRows()
        onRequestLayout?()
    }

    private func deliver(entryID: UUID, to destination: JournalEntryLocation, action: JournalInlinePalette.Action) {
        if action == .move {
            applyMutation({ store.moveEntry(id: entryID, to: destination) }, fallback: "移动失败")
        } else {
            applyMutation({ store.migrateEntry(id: entryID, to: destination) != nil }, fallback: "迁移失败")
        }
    }

    // MARK: - Layout

    func applyTypographyChange() {
        pageTitleLabel.font = Typography.sheetTitle
        legendLabel.font = Typography.sheetHint
        rangeLabel.font = Typography.weekRange
        feedbackLabel.font = Typography.sheetHint
        for button in [prevButton, currentButton, nextButton] {
            button.invalidateIntrinsicContentSize()
        }
        for section in sections {
            section.applyTypographyChange()
        }
        palette?.applyTypographyChange()
        needsLayout = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let side = Typography.spacing(16)
        let inner = max(80, width - side * 2)
        var y = Typography.spacing(10)

        func placeWrapped(_ label: NSTextField, font: NSFont) -> CGFloat {
            label.font = font
            let text = label.stringValue
            let lineH = ceil(Typography.lineHeight(font))
            let h = text.isEmpty ? 0 : max(lineH, JournalUI.wrappedHeight(text, font: font, width: inner))
            label.frame = NSRect(x: side, y: y, width: inner, height: text.isEmpty ? 0 : h + 1)
            return text.isEmpty ? 0 : h + 1
        }
        func placeSingle(_ label: NSTextField, font: NSFont) -> CGFloat {
            label.font = font
            let h = ceil(Typography.lineHeight(font)) + 1
            label.frame = NSRect(x: side, y: y, width: inner, height: h)
            return h
        }

        y += placeSingle(pageTitleLabel, font: Typography.sheetTitle) + Typography.spacing(2)
        y += placeWrapped(legendLabel, font: Typography.sheetHint) + Typography.spacing(8)
        let months = monthsInRange()
        rangeLabel.stringValue = "\(months.first?.title ?? "") – \(months.last?.title ?? "")"
        y += placeWrapped(rangeLabel, font: Typography.weekRange) + Typography.spacing(8)
        y = JournalUI.flowButtons(
            [prevButton, currentButton, nextButton],
            x: side,
            startY: y,
            maxWidth: inner
        ) + Typography.spacing(8)
        if !feedbackLabel.isHidden, !feedbackLabel.stringValue.isEmpty {
            y += placeWrapped(feedbackLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            feedbackLabel.frame = .zero
        }
        for section in sections {
            let sectionHasAnchor = palette != nil
                && paletteAnchorEntryID.map { anchorID in
                    section.debugRows.contains(where: { $0.entry.id == anchorID })
                } == true
            section.setInlinePalette(
                sectionHasAnchor ? palette : nil,
                anchorEntryID: sectionHasAnchor ? paletteAnchorEntryID : nil
            )
            let h = section.updateLayout(width: inner)
            section.frame = NSRect(x: side, y: y, width: inner, height: h)
            y += h + Typography.spacing(10)
        }
        return y + Typography.spacing(8)
    }

    func reloadFromStorePreservingState() {
        refreshCollectionsInSections()
        refreshSectionRows()
        for section in sections { section.applyWritableState() }
        if !store.isWritable {
            palette = nil
            paletteAnchorEntryID = nil
        }
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugFeedbackLabel: NSTextField { feedbackLabel }
    var debugRangeLabel: NSTextField { rangeLabel }
    var debugPrevButton: NSButton { prevButton }
    var debugCurrentButton: NSButton { currentButton }
    var debugNextButton: NSButton { nextButton }
    var debugSections: [FutureMonthSectionView] { sections }
    var debugPalette: JournalInlinePalette? { palette }
}
