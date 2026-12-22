import AppKit
import DeskTodoCore

// MARK: - Shared timer presentation

enum WeeklyTimerPresentation {
    static func statusText(_ status: WeeklyTaskTimerStatus) -> String {
        switch status.state {
        case .paused:
            if status.isOvertime {
                return "已暂停 · 已超时 \(WeeklyTimerFormat.clock(seconds: status.overtimeSeconds))"
            }
            return "已暂停 · 剩余 \(WeeklyTimerFormat.clock(seconds: status.remainingSeconds))"
        case .running:
            if status.isOvertime {
                return "已超时 \(WeeklyTimerFormat.clock(seconds: status.overtimeSeconds))"
            }
            return "剩余 \(WeeklyTimerFormat.clock(seconds: status.remainingSeconds))"
        }
    }

    static func metaText(
        for occurrence: WeeklyTaskOccurrence,
        categoryName: String,
        now: Date,
        calendar: Calendar,
        timerStatus: WeeklyTaskTimerStatus? = nil
    ) -> String {
        let time = PlanTime.rangeOrLabel(
            startMinute: occurrence.startMinute,
            timeLabel: occurrence.timeLabel,
            durationMinutes: occurrence.durationMinutes
        )
        var parts = [categoryName, time, "\(occurrence.durationMinutes) 分钟"]
        if let timer = occurrence.timer {
            // Live UI passes the store-computed monotonic status; the wall
            // fallback is only for static height/debug previews.
            parts.append(statusText(timerStatus ?? timer.status(at: now)))
        }
        if let execution = occurrence.execution {
            let range = WeeklyTimerFormat.actualRange(
                startedAt: execution.actualStartedAt,
                completedAt: execution.actualCompletedAt,
                calendar: calendar
            )
            parts.append("实际 \(range)")
            parts.append("有效 \(execution.effectiveMinutes) 分钟")
            parts.append(WeeklyTimerFormat.timingText(execution))
        } else if occurrence.timer == nil, let actual = occurrence.actualMinutes {
            parts.append("实际 \(actual) 分钟")
        }
        return parts.joined(separator: " · ")
    }

    static func detailDifferenceText(_ execution: WeeklyTaskExecution) -> String {
        switch execution.timing {
        case .early:
            return "比预计提前 \(abs(execution.differenceMinutes)) 分钟"
        case .onTime:
            return "与预计一致（0 分钟）"
        case .overtime:
            return "超出预计 \(execution.differenceMinutes) 分钟"
        }
    }

    static func detailStatusText(_ execution: WeeklyTaskExecution) -> String {
        switch execution.timing {
        case .early: return "提前完成"
        case .onTime: return "准时完成"
        case .overtime: return "超时完成"
        }
    }

    /// Summary header for the execution history sheet. Migrated records must
    /// distinguish the raw history still visible here from the amount that is
    /// actually counted by statistics.
    static func executionHistorySummary(for occurrence: WeeklyTaskOccurrence) -> String? {
        let executions = occurrence.executions
        guard !executions.isEmpty else { return nil }
        let rawSeconds = executions.reduce(0) { $0 + max(0, $1.effectiveSeconds) }
        let rawMinutes = WeeklyTimerFormat.roundedMinutes(rawSeconds)
        if let migration = occurrence.actualMinutesMigration {
            let included = min(max(0, migration.includedExecutionCount), executions.count)
            let newCount = executions.count - included
            var parts: [String] = [
                "共 \(executions.count) 条计时记录，原始有效合计 \(rawMinutes) 分钟。"
            ]
            let originalText = migration.originalActualMinutes.map { "\($0) 分钟" }
                ?? "未记录（已保留清空状态）"
            parts.append(
                "迁移保留 \(included) 条历史记录（不计入统计），原始实际值 \(originalText)。"
            )
            var additions: [String] = []
            if newCount > 0 {
                additions.append("新增 \(newCount) 条计时")
            }
            if let manual = occurrence.manualActualMinutes {
                additions.append("新增手动记录 \(manual) 分钟")
            }
            if additions.isEmpty {
                parts.append("迁移后无新增记录，")
            } else {
                parts.append("迁移后" + additions.joined(separator: "、") + "，")
            }
            if let actual = occurrence.actualMinutes {
                parts.append("当前实际纳入统计 \(actual) 分钟。")
            } else {
                parts.append("当前实际纳入统计：未记录。")
            }
            return parts.joined()
        }
        guard executions.count > 1 else { return nil }
        return "共 \(executions.count) 条计时记录 · 原始有效合计 \(rawMinutes) 分钟（已纳入实际学习时长）"
    }
}

