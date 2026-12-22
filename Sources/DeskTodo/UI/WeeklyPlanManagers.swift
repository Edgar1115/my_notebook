import AppKit
import DeskTodoCore

// MARK: - Template manager

enum TemplateManagerAction {
    case done
    case newTemplate
    case editTemplate(UUID)
}

final class TemplateRowView: NSView {
    static let rowHeight: CGFloat = 46

    let template: WeeklyTaskTemplate
    private let category: TaskCategory
    var onEdit: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private let editButton = PillButton(title: "编辑")
    private let deleteButton = PillButton(title: "删除")

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(template: WeeklyTaskTemplate, category: TaskCategory) {
        self.template = template
        self.category = category
        super.init(frame: .zero)
        editButton.target = self
        editButton.action = #selector(editPressed)
        editButton.toolTip = "编辑周期模板（只影响未来的周）"
        addSubview(editButton)
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.toolTip = "删除周期模板（已生成的周保留）"
        addSubview(deleteButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        deleteButton.frame = NSRect(x: bounds.width - 8 - 40, y: (bounds.height - 24) / 2, width: 40, height: 24)
        editButton.frame = NSRect(x: deleteButton.frame.minX - 4 - 40, y: (bounds.height - 24) / 2, width: 40, height: 24)
    }

    @objc private func editPressed() { onEdit?(template.id) }
    @objc private func deletePressed() { onDelete?(template.id) }

    override func draw(_ dirtyRect: NSRect) {
        let textRight = (editButton.frame.minX - 8)
        let titleRect = NSRect(x: 8, y: 5, width: max(40, textRight - 8), height: 18)
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail
        (template.title as NSString).draw(
            in: titleRect,
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: Palette.ink,
                .paragraphStyle: titleStyle
            ]
        )

        let time = PlanTime.rangeOrLabel(
            startMinute: template.startMinute,
            timeLabel: template.timeLabel,
            durationMinutes: template.durationMinutes
        )
        let meta = "\(Weekday.summary(template.weekdays)) · \(time) · \(PlanDuration.text(template.durationMinutes)) · \(category.name)"
        let metaRect = NSRect(x: 8, y: 24, width: max(40, textRight - 8), height: 15)
        let metaStyle = NSMutableParagraphStyle()
        metaStyle.lineBreakMode = .byTruncatingTail
        (meta as NSString).draw(
            in: metaRect,
            withAttributes: [
                .font: Typography.rowMeta,
                .foregroundColor: Palette.inkSecondary,
                .paragraphStyle: metaStyle
            ]
        )

        Palette.hairline.setFill()
        NSRect(x: 4, y: bounds.height - 1, width: bounds.width - 8, height: 1).fill()
    }
}

final class TemplateListDocumentView: NSView {
    var onEdit: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private var rowViews: [TemplateRowView] = []
    private let sideInset: CGFloat = 4

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @discardableResult
    func reload(templates: [WeeklyTaskTemplate], store: WeeklyPlanStore, width: CGFloat) -> CGFloat {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        let rowWidth = max(80, width - sideInset * 2)
        var y: CGFloat = 2
        for template in templates {
            let category = store.category(id: template.categoryId)
                ?? TaskCategory(id: template.categoryId, name: "未分类", colorHex: "#6B7280")
            let row = TemplateRowView(template: template, category: category)
            row.frame = NSRect(x: sideInset, y: y, width: rowWidth, height: TemplateRowView.rowHeight)
            row.onEdit = { [weak self] id in self?.onEdit?(id) }
            row.onDelete = { [weak self] id in self?.onDelete?(id) }
            addSubview(row)
            row.needsLayout = true
            row.layoutSubtreeIfNeeded()
            rowViews.append(row)
            y += TemplateRowView.rowHeight
        }
        y += 4
        needsDisplay = true
        return templates.isEmpty ? max(120, y) : y
    }

    var debugRows: [TemplateRowView] { rowViews }
    var isEmpty: Bool { rowViews.isEmpty }

    override func draw(_ dirtyRect: NSRect) {
        guard rowViews.isEmpty else { return }
        Draw.centeredText(
            "还没有周期任务",
            centerX: bounds.midX,
            top: 28,
            font: Typography.emptySmall,
            color: Palette.inkSecondary
        )
        Draw.centeredText(
            "新建后每周会按所选星期自动排入。",
            centerX: bounds.midX,
            top: 50,
            font: Typography.sheetHint,
            color: Palette.inkTertiary
        )
    }
}

