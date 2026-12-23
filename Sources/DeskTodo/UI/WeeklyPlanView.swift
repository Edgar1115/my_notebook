import AppKit
import DeskTodoCore

// MARK: - Week navigation bar

/// Prev / next week, the compact date range and a "back to this week" button.
final class WeekNavBarView: NSView {
    var onPrev: (() -> Void)?
    var onNext: (() -> Void)?
    var onToday: (() -> Void)?

    private let prevButton = IconButton(
        symbol: "chevron.left",
        symbolSize: 11,
        symbolWeight: .semibold,
        normalTint: Palette.inkSecondary,
        hoverTint: Palette.ink,
        hoverBackground: Palette.ink.withAlphaComponent(0.07),
        pressedBackground: Palette.ink.withAlphaComponent(0.12),
        label: "上一周"
    )
    private let nextButton = IconButton(
        symbol: "chevron.right",
        symbolSize: 11,
        symbolWeight: .semibold,
        normalTint: Palette.inkSecondary,
        hoverTint: Palette.ink,
        hoverBackground: Palette.ink.withAlphaComponent(0.07),
        pressedBackground: Palette.ink.withAlphaComponent(0.12),
        label: "下一周"
    )
    private let todayButton = PillButton(title: "本周")

    private var weekStart = LocalDate(year: 2000, month: 1, day: 1)
    private var isCurrentWeek = true

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        prevButton.target = self
        prevButton.action = #selector(prevPressed)
        prevButton.toolTip = "上一周"
        addSubview(prevButton)
        nextButton.target = self
        nextButton.action = #selector(nextPressed)
        nextButton.toolTip = "下一周"
        addSubview(nextButton)
        todayButton.target = self
        todayButton.action = #selector(todayPressed)
        todayButton.toolTip = "回到本周"
        addSubview(todayButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static var preferredHeight: CGFloat {
        let rangeHeight = ceil(Typography.lineHeight(Typography.weekRange)) + 2
        return max(
            Typography.spacing(30),
            rangeHeight + Typography.spacing(4),
            IconButton.defaultSide + Typography.spacing(4),
            max(PillButton.height(for: "本周"), PillButton.height(for: "回本周")) + Typography.spacing(4)
        )
    }

    func update(weekStart: LocalDate, currentWeekStart: LocalDate) {
        self.weekStart = weekStart
        self.isCurrentWeek = weekStart == currentWeekStart
        todayButton.titleText = isCurrentWeek ? "本周" : "回本周"
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let prevSize = prevButton.intrinsicContentSize
        let nextSize = nextButton.intrinsicContentSize
        let todaySize = todayButton.intrinsicContentSize
        let iconHeight = max(prevSize.height, nextSize.height)
        let prevFrame = NSRect(
            x: Typography.spacing(6),
            y: ((height - iconHeight) / 2).rounded(),
            width: prevSize.width,
            height: iconHeight
        )
        prevButton.frame = prevFrame
        nextButton.frame = NSRect(
            x: prevFrame.maxX + Typography.spacing(0),
            y: ((height - nextSize.height) / 2).rounded(),
            width: nextSize.width,
            height: nextSize.height
        )
        todayButton.frame = NSRect(
            x: bounds.width - Typography.spacing(8) - todaySize.width,
            y: ((height - todaySize.height) / 2).rounded(),
            width: todaySize.width,
            height: todaySize.height
        )
    }

    @objc private func prevPressed() { onPrev?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func todayPressed() { onToday?() }

    override func draw(_ dirtyRect: NSRect) {
        let rangeX = nextButton.frame.maxX + Typography.spacing(6)
        let rangeRight = todayButton.frame.minX - Typography.spacing(6)
        let available = max(20, rangeRight - rangeX)
        let text = WeekFormat.compactRange(weekStart: weekStart)
        var font = Typography.weekRange
        var size = Draw.textSize(text, font: font)
        if size.width > available {
            font = Typography.weekRangeCompact
            size = Draw.textSize(text, font: font)
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let wrappedHeight = max(
            size.height,
            SheetStyle.wrappedHeight(text, font: font, width: available)
        )
        let height = min(bounds.height - Typography.spacing(2), wrappedHeight + 2)
        let y = max(Typography.spacing(1), ((bounds.height - height) / 2).rounded())
        if size.width <= available, wrappedHeight <= bounds.height - Typography.spacing(2) {
            Draw.text(
                text,
                at: NSPoint(x: (rangeX + (available - size.width) / 2).rounded(), y: (bounds.height - size.height) / 2),
                font: font,
                color: Palette.ink
            )
        } else {
            (text as NSString).draw(
                with: NSRect(x: rangeX, y: y, width: available, height: height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: font,
                    .foregroundColor: Palette.ink,
                    .paragraphStyle: style
                ]
            )
        }
        if !isCurrentWeek {
            let dotSide = max(4, Typography.spacing(5))
            let dot = NSRect(
                x: rangeX - Typography.spacing(4) - dotSide / 2,
                y: bounds.midY - dotSide / 2,
                width: dotSide,
                height: dotSide
            )
            Palette.accent.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

// MARK: - Monday…Sunday selector

final class WeekDayStripView: NSView {
    var onSelect: ((LocalDate) -> Void)?

    private var dates: [LocalDate] = []
    private var selectedDate = LocalDate(year: 2000, month: 1, day: 1)
    private var today = LocalDate(year: 2000, month: 1, day: 1)
    private var calendar: Calendar = .weeklyPlan()
    private var cellRects: [NSRect] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static var preferredHeight: CGFloat {
        let weekdayH = ceil(Typography.lineHeight(Typography.dayStripWeekday))
        let numberH = ceil(Typography.lineHeight(Typography.dayStripNumber))
        return max(Typography.spacing(42), weekdayH + Typography.spacing(2) + numberH + Typography.spacing(10))
    }

    func update(weekStart: LocalDate, selectedDate: LocalDate, today: LocalDate, calendar: Calendar) {
        self.calendar = calendar
        self.dates = (0..<7).map { weekStart.adding(days: $0, calendar: calendar) }
        self.selectedDate = selectedDate
        self.today = today
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        recomputeRects()
    }

    private func recomputeRects() {
        guard dates.count == 7 else {
            cellRects = []
            return
        }
        let inset: CGFloat = Typography.spacing(8)
        let gap: CGFloat = Typography.spacing(2)
        let available = max(0, bounds.width - inset * 2 - gap * 6)
        let cellWidth = available / 7
        let verticalInset: CGFloat = Typography.spacing(2)
        cellRects = (0..<7).map { index in
            NSRect(
                x: inset + CGFloat(index) * (cellWidth + gap),
                y: verticalInset,
                width: cellWidth,
                height: max(0, bounds.height - verticalInset * 2)
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard dates.count == 7, cellRects.count == 7 else { return }
        for (index, date) in dates.enumerated() {
            let rect = cellRects[index]
            let isSelected = date == selectedDate
            let isToday = date == today
            let radius = min(Typography.spacing(10), rect.height / 2)
            if isSelected {
                Draw.fillRoundedRect(rect, radius: radius, color: Palette.accent)
            } else if isToday {
                Draw.fillRoundedRect(rect, radius: radius, color: Palette.accentSoft)
                Draw.strokeRoundedRect(
                    rect.insetBy(dx: 0.5, dy: 0.5),
                    radius: max(2, radius - 0.5),
                    color: Palette.accent.withAlphaComponent(0.45),
                    lineWidth: 1
                )
            }

            let weekdayText = date.weekday(calendar: calendar).shortName
            let numberText = "\(date.day)"
            let weekdaySize = Draw.textSize(weekdayText, font: Typography.dayStripWeekday)
            let numberSize = Draw.textSize(numberText, font: Typography.dayStripNumber)
            let lineGap = Typography.spacing(1)
            let total = weekdaySize.height + lineGap + numberSize.height
            let top = (rect.minY + max(Typography.spacing(1), ((rect.height - total) / 2).rounded()))

            let weekdayColor: NSColor
            if isSelected {
                weekdayColor = NSColor.white.withAlphaComponent(0.85)
            } else if isToday {
                weekdayColor = Palette.accent
            } else {
                weekdayColor = Palette.inkTertiary
            }
            Draw.centeredText(
                weekdayText,
                centerX: rect.midX,
                top: top,
                font: Typography.dayStripWeekday,
                color: weekdayColor
            )

            let numberColor: NSColor
            if isSelected {
                numberColor = .white
            } else if isToday {
                numberColor = Palette.accent
            } else {
                numberColor = Palette.ink
            }
            Draw.centeredText(
                numberText,
                centerX: rect.midX,
                top: top + weekdaySize.height + lineGap,
                font: Typography.dayStripNumber,
                color: numberColor
            )
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        for (index, rect) in cellRects.enumerated() where rect.contains(point) {
            onSelect?(dates[index])
            return
        }
        window?.makeFirstResponder(nil)
    }

    // MARK: Debug hooks

    var debugDates: [LocalDate] { dates }
    var debugSelectedDate: LocalDate { selectedDate }

    func debugSelect(index: Int) {
        guard dates.indices.contains(index) else { return }
        onSelect?(dates[index])
    }
}

// MARK: - Task row

/// One weekly-plan occurrence: checkbox, wrapping title, category/time/duration
/// meta line and always-available edit/delete buttons.
final class WeeklyTaskRowView: NSView {
    static var textLeading: CGFloat { Typography.spacing(44) }
    private static var contentInset: CGFloat { Typography.spacing(8) }
    private static var iconSide: CGFloat { max(24, IconButton.defaultSide) }
    private static var actionGap: CGFloat { Typography.spacing(4) }
    private static var actionHeight: CGFloat {
        max(
            Typography.spacing(24),
            IconButton.defaultSide,
            PillButton.height(for: "暂停"),
            PillButton.height(for: "完成"),
            PillButton.height(for: "开始")
        )
    }
    private static var topPadding: CGFloat { Typography.spacing(8) }
    private static var bottomPadding: CGFloat { Typography.spacing(8) }
    private static var minHeight: CGFloat {
        max(Typography.spacing(50), actionHeight + Typography.spacing(14))
    }

    let occurrence: WeeklyTaskOccurrence
    let category: TaskCategory
    let calendar: Calendar
    private var now: Date
    private var timerStatus: WeeklyTaskTimerStatus?

    var onToggle: ((UUID) -> Void)?
    var onEdit: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onStartTimer: ((UUID) -> Void)?
    var onPauseTimer: ((UUID) -> Void)?
    var onResumeTimer: ((UUID) -> Void)?
    var onCompleteTimer: ((UUID) -> Void)?
    var onCancelTimer: ((UUID) -> Void)?
    var onShowRecord: ((UUID) -> Void)?

    private let checkButton = CheckButton(frame: .zero)
    private let editButton: IconButton
    private let deleteButton: IconButton
    private let startButton = PillButton(title: "开始")
    private let timerToggleButton = PillButton(title: "暂停")
    private let completeButton = PillButton(title: "完成", prominent: true)
    private let recordButton: IconButton
    private var titleRect: NSRect = .zero
    private var metaRect: NSRect = .zero
    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(
        occurrence: WeeklyTaskOccurrence,
        category: TaskCategory,
        calendar: Calendar = .weeklyPlan(),
        now: Date = Date(),
        timerStatus: WeeklyTaskTimerStatus? = nil
    ) {
        self.occurrence = occurrence
        self.category = category
        self.calendar = calendar
        self.now = now
        self.timerStatus = timerStatus
        self.editButton = IconButton(
            symbol: "pencil",
            symbolSize: 10.5,
            symbolWeight: .medium,
            normalTint: Palette.inkTertiary,
            hoverTint: Palette.accent,
            hoverBackground: Palette.accent.withAlphaComponent(0.10),
            pressedBackground: Palette.accent.withAlphaComponent(0.16),
            label: "编辑：\(occurrence.title)"
        )
        self.deleteButton = IconButton(
            symbol: "trash",
            symbolSize: 11,
            symbolWeight: .medium,
            normalTint: Palette.inkTertiary,
            hoverTint: Palette.danger,
            hoverBackground: Palette.danger.withAlphaComponent(0.10),
            pressedBackground: Palette.danger.withAlphaComponent(0.16),
            label: "删除：\(occurrence.title)"
        )
        self.recordButton = IconButton(
            symbol: "doc.text",
            symbolSize: 10.5,
            symbolWeight: .medium,
            normalTint: Palette.inkTertiary,
            hoverTint: Palette.accent,
            hoverBackground: Palette.accent.withAlphaComponent(0.10),
            pressedBackground: Palette.accent.withAlphaComponent(0.16),
            label: "查看执行记录：\(occurrence.title)"
        )
        super.init(frame: .zero)
        checkButton.isChecked = occurrence.isDone
        checkButton.taskTitle = occurrence.title
        checkButton.target = self
        checkButton.action = #selector(checkPressed)
        addSubview(checkButton)

        editButton.target = self
        editButton.action = #selector(editPressed)
        editButton.toolTip = occurrence.isRecurring ? "编辑本次或周期模板" : "编辑任务"
        addSubview(editButton)

        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        deleteButton.toolTip = occurrence.isRecurring ? "删除本次（周期模板保留）" : "删除任务"
        addSubview(deleteButton)

        startButton.target = self
        startButton.action = #selector(startPressed)
        startButton.toolTip = "手动开始任务计时"
        startButton.setAccessibilityLabel("开始计时：\(occurrence.title)")
        addSubview(startButton)

        timerToggleButton.target = self
        timerToggleButton.action = #selector(timerTogglePressed)
        addSubview(timerToggleButton)

        completeButton.target = self
        completeButton.action = #selector(completePressed)
        completeButton.toolTip = "完成任务并保存实际执行记录"
        completeButton.setAccessibilityLabel("完成计时任务：\(occurrence.title)")
        addSubview(completeButton)

        recordButton.target = self
        recordButton.action = #selector(recordPressed)
        recordButton.toolTip = "查看完整执行记录"
        addSubview(recordButton)

        configureActionVisibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureActionVisibility() {
        let timing = occurrence.timer != nil
        startButton.isHidden = occurrence.isDone || timing
        timerToggleButton.isHidden = !timing
        completeButton.isHidden = !timing
        recordButton.isHidden = occurrence.execution == nil || timing
        editButton.isHidden = timing
        deleteButton.isHidden = timing
        if let timer = occurrence.timer {
            let paused = timer.state == .paused
            timerToggleButton.titleText = paused ? "继续" : "暂停"
            timerToggleButton.toolTip = paused ? "继续计时" : "暂停计时"
            timerToggleButton.setAccessibilityLabel(paused ? "继续计时：\(occurrence.title)" : "暂停计时：\(occurrence.title)")
        }
    }

    func updateTimerDisplay(now: Date, timerStatus: WeeklyTaskTimerStatus? = nil) {
        guard self.now != now || self.timerStatus != timerStatus else { return }
        self.now = now
        self.timerStatus = timerStatus
        needsDisplay = true
    }

    // MARK: Metrics

    private static func pillWidth(_ title: String, prominent: Bool = false) -> CGFloat {
        ceil(
            Draw.textSize(title, font: Typography.pill).width
                + Typography.spacing(prominent ? 24 : 20)
        )
    }

    static func actionArea(for occurrence: WeeklyTaskOccurrence) -> CGFloat {
        var widths: [CGFloat] = []
        if let timer = occurrence.timer {
            widths.append(pillWidth(timer.state == .paused ? "继续" : "暂停"))
            widths.append(pillWidth("完成", prominent: true))
        } else {
            if !occurrence.isDone { widths.append(pillWidth("开始")) }
            if occurrence.execution != nil { widths.append(iconSide) }
            widths.append(iconSide)
            widths.append(iconSide)
        }
        guard !widths.isEmpty else { return 0 }
        return widths.reduce(0, +) + actionGap * CGFloat(widths.count - 1)
    }

    static func titleWidth(forRowWidth width: CGFloat, occurrence: WeeklyTaskOccurrence) -> CGFloat {
        max(50, width - textLeading - actionArea(for: occurrence))
    }

    static func metaWidth(forRowWidth width: CGFloat) -> CGFloat {
        max(50, width - textLeading - Typography.spacing(10))
    }

    static func metaText(
        for occurrence: WeeklyTaskOccurrence,
        categoryName: String,
        now: Date = Date(),
        calendar: Calendar = .weeklyPlan(),
        timerStatus: WeeklyTaskTimerStatus? = nil
    ) -> String {
        WeeklyTimerPresentation.metaText(
            for: occurrence,
            categoryName: categoryName,
            now: now,
            calendar: calendar,
            timerStatus: timerStatus
        )
    }

    private static func worstCaseMetaText(
        for occurrence: WeeklyTaskOccurrence,
        categoryName: String,
        now: Date,
        calendar: Calendar
    ) -> String {
        guard occurrence.timer != nil else {
            return metaText(for: occurrence, categoryName: categoryName, now: now, calendar: calendar)
        }
        let time = PlanTime.rangeOrLabel(
            startMinute: occurrence.startMinute,
            timeLabel: occurrence.timeLabel,
            durationMinutes: occurrence.durationMinutes
        )
        var parts = [categoryName, time, "\(occurrence.durationMinutes) 分钟", "已暂停 · 已超时 00:00:00"]
        if let execution = occurrence.execution {
            let range = WeeklyTimerFormat.actualRange(
                startedAt: execution.actualStartedAt,
                completedAt: execution.actualCompletedAt,
                calendar: calendar
            )
            parts.append("实际 \(range)")
            parts.append("有效 \(execution.effectiveMinutes) 分钟")
            parts.append(WeeklyTimerFormat.timingText(execution))
        }
        return parts.joined(separator: " · ")
    }

    static func metaHeight(
        for occurrence: WeeklyTaskOccurrence,
        categoryName: String,
        rowWidth: CGFloat,
        now: Date = Date(),
        calendar: Calendar = .weeklyPlan(),
        timerStatus: WeeklyTaskTimerStatus? = nil
    ) -> CGFloat {
        let width = metaWidth(forRowWidth: rowWidth)
        let current = wrappedTextHeight(
            metaText(
                for: occurrence,
                categoryName: categoryName,
                now: now,
                calendar: calendar,
                timerStatus: timerStatus
            ),
            font: Typography.rowMeta,
            width: width,
            lineSpacing: Typography.spacing(1.5)
        )
        guard occurrence.timer != nil else { return current }
        let worst = wrappedTextHeight(
            worstCaseMetaText(for: occurrence, categoryName: categoryName, now: now, calendar: calendar),
            font: Typography.rowMeta,
            width: width,
            lineSpacing: Typography.spacing(1.5)
        )
        return max(current, worst)
    }

    static func height(
        for occurrence: WeeklyTaskOccurrence,
        categoryName: String,
        rowWidth: CGFloat,
        now: Date = Date(),
        calendar: Calendar = .weeklyPlan()
    ) -> CGFloat {
        let textHeight = Draw.titleHeight(
            occurrence.title,
            isDone: occurrence.isDone,
            width: titleWidth(forRowWidth: rowWidth, occurrence: occurrence)
        )
        let metaHeight = metaHeight(
            for: occurrence,
            categoryName: categoryName,
            rowWidth: rowWidth,
            now: now,
            calendar: calendar
        )
        return max(
            minHeight,
            topPadding + ceil(textHeight) + Typography.spacing(2) + ceil(metaHeight) + bottomPadding
        )
    }

    private static func wrappedTextHeight(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        lineSpacing: CGFloat
    ) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        return ceil(rect.height)
    }

    // MARK: Layout & drawing

    override func layout() {
        super.layout()
        let rowWidth = bounds.width
        let textWidth = Self.titleWidth(forRowWidth: rowWidth, occurrence: occurrence)
        let textHeight = Draw.titleHeight(occurrence.title, isDone: occurrence.isDone, width: textWidth)
        titleRect = NSRect(
            x: Self.textLeading,
            y: Self.topPadding,
            width: textWidth,
            height: textHeight + 2
        )
        let metaH = Self.metaHeight(
            for: occurrence,
            categoryName: category.name,
            rowWidth: rowWidth,
            now: now,
            calendar: calendar,
            timerStatus: timerStatus
        )
        metaRect = NSRect(
            x: Self.textLeading,
            y: Self.topPadding + ceil(textHeight) + Typography.spacing(2),
            width: Self.metaWidth(forRowWidth: rowWidth),
            height: metaH + 1
        )

        let firstLineHeight = ceil(
            max(Typography.lineHeight(Typography.row), Typography.lineHeight(Typography.rowDone))
        )
        let centerY = Self.topPadding + min(ceil(textHeight), firstLineHeight) / 2
        let checkSide = checkButton.intrinsicContentSize
        checkButton.frame = NSRect(
            x: max(0, Self.contentInset - (checkSide.width - 28) / 2),
            y: (centerY - checkSide.height / 2).rounded(),
            width: checkSide.width,
            height: checkSide.height
        )

        let actionY = max(0, (Self.topPadding - Typography.spacing(2)).rounded())
        var right = rowWidth - Self.contentInset
        let pillH = max(Self.actionHeight, PillButton.height(for: "暂停"))
        let iconSide = Self.iconSide
        func place(_ view: NSView, width: CGFloat, height: CGFloat) {
            let x = max(Self.contentInset, right - width)
            view.frame = NSRect(x: x, y: actionY, width: width, height: height)
            right = view.frame.minX - Self.actionGap
        }
        if let timer = occurrence.timer {
            place(completeButton, width: Self.pillWidth("完成", prominent: true), height: max(pillH, PillButton.height(for: "完成")))
            let toggleTitle = timer.state == .paused ? "继续" : "暂停"
            place(timerToggleButton, width: Self.pillWidth(toggleTitle), height: max(pillH, PillButton.height(for: toggleTitle)))
        } else {
            place(deleteButton, width: iconSide, height: iconSide)
            place(editButton, width: iconSide, height: iconSide)
            if !recordButton.isHidden {
                place(recordButton, width: iconSide, height: iconSide)
            }
            if !startButton.isHidden {
                place(startButton, width: Self.pillWidth("开始"), height: max(pillH, PillButton.height(for: "开始")))
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            Draw.fillRoundedRect(bounds, radius: 10, color: Palette.rowHover)
        }
        (occurrence.title as NSString).draw(
            with: titleRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: Draw.titleAttributes(isDone: occurrence.isDone)
        )

        let dotSide = max(5, Typography.spacing(6))
        let metaFont = Typography.rowMeta
        let firstMetaLine = ceil(Typography.lineHeight(metaFont))
        let dotCenterY = metaRect.minY + firstMetaLine / 2
        let dotColor = (NSColor(hex: category.colorHex) ?? Palette.inkSecondary)
            .withAlphaComponent(occurrence.isDone ? 0.45 : 0.95)
        dotColor.setFill()
        NSBezierPath(
            ovalIn: NSRect(x: metaRect.minX, y: dotCenterY - dotSide / 2, width: dotSide, height: dotSide)
        ).fill()

        let style = NSMutableParagraphStyle()
        style.lineSpacing = Typography.spacing(1.5)
        style.lineBreakMode = .byWordWrapping
        let metaColor: NSColor
        if timerStatus?.isOvertime == true {
            metaColor = Palette.danger
        } else {
            metaColor = occurrence.isDone ? Palette.inkTertiary : Palette.inkSecondary
        }
        let metaAttributes: [NSAttributedString.Key: Any] = [
            .font: Typography.rowMeta,
            .foregroundColor: metaColor,
            .paragraphStyle: style
        ]
        let metaInset = Typography.spacing(10)
        let textRect = NSRect(
            x: metaRect.minX + metaInset,
            y: metaRect.minY - 1,
            width: max(20, metaRect.width - metaInset),
            height: metaRect.height + 2
        )
        (Self.metaText(
            for: occurrence,
            categoryName: category.name,
            now: now,
            calendar: calendar,
            timerStatus: timerStatus
        ) as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: metaAttributes
        )
    }

    // MARK: Mouse & menu

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 && titleRect.insetBy(dx: -6, dy: -4).contains(point) {
            onEdit?(occurrence.id)
            return
        }
        window?.makeFirstResponder(nil)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        if let timer = occurrence.timer {
            add(timer.state == .running ? "暂停计时" : "继续计时", #selector(timerToggleFromMenu))
            add("完成任务", #selector(completeFromMenu))
            add("取消计时…", #selector(cancelTimerFromMenu))
            if occurrence.execution != nil {
                add("查看执行记录…", #selector(recordFromMenu))
            }
            return menu
        }

        if !occurrence.isDone {
            add("开始计时", #selector(startTimerFromMenu))
        }
        if occurrence.execution != nil {
            add("查看执行记录…", #selector(recordFromMenu))
        }
        add("编辑…", #selector(editFromMenu))
        add(
            occurrence.isDone ? "标记为未完成" : "标记为已完成",
            #selector(toggleFromMenu)
        )
        menu.addItem(.separator())
        add(
            occurrence.isRecurring ? "删除本次（周期模板保留）" : "删除",
            #selector(deleteFromMenu)
        )
        return menu
    }

    @objc private func checkPressed() { onToggle?(occurrence.id) }
    @objc private func editPressed() { onEdit?(occurrence.id) }
    @objc private func deletePressed() { onDelete?(occurrence.id) }
    @objc private func startPressed() { onStartTimer?(occurrence.id) }
    @objc private func timerTogglePressed() {
        if occurrence.timer?.state == .paused {
            onResumeTimer?(occurrence.id)
        } else {
            onPauseTimer?(occurrence.id)
        }
    }
    @objc private func completePressed() { onCompleteTimer?(occurrence.id) }
    @objc private func recordPressed() { onShowRecord?(occurrence.id) }
    @objc private func editFromMenu() { onEdit?(occurrence.id) }
    @objc private func toggleFromMenu() { onToggle?(occurrence.id) }
    @objc private func deleteFromMenu() { onDelete?(occurrence.id) }
    @objc private func startTimerFromMenu() { onStartTimer?(occurrence.id) }
    @objc private func timerToggleFromMenu() { timerTogglePressed() }
    @objc private func completeFromMenu() { onCompleteTimer?(occurrence.id) }
    @objc private func cancelTimerFromMenu() { onCancelTimer?(occurrence.id) }
    @objc private func recordFromMenu() { onShowRecord?(occurrence.id) }

    // MARK: Debug hooks

    var debugCheckButton: NSButton { checkButton }
    var debugEditButton: NSButton { editButton }
    var debugDeleteButton: NSButton { deleteButton }
    var debugStartButton: NSButton { startButton }
    var debugTimerToggleButton: NSButton { timerToggleButton }
    var debugCompleteButton: NSButton { completeButton }
    var debugRecordButton: NSButton { recordButton }
    var debugTitleRect: NSRect { titleRect }
    var debugMetaRect: NSRect { metaRect }
    func debugMetaText(at date: Date) -> String {
        Self.metaText(
            for: occurrence,
            categoryName: category.name,
            now: date,
            calendar: calendar
        )
    }
}

// MARK: - Scrollable weekly document

/// The scrolling part of the weekly page: statistics card, action buttons,
/// either the selected day or the expanded Monday–Sunday agenda.
final class WeeklyPlanDocumentView: NSView {
    private struct StatRowLayout {
        let title: String
        let countText: String
        let meta: String
        let rate: Double
        let titleRect: NSRect
        let countRect: NSRect
        let trackRect: NSRect
        let metaRect: NSRect
    }

    private struct CategoryStatRow {
        let name: String
        let colorHex: String
        let meta: String
        let plannedMinutes: Int
        let completedPlannedMinutes: Int
        let actualMinutes: Int
        let actualRecordedCount: Int
        let nameRect: NSRect
        let metaRect: NSRect
        let dotRect: NSRect
        let stacked: Bool
    }

    private let store: WeeklyPlanStore
    private let calendar: Calendar

    var selectedDate = LocalDate(year: 2000, month: 1, day: 1)
    var weekStart = LocalDate(year: 2000, month: 1, day: 1)
    var isWeekExpanded = false
    var today = LocalDate(year: 2000, month: 1, day: 1)
    private var now = Date()

    var onToggleOccurrence: ((UUID) -> Void)?
    var onEditOccurrence: ((UUID) -> Void)?
    var onDeleteOccurrence: ((UUID) -> Void)?
    var onSelectDate: ((LocalDate) -> Void)?
    var onStartTimer: ((UUID) -> Void)?
    var onPauseTimer: ((UUID) -> Void)?
    var onResumeTimer: ((UUID) -> Void)?
    var onCompleteTimer: ((UUID) -> Void)?
    var onCancelTimer: ((UUID) -> Void)?
    var onShowRecord: ((UUID) -> Void)?

    private var rowViews: [WeeklyTaskRowView] = []
    private var statCardRect: NSRect = .zero
    private var statRows: [StatRowLayout] = []
    private var categoryStatRows: [CategoryStatRow] = []
    private var categorySectionTop: CGFloat = 0
    private var categoryCardRect: NSRect = .zero
    private var categoryEmptyTextRect: NSRect = .zero
    private var weekHeaderRects: [(date: LocalDate, rect: NSRect)] = []
    private var emptyStateRect: NSRect = .zero
    private var emptyTitleRect: NSRect = .zero
    private var emptyHintRect: NSRect = .zero
    private var showsDayEmptyState = false
    private var sideInset: CGFloat { Typography.spacing(10) }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(store: WeeklyPlanStore) {
        self.store = store
        self.calendar = store.calendar
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Reload & layout

    @discardableResult
    func reload(width: CGFloat, viewportHeight: CGFloat, now: Date = Date()) -> CGFloat {
        self.now = now
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        weekHeaderRects.removeAll()
        statRows.removeAll()
        categoryStatRows.removeAll()
        showsDayEmptyState = false
        categorySectionTop = 0
        categoryCardRect = .zero
        categoryEmptyTextRect = .zero
        emptyStateRect = .zero
        emptyTitleRect = .zero
        emptyHintRect = .zero

        let contentWidth = max(1, width)
        let side = sideInset
        let usableWidth = max(80, contentWidth - side * 2)

        // Statistics card
        let dayStats = store.dayStats(on: selectedDate)
        let weekStats = store.weekStats(weekStarting: weekStart)
        let cardPadding = Typography.spacing(12)
        let innerWidth = max(60, usableWidth - cardPadding * 2)

        func makeStatRow(
            title: String,
            countText: String,
            meta: String,
            rate: Double,
            rowY: CGFloat
        ) -> (layout: StatRowLayout, bottom: CGFloat) {
            let titleSize = Draw.textSize(title, font: Typography.statistic)
            let countSize = Draw.textSize(countText, font: Typography.statisticSmall)
            let titleLineH = ceil(Typography.lineHeight(Typography.statistic))
            let countLineH = ceil(Typography.lineHeight(Typography.statisticSmall))
            let innerX = statCardRect.minX + cardPadding
            let sameLine = titleSize.width + Typography.spacing(8) + countSize.width <= innerWidth
            let titleRect: NSRect
            let countRect: NSRect
            let headerHeight: CGFloat
            if sameLine {
                titleRect = NSRect(x: innerX, y: rowY, width: innerWidth - countSize.width - Typography.spacing(8), height: titleLineH + 1)
                countRect = NSRect(
                    x: innerX + innerWidth - countSize.width,
                    y: rowY + max(0, (titleLineH - countSize.height) / 2),
                    width: countSize.width,
                    height: countSize.height + 1
                )
                headerHeight = max(titleLineH, countSize.height) + 1
            } else {
                titleRect = NSRect(x: innerX, y: rowY, width: innerWidth, height: titleLineH + 1)
                countRect = NSRect(
                    x: innerX,
                    y: rowY + titleLineH + Typography.spacing(2),
                    width: innerWidth,
                    height: countSize.height + 1
                )
                headerHeight = titleLineH + Typography.spacing(2) + countLineH + 1
            }
            let trackHeight = max(3, Typography.spacing(4))
            let trackRect = NSRect(
                x: innerX,
                y: rowY + headerHeight + Typography.spacing(6),
                width: innerWidth,
                height: trackHeight
            )
            let metaStyle = NSMutableParagraphStyle()
            metaStyle.lineSpacing = Typography.spacing(2)
            metaStyle.lineBreakMode = .byWordWrapping
            let metaH = ceil(
                (meta as NSString).boundingRect(
                    with: NSSize(width: innerWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: Typography.statisticSmall, .paragraphStyle: metaStyle]
                ).height
            )
            let metaRect = NSRect(
                x: innerX,
                y: trackRect.maxY + Typography.spacing(6),
                width: innerWidth,
                height: metaH + 2
            )
            let layout = StatRowLayout(
                title: title,
                countText: countText,
                meta: meta,
                rate: rate,
                titleRect: titleRect,
                countRect: countRect,
                trackRect: trackRect,
                metaRect: metaRect
            )
            return (layout, metaRect.maxY)
        }

        let dayMeta = Self.statMeta(
            planned: dayStats.plannedMinutes,
            completedPlanned: dayStats.completedPlannedMinutes,
            actual: dayStats.actualMinutes,
            actualRecordedCount: dayStats.actualRecordedCount
        )
        let weekMeta = Self.statMeta(
            planned: weekStats.plannedMinutes,
            completedPlanned: weekStats.completedPlannedMinutes,
            actual: weekStats.actualMinutes,
            actualRecordedCount: weekStats.actualRecordedCount
        )
        let cardTop = Typography.spacing(8)
        // Measure both blocks first with a provisional rect width.
        statCardRect = NSRect(x: side, y: cardTop, width: usableWidth, height: 1)
        let firstTop = cardTop + Typography.spacing(8)
        let first = makeStatRow(
            title: "当日完成率 \(Self.percent(dayStats.completionRate))",
            countText: "\(dayStats.completedCount) / \(dayStats.totalCount) 项",
            meta: dayMeta,
            rate: dayStats.completionRate,
            rowY: firstTop
        )
        let secondTop = first.bottom + Typography.spacing(6)
        let second = makeStatRow(
            title: "本周完成率 \(Self.percent(weekStats.completionRate))",
            countText: "\(weekStats.completedCount) / \(weekStats.totalCount) 项",
            meta: weekMeta,
            rate: weekStats.completionRate,
            rowY: secondTop
        )
        statRows = [first.layout, second.layout]
        let cardBottom = second.bottom + Typography.spacing(8)
        statCardRect = NSRect(x: side, y: cardTop, width: usableWidth, height: max(1, cardBottom - cardTop))

        // The stat rows were measured against the final innerWidth already.
        var y = statCardRect.maxY + Typography.spacing(8)

        // Content: single selected day, or the full vertical week agenda
        if isWeekExpanded {
            let headerHeight = max(
                Typography.spacing(32),
                ceil(Typography.lineHeight(Typography.dayHeader)) + Typography.spacing(12)
            )
            let emptyHeight = max(
                Typography.spacing(22),
                ceil(Typography.lineHeight(Typography.sheetHint)) + Typography.spacing(6)
            )
            for offset in 0..<7 {
                let date = weekStart.adding(days: offset, calendar: calendar)
                let occurrences = store.occurrences(on: date)
                let headerRect = NSRect(x: side, y: y, width: usableWidth, height: headerHeight)
                weekHeaderRects.append((date, headerRect))
                y += headerHeight
                if occurrences.isEmpty {
                    y += emptyHeight
                } else {
                    for occurrence in occurrences {
                        y = appendRow(for: occurrence, x: side, y: y, rowWidth: usableWidth)
                    }
                }
                y += Typography.spacing(6)
            }
        } else {
            let occurrences = store.occurrences(on: selectedDate)
            let headerHeight = max(
                Typography.spacing(34),
                ceil(Typography.lineHeight(Typography.dayHeader)) + Typography.spacing(14)
            )
            let headerRect = NSRect(x: side, y: y, width: usableWidth, height: headerHeight)
            weekHeaderRects.append((selectedDate, headerRect))
            y += headerHeight
            if occurrences.isEmpty {
                showsDayEmptyState = true
                let emptyWidth = max(80, usableWidth)
                let titleText = "这一天还没有计划"
                let hintText = "点「添加」安排一项，或让周期任务自动排入。"
                let titleH = ceil(Typography.lineHeight(Typography.emptySmall))
                let hintW = max(40, emptyWidth - Typography.spacing(24))
                let hintH = Draw.wrappedTextSize(hintText, font: Typography.sheetHint, width: hintW).height
                let blockHeight = Typography.spacing(16) + titleH + Typography.spacing(6) + hintH + Typography.spacing(16)
                let height = max(Typography.spacing(78), blockHeight)
                emptyStateRect = NSRect(x: side, y: y, width: usableWidth, height: height)
                let contentTop = y + (height - (titleH + Typography.spacing(6) + hintH)) / 2
                let titleW = ceil(Draw.textSize(titleText, font: Typography.emptySmall).width)
                emptyTitleRect = NSRect(
                    x: emptyStateRect.midX - titleW / 2,
                    y: contentTop,
                    width: titleW,
                    height: titleH + 1
                )
                emptyHintRect = NSRect(
                    x: emptyStateRect.midX - hintW / 2,
                    y: emptyTitleRect.maxY + Typography.spacing(6),
                    width: hintW,
                    height: hintH + 1
                )
                y += height + Typography.spacing(8)
            } else {
                for occurrence in occurrences {
                    y = appendRow(for: occurrence, x: side, y: y, rowWidth: usableWidth)
                }
                y += Typography.spacing(6)
            }
        }

        // Weekly duration breakdown by category.
        y += Typography.spacing(8)
        categorySectionTop = y
        let headerLineH = max(
            ceil(Typography.lineHeight(Typography.sectionLabel)),
            ceil(Typography.lineHeight(Typography.sheetHint))
        ) + 1
        let cardTopY = y + headerLineH + Typography.spacing(4)
        let cardPaddingH = Typography.spacing(10)
        let verticalPadding = Typography.spacing(6)

        let categoryEntries = weekStats.categoryDurations.compactMap { entry -> (
            name: String, colorHex: String, planned: Int, completed: Int, actual: Int, count: Int
        )? in
            guard entry.hasAnyValue else { return nil }
            let category = store.category(id: entry.categoryId)
            return (
                category?.name ?? "未分类",
                category?.colorHex ?? "#6B7280",
                entry.plannedMinutes,
                entry.completedPlannedMinutes,
                entry.actualMinutes,
                entry.actualRecordedCount
            )
        }

        let dotSide = max(5, Typography.spacing(6))
        let nameLineH = ceil(Typography.lineHeight(Typography.rowMeta)) + 1
        let metaLineH = ceil(Typography.lineHeight(Typography.statisticSmall)) + 1
        var categoryLayouts: [CategoryStatRow] = []
        var cursorY = cardTopY + verticalPadding
        for entry in categoryEntries {
            let actualText = entry.count == 0 ? "—" : "\(entry.actual)"
            let meta = "计划 \(entry.planned) · 已勾选 \(entry.completed) · 实际 \(actualText)"
            let nameX = side + cardPaddingH + dotSide + Typography.spacing(6)
            let available = max(40, side + usableWidth - cardPaddingH - nameX)
            let nameSize = Draw.textSize(entry.name, font: Typography.rowMeta)
            let metaSize = Draw.textSize(meta, font: Typography.statisticSmall)
            let sameLine = nameSize.width + Typography.spacing(8) + metaSize.width <= available
            let nameRect: NSRect
            let metaRect: NSRect
            let rowHeight: CGFloat
            if sameLine {
                let rowLineH = max(nameLineH, metaLineH)
                nameRect = NSRect(x: nameX, y: cursorY + (rowLineH - nameLineH) / 2, width: max(20, available - metaSize.width - Typography.spacing(8)), height: nameLineH + 1)
                metaRect = NSRect(
                    x: side + usableWidth - cardPaddingH - metaSize.width,
                    y: cursorY + (rowLineH - metaLineH) / 2,
                    width: metaSize.width + 1,
                    height: metaLineH + 1
                )
                rowHeight = rowLineH + verticalPadding
            } else {
                let nameH = Draw.wrappedTextSize(entry.name, font: Typography.rowMeta, width: available).height
                let metaH = Draw.wrappedTextSize(meta, font: Typography.statisticSmall, width: available).height
                nameRect = NSRect(x: nameX, y: cursorY, width: available, height: nameH + 1)
                metaRect = NSRect(
                    x: nameX,
                    y: nameRect.maxY + Typography.spacing(2),
                    width: available,
                    height: metaH + 1
                )
                rowHeight = nameH + Typography.spacing(2) + metaH + verticalPadding
            }
            let rowMidY = cursorY + (rowHeight - verticalPadding) / 2
            let dotRect = NSRect(
                x: side + cardPaddingH,
                y: rowMidY - dotSide / 2,
                width: dotSide,
                height: dotSide
            )
            categoryLayouts.append(CategoryStatRow(
                name: entry.name,
                colorHex: entry.colorHex,
                meta: meta,
                plannedMinutes: entry.planned,
                completedPlannedMinutes: entry.completed,
                actualMinutes: entry.actual,
                actualRecordedCount: entry.count,
                nameRect: nameRect,
                metaRect: metaRect,
                dotRect: dotRect,
                stacked: !sameLine
            ))
            cursorY += rowHeight
        }
        categoryStatRows = categoryLayouts
        if categoryLayouts.isEmpty {
            let emptyHeight = max(Typography.spacing(22), metaLineH + Typography.spacing(8))
            categoryCardRect = NSRect(
                x: side,
                y: cardTopY,
                width: usableWidth,
                height: verticalPadding * 2 + emptyHeight - verticalPadding
            )
            let text = "本周还没有分类时长"
            let size = Draw.textSize(text, font: Typography.sheetHint)
            categoryEmptyTextRect = NSRect(
                x: categoryCardRect.midX - size.width / 2,
                y: categoryCardRect.midY - size.height / 2,
                width: size.width + 1,
                height: size.height + 1
            )
        } else {
            categoryCardRect = NSRect(
                x: side,
                y: cardTopY,
                width: usableWidth,
                height: max(1, cursorY - cardTopY + verticalPadding)
            )
        }
        y = categoryCardRect.maxY + Typography.spacing(8)

        needsDisplay = true
        return max(y, viewportHeight)
    }

    func updateTimerDisplay(at date: Date? = nil) {
        if let date { now = date } else { now = Date() }
        for row in rowViews {
            let status = store.timerStatus(for: row.occurrence, at: date)
            row.updateTimerDisplay(now: now, timerStatus: status)
        }
    }

    private func appendRow(for occurrence: WeeklyTaskOccurrence, x: CGFloat, y: CGFloat, rowWidth: CGFloat) -> CGFloat {
        let category = store.category(id: occurrence.categoryId)
            ?? TaskCategory(id: occurrence.categoryId, name: "未分类", colorHex: "#6B7280")
        let height = WeeklyTaskRowView.height(
            for: occurrence,
            categoryName: category.name,
            rowWidth: rowWidth,
            now: now,
            calendar: calendar
        )
        let row = WeeklyTaskRowView(
            occurrence: occurrence,
            category: category,
            calendar: calendar,
            now: now,
            timerStatus: store.timerStatus(for: occurrence)
        )
        row.frame = NSRect(x: x, y: y, width: rowWidth, height: height)
        row.onToggle = { [weak self] id in self?.onToggleOccurrence?(id) }
        row.onEdit = { [weak self] id in self?.onEditOccurrence?(id) }
        row.onDelete = { [weak self] id in self?.onDeleteOccurrence?(id) }
        row.onStartTimer = { [weak self] id in self?.onStartTimer?(id) }
        row.onPauseTimer = { [weak self] id in self?.onPauseTimer?(id) }
        row.onResumeTimer = { [weak self] id in self?.onResumeTimer?(id) }
        row.onCompleteTimer = { [weak self] id in self?.onCompleteTimer?(id) }
        row.onCancelTimer = { [weak self] id in self?.onCancelTimer?(id) }
        row.onShowRecord = { [weak self] id in self?.onShowRecord?(id) }
        addSubview(row)
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        rowViews.append(row)
        return y + height + Typography.spacing(2)
    }

    private static func percent(_ rate: Double) -> String {
        "\(Int((rate * 100).rounded()))%"
    }

    private static func statMeta(
        planned: Int,
        completedPlanned: Int,
        actual: Int,
        actualRecordedCount: Int
    ) -> String {
        let actualText = actualRecordedCount == 0 ? "实际未记录" : "实际 \(actual) 分钟"
        return "计划 \(planned) 分钟 · 已勾选计划 \(completedPlanned) 分钟 · \(actualText)"
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isWeekExpanded {
            for entry in weekHeaderRects where entry.rect.contains(point) {
                onSelectDate?(entry.date)
                return
            }
        }
        window?.makeFirstResponder(nil)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        drawStatsCard()
        if isWeekExpanded {
            drawWeekAgenda()
        } else {
            drawSelectedDay()
        }
        drawCategoryStats()
    }

    private func drawCategoryStats() {
        guard categorySectionTop > 0 else { return }
        let header = "本周分类时长"
        let headerSize = Draw.textSize(header, font: Typography.sectionLabel)
        let headerLineH = max(
            ceil(Typography.lineHeight(Typography.sectionLabel)),
            ceil(Typography.lineHeight(Typography.sheetHint))
        ) + 1
        let headerY = categorySectionTop + (headerLineH - headerSize.height) / 2
        Draw.text(
            header,
            at: NSPoint(x: sideInset + Typography.spacing(8), y: headerY),
            font: Typography.sectionLabel,
            color: Palette.inkSecondary
        )
        let hint = "单位：分钟"
        let hintSize = Draw.textSize(hint, font: Typography.sheetHint)
        Draw.text(
            hint,
            at: NSPoint(
                x: bounds.width - sideInset - Typography.spacing(8) - hintSize.width,
                y: categorySectionTop + (headerLineH - hintSize.height) / 2
            ),
            font: Typography.sheetHint,
            color: Palette.inkTertiary
        )

        guard !categoryCardRect.isEmpty else { return }
        Draw.fillRoundedRect(categoryCardRect, radius: Typography.spacing(10), color: Palette.surface)
        Draw.strokeRoundedRect(
            categoryCardRect.insetBy(dx: 0.5, dy: 0.5),
            radius: max(2, Typography.spacing(10) - 0.5),
            color: Palette.hairline,
            lineWidth: 1
        )

        if categoryStatRows.isEmpty {
            Draw.text(
                "本周还没有分类时长",
                at: NSPoint(x: categoryEmptyTextRect.minX, y: categoryEmptyTextRect.minY),
                font: Typography.sheetHint,
                color: Palette.inkTertiary
            )
            return
        }

        let nameStyle = NSMutableParagraphStyle()
        nameStyle.lineBreakMode = .byWordWrapping
        let metaStyle = NSMutableParagraphStyle()
        metaStyle.lineBreakMode = .byWordWrapping
        for row in categoryStatRows {
            let dotColor = NSColor(hex: row.colorHex) ?? Palette.inkSecondary
            dotColor.setFill()
            NSBezierPath(ovalIn: row.dotRect).fill()

            (row.name as NSString).draw(
                with: row.nameRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.rowMeta,
                    .foregroundColor: Palette.ink,
                    .paragraphStyle: nameStyle
                ]
            )
            if row.stacked {
                (row.meta as NSString).draw(
                    with: row.metaRect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [
                        .font: Typography.statisticSmall,
                        .foregroundColor: Palette.inkSecondary,
                        .paragraphStyle: metaStyle
                    ]
                )
            } else {
                let style = NSMutableParagraphStyle()
                style.alignment = .right
                style.lineBreakMode = .byWordWrapping
                (row.meta as NSString).draw(
                    with: row.metaRect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [
                        .font: Typography.statisticSmall,
                        .foregroundColor: Palette.inkSecondary,
                        .paragraphStyle: style
                    ]
                )
            }
        }
    }

    private func drawStatsCard() {
        guard !statCardRect.isEmpty else { return }
        Draw.fillRoundedRect(statCardRect, radius: Typography.spacing(12), color: Palette.surface)
        Draw.strokeRoundedRect(
            statCardRect.insetBy(dx: 0.5, dy: 0.5),
            radius: max(2, Typography.spacing(12) - 0.5),
            color: Palette.hairline,
            lineWidth: 1
        )
        let metaStyle = NSMutableParagraphStyle()
        metaStyle.lineSpacing = Typography.spacing(2)
        metaStyle.lineBreakMode = .byWordWrapping
        for row in statRows {
            Draw.text(
                row.title,
                at: NSPoint(x: row.titleRect.minX, y: row.titleRect.minY),
                font: Typography.statistic,
                color: Palette.ink
            )
            let countStyle = NSMutableParagraphStyle()
            countStyle.alignment = .right
            countStyle.lineBreakMode = .byWordWrapping
            (row.countText as NSString).draw(
                with: row.countRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.statisticSmall,
                    .foregroundColor: Palette.inkSecondary,
                    .paragraphStyle: countStyle
                ]
            )
            Draw.fillRoundedRect(row.trackRect, radius: row.trackRect.height / 2, color: Palette.track)
            if row.rate > 0 {
                let fillWidth = max(row.trackRect.height, row.trackRect.width * CGFloat(min(1, max(0, row.rate))))
                Draw.fillRoundedRect(
                    NSRect(x: row.trackRect.minX, y: row.trackRect.minY, width: fillWidth, height: row.trackRect.height),
                    radius: row.trackRect.height / 2,
                    color: Palette.accent
                )
            }
            (row.meta as NSString).draw(
                with: row.metaRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.statisticSmall,
                    .foregroundColor: Palette.inkSecondary,
                    .paragraphStyle: metaStyle
                ]
            )
        }
    }

    private func drawSelectedDay() {
        guard let header = weekHeaderRects.first else { return }
        let occurrences = store.occurrences(on: selectedDate)
        drawDayHeader(date: selectedDate, occurrences: occurrences, rect: header.rect, highlight: false, compact: false)
        if showsDayEmptyState {
            Draw.fillRoundedRect(emptyStateRect, radius: Typography.spacing(12), color: Palette.surface)
            Draw.strokeRoundedRect(
                emptyStateRect.insetBy(dx: 0.5, dy: 0.5),
                radius: max(2, Typography.spacing(12) - 0.5),
                color: Palette.hairline,
                lineWidth: 1
            )
            Draw.text(
                "这一天还没有计划",
                at: NSPoint(x: emptyTitleRect.minX, y: emptyTitleRect.minY),
                font: Typography.emptySmall,
                color: Palette.inkSecondary
            )
            let hintStyle = NSMutableParagraphStyle()
            hintStyle.alignment = .center
            hintStyle.lineBreakMode = .byWordWrapping
            ("点「添加」安排一项，或让周期任务自动排入。" as NSString).draw(
                with: emptyHintRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.sheetHint,
                    .foregroundColor: Palette.inkTertiary,
                    .paragraphStyle: hintStyle
                ]
            )
        }
    }

    private func drawWeekAgenda() {
        for entry in weekHeaderRects {
            let occurrences = store.occurrences(on: entry.date)
            let highlight = entry.date == selectedDate
            drawDayHeader(date: entry.date, occurrences: occurrences, rect: entry.rect, highlight: highlight, compact: true)
            if occurrences.isEmpty {
                let hintFont = Typography.sheetHint
                let hintSize = Draw.textSize("没有安排", font: hintFont)
                Draw.text(
                    "没有安排",
                    at: NSPoint(
                        x: entry.rect.minX + Typography.spacing(12),
                        y: entry.rect.maxY + (entry.rect.height - hintSize.height) / 2 - Typography.spacing(2)
                    ),
                    font: hintFont,
                    color: Palette.inkTertiary
                )
            }
        }
    }

    private func drawDayHeader(
        date: LocalDate,
        occurrences: [WeeklyTaskOccurrence],
        rect: NSRect,
        highlight: Bool,
        compact: Bool
    ) {
        if highlight {
            Draw.fillRoundedRect(rect, radius: Typography.spacing(9), color: Palette.selectedDay)
        }
        let weekday = date.weekday(calendar: calendar).chineseName
        let title = compact
            ? "\(weekday) \(date.month)/\(date.day)"
            : "\(weekday) · \(date.monthDayText)"
        let titleSize = Draw.textSize(title, font: Typography.dayHeader)
        let titleX = rect.minX + Typography.spacing(8)
        let titleY = (rect.midY - titleSize.height / 2).rounded()
        Draw.text(
            title,
            at: NSPoint(x: titleX, y: titleY),
            font: Typography.dayHeader,
            color: Palette.ink
        )

        let planned = occurrences.reduce(0) { $0 + $1.durationMinutes }
        let done = occurrences.filter(\.isDone).count
        let meta: String
        if occurrences.isEmpty {
            meta = "休息日"
        } else if compact {
            meta = "\(done)/\(occurrences.count) 项 · 计划 \(planned) 分钟"
        } else {
            meta = "\(occurrences.count) 项 · 计划 \(planned) 分钟"
        }
        let metaSize = Draw.textSize(meta, font: Typography.rowMeta)
        let short = occurrences.isEmpty ? "休息日" : "\(planned) 分"
        let shortSize = Draw.textSize(short, font: Typography.statisticSmall)
        let rightLimit = rect.maxX - Typography.spacing(8)

        let badgeText = "今天"
        let badgeFont = Typography.statisticSmall
        let badgeTextSize = Draw.textSize(badgeText, font: badgeFont)
        let badgeWidth = badgeTextSize.width + Typography.spacing(10)
        let badgeHeight = max(Typography.spacing(16), badgeTextSize.height + Typography.spacing(2))
        let badgeX = titleX + titleSize.width + Typography.spacing(6)

        var showBadge = date == today && badgeX + badgeWidth + Typography.spacing(8) <= rightLimit
        if showBadge {
            // Make sure the metadata still fits on the same line.
            let metaCandidate = metaSize.width <= rightLimit - (badgeX + badgeWidth + Typography.spacing(8))
                ? metaSize.width
                : (shortSize.width <= rightLimit - (badgeX + badgeWidth + Typography.spacing(8)) ? shortSize.width : nil)
            if metaCandidate == nil, metaSize.width > rightLimit - (titleX + titleSize.width + Typography.spacing(8)),
               shortSize.width > rightLimit - (titleX + titleSize.width + Typography.spacing(8)) {
                showBadge = false
            }
        }
        if date == today && showBadge {
            let badgeRect = NSRect(
                x: badgeX,
                y: (rect.midY - badgeHeight / 2).rounded(),
                width: badgeWidth,
                height: badgeHeight
            )
            Draw.fillRoundedRect(badgeRect, radius: badgeHeight / 2, color: Palette.accentSoft)
            Draw.text(
                badgeText,
                at: NSPoint(
                    x: badgeRect.minX + (badgeRect.width - badgeTextSize.width) / 2,
                    y: badgeRect.minY + (badgeRect.height - badgeTextSize.height) / 2
                ),
                font: badgeFont,
                color: Palette.accent
            )
        }

        let leftLimit = (date == today && showBadge) ? badgeX + badgeWidth + Typography.spacing(6) : titleX + titleSize.width + Typography.spacing(8)
        let available = rightLimit - leftLimit
        if metaSize.width <= available {
            Draw.text(
                meta,
                at: NSPoint(x: rightLimit - metaSize.width, y: (rect.midY - metaSize.height / 2).rounded()),
                font: Typography.rowMeta,
                color: Palette.inkSecondary
            )
        } else if shortSize.width <= rightLimit - (titleX + titleSize.width + Typography.spacing(8)) {
            Draw.text(
                short,
                at: NSPoint(x: rightLimit - shortSize.width, y: (rect.midY - shortSize.height / 2).rounded()),
                font: Typography.statisticSmall,
                color: Palette.inkSecondary
            )
        }
    }

    // MARK: Debug hooks

    var debugRows: [WeeklyTaskRowView] { rowViews }
    var debugStatCardRect: NSRect { statCardRect }
    var debugHeaderRects: [NSRect] { weekHeaderRects.map(\.rect) }
    var debugStatRows: [(title: String, meta: String)] { statRows.map { ($0.title, $0.meta) } }
    var debugCategoryStats: [(name: String, planned: Int, completedPlanned: Int, actual: Int, actualRecorded: Bool)] {
        categoryStatRows.map {
            ($0.name, $0.plannedMinutes, $0.completedPlannedMinutes, $0.actualMinutes, $0.actualRecordedCount > 0)
        }
    }
    var debugCategoryCardRect: NSRect { categoryCardRect }
    var debugCategoryRowRects: [NSRect] {
        categoryStatRows.flatMap { [$0.dotRect, $0.nameRect, $0.metaRect] }
    }
    var debugEmptyStateRect: NSRect { emptyStateRect }
    var debugShowsDayEmptyState: Bool { showsDayEmptyState }
}

// MARK: - Weekly plan page

/// Compact inline error strip for failed task actions or week generation.
final class WeeklyErrorBannerView: NSView {
    var message: String = "" {
        didSet {
            toolTip = message.isEmpty ? nil : message
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    static func preferredHeight(for message: String, width: CGFloat) -> CGFloat {
        let font = Typography.errorBanner
        let lineH = ceil(Typography.lineHeight(font))
        guard !message.isEmpty else { return max(Typography.spacing(20), lineH + Typography.spacing(8)) }
        let textWidth = max(40, width - Typography.spacing(16))
        let wrapped = Draw.wrappedTextSize(message, font: font, width: textWidth).height
        return max(Typography.spacing(20), wrapped + Typography.spacing(8))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !message.isEmpty else { return }
        let radius = min(Typography.spacing(6), bounds.height / 2)
        Palette.danger.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = Typography.spacing(1)
        let textRect = NSRect(
            x: Typography.spacing(8),
            y: (bounds.height - min(bounds.height, ceil(Typography.lineHeight(Typography.errorBanner)) + Typography.spacing(4))) / 2,
            width: max(0, bounds.width - Typography.spacing(16)),
            height: max(1, bounds.height - Typography.spacing(4))
        )
        (message as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: Typography.errorBanner,
                .foregroundColor: Palette.danger,
                .paragraphStyle: style
            ]
        )
    }
}

/// The whole weekly tab: week navigation, day strip and the scrolling document.
/// Editors and review sheets are opened on demand, keeping the resting view light.
final class WeeklyPlanView: NSView {
    private enum FeedbackSource {
        case operation
        case generation
    }

    enum Subpage: Equatable {
        case plan
        case review
        case templates
        case categories
    }

    private let store: WeeklyPlanStore
    private let calendar: Calendar
    let navBar = WeekNavBarView()
    let dayStrip = WeekDayStripView()
    private let scrollView = TodoScrollView()
    private let errorBanner = WeeklyErrorBannerView()
    private var errorSource: FeedbackSource?
    let documentView: WeeklyPlanDocumentView

    private let addButton = PillButton(title: "添加", prominent: true)
    private let weekViewButton = PillButton(title: "周视图")
    private let reviewButton = PillButton(title: "周复盘")
    private let templatesButton = PillButton(title: "周期")
    private let categoriesButton = PillButton(title: "分类")
    private var actionButtons: [PillButton] {
        [addButton, weekViewButton, reviewButton, templatesButton, categoriesButton]
    }

    private(set) var selectedWeekStart: LocalDate
    private(set) var selectedDate: LocalDate
    private(set) var isWeekExpanded = false
    /// True while the page is following the real "today". Picking another
    /// date/week or browsing history turns this off so a later midnight or
    /// wake notification preserves the user's chosen day.
    private(set) var isFollowingToday = true
    /// Currently displayed in-window subpage below the shared header/action
    /// bar. The plan document, weekly review, template manager and category
    /// manager are documents of the same outer scroll area; no secondary
    /// windows/panels are created for these pages.
    private(set) var activePage: Subpage = .plan
    private var reviewPage: WeeklyReviewView?
    private var templatesPage: TemplateManagerView?
    private var categoriesPage: CategoryManagerView?
    private var pageScrollOrigins: [Subpage: NSPoint] = [:]
    private var isReloading = false

    private var navHeight: CGFloat { WeekNavBarView.preferredHeight }
    private var stripHeight: CGFloat { WeekDayStripView.preferredHeight }
    private var sideInset: CGFloat { Typography.spacing(10) }

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, store: WeeklyPlanStore) {
        self.store = store
        self.calendar = store.calendar
        self.selectedWeekStart = store.currentWeekStart
        self.selectedDate = store.today
        self.documentView = WeeklyPlanDocumentView(store: store)
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        navBar.onPrev = { [weak self] in self?.stepWeek(-1) }
        navBar.onNext = { [weak self] in self?.stepWeek(1) }
        navBar.onToday = { [weak self] in self?.goToCurrentWeek() }
        addSubview(navBar)

        dayStrip.onSelect = { [weak self] date in self?.selectDate(date) }
        addSubview(dayStrip)

        addButton.target = self
        addButton.action = #selector(addPressed)
        addButton.toolTip = "为所选日期添加任务"
        addSubview(addButton)
        weekViewButton.target = self
        weekViewButton.action = #selector(weekViewPressed)
        addSubview(weekViewButton)
        reviewButton.target = self
        reviewButton.action = #selector(reviewPressed)
        reviewButton.toolTip = "记录本周复盘与下周目标"
        addSubview(reviewButton)
        templatesButton.target = self
        templatesButton.action = #selector(templatesPressed)
        templatesButton.toolTip = "管理周期任务模板"
        addSubview(templatesButton)
        categoriesButton.target = self
        categoriesButton.action = #selector(categoriesPressed)
        categoriesButton.toolTip = "管理任务分类与颜色"
        addSubview(categoriesButton)

        errorBanner.isHidden = true
        addSubview(errorBanner)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = documentView
        addSubview(scrollView)

        documentView.onToggleOccurrence = { [weak self] id in
            self?.toggleOccurrence(id: id)
        }
        documentView.onEditOccurrence = { [weak self] id in self?.openEditEditor(id: id) }
        documentView.onDeleteOccurrence = { [weak self] id in
            self?.deleteOccurrence(id: id)
        }
        documentView.onSelectDate = { [weak self] date in self?.selectDate(date) }
        documentView.onStartTimer = { [weak self] id in self?.startTimer(id: id) }
        documentView.onPauseTimer = { [weak self] id in self?.pauseTimer(id: id) }
        documentView.onResumeTimer = { [weak self] id in self?.resumeTimer(id: id) }
        documentView.onCompleteTimer = { [weak self] id in self?.completeTimer(id: id) }
        documentView.onCancelTimer = { [weak self] id in self?.confirmCancelTimer(id: id) }
        documentView.onShowRecord = { [weak self] id in self?.openExecutionRecord(id: id) }
    }

    private func toggleOccurrence(id: UUID) {
        if store.toggleOccurrence(id: id) {
            clearError()
        } else if let message = store.lastTimerError ?? store.lastSaveError {
            showError(message, source: .operation)
        }
        reload()
    }

    private func deleteOccurrence(id: UUID) {
        if store.deleteOccurrence(id: id) {
            clearError()
        } else if let message = store.lastTimerError ?? store.lastSaveError {
            showError(message, source: .operation)
        }
        reload()
    }

    private func startTimer(id: UUID) {
        finishTimerAction(store.startTimer(id: id))
    }

    private func pauseTimer(id: UUID) {
        finishTimerAction(store.pauseTimer(id: id))
    }

    private func resumeTimer(id: UUID) {
        finishTimerAction(store.resumeTimer(id: id))
    }

    private func completeTimer(id: UUID) {
        finishTimerAction(store.completeTimedTask(id: id))
    }

    private func finishTimerAction(_ succeeded: Bool) {
        if succeeded {
            if store.hasPendingTimerSave {
                let message = store.lastSaveError ?? "计时记录保存失败"
                showError("\(message)（已保留在本次运行中，可在底栏重试保存）", source: .operation)
            } else {
                clearError()
            }
        } else if let message = store.lastTimerError {
            showError(message, source: .operation)
        }
        reload()
    }

    private func confirmCancelTimer(id: UUID) {
        guard let occurrence = store.occurrence(id: id), occurrence.timer != nil else { return }
        guard WeeklyTimerDialogs.confirmCancelTimer(title: occurrence.title) else { return }
        finishTimerAction(store.cancelTimer(id: id))
    }

    private func openExecutionRecord(id: UUID) {
        guard let window,
              let occurrence = store.occurrence(id: id),
              occurrence.execution != nil else { return }
        TaskExecutionDetailSheet.present(
            occurrence: occurrence,
            calendar: calendar,
            parentWindow: window
        )
    }

    func showTimerExternalError(_ message: String) {
        showError(message, source: .operation)
    }

    func timerSaveRetried(success: Bool) {
        if success, !store.hasPendingTimerSave {
            if errorSource == .operation { clearError() }
        } else if let message = store.lastSaveError {
            showError(message, source: .operation)
        }
        reload()
    }

    private func showError(_ message: String, source: FeedbackSource) {
        errorSource = source
        errorBanner.message = message
        errorBanner.isHidden = false
        needsLayout = true
    }

    private func clearError() {
        guard !errorBanner.message.isEmpty || errorSource != nil else { return }
        errorSource = nil
        errorBanner.message = ""
        errorBanner.isHidden = true
        needsLayout = true
    }

    /// Generates the selected week if needed and surfaces any persistence
    /// failure in the inline error strip instead of only logging it.
    @discardableResult
    private func ensureWeek(_ start: LocalDate) -> Bool {
        if store.ensureWeek(startingAt: start) != nil {
            if errorSource == .generation {
                clearError()
            }
            return true
        }
        showError(
            store.lastSaveError ?? "无法生成周计划，请检查数据目录权限",
            source: .generation
        )
        return false
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        let navH = self.navHeight
        let stripH = self.stripHeight
        let side = sideInset
        navBar.frame = NSRect(x: 0, y: 0, width: width, height: navH)
        dayStrip.frame = NSRect(x: 0, y: navH, width: width, height: stripH)

        let actionTop = navH + stripH
        weekViewButton.titleText = isWeekExpanded ? "日视图" : "周视图"
        weekViewButton.toolTip = isWeekExpanded
            ? "回到所选日期的单日视图"
            : "展开周一至周日的完整周计划"
        updatePageButtonStates()

        // Flow action buttons into as many rows as needed so they never
        // overlap or leave the card at large font scales.
        let buttons = actionButtons
        let buttonGap = Typography.spacing(6)
        let rowGap = Typography.spacing(4)
        let buttonHeight = max(
            Typography.spacing(26),
            buttons.map { $0.intrinsicContentSize.height }.max() ?? 0
        )
        let maxX = width - side
        let buttonY = actionTop + Typography.spacing(4)
        var x = side
        var y = buttonY
        var rowCount = 0
        for button in buttons {
            let size = button.intrinsicContentSize
            let buttonWidth = min(max(40, size.width), max(40, maxX - side))
            if x > side + 0.5 && x + buttonWidth > maxX + 0.5 {
                x = side
                y += buttonHeight + rowGap
                rowCount += 1
            } else if rowCount == 0 {
                rowCount = 1
            }
            button.frame = NSRect(x: x, y: y, width: buttonWidth, height: buttonHeight)
            x += buttonWidth + buttonGap
        }
        let rows = max(1, rowCount)
        let actionBottom = buttonY + CGFloat(rows) * buttonHeight + CGFloat(rows - 1) * rowGap

        let hasError = !errorBanner.message.isEmpty
        if hasError {
            errorBanner.isHidden = false
            let desiredErrorHeight = WeeklyErrorBannerView.preferredHeight(
                for: errorBanner.message,
                width: max(0, width - side * 2)
            )
            // Keep at least a minimal scrolling area even when the card is at
            // its minimum height; long error text stays available via tooltip.
            let minimumScrollHeight: CGFloat = 60
            let singleLineHeight = WeeklyErrorBannerView.preferredHeight(for: "", width: width)
            let availableBannerHeight = height - actionBottom - Typography.spacing(6) - minimumScrollHeight
            let errorHeight = max(singleLineHeight, min(desiredErrorHeight, availableBannerHeight))
            errorBanner.frame = NSRect(
                x: side,
                y: actionBottom + Typography.spacing(2),
                width: max(0, width - side * 2),
                height: errorHeight
            )
        } else {
            errorBanner.isHidden = true
            errorBanner.frame = .zero
        }
        let scrollTop = actionBottom + (hasError ? errorBanner.frame.height + Typography.spacing(4) : 0)
        scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, height - scrollTop))
        layoutActiveDocument()
    }

    private func updatePageButtonStates() {
        weekViewButton.isActivePage = activePage == .plan
        reviewButton.isActivePage = activePage == .review
        templatesButton.isActivePage = activePage == .templates
        categoriesButton.isActivePage = activePage == .categories
    }

    /// Lays out whichever page is currently in the shared scroll area. The
    /// subpage views are full-height documents: content taller than the
    /// viewport scrolls with the card's same scroll view.
    private func layoutActiveDocument() {
        let contentSize = scrollView.contentSize
        let width = max(1, contentSize.width)
        let viewport = max(1, contentSize.height)
        switch activePage {
        case .plan:
            if scrollView.documentView !== documentView {
                scrollView.documentView = documentView
            }
            refreshDocument()
        case .review:
            let page = ensureReviewPage()
            if scrollView.documentView !== page {
                scrollView.documentView = page
            }
            let required = page.updateLayout(width: width)
            page.frame = NSRect(x: 0, y: 0, width: width, height: max(required, viewport))
        case .templates:
            let page = ensureTemplatesPage()
            if scrollView.documentView !== page {
                scrollView.documentView = page
            }
            let required = page.updateLayout(width: width)
            page.frame = NSRect(x: 0, y: 0, width: width, height: max(required, viewport))
        case .categories:
            let page = ensureCategoriesPage()
            if scrollView.documentView !== page {
                scrollView.documentView = page
            }
            let required = page.updateLayout(width: width)
            page.frame = NSRect(x: 0, y: 0, width: width, height: max(required, viewport))
        }
    }

    /// Re-reads the store and rebuilds the visible document. Safe to call even
    /// while the weekly tab is hidden; it only updates its own views.
    func reload() {
        guard !isReloading else {
            needsLayout = true
            return
        }
        isReloading = true
        defer { isReloading = false }
        syncState()
        calendarUpdates()
        switch activePage {
        case .review:
            if let reviewPage { reviewPage.storeDidChangeExternally() }
        case .templates:
            if let templatesPage { templatesPage.storeDidChangeExternally() }
        case .categories:
            if let categoriesPage { categoriesPage.storeDidChangeExternally() }
        case .plan:
            break
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    private func syncState() {
        // Keep the selected week materialized. Generation happens once; an
        // existing week is never regenerated or duplicated.
        ensureWeek(selectedWeekStart)
        let start = LocalDate.weekStart(for: selectedWeekStart, calendar: calendar)
        if start != selectedWeekStart { selectedWeekStart = start }
        if selectedDate < selectedWeekStart || selectedDate > selectedWeekStart.adding(days: 6, calendar: calendar) {
            selectedDate = selectedWeekStart
        }
    }

    private func calendarUpdates() {
        navBar.update(weekStart: selectedWeekStart, currentWeekStart: store.currentWeekStart)
        dayStrip.update(
            weekStart: selectedWeekStart,
            selectedDate: selectedDate,
            today: store.today,
            calendar: calendar
        )
    }

    private func refreshDocument() {
        let contentSize = scrollView.contentSize
        let width = max(1, contentSize.width)
        let viewport = max(1, contentSize.height)
        documentView.selectedDate = selectedDate
        documentView.weekStart = selectedWeekStart
        documentView.isWeekExpanded = isWeekExpanded
        documentView.today = store.today
        let height = documentView.reload(
            width: width,
            viewportHeight: viewport,
            now: Date()
        )
        documentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    func refreshTimerDisplay(at date: Date? = nil) {
        documentView.updateTimerDisplay(at: date)
    }

    // MARK: Navigation

    func selectDate(_ date: LocalDate) {
        clearError()
        let week = LocalDate.weekStart(for: date, calendar: calendar)
        if week != selectedWeekStart {
            ensureWeek(week)
            selectedWeekStart = week
        }
        selectedDate = date
        isFollowingToday = (selectedDate == store.today && selectedWeekStart == store.currentWeekStart)
        calendarUpdates()
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    func selectWeek(startingAt rawStart: LocalDate, selecting date: LocalDate? = nil) {
        clearError()
        let start = LocalDate.weekStart(for: rawStart, calendar: calendar)
        ensureWeek(start)
        let offset = weekdayOffset(of: selectedDate)
        selectedWeekStart = start
        selectedDate = date ?? start.adding(days: offset, calendar: calendar)
        isFollowingToday = (selectedDate == store.today && selectedWeekStart == store.currentWeekStart)
        reload()
    }

    func stepWeek(_ delta: Int) {
        clearError()
        let offset = weekdayOffset(of: selectedDate)
        let newStart = selectedWeekStart.adding(days: delta * 7, calendar: calendar)
        ensureWeek(newStart)
        selectedWeekStart = newStart
        selectedDate = newStart.adding(days: offset, calendar: calendar)
        isFollowingToday = (selectedDate == store.today && selectedWeekStart == store.currentWeekStart)
        reload()
    }

    func goToCurrentWeek() {
        clearError()
        let today = store.today
        let currentStart = LocalDate.weekStart(for: today, calendar: calendar)
        ensureWeek(currentStart)
        selectedWeekStart = currentStart
        selectedDate = today
        isFollowingToday = true
        reload()
    }

    /// Called after a system date change or wake notification. The current
    /// week is generated if needed; a view that was following today moves to
    /// the new today, while a history/browsing selection is preserved.
    func handleDayOrWakeChange(today override: LocalDate? = nil) {
        clearError()
        let today = override ?? store.today
        let currentStart = LocalDate.weekStart(for: today, calendar: calendar)
        ensureWeek(currentStart)
        if isFollowingToday {
            selectedWeekStart = currentStart
            selectedDate = today
        }
        reload()
    }

    private func weekdayOffset(of date: LocalDate) -> Int {
        for offset in 0..<7 where selectedWeekStart.adding(days: offset, calendar: calendar) == date {
            return offset
        }
        return 0
    }

    // MARK: Actions

    @objc private func addPressed() { openAddEditor() }
    @objc private func weekViewPressed() {
        if activePage == .plan {
            toggleWeekExpanded()
        } else {
            showPage(.plan)
        }
    }
    @objc private func reviewPressed() { showPage(.review) }
    @objc private func templatesPressed() { showPage(.templates) }
    @objc private func categoriesPressed() { showPage(.categories) }

    func toggleWeekExpanded() {
        guard activePage == .plan else { return }
        isWeekExpanded.toggle()
        scrollToTop()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func setWeekExpanded(_ expanded: Bool) {
        guard isWeekExpanded != expanded else { return }
        isWeekExpanded = expanded
        scrollToTop()
        if activePage == .plan {
            refreshDocument()
        }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: Editors

    private func openAddEditor() {
        guard let window else { return }
        TaskEditorSheet.presentAdd(
            store: store,
            date: selectedDate,
            contextWeekStart: selectedWeekStart,
            parentWindow: window
        )
        reload()
    }

    private func openEditEditor(id: UUID) {
        guard let window, let occurrence = store.occurrence(id: id) else { return }
        TaskEditorSheet.presentEdit(store: store, occurrence: occurrence, parentWindow: window)
        reload()
    }

    // MARK: Embedded subpages

    private func ensureReviewPage() -> WeeklyReviewView {
        if let reviewPage { return reviewPage }
        let page = WeeklyReviewView(store: store, weekStart: selectedWeekStart)
        page.onOpenPlan = { [weak self] weekStart in
            self?.handleReviewOpenPlan(weekStart)
        }
        page.onRequestLayout = { [weak self] in
            self?.requestActivePageLayout()
        }
        reviewPage = page
        return page
    }

    private func ensureTemplatesPage() -> TemplateManagerView {
        if let templatesPage { return templatesPage }
        let page = TemplateManagerView(store: store)
        page.onNew = { [weak self] in
            self?.presentNewTemplateEditor()
        }
        page.onEdit = { [weak self] id in
            self?.presentEditTemplateEditor(id: id)
        }
        page.onRequestLayout = { [weak self] in
            self?.requestActivePageLayout()
        }
        templatesPage = page
        return page
    }

    private func ensureCategoriesPage() -> CategoryManagerView {
        if let categoriesPage { return categoriesPage }
        let page = CategoryManagerView(store: store)
        page.onRequestLayout = { [weak self] in
            self?.requestActivePageLayout()
        }
        categoriesPage = page
        return page
    }

    private func requestActivePageLayout() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Switches the shared scroll area to a subpage (or back to the plan).
    /// The selected date/week stay intact; leaving the review page first runs
    /// the existing autosave/retry/discard confirmation so drafts are safe.
    func showPage(_ page: Subpage, preConfirmedReview: Bool = false) {
        guard page != activePage else { return }
        if activePage == .review && !preConfirmedReview {
            guard ensureReviewPage().confirmSaveBeforeLeaving() else { return }
        }
        if let window,
           let responder = window.firstResponder,
           responder is NSTextView || responder is NSTextField {
            window.makeFirstResponder(nil)
        }
        pageScrollOrigins[activePage] = scrollView.contentView.bounds.origin
        activePage = page
        switch page {
        case .review:
            ensureWeek(selectedWeekStart)
            ensureReviewPage().open(weekStart: selectedWeekStart)
        case .templates:
            _ = ensureTemplatesPage()
        case .categories:
            ensureCategoriesPage().prepareForDisplay()
        case .plan:
            break
        }
        updatePageButtonStates()
        needsLayout = true
        layoutSubtreeIfNeeded()
        restoreScrollOrigin(for: page)
        needsDisplay = true
    }

    private func restoreScrollOrigin(for page: Subpage) {
        guard let document = scrollView.documentView else { return }
        let viewport = scrollView.contentSize
        let maxY = max(0, document.frame.height - viewport.height)
        let saved = pageScrollOrigins[page] ?? .zero
        let target = NSPoint(x: 0, y: min(max(0, saved.y), maxY))
        scrollView.contentView.scroll(to: target)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func handleReviewOpenPlan(_ weekStart: LocalDate) {
        let target = LocalDate.weekStart(for: weekStart, calendar: calendar)
        clearError()
        ensureWeek(target)
        let offset = weekdayOffset(of: selectedDate)
        selectedWeekStart = target
        selectedDate = target.adding(days: offset, calendar: calendar)
        isFollowingToday = (selectedDate == store.today && selectedWeekStart == store.currentWeekStart)
        calendarUpdates()
        showPage(.plan, preConfirmedReview: true)
    }

    private func presentNewTemplateEditor() {
        guard let window else { return }
        TemplateEditorSheet.presentNew(
            store: store,
            contextWeekStart: selectedWeekStart,
            selectedDate: selectedDate,
            parentWindow: window
        )
        reload()
    }

    private func presentEditTemplateEditor(id: UUID) {
        guard let window, let template = store.templates.first(where: { $0.id == id }) else { return }
        TemplateEditorSheet.presentEdit(store: store, template: template, parentWindow: window)
        reload()
    }

    /// Called by RootView before switching to another top-level tab. A review
    /// with unsaved notes is auto-saved (with the existing retry/discard
    /// prompt on failure); returning to the weekly tab lands on the plan page
    /// with the selected date/week and scroll position preserved.
    @discardableResult
    func prepareToLeaveTab() -> Bool {
        if activePage == .review {
            guard ensureReviewPage().confirmSaveBeforeLeaving() else { return false }
        }
        if activePage != .plan {
            showPage(.plan, preConfirmedReview: true)
        }
        return true
    }

    // MARK: Debug hooks

    func debugSelectDate(_ date: LocalDate) { selectDate(date) }
    func debugStepWeek(_ delta: Int) { stepWeek(delta) }
    func debugGoToCurrentWeek() { goToCurrentWeek() }
    func debugSetSelected(date: LocalDate) {
        selectedDate = date
        selectedWeekStart = LocalDate.weekStart(for: date, calendar: calendar)
        isFollowingToday = (selectedDate == store.today && selectedWeekStart == store.currentWeekStart)
        reload()
    }
    func debugHandleDayOrWakeChange(today: LocalDate? = nil) {
        handleDayOrWakeChange(today: today)
    }
    func debugToggleOccurrence(id: UUID) { toggleOccurrence(id: id) }
    func debugDeleteOccurrence(id: UUID) { deleteOccurrence(id: id) }
    func debugStartTimer(id: UUID) { startTimer(id: id) }
    func debugPauseTimer(id: UUID) { pauseTimer(id: id) }
    func debugResumeTimer(id: UUID) { resumeTimer(id: id) }
    func debugCompleteTimer(id: UUID) { completeTimer(id: id) }
    func debugCancelTimer(id: UUID) { confirmCancelTimer(id: id) }
    func debugRefreshTimerDisplay(at date: Date) { refreshTimerDisplay(at: date) }
    var debugErrorMessage: String? {
        errorBanner.message.isEmpty ? nil : errorBanner.message
    }
    var debugErrorBanner: WeeklyErrorBannerView { errorBanner }
    var debugIsFollowingToday: Bool { isFollowingToday }
    var debugSelectedDate: LocalDate { selectedDate }
    var debugSelectedWeekStart: LocalDate { selectedWeekStart }
    var debugScrollView: NSScrollView { scrollView }
    var debugAddButton: NSButton { addButton }
    var debugWeekViewButton: PillButton { weekViewButton }
    var debugReviewButton: PillButton { reviewButton }
    var debugTemplatesButton: PillButton { templatesButton }
    var debugCategoriesButton: PillButton { categoriesButton }
    var debugActionButtons: [NSButton] { actionButtons }
    var debugActivePage: Subpage { activePage }
    var debugReviewPage: WeeklyReviewView? { reviewPage }
    var debugTemplatesPage: TemplateManagerView? { templatesPage }
    var debugCategoriesPage: CategoryManagerView? { categoriesPage }
    var debugActiveDocument: NSView? { scrollView.documentView }
    var debugPlanDocumentView: WeeklyPlanDocumentView { documentView }
    var debugPageScrollY: CGFloat { scrollView.contentView.bounds.origin.y }
    func debugShowPage(_ page: Subpage) { showPage(page) }
    func debugPrepareToLeaveTab() -> Bool { prepareToLeaveTab() }
}
