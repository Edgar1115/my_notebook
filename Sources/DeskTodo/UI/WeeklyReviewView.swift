import AppKit
import DeskTodoCore

// MARK: - Rounded text area

/// Paper-styled multi-line text area used for weekly review and next-week goals.
final class ReviewTextView: NSView {
    let textView = NSTextView()
    private let scrollView = NSScrollView()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = Palette.surface.cgColor
        layer?.borderColor = Palette.hairline.cgColor
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false

        textView.isRichText = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = Palette.ink
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: Palette.ink
        ]

        scrollView.documentView = textView
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let contentSize = scrollView.contentSize
        textView.minSize = NSSize(width: contentSize.width, height: 0)
        textView.maxSize = NSSize(width: contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(
            width: contentSize.width,
            height: .greatestFiniteMagnitude
        )
        if textView.frame.width != contentSize.width {
            textView.frame = NSRect(
                x: 0,
                y: 0,
                width: contentSize.width,
                height: max(textView.frame.height, contentSize.height)
            )
        }
    }

    var string: String {
        get { textView.string }
        set {
            let attributed = NSAttributedString(
                string: newValue,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: Palette.ink
                ]
            )
            textView.textStorage?.setAttributedString(attributed)
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: Palette.ink
            ]
            textView.undoManager?.removeAllActions()
        }
    }
}

// MARK: - Weekly review sheet

