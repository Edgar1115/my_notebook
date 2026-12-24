import AppKit
import DeskTodoCore

/// Small native-drawn month overview. Days with entries are highlighted and
/// clicking a day jumps to that Daily Log.
final class MonthCalendarView: NSView {
    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var month: JournalMonth
    var onSelectDate: ((LocalDate) -> Void)?

    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
    private var layoutWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    init(store: BulletJournalStore, calendar: Calendar, month: JournalMonth) {
        self.store = store
        self.calendar = calendar
        self.month = month
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("月历概览")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(month: JournalMonth) {
        self.month = month
        needsDisplay = true
    }

    private var leadingEmptyCount: Int {
        month.firstDay.weekday(calendar: calendar).rawValue - 1
    }

    private var weekRowCount: Int {
        let total = leadingEmptyCount + month.dayCount(calendar: calendar)
        return max(1, Int(ceil(Double(total) / 7.0)))
    }

    private var headerHeight: CGFloat {
        ceil(Typography.lineHeight(Typography.dayStripWeekday)) + Typography.spacing(10)
    }

    private var cellHeight: CGFloat {
        max(Typography.spacing(44), ceil(Typography.lineHeight(Typography.dayStripNumber)) + Typography.spacing(26))
    }

    private var sideInset: CGFloat { Typography.spacing(8) }
    private var topInset: CGFloat { Typography.spacing(8) }

    func updateLayout(width: CGFloat) -> CGFloat {
        layoutWidth = max(80, width)
        let height = topInset + headerHeight + CGFloat(weekRowCount) * cellHeight + Typography.spacing(8)
        frame = NSRect(x: frame.minX, y: frame.minY, width: width, height: height)
        needsDisplay = true
        return height
    }

    private func cellRect(index: Int) -> NSRect {
        let col = index % 7
        let row = index / 7
        let available = max(40, bounds.width - sideInset * 2)
        let cellWidth = available / 7
        return NSRect(
            x: sideInset + CGFloat(col) * cellWidth,
            y: topInset + headerHeight + CGFloat(row) * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
    }

    func debugDayRect(for date: LocalDate) -> NSRect? {
        guard JournalMonth(date: date) == month, date.isValid else { return nil }
        let index = leadingEmptyCount + date.day - 1
        return cellRect(index: index)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for day in month.days(calendar: calendar) {
            if let rect = debugDayRect(for: day), rect.contains(point) {
                onSelectDate?(day)
                return
            }
        }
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
        let available = max(40, bounds.width - sideInset * 2)
        let colWidth = available / 7
        for (col, name) in weekdayNames.enumerated() {
            let centerX = sideInset + (CGFloat(col) + 0.5) * colWidth
            Draw.centeredText(
                name,
                centerX: centerX,
                top: topInset + Typography.spacing(2),
                font: Typography.dayStripWeekday,
                color: Palette.inkTertiary
            )
        }
        let counts = store.dailyEntryCounts(in: month)
        let activeDates = store.activeDates(in: month)
        let today = store.today
        let numberFont = Typography.dayStripNumber
        for day in month.days(calendar: calendar) {
            guard let rect = debugDayRect(for: day) else { continue }
            let hasEntries = counts[day, default: 0] > 0
            let hasActivity = activeDates.contains(day)
            let inner = rect.insetBy(dx: 2, dy: 2)
            if hasActivity {
                Draw.fillRoundedRect(
                    inner,
                    radius: Typography.spacing(7),
                    color: hasEntries ? Palette.accentSoft : Palette.paperShade
                )
            }
            if day == today {
                Draw.strokeRoundedRect(
                    inner.insetBy(dx: 0.5, dy: 0.5),
                    radius: Typography.spacing(7),
                    color: Palette.accent.withAlphaComponent(0.75),
                    lineWidth: 1.2
                )
            }
            let text = "\(day.day)"
            let size = Draw.textSize(text, font: numberFont)
            let color: NSColor
            if hasEntries {
                color = day == today ? Palette.accent : Palette.ink
            } else {
                color = day == today ? Palette.accent : Palette.inkSecondary
            }
            Draw.text(
                text,
                at: NSPoint(
                    x: (rect.midX - size.width / 2).rounded(),
                    y: rect.midY - size.height / 2 - (hasActivity ? Typography.spacing(2) : 0)
                ),
                font: numberFont,
                color: color
            )
            if hasEntries {
                let dot = max(3, Typography.spacing(4))
                Palette.accent.setFill()
                NSBezierPath(
                    ovalIn: NSRect(
                        x: (rect.midX - dot / 2).rounded(),
                        y: rect.midY + Typography.spacing(7),
                        width: dot,
                        height: dot
                    )
                ).fill()
            }
        }
    }
}

/// Monthly Log: calendar overview, monthly entries, one-click migration of the
/// month's open daily tasks, and the monthly reflection with draft protection.
final class MonthlyLogView: NSView, JournalDocumentPage {
    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var month: JournalMonth

    var onRequestLayout: (() -> Void)?
    var onOpenDaily: ((LocalDate) -> Void)?
    var confirmDelete: ((JournalEntry) -> Bool)?

    let pageTitleLabel = JournalUI.singleLineLabel("月日志", font: Typography.sheetTitle, color: Palette.ink)
    let legendLabel = JournalUI.wrappingLabel(
        "月历中高亮日期已有记录，点击日期可进入当天日记。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let monthTitleLabel = JournalUI.wrappingLabel(font: Typography.weekRange, color: Palette.ink)
    let prevButton = PillButton(title: "‹ 上个月")
    let currentButton = PillButton(title: "本月")
    let nextButton = PillButton(title: "下个月 ›")
    let calendarView: MonthCalendarView
    let rapidPanel = JournalRapidLogPanel(placeholder: "添加月日志条目…")
    let feedbackLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.danger)
    let monthlyHeaderLabel = JournalUI.singleLineLabel(font: Typography.sectionLabel, color: Palette.ink)
    let monthlyEmptyLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let openHeaderLabel = JournalUI.singleLineLabel(font: Typography.sectionLabel, color: Palette.ink)
    let migrateMonthButton = PillButton(title: "全部迁移到下月")
    let openEmptyLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let reflectionLabel = JournalUI.singleLineLabel("月度反思", font: Typography.sectionLabel, color: Palette.ink)
    let reviewFieldLabel = JournalUI.singleLineLabel("本月回顾", font: Typography.sheetHint, color: Palette.inkSecondary)
    let reviewEditor = JournalReflectionEditor()
    let focusFieldLabel = JournalUI.singleLineLabel("下月重点", font: Typography.sheetHint, color: Palette.inkSecondary)
    let focusEditor = JournalReflectionEditor()
    let reflectionStatusLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)
    let saveReflectionButton = PillButton(title: "保存月度反思", prominent: true)
    let discardReflectionButton = PillButton(title: "放弃草稿")

    private(set) var monthlyRows: [JournalEntryRowView] = []
    private(set) var openRows: [JournalEntryRowView] = []
    private(set) var palette: JournalInlinePalette? {
        didSet {
            if oldValue !== palette { oldValue?.removeFromSuperview() }
        }
    }
    private var paletteAnchorEntryID: UUID?
    private var reviewDrafts: [JournalMonth: String] = [:]
    private var focusDrafts: [JournalMonth: String] = [:]
    private var dirtyMonths: Set<JournalMonth> = []
    private var savedReviewBaseline = ""
    private var savedFocusBaseline = ""
    private var reflectionStatusIsError = false

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "journal-monthly" }