// MARK: - Confirmation dialogs

enum WeeklyTimerDialogs {
    /// Tests can replace the modal confirmation with a deterministic answer.
    static var cancelConfirmationOverride: ((String) -> Bool)?

    /// Returns true only when the user explicitly confirms discarding the
    /// current timer session. Existing execution records are never touched.
    static func confirmCancelTimer(title: String) -> Bool {
        if let override = cancelConfirmationOverride {
            return override(title)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "取消计时？"
        alert.informativeText = "将放弃任务「\(title)」本次未完成的计时，不会生成执行记录；已有的实际时长和已完成执行记录会保留。"
        alert.addButton(withTitle: "继续计时")
        alert.addButton(withTitle: "取消计时")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

// MARK: - Global timer status bar (footer slot)

/// Compact card-wide timer bar shown only while a task is running or paused
/// (or while a timer save is pending retry). It lives in the footer area so
/// showing it never changes the scroll area or desktop-card geometry.
final class GlobalTimerBarView: NSView {
    var onTogglePause: (() -> Void)?
    var onComplete: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?

    private let toggleButton = PillButton(title: "暂停")
    private let completeButton = PillButton(title: "完成", prominent: true)
    private let cancelButton = PillButton(title: "取消")
    private let retryButton = PillButton(title: "重试", prominent: true)

    private var occurrence: WeeklyTaskOccurrence?
    private var status: WeeklyTaskTimerStatus?
    private var saveErrorMessage: String?
    private var errorOnlyMessage: String?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// Height needed for two lines of scaled text plus button chrome.
    static var preferredHeight: CGFloat {
        let lineHeights = Typography.lineHeight(Typography.timerTitle)
            + Typography.lineHeight(Typography.timerStatus)
            + Typography.spacing(7)
        let buttonHeight = PillButton.height(for: "完成")
        return max(Typography.spacing(34), lineHeights, buttonHeight + Typography.spacing(8))
    }

    private var buttonHeight: CGFloat {
        max(
            PillButton.height(for: "暂停"),
            PillButton.height(for: "完成"),
            PillButton.height(for: "取消"),
            PillButton.height(for: "重试")
        )
    }

    private func visibleButtons() -> [NSButton] {
        if !occurrence.isNil {
            return [cancelButton, retryButton, completeButton, toggleButton].filter { !$0.isHidden }
        }
        return retryButton.isHidden ? [] : [retryButton]
    }

    private func buttonsTotalWidth() -> CGFloat {
        let buttons = visibleButtons()
        guard !buttons.isEmpty else { return 0 }
        let widths = buttons.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) }
        return widths + Typography.spacing(4) * CGFloat(buttons.count - 1) + Typography.spacing(8)
    }

    private func textAreaWidth(forWidth width: CGFloat) -> CGFloat {
        let right = max(Typography.spacing(40), width - Typography.spacing(8) - buttonsTotalWidth() - Typography.spacing(6))
        return max(60, right - Typography.spacing(10) - Typography.spacing(4))
    }

    /// Height needed so the title and status wrap instead of being truncated
    /// at large font scales or narrow card widths.
    func requiredHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = textAreaWidth(forWidth: width)
        let titleH = Draw.wrappedTextSize(titleText, font: Typography.timerTitle, width: textWidth).height
        let statusH = Draw.wrappedTextSize(statusText, font: Typography.timerStatus, width: textWidth).height
        let contentH = titleH + Typography.spacing(2) + statusH
        let buttonsH = buttonHeight + Typography.spacing(8)
        return max(Typography.spacing(34), contentH + Typography.spacing(8), buttonsH)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toggleButton.target = self
        toggleButton.action = #selector(togglePressed)
        addSubview(toggleButton)
        completeButton.target = self
        completeButton.action = #selector(completePressed)
        completeButton.toolTip = "完成任务并保存实际执行记录"
        addSubview(completeButton)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.toolTip = "取消本次计时（会先确认）"
        addSubview(cancelButton)
        retryButton.target = self
        retryButton.action = #selector(retryPressed)
        retryButton.toolTip = "重新保存尚未写入磁盘的计时记录"
        addSubview(retryButton)
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var hasSaveError: Bool { saveErrorMessage != nil }

    var showingTimer: Bool { occurrence != nil }

    var titleText: String {
        if let occurrence { return occurrence.title }
        if errorOnlyMessage != nil { return "计时记录保存失败" }
        return ""
    }

    var statusText: String {
        if occurrence != nil, let status {
            let text = WeeklyTimerPresentation.statusText(status)
            return hasSaveError ? "\(text) · 未保存" : text
        }
        if let errorOnlyMessage { return errorOnlyMessage }
        return ""
    }

    func showTimer(
        occurrence: WeeklyTaskOccurrence,
        status: WeeklyTaskTimerStatus,
        saveError: String?
    ) {
        self.occurrence = occurrence
        self.status = status
        self.saveErrorMessage = saveError
        self.errorOnlyMessage = nil
        toggleButton.isHidden = false
        completeButton.isHidden = false
        toggleButton.titleText = status.state == .paused ? "继续" : "暂停"
        toggleButton.toolTip = status.state == .paused ? "继续计时" : "暂停计时"
        toggleButton.setAccessibilityLabel(status.state == .paused ? "继续计时" : "暂停计时")
        cancelButton.isHidden = hasSaveError
        retryButton.isHidden = !hasSaveError
        toolTip = saveError
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    func showSaveError(_ message: String) {
        occurrence = nil
        status = nil
        saveErrorMessage = message
        errorOnlyMessage = message
        toggleButton.isHidden = true
        completeButton.isHidden = true
        cancelButton.isHidden = true
        retryButton.isHidden = false
        toolTip = message
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    func hide() {
        occurrence = nil
        status = nil
        saveErrorMessage = nil
        errorOnlyMessage = nil
        toolTip = nil
        isHidden = true
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let height = min(buttonHeight, max(10, bounds.height - Typography.spacing(4)))
        let y = ((bounds.height - height) / 2).rounded()
        let gap = Typography.spacing(4)
        let edge = Typography.spacing(8)
        var right = bounds.width - edge

        func place(_ button: NSButton) {
            let width = ceil(button.intrinsicContentSize.width)
            button.frame = NSRect(
                x: max(Typography.spacing(4), right - width),
                y: y,
                width: width,
                height: height
            )
            right = button.frame.minX - gap
        }

        if !occurrence.isNil {
            if !cancelButton.isHidden { place(cancelButton) }
            if !retryButton.isHidden { place(retryButton) }
            if !completeButton.isHidden { place(completeButton) }
            if !toggleButton.isHidden { place(toggleButton) }
        } else if !retryButton.isHidden {
            place(retryButton)
        }
    }

    private var textRight: CGFloat {
        let gap = Typography.spacing(6)
        var right = bounds.width - Typography.spacing(8)
        if !occurrence.isNil {
            if !cancelButton.isHidden { right = cancelButton.frame.minX - gap }
            if !retryButton.isHidden { right = retryButton.frame.minX - gap }
            if !completeButton.isHidden { right = completeButton.frame.minX - gap }
            if !toggleButton.isHidden { right = toggleButton.frame.minX - gap }
        } else if !retryButton.isHidden {
            right = retryButton.frame.minX - gap
        }
        return right
    }

    private func drawLine(_ text: String, rect: NSRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = Typography.spacing(1)
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: style
            ]
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        Draw.fillRoundedRect(card, radius: Typography.spacing(9), color: Palette.surface)
        let border = hasSaveError
            ? Palette.danger.withAlphaComponent(0.55)
            : Palette.accent.withAlphaComponent(0.28)
        Draw.strokeRoundedRect(card, radius: Typography.spacing(8.5), color: border, lineWidth: 1)

        let right = max(40, textRight)
        let left = Typography.spacing(10)
        let width = max(0, right - left - Typography.spacing(4))
        let titleFont = Typography.timerTitle
        let statusFont = Typography.timerStatus
        let lineGap = Typography.spacing(2)
        let titleHeight = Draw.wrappedTextSize(titleText, font: titleFont, width: max(20, width)).height
        let statusHeight = Draw.wrappedTextSize(statusText, font: statusFont, width: max(20, width)).height
        let contentHeight = titleHeight + lineGap + statusHeight
        let top = max(Typography.spacing(3), ((bounds.height - contentHeight) / 2).rounded())
        let statusColor: NSColor
        if status?.isOvertime == true || hasSaveError {
            statusColor = Palette.danger
        } else if status?.state == .paused {
            statusColor = Palette.inkSecondary
        } else {
            statusColor = Palette.accent
        }
        drawLine(
            titleText,
            rect: NSRect(x: left, y: top, width: width, height: titleHeight + 1),
            font: titleFont,
            color: hasSaveError ? Palette.danger : Palette.ink
        )
        drawLine(
            statusText,
            rect: NSRect(x: left, y: top + titleHeight + lineGap, width: width, height: statusHeight + 1),
            font: statusFont,
            color: statusColor
        )
    }

    @objc private func togglePressed() { onTogglePause?() }
    @objc private func completePressed() { onComplete?() }
    @objc private func cancelPressed() { onCancel?() }
    @objc private func retryPressed() { onRetry?() }

    // MARK: Debug hooks

    var debugToggleButton: NSButton { toggleButton }
    var debugCompleteButton: NSButton { completeButton }
    var debugCancelButton: NSButton { cancelButton }
    var debugRetryButton: NSButton { retryButton }
}

private extension Optional {
    var isNil: Bool { self == nil }
}

// MARK: - Execution record detail sheet

/// Shows every immutable timer execution saved for an occurrence, newest
/// first. Older single-record files are already migrated into `executions`,
/// so both formats render the same history here. Width, row heights and
/// panel height are all measured from the live font scale; long values wrap
/// and the record list scrolls when space is tight.
final class TaskExecutionDetailSheet: NSObject {
    private struct DetailRowLayout {
        let name: String
        let value: String
        let labelRect: NSRect
        let valueRect: NSRect
    }

    private struct RecordLayout {
        let heading: String
        let headingRect: NSRect
        let rows: [DetailRowLayout]
    }

    private let occurrence: WeeklyTaskOccurrence
    private let executions: [WeeklyTaskExecution]
    private let calendar: Calendar
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 440, height: 390))
    private let form = SheetFormView()
    private let scrollView = NSScrollView()
    private let scrollDocument = SheetFormView()

