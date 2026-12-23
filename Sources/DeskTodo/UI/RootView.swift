import AppKit
import DeskTodoCore

/// Scroll view that accepts the first click in an inactive panel.
final class TodoScrollView: NSScrollView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum CardTab {
    case todo
    case weekly
    case stats
}

enum FontScaleCommand {
    case increase
    case decrease
    case reset
}

/// The whole card: draws the paper background, masthead, tabs, footer and
/// resize grip, and hosts the todo input/list or the weekly plan page.
final class RootView: NSView, NSTextFieldDelegate {
    static let cornerRadius: CGFloat = 22

    /// All card chrome dimensions are derived from the live font scale and
    /// the measured text so resizing the window and changing font size are
    /// independent operations.
    struct ChromeMetrics {
        let horizontalInset: CGFloat
        let controlSide: CGFloat
        let controlTop: CGFloat
        let mastheadHeight: CGFloat
        let tabRowTop: CGFloat
        let tabHeight: CGFloat
        let tabButtonHeight: CGFloat
        let headerHeight: CGFloat
        let inputTop: CGFloat
        let inputHeight: CGFloat
        let inputToScroll: CGFloat
        let scrollTop: CGFloat
        let footerHeight: CGFloat
        let timerBarHeight: CGFloat
        let weeklyTop: CGFloat
        let gripSide: CGFloat
    }

    private let store: TodoStore
    private let weeklyStore: WeeklyPlanStore
    private(set) var activeTab: CardTab = .todo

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

    private let pinButton: IconButton
    private let closeButton: IconButton
    private let todoTabButton = TabButton(frame: .zero)
    private let weeklyTabButton = TabButton(frame: .zero)
    private let statsTabButton = TabButton(frame: .zero)
    private let inputContainer = InputContainerView()
    private let scrollView = TodoScrollView()
    private let listView = ListView()
    /// Created lazily the first time the weekly tab is opened.
    private(set) var weeklyView: WeeklyPlanView?
    /// Created lazily the first time the statistics tab is opened.
    private(set) var statsView: TimeStatsView?
    private let timerBar = GlobalTimerBarView()
    private var timerTicker: Timer?
    private var overtimeAlertKey: String?
    private var overtimeAlertCount = 0
    private var lastKnownFooterHeight: CGFloat = 0

