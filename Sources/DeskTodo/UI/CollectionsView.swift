import AppKit
import DeskTodoCore

/// A collection card in the Collections list.
final class CollectionRowView: NSView {
    let collection: JournalCollection
    let entryCount: Int
    var isWritable: Bool = true {
        didSet { applyWritableState() }
    }
    var onOpen: ((UUID) -> Void)?
    var onRename: ((UUID) -> Void)?
    var onToggleArchive: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    let dotLabel = JournalUI.singleLineLabel("●", font: Typography.row, color: Palette.accent)
    let nameLabel = JournalUI.wrappingLabel(font: Typography.row, color: Palette.ink)
    let metaLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkSecondary)
    let openButton = PillButton(title: "打开")
    let renameButton = PillButton(title: "重命名")
    let archiveButton = PillButton(title: "归档")
    let deleteButton = PillButton(title: "删除")

    private var nameFrame: NSRect = .zero
    private var metaFrame: NSRect = .zero
    private var buttons: [PillButton] = []

    override var isFlipped: Bool { true }

    init(collection: JournalCollection, entryCount: Int) {
        self.collection = collection
        self.entryCount = entryCount
        super.init(frame: .zero)
        dotLabel.textColor = JournalUI.color(forHex: collection.colorHex)
        nameLabel.stringValue = collection.name
        nameLabel.maximumNumberOfLines = 0
        nameLabel.lineBreakMode = .byWordWrapping
        metaLabel.stringValue = "\(entryCount) 条记录\(collection.isArchived ? " · 已归档" : "")"
        metaLabel.maximumNumberOfLines = 0
        metaLabel.lineBreakMode = .byWordWrapping
        addSubview(dotLabel)
        addSubview(nameLabel)
        addSubview(metaLabel)
        archiveButton.titleText = collection.isArchived ? "恢复" : "归档"
        buttons = [openButton, renameButton, archiveButton, deleteButton]
        for button in buttons {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            addSubview(button)
        }
        openButton.action = #selector(openPressed)
        renameButton.action = #selector(renamePressed)
        archiveButton.action = #selector(archivePressed)
        deleteButton.action = #selector(deletePressed)
        openButton.toolTip = "打开合集查看与添加条目"
        archiveButton.toolTip = collection.isArchived ? "取消归档" : "归档后仍保留记录"
        deleteButton.toolTip = "删除合集（条目移到创建当天日志，不删除记录）"
        applyWritableState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyWritableState() {
        openButton.isEnabled = true
        renameButton.isEnabled = isWritable
        archiveButton.isEnabled = isWritable
        deleteButton.isEnabled = isWritable
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let pad = Typography.spacing(12)
        let inner = max(60, width - pad * 2)
        var y = pad
        dotLabel.font = Typography.row
        let dotW = ceil(Draw.textSize("●", font: Typography.row).width) + Typography.spacing(6)
        dotLabel.frame = NSRect(x: pad, y: y, width: dotW, height: ceil(Typography.lineHeight(Typography.row)) + 2)
        let textW = max(40, inner - dotW)
        nameLabel.font = Typography.row
        let nameH = max(
            ceil(Typography.lineHeight(Typography.row)),
            JournalUI.wrappedHeight(collection.name, font: Typography.row, width: textW - 4)
        )
        nameFrame = NSRect(x: pad + dotW, y: y, width: textW, height: nameH + 4)
        nameLabel.frame = nameFrame
        y += nameH + 4 + Typography.spacing(3)
        metaLabel.font = Typography.sheetHint
        let metaH = max(
            ceil(Typography.lineHeight(Typography.sheetHint)),
            JournalUI.wrappedHeight(metaLabel.stringValue, font: Typography.sheetHint, width: inner - 4)
        )
        metaFrame = NSRect(x: pad, y: y, width: inner, height: metaH + 4)
        metaLabel.frame = metaFrame
        y += metaH + 4 + Typography.spacing(8)
        y = JournalUI.flowButtons(buttons, x: pad, startY: y, maxWidth: inner)
        frame = NSRect(x: frame.minX, y: frame.minY, width: width, height: y + pad)
        return frame.height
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
    }

    @objc private func openPressed() { onOpen?(collection.id) }
    @objc private func renamePressed() { onRename?(collection.id) }
    @objc private func archivePressed() { onToggleArchive?(collection.id) }
    @objc private func deletePressed() { onDelete?(collection.id) }

    var debugOpenButton: NSButton { openButton }
    var debugRenameButton: NSButton { renameButton }
    var debugArchiveButton: NSButton { archiveButton }
    var debugDeleteButton: NSButton { deleteButton }
}

