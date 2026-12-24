import AppKit
import DeskTodoCore

final class IndexResultRowView: NSView {
    let item: JournalIndexItem
    var onOpen: ((JournalIndexTarget) -> Void)?
    let titleLabel = JournalUI.wrappingLabel(font: Typography.row, color: Palette.ink)
    let detailLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkSecondary)
    let openButton = PillButton(title: "打开")
    private var titleFrame: NSRect = .zero
    private var detailFrame: NSRect = .zero

    override var isFlipped: Bool { true }

    init(item: JournalIndexItem) {
        self.item = item
        super.init(frame: .zero)
        titleLabel.stringValue = item.title
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        detailLabel.stringValue = item.detail
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byWordWrapping
        addSubview(titleLabel)
        addSubview(detailLabel)
        openButton.appearance = NSAppearance(named: .aqua)
        openButton.target = self
        openButton.action = #selector(openPressed)
        openButton.toolTip = "跳转到对应日志、合集或反思"
        addSubview(openButton)
        if item.isReflection {
            titleLabel.textColor = Palette.inkSecondary
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTypographyChange() {
        titleLabel.font = Typography.row
        detailLabel.font = Typography.sheetHint
        openButton.invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let pad = Typography.spacing(12)
        let inner = max(60, width - pad * 2)
        let gap = Typography.spacing(8)
        let buttonSize = openButton.intrinsicContentSize
        let buttonWidth = min(inner, max(Typography.spacing(44), buttonSize.width))
        let buttonHeight = max(Typography.spacing(26), buttonSize.height)
        let textWidth = max(40, inner - buttonWidth - gap)
        var y = pad
        titleLabel.font = Typography.row
        let titleH = max(
            ceil(Typography.lineHeight(Typography.row)),
            JournalUI.wrappedHeight(item.title, font: Typography.row, width: textWidth - 4)
        )
        titleFrame = NSRect(x: pad, y: y, width: textWidth, height: titleH + 4)
        titleLabel.frame = titleFrame
        openButton.frame = NSRect(
            x: pad + textWidth + gap,
            y: y + max(0, (titleH - buttonHeight) / 2).rounded(),
            width: buttonWidth,
            height: buttonHeight
        )
        y += titleH + 4 + Typography.spacing(3)
        detailLabel.font = Typography.sheetHint
        let detailH = max(
            ceil(Typography.lineHeight(Typography.sheetHint)),
            JournalUI.wrappedHeight(item.detail, font: Typography.sheetHint, width: inner - 4)
        )
        detailFrame = NSRect(x: pad, y: y, width: inner, height: detailH + 4)
        detailLabel.frame = detailFrame
        y += detailH + 4 + pad
        frame = NSRect(x: frame.minX, y: frame.minY, width: width, height: y)
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Draw.fillRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Typography.spacing(10), color: Palette.surface)
        Draw.strokeRoundedRect(
            bounds.insetBy(dx: 0.5, dy: 0.5),
            radius: Typography.spacing(10),
            color: Palette.hairline,
            lineWidth: 1
        )
    }

    @objc private func openPressed() {
        onOpen?(item.target)
    }

    var debugOpenButton: NSButton { openButton }
    var debugTitleLabel: NSTextField { titleLabel }
    var debugDetailLabel: NSTextField { detailLabel }
}

/// Derived searchable Index over every log entry, collection entry and
/// reflection. Clicking a result jumps to its source page.
final class IndexView: NSView, JournalDocumentPage {
    let store: BulletJournalStore

    var onRequestLayout: (() -> Void)?
    var onJump: ((JournalIndexTarget) -> Void)?