final class TemplateManagerSheet: NSObject {
    private let store: WeeklyPlanStore
    private let width: CGFloat = 430
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 430, height: 480))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("周期任务")
    private let subtitleLabel = SheetStyle.wrappingLabel(
        "每周按模板自动生成。修改模板只影响之后生成的周和未来未完成任务；本周计划、已归档历史和已完成记录保持不变。",
        color: Palette.inkSecondary
    )
    private let scrollView = TodoScrollView()
    private let listView = TemplateListDocumentView()
    private let newButton = PillButton(title: "新建周期任务", prominent: true)
    private let doneButton = PillButton(title: "完成")
    private let padding = PlanSheet.horizontalPadding
    private var result: TemplateManagerAction = .done
    private let scrollHeight: CGFloat = 300

    private init(store: WeeklyPlanStore) {
        self.store = store
        super.init()
    }

    static func present(store: WeeklyPlanStore, parentWindow: NSWindow?) -> TemplateManagerAction {
        let sheet = TemplateManagerSheet(store: store)
        return sheet.run(parentWindow: parentWindow)
    }

    private func run(parentWindow: NSWindow?) -> TemplateManagerAction {
        prepareUI()
        PlanSheet.present(panel, parentWindow: parentWindow, focus: nil)
        return result
    }

    static func debugMakePanel(store: WeeklyPlanStore) -> PlanSheetWindow {
        let sheet = TemplateManagerSheet(store: store)
        sheet.prepareUI()
        return sheet.panel
    }

    private func prepareUI() {
        form.addSubview(headingLabel)
        form.addSubview(subtitleLabel)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = listView
        form.addSubview(scrollView)

        newButton.target = self
        newButton.action = #selector(newPressed)
        form.addSubview(newButton)
        doneButton.target = self
        doneButton.action = #selector(donePressed)
        doneButton.keyEquivalent = "\u{1b}"
        form.addSubview(doneButton)

        listView.onEdit = { [weak self] id in
            self?.result = .editTemplate(id)
            guard let self else { return }
            PlanSheet.finish(self.panel)
        }
        listView.onDelete = { [weak self] id in
            guard let self else { return }
            let deleted = self.store.deleteTemplate(id: id)
            if !deleted, let error = self.store.lastSaveError {
                fputs("Desk Todo: \(error)\n", stderr)
                NSSound.beep()
            }
            self.reloadList()
        }

        panel.contentView = form
        panel.onCancel = { [weak self] in
            guard let self else { return }
            self.result = .done
            PlanSheet.finish(self.panel, code: .cancel)
        }

        let innerWidth = width - padding * 2
        let subtitleH = SheetStyle.wrappedHeight(subtitleLabel.stringValue, width: innerWidth)
        let headingTop: CGFloat = 20
        let subtitleTop = headingTop + 26
        let scrollTop = subtitleTop + subtitleH + 12
        let buttonsTop = scrollTop + scrollHeight + 12
        let totalHeight = buttonsTop + 30 + 20

        headingLabel.frame = NSRect(x: padding, y: headingTop, width: innerWidth, height: 22)
        subtitleLabel.frame = NSRect(x: padding, y: subtitleTop, width: innerWidth, height: subtitleH + 2)
        scrollView.frame = NSRect(x: padding, y: scrollTop, width: innerWidth, height: scrollHeight)
        newButton.frame = NSRect(x: padding, y: buttonsTop, width: 112, height: 30)
        doneButton.frame = NSRect(x: padding + innerWidth - 68, y: buttonsTop, width: 68, height: 30)

        let size = NSSize(width: width, height: totalHeight)
        panel.setContentSize(size)
        form.frame = NSRect(origin: .zero, size: size)
        reloadList()
    }

    private func reloadList() {
        let listWidth = max(80, scrollView.contentSize.width)
        let listHeight = listView.reload(
            templates: store.templates,
            store: store,
            width: listWidth
        )
        listView.frame = NSRect(
            x: 0,
            y: 0,
            width: listWidth,
            height: max(listHeight, scrollView.contentSize.height)
        )
        listView.needsDisplay = true
    }

    @objc private func newPressed() {
        result = .newTemplate
        PlanSheet.finish(panel)
    }

    @objc private func donePressed() {
        result = .done
        PlanSheet.finish(panel)
    }

    // MARK: Debug hooks

    var debugPanel: PlanSheetWindow { panel }
    var debugListView: TemplateListDocumentView { listView }
    var debugNewButton: NSButton { newButton }
}

