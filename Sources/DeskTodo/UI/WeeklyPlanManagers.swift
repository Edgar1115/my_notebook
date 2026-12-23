import AppKit
import DeskTodoCore

// MARK: - Template manager

enum TemplateManagerAction {
    case done
    case newTemplate
    case editTemplate(UUID)
}

final class TemplateRowView: NSView {
    static var minimumRowHeight: CGFloat {
        max(Typography.spacing(46), Typography.lineHeight(Typography.templateTitle) + Typography.lineHeight(Typography.rowMeta) + Typography.spacing(18))
    }

    static func textWidth(forRowWidth width: CGFloat) -> CGFloat {
        let deleteWidth = max(Typography.spacing(40), PillButton(title: "删除").intrinsicContentSize.width)
        let editWidth = max(Typography.spacing(40), PillButton(title: "编辑").intrinsicContentSize.width)
        let actionsWidth = deleteWidth + Typography.spacing(4) + editWidth + Typography.spacing(12)
        return max(60, width - actionsWidth - Typography.spacing(8))
    }

    static func height(template: WeeklyTaskTemplate, category: TaskCategory, width: CGFloat) -> CGFloat {
        let textW = textWidth(forRowWidth: width)
        let titleH = Draw.wrappedTextSize(template.title, font: Typography.templateTitle, width: textW).height
        let meta = metaText(template: template, category: category)
        let metaH = Draw.wrappedTextSize(meta, font: Typography.rowMeta, width: textW).height
        return max(
            minimumRowHeight,
            Typography.spacing(5) + titleH + Typography.spacing(2) + metaH + Typography.spacing(7)
        )
    }

    static func metaText(template: WeeklyTaskTemplate, category: TaskCategory) -> String {
        let time = PlanTime.rangeOrLabel(
            startMinute: template.startMinute,
            timeLabel: template.timeLabel,
            durationMinutes: template.durationMinutes
        )
        return "\(Weekday.summary(template.weekdays)) · \(time) · \(PlanDuration.text(template.durationMinutes)) · \(category.name)"
    }

    let template: WeeklyTaskTemplate
    private let category: TaskCategory
    var onEdit: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private let editButton = PillButton(title: "编辑")
    private let deleteButton = PillButton(title: "删除")
    private var titleRect: NSRect = .zero
    private var metaRect: NSRect = .zero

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
        let editSize = editButton.intrinsicContentSize
        let deleteSize = deleteButton.intrinsicContentSize
        let editWidth = max(Typography.spacing(40), editSize.width)
        let deleteWidth = max(Typography.spacing(40), deleteSize.width)
        let buttonHeight = max(
            editSize.height,
            deleteSize.height,
            Typography.spacing(24)
        )
        let buttonY = ((bounds.height - buttonHeight) / 2).rounded()
        deleteButton.frame = NSRect(
            x: bounds.width - Typography.spacing(8) - deleteWidth,
            y: buttonY,
            width: deleteWidth,
            height: buttonHeight
        )
        editButton.frame = NSRect(
            x: deleteButton.frame.minX - Typography.spacing(4) - editWidth,
            y: buttonY,
            width: editWidth,
            height: buttonHeight
        )