    private var lastListWidth: CGFloat = -1
    private var lastListViewportHeight: CGFloat = -1
    private var resizeGripRect: NSRect = .zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, store: TodoStore, weeklyStore: WeeklyPlanStore) {
        self.store = store
        self.weeklyStore = weeklyStore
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
            label: "隐藏到菜单栏"
        )
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timerTicker?.invalidate()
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

        todoTabButton.titleText = "待办"
        todoTabButton.isSelected = true
        todoTabButton.toolTip = "待办清单（⌘1）"
        todoTabButton.target = self
        todoTabButton.action = #selector(todoTabPressed)
        addSubview(todoTabButton)

        weeklyTabButton.titleText = "周计划"
        weeklyTabButton.isSelected = false
        weeklyTabButton.toolTip = "每周计划与复盘（⌘2）"
        weeklyTabButton.target = self
        weeklyTabButton.action = #selector(weeklyTabPressed)
        addSubview(weeklyTabButton)

        statsTabButton.titleText = "统计"
        statsTabButton.isSelected = false
        statsTabButton.toolTip = "时间统计（⌘3）"
        statsTabButton.target = self
        statsTabButton.action = #selector(statsTabPressed)
        addSubview(statsTabButton)

        inputContainer.onClick = { [weak self] in self?.focusInput() }
        inputContainer.textField.delegate = self
        addSubview(inputContainer)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = listView
        addSubview(scrollView)

        listView.onToggle = { [weak self] id in self?.store.toggle(id: id) }
        listView.onDelete = { [weak self] id in self?.store.delete(id: id) }
        listView.onCommitEdit = { [weak self] id, title in self?.store.updateTitle(id: id, title: title) }
        listView.onClearCompleted = { [weak self] in self?.store.clearCompleted() }

        timerBar.onTogglePause = { [weak self] in self?.toggleActiveTimer() }
        timerBar.onComplete = { [weak self] in self?.completeActiveTimer() }
        timerBar.onCancel = { [weak self] in self?.cancelActiveTimer() }
        timerBar.onRetry = { [weak self] in self?.retryPendingTimerSave() }
        addSubview(timerBar)

        updatePinButton()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dayChanged(_:)),
            name: .NSCalendarDayChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dayChanged(_:)),
            name: .NSSystemClockDidChange,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(dayChanged(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Debug / snapshot hooks

    var debugInputField: InputTextField { inputContainer.textField }
    var debugPinButton: NSButton { pinButton }
    var debugCloseButton: NSButton { closeButton }
    var debugList: ListView { listView }
    var debugTodoTabButton: TabButton { todoTabButton }
    var debugWeeklyTabButton: TabButton { weeklyTabButton }
    var debugStatsTabButton: TabButton { statsTabButton }
    var debugActiveTab: CardTab { activeTab }
    var debugInputHidden: Bool { inputContainer.isHidden }
    var debugTodoListHidden: Bool { scrollView.isHidden }
    var debugTimerBar: GlobalTimerBarView { timerBar }
    var debugTimerTickerActive: Bool { timerTicker != nil }
    var debugOvertimeAlertCount: Int { overtimeAlertCount }
    func debugRefreshTimerBar(at date: Date) {
        refreshTimerBar(now: date)
        weeklyView?.refreshTimerDisplay(at: date)
    }

    func debugHoverFirstRow() {
        listView.debugSetFirstRowHovered()
    }

    func debugEditFirstRow() {
        listView.debugBeginEditingFirstRow()
    }

    // MARK: - Layout

    /// Footer summary/hint used by both layout and drawing. Narrow cards drop
    /// the shortcut hint and wrap the summary instead of truncating it.
    private func footerContent(width: CGFloat) -> (summary: String, hint: String?, ratio: CGFloat?) {
        let summary: String
        let hint: String
        let ratio: CGFloat?
        if activeTab == .weekly {
            let stats = weeklyStore.dayStats(on: weeklyStore.today)
            let percent = Int((stats.completionRate * 100).rounded())
            summary = stats.totalCount == 0
                ? "今天还没有计划"
                : "今日 \(stats.completedCount)/\(stats.totalCount) · \(percent)%"
            hint = "⌘1 待办"
            ratio = stats.totalCount == 0 ? nil : CGFloat(stats.completionRate)
        } else if activeTab == .stats {
            summary = "按实际时长统计"
            hint = "⌘1 待办"
            ratio = nil
        } else {
            let done = store.completedCount
            let total = store.totalCount
            summary = total == 0 ? "还没有待办" : "已完成 \(done) / \(total)"
            hint = "⌘N 添加"
            ratio = (total > 0 && done > 0) ? CGFloat(done) / CGFloat(total) : nil
        }
        let sideInset = Typography.spacing(22)
        let summarySize = Draw.textSize(summary, font: Typography.meta)
        let hintSize = Draw.textSize(hint, font: Typography.meta, kern: 0.1)
        let fitsTogether = summarySize.width + Typography.spacing(16) + hintSize.width <= width - sideInset * 2
        return (summary, fitsTogether ? hint : nil, ratio)
    }

    private func footerHeight(width: CGFloat) -> CGFloat {
        let content = footerContent(width: width)
        let sideInset = Typography.spacing(22)
        let summaryHeight: CGFloat
        if let hint = content.hint {
            let hintSize = Draw.textSize(hint, font: Typography.meta, kern: 0.1)
            let summarySize = Draw.textSize(content.summary, font: Typography.meta)
            summaryHeight = max(hintSize.height, summarySize.height)
            _ = hint
        } else {
            summaryHeight = Draw.wrappedTextSize(
                content.summary,
                font: Typography.meta,
                width: max(40, width - sideInset * 2)
            ).height
        }
        let timerBarWidth = max(1, width - Typography.spacing(24))
        let timerHeight = timerBar.isHidden
            ? GlobalTimerBarView.preferredHeight
            : timerBar.requiredHeight(forWidth: timerBarWidth)
        return max(
            Typography.spacing(42),
            timerHeight + Typography.spacing(8),
            summaryHeight + Typography.spacing(14)
        )
    }

    func chromeMetrics(forWidth width: CGFloat) -> ChromeMetrics {
        let horizontalInset = Typography.spacing(16)
        let controlSide = IconButton.defaultSide
        let controlTop = Typography.spacing(12)

        let daySize = Draw.textSize("22", font: Typography.dayNumber)
        let weekdayHeight = Typography.lineHeight(Typography.weekday)
        let monthHeight = Typography.lineHeight(Typography.month)
        let statusTextHeight = Typography.lineHeight(Typography.status)
        let dayWidth = daySize.width
        let dateX = max(Typography.spacing(108), Typography.spacing(21) + dayWidth + Typography.spacing(14))
        let statusWidth = max(60, width - dateX - Typography.spacing(18))
        let statusHeight = max(
            statusTextHeight,
            Draw.wrappedTextSize(statusTextSample(forWidth: statusWidth), font: Typography.status, width: statusWidth).height
        )
        let mastheadTop = Typography.spacing(10)
        let dateBlockHeight = weekdayHeight + Typography.spacing(4) + monthHeight
            + Typography.spacing(6) + statusHeight
        let mastheadHeight = max(
            Typography.spacing(102),
            mastheadTop + max(daySize.height, dateBlockHeight) + Typography.spacing(14)
        )

        let tabTextSize = Draw.textSize("周计划", font: Typography.tab)
        let tabButtonHeight = max(Typography.spacing(26), tabTextSize.height + Typography.spacing(10))
        let tabHeight = max(Typography.spacing(34), tabButtonHeight + Typography.spacing(8))
        let tabRowTop = mastheadHeight
        let headerHeight = tabRowTop + tabHeight
        let inputTop = headerHeight + Typography.spacing(8)
        let inputHeight = InputContainerView.preferredHeight
        let inputToScroll = Typography.spacing(8)
        let scrollTop = inputTop + inputHeight + inputToScroll
        let footerHeight = footerHeight(width: width)
        let timerBarHeight = max(GlobalTimerBarView.preferredHeight, footerHeight - Typography.spacing(8))
        let weeklyTop = headerHeight + Typography.spacing(6)
        let gripSide = max(24, Typography.spacing(28))
        return ChromeMetrics(
            horizontalInset: horizontalInset,
            controlSide: controlSide,
            controlTop: controlTop,
            mastheadHeight: mastheadHeight,
            tabRowTop: tabRowTop,
            tabHeight: tabHeight,
            tabButtonHeight: tabButtonHeight,
            headerHeight: headerHeight,
            inputTop: inputTop,
            inputHeight: inputHeight,
            inputToScroll: inputToScroll,
            scrollTop: scrollTop,
            footerHeight: footerHeight,
            timerBarHeight: timerBarHeight,
            weeklyTop: weeklyTop,
            gripSide: gripSide
        )
    }

    private func statusTextSample(forWidth width: CGFloat) -> String {
        if activeTab == .todo {
            return "还有 999 件事"
        }
        if activeTab == .weekly {
            return "本周完成 999 / 999"
        }
        return "按实际时长统计"
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }
        let metrics = chromeMetrics(forWidth: width)
        lastKnownFooterHeight = metrics.footerHeight

        let controlSide = metrics.controlSide
        closeButton.frame = NSRect(
            x: width - metrics.horizontalInset - controlSide,
            y: metrics.controlTop,
            width: controlSide,
            height: controlSide
        )
        pinButton.frame = NSRect(
            x: closeButton.frame.minX - Typography.spacing(2) - controlSide,
            y: metrics.controlTop,
            width: controlSide,
            height: controlSide
        )

        let tabFont = Typography.tab
        let todoTabWidth = max(Typography.spacing(64), Draw.textSize("待办", font: tabFont).width + Typography.spacing(20))
        let weeklyTabWidth = max(Typography.spacing(76), Draw.textSize("周计划", font: tabFont).width + Typography.spacing(20))
        let statsTabWidth = max(Typography.spacing(56), Draw.textSize("统计", font: tabFont).width + Typography.spacing(20))
        let tabY = metrics.tabRowTop + (metrics.tabHeight - metrics.tabButtonHeight) / 2
        todoTabButton.frame = NSRect(
            x: Typography.spacing(16),
            y: tabY,
            width: todoTabWidth,
            height: metrics.tabButtonHeight
        )
        weeklyTabButton.frame = NSRect(
            x: todoTabButton.frame.maxX + Typography.spacing(4),
            y: tabY,
            width: weeklyTabWidth,
            height: metrics.tabButtonHeight
        )
        statsTabButton.frame = NSRect(
            x: weeklyTabButton.frame.maxX + Typography.spacing(4),
            y: tabY,
            width: statsTabWidth,
            height: metrics.tabButtonHeight
        )

        inputContainer.frame = NSRect(
            x: metrics.horizontalInset,
            y: metrics.inputTop,
            width: max(0, width - metrics.horizontalInset * 2),
            height: metrics.inputHeight
        )

        let scrollTop = metrics.scrollTop
        let footerTop = height - metrics.footerHeight
        timerBar.frame = NSRect(
            x: Typography.spacing(12),
            y: footerTop + Typography.spacing(4),
            width: max(0, width - Typography.spacing(24)),
            height: max(1, metrics.timerBarHeight)
        )
        scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, footerTop - scrollTop))
        weeklyView?.frame = NSRect(
            x: 0,
            y: metrics.weeklyTop,
            width: width,
            height: max(0, footerTop - metrics.weeklyTop)
        )
        statsView?.frame = NSRect(
            x: 0,
            y: metrics.weeklyTop,
            width: width,
            height: max(0, footerTop - metrics.weeklyTop)
        )
        resizeGripRect = NSRect(
            x: width - metrics.gripSide,
            y: height - metrics.gripSide,
            width: metrics.gripSide,
            height: metrics.gripSide
        )

        refreshListIfNeeded(force: false)
    }

    /// Reconfigures live fonts/metrics after the global font scale changes.
    /// Store state, timers and execution records are untouched.
    func applyTypographyChange() {
        if let window,
           let editor = window.firstResponder as? NSTextView,
           inputContainer.textField.currentEditor() !== editor {
            // Commit an inline row edit before rows are rebuilt at the new scale.
            window.makeFirstResponder(nil)
        }
        inputContainer.applyTypographyChange()
        updatePinButton()
        for button in [pinButton, closeButton, todoTabButton, weeklyTabButton, statsTabButton] as [NSButton] {
            button.invalidateIntrinsicContentSize()
        }
        needsLayout = true
        reloadAll()
    }

    /// Rebuilds the visible views for the current data. Called after every store
    /// mutation and after the window changes size.
    func reloadAll() {
        refreshTimerBar()
        needsLayout = true
        layoutSubtreeIfNeeded()
        refreshListIfNeeded(force: true)
        weeklyView?.reload()
        statsView?.reload()
        needsDisplay = true
    }

    // MARK: - Tabs

    private func ensureWeeklyView() -> WeeklyPlanView {
        if let weeklyView {
            return weeklyView
        }
        let metrics = chromeMetrics(forWidth: max(1, bounds.width))
        let footerTop = bounds.height - metrics.footerHeight
        let top = metrics.weeklyTop
        let view = WeeklyPlanView(
            frame: NSRect(x: 0, y: top, width: max(1, bounds.width), height: max(0, footerTop - top)),
            store: weeklyStore
        )
        view.isHidden = activeTab != .weekly
        addSubview(view)
        weeklyView = view
        return view
    }

    private func ensureStatsView() -> TimeStatsView {
        if let statsView {
            return statsView
        }
        let metrics = chromeMetrics(forWidth: max(1, bounds.width))
        let footerTop = bounds.height - metrics.footerHeight
        let top = metrics.weeklyTop
        let view = TimeStatsView(
            frame: NSRect(x: 0, y: top, width: max(1, bounds.width), height: max(0, footerTop - top)),
            store: weeklyStore
        )
        view.isHidden = activeTab != .stats
        addSubview(view)
        statsView = view
        return view
    }

    func selectTab(_ tab: CardTab) {
        // Leaving the weekly tab from an embedded review/template/category
        // subpage must protect a review draft and restore the plan page.
        if tab != .weekly, activeTab == .weekly, let weekly = weeklyView {
            guard weekly.prepareToLeaveTab() else { return }
        }
        if tab == .weekly, activeTab == .weekly, let weekly = weeklyView, weekly.activePage != .plan {
            weekly.showPage(.plan)
            return
        }
        activeTab = tab
        todoTabButton.isSelected = tab == .todo
        weeklyTabButton.isSelected = tab == .weekly
        statsTabButton.isSelected = tab == .stats
        inputContainer.isHidden = tab != .todo
        scrollView.isHidden = tab != .todo

        if tab == .weekly {
            let view = ensureWeeklyView()
            view.isHidden = false
            view.reload()
        } else {
            weeklyView?.isHidden = true
        }
        if tab == .stats {
            let view = ensureStatsView()
            view.isHidden = false
        } else {
            statsView?.isHidden = true
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if tab == .stats {
            statsView?.reload()
        }
        needsDisplay = true
    }

    @discardableResult
    func selectTabForDebug(_ tab: CardTab) -> WeeklyPlanView {
        selectTab(tab)
        return ensureWeeklyView()
    }

    private func refreshListIfNeeded(force: Bool) {
        guard bounds.width > 1, scrollView.bounds.width > 1 else { return }
        let width = scrollView.contentSize.width
        let viewport = scrollView.contentSize.height
        guard width > 1, viewport > 1 else { return }
        if !force,
           abs(width - lastListWidth) < 0.5,
           abs(viewport - lastListViewportHeight) < 0.5 {
            return
        }
        lastListWidth = width
        lastListViewportHeight = viewport
        let height = listView.reload(
            pending: store.pending,
            completed: store.completed,
            width: width,
            viewportHeight: viewport
        )
        listView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    // MARK: - Actions

    @objc private func pinPressed() {
        onTogglePin?()
    }

    @objc private func todoTabPressed() {
        selectTab(.todo)
    }

    @objc private func weeklyTabPressed() {
        selectTab(.weekly)
    }

    @objc private func statsTabPressed() {
        selectTab(.stats)
    }

    @objc private func closePressed() {
        onHide?()
    }

    @objc private func dayChanged(_ notification: Notification) {
        needsDisplay = true
        // Roll the highlighted "today", generate the new current week even if
        // the app stayed open across midnight/week boundaries, and let the
        // weekly view update (following today or preserving a history view).
        weeklyStore.ensureCurrentWeek()
        weeklyView?.handleDayOrWakeChange()
        statsView?.handleDayOrWakeChange()
    }

    @objc private func systemWillSleep(_ notification: Notification) {
        guard weeklyStore.activeTimerOccurrence()?.timer?.state == .running else { return }
        _ = weeklyStore.pauseActiveTimerForLifecycle()
        refreshTimerBar()
    }

    // MARK: - Global timer bar

    private func refreshTimerBar(now: Date? = nil) {
        let pending = weeklyStore.hasPendingTimerSave
        let saveError = pending ? (weeklyStore.lastSaveError ?? "计时记录保存失败") : nil
        let wasHidden = timerBar.isHidden
        if let active = weeklyStore.activeTimerStatus(at: now) {
            timerBar.showTimer(
                occurrence: active.occurrence,
                status: active.status,
                saveError: saveError
            )
            updateTimerTicker(running: active.status.state == .running)
            handleOvertimeAlert(occurrence: active.occurrence, status: active.status)
        } else if pending {
            timerBar.showSaveError(saveError ?? "计时记录保存失败，请重试")
            updateTimerTicker(running: false)
            overtimeAlertKey = nil
        } else {
            timerBar.hide()
            updateTimerTicker(running: false)
            overtimeAlertKey = nil
        }
        if wasHidden != timerBar.isHidden {
            needsDisplay = true
        }
        let expectedFooter = footerHeight(width: max(1, bounds.width))
        if abs(expectedFooter - lastKnownFooterHeight) > 0.5 {
            lastKnownFooterHeight = expectedFooter
            needsLayout = true
        }
    }

    private func handleOvertimeAlert(
        occurrence: WeeklyTaskOccurrence,
        status: WeeklyTaskTimerStatus
    ) {
        let key = "\(occurrence.id.uuidString)|\(occurrence.timer?.startedAt.timeIntervalSinceReferenceDate ?? 0)"
        if status.state == .running && status.isOvertime {
            guard overtimeAlertKey != key else { return }
            overtimeAlertKey = key
            overtimeAlertCount += 1
            if let sound = NSSound(named: NSSound.Name("Glass")) {
                sound.play()
            } else {
                NSSound.beep()
            }
        } else if status.state == .running && !status.isOvertime {
            overtimeAlertKey = nil
        }
    }

    private func updateTimerTicker(running: Bool) {
        if running {
            guard timerTicker == nil else { return }
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.timerTicked()
            }
            RunLoop.main.add(timer, forMode: .common)
            timerTicker = timer
        } else {
            timerTicker?.invalidate()
            timerTicker = nil
        }
    }

    private func timerTicked() {
        // Low-frequency checkpoint: the store only writes once every 30
        // monotonic seconds have elapsed since the last confirmed save.
        _ = weeklyStore.checkpointActiveTimerIfNeeded()
        refreshTimerBar()
        weeklyView?.refreshTimerDisplay()
    }

    private func toggleActiveTimer() {
        guard let active = weeklyStore.activeTimerOccurrence() else { return }
        let succeeded: Bool
        if active.timer?.state == .running {
            succeeded = weeklyStore.pauseTimer(id: active.id)
        } else {
            succeeded = weeklyStore.resumeTimer(id: active.id)
        }
        if !succeeded, let message = weeklyStore.lastTimerError {
            weeklyView?.showTimerExternalError(message)
        }
        refreshTimerBar()
        weeklyView?.refreshTimerDisplay()
    }

    private func completeActiveTimer() {
        guard let active = weeklyStore.activeTimerOccurrence() else { return }
        let succeeded = weeklyStore.completeTimedTask(id: active.id)
        if !succeeded, let message = weeklyStore.lastTimerError {
            weeklyView?.showTimerExternalError(message)
        }
        refreshTimerBar()
        weeklyView?.refreshTimerDisplay()
    }

    private func cancelActiveTimer() {
        guard let active = weeklyStore.activeTimerOccurrence() else { return }
        guard WeeklyTimerDialogs.confirmCancelTimer(title: active.title) else { return }
        let succeeded = weeklyStore.cancelTimer(id: active.id)
        if !succeeded, let message = weeklyStore.lastTimerError {
            weeklyView?.showTimerExternalError(message)
        }
        refreshTimerBar()
    }

    private func retryPendingTimerSave() {
        let succeeded = weeklyStore.retryPendingSave()
        refreshTimerBar()
        weeklyView?.timerSaveRetried(success: succeeded)
    }

    private func updatePinButton() {
        if pinned {
            pinButton.symbolName = "pin.fill"
            pinButton.normalTint = Palette.accent
            pinButton.hoverTint = Palette.accent
            pinButton.hoverBackground = Palette.accent.withAlphaComponent(0.10)
            pinButton.toolTip = "已置顶 · 点击放回桌面"
            pinButton.setLabel("放回桌面（取消置顶）")
        } else {
            pinButton.symbolName = "pin"
            pinButton.normalTint = Palette.inkTertiary
            pinButton.hoverTint = Palette.ink
            pinButton.hoverBackground = Palette.ink.withAlphaComponent(0.07)
            pinButton.toolTip = "在桌面层 · 点击始终置顶"
            pinButton.setLabel("始终置顶")
        }
    }

    /// Puts the caret in the input field so the user can type immediately.
    func focusInput() {
        guard let window else { return }
        if activeTab != .todo {
            selectTab(.todo)
        }
        window.makeKey()
        window.makeFirstResponder(inputContainer.textField)
        if let editor = inputContainer.textField.currentEditor() {
            let length = (inputContainer.textField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    private func submitInput() {
        let raw = inputContainer.textField.stringValue
        guard !TodoStore.normalizeTitle(raw).isEmpty else { return }
        guard store.add(title: raw) != nil else { return }
        inputContainer.textField.stringValue = ""
        scrollToTop()
        if let editor = inputContainer.textField.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: 0)
        }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - Input field delegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === inputContainer.textField {
            inputContainer.isFocused = true
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === inputContainer.textField {
            inputContainer.isFocused = false
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === inputContainer.textField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
            commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            if textView.hasMarkedText() { return false }
            submitInput()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if inputContainer.textField.stringValue.isEmpty {
                window?.makeFirstResponder(nil)
            } else {
                inputContainer.textField.stringValue = ""
            }
            return true
        }
        return false
    }

    // MARK: - Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.option), !flags.contains(.control),
           let key = event.charactersIgnoringModifiers?.lowercased() {
            // ⌘+ / ⌘= zoom in, ⌘- zoom out, ⌘0 reset. The plus sign is
            // usually typed as Shift+= so accept command+shift for it.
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
                    selectTab(.todo)
                    return true
                case "2":
                    selectTab(.weekly)
                    return true
                case "3":
                    selectTab(.stats)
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
        if activeTab == .todo && (event.keyCode == 36 || event.keyCode == 76) {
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
            // AppKit screen coordinates grow upward; the grip drag helper
            // flips the vertical delta so dragging down makes the card taller.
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

    private func drawHeader(_ metrics: ChromeMetrics) {
        let calendar = Calendar.current
        let now = Date()
        let day = calendar.component(.day, from: now)
        let month = calendar.component(.month, from: now)
        let year = calendar.component(.year, from: now)
        let weekdayIndex = calendar.component(.weekday, from: now) - 1
        let weekdayNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        let weekday = weekdayNames[max(0, min(6, weekdayIndex))]

        let dayOrigin = NSPoint(x: Typography.spacing(21), y: Typography.spacing(10))
        let daySize = Draw.textSize("\(day)", font: Typography.dayNumber)
        Draw.text(
            "\(day)",
            at: dayOrigin,
            font: Typography.dayNumber,
            color: Palette.ink,
            kern: -max(0.4, 1.2 * Typography.scale)
        )

        let dateX = max(
            Typography.spacing(108),
            dayOrigin.x + daySize.width + Typography.spacing(14)
        )
        let weekdaySize = Draw.textSize(weekday, font: Typography.weekday)
        let monthText = "\(year)年\(month)月"
        let monthSize = Draw.textSize(monthText, font: Typography.month)

        let statusText: String
        if activeTab == .todo {
            let pending = store.pendingCount
            let total = store.totalCount
            if total == 0 {
                statusText = "写下第一件待办"
            } else if pending == 0 {
                statusText = "全部完成，收工"
            } else {
                statusText = "还有 \(pending) 件事"
            }
        } else if activeTab == .weekly {
            let stats = weeklyStore.weekStats(weekStarting: weeklyStore.currentWeekStart)
            if stats.totalCount == 0 {
                statusText = "本周还没有计划"
            } else if stats.completedCount == stats.totalCount {
                statusText = "本周全部完成"
            } else {
                statusText = "本周完成 \(stats.completedCount) / \(stats.totalCount)"
            }
        } else {
            statusText = "按实际时长统计"
        }
        let statusWidth = max(60, bounds.width - dateX - Typography.spacing(18))
        let statusStyle = NSMutableParagraphStyle()
        statusStyle.lineSpacing = Typography.spacing(2)
        statusStyle.lineBreakMode = .byWordWrapping
        let statusRectWidth = max(40, statusWidth - Typography.spacing(12))
        let statusBounding = (statusText as NSString).boundingRect(
            with: NSSize(width: statusRectWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Typography.status, .paragraphStyle: statusStyle]
        )
        let statusHeight = ceil(statusBounding.height)
        let dateBlockHeight = weekdaySize.height
            + Typography.spacing(4) + monthSize.height
            + Typography.spacing(6) + statusHeight
        let dayTop = Typography.spacing(10)
        let dateTop = dayTop + max(0, (daySize.height - dateBlockHeight) / 2)
        Draw.text(weekday, at: NSPoint(x: dateX, y: dateTop), font: Typography.weekday, color: Palette.ink)
        Draw.text(
            monthText,
            at: NSPoint(x: dateX, y: dateTop + weekdaySize.height + Typography.spacing(4)),
            font: Typography.month,
            color: Palette.inkSecondary
        )
        let statusTop = dateTop + weekdaySize.height + Typography.spacing(4)
            + monthSize.height + Typography.spacing(6)
        let statusPoint = NSPoint(x: dateX + Typography.spacing(12), y: statusTop)
        let dotCenter = NSPoint(x: dateX + Typography.spacing(4), y: statusTop + statusHeight / 2)
        let dotSide = max(4, Typography.spacing(5))
        Palette.accent.setFill()
        NSBezierPath(
            ovalIn: NSRect(
                x: dotCenter.x - dotSide / 2,
                y: dotCenter.y - dotSide / 2,
                width: dotSide,
                height: dotSide
            )
        ).fill()
        (statusText as NSString).draw(
            with: NSRect(x: statusPoint.x, y: statusTop, width: statusRectWidth, height: statusHeight + 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.status,
                .foregroundColor: Palette.accent,
                .paragraphStyle: statusStyle
            ]
        )
    }

    private func drawFooter(_ metrics: ChromeMetrics) {
        guard timerBar.isHidden else { return }
        let footerTop = bounds.height - metrics.footerHeight
        let content = footerContent(width: bounds.width)
        let sideInset = Typography.spacing(22)
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineSpacing = Typography.spacing(2)
        summaryStyle.lineBreakMode = .byWordWrapping

        if let hint = content.hint {
            let midY = footerTop + metrics.footerHeight / 2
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

            let trackX = sideInset + summarySize.width + Typography.spacing(12)
            let trackHeight = max(3, Typography.spacing(4))
            let trackWidth = min(Typography.spacing(92), hintX - Typography.spacing(16) - trackX)
            guard trackWidth >= Typography.spacing(24) else { return }
            let trackRect = NSRect(
                x: trackX,
                y: (midY - trackHeight / 2).rounded(),
                width: trackWidth,
                height: trackHeight
            )
            Palette.track.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()

            guard let ratio = content.ratio else { return }
            let clamped = min(1, max(0, ratio))
            let fillWidth = max(trackHeight, trackWidth * clamped)
            let fillRect = NSRect(x: trackX, y: trackRect.minY, width: fillWidth, height: trackHeight)
            Palette.accent.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()
        } else {
            let available = max(40, bounds.width - sideInset * 2)
            let summaryHeight = Draw.wrappedTextSize(
                content.summary,
                font: Typography.meta,
                width: available
            ).height
            let top = footerTop + max(Typography.spacing(4), (metrics.footerHeight - summaryHeight) / 2)
            (content.summary as NSString).draw(
                with: NSRect(x: sideInset, y: top, width: available, height: summaryHeight + 2),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.meta,
                    .foregroundColor: Palette.inkSecondary,
                    .paragraphStyle: summaryStyle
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