// MARK: - Category manager

final class CategoryRowView: NSView {
    static let rowHeight: CGFloat = 40

    let categoryId: UUID?
    let nameField = SheetStyle.textField(placeholder: "分类名称")
    let colorWell = NSColorWell(frame: .zero)
    let deleteButton = IconButton(
        symbol: "trash",
        symbolSize: 11,
        symbolWeight: .medium,
        normalTint: Palette.inkTertiary,
        hoverTint: Palette.danger,
        hoverBackground: Palette.danger.withAlphaComponent(0.10),
        pressedBackground: Palette.danger.withAlphaComponent(0.16),
        label: "删除分类"
    )

    var onDelete: ((CategoryRowView) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(categoryId: UUID?, name: String, colorHex: String, canDelete: Bool) {
        self.categoryId = categoryId
        super.init(frame: .zero)
        nameField.stringValue = name
        nameField.placeholderString = "分类名称"
        nameField.font = NSFont.systemFont(ofSize: 13)
        addSubview(nameField)

        colorWell.color = NSColor(hex: colorHex) ?? Palette.accent
        colorWell.colorWellStyle = .minimal
        colorWell.toolTip = "点击选择分类颜色"
        colorWell.setAccessibilityLabel("分类颜色")
        addSubview(colorWell)

        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.isEnabled = canDelete
        deleteButton.toolTip = canDelete ? "删除这个分类" : "正在被任务或历史记录使用，不能删除"
        addSubview(deleteButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var name: String { nameField.stringValue }
    var colorHex: String { colorWell.color.hexString ?? "#6B7280" }

    override func layout() {
        super.layout()
        let side: CGFloat = 24
        deleteButton.frame = NSRect(x: bounds.width - 8 - side, y: (bounds.height - side) / 2, width: side, height: side)
        colorWell.frame = NSRect(
            x: deleteButton.frame.minX - 6 - 34,
            y: (bounds.height - 24) / 2,
            width: 34,
            height: 24
        )
        nameField.frame = NSRect(
            x: 10,
            y: (bounds.height - 26) / 2,
            width: max(60, colorWell.frame.minX - 10 - 10),
            height: 26
        )
    }

    @objc private func deletePressed() {
        onDelete?(self)
    }
}

final class CategoryListDocumentView: NSView {
    var onDelete: ((CategoryRowView) -> Void)?

    private(set) var rowViews: [CategoryRowView] = []
    private let sideInset: CGFloat = 4
    private var rowWidth: CGFloat = 300

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @discardableResult
    func reload(
        categories: [TaskCategory],
        store: WeeklyPlanStore,
        width: CGFloat
    ) -> CGFloat {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        rowWidth = max(80, width - sideInset * 2)
        for (index, category) in categories.enumerated() {
            let canDelete = categories.count > 1 && !store.isCategoryInUse(id: category.id)
            let row = makeRow(
                categoryId: category.id,
                name: category.name,
                colorHex: category.colorHex,
                canDelete: canDelete,
                y: 2 + CGFloat(index) * CategoryRowView.rowHeight
            )
            addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
        return max(60, 4 + CGFloat(rowViews.count) * CategoryRowView.rowHeight)
    }

    @discardableResult
    func appendDraft(name: String, colorHex: String, width: CGFloat) -> CategoryRowView {
        if rowWidth < 80 { rowWidth = max(80, width - sideInset * 2) }
        let row = CategoryRowView(categoryId: nil, name: name, colorHex: colorHex, canDelete: true)
        row.onDelete = { [weak self] row in self?.onDelete?(row) }
        addSubview(row)
        rowViews.append(row)
        layoutRows()
        return row
    }

    func removeRow(_ row: CategoryRowView) {
        rowViews.removeAll { $0 === row }
        row.removeFromSuperview()
        layoutRows()
    }

    private func makeRow(
        categoryId: UUID?,
        name: String,
        colorHex: String,
        canDelete: Bool,
        y: CGFloat
    ) -> CategoryRowView {
        let row = CategoryRowView(categoryId: categoryId, name: name, colorHex: colorHex, canDelete: canDelete)
        row.onDelete = { [weak self] row in self?.onDelete?(row) }
        row.frame = NSRect(x: sideInset, y: y, width: rowWidth, height: CategoryRowView.rowHeight)
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func layoutRows() {
        rowWidth = max(80, bounds.width - sideInset * 2)
        for (index, row) in rowViews.enumerated() {
            row.frame = NSRect(
                x: sideInset,
                y: 2 + CGFloat(index) * CategoryRowView.rowHeight,
                width: rowWidth,
                height: CategoryRowView.rowHeight
            )
            row.needsLayout = true
            row.layoutSubtreeIfNeeded()
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutRows()
    }

    var debugRows: [CategoryRowView] { rowViews }
}

final class CategoryManagerSheet: NSObject {
    private let store: WeeklyPlanStore
    private let width: CGFloat = 430
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 430, height: 460))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("任务分类")
    private let subtitleLabel = SheetStyle.wrappingLabel(
        "名称和颜色都可以改。正在被周期任务或历史记录使用的分类不能删除。",
        color: Palette.inkSecondary
    )
    private let scrollView = TodoScrollView()
    private let listView = CategoryListDocumentView()
    private let addButton = PillButton(title: "添加分类")
    private let cancelButton = PillButton(title: "取消")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private let errorLabel = SheetStyle.wrappingLabel("", color: Palette.danger)
    private let padding = PlanSheet.horizontalPadding
    private let scrollHeight: CGFloat = 240
    private var removedIds: Set<UUID> = []
    private var didSave = false

    private init(store: WeeklyPlanStore) {
        self.store = store
        super.init()
    }

    static func present(store: WeeklyPlanStore, parentWindow: NSWindow?) {
        let sheet = CategoryManagerSheet(store: store)
        sheet.run(parentWindow: parentWindow)
    }

    private func run(parentWindow: NSWindow?) {
        prepareUI()
        PlanSheet.present(panel, parentWindow: parentWindow, focus: nil)
    }

    static func debugMakePanel(store: WeeklyPlanStore) -> PlanSheetWindow {
        let sheet = CategoryManagerSheet(store: store)
        sheet.prepareUI()
        return sheet.panel
    }

    private func prepareUI() {
        [headingLabel, subtitleLabel].forEach { form.addSubview($0) }
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = listView
        form.addSubview(scrollView)

        addButton.target = self
        addButton.action = #selector(addPressed)
        form.addSubview(addButton)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        form.addSubview(cancelButton)
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.keyEquivalent = "\r"
        form.addSubview(saveButton)
        form.addSubview(errorLabel)

        listView.onDelete = { [weak self] row in
            self?.deleteRow(row)
        }
        panel.contentView = form
        panel.onCancel = { [weak self] in self?.cancelPressed() }

        let innerWidth = width - padding * 2
        let subtitleH = SheetStyle.wrappedHeight(subtitleLabel.stringValue, width: innerWidth)
        let headingTop: CGFloat = 20
        let subtitleTop = headingTop + 26
        let scrollTop = subtitleTop + subtitleH + 12
        let errorTop = scrollTop + scrollHeight + 6
        let buttonsTop = errorTop + 18 + 8
        let totalHeight = buttonsTop + 30 + 20

        headingLabel.frame = NSRect(x: padding, y: headingTop, width: innerWidth, height: 22)
        subtitleLabel.frame = NSRect(x: padding, y: subtitleTop, width: innerWidth, height: subtitleH + 2)
        scrollView.frame = NSRect(x: padding, y: scrollTop, width: innerWidth, height: scrollHeight)
        errorLabel.frame = NSRect(x: padding, y: errorTop, width: innerWidth, height: 18)
        addButton.frame = NSRect(x: padding, y: buttonsTop, width: 88, height: 30)
        saveButton.frame = NSRect(x: padding + innerWidth - 84, y: buttonsTop, width: 84, height: 30)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - 68, y: buttonsTop, width: 68, height: 30)

        let size = NSSize(width: width, height: totalHeight)
        panel.setContentSize(size)
        form.frame = NSRect(origin: .zero, size: size)
        reloadList()
    }

    private func reloadList() {
        let listWidth = max(80, scrollView.contentSize.width)
        let listHeight = listView.reload(categories: store.categories, store: store, width: listWidth)
        listView.frame = NSRect(
            x: 0,
            y: 0,
            width: listWidth,
            height: max(listHeight, scrollView.contentSize.height)
        )
        listView.needsDisplay = true
    }

    private func updateListFrame() {
        let listWidth = max(80, scrollView.contentSize.width)
        listView.frame = NSRect(
            x: 0,
            y: 0,
            width: listWidth,
            height: max(4 + CGFloat(listView.rowViews.count) * CategoryRowView.rowHeight, scrollView.contentSize.height)
        )
    }

    @objc private func addPressed() {
        let palette = TaskCategory.fallbackColors
        let color = palette[(store.categories.count + listView.rowViews.count) % palette.count]
        let row = listView.appendDraft(name: "", colorHex: color, width: scrollView.contentSize.width)
        listView.frame = NSRect(
            x: 0,
            y: 0,
            width: max(80, scrollView.contentSize.width),
            height: max(4 + CGFloat(listView.rowViews.count) * CategoryRowView.rowHeight, scrollView.contentSize.height)
        )
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        panel.makeFirstResponder(row.nameField)
        scrollView.contentView.scrollToVisible(row.frame.insetBy(dx: 0, dy: -8))
        errorLabel.stringValue = ""
    }

    private func deleteRow(_ row: CategoryRowView) {
        if let id = row.categoryId {
            guard !store.isCategoryInUse(id: id), store.categories.count > 1 else {
                errorLabel.stringValue = "这个分类正在使用中，不能删除。"
                NSSound.beep()
                return
            }
            removedIds.insert(id)
        }
        listView.removeRow(row)
        updateListFrame()
        errorLabel.stringValue = ""
    }

    @objc private func cancelPressed() {
        PlanSheet.finish(panel, code: .cancel)
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        NSSound.beep()
    }

    @objc private func savePressed() {
        let rows = listView.rowViews
        var normalizedNames: [String] = []
        var planned: [(row: CategoryRowView, name: String, colorHex: String)] = []
        for row in rows {
            let name = WeeklyPlanValidation.categoryName(row.name)
            guard !name.isEmpty else {
                showError("分类名称不能为空")
                return
            }
            guard !normalizedNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                showError("分类名称重复：「\(name)」")
                return
            }
            guard let hex = ColorHex.normalize(row.colorHex) else {
                showError("分类「\(name)」的颜色无效")
                return
            }
            normalizedNames.append(name)
            planned.append((row, name, hex))
        }
        guard !planned.isEmpty else {
            showError("至少保留一个分类")
            return
        }

        // Validate updates before applying anything.
        for entry in planned {
            guard let id = entry.row.categoryId else { continue }
            guard let existing = store.category(id: id) else { continue }
            if existing.name != entry.name || existing.colorHex != entry.colorHex {
                _ = existing
            }
        }

        for entry in planned {
            if let id = entry.row.categoryId {
                guard let existing = store.category(id: id) else { continue }
                if existing.name != entry.name || existing.colorHex != entry.colorHex {
                    guard store.updateCategory(id: id, name: entry.name, colorHex: entry.colorHex) else {
                        showError(store.lastSaveError ?? "无法保存分类「\(entry.name)」")
                        return
                    }
                }
            } else if store.addCategory(name: entry.name, colorHex: entry.colorHex) == nil {
                showError(store.lastSaveError ?? "无法添加分类「\(entry.name)」")
                return
            }
        }
        for id in removedIds {
            if !store.deleteCategory(id: id) {
                showError(store.lastSaveError ?? "无法删除分类（可能正在使用）")
                return
            }
        }
        didSave = true
        PlanSheet.finish(panel)
    }

    // MARK: Debug hooks

    var debugPanel: PlanSheetWindow { panel }
    var debugListView: CategoryListDocumentView { listView }
    var debugAddButton: NSButton { addButton }
    var debugSaveButton: NSButton { saveButton }
    var debugErrorLabel: NSTextField { errorLabel }
}