        let textWidth = Self.textWidth(forRowWidth: bounds.width)
        let titleFont = Typography.templateTitle
        let titleH = Draw.wrappedTextSize(template.title, font: titleFont, width: textWidth).height
        titleRect = NSRect(
            x: Typography.spacing(8),
            y: Typography.spacing(5),
            width: textWidth,
            height: titleH + 1
        )
        let meta = Self.metaText(template: template, category: category)
        let metaH = Draw.wrappedTextSize(meta, font: Typography.rowMeta, width: textWidth).height
        metaRect = NSRect(
            x: Typography.spacing(8),
            y: titleRect.maxY + Typography.spacing(2),
            width: textWidth,
            height: metaH + 1
        )
    }

    @objc private func editPressed() { onEdit?(template.id) }
    @objc private func deletePressed() { onDelete?(template.id) }

    var debugEditButton: NSButton { editButton }
    var debugDeleteButton: NSButton { deleteButton }

    override func draw(_ dirtyRect: NSRect) {
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byWordWrapping
        (template.title as NSString).draw(
            with: titleRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.templateTitle,
                .foregroundColor: Palette.ink,
                .paragraphStyle: titleStyle
            ]
        )

        let meta = Self.metaText(template: template, category: category)
        let metaStyle = NSMutableParagraphStyle()
        metaStyle.lineBreakMode = .byWordWrapping
        (meta as NSString).draw(
            with: metaRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.rowMeta,
                .foregroundColor: Palette.inkSecondary,
                .paragraphStyle: metaStyle
            ]
        )

        Palette.hairline.setFill()
        NSRect(
            x: Typography.spacing(4),
            y: bounds.height - 1,
            width: max(0, bounds.width - Typography.spacing(8)),
            height: 1
        ).fill()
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
        var y: CGFloat = Typography.spacing(2)
        for template in templates {
            let category = store.category(id: template.categoryId)
                ?? TaskCategory(id: template.categoryId, name: "未分类", colorHex: "#6B7280")
            let row = TemplateRowView(template: template, category: category)
            let rowHeight = TemplateRowView.height(template: template, category: category, width: rowWidth)
            row.frame = NSRect(x: sideInset, y: y, width: rowWidth, height: rowHeight)
            row.onEdit = { [weak self] id in self?.onEdit?(id) }
            row.onDelete = { [weak self] id in self?.onDelete?(id) }
            addSubview(row)
            row.needsLayout = true
            row.layoutSubtreeIfNeeded()
            rowViews.append(row)
            y += rowHeight
        }
        y += Typography.spacing(4)
        needsDisplay = true
        return templates.isEmpty ? max(Typography.spacing(120), y) : y
    }

    var debugRows: [TemplateRowView] { rowViews }
    var isEmpty: Bool { rowViews.isEmpty }

    override func draw(_ dirtyRect: NSRect) {
        guard rowViews.isEmpty else { return }
        let title = "还没有周期任务"
        let body = "新建后每周会按所选星期自动排入。"
        let titleSize = Draw.textSize(title, font: Typography.emptySmall)
        let lineH = Typography.lineHeight(Typography.emptySmall)
        let bodyWidth = max(40, bounds.width - Typography.spacing(24))
        let bodySize = Draw.wrappedTextSize(body, font: Typography.sheetHint, width: bodyWidth)
        let total = titleSize.height + Typography.spacing(8) + bodySize.height
        let top = max(Typography.spacing(12), ((bounds.height - total) / 2).rounded())
        Draw.centeredText(
            title,
            centerX: bounds.midX,
            top: top,
            font: Typography.emptySmall,
            color: Palette.inkSecondary
        )
        let bodyY = top + max(titleSize.height, lineH) + Typography.spacing(8)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        (body as NSString).draw(
            with: NSRect(x: (bounds.midX - bodyWidth / 2).rounded(), y: bodyY, width: bodyWidth, height: bodySize.height + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.sheetHint,
                .foregroundColor: Palette.inkTertiary,
                .paragraphStyle: style
            ]
        )
    }
}

final class TemplateManagerView: NSView {
    private let store: WeeklyPlanStore
    var onNew: (() -> Void)?
    var onEdit: ((UUID) -> Void)?
    var onRequestLayout: (() -> Void)?

    private let headingLabel = SheetStyle.heading("周期任务")
    private let subtitleLabel = SheetStyle.wrappingLabel(
        "每周按模板自动生成。修改模板只影响之后生成的周和未来未完成任务；本周计划、已归档历史和已完成记录保持不变。",
        color: Palette.inkSecondary
    )
    private let errorLabel = SheetStyle.wrappingLabel("", color: Palette.danger)
    private let listView = TemplateListDocumentView()
    private let newButton = PillButton(title: "新建周期任务", prominent: true)
    private let padding = PlanSheet.horizontalPadding
    private var isDeleting = false
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(store: WeeklyPlanStore) {
        self.store = store
        super.init(frame: .zero)
        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1 else { return }
        _ = updateLayout(width: bounds.width)
    }