/// Collections page. Shows the list/create/rename/archive/delete controls or
/// the selected collection detail with rapid logging and referenced logs.
final class CollectionsView: NSView, JournalDocumentPage {
    let store: BulletJournalStore
    let calendar: Calendar

    var onRequestLayout: (() -> Void)?
    var confirmDeleteEntry: ((JournalEntry) -> Bool)?
    var confirmDeleteCollection: ((JournalCollection) -> Bool)?

    let pageTitleLabel = JournalUI.singleLineLabel("合集", font: Typography.sheetTitle, color: Palette.ink)
    let subtitleLabel = JournalUI.wrappingLabel(
        "把相关的任务、事件和笔记汇聚到一起；日志条目加入合集只做引用，不会复制内容。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let newButton = PillButton(title: "新建合集", prominent: true)
    let formBar = JournalEntryInputBar()
    let formHintLabel = JournalUI.wrappingLabel(
        "输入合集名称后回车；名称不能为空或重复。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let formCancelButton = PillButton(title: "取消新建")
    let listFeedbackLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.danger)
    let archivedHeaderLabel = JournalUI.singleLineLabel("已归档", font: Typography.sectionLabel, color: Palette.inkSecondary)
    let emptyListLabel = JournalUI.wrappingLabel(
        "还没有合集。点击「新建合集」创建第一个合集。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )

    let backButton = PillButton(title: "‹ 全部合集")
    let detailTitleLabel = JournalUI.wrappingLabel(font: Typography.sheetTitle, color: Palette.ink)
    let detailMetaLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkSecondary)
    let detailArchiveButton = PillButton(title: "归档合集")
    let detailRenameButton = PillButton(title: "重命名")
    let detailDeleteButton = PillButton(title: "删除合集")
    let detailFeedbackLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.danger)
    let detailRapidPanel = JournalRapidLogPanel(placeholder: "在合集中添加条目…")
    let detailEmptyLabel = JournalUI.wrappingLabel(
        "这个合集还没有条目。可以在上方添加，或到日记中把记录加入此合集。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )

    private(set) var activeRows: [CollectionRowView] = []
    private(set) var archivedRows: [CollectionRowView] = []
    private(set) var detailRows: [JournalEntryRowView] = []
    private(set) var selectedCollectionID: UUID?
    private(set) var editingCollectionID: UUID?
    private var isCreatingCollection = false
    private(set) var palette: JournalInlinePalette? {
        didSet {
            if oldValue !== palette { oldValue?.removeFromSuperview() }
        }
    }
    private var paletteAnchorEntryID: UUID?

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "collections" }

