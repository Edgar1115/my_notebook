import AppKit
import DeskTodoCore

/// Daily Log: rapid logging, task states and migration, daily reflection, and
/// completion/cancel/edit/delete/collection actions. It lays out directly as
/// a document of the main window's shared scroll view.
final class DailyLogView: NSView, JournalDocumentPage {
    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var date: LocalDate

    var onRequestLayout: (() -> Void)?
    var onOpenDaily: ((LocalDate) -> Void)?
    /// Optional confirmation hook used by UI self-tests; nil shows a real alert.
    var confirmDelete: ((JournalEntry) -> Bool)?

    let pageTitleLabel = JournalUI.singleLineLabel(font: Typography.sheetTitle, color: Palette.ink)
    let legendLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let dateTitleLabel = JournalUI.wrappingLabel(font: Typography.weekRange, color: Palette.ink)
    let prevButton = PillButton(title: "‹ 前一天")
    let todayButton = PillButton(title: "今天")
    let nextButton = PillButton(title: "后一天 ›")
    let rapidPanel = JournalRapidLogPanel(showsRecordDate: true)
    let feedbackLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.danger)
    let reflectionLabel = JournalUI.singleLineLabel("日反思", font: Typography.sectionLabel, color: Palette.ink)
    let reflectionHint = JournalUI.singleLineLabel(
        "今天的感受、卡点或值得记住的事",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let reflectionEditor = JournalReflectionEditor()
    let reflectionStatusLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let saveReflectionButton = PillButton(title: "保存反思", prominent: true)
    let discardReflectionButton = PillButton(title: "放弃草稿")
    let entriesHeaderLabel = JournalUI.singleLineLabel(font: Typography.sectionLabel, color: Palette.ink)
    let emptyLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)

    private(set) var rows: [JournalEntryRowView] = []
    private(set) var palette: JournalInlinePalette? {
        didSet {
            if oldValue !== palette { oldValue?.removeFromSuperview() }
        }
    }
    private var paletteAnchorEntryID: UUID?
    private var reflectionDrafts: [LocalDate: String] = [:]
    private var dirtyReflectionDates: Set<LocalDate> = []
    private var savedReflectionBaseline: String = ""
    private var feedbackIsError = true
    private var reflectionStatusIsError = false

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "journal-daily" }

    init(store: BulletJournalStore, calendar: Calendar = .weeklyPlan(), date: LocalDate? = nil) {
        self.store = store
        self.calendar = calendar
        self.date = date ?? store.today
        super.init(frame: .zero)
        rapidPanel.configureRecordDate(calendar: calendar, date: self.date)
        configureUI()
        loadReflectionFromStore(for: self.date, restoredStatus: nil)
        rebuildRows()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureUI() {
        pageTitleLabel.stringValue = "日记"
        legendLabel.stringValue = "快速记录：• 任务  ○ 事件  – 笔记 · 状态：× 已完成  ~ 已取消  > 已迁移  < 已计划"
        pageTitleLabel.isHidden = false
        legendLabel.maximumNumberOfLines = 0
        legendLabel.lineBreakMode = .byWordWrapping
        for label in [pageTitleLabel, legendLabel, dateTitleLabel, feedbackLabel, reflectionLabel, reflectionHint, reflectionStatusLabel, entriesHeaderLabel, emptyLabel] {
            addSubview(label)
        }
        feedbackLabel.isHidden = true
        reflectionLabel.isHidden = false
        reflectionHint.isHidden = false
        emptyLabel.isHidden = true
        for button in [prevButton, todayButton, nextButton, saveReflectionButton, discardReflectionButton] {
            button.appearance = NSAppearance(named: .aqua)
            addSubview(button)
        }
        prevButton.target = self
        prevButton.action = #selector(previousDay)
        prevButton.toolTip = "查看前一天"
        todayButton.target = self
        todayButton.action = #selector(goToday)
        todayButton.toolTip = "回到今天"
        nextButton.target = self
        nextButton.action = #selector(nextDay)
        nextButton.toolTip = "查看后一天"
        saveReflectionButton.target = self
        saveReflectionButton.action = #selector(saveReflection)
        discardReflectionButton.target = self
        discardReflectionButton.action = #selector(discardReflectionDraft)
        discardReflectionButton.toolTip = "丢弃编辑器中未保存的反思草稿"

        rapidPanel.onSubmit = { [weak self] input in
            self?.addRapidEntry(input) ?? false
        }
        rapidPanel.onRequestLayout = { [weak self] in
            self?.onRequestLayout?()
        }
        rapidPanel.configureCollectionCreation(store: store)
        rapidPanel.refreshCollections(store.collections)
        rapidPanel.refreshEvents(store: store)
        addSubview(rapidPanel)
        reflectionEditor.onTextChange = { [weak self] in
            self?.reflectionTextChanged()
        }
        reflectionEditor.textView.setAccessibilityLabel("日反思正文")
        addSubview(reflectionEditor)
        reflectionStatusLabel.maximumNumberOfLines = 0
        reflectionStatusLabel.lineBreakMode = .byWordWrapping
        renderReflectionStatus()
        applyWritableState()
    }

    private func applyWritableState() {
        let writable = store.isWritable
        rapidPanel.isWritable = writable
        reflectionEditor.isWritable = writable
        saveReflectionButton.isEnabled = writable
        for row in rows { row.isWritable = writable }
        if !writable {
            palette = nil
            paletteAnchorEntryID = nil
        }
    }

    // MARK: - Date navigation

    @objc private func previousDay() {
        show(date: date.adding(days: -1, calendar: calendar))
    }

    @objc private func nextDay() {
        show(date: date.adding(days: 1, calendar: calendar))
    }

    @objc private func goToday() {
        show(date: store.today)
    }

    func show(date newDate: LocalDate) {
        if newDate != date {
            storeReflectionDraftIfNeeded()
            date = newDate
            rapidPanel.setRecordDate(newDate)
            loadReflectionFromStore(for: newDate, restoredStatus: .draft)
        }
        palette = nil
        setFeedback(nil, isError: true)
        rebuildRows()
        onRequestLayout?()
    }

    func focusInput() {
        rapidPanel.focusInput()
    }

    private func storeReflectionDraftIfNeeded() {
        if reflectionEditor.string != savedReflectionBaseline {
            reflectionDrafts[date] = reflectionEditor.string
            dirtyReflectionDates.insert(date)
        }
    }

    private func loadReflectionFromStore(for target: LocalDate, restoredStatus: ReflectionRestoreStatus?) {
        savedReflectionBaseline = store.dailyReflection(on: target)?.text ?? ""
        let draft = reflectionDrafts[target]
        if let draft, draft != savedReflectionBaseline {
            dirtyReflectionDates.insert(target)
            reflectionEditor.string = draft
            if case .draft = restoredStatus {
                reflectionStatusLabel.stringValue = "已恢复未保存草稿"
                reflectionStatusLabel.textColor = Palette.accent
                reflectionStatusIsError = false
            } else {
                reflectionStatusLabel.stringValue = "有未保存草稿"
                reflectionStatusLabel.textColor = Palette.accent
                reflectionStatusIsError = false
            }
        } else {
            if let draft, draft == savedReflectionBaseline {
                reflectionDrafts.removeValue(forKey: target)
                dirtyReflectionDates.remove(target)
            } else if restoredStatus == nil {
                dirtyReflectionDates.remove(target)
            }
            reflectionEditor.string = savedReflectionBaseline
            if restoredStatus == nil || draft == nil || draft == savedReflectionBaseline {
                reflectionStatusLabel.stringValue = ""
            }
        }
    }

    private enum ReflectionRestoreStatus {
        case draft
    }

    private func reflectionTextChanged() {
        if reflectionEditor.string != savedReflectionBaseline {
            dirtyReflectionDates.insert(date)
            reflectionDrafts[date] = reflectionEditor.string
        } else {
            dirtyReflectionDates.remove(date)
            reflectionDrafts.removeValue(forKey: date)
        }
    }

    @objc private func saveReflection() {
        guard store.isWritable else {
            reflectionStatusLabel.stringValue = store.writeProtection?.title ?? "数据写保护中，无法保存反思"
            reflectionStatusIsError = true
            renderReflectionStatus()
            onRequestLayout?()
            return
        }
        let outcome = store.saveDailyReflection(date: date, text: reflectionEditor.string)
        switch outcome {
        case .saved:
            savedReflectionBaseline = JournalValidation.normalizeMultiline(reflectionEditor.string)
            reflectionEditor.string = savedReflectionBaseline
            dirtyReflectionDates.remove(date)
            reflectionDrafts.removeValue(forKey: date)
            reflectionStatusLabel.stringValue = "已保存"
            reflectionStatusLabel.textColor = Palette.inkSecondary
            reflectionStatusIsError = false
        case .unchanged:
            savedReflectionBaseline = JournalValidation.normalizeMultiline(reflectionEditor.string)
            reflectionEditor.string = savedReflectionBaseline
            dirtyReflectionDates.remove(date)
            reflectionDrafts.removeValue(forKey: date)
            reflectionStatusLabel.stringValue = "内容未更改"
            reflectionStatusLabel.textColor = Palette.inkSecondary
            reflectionStatusIsError = false
        case .failed(let message):
            reflectionStatusLabel.stringValue = "\(message)；草稿已保留，可重试或放弃草稿"
            reflectionStatusLabel.textColor = Palette.danger
            reflectionStatusIsError = true
        }
        onRequestLayout?()
    }

    @objc private func discardReflectionDraft() {
        reflectionDrafts.removeValue(forKey: date)
        dirtyReflectionDates.remove(date)
        savedReflectionBaseline = store.dailyReflection(on: date)?.text ?? ""
        reflectionEditor.string = savedReflectionBaseline
        reflectionStatusLabel.stringValue = savedReflectionBaseline.isEmpty
            ? "已放弃草稿"
            : "已恢复为已保存内容"
        reflectionStatusLabel.textColor = Palette.inkTertiary
        reflectionStatusIsError = false
        onRequestLayout?()
    }

    private func renderReflectionStatus() {
        let text = reflectionStatusLabel.stringValue
        reflectionStatusLabel.isHidden = text.isEmpty
        reflectionStatusLabel.textColor = reflectionStatusIsError ? Palette.danger : Palette.inkTertiary
    }

    // MARK: - Entry actions

    private func setFeedback(_ message: String?, isError: Bool = true) {
        feedbackLabel.stringValue = message ?? ""
        feedbackLabel.isHidden = (message ?? "").isEmpty
        feedbackLabel.textColor = isError ? Palette.danger : Palette.accent
        feedbackIsError = isError
    }

    private func addRapidEntry(_ input: RapidLogInput) -> Bool {
        guard store.isWritable else {
            setFeedback(store.writeProtection?.title ?? "数据写保护中，无法新增记录", isError: true)
            onRequestLayout?()
            return false
        }
        let targetDate = rapidPanel.recordDateForSubmission ?? date
        let collectionID = rapidPanel.selectedCollectionID
        let references = collectionID.map { [$0] } ?? []
        let eventID = input.kind == .task ? rapidPanel.selectedEventID : nil
        guard store.addEntry(
            kind: input.kind,
            text: input.text,
            location: .daily(targetDate),
            collectionIds: references,
            eventId: eventID
        ) != nil else {
            setFeedback(store.lastSaveError ?? "记录失败，请输入有效内容", isError: true)
            onRequestLayout?()
            return false
        }
        let collectionName = collectionID.flatMap { store.collection(id: $0)?.name }
        var notices: [String] = []
        if targetDate != date {
            notices.append("已记录到 \(JournalDateFormat.longDate(targetDate))")
        }
        if let collectionName {
            notices.append("已加入合集「\(collectionName)」")
        }
        if let eventID, let parentEvent = store.entry(id: eventID), parentEvent.kind == .event {
            notices.append("已归属事件「\(parentEvent.text)」")
        }
        setFeedback(notices.isEmpty ? nil : notices.joined(separator: " · "), isError: false)
        rebuildRows()
        onRequestLayout?()
        return true
    }

    private func applyMutation(
        _ operation: () -> Bool,
        fallback: String,
        successMessage: String? = nil,
        closePalette: Bool = true
    ) {
        if operation() {
            if closePalette {
                palette = nil
            }
            setFeedback(successMessage, isError: false)
            rebuildRows()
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
        rebuildRows()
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
        let refMonth: JournalMonth
        if let month = entry.location.month {
            refMonth = month
        } else if let month = entry.location.collectionId.flatMap({ _ in Optional(JournalMonth(date: date)) }) {
            refMonth = month
        } else {
            refMonth = JournalMonth(date: date)
        }
        let palette = JournalInlinePalette(
            action: action,
            entry: entry,
            collections: collections,
            eventOptions: eventOptions,
            assignedEventID: entry.eventId,
            referenceMonth: refMonth,
            defaultDate: date.adding(days: 1, calendar: calendar),
            calendar: calendar
        )
        palette.onCancel = { [weak self] in
            self?.palette = nil
            self?.onRequestLayout?()
        }
        palette.onPickDate = { [weak self] day in
            self?.migrate(entryID: entryID, to: .daily(day))
        }
        palette.onPickMonthly = { [weak self] month in
            self?.migrate(entryID: entryID, to: .monthly(month))
        }
        palette.onPickFuture = { [weak self] month in
            self?.migrate(entryID: entryID, to: .future(month))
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
        addSubview(palette)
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
        rebuildRows()
        onRequestLayout?()
    }

    private func migrate(entryID: UUID, to destination: JournalEntryLocation) {
        applyMutation(
            { self.store.migrateEntry(id: entryID, to: destination) != nil },
            fallback: "迁移失败"
        )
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
        rebuildRows()
        onRequestLayout?()
    }

    private struct DailyDisplayEntry {
        let entry: JournalEntry
        let isNested: Bool
    }

    /// Groups today's entries around events: each event is a top-level item
    /// and every task assigned to that event becomes its nested second-level
    /// item. Unassigned tasks, notes, and tasks whose event is not in today's
    /// entries stay at the top level in original rapid-log order.
    private func displayEntries(from entries: [JournalEntry]) -> [DailyDisplayEntry] {
        let todaysEventIDs = Set(entries.filter { $0.kind == .event }.map(\.id))
        var result: [DailyDisplayEntry] = []
        for entry in entries {
            if entry.kind == .event {
                result.append(DailyDisplayEntry(entry: entry, isNested: false))
                for task in entries where task.kind == .task && task.eventId == entry.id {
                    result.append(DailyDisplayEntry(entry: task, isNested: true))
                }
            } else if entry.kind == .task,
                      let eventID = entry.eventId,
                      todaysEventIDs.contains(eventID) {
                continue
            } else {
                result.append(DailyDisplayEntry(entry: entry, isNested: false))
            }
        }
        return result
    }

    private func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        rapidPanel.refreshEvents(store: store)
        let entries = store.dailyEntries(on: date)
        let display = displayEntries(from: entries)
        for item in display {
            let entry = item.entry
            let row = JournalEntryRowView(
                entry: entry,
                extraDetail: JournalDetailText.make(
                    for: entry,
                    store: store,
                    includesAssignedTasks: false
                ),
                showsCollectionAction: true,
                isNested: item.isNested
            )
            row.isWritable = store.isWritable
            row.onComplete = { [weak self] id in
                self?.applyMutation({ self?.store.toggleTaskCompletion(id: id) ?? false }, fallback: "无法完成任务")
            }
            row.onReopen = { [weak self] id in
                self?.applyMutation({ self?.store.reopenEntry(id: id) ?? false }, fallback: "无法恢复任务")
            }
            row.onCancel = { [weak self] id in
                self?.applyMutation({ self?.store.cancelEntry(id: id) ?? false }, fallback: "无法取消任务")
            }
            row.onEditCommit = { [weak self] id, text in
                self?.editEntry(id: id, text: text) ?? false
            }
            row.onDelete = { [weak self] id in self?.deleteEntry(id: id) }
            row.onMigrate = { [weak self] id in self?.beginPalette(action: .migrate, entryID: id) }
            row.onPlan = { [weak self] id in self?.beginPalette(action: .plan, entryID: id) }
            row.onAddToCollection = { [weak self] id in self?.beginPalette(action: .addToCollection, entryID: id) }
            row.onAssignEvent = { [weak self] id in self?.beginPalette(action: .assignEvent, entryID: id) }
            row.onRequestLayout = { [weak self] in self?.onRequestLayout?() }
            addSubview(row)
            rows.append(row)
        }
        entriesHeaderLabel.stringValue = "今日记录（\(entries.count)）"
        emptyLabel.stringValue = "今天还没有记录。用上方的 •、○、– 写下第一行。"
        emptyLabel.isHidden = !entries.isEmpty
        applyWritableState()
    }

    // MARK: - Layout

    func applyTypographyChange() {
        for label in [pageTitleLabel, legendLabel, dateTitleLabel, feedbackLabel, reflectionLabel, reflectionHint, reflectionStatusLabel, entriesHeaderLabel, emptyLabel] {
            label.font = fontForLabel(label)
        }
        for button in [prevButton, todayButton, nextButton, saveReflectionButton, discardReflectionButton] {
            button.invalidateIntrinsicContentSize()
        }
        rapidPanel.applyTypographyChange()
        reflectionEditor.applyTypographyChange()
        palette?.applyTypographyChange()
        for row in rows {
            row.needsLayout = true
        }
        needsLayout = true
    }

    private func fontForLabel(_ label: NSTextField) -> NSFont {
        if label === pageTitleLabel { return Typography.sheetTitle }
        if label === legendLabel { return Typography.sheetHint }
        if label === dateTitleLabel { return Typography.weekRange }
        if label === feedbackLabel { return Typography.sheetHint }
        if label === reflectionLabel { return Typography.sectionLabel }
        if label === reflectionHint { return Typography.sheetHint }
        if label === reflectionStatusLabel { return Typography.sheetHint }
        if label === entriesHeaderLabel { return Typography.sectionLabel }
        return Typography.sheetHint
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
        legendLabel.maximumNumberOfLines = 0
        y += placeWrapped(legendLabel, font: Typography.sheetHint) + Typography.spacing(8)

        dateTitleLabel.stringValue = JournalDateFormat.longDate(date)
        y += placeWrapped(dateTitleLabel, font: Typography.weekRange) + Typography.spacing(8)

        let navButtons: [NSButton] = [prevButton, todayButton, nextButton]
        y = JournalUI.flowButtons(navButtons, x: side, startY: y, maxWidth: inner) + Typography.spacing(10)

        rapidPanel.frame.origin = NSPoint(x: side, y: y)
        let rapidHeight = rapidPanel.updateLayout(width: inner)
        rapidPanel.frame = NSRect(x: side, y: y, width: inner, height: rapidHeight)
        y += rapidHeight + Typography.spacing(4)

        if !feedbackLabel.isHidden, !feedbackLabel.stringValue.isEmpty {
            let h = placeWrapped(feedbackLabel, font: Typography.sheetHint)
            y += h + Typography.spacing(6)
        } else {
            feedbackLabel.frame = .zero
        }

        y += placeSingle(reflectionLabel, font: Typography.sectionLabel) + Typography.spacing(2)
        y += placeSingle(reflectionHint, font: Typography.sheetHint) + Typography.spacing(6)
        reflectionEditor.applyTypographyChange()
        let editorHeight = max(
            Typography.spacing(92),
            ceil(Typography.lineHeight(Typography.reviewText) * 3) + Typography.spacing(24)
        )
        reflectionEditor.frame = NSRect(x: side, y: y, width: inner, height: editorHeight)
        reflectionEditor.needsLayout = true
        y += editorHeight + Typography.spacing(6)

        renderReflectionStatus()
        if !reflectionStatusLabel.isHidden, !reflectionStatusLabel.stringValue.isEmpty {
            y += placeWrapped(reflectionStatusLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            reflectionStatusLabel.frame = .zero
        }
        let reflectionButtons: [NSButton] = [saveReflectionButton, discardReflectionButton]
        y = JournalUI.flowButtons(reflectionButtons, x: side, startY: y, maxWidth: inner)
        y += Typography.spacing(14)

        y += placeSingle(entriesHeaderLabel, font: Typography.sectionLabel) + Typography.spacing(6)
        if rows.isEmpty {
            let h = placeWrapped(emptyLabel, font: Typography.sheetHint)
            y += h + Typography.spacing(12)
        } else {
            emptyLabel.frame = .zero
            let nestedIndent = Typography.spacing(22)
            for (index, row) in rows.enumerated() {
                let indent = row.isNested ? min(nestedIndent, max(0, inner * 0.25)) : 0
                let rowWidth = max(80, inner - indent)
                let h = row.updateLayout(width: rowWidth)
                row.frame = NSRect(x: side + indent, y: y, width: rowWidth, height: h)
                y += h
                if let palette, row.entry.id == paletteAnchorEntryID {
                    y += Typography.spacing(5)
                    let paletteHeight = palette.updateLayout(width: rowWidth)
                    palette.frame = NSRect(
                        x: row.frame.minX,
                        y: y,
                        width: rowWidth,
                        height: paletteHeight
                    )
                    y += paletteHeight + Typography.spacing(8)
                } else {
                    let nextIsNested = index + 1 < rows.count && rows[index + 1].isNested
                    if nextIsNested {
                        y += row.isNested ? Typography.spacing(5) : Typography.spacing(4)
                    } else {
                        y += Typography.spacing(8)
                    }
                }
            }
            y += Typography.spacing(6)
        }
        return y + Typography.spacing(18)
    }

    func reloadFromStorePreservingState() {
        if !dirtyReflectionDates.contains(date) {
            let baseline = store.dailyReflection(on: date)?.text ?? ""
            savedReflectionBaseline = baseline
            if reflectionEditor.string != baseline {
                reflectionEditor.string = baseline
            }
        }
        rapidPanel.refreshCollections(store.collections)
        rapidPanel.refreshEvents(store: store)
        applyWritableState()
        rebuildRows()
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugFeedbackLabel: NSTextField { feedbackLabel }
    var debugReflectionEditor: JournalReflectionEditor { reflectionEditor }
    var debugReflectionStatusLabel: NSTextField { reflectionStatusLabel }
    var debugSaveReflectionButton: NSButton { saveReflectionButton }
    var debugDiscardReflectionButton: NSButton { discardReflectionButton }
    var debugPrevButton: NSButton { prevButton }
    var debugTodayButton: NSButton { todayButton }
    var debugNextButton: NSButton { nextButton }
    var debugEntriesHeaderLabel: NSTextField { entriesHeaderLabel }
    var debugEmptyLabel: NSTextField { emptyLabel }
    var debugDateTitleLabel: NSTextField { dateTitleLabel }
    var debugRapidPanel: JournalRapidLogPanel { rapidPanel }
    var debugRows: [JournalEntryRowView] { rows }
    var debugPalette: JournalInlinePalette? { palette }
}
