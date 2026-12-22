import AppKit
import DeskTodoCore

/// Scroll view that accepts the first click in an inactive panel.
final class TodoScrollView: NSScrollView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum CardTab {
    case todo
    case weekly
}

/// The whole card: draws the paper background, masthead, tabs, footer and
/// resize grip, and hosts the todo input/list or the weekly plan page.
final class RootView: NSView, NSTextFieldDelegate {
    static let cornerRadius: CGFloat = 22

    private enum Metrics {
        static let mastheadHeight: CGFloat = 102
        static let tabRowTop: CGFloat = 102
        static let tabHeight: CGFloat = 34
        /// Masthead plus the "待办 / 周计划" tab row.
        static let headerHeight: CGFloat = 136
        static let horizontalInset: CGFloat = 16
        static let inputTop: CGFloat = 144
        static let inputHeight: CGFloat = 44
        static let inputToScroll: CGFloat = 8
        static let footerHeight: CGFloat = 42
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

    private let pinButton: IconButton
    private let closeButton: IconButton
    private let todoTabButton = TabButton(frame: .zero)
    private let weeklyTabButton = TabButton(frame: .zero)
    private let inputContainer = InputContainerView()
    private let scrollView = TodoScrollView()
    private let listView = ListView()
    /// Created lazily the first time the weekly tab is opened.
    private(set) var weeklyView: WeeklyPlanView?
    private let timerBar = GlobalTimerBarView()
    private var timerTicker: Timer?
    private var overtimeAlertKey: String?
    private var overtimeAlertCount = 0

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
        weeklyTabButton.toolTip = "每周计划、统计与复盘（⌘2）"
        weeklyTabButton.target = self
        weeklyTabButton.action = #selector(weeklyTabPressed)
        addSubview(weeklyTabButton)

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
    var debugTodoTabButton: NSButton { todoTabButton }
    var debugWeeklyTabButton: NSButton { weeklyTabButton }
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

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        closeButton.frame = NSRect(x: width - 16 - 28, y: 12, width: 28, height: 28)
        pinButton.frame = NSRect(x: width - 16 - 28 - 30, y: 12, width: 28, height: 28)

        todoTabButton.frame = NSRect(x: 16, y: 105, width: 64, height: 26)
        weeklyTabButton.frame = NSRect(x: 16 + 64 + 4, y: 105, width: 76, height: 26)

        inputContainer.frame = NSRect(
            x: Metrics.horizontalInset,
            y: Metrics.inputTop,
            width: width - Metrics.horizontalInset * 2,
            height: Metrics.inputHeight
        )