    let pageTitleLabel = JournalUI.singleLineLabel("索引", font: Typography.sheetTitle, color: Palette.ink)
    let subtitleLabel = JournalUI.wrappingLabel(
        "自动汇总所有日志、合集与反思，不需要手动维护；点击「打开」即可跳转。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    let searchBar = JournalEntryInputBar()
    let summaryLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkSecondary)
    let emptyLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkTertiary)

    private(set) var query: String = ""
    private(set) var items: [JournalIndexItem] = []
    private(set) var groupHeaders: [NSTextField] = []
    private(set) var rows: [IndexResultRowView] = []
    private var groupMonths: [JournalMonth] = []

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "index" }

    init(store: BulletJournalStore) {
        self.store = store
        super.init(frame: .zero)
        configureUI()
        rebuildItems()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureUI() {
        for label in [pageTitleLabel, subtitleLabel, summaryLabel, emptyLabel] {
            label.maximumNumberOfLines = label === pageTitleLabel ? 1 : 0
            label.lineBreakMode = .byWordWrapping
            addSubview(label)
        }
        searchBar.placeholder = "搜索全部日志、合集与反思…"
        searchBar.submitButton.titleText = "搜索"
        searchBar.onCommit = { [weak self] _ in
            self?.rebuildItems()
            self?.onRequestLayout?()
            return false
        }
        searchBar.onTextChanged = { [weak self] text in
            guard let self, text != self.query else { return }
            self.query = text
            self.rebuildItems()
            self.onRequestLayout?()
        }
        addSubview(searchBar)
    }

    func setQuery(_ newQuery: String) {
        query = newQuery
        if searchBar.textField.stringValue != newQuery {
            searchBar.textField.stringValue = newQuery
        }
        rebuildItems()
        onRequestLayout?()
    }

    private func rebuildItems() {
        rows.forEach { $0.removeFromSuperview() }
        groupHeaders.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        groupHeaders.removeAll()
        groupMonths.removeAll()
        items = store.indexItems(matching: query)
        summaryLabel.stringValue = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "共 \(items.count) 条索引"
            : "搜索「\(query)」：\(items.count) 条结果"
        emptyLabel.stringValue = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "还没有可索引的记录。写下一篇日志或创建合集后会出现在这里。"
            : "没有找到匹配的记录。"
        emptyLabel.isHidden = !items.isEmpty
        var currentMonth: JournalMonth?
        for item in items {
            if currentMonth != item.month {
                currentMonth = item.month
                groupMonths.append(item.month)
                let header = JournalUI.wrappingLabel(font: Typography.sectionLabel, color: Palette.inkSecondary)
                let count = items.filter { $0.month == item.month }.count
                header.stringValue = "\(item.month.title)（\(count)）"
                header.maximumNumberOfLines = 0
                header.lineBreakMode = .byWordWrapping
                addSubview(header)
                groupHeaders.append(header)
            }
            let row = IndexResultRowView(item: item)
            row.onOpen = { [weak self] target in self?.onJump?(target) }
            addSubview(row)
            rows.append(row)
        }
        needsLayout = true
    }

    func applyTypographyChange() {
        pageTitleLabel.font = Typography.sheetTitle
        subtitleLabel.font = Typography.sheetHint
        summaryLabel.font = Typography.sheetHint
        emptyLabel.font = Typography.sheetHint
        for header in groupHeaders { header.font = Typography.sectionLabel }
        searchBar.applyTypographyChange()
        for row in rows { row.applyTypographyChange() }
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
        y += placeWrapped(subtitleLabel, font: Typography.sheetHint) + Typography.spacing(8)
        let barHeight = JournalEntryInputBar.preferredHeight()
        searchBar.frame = NSRect(x: side, y: y, width: inner, height: barHeight)
        searchBar.needsLayout = true
        searchBar.layoutSubtreeIfNeeded()
        y += barHeight + Typography.spacing(6)
        y += placeWrapped(summaryLabel, font: Typography.sheetHint) + Typography.spacing(8)

        if items.isEmpty {
            y += placeWrapped(emptyLabel, font: Typography.sheetHint) + Typography.spacing(10)
        } else {
            emptyLabel.frame = .zero
            var rowIndex = 0
            var lastMonth: JournalMonth?
            for row in rows {
                if row.item.month != lastMonth {
                    lastMonth = row.item.month
                    if let header = groupHeaders.first(where: { $0.stringValue.hasPrefix("\(row.item.month.title)（") }) {
                        let h = placeWrapped(header, font: Typography.sectionLabel)
                        y += h + Typography.spacing(6)
                    }
                }
                let h = row.updateLayout(width: inner)
                row.frame = NSRect(x: side, y: y, width: inner, height: h)
                // Make sure hidden leftover rows (from rebuilding) never cover.
                _ = rowIndex
                y += h + Typography.spacing(8)
                rowIndex += 1
            }
            y += Typography.spacing(4)
        }
        return y + Typography.spacing(18)
    }

    func reloadFromStorePreservingState() {
        rebuildItems()
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugSearchBar: JournalEntryInputBar { searchBar }
    var debugSummaryLabel: NSTextField { summaryLabel }
    var debugEmptyLabel: NSTextField { emptyLabel }
    var debugRows: [IndexResultRowView] { rows }
    var debugGroupHeaders: [NSTextField] { groupHeaders }
    var debugGroupMonths: [JournalMonth] { groupMonths }
}