    private let headingLabel = SheetStyle.heading("执行记录")
    private let titleLabel = SheetStyle.wrappingLabel("", color: Palette.ink)
    private let summaryLabel = SheetStyle.wrappingLabel("", color: Palette.inkSecondary)
    private let closeButton = PillButton(title: "关闭", prominent: true)

    private var padding: CGFloat { PlanSheet.horizontalPadding }

    private init(
        occurrence: WeeklyTaskOccurrence,
        executions: [WeeklyTaskExecution],
        calendar: Calendar
    ) {
        self.occurrence = occurrence
        self.executions = executions
        self.calendar = calendar
        super.init()
    }

    static func present(
        occurrence: WeeklyTaskOccurrence,
        calendar: Calendar,
        parentWindow: NSWindow?
    ) {
        let records = occurrence.executions
        guard !records.isEmpty else { return }
        let sheet = TaskExecutionDetailSheet(
            occurrence: occurrence,
            executions: records,
            calendar: calendar
        )
        sheet.prepareUI()
        PlanSheet.present(sheet.panel, parentWindow: parentWindow, focus: nil)
    }

    static func debugMakePanel(
        occurrence: WeeklyTaskOccurrence,
        calendar: Calendar
    ) -> PlanSheetWindow? {
        let records = occurrence.executions
        guard !records.isEmpty else { return nil }
        let sheet = TaskExecutionDetailSheet(
            occurrence: occurrence,
            executions: records,
            calendar: calendar
        )
        sheet.prepareUI()
        return sheet.panel
    }