        let scrollTop = Metrics.inputTop + Metrics.inputHeight + Metrics.inputToScroll
        let footerTop = height - Metrics.footerHeight
        timerBar.frame = NSRect(
            x: 12,
            y: footerTop + 4,
            width: max(0, width - 24),
            height: 34
        )
        scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, footerTop - scrollTop))
        let weeklyTop = Metrics.headerHeight + 6
        weeklyView?.frame = NSRect(
            x: 0,
            y: weeklyTop,
            width: width,
            height: max(0, footerTop - weeklyTop)
        )
        resizeGripRect = NSRect(x: width - 28, y: height - 28, width: 28, height: 28)

        refreshListIfNeeded(force: false)
    }

    /// Rebuilds the visible views for the current data. Called after every store
    /// mutation and after the window changes size.
    func reloadAll() {
        refreshTimerBar()
        needsLayout = true
        layoutSubtreeIfNeeded()
        refreshListIfNeeded(force: true)
        weeklyView?.reload()
        needsDisplay = true
    }

    // MARK: - Tabs

    private func ensureWeeklyView() -> WeeklyPlanView {
        if let weeklyView {
            return weeklyView
        }
        let footerTop = bounds.height - Metrics.footerHeight
        let top = Metrics.headerHeight + 6
        let view = WeeklyPlanView(
            frame: NSRect(x: 0, y: top, width: max(1, bounds.width), height: max(0, footerTop - top)),
            store: weeklyStore
        )
        view.isHidden = activeTab != .weekly
        addSubview(view)
        weeklyView = view
        return view
    }

    func selectTab(_ tab: CardTab) {
        activeTab = tab
        todoTabButton.isSelected = tab == .todo
        weeklyTabButton.isSelected = tab == .weekly
        inputContainer.isHidden = tab != .todo
        scrollView.isHidden = tab != .todo

        if tab == .weekly {
            let view = ensureWeeklyView()
            view.isHidden = false
            view.reload()
        } else {
            weeklyView?.isHidden = true
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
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
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "1":
                selectTab(.todo)
                return true
            case "2":
                selectTab(.weekly)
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
        if point.y < Metrics.headerHeight {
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
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxWidth = min(
            WindowGeometry.maxSize.width,
            max(WindowGeometry.minSize.width, visible.maxX - startFrame.minX - 8)
        )
        let maxHeight = min(
            WindowGeometry.maxSize.height,
            max(WindowGeometry.minSize.height, startFrame.maxY - visible.minY - 8)
        )

        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - startMouse.x
            let dy = mouse.y - startMouse.y
            let width = min(max(WindowGeometry.minSize.width, startFrame.width + dx), maxWidth)
            let height = min(max(WindowGeometry.minSize.height, startFrame.height - dy), maxHeight)
            let newFrame = NSRect(
                x: startFrame.minX,
                y: startFrame.maxY - height,
                width: width,
                height: height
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

        drawHeader()
        drawFooter()

        Palette.hairline.setFill()
        let dividerWidth = max(0, bounds.width - Metrics.horizontalInset * 2)
        NSRect(x: Metrics.horizontalInset, y: Metrics.headerHeight, width: dividerWidth, height: 1).fill()
        NSRect(
            x: Metrics.horizontalInset,
            y: bounds.height - Metrics.footerHeight,
            width: dividerWidth,
            height: 1
        ).fill()

        drawResizeGrip()

        let border = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: Self.cornerRadius - 0.5,
            yRadius: Self.cornerRadius - 0.5
        )
        border.lineWidth = 1
        Palette.border.setStroke()
        border.stroke()
    }

    private func drawHeader() {
        let calendar = Calendar.current
        let now = Date()
        let day = calendar.component(.day, from: now)
        let month = calendar.component(.month, from: now)
        let year = calendar.component(.year, from: now)
        let weekdayIndex = calendar.component(.weekday, from: now) - 1
        let weekdayNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        let weekday = weekdayNames[max(0, min(6, weekdayIndex))]

        Draw.text(
            "\(day)",
            at: NSPoint(x: 21, y: 10),
            font: Typography.dayNumber,
            color: Palette.ink,
            kern: -1.2
        )

        let textX: CGFloat = 108
        Draw.text(weekday, at: NSPoint(x: textX, y: 23), font: Typography.weekday, color: Palette.ink)
        Draw.text(
            "\(year)年\(month)月",
            at: NSPoint(x: textX, y: 47),
            font: Typography.month,
            color: Palette.inkSecondary
        )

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
        } else {
            let stats = weeklyStore.weekStats(weekStarting: weeklyStore.currentWeekStart)
            if stats.totalCount == 0 {
                statusText = "本周还没有计划"
            } else if stats.completedCount == stats.totalCount {
                statusText = "本周全部完成"
            } else {
                statusText = "本周完成 \(stats.completedCount) / \(stats.totalCount)"
            }
        }

        let statusPoint = NSPoint(x: textX + 10, y: 65)
        let statusSize = Draw.textSize(statusText, font: Typography.status)
        let dotCenter = NSPoint(x: textX + 1.5, y: statusPoint.y + statusSize.height / 2)
        Palette.accent.setFill()
        NSBezierPath(
            ovalIn: NSRect(x: dotCenter.x - 2.5, y: dotCenter.y - 2.5, width: 5, height: 5)
        ).fill()
        Draw.text(statusText, at: statusPoint, font: Typography.status, color: Palette.accent)
    }

    private func drawFooter() {
        guard timerBar.isHidden else { return }
        let footerTop = bounds.height - Metrics.footerHeight
        let midY = footerTop + Metrics.footerHeight / 2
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
        } else {
            let done = store.completedCount
            let total = store.totalCount
            summary = total == 0 ? "还没有待办" : "已完成 \(done) / \(total)"
            hint = "⌘N 添加"
            ratio = (total > 0 && done > 0) ? CGFloat(done) / CGFloat(total) : nil
        }

        let summarySize = Draw.textSize(summary, font: Typography.meta)
        Draw.text(
            summary,
            at: NSPoint(x: 22, y: (midY - summarySize.height / 2).rounded()),
            font: Typography.meta,
            color: Palette.inkSecondary
        )

        let hintSize = Draw.textSize(hint, font: Typography.meta, kern: 0.1)
        let hintX = bounds.width - 28 - hintSize.width
        Draw.text(
            hint,
            at: NSPoint(x: hintX, y: (midY - hintSize.height / 2).rounded()),
            font: Typography.meta,
            color: Palette.inkTertiary,
            kern: 0.1
        )

        let trackX = 22 + summarySize.width + 12
        let trackHeight: CGFloat = 4
        let trackWidth = min(92, hintX - 16 - trackX)
        guard trackWidth >= 24 else { return }
        let trackRect = NSRect(
            x: trackX,
            y: (midY - trackHeight / 2).rounded(),
            width: trackWidth,
            height: trackHeight
        )
        Palette.track.setFill()
        NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()

        guard let ratio else { return }
        let clamped = min(1, max(0, ratio))
        let fillWidth = max(trackHeight, trackWidth * clamped)
        let fillRect = NSRect(x: trackX, y: trackRect.minY, width: fillWidth, height: trackHeight)
        Palette.accent.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()
    }

    private func drawResizeGrip() {
        let width = bounds.width
        let height = bounds.height
        let grip = NSBezierPath()
        for offset in [CGFloat(10), 15, 20] {
            grip.move(to: NSPoint(x: width - offset - 4.5, y: height - offset))
            grip.line(to: NSPoint(x: width - offset, y: height - offset - 4.5))
        }
        grip.lineWidth = 1.25
        grip.lineCapStyle = .round
        Palette.ink.withAlphaComponent(0.20).setStroke()
        grip.stroke()
    }
}
