import AppKit
import DeskTodoCore

// MARK: - Shared sheet window

final class PlanSheetWindow: NSPanel {
    var onCancel: (() -> Void)?

    init(contentSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .floating
        // Sheets always use the fixed light paper palette, so native controls
        // (popups, segmented controls, checkboxes) must not switch to dark mode.
        appearance = NSAppearance(named: .aqua)
        backgroundColor = Palette.paper
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        hasShadow = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

final class SheetFormView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.paper.setFill()
        bounds.fill()
    }
}

enum PlanSheet {
    static let width: CGFloat = 410
    static let horizontalPadding: CGFloat = 22

    static func present(_ panel: NSPanel, parentWindow: NSWindow?, focus: NSView?) {
        let size = panel.frame.size
        if let parentWindow, parentWindow.isVisible {
            let parentFrame = parentWindow.frame
            let screen = parentWindow.screen ?? NSScreen.main
            var origin = NSPoint(
                x: parentFrame.midX - size.width / 2,
                y: parentFrame.midY - size.height / 2
            )
            if let visible = screen?.visibleFrame {
                let minX = visible.minX + 8
                let minY = visible.minY + 8
                let maxX = max(minX, visible.maxX - size.width - 8)
                let maxY = max(minY, visible.maxY - size.height - 8)
                origin.x = min(max(origin.x, minX), maxX)
                origin.y = min(max(origin.y, minY), maxY)
            }
            panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        } else if let visible = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(
                NSPoint(
                    x: (visible.midX - size.width / 2).rounded(),
                    y: (visible.midY - size.height / 2).rounded()
                )
            )
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        if let focus {
            panel.makeFirstResponder(focus)
        }
        _ = NSApp.runModal(for: panel)
        panel.orderOut(nil)
    }

    static func finish(_ panel: NSPanel, code: NSApplication.ModalResponse = .OK) {
        NSApp.stopModal(withCode: code)
        panel.orderOut(nil)
    }

    static func resizeKeepingTop(_ panel: NSPanel, contentSize: NSSize) {
        let top = panel.frame.maxY
        let originX = panel.frame.minX
        panel.setContentSize(contentSize)
        panel.setFrameOrigin(NSPoint(x: originX, y: top - panel.frame.height))
    }
}

