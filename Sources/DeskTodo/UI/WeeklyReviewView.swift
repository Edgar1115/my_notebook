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
        textView.font = Typography.reviewText
        textView.textColor = Palette.ink
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        let inset = Typography.spacing(8)
        textView.textContainerInset = NSSize(width: inset, height: inset)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.typingAttributes = [
            .font: Typography.reviewText,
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
            let font = Typography.reviewText
            let attributed = NSAttributedString(
                string: newValue,
                attributes: [
                    .font: font,
                    .foregroundColor: Palette.ink
                ]
            )
            textView.font = font
            textView.textStorage?.setAttributedString(attributed)
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: Palette.ink
            ]
            textView.undoManager?.removeAllActions()
        }
    }

    func applyTypographyChange() {
        let current = textView.string
        let font = Typography.reviewText
        textView.font = font
        let range = NSRange(location: 0, length: (current as NSString).length)
        if let storage = textView.textStorage {
            storage.addAttribute(.font, value: font, range: range)
        }
        textView.textContainerInset = NSSize(
            width: Typography.spacing(8),
            height: Typography.spacing(8)
        )
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: Palette.ink
        ]
    }
}

// MARK: - Weekly review sheet

/// Weekly review and next-week goals, with week navigation and a history list
/// of weeks that have tasks or notes. Returns the week to open when the user
/// asks to jump from the review back to the plan.
final class WeeklyReviewSheet: NSObject {
    enum FailedSaveDecision {
        case retry
        case discard
        case cancel
    }

    private enum SaveOutcome {
        case saved
        case unchanged
        case failed
    }