    private func prepareUI() {
        let width = PlanSheet.preferredWidth(440)
        let innerWidth = width - padding * 2

        let headingFont = Typography.sheetTitle
        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(headingFont)) + 2)
        headingLabel.font = headingFont
        headingLabel.frame = NSRect(x: padding, y: Typography.spacing(20), width: innerWidth, height: headingHeight)
        form.addSubview(headingLabel)

        let titleFont = Typography.detailTitle
        titleLabel.stringValue = occurrence.title
        titleLabel.font = titleFont
        let titleH = SheetStyle.wrappedHeight(occurrence.title, font: titleFont, width: innerWidth)
        var y = headingLabel.frame.maxY + Typography.spacing(4)
        titleLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: titleH + 2)
        form.addSubview(titleLabel)
        y += titleH + 2 + Typography.spacing(8)

        if let summary = WeeklyTimerPresentation.executionHistorySummary(for: occurrence) {
            let summaryFont = Typography.detailSummary
            summaryLabel.font = summaryFont
            summaryLabel.stringValue = summary
            let summaryH = SheetStyle.wrappedHeight(summary, font: summaryFont, width: innerWidth)
            summaryLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: summaryH + 2)
            form.addSubview(summaryLabel)
            y += summaryH + 2 + Typography.spacing(8)
        }
        let scrollTop = y

        // Close button metrics (reserved below the scroll area).
        let closeSize = closeButton.intrinsicContentSize
        let closeWidth = max(closeSize.width, Typography.spacing(68))
        let closeHeight = max(closeSize.height, Typography.spacing(30))
        let bottomReserve = closeHeight + Typography.spacing(34)

        let documentWidth = max(120, width - Typography.spacing(8))
        let contentInnerWidth = max(80, documentWidth - padding * 2)
        let ordered = Array(executions.reversed())

        let headingFontRecord = Typography.detailHeading
        let labelFont = Typography.sheetLabel
        let valueFont = Typography.detailRow
        let labelLineHeight = ceil(Typography.lineHeight(labelFont))
        let valueLineHeight = ceil(Typography.lineHeight(valueFont))

        let sampleLabels = [
            "计划开始时间", "预计时长", "实际开始时间", "实际完成时间",
            "累计暂停", "实际有效执行", "时长差值", "完成情况"
        ]
        let labelWidth = ceil(sampleLabels.map { Draw.textSize($0, font: labelFont).width }.max() ?? 70)
            + Typography.spacing(10)
        let valueWidth = max(60, contentInnerWidth - labelWidth)

        var recordLayouts: [RecordLayout] = []
        var contentY: CGFloat = Typography.spacing(2)
        for (offset, execution) in ordered.enumerated() {
            let ordinal = executions.count - offset
            let headingText = executions.count == 1
                ? "本次执行 · \(WeeklyTimerPresentation.detailStatusText(execution))"
                : "第 \(ordinal) 次计时 · \(WeeklyTimerPresentation.detailStatusText(execution))"
            let headingH = max(
                ceil(Typography.lineHeight(headingFontRecord)) + 2,
                SheetStyle.wrappedHeight(headingText, font: headingFontRecord, width: contentInnerWidth)
            )
            let headingRect = NSRect(x: padding, y: contentY, width: contentInnerWidth, height: headingH + 2)
            contentY += headingH + Typography.spacing(6)

            let plannedStart = PlanTime.display(
                startMinute: execution.plannedStartMinute,
                timeLabel: nil
            )
            let rows: [(String, String)] = [
                ("计划开始时间", plannedStart),
                ("预计时长", WeeklyTimerFormat.durationText(minutes: execution.plannedDurationMinutes)),
                ("实际开始时间", WeeklyTimerFormat.fullTimestamp(execution.actualStartedAt, calendar: calendar)),
                ("实际完成时间", WeeklyTimerFormat.fullTimestamp(execution.actualCompletedAt, calendar: calendar)),
                ("累计暂停", WeeklyTimerFormat.durationText(seconds: execution.pausedSeconds)),
                ("实际有效执行", "\(WeeklyTimerFormat.durationText(seconds: execution.effectiveSeconds))（\(execution.effectiveMinutes) 分钟）"),
                ("时长差值", WeeklyTimerPresentation.detailDifferenceText(execution)),
                ("完成情况", WeeklyTimerPresentation.detailStatusText(execution))
            ]
            var rowLayouts: [DetailRowLayout] = []
            for (name, value) in rows {
                let valueH = max(
                    valueLineHeight,
                    SheetStyle.wrappedHeight(value, font: valueFont, width: valueWidth)
                )
                let rowH = max(labelLineHeight, valueH) + Typography.spacing(10)
                let labelRect = NSRect(
                    x: padding,
                    y: contentY + Typography.spacing(2),
                    width: max(40, labelWidth - Typography.spacing(6)),
                    height: labelLineHeight + 2
                )
                let valueRect = NSRect(
                    x: padding + labelWidth,
                    y: contentY + Typography.spacing(1),
                    width: valueWidth,
                    height: valueH + 2
                )
                rowLayouts.append(DetailRowLayout(name: name, value: value, labelRect: labelRect, valueRect: valueRect))
                contentY += rowH
            }
            recordLayouts.append(RecordLayout(heading: headingText, headingRect: headingRect, rows: rowLayouts))
            contentY += Typography.spacing(14)
        }
        let contentHeight = max(contentY, 1)

        let maxAllowedHeight = max(330, (NSScreen.main?.visibleFrame.height ?? 900) - Typography.spacing(32))
        let desiredHeight = scrollTop + contentHeight + bottomReserve
        let panelHeight = min(maxAllowedHeight, max(Typography.spacing(330), desiredHeight))
        let scrollHeight = max(80, panelHeight - scrollTop - bottomReserve)

        scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: scrollHeight)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = contentHeight > scrollHeight + 0.5
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .automatic

        scrollDocument.frame = NSRect(x: 0, y: 0, width: documentWidth, height: contentHeight)
        scrollView.documentView = scrollDocument
        form.addSubview(scrollView)

        let recordHeadingFont = Typography.detailHeading
        for layout in recordLayouts {
            let recordHeading = SheetStyle.label(
                layout.heading,
                font: recordHeadingFont,
                color: Palette.accent
            )
            recordHeading.lineBreakMode = .byWordWrapping
            recordHeading.maximumNumberOfLines = 0
            recordHeading.frame = layout.headingRect
            scrollDocument.addSubview(recordHeading)

            for row in layout.rows {
                let nameLabel = SheetStyle.label(row.name, font: labelFont, color: Palette.inkSecondary)
                nameLabel.frame = row.labelRect
                scrollDocument.addSubview(nameLabel)

                let valueLabel = SheetStyle.wrappingLabel(row.value, font: valueFont, color: Palette.ink)
                valueLabel.lineBreakMode = .byWordWrapping
                valueLabel.maximumNumberOfLines = 0
                valueLabel.frame = row.valueRect
                scrollDocument.addSubview(valueLabel)
            }
        }

        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.frame = NSRect(
            x: padding + innerWidth - closeWidth,
            y: panelHeight - Typography.spacing(16) - closeHeight,
            width: closeWidth,
            height: closeHeight
        )
        form.addSubview(closeButton)

        let size = NSSize(width: width, height: panelHeight)
        panel.contentView = form
        panel.setContentSize(size)
        form.frame = NSRect(origin: .zero, size: size)
        panel.onCancel = { [weak self] in
            guard let self else { return }
            PlanSheet.finish(self.panel, code: .cancel)
        }
    }

    @objc private func closePressed() {
        PlanSheet.finish(panel)
    }
}
