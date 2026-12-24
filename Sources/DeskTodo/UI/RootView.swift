import AppKit
import DeskTodoCore

/// Scroll view that accepts the first click in an inactive panel.
final class TodoScrollView: NSScrollView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum CardTab {
    case journal
    case collections
    case index
}

enum FontScaleCommand {
    case increase
    case decrease
    case reset
}

/// The whole application window content: paper background with a subtle dot
/// grid, date masthead, top tabs (日志 / 合集 / 索引), one shared scroll view
/// for all pages, footer summary, resize grip and pin/close controls.
final class RootView: NSView, NSTextFieldDelegate {
    static let cornerRadius: CGFloat = 22

    struct ChromeMetrics {
        let horizontalInset: CGFloat
        let controlSide: CGFloat
        let controlTop: CGFloat
        let mastheadHeight: CGFloat
        let mastheadTop: CGFloat
        let tabRowTop: CGFloat
        let tabHeight: CGFloat
        let tabButtonHeight: CGFloat
        let headerHeight: CGFloat
        let scrollTop: CGFloat
        let footerHeight: CGFloat
        let gripSide: CGFloat
    }

    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var activeTab: CardTab = .journal

    var pinned: Bool = false {
        didSet {
            if oldValue != pinned { updatePinButton() }
        }
    }
    var onTogglePin: (() -> Void)?
    var onHide: (() -> Void)?
    var onFrameSettled: (() -> Void)?
    var onFontScaleCommand: ((FontScaleCommand) -> Void)?
    var onSetFontScale: ((Double) -> Void)?
    var onRetryDataProtection: (() -> Void)?