    init(store: BulletJournalStore, calendar: Calendar = .weeklyPlan(), month: JournalMonth? = nil) {
        self.store = store
        self.calendar = calendar
        self.month = month ?? JournalMonth(date: store.today)
        self.calendarView = MonthCalendarView(store: store, calendar: calendar, month: self.month)
        super.init(frame: .zero)
        configureUI()
        loadReflection(for: self.month, restoredStatus: nil)
        rebuildRows()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureUI() {
        for label in [
            pageTitleLabel, legendLabel, monthTitleLabel, feedbackLabel, monthlyHeaderLabel,
            monthlyEmptyLabel, openHeaderLabel, openEmptyLabel, reflectionLabel,
            reviewFieldLabel, focusFieldLabel, reflectionStatusLabel
        ] {
            label.maximumNumberOfLines = label === pageTitleLabel || label === monthlyHeaderLabel
                || label === openHeaderLabel || label === reflectionLabel
                || label === reviewFieldLabel || label === focusFieldLabel ? 1 : 0
            label.lineBreakMode = .byWordWrapping
            addSubview(label)
        }
        feedbackLabel.isHidden = true
        monthlyEmptyLabel.isHidden = true
        openEmptyLabel.isHidden = true
        for button in [prevButton, currentButton, nextButton, migrateMonthButton, saveReflectionButton, discardReflectionButton] {
            button.appearance = NSAppearance(named: .aqua)
            addSubview(button)
        }
        prevButton.target = self
        prevButton.action = #selector(previousMonth)
        currentButton.target = self
        currentButton.action = #selector(goCurrentMonth)
        nextButton.target = self
        nextButton.action = #selector(nextMonth)
        migrateMonthButton.target = self
        migrateMonthButton.action = #selector(migrateOpenTasks)
        migrateMonthButton.toolTip = "将本月日记中所有未完成任务迁移到下月月日志"
        saveReflectionButton.target = self
        saveReflectionButton.action = #selector(saveReflection)
        discardReflectionButton.target = self
        discardReflectionButton.action = #selector(discardReflectionDraft)

        calendarView.onSelectDate = { [weak self] day in
            self?.onOpenDaily?(day)
        }
        addSubview(calendarView)
        rapidPanel.onSubmit = { [weak self] input in
            self?.addMonthlyEntry(input) ?? false
        }
        rapidPanel.onRequestLayout = { [weak self] in
            self?.onRequestLayout?()
        }
        rapidPanel.configureCollectionCreation(store: store)
        rapidPanel.refreshCollections(store.collections)
        rapidPanel.refreshEvents(store: store)
        addSubview(rapidPanel)
        reviewEditor.onTextChange = { [weak self] in self?.reflectionTextChanged() }
        focusEditor.onTextChange = { [weak self] in self?.reflectionTextChanged() }
        reviewEditor.textView.setAccessibilityLabel("本月回顾")
        focusEditor.textView.setAccessibilityLabel("下月重点")
        addSubview(reviewEditor)
        addSubview(focusEditor)
        renderReflectionStatus()
        applyWritableState()
    }

    private func applyWritableState() {
        let writable = store.isWritable
        rapidPanel.isWritable = writable
        reviewEditor.isWritable = writable
        focusEditor.isWritable = writable
        saveReflectionButton.isEnabled = writable
        migrateMonthButton.isEnabled = writable
        for row in monthlyRows { row.isWritable = writable }
        for row in openRows { row.isWritable = writable }
        if !writable {
            palette = nil
            paletteAnchorEntryID = nil
        }
    }

    // MARK: - Month navigation

    @objc private func previousMonth() {
        show(month: month.adding(months: -1, calendar: calendar))
    }

    @objc private func nextMonth() {
        show(month: month.adding(months: 1, calendar: calendar))
    }

    @objc private func goCurrentMonth() {
        show(month: JournalMonth(date: store.today))
    }

    func show(month newMonth: JournalMonth) {
        if newMonth != month {
            storeReflectionDraftIfNeeded()
            month = newMonth
            calendarView.update(month: newMonth)
            loadReflection(for: newMonth, restoredStatus: .draft)
        }
        palette = nil
        setFeedback(nil, isError: true)
        rebuildRows()
        onRequestLayout?()
    }

    // MARK: - Reflection drafts

    private func storeReflectionDraftIfNeeded() {
        if reviewEditor.string != savedReviewBaseline || focusEditor.string != savedFocusBaseline {
            reviewDrafts[month] = reviewEditor.string
            focusDrafts[month] = focusEditor.string
            dirtyMonths.insert(month)
        }
    }

    private func loadReflection(for target: JournalMonth, restoredStatus: ReflectionRestoreStatus?) {
        let stored = store.monthlyReflection(for: target)
        savedReviewBaseline = stored?.review ?? ""
        savedFocusBaseline = stored?.nextFocus ?? ""
        let reviewDraft = reviewDrafts[target]
        let focusDraft = focusDrafts[target]
        if (reviewDraft != nil || focusDraft != nil)
            && (reviewDraft ?? savedReviewBaseline) != savedReviewBaseline
            || (focusDraft ?? savedFocusBaseline) != savedFocusBaseline {
            dirtyMonths.insert(target)
            reviewEditor.string = reviewDraft ?? savedReviewBaseline
            focusEditor.string = focusDraft ?? savedFocusBaseline
            if case .draft = restoredStatus {
                reflectionStatusLabel.stringValue = "已恢复未保存草稿"
            }
            reflectionStatusIsError = false
        } else {
            reviewDrafts.removeValue(forKey: target)
            focusDrafts.removeValue(forKey: target)
            dirtyMonths.remove(target)
            reviewEditor.string = savedReviewBaseline
            focusEditor.string = savedFocusBaseline
            if restoredStatus != nil {
                reflectionStatusLabel.stringValue = stored?.legacyDetail != nil ? "含旧版周复盘记录，可编辑后保存" : ""
            }
        }
        renderReflectionStatus()
    }

    private enum ReflectionRestoreStatus {
        case draft
    }

    private func reflectionTextChanged() {
        if reviewEditor.string != savedReviewBaseline || focusEditor.string != savedFocusBaseline {
            dirtyMonths.insert(month)
            reviewDrafts[month] = reviewEditor.string
            focusDrafts[month] = focusEditor.string
        } else {
            dirtyMonths.remove(month)
            reviewDrafts.removeValue(forKey: month)
            focusDrafts.removeValue(forKey: month)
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
        let outcome = store.saveMonthlyReflection(
            month: month,
            review: reviewEditor.string,
            nextFocus: focusEditor.string
        )
        switch outcome {
        case .saved:
            savedReviewBaseline = JournalValidation.normalizeMultiline(reviewEditor.string)
            savedFocusBaseline = JournalValidation.normalizeMultiline(focusEditor.string)
            reviewEditor.string = savedReviewBaseline
            focusEditor.string = savedFocusBaseline
            dirtyMonths.remove(month)
            reviewDrafts.removeValue(forKey: month)
            focusDrafts.removeValue(forKey: month)
            reflectionStatusLabel.stringValue = "已保存"
            reflectionStatusIsError = false
        case .unchanged:
            reflectionStatusLabel.stringValue = "内容未更改"
            reflectionStatusIsError = false
        case .failed(let message):
            reflectionStatusLabel.stringValue = "\(message)；草稿已保留，可重试或放弃草稿"
            reflectionStatusIsError = true
        }
        renderReflectionStatus()
        onRequestLayout?()
    }

    @objc private func discardReflectionDraft() {
        reviewDrafts.removeValue(forKey: month)
        focusDrafts.removeValue(forKey: month)
        dirtyMonths.remove(month)
        let stored = store.monthlyReflection(for: month)
        savedReviewBaseline = stored?.review ?? ""
        savedFocusBaseline = stored?.nextFocus ?? ""
        reviewEditor.string = savedReviewBaseline
        focusEditor.string = savedFocusBaseline
        reflectionStatusLabel.stringValue = "已放弃未保存草稿"
        reflectionStatusIsError = false
        renderReflectionStatus()
        onRequestLayout?()
    }

    private func renderReflectionStatus() {
        reflectionStatusLabel.isHidden = reflectionStatusLabel.stringValue.isEmpty
        reflectionStatusLabel.textColor = reflectionStatusIsError ? Palette.danger : Palette.inkTertiary
    }

    // MARK: - Entries & actions

    private func setFeedback(_ message: String?, isError: Bool = true) {
        feedbackLabel.stringValue = message ?? ""
        feedbackLabel.isHidden = (message ?? "").isEmpty
        feedbackLabel.textColor = isError ? Palette.danger : Palette.accent
    }

    private func addMonthlyEntry(_ input: RapidLogInput) -> Bool {
        guard store.isWritable else {
            setFeedback(store.writeProtection?.title ?? "数据写保护中，无法新增记录", isError: true)
            onRequestLayout?()
            return false
        }
        let collectionID = rapidPanel.selectedCollectionID
        let references = collectionID.map { [$0] } ?? []
        let eventID = input.kind == .task ? rapidPanel.selectedEventID : nil
        guard store.addEntry(
            kind: input.kind,
            text: input.text,
            location: .monthly(month),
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
        rebuildRows()
        onRequestLayout?()
        return true
    }

    private func applyMutation(_ operation: () -> Bool, fallback: String) {
        if operation() {
            palette = nil
            setFeedback(nil, isError: true)
            rebuildRows()
        } else {
            setFeedback(store.lastSaveError ?? fallback, isError: true)
        }
        onRequestLayout?()
    }

    private func openDailyTasksInMonth() -> [(JournalEntry, LocalDate)] {
        store.entries.compactMap { entry in
            guard entry.isOpenTask, case .daily(let day) = entry.location,
                  JournalMonth(date: day) == month else { return nil }
            return (entry, day)
        }
    }

    @objc private func migrateOpenTasks() {
        guard store.isWritable else { return }
        let targets = openDailyTasksInMonth()
        guard !targets.isEmpty else { return }
        let next = month.adding(months: 1, calendar: calendar)
        var migrated = 0
        var failure: String?
        for (entry, _) in targets {
            if store.migrateEntry(id: entry.id, to: .monthly(next)) != nil {
                migrated += 1
            } else {
                failure = store.lastSaveError ?? "部分任务迁移失败"
                break
            }
        }
        palette = nil
        if let failure {
            setFeedback("已迁移 \(migrated) 条，\(failure)", isError: true)
        } else {
            setFeedback("已迁移 \(migrated) 条未完成任务到 \(next.title) 月日志", isError: false)
        }
        rebuildRows()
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
        let refMonth = entry.location.month ?? month
        let defaultDate = month.adding(months: 1, calendar: calendar).firstDay
        let palette = JournalInlinePalette(
            action: action,
            entry: entry,
            collections: collections,
            eventOptions: eventOptions,
            assignedEventID: entry.eventId,
            referenceMonth: refMonth,
            defaultDate: defaultDate,
            calendar: calendar
        )
        palette.onCancel = { [weak self] in
            self?.palette = nil
            self?.onRequestLayout?()
        }
        palette.onPickDate = { [weak self] day in
            self?.migrate(entryID: entryID, to: .daily(day))
        }
        palette.onPickMonthly = { [weak self] target in
            self?.migrate(entryID: entryID, to: .monthly(target))
        }
        palette.onPickFuture = { [weak self] target in
            self?.migrate(entryID: entryID, to: .future(target))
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
        applyMutation({ store.migrateEntry(id: entryID, to: destination) != nil }, fallback: "迁移失败")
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

    private func makeRow(for entry: JournalEntry, extraDetail: String? = nil) -> JournalEntryRowView {
        let detail = [extraDetail, JournalDetailText.make(for: entry, store: store)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let row = JournalEntryRowView(
            entry: entry,
            extraDetail: detail.isEmpty ? nil : detail,
            showsCollectionAction: true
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
        row.onEditCommit = { [weak self] id, text in self?.editEntry(id: id, text: text) ?? false }
        row.onDelete = { [weak self] id in self?.deleteEntry(id: id) }
        row.onMigrate = { [weak self] id in self?.beginPalette(action: .migrate, entryID: id) }
        row.onPlan = { [weak self] id in self?.beginPalette(action: .plan, entryID: id) }
        row.onAddToCollection = { [weak self] id in self?.beginPalette(action: .addToCollection, entryID: id) }
        row.onAssignEvent = { [weak self] id in self?.beginPalette(action: .assignEvent, entryID: id) }
        row.onRequestLayout = { [weak self] in self?.onRequestLayout?() }
        return row
    }

    private func rebuildRows() {
        monthlyRows.forEach { $0.removeFromSuperview() }
        openRows.forEach { $0.removeFromSuperview() }
        monthlyRows.removeAll()
        openRows.removeAll()
        rapidPanel.refreshEvents(store: store)
        let monthlyEntries = store.monthlyEntries(in: month)
        for entry in monthlyEntries {
            let row = makeRow(for: entry)
            addSubview(row)
            monthlyRows.append(row)
        }
        monthlyHeaderLabel.stringValue = "月志记录（\(monthlyEntries.count)）"
        monthlyEmptyLabel.stringValue = "这个月还没有月志条目。"
        monthlyEmptyLabel.isHidden = !monthlyEntries.isEmpty

        let openTasks = openDailyTasksInMonth()
        for (entry, day) in openTasks {
            let row = makeRow(for: entry, extraDetail: "日记 \(day.iso)")
            addSubview(row)
            openRows.append(row)
        }
        openHeaderLabel.stringValue = "本月日记未完成任务（\(openTasks.count)）"
        migrateMonthButton.isHidden = openTasks.isEmpty
        openEmptyLabel.stringValue = "本月日记没有未完成任务。"
        openEmptyLabel.isHidden = !openTasks.isEmpty
        calendarView.update(month: month)
        applyWritableState()
    }

    // MARK: - Layout

    func applyTypographyChange() {
        for label in [
            pageTitleLabel, legendLabel, monthTitleLabel, feedbackLabel, monthlyHeaderLabel,
            monthlyEmptyLabel, openHeaderLabel, openEmptyLabel, reflectionLabel,
            reviewFieldLabel, focusFieldLabel, reflectionStatusLabel
        ] {
            label.font = fontForLabel(label)
        }
        for button in [prevButton, currentButton, nextButton, migrateMonthButton, saveReflectionButton, discardReflectionButton] {
            button.invalidateIntrinsicContentSize()
        }
        rapidPanel.applyTypographyChange()
        reviewEditor.applyTypographyChange()
        focusEditor.applyTypographyChange()
        calendarView.needsDisplay = true
        palette?.applyTypographyChange()
        needsLayout = true
    }

    private func fontForLabel(_ label: NSTextField) -> NSFont {
        if label === pageTitleLabel { return Typography.sheetTitle }
        if label === legendLabel { return Typography.sheetHint }
        if label === monthTitleLabel { return Typography.weekRange }
        if label === feedbackLabel { return Typography.sheetHint }
        if label === monthlyHeaderLabel || label === openHeaderLabel || label === reflectionLabel {
            return Typography.sectionLabel
        }
        if label === reviewFieldLabel || label === focusFieldLabel { return Typography.sheetHint }
        if label === reflectionStatusLabel { return Typography.sheetHint }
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
        y += placeWrapped(legendLabel, font: Typography.sheetHint) + Typography.spacing(8)

        monthTitleLabel.stringValue = "\(month.title) · 月日志"
        y += placeWrapped(monthTitleLabel, font: Typography.weekRange) + Typography.spacing(8)
        y = JournalUI.flowButtons(
            [prevButton, currentButton, nextButton],
            x: side,
            startY: y,
            maxWidth: inner
        ) + Typography.spacing(10)

        let calendarHeight = calendarView.updateLayout(width: inner)
        calendarView.frame = NSRect(x: side, y: y, width: inner, height: calendarHeight)
        y += calendarHeight + Typography.spacing(10)

        let rapidHeight = rapidPanel.updateLayout(width: inner)
        rapidPanel.frame = NSRect(x: side, y: y, width: inner, height: rapidHeight)
        y += rapidHeight + Typography.spacing(4)

        if !feedbackLabel.isHidden, !feedbackLabel.stringValue.isEmpty {
            y += placeWrapped(feedbackLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            feedbackLabel.frame = .zero
        }
        y += placeSingle(monthlyHeaderLabel, font: Typography.sectionLabel) + Typography.spacing(6)
        if monthlyRows.isEmpty {
            let h = placeWrapped(monthlyEmptyLabel, font: Typography.sheetHint)
            y += h + Typography.spacing(10)
        } else {
            monthlyEmptyLabel.frame = .zero
            for row in monthlyRows {
                let h = row.updateLayout(width: inner)
                row.frame = NSRect(x: side, y: y, width: inner, height: h)
                y += h
                if let palette, row.entry.id == paletteAnchorEntryID {
                    y += Typography.spacing(5)
                    let paletteHeight = palette.updateLayout(width: inner)
                    palette.frame = NSRect(x: side, y: y, width: inner, height: paletteHeight)
                    y += paletteHeight + Typography.spacing(8)
                } else {
                    y += Typography.spacing(8)
                }
            }
            y += Typography.spacing(4)
        }

        y += placeSingle(openHeaderLabel, font: Typography.sectionLabel) + Typography.spacing(6)
        if !migrateMonthButton.isHidden {
            y = JournalUI.flowButtons([migrateMonthButton], x: side, startY: y, maxWidth: inner) + Typography.spacing(8)
        }
        if openRows.isEmpty {
            let h = placeWrapped(openEmptyLabel, font: Typography.sheetHint)
            y += h + Typography.spacing(10)
        } else {
            openEmptyLabel.frame = .zero
            for row in openRows {
                let h = row.updateLayout(width: inner)
                row.frame = NSRect(x: side, y: y, width: inner, height: h)
                y += h
                if let palette, row.entry.id == paletteAnchorEntryID {
                    y += Typography.spacing(5)
                    let paletteHeight = palette.updateLayout(width: inner)
                    palette.frame = NSRect(x: side, y: y, width: inner, height: paletteHeight)
                    y += paletteHeight + Typography.spacing(8)
                } else {
                    y += Typography.spacing(8)
                }
            }
            y += Typography.spacing(4)
        }

        y += placeSingle(reflectionLabel, font: Typography.sectionLabel) + Typography.spacing(4)
        y += placeSingle(reviewFieldLabel, font: Typography.sheetHint) + Typography.spacing(4)
        reviewEditor.applyTypographyChange()
        let editorHeight = max(
            Typography.spacing(76),
            ceil(Typography.lineHeight(Typography.reviewText) * 3) + Typography.spacing(22)
        )
        reviewEditor.frame = NSRect(x: side, y: y, width: inner, height: editorHeight)
        y += editorHeight + Typography.spacing(6)
        y += placeSingle(focusFieldLabel, font: Typography.sheetHint) + Typography.spacing(4)
        focusEditor.applyTypographyChange()
        focusEditor.frame = NSRect(x: side, y: y, width: inner, height: editorHeight)
        y += editorHeight + Typography.spacing(6)

        renderReflectionStatus()
        if !reflectionStatusLabel.isHidden, !reflectionStatusLabel.stringValue.isEmpty {
            y += placeWrapped(reflectionStatusLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            reflectionStatusLabel.frame = .zero
        }
        y = JournalUI.flowButtons(
            [saveReflectionButton, discardReflectionButton],
            x: side,
            startY: y,
            maxWidth: inner
        )
        return y + Typography.spacing(18)
    }

    func reloadFromStorePreservingState() {
        if !dirtyMonths.contains(month) {
            let stored = store.monthlyReflection(for: month)
            savedReviewBaseline = stored?.review ?? ""
            savedFocusBaseline = stored?.nextFocus ?? ""
            if reviewEditor.string != savedReviewBaseline { reviewEditor.string = savedReviewBaseline }
            if focusEditor.string != savedFocusBaseline { focusEditor.string = savedFocusBaseline }
        }
        rapidPanel.refreshCollections(store.collections)
        rapidPanel.refreshEvents(store: store)
        applyWritableState()
        rebuildRows()
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugMonthTitleLabel: NSTextField { monthTitleLabel }
    var debugPrevButton: NSButton { prevButton }
    var debugCurrentButton: NSButton { currentButton }
    var debugNextButton: NSButton { nextButton }
    var debugCalendarView: MonthCalendarView { calendarView }
    var debugRapidPanel: JournalRapidLogPanel { rapidPanel }
    var debugFeedbackLabel: NSTextField { feedbackLabel }
    var debugMigrateMonthButton: NSButton { migrateMonthButton }
    var debugMonthlyRows: [JournalEntryRowView] { monthlyRows }
    var debugOpenRows: [JournalEntryRowView] { openRows }
    var debugPalette: JournalInlinePalette? { palette }
    var debugReviewEditor: JournalReflectionEditor { reviewEditor }
    var debugFocusEditor: JournalReflectionEditor { focusEditor }
    var debugReflectionStatusLabel: NSTextField { reflectionStatusLabel }
    var debugSaveReflectionButton: NSButton { saveReflectionButton }
    var debugDiscardReflectionButton: NSButton { discardReflectionButton }
}