    private let store: WeeklyPlanStore
    private let calendar: Calendar
    private var width: CGFloat { PlanSheet.preferredWidth(440) }
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 440, height: 510))
    private let form = SheetFormView()
    private let scrollView = TodoScrollView()
    private var isPrepared = false

    private let headingLabel = SheetStyle.heading("周复盘")
    private let prevButton = PillButton(title: "上一周")
    private let nextButton = PillButton(title: "下一周")
    private let todayButton = PillButton(title: "本周")
    private let weekLabel = SheetStyle.wrappingLabel("", font: Typography.weekRange, color: Palette.ink)
    private let historyLabel = SheetStyle.label("历史记录", font: Typography.sheetLabel, color: Palette.inkSecondary)
    private let historyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statsLabel = SheetStyle.wrappingLabel("", font: Typography.statisticSmall, color: Palette.inkSecondary)
    private let reviewLabel = SheetStyle.label("本周复盘", font: Typography.sectionLabel, color: Palette.ink)
    private let reviewHint = SheetStyle.label("做得好的、卡住的地方", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let reviewTextView = ReviewTextView()
    private let goalsLabel = SheetStyle.label("下周目标", font: Typography.sectionLabel, color: Palette.ink)
    private let goalsHint = SheetStyle.label("想调整或开始的事", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let goalsTextView = ReviewTextView()
    private let statusLabel = SheetStyle.wrappingLabel("", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let openPlanButton = PillButton(title: "打开这周计划")
    private let closeButton = PillButton(title: "关闭")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private var padding: CGFloat { PlanSheet.horizontalPadding }

    private var currentWeekStart: LocalDate
    private var historyWeeks: [LocalDate] = []
    private var resultWeek: LocalDate?
    private var didFinish = false
    /// Test hook replacing the blocking confirmation alert.
    var debugFailedSaveDecision: ((String) -> FailedSaveDecision)?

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

        historyPopup.font = Typography.editorPopup
        // The card keeps its light paper palette even in system dark mode, so
        // the native history popup must also render with dark readable text.
        historyPopup.appearance = NSAppearance(named: .aqua)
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

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic
        scrollView.documentView = form
        panel.contentView = scrollView
        panel.onCancel = { [weak self] in self?.closePressed() }

        loadWeekData(currentWeekStart)
        layoutContent(keepTop: false)
        isPrepared = true
    }

    private func layoutContent(keepTop: Bool) {
        let sheetWidth = self.width
        let sheetPadding = padding
        let innerWidth = sheetWidth - sheetPadding * 2
        let lineGap = Typography.spacing(4)

        headingLabel.font = Typography.sheetTitle
        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        var y = Typography.spacing(20)
        headingLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: headingHeight)
        y += headingHeight + Typography.spacing(4)

        // Week navigation row: buttons and range share a row; the range wraps
        // below if the width is too tight.
        let navFont = Typography.weekRange
        weekLabel.font = navFont
        let prevSize = prevButton.intrinsicContentSize
        let nextSize = nextButton.intrinsicContentSize
        let todaySize = todayButton.intrinsicContentSize
        let prevW = max(Typography.spacing(54), prevSize.width)
        let nextW = max(Typography.spacing(54), nextSize.width)
        let todayW = max(Typography.spacing(50), todaySize.width)
        let navHeight = max(prevSize.height, nextSize.height, todaySize.height, Typography.spacing(26))
        let weekW = max(60, innerWidth - prevW - nextW - todayW - Typography.spacing(12))
        let weekH = max(
            ceil(Typography.lineHeight(navFont)) + 2,
            SheetStyle.wrappedHeight(weekLabel.stringValue, font: navFont, width: weekW)
        )
        let navRowHeight = max(navHeight, weekH)
        let buttonY = y + (navRowHeight - navHeight) / 2
        prevButton.frame = NSRect(x: sheetPadding, y: buttonY, width: prevW, height: navHeight)
        nextButton.frame = NSRect(x: prevButton.frame.maxX + Typography.spacing(4), y: buttonY, width: nextW, height: navHeight)
        todayButton.frame = NSRect(x: nextButton.frame.maxX + Typography.spacing(4), y: buttonY, width: todayW, height: navHeight)
        let weekX = todayButton.frame.maxX + Typography.spacing(8)
        let weekAvailable = max(40, sheetPadding + innerWidth - weekX)
        let weekHeight = max(
            ceil(Typography.lineHeight(navFont)) + 2,
            SheetStyle.wrappedHeight(weekLabel.stringValue, font: navFont, width: weekAvailable)
        )
        weekLabel.frame = NSRect(
            x: weekX,
            y: y + (navRowHeight - weekHeight) / 2,
            width: weekAvailable,
            height: weekHeight + 1
        )
        y += navRowHeight + Typography.spacing(8)

        // History picker
        historyLabel.font = Typography.sheetLabel
        let historyLabelW = max(
            Typography.spacing(52),
            ceil(Draw.textSize("历史记录", font: Typography.sheetLabel).width) + Typography.spacing(6)
        )
        let popupHeight = SheetStyle.fieldHeight
        historyLabel.frame = NSRect(
            x: sheetPadding,
            y: y + (popupHeight - SheetStyle.labelLineHeight) / 2,
            width: historyLabelW,
            height: SheetStyle.labelLineHeight
        )
        historyPopup.frame = NSRect(
            x: sheetPadding + historyLabelW + Typography.spacing(6),
            y: y,
            width: max(80, innerWidth - historyLabelW - Typography.spacing(6)),
            height: popupHeight
        )
        y += popupHeight + Typography.spacing(10)

        // Stats
        statsLabel.font = Typography.statisticSmall
        let statsText = statsLabel.stringValue
        let statsLineH = ceil(Typography.lineHeight(Typography.statisticSmall)) + 2
        let statsH = statsText.isEmpty
            ? statsLineH
            : max(statsLineH, SheetStyle.wrappedHeight(statsText, font: Typography.statisticSmall, width: innerWidth))
        statsLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: statsH + 1)
        y += statsH + 1 + Typography.spacing(8)

        func placeSectionHeader(label: NSTextField, hint: NSTextField) -> CGFloat {
            label.font = Typography.sectionLabel
            hint.font = Typography.sheetHint
            let labelW = ceil(Draw.textSize(label.stringValue, font: Typography.sectionLabel).width) + 2
            let hintText = hint.stringValue
            let hintLineH = ceil(Typography.lineHeight(Typography.sheetHint)) + 1
            let labelLineH = max(hintLineH, ceil(Typography.lineHeight(Typography.sectionLabel)) + 1)
            let hintSize = Draw.textSize(hintText, font: Typography.sheetHint)
            if labelW + Typography.spacing(12) + hintSize.width <= innerWidth {
                label.frame = NSRect(x: sheetPadding, y: y, width: min(innerWidth, labelW), height: labelLineH)
                hint.frame = NSRect(
                    x: sheetPadding + innerWidth - hintSize.width,
                    y: y + max(0, (labelLineH - hintLineH) / 2),
                    width: hintSize.width,
                    height: hintLineH
                )
                return labelLineH
            }
            label.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: labelLineH)
            let wrapped = SheetStyle.wrappedHeight(hintText, font: Typography.sheetHint, width: innerWidth)
            hint.frame = NSRect(x: sheetPadding, y: y + labelLineH + lineGap, width: innerWidth, height: wrapped + 1)
            return labelLineH + lineGap + wrapped + 1
        }

        // Review
        let reviewHeaderH = placeSectionHeader(label: reviewLabel, hint: reviewHint)
        y += reviewHeaderH + Typography.spacing(5)
        let reviewHeight = max(Typography.spacing(130), ceil(Typography.lineHeight(Typography.reviewText)) * 6)
        reviewTextView.applyTypographyChange()
        reviewTextView.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: reviewHeight)
        y += reviewHeight + Typography.spacing(10)

        // Next-week goals
        let goalsHeaderH = placeSectionHeader(label: goalsLabel, hint: goalsHint)
        y += goalsHeaderH + Typography.spacing(5)
        let goalsHeight = max(Typography.spacing(90), ceil(Typography.lineHeight(Typography.reviewText)) * 4)
        goalsTextView.applyTypographyChange()
        goalsTextView.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: goalsHeight)
        y += goalsHeight + Typography.spacing(8)

        // Status
        statusLabel.font = Typography.sheetHint
        let statusText = statusLabel.stringValue
        let statusLineH = ceil(Typography.lineHeight(Typography.sheetHint)) + 2
        let statusH = statusText.isEmpty
            ? statusLineH
            : max(statusLineH, SheetStyle.wrappedHeight(statusText, font: Typography.sheetHint, width: innerWidth))
        statusLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: statusH + 1)
        y += statusH + 1 + Typography.spacing(7)

        // Buttons: save/close anchored right, open-plan anchored left. If the
        // row cannot fit, open-plan moves to its own line above.
        let saveSize = saveButton.intrinsicContentSize
        let closeSize = closeButton.intrinsicContentSize
        let openSize = openPlanButton.intrinsicContentSize
        let buttonHeight = max(
            SheetStyle.buttonHeight,
            saveSize.height,
            closeSize.height,
            openSize.height
        )
        let saveW = max(Typography.spacing(84), saveSize.width)
        let closeW = max(Typography.spacing(68), closeSize.width)
        let openW = max(Typography.spacing(104), openSize.width)
        let rightButtonsWidth = saveW + Typography.spacing(8) + closeW
        if openW + Typography.spacing(12) + rightButtonsWidth <= innerWidth {
            openPlanButton.frame = NSRect(x: sheetPadding, y: y, width: openW, height: buttonHeight)
            saveButton.frame = NSRect(x: sheetPadding + innerWidth - saveW, y: y, width: saveW, height: buttonHeight)
            closeButton.frame = NSRect(
                x: saveButton.frame.minX - Typography.spacing(8) - closeW,
                y: y,
                width: closeW,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(20)
        } else {
            openPlanButton.frame = NSRect(x: sheetPadding, y: y, width: min(openW, innerWidth), height: buttonHeight)
            y += buttonHeight + Typography.spacing(6)
            saveButton.frame = NSRect(x: sheetPadding + innerWidth - saveW, y: y, width: saveW, height: buttonHeight)
            closeButton.frame = NSRect(
                x: saveButton.frame.minX - Typography.spacing(8) - closeW,
                y: y,
                width: closeW,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(20)
        }

        let contentHeight = max(y, Typography.spacing(240))
        let maxPanelHeight = max(Typography.spacing(240), (NSScreen.main?.visibleFrame.height ?? 900) - Typography.spacing(24))
        let panelHeight = min(contentHeight, maxPanelHeight)
        let size = NSSize(width: sheetWidth, height: panelHeight)
        if keepTop {
            PlanSheet.resizeKeepingTop(panel, contentSize: size)
        } else {
            panel.setContentSize(size)
        }
        scrollView.frame = NSRect(origin: .zero, size: size)
        form.frame = NSRect(x: 0, y: 0, width: sheetWidth, height: contentHeight)
        scrollView.hasVerticalScroller = contentHeight > panelHeight + 0.5
        form.needsDisplay = true
    }

    // MARK: Data

    private func loadWeekData(_ rawStart: LocalDate) {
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
            statusLabel.toolTip = nil
        } else {
            statusLabel.stringValue = "已保存"
            statusLabel.textColor = Palette.inkTertiary
            statusLabel.toolTip = nil
        }
        rebuildHistory(selecting: start)
        if isPrepared {
            layoutContent(keepTop: panel.isVisible)
        }
    }

    @discardableResult
    private func showSaveErrorIfNeeded() -> Bool {
        guard let error = store.lastSaveError else { return false }
        statusLabel.stringValue = error
        statusLabel.textColor = Palette.danger
        statusLabel.toolTip = error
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
        historyPopup.font = Typography.editorPopup
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: Typography.editorPopup,
            .foregroundColor: Palette.ink
        ]
        for week in weeks {
            let hasReview = store.review(weekStarting: week) != nil
            let title = WeekFormat.compactRange(weekStart: week) + (hasReview ? " · 有复盘" : "")
            historyPopup.addItem(withTitle: title)
            historyPopup.lastItem?.attributedTitle = NSAttributedString(
                string: title,
                attributes: titleAttributes
            )
            historyPopup.lastItem?.representedObject = week.iso
        }
        if let index = weeks.firstIndex(of: start) {
            historyPopup.selectItem(at: index)
        }
        if let selected = historyPopup.selectedItem?.attributedTitle {
            historyPopup.attributedTitle = selected
        }
    }

    @discardableResult
    private func saveCurrent(showStatus: Bool) -> SaveOutcome {
        let changed = store.setReview(
            weekStarting: currentWeekStart,
            review: reviewTextView.string,
            nextWeekGoals: goalsTextView.string
        )
        let outcome: SaveOutcome
        if store.lastSaveError != nil {
            outcome = .failed
            _ = showSaveErrorIfNeeded()
            NSSound.beep()
        } else if changed {
            outcome = .saved
            if showStatus {
                statusLabel.stringValue = "已保存"
                statusLabel.textColor = Palette.accent
                statusLabel.toolTip = nil
            }
        } else {
            outcome = .unchanged
            if showStatus {
                statusLabel.stringValue = "内容未更改"
                statusLabel.textColor = Palette.inkTertiary
                statusLabel.toolTip = nil
            }
        }
        rebuildHistory(selecting: currentWeekStart)
        if isPrepared {
            layoutContent(keepTop: panel.isVisible)
        }
        return outcome
    }

    private func promptAfterSaveFailure(_ message: String) -> FailedSaveDecision {
        if let resolver = debugFailedSaveDecision {
            return resolver(message)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "周复盘尚未保存"
        alert.informativeText = "\(message)\n\n可以重试保存，或明确放弃这次未保存的草稿。"
        alert.addButton(withTitle: "重试")
        alert.addButton(withTitle: "放弃草稿")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .retry
        case .alertSecondButtonReturn:
            return .discard
        default:
            return .cancel
        }
    }

    /// Saves before switching weeks, closing, or opening the plan. A failed
    /// save keeps the sheet and draft intact until the user retries or
    /// explicitly confirms discarding the draft.
    private func confirmSaveBeforeLeaving() -> Bool {
        while true {
            switch saveCurrent(showStatus: false) {
            case .saved, .unchanged:
                return true
            case .failed:
                let message = store.lastSaveError ?? "保存周计划失败"
                switch promptAfterSaveFailure(message) {
                case .retry:
                    continue
                case .discard:
                    return true
                case .cancel:
                    return false
                }
            }
        }
    }

    private func switchToWeek(_ rawStart: LocalDate) {
        let target = LocalDate.weekStart(for: rawStart, calendar: calendar)
        guard target != currentWeekStart else {
            rebuildHistory(selecting: currentWeekStart)
            return
        }
        guard confirmSaveBeforeLeaving() else {
            rebuildHistory(selecting: currentWeekStart)
            return
        }
        loadWeekData(target)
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

    private func finishSheet(_ code: NSApplication.ModalResponse = .OK) {
        didFinish = true
        PlanSheet.finish(panel, code: code)
    }

    @objc private func closePressed() {
        guard confirmSaveBeforeLeaving() else { return }
        resultWeek = nil
        finishSheet(.cancel)
    }

    @objc private func openPlanPressed() {
        guard confirmSaveBeforeLeaving() else { return }
        resultWeek = currentWeekStart
        finishSheet()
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
    var debugDidFinish: Bool { didFinish }
    var debugResultWeek: LocalDate? { resultWeek }
    func debugAttemptSwitch(to week: LocalDate) { switchToWeek(week) }
    func debugAttemptClose() { closePressed() }
    func debugAttemptOpenPlan() { openPlanPressed() }
}