    private func configure() {
        appearance = NSAppearance(named: .aqua)
        [headingLabel, subtitleLabel, errorLabel, listView, newButton].forEach { addSubview($0) }
        newButton.target = self
        newButton.action = #selector(newPressed)
        newButton.toolTip = "新建周期任务模板"
        listView.onEdit = { [weak self] id in self?.onEdit?(id) }
        listView.onDelete = { [weak self] id in self?.deleteTemplate(id: id) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("周期任务管理")
    }

    @objc private func newPressed() { onNew?() }

    private func deleteTemplate(id: UUID) {
        isDeleting = true
        let deleted = store.deleteTemplate(id: id)
        isDeleting = false
        if !deleted {
            let message = store.lastSaveError ?? "无法删除周期模板"
            errorLabel.stringValue = message
            errorLabel.textColor = Palette.danger
            errorLabel.toolTip = message
            NSSound.beep()
        } else {
            errorLabel.stringValue = ""
            errorLabel.textColor = Palette.danger
            errorLabel.toolTip = nil
        }
        requestLayout()
    }

    /// Re-reads templates through the next layout pass. External store
    /// changes never leave a stale row while the page is visible.
    func storeDidChangeExternally() {
        guard !isDeleting else { return }
        needsLayout = true
    }

    private func requestLayout() {
        needsLayout = true
        if let onRequestLayout {
            onRequestLayout()
        } else if bounds.width > 1 {
            _ = updateLayout(width: bounds.width)
            layoutSubtreeIfNeeded()
        }
    }

    /// Lays out the expanded template list directly in the shared weekly
    /// scroll document (no nested page scroll view) and returns its height.
    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let sheetWidth = max(120, width)
        let innerWidth = max(80, sheetWidth - padding * 2)
        headingLabel.font = Typography.sheetTitle
        subtitleLabel.font = Typography.sheetHint
        errorLabel.font = Typography.sheetHint

        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        let subtitleH = SheetStyle.wrappedHeight(subtitleLabel.stringValue, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6)))
        let headingTop = Typography.spacing(18)
        let subtitleTop = headingTop + headingHeight + Typography.spacing(4)
        var y = subtitleTop + subtitleH + 2 + Typography.spacing(12)

        headingLabel.frame = NSRect(x: padding, y: headingTop, width: innerWidth, height: headingHeight)
        subtitleLabel.frame = NSRect(x: padding, y: subtitleTop, width: innerWidth, height: subtitleH + 2)

        let listHeight = listView.reload(templates: store.templates, store: store, width: innerWidth)
        listView.frame = NSRect(x: padding, y: y, width: innerWidth, height: max(60, listHeight))
        listView.needsDisplay = true
        y += max(60, listHeight)

        let errorText = errorLabel.stringValue
        errorLabel.isHidden = errorText.isEmpty
        if errorText.isEmpty {
            errorLabel.frame = .zero
        } else {
            let errorH = SheetStyle.wrappedHeight(errorText, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6))) + 2
            y += Typography.spacing(6)
            errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: errorH + 1)
            y += errorH + 1
        }

        y += Typography.spacing(12)
        let buttonHeight = max(SheetStyle.buttonHeight, newButton.intrinsicContentSize.height)
        let newWidth = min(innerWidth, max(Typography.spacing(112), newButton.intrinsicContentSize.width))
        newButton.frame = NSRect(x: padding, y: y, width: newWidth, height: buttonHeight)
        y += buttonHeight + Typography.spacing(18)

        contentHeight = max(y, Typography.spacing(240))
        return contentHeight
    }

    // MARK: Debug hooks

    static func debugMakeView(store: WeeklyPlanStore) -> TemplateManagerView {
        let view = TemplateManagerView(store: store)
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 620)
        view.layoutSubtreeIfNeeded()
        return view
    }

    var debugListView: TemplateListDocumentView { listView }
    var debugNewButton: NSButton { newButton }
    var debugErrorLabel: NSTextField { errorLabel }
}

// MARK: - Category manager

final class CategoryRowView: NSView {
    static var rowHeight: CGFloat {
        max(Typography.spacing(40), SheetStyle.fieldHeight + Typography.spacing(14))
    }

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
        nameField.font = Typography.editorField
        addSubview(nameField)

        colorWell.appearance = NSAppearance(named: .aqua)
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

    var name: String {
        (nameField.currentEditor() as? NSTextView)?.string ?? nameField.stringValue
    }
    var colorHex: String { colorWell.color.hexString ?? "#6B7280" }