    private let pinButton: IconButton
    private let closeButton: IconButton
    private let journalTabButton = TabButton(frame: .zero)
    private let collectionsTabButton = TabButton(frame: .zero)
    private let indexTabButton = TabButton(frame: .zero)
    private let scrollView = TodoScrollView()
    private let protectionBanner = WriteProtectionBanner()
    private(set) var journalView: JournalView?
    private(set) var collectionsView: CollectionsView?
    private(set) var indexView: IndexView?
    private var scrollOrigins: [String: NSPoint] = [:]
    private var currentDocumentKey: String = ""
    private var resizeGripRect: NSRect = .zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, store: BulletJournalStore, calendar: Calendar = .weeklyPlan()) {
        self.store = store
        self.calendar = calendar
        self.pinButton = IconButton(
            symbol: "pin.fill",
            symbolSize: 12.5,
            symbolWeight: .semibold,
            normalTint: Palette.accent,
            hoverTint: Palette.accent,
            hoverBackground: Palette.accent.withAlphaComponent(0.10),
            pressedBackground: Palette.accent.withAlphaComponent(0.16),
            label: "取消置顶"
        )
        self.closeButton = IconButton(
            symbol: "xmark",
            symbolSize: 10.5,
            symbolWeight: .bold,
            normalTint: Palette.inkTertiary,
            hoverTint: Palette.ink,
            hoverBackground: Palette.ink.withAlphaComponent(0.07),
            pressedBackground: Palette.ink.withAlphaComponent(0.12),
            label: "关闭窗口"
        )
        super.init(frame: frame)
        setup()
        selectTab(.journal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: - Setup

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = Palette.paper.cgColor

        pinButton.target = self
        pinButton.action = #selector(pinPressed)
        addSubview(pinButton)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        addSubview(closeButton)

        journalTabButton.titleText = "日志"
        journalTabButton.toolTip = "日志：日记 / 月日志 / 未来日志（⌘1）"
        journalTabButton.target = self
        journalTabButton.action = #selector(journalTabPressed)
        addSubview(journalTabButton)

        collectionsTabButton.titleText = "合集"
        collectionsTabButton.toolTip = "合集 Collections（⌘2）"
        collectionsTabButton.target = self
        collectionsTabButton.action = #selector(collectionsTabPressed)
        addSubview(collectionsTabButton)

        indexTabButton.titleText = "索引"
        indexTabButton.toolTip = "自动索引 Index（⌘3）"
        indexTabButton.target = self
        indexTabButton.action = #selector(indexTabPressed)
        addSubview(indexTabButton)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic
        scrollView.contentView.drawsBackground = false
        addSubview(scrollView)

        protectionBanner.onAction = { [weak self] in
            self?.onRetryDataProtection?()
        }
        addSubview(protectionBanner)
        syncProtectionBanner()

        closeButton.toolTip = "关闭窗口（⌘W）；应用仍驻留 Dock 与菜单栏"
        updatePinButton()
        updateTabButtons()
    }

    private func syncProtectionBanner() {
        protectionBanner.update(protection: store.writeProtection)
    }

    // MARK: - Debug / test hooks

    var debugPinButton: NSButton { pinButton }
    var debugCloseButton: NSButton { closeButton }
    var debugJournalTabButton: TabButton { journalTabButton }
    var debugCollectionsTabButton: TabButton { collectionsTabButton }
    var debugIndexTabButton: TabButton { indexTabButton }
    var debugActiveTab: CardTab { activeTab }
    var debugScrollView: TodoScrollView { scrollView }
    var debugActiveDocument: NSView? { scrollView.documentView }
    var debugCurrentDocumentKey: String { currentDocumentKey }
    var debugProtectionBanner: WriteProtectionBanner { protectionBanner }
    var debugScrollOriginY: CGFloat { scrollView.contentView.bounds.origin.y }
    func debugShowTab(_ tab: CardTab) { selectTab(tab) }
    func debugSavedScrollOriginY(for key: String) -> CGFloat? { scrollOrigins[key]?.y }

    // MARK: - Layout

    private func mastheadStatusText() -> String {
        switch activeTab {
        case .journal:
            let entries = store.dailyEntries(on: store.today)
            let open = entries.filter { $0.isOpenTask }.count
            if entries.isEmpty { return "今天还没有记录" }
            if open == 0 { return "今天 \(entries.count) 条记录 · 全部完成" }
            return "今天 \(entries.count) 条记录 · \(open) 项未完成"
        case .collections:
            let active = store.collections.filter { !$0.isArchived }.count
            let archived = store.collections.count - active
            if store.collections.isEmpty { return "还没有合集" }
            return archived > 0 ? "\(active) 个合集 · \(archived) 个已归档" : "\(active) 个合集"
        case .index:
            let count = store.indexItems().count
            return count == 0 ? "还没有可索引的记录" : "自动汇总 \(count) 条记录"
        }
    }

    private func footerContent(width: CGFloat) -> (summary: String, hint: String?) {
        let summary: String
        switch activeTab {
        case .journal: summary = "日志 · 快速记录 • 任务  ○ 事件  – 笔记"
        case .collections: summary = "合集 · 引用同一条记录，不复制内容"
        case .index: summary = "索引 · 自动汇总日志、合集与反思"
        }
        let hint = "⌘1 日志 · ⌘2 合集 · ⌘3 索引"
        let sideInset = Typography.spacing(22)
        let summarySize = Draw.textSize(summary, font: Typography.meta)
        let hintSize = Draw.textSize(hint, font: Typography.meta, kern: 0.1)
        let fits = summarySize.width + Typography.spacing(16) + hintSize.width <= width - sideInset * 2
        return (summary, fits ? hint : nil)
    }

    private func footerHeight(forWidth width: CGFloat) -> CGFloat {
        let content = footerContent(width: width)
        let sideInset = Typography.spacing(22)
        let lineH = ceil(Typography.lineHeight(Typography.meta))
        if content.hint != nil {
            return max(Typography.spacing(32), lineH + Typography.spacing(16))
        }
        let wrapped = Draw.wrappedTextSize(
            content.summary,
            font: Typography.meta,
            width: max(40, width - sideInset * 2)
        ).height
        return max(Typography.spacing(32), wrapped + Typography.spacing(16))
    }

    func chromeMetrics(forWidth width: CGFloat) -> ChromeMetrics {
        let horizontalInset = Typography.spacing(16)
        let controlSide = IconButton.defaultSide
        let controlTop = Typography.spacing(12)
        let mastheadTop = Typography.spacing(10)

        let today = store.today
        let dayText = "\(today.day)"
        let daySize = Draw.textSize(dayText, font: Typography.dayNumber)
        let weekday = JournalDateFormat.weekdayName(today)
        let weekdaySize = Draw.textSize(weekday, font: Typography.weekday)
        let monthText = "\(today.year)年\(today.month)月"
        let monthSize = Draw.textSize(monthText, font: Typography.month)
        let dateX = max(Typography.spacing(108), Typography.spacing(21) + daySize.width + Typography.spacing(14))
        let statusWidth = max(60, width - dateX - Typography.spacing(18))
        let statusText = mastheadStatusText()
        let statusH = max(
            ceil(Typography.lineHeight(Typography.status)),
            Draw.wrappedTextSize(statusText, font: Typography.status, width: max(40, statusWidth - Typography.spacing(12))).height
        )
        let dateBlockHeight = weekdaySize.height + Typography.spacing(4) + monthSize.height
            + Typography.spacing(6) + statusH
        let mastheadHeight = max(
            Typography.spacing(94),
            mastheadTop + max(daySize.height, dateBlockHeight) + Typography.spacing(14)
        )

        let tabTextHeight = ceil(Typography.lineHeight(Typography.tab))
        let tabButtonHeight = max(Typography.spacing(26), tabTextHeight + Typography.spacing(10))
        let tabHeight = max(Typography.spacing(34), tabButtonHeight + Typography.spacing(8))
        let tabRowTop = mastheadHeight
        let headerHeight = tabRowTop + tabHeight
        let scrollTop = headerHeight + Typography.spacing(4)
        let footerHeight = footerHeight(forWidth: width)
        let gripSide = max(24, Typography.spacing(28))
        return ChromeMetrics(
            horizontalInset: horizontalInset,
            controlSide: controlSide,
            controlTop: controlTop,
            mastheadHeight: mastheadHeight,
            mastheadTop: mastheadTop,
            tabRowTop: tabRowTop,
            tabHeight: tabHeight,
            tabButtonHeight: tabButtonHeight,
            headerHeight: headerHeight,
            scrollTop: scrollTop,
            footerHeight: footerHeight,
            gripSide: gripSide
        )
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 1, height > 1 else { return }
        let previousY = scrollView.contentView.bounds.origin.y
        let metrics = chromeMetrics(forWidth: width)

        closeButton.frame = NSRect(
            x: width - metrics.horizontalInset - metrics.controlSide,
            y: metrics.controlTop,
            width: metrics.controlSide,
            height: metrics.controlSide
        )
        pinButton.frame = NSRect(
            x: closeButton.frame.minX - Typography.spacing(2) - metrics.controlSide,
            y: metrics.controlTop,
            width: metrics.controlSide,
            height: metrics.controlSide
        )

        let tabFont = Typography.tab
        let tabY = metrics.tabRowTop + (metrics.tabHeight - metrics.tabButtonHeight) / 2
        var x = Typography.spacing(16)
        for (button, title) in [(journalTabButton, "日志"), (collectionsTabButton, "合集"), (indexTabButton, "索引")] {
            let textWidth = Draw.textSize(title, font: tabFont).width
            let buttonWidth = max(Typography.spacing(64), ceil(textWidth) + Typography.spacing(22))
            button.frame = NSRect(x: x, y: tabY, width: buttonWidth, height: metrics.tabButtonHeight)
            x = button.frame.maxX + Typography.spacing(4)
        }

        let footerTop = height - metrics.footerHeight
        let bannerWidth = max(0, width - metrics.horizontalInset * 2)
        if protectionBanner.protection != nil {
            let bannerTop = metrics.headerHeight + Typography.spacing(4)
            let bannerHeight = protectionBanner.updateLayout(width: bannerWidth)
            protectionBanner.frame = NSRect(
                x: metrics.horizontalInset,
                y: bannerTop,
                width: bannerWidth,
                height: bannerHeight
            )
            protectionBanner.isHidden = false
        } else {
            protectionBanner.frame = .zero
            protectionBanner.isHidden = true
        }
        let scrollTop = protectionBanner.protection == nil
            ? metrics.scrollTop
            : protectionBanner.frame.maxY + Typography.spacing(6)
        scrollView.frame = NSRect(
            x: 0,
            y: scrollTop,
            width: width,
            height: max(0, footerTop - scrollTop)
        )
        resizeGripRect = NSRect(
            x: width - metrics.gripSide,
            y: height - metrics.gripSide,
            width: metrics.gripSide,
            height: metrics.gripSide
        )
        refreshDocumentLayout(preservingOriginY: previousY)
    }

    /// Recomputes the active document's frame after its content height or
    /// window width changes. Optionally keeps the current/previous scroll Y.
    private func refreshDocumentLayout(preservingOriginY: CGFloat? = nil) {
        guard let document = scrollView.documentView else { return }
        let viewport = scrollView.contentSize
        guard viewport.width > 1, viewport.height > 1 else { return }
        let width = max(1, viewport.width)
        let required: CGFloat
        switch activeTab {
        case .journal:
            required = journalView?.updateLayout(width: width) ?? 100
        case .collections:
            required = collectionsView?.updateLayout(width: width) ?? 100
        case .index:
            required = indexView?.updateLayout(width: width) ?? 100
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(required, viewport.height))
        if let preservingOriginY {
            setScrollY(preservingOriginY)
        }
        needsDisplay = true
    }

    private func currentKeyForDocument() -> String {
        switch activeTab {
        case .journal: return journalView?.pageScrollKey ?? "journal-daily"
        case .collections: return "collections"
        case .index: return "index"
        }
    }

    private func captureScrollOrigin() {
        guard scrollView.documentView != nil, !currentDocumentKey.isEmpty else { return }
        scrollOrigins[currentDocumentKey] = scrollView.contentView.bounds.origin
    }

    private func restoreScrollOrigin(forKey key: String) {
        let y = scrollOrigins[key]?.y ?? 0
        setScrollY(y)
    }

    private func setScrollY(_ y: CGFloat) {
        let currentHeight = scrollView.documentView?.frame.height ?? 0
        let maxY = max(0, currentHeight - scrollView.contentSize.height)
        let target = min(max(0, y), maxY)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - Reload / typography

    /// Reconfigures live fonts/metrics after the global font scale changes.
    /// Data, drafts and selected dates/months are untouched.
    func applyTypographyChange() {
        if let window,
           let editor = window.firstResponder as? NSTextView {
            _ = editor
        }
        journalView?.applyTypographyChange()
        collectionsView?.applyTypographyChange()
        indexView?.applyTypographyChange()
        protectionBanner.applyTypographyChange()
        updatePinButton()
        for button in [pinButton, closeButton, journalTabButton, collectionsTabButton, indexTabButton] as [NSButton] {
            button.invalidateIntrinsicContentSize()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Rebuilds data-dependent page content while preserving drafts, selected
    /// date/month, form fields, query text and scroll positions.
    func reloadAll() {
        syncProtectionBanner()
        journalView?.reloadFromStorePreservingState()
        collectionsView?.reloadFromStorePreservingState()
        indexView?.reloadFromStorePreservingState()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // MARK: - Tabs

    private func ensureJournalView() -> JournalView {
        if let journalView { return journalView }
        let view = JournalView(store: store, calendar: calendar)
        view.onRequestLayout = { [weak self] in
            guard let self else { return }
            self.refreshDocumentLayout(preservingOriginY: self.debugScrollOriginY)
        }
        view.onBeforePageChange = { [weak self] in
            self?.captureScrollOrigin()
        }
        view.onPageChanged = { [weak self, weak view] in
            guard let self, let view else { return }
            self.currentDocumentKey = view.pageScrollKey
            self.refreshDocumentLayout()
            self.restoreScrollOrigin(forKey: view.pageScrollKey)
        }
        journalView = view
        return view
    }

    private func ensureCollectionsView() -> CollectionsView {
        if let collectionsView { return collectionsView }
        let view = CollectionsView(store: store, calendar: calendar)
        view.onRequestLayout = { [weak self] in
            guard let self else { return }
            self.refreshDocumentLayout(preservingOriginY: self.debugScrollOriginY)
        }
        collectionsView = view
        return view
    }

    private func ensureIndexView() -> IndexView {
        if let indexView { return indexView }
        let view = IndexView(store: store)
        view.onRequestLayout = { [weak self] in
            guard let self else { return }
            self.refreshDocumentLayout(preservingOriginY: self.debugScrollOriginY)
        }
        view.onJump = { [weak self] target in
            self?.jump(to: target)
        }
        indexView = view
        return view
    }

    private func updateTabButtons() {
        journalTabButton.isSelected = activeTab == .journal
        collectionsTabButton.isSelected = activeTab == .collections
        indexTabButton.isSelected = activeTab == .index
    }

    func selectTab(_ tab: CardTab) {
        if tab == activeTab, scrollView.documentView != nil {
            // Clicking the already-active tab keeps current state, except the
            // journal tab brings the log page to the top if desired by caller.
            return
        }
        if scrollView.documentView != nil {
            captureScrollOrigin()
        }
        activeTab = tab
        updateTabButtons()
        ensurePagesForActiveTab()
        let document: NSView
        switch tab {
        case .journal:
            journalView?.reloadFromStorePreservingState()
            document = ensureJournalView()
            currentDocumentKey = journalView?.pageScrollKey ?? "journal-daily"
        case .collections:
            collectionsView?.reloadFromStorePreservingState()
            document = ensureCollectionsView()
            currentDocumentKey = "collections"
        case .index:
            indexView?.reloadFromStorePreservingState()
            document = ensureIndexView()
            currentDocumentKey = "index"
        }
        scrollView.documentView = document
        refreshDocumentLayout()
        restoreScrollOrigin(forKey: currentDocumentKey)
        needsDisplay = true
    }

    private func ensurePagesForActiveTab() {
        switch activeTab {
        case .journal: _ = ensureJournalView()
        case .collections: _ = ensureCollectionsView()
        case .index: _ = ensureIndexView()
        }
    }

    /// Handles Index result activation by switching to the target log/collection.
    private func jump(to target: JournalIndexTarget) {
        captureScrollOrigin()
        switch target {
        case .daily(let date):
            activeTab = .journal
            updateTabButtons()
            let journal = ensureJournalView()
            // Mark the destination before swapping so page-change callbacks
            // cannot overwrite the source page's saved scroll origin.
            currentDocumentKey = "journal-daily"
            scrollView.documentView = journal
            journal.openDaily(date)
            currentDocumentKey = journal.pageScrollKey
            refreshDocumentLayout()
            setScrollY(0)
        case .monthly(let month):
            activeTab = .journal
            updateTabButtons()
            let journal = ensureJournalView()
            currentDocumentKey = "journal-monthly"
            scrollView.documentView = journal
            journal.openMonthly(month)
            currentDocumentKey = journal.pageScrollKey
            refreshDocumentLayout()
            setScrollY(0)
        case .future(let month):
            activeTab = .journal
            updateTabButtons()
            let journal = ensureJournalView()
            currentDocumentKey = "journal-future"
            scrollView.documentView = journal
            journal.openFuture(month)
            currentDocumentKey = journal.pageScrollKey
            refreshDocumentLayout()
            setScrollY(0)
        case .collection(let id):
            activeTab = .collections
            updateTabButtons()
            let collections = ensureCollectionsView()
            scrollView.documentView = collections
            collections.open(collectionID: id)
            currentDocumentKey = "collections"
            refreshDocumentLayout()
            setScrollY(0)
        }
        needsDisplay = true
    }

    // MARK: - Actions

    @objc private func pinPressed() { onTogglePin?() }
    @objc private func closePressed() { onHide?() }
    @objc private func journalTabPressed() { selectTab(.journal) }
    @objc private func collectionsTabPressed() { selectTab(.collections) }
    @objc private func indexTabPressed() { selectTab(.index) }

    private func updatePinButton() {
        if pinned {
            pinButton.symbolName = "pin.fill"
            pinButton.normalTint = Palette.accent
            pinButton.hoverTint = Palette.accent
            pinButton.hoverBackground = Palette.accent.withAlphaComponent(0.10)
            pinButton.toolTip = "已置顶 · 点击取消始终置顶"
            pinButton.setLabel("取消置顶")
        } else {
            pinButton.symbolName = "pin"
            pinButton.normalTint = Palette.inkTertiary
            pinButton.hoverTint = Palette.ink
            pinButton.hoverBackground = Palette.ink.withAlphaComponent(0.07)
            pinButton.toolTip = "普通窗口 · 点击始终置顶"
            pinButton.setLabel("始终置顶")
        }
    }

    /// Puts the caret in the daily rapid-log input so typing can start at once.
    func focusInput() {
        guard store.isWritable else { return }
        if activeTab != .journal {
            selectTab(.journal)
        }
        let journal = ensureJournalView()
        if scrollView.documentView !== journal {
            scrollView.documentView = journal
            currentDocumentKey = journal.pageScrollKey
        }
        journal.focusInput()
        refreshDocumentLayout()
        setScrollY(0)
        window?.makeKey()
    }

    // MARK: - Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.option), !flags.contains(.control),
           let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "+", "=":
                onFontScaleCommand?(.increase)
                return true
            case "-", "_":
                onFontScaleCommand?(.decrease)
                return true
            case "0":
                onFontScaleCommand?(.reset)
                return true
            default:
                break
            }
            if flags == .command {
                switch key {
                case "1":
                    selectTab(.journal)
                    return true
                case "2":
                    selectTab(.collections)
                    return true
                case "3":
                    selectTab(.index)
                    return true
                case "n":
                    focusInput()
                    return true
                case "w":
                    onHide?()
                    return true
                case "q":
                    NSApp.terminate(nil)
                    return true
                default:
                    break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if activeTab == .journal && (event.keyCode == 36 || event.keyCode == 76) {
            if !(window?.firstResponder is NSTextView) {
                focusInput()
                return
            }
        }
        super.keyDown(with: event)
    }

    // MARK: - Mouse: drag & resize

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if resizeGripRect.contains(point) {
            beginResize()
            return
        }
        let metrics = chromeMetrics(forWidth: bounds.width)
        if point.y < metrics.headerHeight {
            window?.performDrag(with: event)
            onFrameSettled?()
            return
        }
        window?.makeFirstResponder(nil)
    }

    private func beginResize() {
        guard let window else { return }
        window.makeFirstResponder(nil)
        let startFrame = window.frame
        let startMouse = NSEvent.mouseLocation
        let screen = window.screen ?? NSScreen.main
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let mouse = NSEvent.mouseLocation
            let pointerDelta = CGSize(width: mouse.x - startMouse.x, height: mouse.y - startMouse.y)
            let newFrame = WindowGeometry.resizedFrame(
                from: startFrame,
                pointerDelta: pointerDelta,
                screen: screen
            )
            window.setFrame(newFrame, display: true)
            window.invalidateShadow()
        }
        onFrameSettled?()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
        drawDotGrid()
        let metrics = chromeMetrics(forWidth: bounds.width)
        drawHeader(metrics)
        drawFooter(metrics)

        Palette.hairline.setFill()
        let dividerWidth = max(0, bounds.width - metrics.horizontalInset * 2)
        NSRect(x: metrics.horizontalInset, y: metrics.headerHeight, width: dividerWidth, height: 1).fill()
        NSRect(
            x: metrics.horizontalInset,
            y: bounds.height - metrics.footerHeight,
            width: dividerWidth,
            height: 1
        ).fill()
        drawResizeGrip(side: metrics.gripSide)

        let border = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: Self.cornerRadius - 0.5,
            yRadius: Self.cornerRadius - 0.5
        )
        border.lineWidth = 1
        Palette.border.setStroke()
        border.stroke()
    }

    private func drawDotGrid() {
        let spacing = max(16, Typography.spacing(22))
        let dot = max(1.1, Typography.spacing(1.4))
        Palette.ink.withAlphaComponent(0.045).setFill()
        let top = Typography.spacing(8)
        var y = top
        while y < bounds.height - Typography.spacing(8) {
            var x = Typography.spacing(12)
            while x < bounds.width {
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
                x += spacing
            }
            y += spacing
        }
    }

    private func drawHeader(_ metrics: ChromeMetrics) {
        let today = store.today
        let dayText = "\(today.day)"
        let dayOrigin = NSPoint(x: Typography.spacing(21), y: metrics.mastheadTop)
        let daySize = Draw.textSize(dayText, font: Typography.dayNumber)
        Draw.text(
            dayText,
            at: dayOrigin,
            font: Typography.dayNumber,
            color: Palette.ink,
            kern: -max(0.4, 1.2 * Typography.scale)
        )
        let dateX = max(
            Typography.spacing(108),
            dayOrigin.x + daySize.width + Typography.spacing(14)
        )
        let weekday = JournalDateFormat.weekdayName(today)
        let weekdaySize = Draw.textSize(weekday, font: Typography.weekday)
        let monthText = "\(today.year)年\(today.month)月"
        let monthSize = Draw.textSize(monthText, font: Typography.month)
        let statusText = mastheadStatusText()
        let statusWidth = max(60, bounds.width - dateX - Typography.spacing(18))
        let statusStyle = NSMutableParagraphStyle()
        statusStyle.lineSpacing = Typography.spacing(2)
        statusStyle.lineBreakMode = .byWordWrapping
        let statusRectWidth = max(40, statusWidth - Typography.spacing(12))
        let statusH = ceil((statusText as NSString).boundingRect(
            with: NSSize(width: statusRectWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Typography.status, .paragraphStyle: statusStyle]
        ).height)
        let dateBlockHeight = weekdaySize.height + Typography.spacing(4) + monthSize.height
            + Typography.spacing(6) + statusH
        let dateTop = metrics.mastheadTop + max(0, (daySize.height - dateBlockHeight) / 2)
        Draw.text(weekday, at: NSPoint(x: dateX, y: dateTop), font: Typography.weekday, color: Palette.ink)
        Draw.text(
            monthText,
            at: NSPoint(x: dateX, y: dateTop + weekdaySize.height + Typography.spacing(4)),
            font: Typography.month,
            color: Palette.inkSecondary
        )
        let statusTop = dateTop + weekdaySize.height + Typography.spacing(4)
            + monthSize.height + Typography.spacing(6)
        let dotSide = max(4, Typography.spacing(5))
        Palette.accent.setFill()
        NSBezierPath(
            ovalIn: NSRect(
                x: dateX + Typography.spacing(4) - dotSide / 2,
                y: statusTop + statusH / 2 - dotSide / 2,
                width: dotSide,
                height: dotSide
            )
        ).fill()
        (statusText as NSString).draw(
            with: NSRect(
                x: dateX + Typography.spacing(12),
                y: statusTop,
                width: statusRectWidth,
                height: statusH + 2
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.status,
                .foregroundColor: Palette.accent,
                .paragraphStyle: statusStyle
            ]
        )
    }

    private func drawFooter(_ metrics: ChromeMetrics) {
        let footerTop = bounds.height - metrics.footerHeight
        let content = footerContent(width: bounds.width)
        let sideInset = Typography.spacing(22)
        let midY = footerTop + metrics.footerHeight / 2
        if let hint = content.hint {
            let summarySize = Draw.textSize(content.summary, font: Typography.meta)
            Draw.text(
                content.summary,
                at: NSPoint(x: sideInset, y: (midY - summarySize.height / 2).rounded()),
                font: Typography.meta,
                color: Palette.inkSecondary
            )
            let hintSize = Draw.textSize(hint, font: Typography.meta, kern: 0.1)
            let hintX = bounds.width - Typography.spacing(28) - hintSize.width
            Draw.text(
                hint,
                at: NSPoint(x: hintX, y: (midY - hintSize.height / 2).rounded()),
                font: Typography.meta,
                color: Palette.inkTertiary,
                kern: 0.1
            )
        } else {
            let available = max(40, bounds.width - sideInset * 2)
            let summaryHeight = Draw.wrappedTextSize(
                content.summary,
                font: Typography.meta,
                width: available
            ).height
            let top = footerTop + max(Typography.spacing(4), (metrics.footerHeight - summaryHeight) / 2)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = Typography.spacing(2)
            style.lineBreakMode = .byWordWrapping
            (content.summary as NSString).draw(
                with: NSRect(x: sideInset, y: top, width: available, height: summaryHeight + 2),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.meta,
                    .foregroundColor: Palette.inkSecondary,
                    .paragraphStyle: style
                ]
            )
        }
    }

    private func drawResizeGrip(side: CGFloat) {
        let width = bounds.width
        let height = bounds.height
        let k = side / 28
        let grip = NSBezierPath()
        for offset in [CGFloat(10), 15, 20] {
            grip.move(to: NSPoint(x: width - (offset + 4.5) * k, y: height - offset * k))
            grip.line(to: NSPoint(x: width - offset * k, y: height - (offset + 4.5) * k))
        }
        grip.lineWidth = max(1, 1.25 * k)
        grip.lineCapStyle = .round
        Palette.ink.withAlphaComponent(0.20).setStroke()
        grip.stroke()
    }
}
