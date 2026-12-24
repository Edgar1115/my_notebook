import AppKit
import DeskTodoCore

/// Container for the three logs (Daily / Monthly / Future). It shares the main
/// window's outer scroll view; the mode selector stays at the top of the log
/// document and the active log lays out beneath it.
final class JournalView: NSView, JournalDocumentPage {
    enum Mode: String {
        case daily
        case monthly
        case future
    }

    let store: BulletJournalStore
    let calendar: Calendar
    private(set) var activeMode: Mode = .daily

    /// Called before activeMode/currentScrollKey changes so the host can save
    /// the old page's scroll position.
    var onBeforePageChange: (() -> Void)?
    /// Called after a mode change; the host relayouts and restores the new
    /// page's saved scroll origin.
    var onPageChanged: (() -> Void)?
    /// Called when page content changes height without changing the mode.
    var onRequestLayout: (() -> Void)?

    let dailyButton = PillButton(title: "日记")
    let monthlyButton = PillButton(title: "月日志")
    let futureButton = PillButton(title: "未来日志")

    private(set) var dailyView: DailyLogView?
    private(set) var monthlyView: MonthlyLogView?
    private(set) var futureView: FutureLogView?
    private var isTransitioning = false

    override var isFlipped: Bool { true }
    var pageScrollKey: String { "journal-\(activeMode.rawValue)" }

    init(store: BulletJournalStore, calendar: Calendar = .weeklyPlan()) {
        self.store = store
        self.calendar = calendar
        super.init(frame: .zero)
        for (button, mode) in [(dailyButton, Mode.daily), (monthlyButton, .monthly), (futureButton, .future)] {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            button.action = #selector(modePressed(_:))
            button.tag = mode == .daily ? 0 : (mode == .monthly ? 1 : 2)
            button.toolTip = "切换到\(button.titleText)"
            addSubview(button)
        }
        _ = ensureDailyView()
        updateModeButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var activePage: JournalDocumentPage? {
        switch activeMode {
        case .daily: return dailyView
        case .monthly: return monthlyView
        case .future: return futureView
        }
    }

    @discardableResult
    private func ensureDailyView() -> DailyLogView {
        if let dailyView { return dailyView }
        let view = DailyLogView(store: store, calendar: calendar)
        view.isHidden = activeMode != .daily
        view.onRequestLayout = { [weak self] in self?.pageRequestsLayout() }
        addSubview(view)
        dailyView = view
        return view
    }

    @discardableResult
    private func ensureMonthlyView() -> MonthlyLogView {
        if let monthlyView { return monthlyView }
        let view = MonthlyLogView(store: store, calendar: calendar)
        view.isHidden = activeMode != .monthly
        view.onRequestLayout = { [weak self] in self?.pageRequestsLayout() }
        view.onOpenDaily = { [weak self] day in self?.openDaily(day) }
        addSubview(view)
        monthlyView = view
        return view
    }

    @discardableResult
    private func ensureFutureView() -> FutureLogView {
        if let futureView { return futureView }
        let view = FutureLogView(store: store, calendar: calendar)
        view.isHidden = activeMode != .future
        view.onRequestLayout = { [weak self] in self?.pageRequestsLayout() }
        addSubview(view)
        futureView = view
        return view
    }

    private func pageRequestsLayout() {
        guard !isTransitioning else { return }
        onRequestLayout?()
    }

    @objc private func modePressed(_ sender: NSButton) {
        switch sender.tag {
        case 0: transition(to: .daily)
        case 1: transition(to: .monthly)
        case 2: transition(to: .future)
        default: break
        }
    }

    private func updateModeButtons() {
        dailyButton.isActivePage = activeMode == .daily
        monthlyButton.isActivePage = activeMode == .monthly
        futureButton.isActivePage = activeMode == .future
    }

    private func transition(to mode: Mode, prepare: (() -> Void)? = nil) {
        if mode == activeMode {
            prepare?()
            updateModeButtons()
            if prepare != nil { onRequestLayout?() }
            return
        }
        onBeforePageChange?()
        isTransitioning = true
        dailyView?.isHidden = mode != .daily
        monthlyView?.isHidden = mode != .monthly
        futureView?.isHidden = mode != .future
        activeMode = mode
        switch mode {
        case .daily:
            _ = ensureDailyView()
        case .monthly:
            _ = ensureMonthlyView()
        case .future:
            _ = ensureFutureView()
        }
        prepare?()
        switch mode {
        case .daily:
            dailyView?.reloadFromStorePreservingState()
        case .monthly:
            monthlyView?.reloadFromStorePreservingState()
        case .future:
            futureView?.reloadFromStorePreservingState()
        }
        updateModeButtons()
        isTransitioning = false
        onPageChanged?()
    }

    func openDaily(_ date: LocalDate) {
        transition(to: .daily) { [weak self] in self?.dailyView?.show(date: date) }
    }

    func openMonthly(_ month: JournalMonth) {
        transition(to: .monthly) { [weak self] in self?.monthlyView?.show(month: month) }
    }

    func openFuture(_ month: JournalMonth) {
        transition(to: .future) { [weak self] in self?.futureView?.reveal(month: month) }
    }

    /// Command-N / header tap: open today's Daily Log and focus rapid input.
    func focusInput() {
        if activeMode != .daily {
            transition(to: .daily) { [weak self] in
                self?.dailyView?.show(date: self?.store.today ?? self?.dailyView?.date ?? LocalDate(year: 2000, month: 1, day: 1))
            }
        } else if let view = dailyView, view.date != store.today {
            view.show(date: store.today)
        }
        dailyView?.focusInput()
    }

    func applyTypographyChange() {
        for button in [dailyButton, monthlyButton, futureButton] {
            button.invalidateIntrinsicContentSize()
        }
        dailyView?.applyTypographyChange()
        monthlyView?.applyTypographyChange()
        futureView?.applyTypographyChange()
        needsLayout = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let side = Typography.spacing(16)
        let inner = max(80, width - side * 2)
        var y = Typography.spacing(10)
        y = JournalUI.flowButtons(
            [dailyButton, monthlyButton, futureButton],
            x: side,
            startY: y,
            maxWidth: inner
        ) + Typography.spacing(10)
        if let page = activePage {
            let height = page.updateLayout(width: inner)
            page.frame = NSRect(x: side, y: y, width: inner, height: height)
            y += height
        }
        return y + Typography.spacing(12)
    }

    func reloadFromStorePreservingState() {
        dailyView?.reloadFromStorePreservingState()
        monthlyView?.reloadFromStorePreservingState()
        futureView?.reloadFromStorePreservingState()
        needsLayout = true
    }

    // MARK: - Debug hooks

    var debugMode: Mode { activeMode }
    var debugDailyButton: NSButton { dailyButton }
    var debugMonthlyButton: NSButton { monthlyButton }
    var debugFutureButton: NSButton { futureButton }
    var debugDailyView: DailyLogView? { dailyView }
    var debugMonthlyView: MonthlyLogView? { monthlyView }
    var debugFutureView: FutureLogView? { futureView }
}