    override func layout() {
        super.layout()
        nameField.font = Typography.editorField
        let side = max(Typography.spacing(24), deleteButton.intrinsicContentSize.width)
        let fieldHeight = SheetStyle.fieldHeight
        deleteButton.frame = NSRect(
            x: bounds.width - Typography.spacing(8) - side,
            y: (bounds.height - side) / 2,
            width: side,
            height: side
        )
        let colorWidth = Typography.spacing(34)
        let colorHeight = min(fieldHeight, max(Typography.spacing(24), 24 * Typography.spacing(1)))
        colorWell.frame = NSRect(
            x: deleteButton.frame.minX - Typography.spacing(6) - colorWidth,
            y: (bounds.height - colorHeight) / 2,
            width: colorWidth,
            height: colorHeight
        )
        nameField.frame = NSRect(
            x: Typography.spacing(10),
            y: (bounds.height - fieldHeight) / 2,
            width: max(60, colorWell.frame.minX - Typography.spacing(10) - Typography.spacing(10)),
            height: fieldHeight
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

final class CategoryManagerView: NSView {
    private let store: WeeklyPlanStore
    var onRequestLayout: (() -> Void)?

    private let headingLabel = SheetStyle.heading("任务分类")
    private let subtitleLabel = SheetStyle.wrappingLabel(
        "名称和颜色都可以改。正在被周期任务或历史记录使用的分类不能删除。",
        color: Palette.inkSecondary
    )
    private let listView = CategoryListDocumentView()
    private let addButton = PillButton(title: "添加分类")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private let errorLabel = SheetStyle.wrappingLabel("", color: Palette.inkTertiary)
    private let padding: CGFloat = PlanSheet.horizontalPadding
    private var removedIds: Set<UUID> = []
    private var isApplyingSave = false
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(store: WeeklyPlanStore) {
        self.store = store
        super.init(frame: .zero)
        configure()
        reloadFromStore(clearFeedback: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 1 else { return }
        _ = updateLayout(width: bounds.width)
    }

    private func configure() {
        appearance = NSAppearance(named: .aqua)
        [headingLabel, subtitleLabel, listView, addButton, saveButton, errorLabel].forEach { addSubview($0) }
        addButton.target = self
        addButton.action = #selector(addPressed)
        addButton.toolTip = "添加一个待保存的新分类"
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.toolTip = "保存分类名称与颜色修改"
        errorLabel.stringValue = ""
        errorLabel.textColor = Palette.inkTertiary
        listView.onDelete = { [weak self] row in self?.deleteRow(row) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("任务分类管理")
    }

    /// Rebuilds the editable rows from persisted categories. Used after a
    /// successful save and when entering/updating a clean page.
    func reloadFromStore(clearFeedback: Bool = true) {
        removedIds.removeAll()
        let width = max(80, bounds.width - padding * 2)
        _ = listView.reload(categories: store.categories, store: store, width: width)
        if clearFeedback {
            errorLabel.stringValue = ""
            errorLabel.textColor = Palette.inkTertiary
        }
        needsLayout = true
    }

    /// Called when the categories subpage is entered. Unsaved drafts stay in
    /// place when switching away and back; a clean page re-reads the store.
    func prepareForDisplay() {
        if !hasUnsavedChanges() {
            reloadFromStore(clearFeedback: false)
        } else {
            needsLayout = true
        }
    }

    /// Called by the parent after external store mutations (timers, reviews,
    /// template edits). Never clobbers an unsaved category draft.
    func storeDidChangeExternally() {
        guard !isApplyingSave else { return }
        if !hasUnsavedChanges() {
            reloadFromStore(clearFeedback: false)
        }
        needsLayout = true
    }

    func hasUnsavedChanges() -> Bool {
        if !removedIds.isEmpty { return true }
        let rows = listView.rowViews
        guard rows.count == store.categories.count else { return true }
        for (index, row) in rows.enumerated() {
            guard let id = row.categoryId,
                  store.categories.indices.contains(index) else { return true }
            let existing = store.categories[index]
            if existing.id != id { return true }
            if WeeklyPlanValidation.categoryName(row.name) != existing.name { return true }
            guard let hex = ColorHex.normalize(row.colorHex) else { return true }
            let existingHex = ColorHex.normalize(existing.colorHex) ?? existing.colorHex
            if hex != existingHex { return true }
        }
        return false
    }

    private func requestLayout() {
        needsLayout = true
        if let onRequestLayout {
            onRequestLayout()
        } else if bounds.width > 1 {
            _ = updateLayout(width: bounds.width)
            layoutSubtreeIfNeeded()
        }
    }

    /// Lays out the expanded editable category rows directly in the shared
    /// weekly scroll document and returns the required content height.
    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let sheetWidth = max(120, width)
        let innerWidth = max(80, sheetWidth - padding * 2)
        headingLabel.font = Typography.sheetTitle
        subtitleLabel.font = Typography.sheetHint
        errorLabel.font = Typography.sheetHint

        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        let subtitleH = SheetStyle.wrappedHeight(subtitleLabel.stringValue, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6)))
        let headingTop = Typography.spacing(18)
        let subtitleTop = headingTop + headingHeight + Typography.spacing(4)
        var y = subtitleTop + subtitleH + 2 + Typography.spacing(12)

        headingLabel.frame = NSRect(x: padding, y: headingTop, width: innerWidth, height: headingHeight)
        subtitleLabel.frame = NSRect(x: padding, y: subtitleTop, width: innerWidth, height: subtitleH + 2)

        let listTop = y
        let listHeight = max(
            Typography.spacing(60),
            4 + CGFloat(listView.rowViews.count) * CategoryRowView.rowHeight
        )
        listView.frame = NSRect(x: padding, y: listTop, width: innerWidth, height: listHeight)
        listView.needsLayout = true
        listView.layoutSubtreeIfNeeded()
        y += listHeight

        let feedbackText = errorLabel.stringValue
        errorLabel.isHidden = feedbackText.isEmpty
        if feedbackText.isEmpty {
            errorLabel.frame = .zero
        } else {
            let feedbackH = SheetStyle.wrappedHeight(feedbackText, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6))) + 2
            y += Typography.spacing(6)
            errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: feedbackH + 1)
            y += feedbackH + 1
        }

