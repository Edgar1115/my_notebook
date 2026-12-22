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
        calendar: Calendar
    ) -> String {
        let time = PlanTime.rangeOrLabel(
            startMinute: occurrence.startMinute,
            timeLabel: occurrence.timeLabel,
            durationMinutes: occurrence.durationMinutes
        )
        var parts = [categoryName, time, "\(occurrence.durationMinutes) 分钟"]
        if let timer = occurrence.timer {
            parts.append(statusText(timer.status(at: now)))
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
        let buttonHeight: CGFloat = 24
        let y = ((bounds.height - buttonHeight) / 2).rounded()
        let gap: CGFloat = 4
        var right = bounds.width - 8

        func place(_ button: NSButton) {
            let width = ceil(button.intrinsicContentSize.width)
            button.frame = NSRect(x: max(4, right - width), y: y, width: width, height: buttonHeight)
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
        var right = bounds.width - 8
        if !occurrence.isNil {
            if !cancelButton.isHidden { right = cancelButton.frame.minX - 6 }
            if !retryButton.isHidden { right = retryButton.frame.minX - 6 }
            if !completeButton.isHidden { right = completeButton.frame.minX - 6 }
            if !toggleButton.isHidden { right = toggleButton.frame.minX - 6 }
        } else if !retryButton.isHidden {
            right = retryButton.frame.minX - 6
        }
        return right
    }

    private func drawLine(_ text: String, rect: NSRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(
            in: rect,
            withAttributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: style
            ]
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        Draw.fillRoundedRect(card, radius: 9, color: Palette.surface)
        let border = hasSaveError
            ? Palette.danger.withAlphaComponent(0.55)
            : Palette.accent.withAlphaComponent(0.28)
        Draw.strokeRoundedRect(card, radius: 8.5, color: border, lineWidth: 1)

        let right = max(40, textRight)
        let width = max(0, right - 10)
        let titleFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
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
            rect: NSRect(x: 10, y: 3, width: width, height: 15),
            font: titleFont,
            color: hasSaveError ? Palette.danger : Palette.ink
        )
        drawLine(
            statusText,
            rect: NSRect(x: 10, y: 18, width: width, height: 14),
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

final class TaskExecutionDetailSheet: NSObject {
    private let occurrence: WeeklyTaskOccurrence
    private let execution: WeeklyTaskExecution
    private let calendar: Calendar
    private let width: CGFloat = 430
    private let panel = PlanSheetWindow(contentSize: NSSize(width: 430, height: 390))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("执行记录")
    private let titleLabel = SheetStyle.wrappingLabel("", color: Palette.ink)
    private var rowLabels: [(name: NSTextField, value: NSTextField)] = []
    private let closeButton = PillButton(title: "关闭", prominent: true)
    private let padding = PlanSheet.horizontalPadding

    private init(occurrence: WeeklyTaskOccurrence, execution: WeeklyTaskExecution, calendar: Calendar) {
        self.occurrence = occurrence
        self.execution = execution
        self.calendar = calendar
        super.init()
    }

    static func present(
        occurrence: WeeklyTaskOccurrence,
        calendar: Calendar,
        parentWindow: NSWindow?
    ) {
        guard let execution = occurrence.execution else { return }
        let sheet = TaskExecutionDetailSheet(
            occurrence: occurrence,
            execution: execution,
            calendar: calendar
        )
        sheet.prepareUI()
        PlanSheet.present(sheet.panel, parentWindow: parentWindow, focus: nil)
    }

    static func debugMakePanel(
        occurrence: WeeklyTaskOccurrence,
        calendar: Calendar
    ) -> PlanSheetWindow? {
        guard let execution = occurrence.execution else { return nil }
        let sheet = TaskExecutionDetailSheet(
            occurrence: occurrence,
            execution: execution,
            calendar: calendar
        )
        sheet.prepareUI()
        return sheet.panel
    }

    private func prepareUI() {
        let innerWidth = width - padding * 2
        headingLabel.frame = NSRect(x: padding, y: 20, width: innerWidth, height: 22)
        form.addSubview(headingLabel)

        titleLabel.stringValue = occurrence.title
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let titleH = SheetStyle.wrappedHeight(occurrence.title, font: NSFont.systemFont(ofSize: 12.5, weight: .medium), width: innerWidth)
        titleLabel.frame = NSRect(x: padding, y: 47, width: innerWidth, height: titleH + 2)
        form.addSubview(titleLabel)

        let plannedStart = PlanTime.display(
            startMinute: execution.plannedStartMinute,
            timeLabel: nil
        )
        let rows: [(String, String)] = [
            ("计划开始时间", plannedStart),
            ("预计时长", WeeklyTimerFormat.durationText(minutes: execution.plannedDurationMinutes)),
            ("实际开始时间", WeeklyTimerFormat.fullTimestamp(execution.actualStartedAt, calendar: calendar)),
            ("实际完成时间", WeeklyTimerFormat.fullTimestamp(execution.actualCompletedAt, calendar: calendar)),
            ("累计暂停时长", WeeklyTimerFormat.durationText(seconds: execution.pausedSeconds)),
            ("实际有效执行", "\(WeeklyTimerFormat.durationText(seconds: execution.effectiveSeconds))（\(execution.effectiveMinutes) 分钟）"),
            ("时长差值", WeeklyTimerPresentation.detailDifferenceText(execution)),
            ("完成情况", WeeklyTimerPresentation.detailStatusText(execution))
        ]

        var y = 50 + titleH + 14
        let rowHeight: CGFloat = 30
        for (name, value) in rows {
            let nameLabel = SheetStyle.label(name, color: Palette.inkSecondary)
            nameLabel.frame = NSRect(x: padding, y: y + 5, width: 104, height: 16)
            form.addSubview(nameLabel)
            let valueLabel = SheetStyle.label(value, font: NSFont.systemFont(ofSize: 12.5, weight: .medium), color: Palette.ink)
            valueLabel.lineBreakMode = .byTruncatingTail
            valueLabel.frame = NSRect(x: padding + 112, y: y + 5, width: innerWidth - 112, height: 16)
            form.addSubview(valueLabel)
            rowLabels.append((nameLabel, valueLabel))
            y += rowHeight
        }

        let buttonsY = y + 8
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.frame = NSRect(x: padding + innerWidth - 68, y: buttonsY, width: 68, height: 30)
        form.addSubview(closeButton)

        let height = buttonsY + 30 + 20
        let size = NSSize(width: width, height: height)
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