enum SheetStyle {
    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.sheetTitle
        label.textColor = Palette.ink
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func label(_ text: String, font: NSFont = Typography.sheetLabel, color: NSColor = Palette.inkSecondary) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func wrappingLabel(_ text: String, font: NSFont = Typography.sheetHint, color: NSColor = Palette.inkSecondary) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        return label
    }

    static let defaultStartMinute = 9 * 60

    static func configureTimePicker(_ picker: NSDatePicker, calendar: Calendar) {
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerMode = .single
        picker.datePickerElements = [.hourMinute]
        picker.locale = Locale(identifier: "en_GB")
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        picker.font = NSFont.systemFont(ofSize: 13)
        picker.appearance = NSAppearance(named: .aqua)
        picker.toolTip = "点击时、分或用上下箭头选择开始时间（24 小时制）"
        picker.dateValue = timeDate(minute: defaultStartMinute, calendar: calendar)
    }

    static func timeDate(minute: Int, calendar: Calendar) -> Date {
        let clamped = min(max(minute, 0), 23 * 60 + 59)
        var components = DateComponents()
        components.year = 2001
        components.month = 1
        components.day = 1
        components.hour = clamped / 60
        components.minute = clamped % 60
        components.second = 0
        return calendar.date(from: components) ?? Date(timeIntervalSinceReferenceDate: 0)
    }

    static func minute(fromTime date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    static func textField(initial: String = "", placeholder: String) -> InputTextField {
        let field = InputTextField(frame: .zero)
        field.stringValue = initial
        field.placeholderString = placeholder
        field.font = NSFont.systemFont(ofSize: 13)
        field.textColor = Palette.ink
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        if let cell = field.cell as? NSTextFieldCell {
            cell.isScrollable = true
            cell.wraps = false
            cell.usesSingleLineMode = true
        }
        return field
    }

    static func wrappedHeight(
        _ text: String,
        font: NSFont = Typography.sheetHint,
        width: CGFloat,
        lineSpacing: CGFloat = 2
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

    static func weekdayToggle(title: String, tooltip: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        return button
    }

    static func columnLabel(_ text: String, x: CGFloat, rowY: CGFloat) -> NSTextField {
        let label = label(text)
        label.frame = NSRect(x: x, y: rowY + 7, width: 58, height: 16)
        return label
    }
}

// MARK: - Task editor (add / edit occurrence)

final class TaskEditorSheet: NSObject {
    enum Mode {
        case add(date: LocalDate, contextWeekStart: LocalDate)
        case edit(occurrence: WeeklyTaskOccurrence)
    }

    private let store: WeeklyPlanStore
    private let mode: Mode
    private let calendar: Calendar
    private let panel = PlanSheetWindow(contentSize: NSSize(width: PlanSheet.width, height: 420))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("")
    private let contextLabel = SheetStyle.label("", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let titleRowLabel = SheetStyle.label("标题")
    private let titleField = SheetStyle.textField(placeholder: "例如：晨间阅读")
    private let categoryRowLabel = SheetStyle.label("分类")
    private let categoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let typeRowLabel = SheetStyle.label("类型")
    private let kindControl = NSSegmentedControl(
        labels: ["单次", "每周重复"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let scopeRowLabel = SheetStyle.label("范围")
    private let scopeControl = NSSegmentedControl(
        labels: ["仅修改本次", "修改周期模板"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let typeNote = SheetStyle.wrappingLabel("")
    private let weekdayLabel = SheetStyle.label("重复星期")
    private var weekdayButtons: [NSButton] = []
    private let weekdayNote = SheetStyle.wrappingLabel("之后每周自动生成；本周从所选日期起排入。")
    private let startRowLabel = SheetStyle.label("开始时间")
    private let fixedCheckbox = NSButton(checkboxWithTitle: "固定时间", target: nil, action: nil)
    private let timePicker = NSDatePicker(frame: .zero)
    private let timeLabelField = SheetStyle.textField(placeholder: "如 睡前")
    private let durationRowLabel = SheetStyle.label("预计时长")
    private let durationField = SheetStyle.textField(placeholder: "30")
    private let durationSuffix = SheetStyle.label("分钟（1–1440）", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let actualRowLabel = SheetStyle.label("实际时长")
    private let actualField = SheetStyle.textField(placeholder: "留空")
    private let actualSuffix = SheetStyle.label("分钟（可选）", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let actualNote = SheetStyle.wrappingLabel("计划时长与实际学习时长分开记录；此处为手动记录，计时完成的有效时长会另行累计，互不覆盖。")
    private let errorLabel = SheetStyle.label("", font: Typography.sheetHint, color: Palette.danger)
    private let cancelButton = PillButton(title: "取消")
    private let saveButton = PillButton(title: "保存", prominent: true)

    private var layoutHeight: CGFloat = 420
    private let padding = PlanSheet.horizontalPadding

    private var occurrenceTemplateExists: Bool {
        guard case .edit(let occurrence) = mode, let templateId = occurrence.templateId else {
            return false
        }
        return store.templates.contains(where: { $0.id == templateId })
    }

    private var isAddingRecurring: Bool {
        if case .add = mode {
            return kindControl.selectedSegment == 1
        }
        return false
    }

    private init(store: WeeklyPlanStore, mode: Mode) {
        self.store = store
        self.mode = mode
        self.calendar = store.calendar
        super.init()
    }

    // MARK: Presentation

    static func presentAdd(
        store: WeeklyPlanStore,
        date: LocalDate,
        contextWeekStart: LocalDate,
        parentWindow: NSWindow?
    ) {
        let sheet = TaskEditorSheet(store: store, mode: .add(date: date, contextWeekStart: contextWeekStart))
        sheet.configureAndRun(parentWindow: parentWindow)
    }

    static func presentEdit(
        store: WeeklyPlanStore,
        occurrence: WeeklyTaskOccurrence,
        parentWindow: NSWindow?
    ) {
        let sheet = TaskEditorSheet(store: store, mode: .edit(occurrence: occurrence))
        sheet.configureAndRun(parentWindow: parentWindow)
    }

    private func configureAndRun(parentWindow: NSWindow?) {
        configure()
        panel.contentView = form
        panel.onCancel = { [weak self] in self?.cancel() }
        layoutContent(initial: true)
        PlanSheet.present(panel, parentWindow: parentWindow, focus: titleField)
    }

    static func debugMakeAdd(store: WeeklyPlanStore, date: LocalDate, recurring: Bool) -> PlanSheetWindow {
        let sheet = TaskEditorSheet(
            store: store,
            mode: .add(date: date, contextWeekStart: store.currentWeekStart)
        )
        sheet.configure()
        if recurring {
            sheet.kindControl.selectedSegment = 1
            sheet.updateVisibility()
        }
        sheet.panel.contentView = sheet.form
        sheet.layoutContent(initial: true)
        return sheet.panel
    }

    static func debugMakeEditSheet(store: WeeklyPlanStore, occurrence: WeeklyTaskOccurrence) -> TaskEditorSheet {
        let sheet = TaskEditorSheet(store: store, mode: .edit(occurrence: occurrence))
        sheet.configure()
        sheet.panel.contentView = sheet.form
        sheet.layoutContent(initial: true)
        return sheet
    }

    static func debugMakeEdit(store: WeeklyPlanStore, occurrence: WeeklyTaskOccurrence) -> PlanSheetWindow {
        debugMakeEditSheet(store: store, occurrence: occurrence).panel
    }

    // MARK: Configuration

    private func configure() {
        let views: [NSView] = [
            headingLabel, contextLabel, titleRowLabel, titleField, categoryRowLabel, categoryPopup,
            typeRowLabel, kindControl, scopeRowLabel, scopeControl, typeNote, weekdayLabel,
            weekdayNote, startRowLabel, fixedCheckbox, timePicker, timeLabelField,
            durationRowLabel, durationField, durationSuffix, actualRowLabel, actualField,
            actualSuffix, actualNote, errorLabel, cancelButton, saveButton
        ]
        views.forEach {
            ($0 as? NSTextField)?.isEditable = false
            form.addSubview($0)
        }
        titleField.isEditable = true
        titleField.isSelectable = true
        timeLabelField.isEditable = true
        durationField.isEditable = true
        actualField.isEditable = true

        categoryPopup.removeAllItems()
        categoryPopup.addItems(withTitles: store.categories.map(\.name))
        categoryPopup.font = NSFont.systemFont(ofSize: 13)
        categoryPopup.controlSize = .regular
        categoryPopup.target = self
        categoryPopup.action = #selector(categoryChanged)

        weekdayButtons = Weekday.allCases.map { day in
            let button = SheetStyle.weekdayToggle(
                title: day.shortName,
                tooltip: day.chineseName,
                target: self,
                action: #selector(weekdayToggled(_:))
            )
            button.tag = day.rawValue
            return button
        }
        weekdayButtons.forEach { form.addSubview($0) }

        kindControl.target = self
        kindControl.action = #selector(kindChanged)
        kindControl.selectedSegment = 0
        scopeControl.target = self
        scopeControl.action = #selector(scopeChanged)
        scopeControl.selectedSegment = 0

        fixedCheckbox.target = self
        fixedCheckbox.action = #selector(fixedTimeChanged)
        fixedCheckbox.font = NSFont.systemFont(ofSize: 12.5)
        SheetStyle.configureTimePicker(timePicker, calendar: calendar)
        timeLabelField.toolTip = "不固定开始时间时可写 睡前、上午等；留空显示「随时」"
        timeLabelField.placeholderString = "如 睡前（留空=随时）"
        durationField.toolTip = "预计花费的分钟数，1–1440"
        actualField.toolTip = "手动记录的实际分钟数，可留空；计时记录会额外累计，不会覆盖此处"

        errorLabel.isHidden = true
        actualNote.maximumNumberOfLines = 0

        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"

        switch mode {
        case .add(let date, _):
            headingLabel.stringValue = "添加任务"
            contextLabel.stringValue = "\(date.monthDayText)（\(date.weekday(calendar: calendar).chineseName)）· 周计划"
            titleField.stringValue = ""
            categoryPopup.selectItem(at: 0)
            kindControl.selectedSegment = 0
            fixedCheckbox.state = .off
            timePicker.dateValue = SheetStyle.timeDate(minute: SheetStyle.defaultStartMinute, calendar: calendar)
            timeLabelField.stringValue = ""
            durationField.stringValue = "30"
            let selectedDay = date.weekday(calendar: calendar).rawValue
            for button in weekdayButtons {
                button.state = button.tag == selectedDay ? .on : .off
            }
            fixedTimeChanged()
        case .edit(let occurrence):
            headingLabel.stringValue = "编辑任务"
            contextLabel.stringValue = "\(occurrence.date.monthDayText)（\(occurrence.date.weekday(calendar: calendar).chineseName)）· 周计划"
            titleField.stringValue = occurrence.title
            if let index = store.categories.firstIndex(where: { $0.id == occurrence.categoryId }) {
                categoryPopup.selectItem(at: index)
            } else {
                categoryPopup.selectItem(at: 0)
            }
            if let start = occurrence.startMinute {
                fixedCheckbox.state = .on
                timePicker.dateValue = SheetStyle.timeDate(minute: start, calendar: calendar)
                timeLabelField.stringValue = ""
            } else {
                fixedCheckbox.state = .off
                timePicker.dateValue = SheetStyle.timeDate(minute: SheetStyle.defaultStartMinute, calendar: calendar)
                timeLabelField.stringValue = occurrence.timeLabel ?? ""
            }
            durationField.stringValue = "\(occurrence.durationMinutes)"
            actualField.stringValue = occurrence.manualActualMinutes.map(String.init) ?? ""
            if occurrenceTemplateExists {
                scopeControl.selectedSegment = 0
                scopeControl.isHidden = false
                scopeRowLabel.isHidden = false
                typeRowLabel.isHidden = true
                kindControl.isHidden = true
            } else {
                scopeControl.isHidden = true
                scopeRowLabel.isHidden = true
                typeRowLabel.isHidden = true
                kindControl.isHidden = true
                typeNote.isHidden = false
                typeNote.stringValue = occurrence.isRecurring
                    ? "本次任务已与周期模板脱钩，仅在这一天生效。"
                    : "单次任务 · 仅在这一天执行一次。"
            }
            fixedTimeChanged()
        }
        updateVisibility()
    }

    @objc private func kindChanged() {
        updateVisibility()
        layoutContent(initial: false)
    }

    @objc private func scopeChanged() {
        updateVisibility()
        layoutContent(initial: false)
    }

    @objc private func weekdayToggled(_ sender: NSButton) {
        // Keep the button's pushOnPushOff state; nothing else to update.
    }

    @objc private func categoryChanged() {}

    @objc private func fixedTimeChanged() {
        let fixed = fixedCheckbox.state == .on
        timePicker.isEnabled = fixed
        timeLabelField.isEnabled = !fixed
        if fixed {
            timeLabelField.stringValue = ""
        }
    }

    private func updateVisibility() {
        switch mode {
        case .add:
            typeRowLabel.isHidden = false
            kindControl.isHidden = false
            scopeRowLabel.isHidden = true
            scopeControl.isHidden = true
            let recurring = kindControl.selectedSegment == 1
            weekdayLabel.isHidden = !recurring
            weekdayButtons.forEach { $0.isHidden = !recurring }
            weekdayNote.isHidden = !recurring
            typeNote.isHidden = recurring
            typeNote.stringValue = "只在所选日期执行一次。"
            actualRowLabel.isHidden = true
            actualField.isHidden = true
            actualSuffix.isHidden = true
            actualNote.isHidden = true
        case .edit:
            typeRowLabel.isHidden = true
            kindControl.isHidden = true
            weekdayLabel.isHidden = true
            weekdayButtons.forEach { $0.isHidden = true }
            weekdayNote.isHidden = true
            actualRowLabel.isHidden = false
            actualField.isHidden = false
            actualSuffix.isHidden = false
            actualNote.isHidden = false
            if occurrenceTemplateExists {
                scopeRowLabel.isHidden = false
                scopeControl.isHidden = false
                typeNote.isHidden = false
                if scopeControl.selectedSegment == 1 {
                    typeNote.stringValue = "更新周期模板：本次与之后未完成的同类任务随之更新；已归档的周和已完成记录不变。重复星期可在「周期」中调整。"
                } else {
                    typeNote.stringValue = "仅修改本次：只改这一次，之后更新模板或重新导入不会覆盖它（保留原模板关联）。其他日期仍按原模板生成。"
                }
            } else {
                scopeRowLabel.isHidden = true
                scopeControl.isHidden = true
                typeNote.isHidden = false
            }
        }
        titleRowLabel.isHidden = false
        categoryRowLabel.isHidden = false
        startRowLabel.isHidden = false
        durationRowLabel.isHidden = false
    }

    // MARK: Layout

    @discardableResult
    private func layoutContent(initial: Bool) -> CGFloat {
        let width = PlanSheet.width
        let innerWidth = width - padding * 2
        let controlX = padding + 62
        let controlWidth = innerWidth - 62
        var y: CGFloat = 20

        headingLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 22)
        y += 26
        contextLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 15)
        y += 15 + 12

        func placeRow(_ label: NSTextField, _ control: NSView, height: CGFloat = 30, gap: CGFloat = 8) {
            label.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
            control.frame = NSRect(x: controlX, y: y, width: controlWidth, height: 26)
            y += height + gap
        }

        // Title
        placeRow(titleRowLabel, titleField)

        // Category
        placeRow(categoryRowLabel, categoryPopup)

        if case .add = mode {
            placeRow(typeRowLabel, kindControl)
            if isAddingRecurring {
                weekdayLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 16)
                y += 18
                let gap: CGFloat = 4
                let buttonWidth = (innerWidth - gap * 6) / 7
                for (index, button) in weekdayButtons.enumerated() {
                    button.frame = NSRect(
                        x: padding + CGFloat(index) * (buttonWidth + gap),
                        y: y,
                        width: buttonWidth,
                        height: 26
                    )
                }
                y += 26 + 5
                let noteH = SheetStyle.wrappedHeight(weekdayNote.stringValue, width: innerWidth)
                weekdayNote.frame = NSRect(x: padding, y: y, width: innerWidth, height: noteH + 2)
                y += noteH + 8
            } else {
                let noteH = SheetStyle.wrappedHeight(typeNote.stringValue, width: innerWidth)
                typeNote.frame = NSRect(x: padding, y: y - 2, width: innerWidth, height: noteH + 2)
                y += noteH + 6
            }
        } else {
            if occurrenceTemplateExists {
                placeRow(scopeRowLabel, scopeControl)
                // Scope note sits directly under the full-width segmented control.
                scopeControl.frame = NSRect(x: controlX, y: scopeControl.frame.minY, width: controlWidth, height: 24)
            }
            let noteH = SheetStyle.wrappedHeight(typeNote.stringValue, width: innerWidth)
            typeNote.frame = NSRect(x: padding, y: y - 2, width: innerWidth, height: noteH + 2)
            y += noteH + 8
        }

        // Start time
        startRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        fixedCheckbox.frame = NSRect(x: controlX, y: y + 2, width: 82, height: 22)
        timePicker.frame = NSRect(x: controlX + 84, y: y, width: 72, height: 26)
        timeLabelField.frame = NSRect(
            x: controlX + 84 + 72 + 4,
            y: y,
            width: controlWidth - 84 - 72 - 4,
            height: 26
        )
        y += 30 + 8

        // Duration
        durationRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        durationField.frame = NSRect(x: controlX, y: y, width: 64, height: 26)
        let suffixSize = Draw.textSize(durationSuffix.stringValue, font: Typography.sheetHint)
        durationSuffix.frame = NSRect(
            x: controlX + 70,
            y: y + (26 - suffixSize.height) / 2,
            width: controlWidth - 70,
            height: suffixSize.height + 1
        )
        y += 30 + 8

        // Actual time (edit only)
        if case .edit = mode {
            actualRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
            actualField.frame = NSRect(x: controlX, y: y, width: 64, height: 26)
            let actualSuffixSize = Draw.textSize(actualSuffix.stringValue, font: Typography.sheetHint)
            actualSuffix.frame = NSRect(
                x: controlX + 70,
                y: y + (26 - actualSuffixSize.height) / 2,
                width: controlWidth - 70,
                height: actualSuffixSize.height + 1
            )
            y += 30 + 4
            let actualNoteH = SheetStyle.wrappedHeight(actualNote.stringValue, width: innerWidth)
            actualNote.frame = NSRect(x: padding, y: y, width: innerWidth, height: actualNoteH + 2)
            y += actualNoteH + 8
        }

        // Error line is always reserved so the sheet does not jump.
        errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 16)
        y += 16 + 6

        saveButton.frame = NSRect(x: padding + innerWidth - 84, y: y, width: 84, height: 30)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - 68, y: y, width: 68, height: 30)
        y += 30 + 20

        layoutHeight = y
        let size = NSSize(width: width, height: layoutHeight)
        if initial {
            panel.setContentSize(size)
            form.frame = NSRect(origin: .zero, size: size)
        } else {
            PlanSheet.resizeKeepingTop(panel, contentSize: size)
            form.frame = NSRect(origin: .zero, size: size)
        }
        form.needsDisplay = true
        return layoutHeight
    }

    // MARK: Actions

    @objc private func cancel() {
        PlanSheet.finish(panel, code: .cancel)
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        NSSound.beep()
    }

    private func parseTimeInput() -> (startMinute: Int?, timeLabel: String?) {
        if fixedCheckbox.state == .on {
            return (SheetStyle.minute(fromTime: timePicker.dateValue, calendar: calendar), nil)
        }
        return (nil, timeLabelField.stringValue)
    }

    @objc private func save() {
        let title = titleField.stringValue
        guard !WeeklyPlanValidation.title(title).isEmpty else {
            showError("请填写任务名称")
            return
        }
        guard categoryPopup.indexOfSelectedItem >= 0,
              categoryPopup.indexOfSelectedItem < store.categories.count else {
            showError("请选择分类")
            return
        }
        let categoryId = store.categories[categoryPopup.indexOfSelectedItem].id
        let (startMinute, timeLabel) = parseTimeInput()
        guard let duration = Int(durationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...1440).contains(duration) else {
            showError("预计时长应为 1–1440 的整数分钟")
            return
        }

        switch mode {
        case .add(let date, let contextWeekStart):
            if kindControl.selectedSegment == 1 {
                let days = weekdayButtons.compactMap { button -> Weekday? in
                    button.state == .on ? Weekday(rawValue: button.tag) : nil
                }
                guard !days.isEmpty else {
                    showError("请至少选择一个重复星期")
                    return
                }
                let created = store.addTemplate(
                    title: title,
                    categoryId: categoryId,
                    weekdays: days,
                    startMinute: startMinute,
                    timeLabel: timeLabel,
                    durationMinutes: duration,
                    appliedInWeekStarting: contextWeekStart,
                    from: date
                )
                guard created != nil else {
                    showError(store.lastSaveError ?? "无法保存周期任务，请检查输入")
                    return
                }
            } else {
                let created = store.addOneOff(
                    date: date,
                    title: title,
                    categoryId: categoryId,
                    startMinute: startMinute,
                    timeLabel: timeLabel,
                    durationMinutes: duration
                )
                guard created != nil else {
                    showError(store.lastSaveError ?? "无法保存任务，请检查输入")
                    return
                }
            }
        case .edit(let occurrence):
            let rawActual = actualField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            var actual: Int?
            if !rawActual.isEmpty {
                guard let value = Int(rawActual), (0...1440).contains(value) else {
                    showError("实际时长应为 0–1440 的整数分钟，或留空")
                    return
                }
                actual = value
            }
            let normalizedTitle = WeeklyPlanValidation.title(title)
            let normalizedTimeLabel = startMinute == nil
                ? WeeklyPlanValidation.normalizedTimeLabel(timeLabel)
                : nil
            let planUnchanged = occurrence.title == normalizedTitle
                && occurrence.categoryId == categoryId
                && occurrence.startMinute == startMinute
                && occurrence.timeLabel == normalizedTimeLabel
                && occurrence.durationMinutes == duration
            if planUnchanged {
                // Recording/clearing actual time alone must go through the
                // dedicated path: no modified exception, no template change.
                guard actual == occurrence.manualActualMinutes
                    || store.setActualMinutes(id: occurrence.id, minutes: actual) else {
                    showError(store.lastSaveError ?? "无法保存实际时长，请检查输入")
                    return
                }
                PlanSheet.finish(panel)
                return
            }
            let scope: RecurringEditScope
            if occurrenceTemplateExists && scopeControl.selectedSegment == 1 {
                scope = .template
            } else {
                scope = .occurrenceOnly
            }
            let updated = store.updateOccurrence(
                id: occurrence.id,
                title: title,
                categoryId: categoryId,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: duration,
                actualMinutes: actual,
                scope: scope
            )
            guard updated else {
                showError(store.lastSaveError ?? "无法保存修改，请检查输入")
                return
            }
        }
        PlanSheet.finish(panel)
    }

    // MARK: Debug hooks

    var debugPanel: PlanSheetWindow { panel }
    var debugActualField: InputTextField { actualField }
    var debugTitleField: InputTextField { titleField }
    var debugTimePicker: NSDatePicker { timePicker }
    var debugSaveButton: NSButton { saveButton }
    var debugErrorLabel: NSTextField { errorLabel }
}

// MARK: - Template editor (new / edit recurring rule)

final class TemplateEditorSheet: NSObject {
    private let store: WeeklyPlanStore
    private let editingTemplate: WeeklyTaskTemplate?
    private let contextWeekStart: LocalDate
    private let selectedDate: LocalDate
    private let calendar: Calendar
    private let panel = PlanSheetWindow(contentSize: NSSize(width: PlanSheet.width, height: 400))
    private let form = SheetFormView()

    private let headingLabel = SheetStyle.heading("")
    private let contextLabel = SheetStyle.wrappingLabel("", color: Palette.inkTertiary)
    private let titleRowLabel = SheetStyle.label("标题")
    private let titleField = SheetStyle.textField(placeholder: "例如：晨间阅读")
    private let categoryRowLabel = SheetStyle.label("分类")
    private let categoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let weekdayLabel = SheetStyle.label("重复星期")
    private var weekdayButtons: [NSButton] = []
    private let startRowLabel = SheetStyle.label("开始时间")
    private let fixedCheckbox = NSButton(checkboxWithTitle: "固定时间", target: nil, action: nil)
    private let timePicker = NSDatePicker(frame: .zero)
    private let timeLabelField = SheetStyle.textField(placeholder: "如 睡前")
    private let durationRowLabel = SheetStyle.label("预计时长")
    private let durationField = SheetStyle.textField(placeholder: "30")
    private let durationSuffix = SheetStyle.label("分钟（1–1440）", font: Typography.sheetHint, color: Palette.inkTertiary)
    private let errorLabel = SheetStyle.label("", font: Typography.sheetHint, color: Palette.danger)
    private let cancelButton = PillButton(title: "取消")
    private let saveButton = PillButton(title: "保存", prominent: true)
    private let padding = PlanSheet.horizontalPadding

    private init(
        store: WeeklyPlanStore,
        template: WeeklyTaskTemplate?,
        contextWeekStart: LocalDate,
        selectedDate: LocalDate
    ) {
        self.store = store
        self.editingTemplate = template
        self.contextWeekStart = contextWeekStart
        self.selectedDate = selectedDate
        self.calendar = store.calendar
        super.init()
    }

    static func presentNew(
        store: WeeklyPlanStore,
        contextWeekStart: LocalDate,
        selectedDate: LocalDate,
        parentWindow: NSWindow?
    ) {
        let sheet = TemplateEditorSheet(
            store: store,
            template: nil,
            contextWeekStart: contextWeekStart,
            selectedDate: selectedDate
        )
        sheet.configureAndRun(parentWindow: parentWindow)
    }

    static func presentEdit(
        store: WeeklyPlanStore,
        template: WeeklyTaskTemplate,
        parentWindow: NSWindow?
    ) {
        let sheet = TemplateEditorSheet(
            store: store,
            template: template,
            contextWeekStart: store.currentWeekStart,
            selectedDate: store.today
        )
        sheet.configureAndRun(parentWindow: parentWindow)
    }

    private func configureAndRun(parentWindow: NSWindow?) {
        configure()
        panel.contentView = form
        panel.onCancel = { [weak self] in self?.cancel() }
        layoutContent()
        PlanSheet.present(panel, parentWindow: parentWindow, focus: titleField)
    }

    static func debugMakeNew(store: WeeklyPlanStore, selectedDate: LocalDate) -> PlanSheetWindow {
        let sheet = TemplateEditorSheet(
            store: store,
            template: nil,
            contextWeekStart: store.currentWeekStart,
            selectedDate: selectedDate
        )
        sheet.configure()
        sheet.panel.contentView = sheet.form
        sheet.layoutContent()
        return sheet.panel
    }

    static func debugMakeEdit(store: WeeklyPlanStore, template: WeeklyTaskTemplate) -> PlanSheetWindow {
        let sheet = TemplateEditorSheet(
            store: store,
            template: template,
            contextWeekStart: store.currentWeekStart,
            selectedDate: store.today
        )
        sheet.configure()
        sheet.panel.contentView = sheet.form
        sheet.layoutContent()
        return sheet.panel
    }

    private func configure() {
        let views: [NSView] = [
            headingLabel, contextLabel, titleRowLabel, titleField, categoryRowLabel, categoryPopup,
            weekdayLabel, startRowLabel, fixedCheckbox, timePicker, timeLabelField,
            durationRowLabel, durationField, durationSuffix, errorLabel, cancelButton, saveButton
        ]
        views.forEach { form.addSubview($0) }
        titleField.isEditable = true
        timeLabelField.isEditable = true
        durationField.isEditable = true

        categoryPopup.removeAllItems()
        categoryPopup.addItems(withTitles: store.categories.map(\.name))
        categoryPopup.font = NSFont.systemFont(ofSize: 13)

        weekdayButtons = Weekday.allCases.map { day in
            let button = SheetStyle.weekdayToggle(
                title: day.shortName,
                tooltip: day.chineseName,
                target: self,
                action: #selector(weekdayToggled(_:))
            )
            button.tag = day.rawValue
            return button
        }
        weekdayButtons.forEach { form.addSubview($0) }

        fixedCheckbox.target = self
        fixedCheckbox.action = #selector(fixedTimeChanged)
        fixedCheckbox.font = NSFont.systemFont(ofSize: 12.5)
        timeLabelField.placeholderString = "如 睡前（留空=随时）"
        SheetStyle.configureTimePicker(timePicker, calendar: calendar)
        timeLabelField.toolTip = "不固定开始时间时可写 睡前、上午等；留空显示「随时」"

        errorLabel.isHidden = true
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"

        if let template = editingTemplate {
            headingLabel.stringValue = "编辑周期模板"
            contextLabel.stringValue = "修改只影响之后生成的周与尚未完成的未来任务；本周计划、历史记录和已完成记录保持不变。"
            titleField.stringValue = template.title
            if let index = store.categories.firstIndex(where: { $0.id == template.categoryId }) {
                categoryPopup.selectItem(at: index)
            } else {
                categoryPopup.selectItem(at: 0)
            }
            let selected = Set(template.weekdays)
            for button in weekdayButtons {
                button.state = selected.contains(Weekday(rawValue: button.tag) ?? .monday) ? .on : .off
            }
            if let start = template.startMinute {
                fixedCheckbox.state = .on
                timePicker.dateValue = SheetStyle.timeDate(minute: start, calendar: calendar)
                timeLabelField.stringValue = ""
            } else {
                fixedCheckbox.state = .off
                timePicker.dateValue = SheetStyle.timeDate(minute: SheetStyle.defaultStartMinute, calendar: calendar)
                timeLabelField.stringValue = template.timeLabel ?? ""
            }
            durationField.stringValue = "\(template.durationMinutes)"
        } else {
            headingLabel.stringValue = "新建周期任务"
            contextLabel.stringValue = "每周自动排入所选星期；本周从所选日期起排入，之后的周自动生成。"
            titleField.stringValue = ""
            categoryPopup.selectItem(at: 0)
            let defaultDay = selectedDate.weekday(calendar: calendar).rawValue
            for button in weekdayButtons {
                button.state = button.tag == defaultDay ? .on : .off
            }
            fixedCheckbox.state = .off
            timePicker.dateValue = SheetStyle.timeDate(minute: SheetStyle.defaultStartMinute, calendar: calendar)
            timeLabelField.stringValue = ""
            durationField.stringValue = "30"
        }
        fixedTimeChanged()
    }

    @objc private func weekdayToggled(_ sender: NSButton) {}

    @objc private func fixedTimeChanged() {
        let fixed = fixedCheckbox.state == .on
        timePicker.isEnabled = fixed
        timeLabelField.isEnabled = !fixed
        if fixed {
            timeLabelField.stringValue = ""
        }
    }

    private func layoutContent() {
        let width = PlanSheet.width
        let innerWidth = width - padding * 2
        let controlX = padding + 62
        let controlWidth = innerWidth - 62
        var y: CGFloat = 20

        headingLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 22)
        y += 26
        let contextH = SheetStyle.wrappedHeight(contextLabel.stringValue, width: innerWidth)
        contextLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: contextH + 2)
        y += contextH + 12

        titleRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        titleField.frame = NSRect(x: controlX, y: y, width: controlWidth, height: 26)
        y += 30 + 8

        categoryRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        categoryPopup.frame = NSRect(x: controlX, y: y, width: controlWidth, height: 26)
        y += 30 + 8

        weekdayLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 16)
        y += 18
        let gap: CGFloat = 4
        let buttonWidth = (innerWidth - gap * 6) / 7
        for (index, button) in weekdayButtons.enumerated() {
            button.frame = NSRect(
                x: padding + CGFloat(index) * (buttonWidth + gap),
                y: y,
                width: buttonWidth,
                height: 26
            )
        }
        y += 26 + 10

        startRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        fixedCheckbox.frame = NSRect(x: controlX, y: y + 2, width: 82, height: 22)
        timePicker.frame = NSRect(x: controlX + 84, y: y, width: 72, height: 26)
        timeLabelField.frame = NSRect(
            x: controlX + 84 + 72 + 4,
            y: y,
            width: controlWidth - 84 - 72 - 4,
            height: 26
        )
        y += 30 + 8

        durationRowLabel.frame = NSRect(x: padding, y: y + 7, width: 58, height: 16)
        durationField.frame = NSRect(x: controlX, y: y, width: 64, height: 26)
        let suffixSize = Draw.textSize(durationSuffix.stringValue, font: Typography.sheetHint)
        durationSuffix.frame = NSRect(
            x: controlX + 70,
            y: y + (26 - suffixSize.height) / 2,
            width: controlWidth - 70,
            height: suffixSize.height + 1
        )
        y += 30 + 8

        errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: 16)
        y += 16 + 6

        saveButton.frame = NSRect(x: padding + innerWidth - 84, y: y, width: 84, height: 30)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - 68, y: y, width: 68, height: 30)
        y += 30 + 20

        let size = NSSize(width: width, height: y)
        panel.setContentSize(size)
        form.frame = NSRect(origin: .zero, size: size)
        form.needsDisplay = true
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        NSSound.beep()
    }

    @objc private func cancel() {
        PlanSheet.finish(panel, code: .cancel)
    }

    @objc private func save() {
        let title = titleField.stringValue
        guard !WeeklyPlanValidation.title(title).isEmpty else {
            showError("请填写任务名称")
            return
        }
        guard categoryPopup.indexOfSelectedItem >= 0,
              categoryPopup.indexOfSelectedItem < store.categories.count else {
            showError("请选择分类")
            return
        }
        let categoryId = store.categories[categoryPopup.indexOfSelectedItem].id
        let days = weekdayButtons.compactMap { button -> Weekday? in
            button.state == .on ? Weekday(rawValue: button.tag) : nil
        }
        guard !days.isEmpty else {
            showError("请至少选择一个重复星期")
            return
        }
        let startMinute: Int?
        let timeLabel: String?
        if fixedCheckbox.state == .on {
            startMinute = SheetStyle.minute(fromTime: timePicker.dateValue, calendar: calendar)
            timeLabel = nil
        } else {
            startMinute = nil
            timeLabel = timeLabelField.stringValue
        }
        guard let duration = Int(durationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...1440).contains(duration) else {
            showError("预计时长应为 1–1440 的整数分钟")
            return
        }

        if let template = editingTemplate {
            let updated = store.updateTemplate(
                id: template.id,
                title: title,
                categoryId: categoryId,
                weekdays: days,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: duration
            )
            // `false` with no save error means the form matched the template.
            if !updated, let error = store.lastSaveError {
                showError(error)
                return
            }
        } else {
            let created = store.addTemplate(
                title: title,
                categoryId: categoryId,
                weekdays: days,
                startMinute: startMinute,
                timeLabel: timeLabel,
                durationMinutes: duration,
                appliedInWeekStarting: contextWeekStart,
                from: selectedDate
            )
            guard created != nil else {
                showError(store.lastSaveError ?? "无法保存周期任务，请检查输入")
                return
            }
        }
        PlanSheet.finish(panel)
    }
}