        y += Typography.spacing(8)
        let addSize = addButton.intrinsicContentSize
        let saveSize = saveButton.intrinsicContentSize
        let buttonHeight = max(SheetStyle.buttonHeight, addSize.height, saveSize.height)
        let addWidth = min(innerWidth, max(Typography.spacing(88), addSize.width))
        let saveWidth = min(innerWidth, max(Typography.spacing(84), saveSize.width))
        if addWidth + Typography.spacing(8) + saveWidth <= innerWidth {
            addButton.frame = NSRect(x: padding, y: y, width: addWidth, height: buttonHeight)
            saveButton.frame = NSRect(
                x: padding + innerWidth - saveWidth,
                y: y,
                width: saveWidth,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(18)
        } else {
            addButton.frame = NSRect(x: padding, y: y, width: addWidth, height: buttonHeight)
            y += buttonHeight + Typography.spacing(4)
            saveButton.frame = NSRect(
                x: padding + innerWidth - saveWidth,
                y: y,
                width: saveWidth,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(18)
        }

        contentHeight = max(y, Typography.spacing(240))
        return contentHeight
    }

    @objc private func addPressed() {
        let palette = TaskCategory.fallbackColors
        let color = palette[(store.categories.count + listView.rowViews.count) % palette.count]
        let width = max(80, bounds.width - padding * 2)
        let row = listView.appendDraft(name: "", colorHex: color, width: width)
        errorLabel.stringValue = ""
        errorLabel.textColor = Palette.inkTertiary
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        requestLayout()
        window?.makeFirstResponder(row.nameField)
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -Typography.spacing(8)))
    }

    private func deleteRow(_ row: CategoryRowView) {
        if let id = row.categoryId {
            guard !store.isCategoryInUse(id: id), store.categories.count > 1 else {
                showError("这个分类正在使用中，不能删除。")
                return
            }
            removedIds.insert(id)
        }
        listView.removeRow(row)
        errorLabel.stringValue = ""
        errorLabel.textColor = Palette.inkTertiary
        requestLayout()
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.textColor = Palette.danger
        errorLabel.toolTip = message
        NSSound.beep()
        requestLayout()
    }

    private func showSuccess(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.textColor = Palette.accent
        errorLabel.toolTip = nil
        requestLayout()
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

        var failure: String?
        isApplyingSave = true
        for entry in planned {
            if let id = entry.row.categoryId {
                guard let existing = store.category(id: id) else { continue }
                if existing.name != entry.name || existing.colorHex != entry.colorHex {
                    if !store.updateCategory(id: id, name: entry.name, colorHex: entry.colorHex) {
                        failure = store.lastSaveError ?? "无法保存分类「\(entry.name)」"
                        break
                    }
                }
            } else if store.addCategory(name: entry.name, colorHex: entry.colorHex) == nil {
                failure = store.lastSaveError ?? "无法添加分类「\(entry.name)」"
                break
            }
        }
        if failure == nil {
            for id in removedIds {
                if !store.deleteCategory(id: id) {
                    failure = store.lastSaveError ?? "无法删除分类（可能正在使用）"
                    break
                }
            }
        }
        isApplyingSave = false
        if let failure {
            showError(failure)
            return
        }
        reloadFromStore(clearFeedback: true)
        showSuccess("已保存")
    }

    // MARK: Debug hooks

    static func debugMakeView(store: WeeklyPlanStore) -> CategoryManagerView {
        let view = CategoryManagerView(store: store)
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 620)
        view.layoutSubtreeIfNeeded()
        return view
    }

    var debugListView: CategoryListDocumentView { listView }
    var debugAddButton: NSButton { addButton }
    var debugSaveButton: NSButton { saveButton }
    var debugErrorLabel: NSTextField { errorLabel }
}
