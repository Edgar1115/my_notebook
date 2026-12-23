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

// MARK: - Weekly review view

/// Embedded weekly review + next-week goals page. It lives inside the weekly
/// page's shared scroll area (no NSPanel/NSWindow), keeps the week navigation,
/// history picker, save status and failure/discard protections of the old
/// review sheet, and reports its required height so the outer card scrolls.
final class WeeklyReviewView: NSView {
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
    /// Called after the user confirms "打开这周计划" (the draft has already
    /// been saved or explicitly discarded). The parent switches to the plan
    /// page and jumps to the returned week.
    var onOpenPlan: ((LocalDate) -> Void)?
    /// Called when status/error text or week data changes the page height.
    var onRequestLayout: (() -> Void)?

    private let headingLabel = SheetStyle.heading("周复盘")
    private let prevButton = PillButton(title: "上一周")
    private let nextButton = PillButton(title: "下一周")
    private let todayButton = PillButton(title: "本周")
    private let weekLabel = SheetStyle.wrappingLabel("", font: Typography.weekRange, color: Palette.ink)
    private let historyLabel = SheetStyle.label("历史记录", font: Typography.sheetLabel, color: Palette.inkSecondary)
    private let historyPopup = SheetPopupButton(frame: .zero)
    private let statsLabel = SheetStyle.wrappingLabel("", font: Typography.statisticSmall, color: Palette.inkSecondary)
    private let reviewLabel = SheetStyle.label("本周复盘", font: Typography.sectionLabel, color: Palette.ink)
    private let reviewHint = SheetStyle.label("做得好的、卡住的地方", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let reviewTextView = ReviewTextView()
    private let goalsLabel = SheetStyle.label("下周目标", font: Typography.sectionLabel, color: Palette.ink)
    private let goalsHint = SheetStyle.label("想调整或开始的事", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let goalsTextView = ReviewTextView()
    private let statusLabel = SheetStyle.wrappingLabel("", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let openPlanButton = PillButton(title: "打开这周计划")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private var padding: CGFloat { PlanSheet.horizontalPadding }

    private(set) var currentWeekStart: LocalDate
    private var historyWeeks: [LocalDate] = []
    private var isApplyingSave = false
    private var loadedReviewText = ""
    private var loadedGoalsText = ""
    private(set) var contentHeight: CGFloat = 0
    /// Test hook replacing the blocking confirmation alert.
    var debugFailedSaveDecision: ((String) -> FailedSaveDecision)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(store: WeeklyPlanStore, weekStart: LocalDate) {
        self.store = store
        self.calendar = store.calendar
        self.currentWeekStart = LocalDate.weekStart(for: weekStart, calendar: store.calendar)
        super.init(frame: .zero)
        configure()
        loadWeekData(currentWeekStart)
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
        // The card keeps its fixed light paper identity; embedded native
        // controls (text fields, popup, color wells) must match that palette.
        appearance = NSAppearance(named: .aqua)
        let views: [NSView] = [
            headingLabel, prevButton, nextButton, todayButton, weekLabel, historyLabel, historyPopup,
            statsLabel, reviewLabel, reviewHint, reviewTextView, goalsLabel, goalsHint, goalsTextView,
            statusLabel, openPlanButton, saveButton
        ]
        views.forEach { addSubview($0) }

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
        historyPopup.target = self
        historyPopup.action = #selector(historyChanged)

        openPlanButton.target = self
        openPlanButton.action = #selector(openPlanPressed)
        openPlanButton.toolTip = "回到计划页并查看这一周"
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.keyEquivalent = "\r"

        setAccessibilityRole(.group)
        setAccessibilityLabel("周复盘")
    }

    // MARK: Layout

    /// Lays out the page for `width` inside the shared outer scroll area and
    /// returns the required content height. The parent gives this view (or
    /// its document wrapper) at least the viewport height.
    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let sheetWidth = max(120, width)
        let sheetPadding = padding
        let innerWidth = max(60, sheetWidth - sheetPadding * 2)
        let lineGap = Typography.spacing(4)

        headingLabel.font = Typography.sheetTitle
        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        var y = Typography.spacing(18)
        headingLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: headingHeight)
        y += headingHeight + Typography.spacing(4)

        // Week navigation row: buttons and range share a row; if the range
        // (or the buttons) no longer fit on a narrow card, wrap onto their
        // own rows instead of clipping.
        let navFont = Typography.weekRange
        weekLabel.font = navFont
        let prevSize = prevButton.intrinsicContentSize
        let nextSize = nextButton.intrinsicContentSize
        let todaySize = todayButton.intrinsicContentSize
        let prevW = min(innerWidth, max(Typography.spacing(54), prevSize.width))
        let nextW = min(innerWidth, max(Typography.spacing(54), nextSize.width))
        let todayW = min(innerWidth, max(Typography.spacing(50), todaySize.width))
        let navHeight = max(prevSize.height, nextSize.height, todaySize.height, Typography.spacing(26))
        let buttonGap = Typography.spacing(4)
        let buttonsWidth = prevW + buttonGap + nextW + buttonGap + todayW
        let weekRangeLineH = ceil(Typography.lineHeight(navFont)) + 2
        let naturalRangeWidth = ceil(Draw.textSize(weekLabel.stringValue, font: navFont).width) + Typography.spacing(8)

        if buttonsWidth + Typography.spacing(8) + max(Typography.spacing(70), naturalRangeWidth) <= innerWidth {
            let weekW = min(naturalRangeWidth, max(60, innerWidth - buttonsWidth - Typography.spacing(8)))
            let rangeText = weekLabel.stringValue
            let weekH = rangeText.isEmpty
                ? weekRangeLineH
                : max(
                    weekRangeLineH,
                    SheetStyle.wrappedHeight(rangeText, font: navFont, width: max(20, weekW - Typography.spacing(2)))
                )
            let navRowHeight = max(navHeight, weekH)
            let buttonY = y + (navRowHeight - navHeight) / 2
            prevButton.frame = NSRect(x: sheetPadding, y: buttonY, width: prevW, height: navHeight)
            nextButton.frame = NSRect(
                x: prevButton.frame.maxX + buttonGap,
                y: buttonY,
                width: nextW,
                height: navHeight
            )
            todayButton.frame = NSRect(
                x: nextButton.frame.maxX + buttonGap,
                y: buttonY,
                width: todayW,
                height: navHeight
            )
            let weekX = todayButton.frame.maxX + Typography.spacing(8)
            let weekAvailable = max(40, sheetPadding + innerWidth - weekX)
            weekLabel.frame = NSRect(
                x: weekX,
                y: y + (navRowHeight - weekH) / 2,
                width: weekAvailable,
                height: weekH + 1
            )
            y += navRowHeight + Typography.spacing(8)
        } else {
            // Place the three navigation buttons first, wrapping them if even
            // that row is too tight for the current font scale.
            var buttonX = sheetPadding
            var buttonY = y
            var maxButtonY = buttonY
            for (button, buttonWidth) in [
                (prevButton, prevW), (nextButton, nextW), (todayButton, todayW)
            ] {
                if buttonX > sheetPadding + 0.5 && buttonX + buttonWidth > sheetPadding + innerWidth + 0.5 {
                    buttonX = sheetPadding
                    buttonY = maxButtonY + Typography.spacing(4)
                }
                button.frame = NSRect(x: buttonX, y: buttonY, width: buttonWidth, height: navHeight)
                maxButtonY = max(maxButtonY, buttonY + navHeight)
                buttonX += buttonWidth + buttonGap
            }
            y = maxButtonY + Typography.spacing(5)
            let rangeText = weekLabel.stringValue
            let weekH = rangeText.isEmpty
                ? weekRangeLineH
                : max(
                    weekRangeLineH,
                    SheetStyle.wrappedHeight(rangeText, font: navFont, width: max(40, innerWidth - Typography.spacing(6)))
                )
            weekLabel.frame = NSRect(
                x: sheetPadding,
                y: y,
                width: innerWidth,
                height: weekH + 1
            )
            y += weekH + 1 + Typography.spacing(8)
        }

        // History picker
        historyLabel.font = Typography.sheetLabel
        let historyLabelW = max(
            Typography.spacing(52),
            ceil(Draw.textSize("历史记录", font: Typography.sheetLabel).width) + Typography.spacing(6)
        )
        let popupHeight = SheetStyle.fieldHeight
        let historyLabelH = SheetStyle.labelLineHeight
        historyLabel.frame = NSRect(
            x: sheetPadding,
            y: y + max(0, (popupHeight - historyLabelH) / 2),
            width: min(historyLabelW, innerWidth),
            height: historyLabelH
        )
        let popupX = sheetPadding + min(historyLabelW, innerWidth) + Typography.spacing(6)
        let popupW = max(60, sheetPadding + innerWidth - popupX)
        historyPopup.frame = NSRect(x: popupX, y: y, width: popupW, height: popupHeight)
        y += popupHeight + Typography.spacing(10)

        // Stats
        statsLabel.font = Typography.statisticSmall
        let statsText = statsLabel.stringValue
        let statsLineH = ceil(Typography.lineHeight(Typography.statisticSmall)) + 2
        let statsH = statsText.isEmpty
            ? statsLineH
            : max(
                statsLineH,
                SheetStyle.wrappedHeight(statsText, font: Typography.statisticSmall, width: max(40, innerWidth - Typography.spacing(6)))
            )
        statsLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: statsH + 1)
        y += statsH + 1 + Typography.spacing(8)

        func placeSectionHeader(label: NSTextField, hint: NSTextField) -> CGFloat {
            label.font = Typography.sectionLabel
            hint.font = Typography.sheetHint
            // NSTextField's cell needs a little slack beyond the raw glyph
            // measurement; without it Chinese titles get tail-truncated.
            let labelW = ceil(Draw.textSize(label.stringValue, font: Typography.sectionLabel).width) + Typography.spacing(6)
            let hintText = hint.stringValue
            let hintLineH = ceil(Typography.lineHeight(Typography.sheetHint)) + 1
            let labelLineH = max(hintLineH, ceil(Typography.lineHeight(Typography.sectionLabel)) + 1)
            let hintW = ceil(Draw.textSize(hintText, font: Typography.sheetHint).width) + Typography.spacing(6)
            if labelW + Typography.spacing(12) + hintW <= innerWidth {
                label.frame = NSRect(x: sheetPadding, y: y, width: min(innerWidth, labelW), height: labelLineH)
                hint.frame = NSRect(
                    x: sheetPadding + innerWidth - hintW,
                    y: y + max(0, (labelLineH - hintLineH) / 2),
                    width: hintW,
                    height: hintLineH
                )
                return labelLineH
            }
            label.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: labelLineH)
            let wrapped = SheetStyle.wrappedHeight(hintText, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6)))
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
            : max(
                statusLineH,
                SheetStyle.wrappedHeight(statusText, font: Typography.sheetHint, width: max(40, innerWidth - Typography.spacing(6)))
            )
        statusLabel.frame = NSRect(x: sheetPadding, y: y, width: innerWidth, height: statusH + 1)
        y += statusH + 1 + Typography.spacing(7)

        // Buttons: save anchored right, open-plan anchored left. If the row
        // cannot fit, open-plan moves to its own line above; the save button
        // is never clipped or removed.
        let saveSize = saveButton.intrinsicContentSize
        let openSize = openPlanButton.intrinsicContentSize
        let buttonHeight = max(SheetStyle.buttonHeight, saveSize.height, openSize.height)
        let saveW = min(innerWidth, max(Typography.spacing(84), saveSize.width))
        let openW = min(innerWidth, max(Typography.spacing(104), openSize.width))
        if openW + Typography.spacing(12) + saveW <= innerWidth {
            openPlanButton.frame = NSRect(x: sheetPadding, y: y, width: openW, height: buttonHeight)
            saveButton.frame = NSRect(
                x: sheetPadding + innerWidth - saveW,
                y: y,
                width: saveW,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(18)
        } else {
            openPlanButton.frame = NSRect(x: sheetPadding, y: y, width: openW, height: buttonHeight)
            y += buttonHeight + Typography.spacing(6)
            saveButton.frame = NSRect(
                x: sheetPadding + innerWidth - saveW,
                y: y,
                width: saveW,
                height: buttonHeight
            )
            y += buttonHeight + Typography.spacing(18)
        }

        contentHeight = max(y + Typography.spacing(8), Typography.spacing(240))
        return contentHeight
    }

    // MARK: Data

    /// Loads the selected week from the store. Called when the review subpage
    /// is entered (and after an explicit week switch inside the page).
    func open(weekStart: LocalDate) {
        isApplyingSave = false
        loadWeekData(weekStart)
        needsLayout = true
    }

    private func refreshStatsLabel(for start: LocalDate) {
        let stats = store.weekStats(weekStarting: start)
        let percent = Int((stats.completionRate * 100).rounded())
        let actualText = stats.actualRecordedCount == 0
            ? "实际未记录"
            : "实际 \(stats.actualMinutes) 分钟"
        statsLabel.stringValue = "完成率 \(percent)%（\(stats.completedCount)/\(stats.totalCount) 项）· 计划 \(stats.plannedMinutes) 分钟 · 已勾选计划 \(stats.completedPlannedMinutes) 分钟 · \(actualText)"
    }

    private func loadWeekData(_ rawStart: LocalDate) {
        let start = LocalDate.weekStart(for: rawStart, calendar: calendar)
        store.ensureWeek(startingAt: start)
        currentWeekStart = start
        weekLabel.stringValue = WeekFormat.longRange(weekStart: start)
        refreshStatsLabel(for: start)

        let review = store.review(weekStarting: start)
        let reviewText = review?.review ?? ""
        let goalsText = review?.nextWeekGoals ?? ""
        reviewTextView.string = reviewText
        goalsTextView.string = goalsText
        loadedReviewText = reviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        loadedGoalsText = goalsText.trimmingCharacters(in: .whitespacesAndNewlines)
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
        needsLayout = true
    }

    /// Called by the parent when another store mutation reloads the app. It
    /// refreshes stats/history but never overwrites an in-progress draft.
    func storeDidChangeExternally() {
        guard !isApplyingSave else { return }
        refreshStatsLabel(for: currentWeekStart)
        rebuildHistory(selecting: currentWeekStart)
        let stored = store.review(weekStarting: currentWeekStart)
        let storedReview = stored?.review ?? ""
        let storedGoals = stored?.nextWeekGoals ?? ""
        let currentReview = reviewTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentGoals = goalsTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLocalDraft = currentReview != loadedReviewText || currentGoals != loadedGoalsText
        if !hasLocalDraft, storedReview != loadedReviewText || storedGoals != loadedGoalsText {
            reviewTextView.string = storedReview
            goalsTextView.string = storedGoals
            loadedReviewText = storedReview
            loadedGoalsText = storedGoals
        }
        needsLayout = true
    }

    private func resetDraftFromStore() {
        let review = store.review(weekStarting: currentWeekStart)
        let reviewText = review?.review ?? ""
        let goalsText = review?.nextWeekGoals ?? ""
        reviewTextView.string = reviewText
        goalsTextView.string = goalsText
        loadedReviewText = reviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        loadedGoalsText = goalsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if review == nil {
            statusLabel.stringValue = "尚未保存复盘"
            statusLabel.textColor = Palette.inkTertiary
            statusLabel.toolTip = nil
        } else {
            statusLabel.stringValue = "已保存"
            statusLabel.textColor = Palette.inkTertiary
            statusLabel.toolTip = nil
        }
        needsLayout = true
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
        for week in weeks {
            let hasReview = store.review(weekStarting: week) != nil
            let title = WeekFormat.compactRange(weekStart: week) + (hasReview ? " · 有复盘" : "")
            historyPopup.addItem(withTitle: title)
        }
        if let index = weeks.firstIndex(of: start) {
            historyPopup.selectItem(at: index)
        }
    }

    private func requestLayout() {
        needsLayout = true
        onRequestLayout?()
    }

    @discardableResult
    private func saveCurrent(showStatus: Bool) -> SaveOutcome {
        let trimmedReview = reviewTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGoals = goalsTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        isApplyingSave = true
        let changed = store.setReview(
            weekStarting: currentWeekStart,
            review: reviewTextView.string,
            nextWeekGoals: goalsTextView.string
        )
        isApplyingSave = false
        let outcome: SaveOutcome
        if store.lastSaveError != nil {
            outcome = .failed
            _ = showSaveErrorIfNeeded()
            NSSound.beep()
        } else if changed {
            outcome = .saved
            loadedReviewText = trimmedReview
            loadedGoalsText = trimmedGoals
            if showStatus {
                statusLabel.stringValue = "已保存"
                statusLabel.textColor = Palette.accent
                statusLabel.toolTip = nil
            }
        } else {
            outcome = .unchanged
            loadedReviewText = trimmedReview
            loadedGoalsText = trimmedGoals
            if showStatus {
                statusLabel.stringValue = "内容未更改"
                statusLabel.textColor = Palette.inkTertiary
                statusLabel.toolTip = nil
            }
        }
        rebuildHistory(selecting: currentWeekStart)
        requestLayout()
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

    /// Saves before switching weeks, leaving the review subpage or switching
    /// tabs. A failed save keeps this page and the draft intact until the
    /// user retries or explicitly confirms discarding the draft.
    @discardableResult
    func confirmSaveBeforeLeaving() -> Bool {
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
                    resetDraftFromStore()
                    requestLayout()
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
        requestLayout()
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
        let index = historyPopup.indexOfSelectedItem
        guard historyWeeks.indices.contains(index) else { return }
        switchToWeek(historyWeeks[index])
    }

    @objc private func savePressed() {
        _ = saveCurrent(showStatus: true)
    }

    @objc private func openPlanPressed() {
        guard confirmSaveBeforeLeaving() else { return }
        onOpenPlan?(currentWeekStart)
    }

    // MARK: Debug hooks

    static func debugMakeView(store: WeeklyPlanStore, weekStart: LocalDate) -> WeeklyReviewView {
        let view = WeeklyReviewView(store: store, weekStart: weekStart)
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 760)
        view.layoutSubtreeIfNeeded()
        return view
    }

    var debugReviewTextView: ReviewTextView { reviewTextView }
    var debugGoalsTextView: ReviewTextView { goalsTextView }
    var debugHistoryPopup: SheetPopupButton { historyPopup }
    var debugStatsLabel: NSTextField { statsLabel }
    var debugSaveButton: NSButton { saveButton }
    var debugOpenPlanButton: NSButton { openPlanButton }
    var debugStatusLabel: NSTextField { statusLabel }
    var debugCurrentWeekStart: LocalDate { currentWeekStart }
    var debugContentHeight: CGFloat { contentHeight }
    func debugAttemptSwitch(to week: LocalDate) { switchToWeek(week) }
    func debugAttemptOpenPlan() { openPlanPressed() }
}