/// Weekly review and next-week goals, with week navigation and a history list
/// of weeks that have tasks or notes. Returns the week to open when the user
/// asks to jump from the review back to the plan.
final class WeeklyReviewSheet: NSObject {
    private let store: WeeklyPlanStore
    private let calendar: Calendar
    private let width: CGFloat = 440
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 440, height: 510))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("周复盘")
    private let prevButton = PillButton(title: "上一周")
    private let nextButton = PillButton(title: "下一周")
    private let todayButton = PillButton(title: "本周")
    private let weekLabel = SheetStyle.label("", font: Typography.weekRange, color: Palette.ink)
    private let historyLabel = SheetStyle.label("历史记录", font: Typography.sheetLabel, color: Palette.inkSecondary)
    private let historyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statsLabel = SheetStyle.wrappingLabel("", font: Typography.statisticSmall, color: Palette.inkSecondary)
    private let reviewLabel = SheetStyle.label("本周复盘", font: Typography.sectionLabel, color: Palette.ink)
    private let reviewHint = SheetStyle.label("做得好的、卡住的地方", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let reviewTextView = ReviewTextView()
    private let goalsLabel = SheetStyle.label("下周目标", font: Typography.sectionLabel, color: Palette.ink)
    private let goalsHint = SheetStyle.label("想调整或开始的事", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let goalsTextView = ReviewTextView()
    private let statusLabel = SheetStyle.label("", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let openPlanButton = PillButton(title: "打开这周计划")
    private let closeButton = PillButton(title: "关闭")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private let padding = PlanSheet.horizontalPadding

    private var currentWeekStart: LocalDate
    private var historyWeeks: [LocalDate] = []
    private var resultWeek: LocalDate?

    private init(store: WeeklyPlanStore, weekStart: LocalDate) {
        self.store = store
        self.calendar = store.calendar
        self.currentWeekStart = LocalDate.weekStart(for: weekStart, calendar: store.calendar)
        super.init()
    }

    static func present(store: WeeklyPlanStore, weekStart: LocalDate, parentWindow: NSWindow?) -> LocalDate? {
        let sheet = WeeklyReviewSheet(store: store, weekStart: weekStart)
        return sheet.run(parentWindow: parentWindow)
    }

    private func run(parentWindow: NSWindow?) -> LocalDate? {
        prepareUI()
        PlanSheet.present(panel, parentWindow: parentWindow, focus: nil)
        return resultWeek
    }

    static func debugMakePanel(store: WeeklyPlanStore, weekStart: LocalDate) -> PlanSheetWindow {
        let sheet = WeeklyReviewSheet(store: store, weekStart: weekStart)
        sheet.prepareUI()
        return sheet.panel
    }

    static func debugMakeSheet(store: WeeklyPlanStore, weekStart: LocalDate) -> WeeklyReviewSheet {
        let sheet = WeeklyReviewSheet(store: store, weekStart: weekStart)
        sheet.prepareUI()
        return sheet
    }

    private func prepareUI() {
        let views: [NSView] = [
            headingLabel, prevButton, nextButton, todayButton, weekLabel, historyLabel, historyPopup,
            statsLabel, reviewLabel, reviewHint, reviewTextView, goalsLabel, goalsHint, goalsTextView,
            statusLabel, openPlanButton, closeButton, saveButton
        ]
        views.forEach { form.addSubview($0) }

        prevButton.target = self
        prevButton.action = #selector(prevPressed)
        prevButton.toolTip = "上一周"
        nextButton.target = self
        nextButton.action = #selector(nextPressed)
        nextButton.toolTip = "下一周"
        todayButton.target = self
        todayButton.action = #selector(todayPressed)
        todayButton.toolTip = "回到本周"

        historyPopup.font = NSFont.systemFont(ofSize: 12.5)
        historyPopup.target = self
        historyPopup.action = #selector(historyChanged)

        openPlanButton.target = self
        openPlanButton.action = #selector(openPlanPressed)
        openPlanButton.toolTip = "回到周计划并查看这一周"
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.keyEquivalent = "\r"

        panel.contentView = form
        panel.onCancel = { [weak self] in self?.closePressed() }

        let innerWidth = width - padding * 2
        var y: CGFloat = 20
        headingLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 22)
        y += 28

        // Week navigation row
        let navHeight: CGFloat = 26
        prevButton.frame = NSRect(x: padding, y: y, width: 54, height: navHeight)
        nextButton.frame = NSRect(x: prevButton.frame.maxX + 4, y: y, width: 54, height: navHeight)
        todayButton.frame = NSRect(x: nextButton.frame.maxX + 4, y: y, width: 50, height: navHeight)
        let weekX = todayButton.frame.maxX + 8
        weekLabel.frame = NSRect(
            x: weekX,
            y: y + 6,
            width: max(40, padding + innerWidth - weekX),
            height: 16
        )
        y += navHeight + 8

        // History picker
        historyLabel.frame = NSRect(x: padding, y: y + 6, width: 52, height: 16)
        historyPopup.frame = NSRect(x: padding + 58, y: y, width: innerWidth - 58, height: 26)
        y += 26 + 10

        // Stats
        statsLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 32)
        y += 32 + 8

        // Review
        reviewLabel.frame = NSRect(x: padding, y: y, width: 120, height: 16)
        let hintW = Draw.textSize(reviewHint.stringValue, font: Typography.sheetHint).width
        reviewHint.frame = NSRect(x: padding + innerWidth - hintW, y: y + 1, width: hintW, height: 14)
        y += 16 + 5
        reviewTextView.frame = NSRect(x: padding, y: y, width: innerWidth, height: 130)
        y += 130 + 10

        // Next-week goals
        goalsLabel.frame = NSRect(x: padding, y: y, width: 120, height: 16)
        let goalsHintW = Draw.textSize(goalsHint.stringValue, font: Typography.sheetHint).width
        goalsHint.frame = NSRect(x: padding + innerWidth - goalsHintW, y: y + 1, width: goalsHintW, height: 14)
        y += 16 + 5
        goalsTextView.frame = NSRect(x: padding, y: y, width: innerWidth, height: 90)
        y += 90 + 8

        statusLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 15)
        y += 15 + 7

        saveButton.frame = NSRect(x: padding + innerWidth - 84, y: y, width: 84, height: 30)
        closeButton.frame = NSRect(x: saveButton.frame.minX - 8 - 68, y: y, width: 68, height: 30)
        openPlanButton.frame = NSRect(x: padding, y: y, width: 104, height: 30)
        y += 30 + 20

        let size = NSSize(width: width, height: y)
        panel.setContentSize(size)
        form.frame = NSRect(origin: .zero, size: size)

        loadWeek(currentWeekStart)
    }

    // MARK: Data

    private func loadWeek(_ rawStart: LocalDate) {
        let start = LocalDate.weekStart(for: rawStart, calendar: calendar)
        store.ensureWeek(startingAt: start)
        currentWeekStart = start
        weekLabel.stringValue = WeekFormat.longRange(weekStart: start)

        let stats = store.weekStats(weekStarting: start)
        let percent = Int((stats.completionRate * 100).rounded())
        let actualText = stats.actualRecordedCount == 0
            ? "实际未记录"
            : "实际 \(stats.actualMinutes) 分钟"
        statsLabel.stringValue = "完成率 \(percent)%（\(stats.completedCount)/\(stats.totalCount) 项）· 计划 \(stats.plannedMinutes) 分钟 · 已勾选计划 \(stats.completedPlannedMinutes) 分钟 · \(actualText)"

        let review = store.review(weekStarting: start)
        reviewTextView.string = review?.review ?? ""
        goalsTextView.string = review?.nextWeekGoals ?? ""
        if showSaveErrorIfNeeded() {
            // Keep the error visible instead of claiming the draft was saved.
        } else if review == nil {
            statusLabel.stringValue = "尚未保存复盘"
            statusLabel.textColor = Palette.inkTertiary
        } else {
            statusLabel.stringValue = "已保存"
            statusLabel.textColor = Palette.inkTertiary
        }
        rebuildHistory(selecting: start)
    }

    @discardableResult
    private func showSaveErrorIfNeeded() -> Bool {
        guard let error = store.lastSaveError else { return false }
        statusLabel.stringValue = error
        statusLabel.textColor = Palette.danger
        return true
    }

    private func rebuildHistory(selecting start: LocalDate) {
        var weeks = store.weeksWithContent().map(\.weekStart)
        if !weeks.contains(start) {
            weeks.append(start)
            weeks.sort(by: >)
        }
        historyWeeks = weeks
        historyPopup.removeAllItems()
        for week in weeks {
            let hasReview = store.review(weekStarting: week) != nil
            let title = WeekFormat.compactRange(weekStart: week) + (hasReview ? " · 有复盘" : "")
            historyPopup.addItem(withTitle: title)
            historyPopup.lastItem?.representedObject = week.iso
        }
        if let index = weeks.firstIndex(of: start) {
            historyPopup.selectItem(at: index)
        }
    }

    @discardableResult
    private func saveCurrent(showStatus: Bool) -> Bool {
        let changed = store.setReview(
            weekStarting: currentWeekStart,
            review: reviewTextView.string,
            nextWeekGoals: goalsTextView.string
        )
        if showSaveErrorIfNeeded() {
            rebuildHistory(selecting: currentWeekStart)
            return false
        }
        if showStatus || changed {
            statusLabel.stringValue = "已保存"
            statusLabel.textColor = Palette.accent
        }
        rebuildHistory(selecting: currentWeekStart)
        return changed
    }

    private func switchToWeek(_ rawStart: LocalDate) {
        let target = LocalDate.weekStart(for: rawStart, calendar: calendar)
        guard target != currentWeekStart else { return }
        saveCurrent(showStatus: false)
        loadWeek(target)
    }

    // MARK: Actions

    @objc private func prevPressed() {
        switchToWeek(currentWeekStart.adding(days: -7, calendar: calendar))
    }

    @objc private func nextPressed() {
        switchToWeek(currentWeekStart.adding(days: 7, calendar: calendar))
    }

    @objc private func todayPressed() {
        switchToWeek(store.currentWeekStart)
    }

    @objc private func historyChanged() {
        guard let iso = historyPopup.selectedItem?.representedObject as? String,
              let week = LocalDate(isoString: iso) else {
            return
        }
        switchToWeek(week)
    }

    @objc private func savePressed() {
        saveCurrent(showStatus: true)
    }

    @objc private func closePressed() {
        saveCurrent(showStatus: false)
        resultWeek = nil
        PlanSheet.finish(panel, code: .cancel)
    }

    @objc private func openPlanPressed() {
        saveCurrent(showStatus: false)
        resultWeek = currentWeekStart
        PlanSheet.finish(panel)
    }

    // MARK: Debug hooks

    var debugPanel: PlanSheetWindow { panel }
    var debugReviewTextView: ReviewTextView { reviewTextView }
    var debugGoalsTextView: ReviewTextView { goalsTextView }
    var debugHistoryPopup: NSPopUpButton { historyPopup }
    var debugStatsLabel: NSTextField { statsLabel }
    var debugSaveButton: NSButton { saveButton }
    var debugStatusLabel: NSTextField { statusLabel }
    var debugCurrentWeekStart: LocalDate { currentWeekStart }
}