    init(store: BulletJournalStore, calendar: Calendar = .weeklyPlan()) {
        self.store = store
        self.calendar = calendar
        super.init(frame: .zero)
        configureUI()
        rebuildListRows()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureUI() {
        for label in [
            pageTitleLabel, subtitleLabel, formHintLabel, listFeedbackLabel,
            archivedHeaderLabel, emptyListLabel, detailTitleLabel, detailMetaLabel,
            detailFeedbackLabel, detailEmptyLabel
        ] {
            label.maximumNumberOfLines = label === pageTitleLabel || label === archivedHeaderLabel ? 1 : 0
            label.lineBreakMode = .byWordWrapping
            addSubview(label)
        }
        listFeedbackLabel.isHidden = true
        detailFeedbackLabel.isHidden = true
        emptyListLabel.isHidden = true
        detailEmptyLabel.isHidden = true
        for button in [newButton, formCancelButton, backButton, detailArchiveButton, detailRenameButton, detailDeleteButton] {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            addSubview(button)
        }
        newButton.action = #selector(newCollectionPressed)
        formCancelButton.action = #selector(cancelFormPressed)
        formCancelButton.isHidden = true
        backButton.action = #selector(backPressed)
        detailArchiveButton.action = #selector(detailArchivePressed)
        detailRenameButton.action = #selector(detailRenamePressed)
        detailDeleteButton.action = #selector(detailDeletePressed)

        formBar.placeholder = "新合集名称"
        formBar.passesEmptyToCommit = true
        formBar.submitButton.titleText = "创建合集"
        formBar.onCommit = { [weak self] raw in
            self?.commitForm(raw) ?? false
        }
        addSubview(formBar)

        detailRapidPanel.onSubmit = { [weak self] input in
            self?.addDetailEntry(input) ?? false
        }
        detailRapidPanel.onRequestLayout = { [weak self] in
            self?.onRequestLayout?()
        }
        detailRapidPanel.configureCollectionCreation(store: store)
        detailRapidPanel.refreshCollections(store.collections)
        detailRapidPanel.refreshEvents(store: store)
        addSubview(detailRapidPanel)
        applyWritableState()
    }

    private func applyWritableState() {
        let writable = store.isWritable
        formBar.isWritable = writable
        newButton.isEnabled = writable
        detailRapidPanel.isWritable = writable
        detailArchiveButton.isEnabled = writable
        detailRenameButton.isEnabled = writable
        detailDeleteButton.isEnabled = writable
        for row in activeRows { row.isWritable = writable }
        for row in archivedRows { row.isWritable = writable }
        for row in detailRows { row.isWritable = writable }
        if !writable {
            palette = nil
            paletteAnchorEntryID = nil
        }
    }

    private func applyModeVisibility() {
        let showingDetail = selectedCollectionID != nil
        let showingForm = !showingDetail && (isCreatingCollection || editingCollectionID != nil)
        for view in [pageTitleLabel, subtitleLabel] {
            view.isHidden = showingDetail
        }
        newButton.isHidden = showingDetail || showingForm
        formBar.isHidden = !showingForm
        formHintLabel.isHidden = !showingForm
        formCancelButton.isHidden = !showingForm
        listFeedbackLabel.isHidden = showingDetail || listFeedbackLabel.stringValue.isEmpty
        archivedHeaderLabel.isHidden = showingDetail || archivedRows.isEmpty
        emptyListLabel.isHidden = showingDetail || !store.collections.isEmpty
        for view in [
            backButton, detailTitleLabel, detailMetaLabel, detailArchiveButton,
            detailRenameButton, detailDeleteButton, detailRapidPanel
        ] {
            view.isHidden = !showingDetail
        }
        detailFeedbackLabel.isHidden = !showingDetail || detailFeedbackLabel.stringValue.isEmpty
        detailEmptyLabel.isHidden = !showingDetail || !detailRows.isEmpty
        for row in activeRows { row.isHidden = showingDetail }
        for row in archivedRows { row.isHidden = showingDetail }
        for row in detailRows { row.isHidden = !showingDetail }
    }

    // MARK: - Navigation

    func open(collectionID: UUID?) {
        selectedCollectionID = collectionID.flatMap { store.collection(id: $0) == nil ? nil : $0 }
        palette = nil
        setListFeedback(nil)
        setDetailFeedback(nil)
        if selectedCollectionID != nil {
            editingCollectionID = nil
            resetFormToCreate()
            rebuildDetailRows()
        }
        applyModeVisibility()
        onRequestLayout?()
    }

    @objc private func backPressed() {
        selectedCollectionID = nil
        palette = nil
        setDetailFeedback(nil)
        rebuildListRows()
        applyModeVisibility()
        onRequestLayout?()
    }

    // MARK: - Form

    private func resetFormToCreate() {
        editingCollectionID = nil
        isCreatingCollection = false
        formBar.placeholder = "新合集名称"
        formBar.submitButton.titleText = "创建合集"
        formBar.textField.stringValue = ""
        formCancelButton.titleText = "取消新建"
        formHintLabel.stringValue = "输入合集名称后回车；名称不能为空或重复。"
        if formBar.textField.currentEditor() != nil {
            window?.makeFirstResponder(nil)
        }
    }

    @objc private func newCollectionPressed() {
        guard store.isWritable else { return }
        selectedCollectionID = nil
        resetFormToCreate()
        isCreatingCollection = true
        setListFeedback(nil)
        rebuildListRows()
        applyModeVisibility()
        onRequestLayout?()
        formBar.focus()
    }

    @objc private func cancelFormPressed() {
        resetFormToCreate()
        setListFeedback(nil)
        applyModeVisibility()
        onRequestLayout?()
    }

    private func beginRename(collection: JournalCollection) {
        guard store.isWritable else { return }
        selectedCollectionID = nil
        resetFormToCreate()
        editingCollectionID = collection.id
        formBar.placeholder = "合集名称"
        formBar.submitButton.titleText = "保存名称"
        formBar.textField.stringValue = collection.name
        formCancelButton.titleText = "取消重命名"
        formHintLabel.stringValue = "正在重命名「\(collection.name)」；留空或重复名称不会保存。"
        setListFeedback(nil)
        rebuildListRows()
        applyModeVisibility()
        onRequestLayout?()
        formBar.focus()
        if let editor = formBar.textField.currentEditor() {
            editor.selectedRange = NSRange(location: (collection.name as NSString).length, length: 0)
        }
    }

    private func commitForm(_ raw: String) -> Bool {
        guard store.isWritable else {
            setListFeedback(store.writeProtection?.title ?? "数据写保护中，无法修改合集", isError: true)
            onRequestLayout?()
            return false
        }
        let trimmed = JournalValidation.normalizeLine(raw)
        if let editingID = editingCollectionID {
            guard let existing = store.collection(id: editingID) else {
                resetFormToCreate()
                setListFeedback("原合集已不存在", isError: true)
                onRequestLayout?()
                return false
            }
            if let issue = JournalValidation.collectionNameIssue(raw, excluding: editingID, in: store.collections) {
                setListFeedback(issue, isError: true)
                onRequestLayout?()
                return false
            }
            if trimmed == existing.name {
                resetFormToCreate()
                setListFeedback("内容未更改", isError: false)
                rebuildListRows()
                onRequestLayout?()
                return true
            }
            guard store.updateCollection(id: editingID, name: trimmed, colorHex: existing.colorHex) else {
                setListFeedback(store.lastSaveError ?? "保存合集名称失败", isError: true)
                onRequestLayout?()
                return false
            }
            resetFormToCreate()
            setListFeedback("已重命名合集", isError: false)
            rebuildListRows()
            onRequestLayout?()
            return true
        }

        if let issue = JournalValidation.collectionNameIssue(raw, in: store.collections) {
            setListFeedback(issue, isError: true)
            onRequestLayout?()
            return false
        }
        guard let created = store.addCollection(name: trimmed) else {
            setListFeedback(store.lastSaveError ?? "创建合集失败", isError: true)
            onRequestLayout?()
            return false
        }
        setListFeedback("已创建合集：\(created.name)", isError: false)
        resetFormToCreate()
        rebuildListRows()
        onRequestLayout?()
        return true
    }

    // MARK: - List actions

    private func setListFeedback(_ message: String?, isError: Bool = true) {
        listFeedbackLabel.stringValue = message ?? ""
        listFeedbackLabel.isHidden = (message ?? "").isEmpty
        listFeedbackLabel.textColor = isError ? Palette.danger : Palette.accent
    }

    private func setDetailFeedback(_ message: String?, isError: Bool = true) {
        detailFeedbackLabel.stringValue = message ?? ""
        detailFeedbackLabel.isHidden = (message ?? "").isEmpty
        detailFeedbackLabel.textColor = isError ? Palette.danger : Palette.accent
    }

    private func rebuildListRows() {
        activeRows.forEach { $0.removeFromSuperview() }
        archivedRows.forEach { $0.removeFromSuperview() }
        activeRows.removeAll()
        archivedRows.removeAll()
        for collection in store.collections {
            let row = CollectionRowView(
                collection: collection,
                entryCount: store.collectionEntries(id: collection.id).count
            )
            row.onOpen = { [weak self] id in self?.open(collectionID: id) }
            row.onRename = { [weak self] id in
                guard let self, let collection = self.store.collection(id: id) else { return }
                self.beginRename(collection: collection)
            }
            row.onToggleArchive = { [weak self] id in self?.toggleArchive(id: id) }
            row.onDelete = { [weak self] id in self?.deleteCollection(id: id) }
            row.isWritable = store.isWritable
            addSubview(row)
            if collection.isArchived {
                archivedRows.append(row)
            } else {
                activeRows.append(row)
            }
        }
        emptyListLabel.isHidden = !store.collections.isEmpty
        archivedHeaderLabel.isHidden = archivedRows.isEmpty
        applyWritableState()
    }

    private func toggleArchive(id: UUID) {
        guard store.isWritable, let collection = store.collection(id: id) else { return }
        guard store.archiveCollection(id: id, archived: !collection.isArchived) else {
            setListFeedback(store.lastSaveError ?? "归档操作失败", isError: true)
            onRequestLayout?()
            return
        }
        setListFeedback(collection.isArchived ? "已恢复合集" : "已归档合集", isError: false)
        rebuildListRows()
        if selectedCollectionID == id { rebuildDetailRows() }
        onRequestLayout?()
    }

    private func deleteCollection(id: UUID) {
        guard store.isWritable, let collection = store.collection(id: id) else { return }
        let confirmed = confirmDeleteCollection?(collection)
            ?? JournalUI.confirmDeleteCollection(collection, parentWindow: window)
        guard confirmed else { return }
        guard store.deleteCollection(id: id) else {
            setListFeedback(store.lastSaveError ?? "删除合集失败", isError: true)
            onRequestLayout?()
            return
        }
        if selectedCollectionID == id {
            selectedCollectionID = nil
            palette = nil
        }
        if editingCollectionID == id { resetFormToCreate() }
        setListFeedback("已删除合集，条目仍保留在日志中", isError: false)
        rebuildListRows()
        onRequestLayout?()
    }

    // MARK: - Detail actions

    private func rebuildDetailRows() {
        detailRows.forEach { $0.removeFromSuperview() }
        detailRows.removeAll()
        guard let id = selectedCollectionID, let collection = store.collection(id: id) else {
            detailEmptyLabel.isHidden = true
            return
        }
        detailRapidPanel.refreshCollections(store.collections)
        detailRapidPanel.refreshEvents(store: store)
        detailTitleLabel.stringValue = collection.name
        let count = store.collectionEntries(id: id).count
        detailMetaLabel.stringValue = "\(count) 条记录\(collection.isArchived ? " · 已归档" : "") · 条目可完成、迁移或移出合集"
        detailArchiveButton.titleText = collection.isArchived ? "恢复合集" : "归档合集"
        for entry in store.collectionEntries(id: id) {
            let isReferenced = entry.location != .collection(id)
            var extras: [String] = []
            if isReferenced {
                extras.append("来自 \(JournalDetailText.locationTitle(entry.location, store: store))")
            }
            if let detail = JournalDetailText.make(for: entry, store: store) {
                extras.append(detail)
            }
            let row = JournalEntryRowView(
                entry: entry,
                extraDetail: extras.isEmpty ? nil : extras.joined(separator: " · "),
                showsCollectionAction: false,
                showsRemoveCollectionAction: isReferenced
            )
            row.onComplete = { [weak self] entryID in
                self?.applyDetailMutation({ self?.store.toggleTaskCompletion(id: entryID) ?? false }, fallback: "无法完成任务")
            }
            row.onReopen = { [weak self] entryID in
                self?.applyDetailMutation({ self?.store.reopenEntry(id: entryID) ?? false }, fallback: "无法恢复任务")
            }
            row.onCancel = { [weak self] entryID in
                self?.applyDetailMutation({ self?.store.cancelEntry(id: entryID) ?? false }, fallback: "无法取消任务")
            }
            row.onEditCommit = { [weak self] entryID, text in
                self?.editDetailEntry(id: entryID, text: text) ?? false
            }
            row.onDelete = { [weak self] entryID in self?.deleteDetailEntry(id: entryID) }
            row.onMigrate = { [weak self] entryID in self?.beginPalette(action: .migrate, entryID: entryID) }
            row.onPlan = { [weak self] entryID in self?.beginPalette(action: .plan, entryID: entryID) }
            row.onAssignEvent = { [weak self] entryID in self?.beginPalette(action: .assignEvent, entryID: entryID) }
            row.onRemoveFromCollection = { [weak self] entryID in
                self?.removeFromCurrentCollection(entryID: entryID)
            }
            row.onRequestLayout = { [weak self] in self?.onRequestLayout?() }
            row.isWritable = store.isWritable
            addSubview(row)
            detailRows.append(row)
        }
        detailEmptyLabel.isHidden = !detailRows.isEmpty
        applyWritableState()
    }

    private func addDetailEntry(_ input: RapidLogInput) -> Bool {
        guard store.isWritable else {
            setDetailFeedback(store.writeProtection?.title ?? "数据写保护中，无法新增记录", isError: true)
            onRequestLayout?()
            return false
        }
        guard let id = selectedCollectionID, store.collection(id: id) != nil else { return false }
        let collectionID = detailRapidPanel.selectedCollectionID
        let references = collectionID.map { [$0] } ?? []
        let eventID = input.kind == .task ? detailRapidPanel.selectedEventID : nil
        guard store.addEntry(
            kind: input.kind,
            text: input.text,
            location: .collection(id),
            collectionIds: references,
            eventId: eventID
        ) != nil else {
            setDetailFeedback(store.lastSaveError ?? "添加失败", isError: true)
            onRequestLayout?()
            return false
        }
        var notices: [String] = []
        if let collectionID, collectionID != id,
           let name = store.collection(id: collectionID)?.name {
            notices.append("已加入合集「\(name)」")
        }
        if let eventID, let parentEvent = store.entry(id: eventID), parentEvent.kind == .event {
            notices.append("已归属事件「\(parentEvent.text)」")
        }
        setDetailFeedback(notices.isEmpty ? nil : notices.joined(separator: " · "), isError: false)
        rebuildDetailRows()
        onRequestLayout?()
        return true
    }

    private func applyDetailMutation(_ operation: () -> Bool, fallback: String) {
        if operation() {
            palette = nil
            setDetailFeedback(nil)
            rebuildDetailRows()
        } else {
            setDetailFeedback(store.lastSaveError ?? fallback, isError: true)
        }
        onRequestLayout?()
    }

    private func editDetailEntry(id: UUID, text: String) -> Bool {
        guard store.updateEntry(id: id, text: text) else {
            setDetailFeedback(store.lastSaveError ?? "编辑失败", isError: true)
            onRequestLayout?()
            return false
        }
        setDetailFeedback(nil)
        rebuildDetailRows()
        onRequestLayout?()
        return true
    }

    private func deleteDetailEntry(id: UUID) {
        guard let entry = store.entry(id: id) else { return }
        let confirmed = confirmDeleteEntry?(entry) ?? JournalUI.confirmDeleteEntry(entry, parentWindow: window)
        guard confirmed else { return }
        applyDetailMutation({ store.deleteEntry(id: id) }, fallback: "删除失败")
    }

    private func removeFromCurrentCollection(entryID: UUID) {
        guard store.isWritable, let collectionID = selectedCollectionID else { return }
        if store.removeEntryFromCollection(entryID: entryID, collectionID: collectionID) {
            setDetailFeedback("已从合集移出，原记录仍保留在日志中", isError: false)
            palette = nil
            rebuildDetailRows()
        } else {
            setDetailFeedback(store.lastSaveError ?? "移出合集失败", isError: true)
        }
        onRequestLayout?()
    }

    private func beginPalette(action: JournalInlinePalette.Action, entryID: UUID) {
        guard store.isWritable, let entry = store.entry(id: entryID) else { return }
        if self.palette?.action == action && paletteAnchorEntryID == entryID {
            self.palette = nil
            paletteAnchorEntryID = nil
            onRequestLayout?()
            return
        }
        let today = store.today
        let eventOptions = action == .assignEvent
            ? JournalDetailText.eventOptions(for: store)
            : []
        let palette = JournalInlinePalette(
            action: action,
            entry: entry,
            eventOptions: eventOptions,
            assignedEventID: entry.eventId,
            referenceMonth: JournalMonth(date: today),
            defaultDate: today.adding(days: 1, calendar: calendar),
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
        palette.onPickEvent = { [weak self] eventID in
            self?.assignEvent(entryID: entryID, eventID: eventID)
        }
        paletteAnchorEntryID = entryID
        self.palette = palette
        addSubview(palette)
        onRequestLayout?()
    }

    private func migrate(entryID: UUID, to destination: JournalEntryLocation) {
        applyDetailMutation(
            { store.migrateEntry(id: entryID, to: destination) != nil },
            fallback: "迁移失败"
        )
    }

    private func assignEvent(entryID: UUID, eventID: UUID?) {
        guard let entry = store.entry(id: entryID) else { return }
        if entry.eventId == eventID {
            palette = nil
            setDetailFeedback(
                eventID == nil ? "该任务未归属任何事件" : "该任务已归属此事件",
                isError: false
            )
            onRequestLayout?()
            return
        }
        guard store.setTaskEvent(id: entryID, eventID: eventID) else {
            setDetailFeedback(store.lastSaveError ?? "无法更新事件归属", isError: true)
            onRequestLayout?()
            return
        }
        let eventName = eventID.flatMap { store.entry(id: $0)?.text }
        palette = nil
        setDetailFeedback(
            eventName.map { "已归属事件「\($0)」" } ?? "已取消事件归属",
            isError: false
        )
        rebuildDetailRows()
        onRequestLayout?()
    }

    @objc private func detailArchivePressed() {
        guard let id = selectedCollectionID else { return }
        toggleArchive(id: id)
        if selectedCollectionID == id { rebuildDetailRows() }
    }

    @objc private func detailRenamePressed() {
        guard let id = selectedCollectionID, let collection = store.collection(id: id) else { return }
        beginRename(collection: collection)
    }

    @objc private func detailDeletePressed() {
        guard let id = selectedCollectionID else { return }
        deleteCollection(id: id)
    }

    // MARK: - Layout

    func applyTypographyChange() {
        for label in [
            pageTitleLabel, subtitleLabel, formHintLabel, listFeedbackLabel,
            archivedHeaderLabel, emptyListLabel, detailTitleLabel, detailMetaLabel,
            detailFeedbackLabel, detailEmptyLabel
        ] {
            label.font = fontFor(label)
        }
        for button in [newButton, formCancelButton, backButton, detailArchiveButton, detailRenameButton, detailDeleteButton] {
            button.invalidateIntrinsicContentSize()
        }
        formBar.applyTypographyChange()
        detailRapidPanel.applyTypographyChange()
        palette?.applyTypographyChange()
        needsLayout = true
    }

    private func fontFor(_ label: NSTextField) -> NSFont {
        if label === pageTitleLabel || label === detailTitleLabel { return Typography.sheetTitle }
        if label === archivedHeaderLabel { return Typography.sectionLabel }
        if label === subtitleLabel || label === formHintLabel || label === listFeedbackLabel
            || label === emptyListLabel || label === detailFeedbackLabel || label === detailEmptyLabel {
            return Typography.sheetHint
        }
        if label === detailMetaLabel { return Typography.sheetHint }
        return Typography.sheetHint
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        applyModeVisibility()
        if selectedCollectionID != nil {
            return updateDetailLayout(width: width)
        }
        return updateListLayout(width: width)
    }

    private func updateListLayout(width: CGFloat) -> CGFloat {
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
        y += placeWrapped(subtitleLabel, font: Typography.sheetHint) + Typography.spacing(8)
        if !newButton.isHidden {
            y = JournalUI.flowButtons([newButton], x: side, startY: y, maxWidth: inner) + Typography.spacing(8)
        }

        if !formBar.isHidden {
            let barHeight = JournalEntryInputBar.preferredHeight()
            formBar.frame = NSRect(x: side, y: y, width: inner, height: barHeight)
            formBar.needsLayout = true
            formBar.layoutSubtreeIfNeeded()
            y += barHeight + Typography.spacing(6)
            if !formHintLabel.isHidden {
                y += placeWrapped(formHintLabel, font: Typography.sheetHint) + Typography.spacing(4)
            } else {
                formHintLabel.frame = .zero
            }
            if !formCancelButton.isHidden {
                y = JournalUI.flowButtons([formCancelButton], x: side, startY: y, maxWidth: inner) + Typography.spacing(6)
            } else {
                formCancelButton.frame = .zero
            }
        } else {
            formBar.frame = .zero
            formHintLabel.frame = .zero
            formCancelButton.frame = .zero
        }
        if !listFeedbackLabel.isHidden, !listFeedbackLabel.stringValue.isEmpty {
            y += placeWrapped(listFeedbackLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            listFeedbackLabel.frame = .zero
        }
        if !emptyListLabel.isHidden {
            y += placeWrapped(emptyListLabel, font: Typography.sheetHint) + Typography.spacing(8)
        } else {
            emptyListLabel.frame = .zero
        }
        for row in activeRows {
            let h = row.updateLayout(width: inner)
            row.frame = NSRect(x: side, y: y, width: inner, height: h)
            y += h + Typography.spacing(8)
        }
        if !archivedHeaderLabel.isHidden {
            y += Typography.spacing(6)
            y += placeSingle(archivedHeaderLabel, font: Typography.sectionLabel) + Typography.spacing(6)
            for row in archivedRows {
                let h = row.updateLayout(width: inner)
                row.frame = NSRect(x: side, y: y, width: inner, height: h)
                y += h + Typography.spacing(8)
            }
        } else {
            archivedHeaderLabel.frame = .zero
        }
        return y + Typography.spacing(18)
    }

    private func updateDetailLayout(width: CGFloat) -> CGFloat {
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

        y = JournalUI.flowButtons([backButton], x: side, startY: y, maxWidth: inner) + Typography.spacing(8)
        y += placeWrapped(detailTitleLabel, font: Typography.sheetTitle) + Typography.spacing(3)
        y += placeWrapped(detailMetaLabel, font: Typography.sheetHint) + Typography.spacing(8)
        y = JournalUI.flowButtons(
            [detailRenameButton, detailArchiveButton, detailDeleteButton],
            x: side,
            startY: y,
            maxWidth: inner
        ) + Typography.spacing(8)
        if !detailFeedbackLabel.isHidden, !detailFeedbackLabel.stringValue.isEmpty {
            y += placeWrapped(detailFeedbackLabel, font: Typography.sheetHint) + Typography.spacing(6)
        } else {
            detailFeedbackLabel.frame = .zero
        }
        let rapidHeight = detailRapidPanel.updateLayout(width: inner)
        detailRapidPanel.frame = NSRect(x: side, y: y, width: inner, height: rapidHeight)
        y += rapidHeight + Typography.spacing(10)
        if detailRows.isEmpty {
            detailEmptyLabel.font = Typography.sheetHint
            let h = placeWrapped(detailEmptyLabel, font: Typography.sheetHint)
            y += h + Typography.spacing(10)
        } else {
            detailEmptyLabel.frame = .zero
            for row in detailRows {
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
        }
        return y + Typography.spacing(18)
    }

    func reloadFromStorePreservingState() {
        applyWritableState()
        if let id = selectedCollectionID {
            if store.collection(id: id) == nil {
                selectedCollectionID = nil
                palette = nil
                rebuildListRows()
            } else {
                rebuildDetailRows()
            }
        } else {
            rebuildListRows()
        }
        applyWritableState()
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugNewButton: NSButton { newButton }
    var debugFormBar: JournalEntryInputBar { formBar }
    var debugFormHintLabel: NSTextField { formHintLabel }
    var debugFormCancelButton: NSButton { formCancelButton }
    var debugIsCreatingCollection: Bool { isCreatingCollection }
    var debugListFeedbackLabel: NSTextField { listFeedbackLabel }
    var debugFeedbackHidden: Bool { listFeedbackLabel.isHidden }
    var debugActiveRows: [CollectionRowView] { activeRows }
    var debugArchivedRows: [CollectionRowView] { archivedRows }
    var debugBackButton: NSButton { backButton }
    var debugDetailTitleLabel: NSTextField { detailTitleLabel }
    var debugDetailArchiveButton: NSButton { detailArchiveButton }
    var debugDetailRenameButton: NSButton { detailRenameButton }
    var debugDetailDeleteButton: NSButton { detailDeleteButton }
    var debugDetailFeedbackLabel: NSTextField { detailFeedbackLabel }
    var debugDetailRapidPanel: JournalRapidLogPanel { detailRapidPanel }
    var debugDetailRows: [JournalEntryRowView] { detailRows }
    var debugEmptyListLabel: NSTextField { emptyListLabel }
    var debugDetailEmptyLabel: NSTextField { detailEmptyLabel }
    var debugPalette: JournalInlinePalette? { palette }
    var debugSelectedCollectionID: UUID? { selectedCollectionID }
}
