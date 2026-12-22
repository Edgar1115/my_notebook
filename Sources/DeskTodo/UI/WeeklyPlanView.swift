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
        prevButton.frame = NSRect(x: 6, y: ((height - 26) / 2).rounded(), width: 26, height: 26)
        nextButton.frame = NSRect(x: 32, y: ((height - 26) / 2).rounded(), width: 26, height: 26)
        let todaySize = todayButton.intrinsicContentSize
        todayButton.frame = NSRect(
            x: bounds.width - 8 - todaySize.width,
            y: ((height - 26) / 2).rounded(),
            width: todaySize.width,
            height: 26
        )
    }

    @objc private func prevPressed() { onPrev?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func todayPressed() { onToday?() }

    override func draw(_ dirtyRect: NSRect) {
        let todaySize = todayButton.intrinsicContentSize
        let rangeX: CGFloat = 64
        let rangeRight = bounds.width - 8 - todaySize.width - 6
        let available = max(20, rangeRight - rangeX)
        let text = WeekFormat.compactRange(weekStart: weekStart)
        var font = Typography.weekRange
        var size = Draw.textSize(text, font: font)
        if size.width > available {
            font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            size = Draw.textSize(text, font: font)
        }
        let y = ((bounds.height - size.height) / 2).rounded()
        if size.width <= available {
            Draw.text(
                text,
                at: NSPoint(x: (rangeX + (available - size.width) / 2).rounded(), y: y),
                font: font,
                color: Palette.ink
            )
        } else {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            (text as NSString).draw(
                in: NSRect(x: rangeX, y: y, width: available, height: size.height + 2),
                withAttributes: [
                    .font: font,
                    .foregroundColor: Palette.ink,
                    .paragraphStyle: style
                ]
            )
        }
        if !isCurrentWeek {
            let dot = NSRect(x: rangeX - 4, y: bounds.midY - 2.5, width: 5, height: 5)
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
        let inset: CGFloat = 8
        let gap: CGFloat = 2
        let available = max(0, bounds.width - inset * 2 - gap * 6)
        let cellWidth = available / 7
        cellRects = (0..<7).map { index in
            NSRect(
                x: inset + CGFloat(index) * (cellWidth + gap),
                y: 2,
                width: cellWidth,
                height: max(0, bounds.height - 4)
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard dates.count == 7, cellRects.count == 7 else { return }
        for (index, date) in dates.enumerated() {
            let rect = cellRects[index]
            let isSelected = date == selectedDate
            let isToday = date == today
            if isSelected {
                Draw.fillRoundedRect(rect, radius: 10, color: Palette.accent)
            } else if isToday {
                Draw.fillRoundedRect(rect, radius: 10, color: Palette.accentSoft)
                Draw.strokeRoundedRect(
                    rect.insetBy(dx: 0.5, dy: 0.5),
                    radius: 9.5,
                    color: Palette.accent.withAlphaComponent(0.45),
                    lineWidth: 1
                )
            }

            let weekdayText = date.weekday(calendar: calendar).shortName
            let numberText = "\(date.day)"
            let weekdaySize = Draw.textSize(weekdayText, font: Typography.dayStripWeekday)
            let numberSize = Draw.textSize(numberText, font: Typography.dayStripNumber)
            let total = weekdaySize.height + 1 + numberSize.height
            let top = (rect.minY + max(3, ((rect.height - total) / 2).rounded()))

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
                top: top + weekdaySize.height + 1,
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
    static let textLeading: CGFloat = 44
    private static let contentInset: CGFloat = 8
    private static let iconSide: CGFloat = 24
    private static let actionGap: CGFloat = 4
    private static let actionHeight: CGFloat = 24
    private static let topPadding: CGFloat = 8
    private static let bottomPadding: CGFloat = 8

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
        ceil(Draw.textSize(title, font: Typography.pill).width + (prominent ? 24 : 20))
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
        max(50, width - textLeading - 10)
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
            lineSpacing: 1.5
        )
        guard occurrence.timer != nil else { return current }
        let worst = wrappedTextHeight(
            worstCaseMetaText(for: occurrence, categoryName: categoryName, now: now, calendar: calendar),
            font: Typography.rowMeta,
            width: width,
            lineSpacing: 1.5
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
        return max(50, topPadding + ceil(textHeight) + 2 + ceil(metaHeight) + bottomPadding)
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
            height: textHeight + 1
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
            y: Self.topPadding + ceil(textHeight) + 2,
            width: Self.metaWidth(forRowWidth: rowWidth),
            height: metaH + 1
        )

        let firstLineHeight = ceil(max(Typography.row.ascender - Typography.row.descender + Typography.row.leading, 0))
        let centerY = Self.topPadding + min(ceil(textHeight), firstLineHeight) / 2
        checkButton.frame = NSRect(x: 7, y: (centerY - 14).rounded(), width: 28, height: 28)

        let actionY = (Self.topPadding - 2).rounded()
        var right = rowWidth - Self.contentInset
        func place(_ view: NSView, width: CGFloat) {
            view.frame = NSRect(x: right - width, y: actionY, width: width, height: Self.actionHeight)
            right = view.frame.minX - Self.actionGap
        }
        if let timer = occurrence.timer {
            place(completeButton, width: Self.pillWidth("完成", prominent: true))
            let toggleTitle = timer.state == .paused ? "继续" : "暂停"
            place(timerToggleButton, width: Self.pillWidth(toggleTitle))
        } else {
            place(deleteButton, width: Self.iconSide)
            place(editButton, width: Self.iconSide)
            if !recordButton.isHidden { place(recordButton, width: Self.iconSide) }
            if !startButton.isHidden { place(startButton, width: Self.pillWidth("开始")) }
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

        let dotSide: CGFloat = 6
        let dotCenterY = metaRect.minY + 8
        let dotColor = (NSColor(hex: category.colorHex) ?? Palette.inkSecondary)
            .withAlphaComponent(occurrence.isDone ? 0.45 : 0.95)
        dotColor.setFill()
        NSBezierPath(
            ovalIn: NSRect(x: metaRect.minX, y: dotCenterY - dotSide / 2, width: dotSide, height: dotSide)
        ).fill()

        let style = NSMutableParagraphStyle()
        style.lineSpacing = 1.5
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
        let textRect = NSRect(
            x: metaRect.minX + 10,
            y: metaRect.minY - 1,
            width: metaRect.width - 10,
            height: metaRect.height + 1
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
        let y: CGFloat
        let title: String
        let countText: String
        let meta: String
        let metaHeight: CGFloat
        let rate: Double
    }

    private struct CategoryStatRow {
        let name: String
        let colorHex: String
        let plannedMinutes: Int
        let completedPlannedMinutes: Int
        let actualMinutes: Int
        let actualRecordedCount: Int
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
    private var weekHeaderRects: [(date: LocalDate, rect: NSRect)] = []
    private var emptyStateRect: NSRect = .zero
    private var showsDayEmptyState = false
    private let sideInset: CGFloat = 10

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

        let contentWidth = max(1, width)
        let usableWidth = max(80, contentWidth - sideInset * 2)

        // Statistics card
        let dayStats = store.dayStats(on: selectedDate)
        let weekStats = store.weekStats(weekStarting: weekStart)
        categoryStatRows = weekStats.categoryDurations.compactMap { entry in
            guard entry.hasAnyValue else { return nil }
            let category = store.category(id: entry.categoryId)
            return CategoryStatRow(
                name: category?.name ?? "未分类",
                colorHex: category?.colorHex ?? "#6B7280",
                plannedMinutes: entry.plannedMinutes,
                completedPlannedMinutes: entry.completedPlannedMinutes,
                actualMinutes: entry.actualMinutes,
                actualRecordedCount: entry.actualRecordedCount
            )
        }
        let innerWidth = max(60, usableWidth - 24)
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
        let dayMetaHeight = Self.metaHeight(dayMeta, width: innerWidth)
        let weekMetaHeight = Self.metaHeight(weekMeta, width: innerWidth)
        let dayBlockHeight = 28 + dayMetaHeight
        let weekBlockHeight = 28 + weekMetaHeight
        let cardHeight = 8 + dayBlockHeight + 6 + weekBlockHeight + 8
        statCardRect = NSRect(x: sideInset, y: 8, width: usableWidth, height: cardHeight)
        statRows = [
            StatRowLayout(
                y: 8 + 8,
                title: "当日完成率 \(Self.percent(dayStats.completionRate))",
                countText: "\(dayStats.completedCount) / \(dayStats.totalCount) 项",
                meta: dayMeta,
                metaHeight: dayMetaHeight,
                rate: dayStats.completionRate
            ),
            StatRowLayout(
                y: 8 + 8 + dayBlockHeight + 6,
                title: "本周完成率 \(Self.percent(weekStats.completionRate))",
                countText: "\(weekStats.completedCount) / \(weekStats.totalCount) 项",
                meta: weekMeta,
                metaHeight: weekMetaHeight,
                rate: weekStats.completionRate
            )
        ]

        var y = statCardRect.maxY + 8

        // Content: single selected day, or the full vertical week agenda
        if isWeekExpanded {
            for offset in 0..<7 {
                let date = weekStart.adding(days: offset, calendar: calendar)
                let occurrences = store.occurrences(on: date)
                let headerHeight: CGFloat = 32
                let headerRect = NSRect(x: sideInset, y: y, width: usableWidth, height: headerHeight)
                weekHeaderRects.append((date, headerRect))
                y += headerHeight
                if occurrences.isEmpty {
                    y += 22
                } else {
                    for occurrence in occurrences {
                        y = appendRow(for: occurrence, x: sideInset, y: y, rowWidth: usableWidth)
                    }
                }
                y += 6
            }
        } else {
            let occurrences = store.occurrences(on: selectedDate)
            let headerHeight: CGFloat = 34
            let headerRect = NSRect(x: sideInset, y: y, width: usableWidth, height: headerHeight)
            weekHeaderRects.append((selectedDate, headerRect))
            y += headerHeight
            if occurrences.isEmpty {
                showsDayEmptyState = true
                emptyStateRect = NSRect(x: sideInset, y: y, width: usableWidth, height: 78)
                y += 78 + 8
            } else {
                for occurrence in occurrences {
                    y = appendRow(for: occurrence, x: sideInset, y: y, rowWidth: usableWidth)
                }
                y += 6
            }
        }

        // Weekly duration breakdown by category.
        y += 8
        categorySectionTop = y
        let categoryCardHeight = CGFloat(max(1, categoryStatRows.count)) * 22 + 8
        categoryCardRect = NSRect(
            x: sideInset,
            y: y + 20,
            width: usableWidth,
            height: categoryCardHeight
        )
        y += 20 + categoryCardHeight + 8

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
        return y + height + 2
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

    private static func metaHeight(_ text: String, width: CGFloat) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.lineBreakMode = .byWordWrapping
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Typography.statisticSmall, .paragraphStyle: style]
        )
        return ceil(rect.height)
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
        Draw.text(
            header,
            at: NSPoint(x: sideInset + 8, y: categorySectionTop + 2),
            font: Typography.sectionLabel,
            color: Palette.inkSecondary
        )
        let hint = "单位：分钟"
        let hintSize = Draw.textSize(hint, font: Typography.sheetHint)
        Draw.text(
            hint,
            at: NSPoint(
                x: bounds.width - sideInset - 8 - hintSize.width,
                y: categorySectionTop + 3
            ),
            font: Typography.sheetHint,
            color: Palette.inkTertiary
        )

        Draw.fillRoundedRect(categoryCardRect, radius: 10, color: Palette.surface)
        Draw.strokeRoundedRect(
            categoryCardRect.insetBy(dx: 0.5, dy: 0.5),
            radius: 9.5,
            color: Palette.hairline,
            lineWidth: 1
        )

        if categoryStatRows.isEmpty {
            let text = "本周还没有分类时长"
            let size = Draw.textSize(text, font: Typography.sheetHint)
            Draw.text(
                text,
                at: NSPoint(
                    x: (categoryCardRect.midX - size.width / 2).rounded(),
                    y: (categoryCardRect.midY - size.height / 2).rounded()
                ),
                font: Typography.sheetHint,
                color: Palette.inkTertiary
            )
            return
        }

        for (index, row) in categoryStatRows.enumerated() {
            let rowY = categoryCardRect.minY + 4 + CGFloat(index) * 22
            let dotColor = NSColor(hex: row.colorHex) ?? Palette.inkSecondary
            dotColor.setFill()
            NSBezierPath(
                ovalIn: NSRect(x: categoryCardRect.minX + 11, y: rowY + 8, width: 6, height: 6)
            ).fill()

            let nameSize = Draw.textSize(row.name, font: Typography.rowMeta)
            let nameRect = NSRect(
                x: categoryCardRect.minX + 22,
                y: rowY + (22 - nameSize.height) / 2,
                width: max(40, categoryCardRect.width - 34 - 160),
                height: nameSize.height + 1
            )
            let nameStyle = NSMutableParagraphStyle()
            nameStyle.lineBreakMode = .byTruncatingTail
            (row.name as NSString).draw(
                in: nameRect,
                withAttributes: [
                    .font: Typography.rowMeta,
                    .foregroundColor: Palette.ink,
                    .paragraphStyle: nameStyle
                ]
            )

            let actualText = row.actualRecordedCount == 0 ? "—" : "\(row.actualMinutes)"
            let meta = "计划 \(row.plannedMinutes) · 已勾选 \(row.completedPlannedMinutes) · 实际 \(actualText)"
            let metaSize = Draw.textSize(meta, font: Typography.statisticSmall)
            Draw.text(
                meta,
                at: NSPoint(
                    x: categoryCardRect.maxX - 10 - metaSize.width,
                    y: rowY + (22 - metaSize.height) / 2
                ),
                font: Typography.statisticSmall,
                color: Palette.inkSecondary
            )
        }
    }

    private func drawStatsCard() {
        guard !statCardRect.isEmpty else { return }
        Draw.fillRoundedRect(statCardRect, radius: 12, color: Palette.surface)
        Draw.strokeRoundedRect(
            statCardRect.insetBy(dx: 0.5, dy: 0.5),
            radius: 11.5,
            color: Palette.hairline,
            lineWidth: 1
        )
        let innerX = statCardRect.minX + 12
        let innerWidth = statCardRect.width - 24
        for row in statRows {
            let titleSize = Draw.textSize(row.title, font: Typography.statistic)
            Draw.text(
                row.title,
                at: NSPoint(x: innerX, y: row.y),
                font: Typography.statistic,
                color: Palette.ink
            )
            let countSize = Draw.textSize(row.countText, font: Typography.statisticSmall)
            Draw.text(
                row.countText,
                at: NSPoint(
                    x: innerX + innerWidth - countSize.width,
                    y: row.y + (titleSize.height - countSize.height) / 2 + 1
                ),
                font: Typography.statisticSmall,
                color: Palette.inkSecondary
            )

            let trackRect = NSRect(x: innerX, y: row.y + 20, width: innerWidth, height: 4)
            Draw.fillRoundedRect(trackRect, radius: 2, color: Palette.track)
            if row.rate > 0 {
                let fillWidth = max(4, innerWidth * CGFloat(min(1, max(0, row.rate))))
                Draw.fillRoundedRect(
                    NSRect(x: innerX, y: trackRect.minY, width: fillWidth, height: 4),
                    radius: 2,
                    color: Palette.accent
                )
            }

            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            style.lineBreakMode = .byWordWrapping
            let metaRect = NSRect(x: innerX, y: row.y + 27, width: innerWidth, height: row.metaHeight + 2)
            (row.meta as NSString).draw(
                with: metaRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [
                    .font: Typography.statisticSmall,
                    .foregroundColor: Palette.inkSecondary,
                    .paragraphStyle: style
                ]
            )
        }
    }

    private func drawSelectedDay() {
        guard let header = weekHeaderRects.first else { return }
        let occurrences = store.occurrences(on: selectedDate)
        drawDayHeader(date: selectedDate, occurrences: occurrences, rect: header.rect, highlight: false, compact: false)
        if showsDayEmptyState {
            Draw.fillRoundedRect(emptyStateRect, radius: 12, color: Palette.surface)
            Draw.strokeRoundedRect(
                emptyStateRect.insetBy(dx: 0.5, dy: 0.5),
                radius: 11.5,
                color: Palette.hairline,
                lineWidth: 1
            )
            Draw.centeredText(
                "这一天还没有计划",
                centerX: emptyStateRect.midX,
                top: emptyStateRect.minY + 17,
                font: Typography.emptySmall,
                color: Palette.inkSecondary
            )
            Draw.centeredText(
                "点「添加」安排一项，或让周期任务自动排入。",
                centerX: emptyStateRect.midX,
                top: emptyStateRect.minY + 38,
                font: Typography.sheetHint,
                color: Palette.inkTertiary
            )
        }
    }

    private func drawWeekAgenda() {
        for entry in weekHeaderRects {
            let occurrences = store.occurrences(on: entry.date)
            let highlight = entry.date == selectedDate
            drawDayHeader(date: entry.date, occurrences: occurrences, rect: entry.rect, highlight: highlight, compact: true)
            if occurrences.isEmpty {
                Draw.text(
                    "没有安排",
                    at: NSPoint(x: entry.rect.minX + 12, y: entry.rect.maxY + 3),
                    font: Typography.sheetHint,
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
            Draw.fillRoundedRect(rect, radius: 9, color: Palette.selectedDay)
        }
        let weekday = date.weekday(calendar: calendar).chineseName
        let title = compact
            ? "\(weekday) \(date.month)/\(date.day)"
            : "\(weekday) · \(date.monthDayText)"
        let titleSize = Draw.textSize(title, font: Typography.dayHeader)
        let titleY = (rect.midY - titleSize.height / 2).rounded()
        Draw.text(
            title,
            at: NSPoint(x: rect.minX + 8, y: titleY),
            font: Typography.dayHeader,
            color: Palette.ink
        )

        let rightLimit = rect.maxX - 8
        if date == today {
            let badge = "今天"
            let badgeSize = Draw.textSize(badge, font: Typography.statisticSmall)
            let badgeRect = NSRect(
                x: rect.minX + 8 + titleSize.width + 6,
                y: (rect.midY - 8).rounded(),
                width: badgeSize.width + 10,
                height: 16
            )
            if badgeRect.maxX < rect.maxX - 90 {
                Draw.fillRoundedRect(badgeRect, radius: 8, color: Palette.accentSoft)
                Draw.text(
                    badge,
                    at: NSPoint(x: badgeRect.minX + 5, y: badgeRect.minY + 1),
                    font: Typography.statisticSmall,
                    color: Palette.accent
                )
            }
        }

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
        let available = rightLimit - (rect.minX + 8)
        if metaSize.width <= available {
            Draw.text(
                meta,
                at: NSPoint(x: rightLimit - metaSize.width, y: (rect.midY - metaSize.height / 2).rounded()),
                font: Typography.rowMeta,
                color: Palette.inkSecondary
            )
        } else {
            // Very narrow card: keep the planned-minutes summary on the right.
            let short = occurrences.isEmpty ? "休息日" : "\(planned) 分"
            let shortSize = Draw.textSize(short, font: Typography.statisticSmall)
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
        categoryStatRows.map { ($0.name, $0.plannedMinutes, $0.completedPlannedMinutes, $0.actualMinutes, $0.actualRecordedCount > 0) }
    }
    var debugCategoryCardRect: NSRect { categoryCardRect }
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

    override func draw(_ dirtyRect: NSRect) {
        guard !message.isEmpty else { return }
        Palette.danger.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let textRect = NSRect(
            x: 8,
            y: (bounds.height - 14) / 2,
            width: max(0, bounds.width - 16),
            height: 14
        )
        (message as NSString).draw(
            in: textRect,
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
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

    private let navHeight: CGFloat = 30
    private let stripHeight: CGFloat = 42
    private let actionRowHeight: CGFloat = 34
    private let sideInset: CGFloat = 10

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
        navBar.frame = NSRect(x: 0, y: 0, width: width, height: navHeight)
        dayStrip.frame = NSRect(x: 0, y: navHeight, width: width, height: stripHeight)

        let actionTop = navHeight + stripHeight
        weekViewButton.titleText = isWeekExpanded ? "日视图" : "周视图"
        weekViewButton.toolTip = isWeekExpanded
            ? "回到所选日期的单日视图"
            : "展开周一至周日的完整周计划"
        var x = sideInset
        let maxX = width - sideInset
        let buttonY = actionTop + 4
        for button in actionButtons {
            let size = button.intrinsicContentSize
            let buttonWidth = min(size.width, max(40, maxX - sideInset))
            if x > sideInset && x + buttonWidth > maxX + 0.5 {
                button.frame = NSRect(x: max(sideInset, maxX - buttonWidth), y: buttonY, width: buttonWidth, height: 26)
                continue
            }
            button.frame = NSRect(x: x, y: buttonY, width: buttonWidth, height: 26)
            x += buttonWidth + 6
        }

        let actionBottom = actionTop + actionRowHeight
        let hasError = !errorBanner.message.isEmpty
        if hasError {
            errorBanner.isHidden = false
            errorBanner.frame = NSRect(
                x: sideInset,
                y: actionBottom + 2,
                width: max(0, width - sideInset * 2),
                height: 20
            )
        } else {
            errorBanner.isHidden = true
            errorBanner.frame = .zero
        }
        let scrollTop = actionBottom + (hasError ? 24 : 0)
        scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, height - scrollTop))
        refreshDocument()
    }

    /// Re-reads the store and rebuilds the visible document. Safe to call even
    /// while the weekly tab is hidden; it only updates its own views.
    func reload() {
        syncState()
        calendarUpdates()
        needsLayout = true
        layoutSubtreeIfNeeded()
        refreshDocument()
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
        refreshDocument()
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
    @objc private func weekViewPressed() { toggleWeekExpanded() }
    @objc private func reviewPressed() { openReview() }
    @objc private func templatesPressed() { openTemplates() }
    @objc private func categoriesPressed() { openCategories() }

    func toggleWeekExpanded() {
        isWeekExpanded.toggle()
        scrollToTop()
        needsLayout = true
        layoutSubtreeIfNeeded()
        refreshDocument()
    }

    func setWeekExpanded(_ expanded: Bool) {
        guard isWeekExpanded != expanded else { return }
        isWeekExpanded = expanded
        scrollToTop()
        refreshDocument()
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

    private func openReview() {
        guard let window else { return }
        let jumpWeek = WeeklyReviewSheet.present(
            store: store,
            weekStart: selectedWeekStart,
            parentWindow: window
        )
        if let jumpWeek, jumpWeek != selectedWeekStart {
            selectWeek(startingAt: jumpWeek, selecting: nil)
        } else {
            reload()
        }
    }

    private func openTemplates() {
        guard let window else { return }
        while true {
            switch TemplateManagerSheet.present(store: store, parentWindow: window) {
            case .done:
                reload()
                return
            case .newTemplate:
                TemplateEditorSheet.presentNew(
                    store: store,
                    contextWeekStart: selectedWeekStart,
                    selectedDate: selectedDate,
                    parentWindow: window
                )
            case .editTemplate(let id):
                if let template = store.templates.first(where: { $0.id == id }) {
                    TemplateEditorSheet.presentEdit(store: store, template: template, parentWindow: window)
                }
            }
        }
    }

    private func openCategories() {
        guard let window else { return }
        CategoryManagerSheet.present(store: store, parentWindow: window)
        reload()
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
    var debugReviewButton: NSButton { reviewButton }
    var debugTemplatesButton: NSButton { templatesButton }
    var debugCategoriesButton: NSButton { categoriesButton }
    var debugActionButtons: [NSButton] { actionButtons }
}
