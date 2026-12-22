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
    /// Preferred sheet width grows with the font scale and is capped to the
    /// current display's visible width with a small margin.
    static func preferredWidth(_ base: CGFloat) -> CGFloat {
        let scale = CGFloat(FontScale.clamped(Double(Typography.scale)))
        let screenWidth = NSScreen.main?.visibleFrame.width ?? 1440
        let available = max(240, screenWidth - Typography.spacing(32))
        return min(max(base, ceil(base * scale)), available)
    }

    static var width: CGFloat { preferredWidth(410) }
    static var horizontalPadding: CGFloat { Typography.spacing(22) }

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

    static var fieldHeight: CGFloat {
        max(Typography.spacing(26), ceil(Typography.lineHeight(Typography.editorField)) + Typography.spacing(8))
    }

    static var buttonHeight: CGFloat {
        max(Typography.spacing(30), PillButton.height(for: "保存"))
    }

    static var labelLineHeight: CGFloat {
        ceil(Typography.lineHeight(Typography.sheetLabel)) + 1
    }

    static var hintLineHeight: CGFloat {
        ceil(Typography.lineHeight(Typography.sheetHint)) + 1
    }

    static func labelColumnWidth(_ labels: [String]) -> CGFloat {
        let widest = labels
            .map { Draw.textSize($0, font: Typography.sheetLabel).width }
            .max() ?? 40
        return max(Typography.spacing(58), ceil(widest) + Typography.spacing(10))
    }

    static func configureTimePicker(_ picker: NSDatePicker, calendar: Calendar) {
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerMode = .single
        picker.datePickerElements = [.hourMinute]
        picker.locale = Locale(identifier: "en_GB")
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        picker.font = Typography.editorField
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
        field.font = Typography.editorField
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
        button.font = Typography.weekdayToggle
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        return button
    }

    static func columnLabel(_ text: String, x: CGFloat, rowY: CGFloat) -> NSTextField {
        let label = label(text)
        label.frame = NSRect(
            x: x,
            y: rowY + max(0, (fieldHeight - labelLineHeight) / 2),
            width: labelColumnWidth([text]),
            height: labelLineHeight
        )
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
        categoryPopup.font = Typography.editorPopup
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

        kindControl.font = Typography.editorField
        kindControl.target = self
        kindControl.action = #selector(kindChanged)
        kindControl.selectedSegment = 0
        scopeControl.font = Typography.editorField
        scopeControl.target = self
        scopeControl.action = #selector(scopeChanged)
        scopeControl.selectedSegment = 0

        fixedCheckbox.target = self
        fixedCheckbox.action = #selector(fixedTimeChanged)
        fixedCheckbox.font = Typography.editorCheckbox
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
        let labelLineHeight = SheetStyle.labelLineHeight
        let hintLineHeight = SheetStyle.hintLineHeight
        let fieldHeight = SheetStyle.fieldHeight
        let rowGap = Typography.spacing(12)

        let allLabels: [String]
        switch mode {
        case .add:
            allLabels = ["标题", "分类", "类型", "重复星期", "开始时间", "预计时长"]
        case .edit:
            allLabels = ["标题", "分类", "范围", "开始时间", "预计时长", "实际时长"]
        }
        let labelWidth = SheetStyle.labelColumnWidth(allLabels)
        let controlX = padding + labelWidth
        let controlWidth = max(80, innerWidth - labelWidth)
        var y: CGFloat = Typography.spacing(20)

        let headingFont = Typography.sheetTitle
        headingLabel.font = headingFont
        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(headingFont)) + 2)
        headingLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: headingHeight)
        y += headingHeight + Typography.spacing(4)

        let contextFont = Typography.sheetHint
        contextLabel.font = contextFont
        let contextHeight = max(hintLineHeight, ceil(Typography.lineHeight(contextFont)) + 2)
        contextLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: contextHeight)
        y += contextHeight + Typography.spacing(12)

        func placeRow(_ label: NSTextField, _ control: NSView, height: CGFloat? = nil) {
            let rowControlHeight = height ?? fieldHeight
            label.font = Typography.sheetLabel
            label.frame = NSRect(
                x: padding,
                y: y + max(0, (rowControlHeight - labelLineHeight) / 2),
                width: max(30, labelWidth - Typography.spacing(8)),
                height: labelLineHeight
            )
            control.frame = NSRect(x: controlX, y: y, width: controlWidth, height: rowControlHeight)
            y += rowControlHeight + rowGap
        }

        // Title
        placeRow(titleRowLabel, titleField)

        // Category
        placeRow(categoryRowLabel, categoryPopup, height: max(fieldHeight, SheetStyle.fieldHeight))

        if case .add = mode {
            placeRow(typeRowLabel, kindControl)
            if isAddingRecurring {
                weekdayLabel.font = Typography.sheetLabel
                weekdayLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: labelLineHeight + 1)
                y += labelLineHeight + Typography.spacing(3)
                let gap = Typography.spacing(4)
                let buttonWidth = max(24, (innerWidth - gap * 6) / 7)
                let buttonHeight = max(
                    fieldHeight,
                    ceil(Typography.lineHeight(Typography.weekdayToggle)) + Typography.spacing(12)
                )
                for (index, button) in weekdayButtons.enumerated() {
                    button.font = Typography.weekdayToggle
                    button.frame = NSRect(
                        x: padding + CGFloat(index) * (buttonWidth + gap),
                        y: y,
                        width: buttonWidth,
                        height: buttonHeight
                    )
                }
                y += buttonHeight + Typography.spacing(6)
                weekdayNote.font = Typography.sheetHint
                let noteH = SheetStyle.wrappedHeight(weekdayNote.stringValue, width: innerWidth)
                weekdayNote.frame = NSRect(x: padding, y: y, width: innerWidth, height: noteH + 2)
                y += noteH + 2 + rowGap
            } else {
                typeNote.font = Typography.sheetHint
                let noteH = SheetStyle.wrappedHeight(typeNote.stringValue, width: innerWidth)
                typeNote.frame = NSRect(x: padding, y: max(0, y - Typography.spacing(4)), width: innerWidth, height: noteH + 2)
                y += noteH + 2 + rowGap
            }
        } else {
            if occurrenceTemplateExists {
                placeRow(scopeRowLabel, scopeControl)
            }
            typeNote.font = Typography.sheetHint
            let noteH = SheetStyle.wrappedHeight(typeNote.stringValue, width: innerWidth)
            typeNote.frame = NSRect(x: padding, y: max(0, y - Typography.spacing(4)), width: innerWidth, height: noteH + 2)
            y += noteH + 2 + rowGap
        }

        // Start time: checkbox, time picker and optional label field. If the
        // row is too narrow the label field wraps below instead of clipping.
        startRowLabel.font = Typography.sheetLabel
        startRowLabel.frame = NSRect(
            x: padding,
            y: y + max(0, (fieldHeight - labelLineHeight) / 2),
            width: max(30, labelWidth - Typography.spacing(8)),
            height: labelLineHeight
        )
        let checkboxFont = Typography.editorCheckbox
        fixedCheckbox.font = checkboxFont
        let checkboxTextWidth = Draw.textSize("固定时间", font: checkboxFont).width
        let checkboxWidth = max(Typography.spacing(82), ceil(checkboxTextWidth) + Typography.spacing(28))
        let checkboxHeight = max(ceil(Typography.lineHeight(checkboxFont)), Typography.spacing(22))
        fixedCheckbox.frame = NSRect(
            x: controlX,
            y: y + (fieldHeight - checkboxHeight) / 2,
            width: checkboxWidth,
            height: checkboxHeight
        )
        let pickerWidth = max(
            Typography.spacing(72),
            ceil(timePicker.intrinsicContentSize.width) + Typography.spacing(6)
        )
        timePicker.frame = NSRect(
            x: controlX + checkboxWidth + Typography.spacing(2),
            y: y,
            width: pickerWidth,
            height: fieldHeight
        )
        let timeLabelX = timePicker.frame.maxX + Typography.spacing(4)
        let timeLabelWidth = controlX + controlWidth - timeLabelX
        if timeLabelWidth >= Typography.spacing(70) {
            timeLabelField.frame = NSRect(x: timeLabelX, y: y, width: timeLabelWidth, height: fieldHeight)
            y += fieldHeight + rowGap
        } else {
            y += fieldHeight + Typography.spacing(4)
            timeLabelField.frame = NSRect(x: controlX, y: y, width: controlWidth, height: fieldHeight)
            y += fieldHeight + rowGap
        }

        // Duration
        durationRowLabel.font = Typography.sheetLabel
        durationRowLabel.frame = NSRect(
            x: padding,
            y: y + max(0, (fieldHeight - labelLineHeight) / 2),
            width: max(30, labelWidth - Typography.spacing(8)),
            height: labelLineHeight
        )
        durationField.font = Typography.editorField
        let durationWidth = min(
            controlWidth,
            max(
                Typography.spacing(64),
                ceil(Draw.textSize("1440", font: Typography.editorField).width) + Typography.spacing(20)
            )
        )
        durationField.frame = NSRect(x: controlX, y: y, width: durationWidth, height: fieldHeight)
        durationSuffix.font = Typography.sheetHint
        let durationSuffixX = durationField.frame.maxX + Typography.spacing(6)
        let durationSuffixWidth = controlX + controlWidth - durationSuffixX
        if durationSuffixWidth >= Typography.spacing(60) {
            let size = Draw.wrappedTextSize(
                durationSuffix.stringValue,
                font: Typography.sheetHint,
                width: durationSuffixWidth
            )
            durationSuffix.frame = NSRect(
                x: durationSuffixX,
                y: y + (fieldHeight - size.height) / 2,
                width: durationSuffixWidth,
                height: size.height + 1
            )
            y += fieldHeight + rowGap
        } else {
            y += fieldHeight + Typography.spacing(4)
            let size = Draw.wrappedTextSize(
                durationSuffix.stringValue,
                font: Typography.sheetHint,
                width: controlWidth
            )
            durationSuffix.frame = NSRect(x: controlX, y: y, width: controlWidth, height: size.height + 2)
            y += size.height + 2 + rowGap
        }

        // Actual time (edit only)
        if case .edit = mode {
            actualRowLabel.font = Typography.sheetLabel
            actualRowLabel.frame = NSRect(
                x: padding,
                y: y + max(0, (fieldHeight - labelLineHeight) / 2),
                width: max(30, labelWidth - Typography.spacing(8)),
                height: labelLineHeight
            )
            actualField.font = Typography.editorField
            let actualWidth = min(
                controlWidth,
                max(
                    Typography.spacing(64),
                    ceil(Draw.textSize("1440", font: Typography.editorField).width) + Typography.spacing(20)
                )
            )
            actualField.frame = NSRect(x: controlX, y: y, width: actualWidth, height: fieldHeight)
            actualSuffix.font = Typography.sheetHint
            let actualSuffixX = actualField.frame.maxX + Typography.spacing(6)
            let actualSuffixWidth = controlX + controlWidth - actualSuffixX
            if actualSuffixWidth >= Typography.spacing(60) {
                let size = Draw.wrappedTextSize(
                    actualSuffix.stringValue,
                    font: Typography.sheetHint,
                    width: actualSuffixWidth
                )
                actualSuffix.frame = NSRect(
                    x: actualSuffixX,
                    y: y + (fieldHeight - size.height) / 2,
                    width: actualSuffixWidth,
                    height: size.height + 1
                )
                y += fieldHeight + Typography.spacing(6)
            } else {
                y += fieldHeight + Typography.spacing(4)
                let size = Draw.wrappedTextSize(
                    actualSuffix.stringValue,
                    font: Typography.sheetHint,
                    width: controlWidth
                )
                actualSuffix.frame = NSRect(x: controlX, y: y, width: controlWidth, height: size.height + 2)
                y += size.height + 2 + Typography.spacing(6)
            }
            actualNote.font = Typography.sheetHint
            let actualNoteH = SheetStyle.wrappedHeight(actualNote.stringValue, width: innerWidth)
            actualNote.frame = NSRect(x: padding, y: y, width: innerWidth, height: actualNoteH + 2)
            y += actualNoteH + 2 + rowGap
        }

        // Error line is always reserved so the sheet does not jump.
        errorLabel.font = Typography.sheetHint
        let errorHeight = max(Typography.spacing(16), ceil(Typography.lineHeight(Typography.sheetHint)) + 2)
        errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: errorHeight)
        y += errorHeight + Typography.spacing(6)

        let buttonHeight = max(
            SheetStyle.buttonHeight,
            saveButton.intrinsicContentSize.height,
            cancelButton.intrinsicContentSize.height
        )
        let saveWidth = max(Typography.spacing(84), saveButton.intrinsicContentSize.width)
        let cancelWidth = max(Typography.spacing(68), cancelButton.intrinsicContentSize.width)
        saveButton.frame = NSRect(x: padding + innerWidth - saveWidth, y: y, width: saveWidth, height: buttonHeight)
        cancelButton.frame = NSRect(
            x: saveButton.frame.minX - Typography.spacing(8) - cancelWidth,
            y: y,
            width: cancelWidth,
            height: buttonHeight
        )
        y += buttonHeight + Typography.spacing(20)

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
        categoryPopup.font = Typography.editorPopup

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
        fixedCheckbox.font = Typography.editorCheckbox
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
        let labelLineHeight = SheetStyle.labelLineHeight
        let fieldHeight = SheetStyle.fieldHeight
        let rowGap = Typography.spacing(12)
        let labelWidth = SheetStyle.labelColumnWidth(["标题", "分类", "重复星期", "开始时间", "预计时长"])
        let controlX = padding + labelWidth
        let controlWidth = max(80, innerWidth - labelWidth)
        var y: CGFloat = Typography.spacing(20)

        headingLabel.font = Typography.sheetTitle
        let headingHeight = max(Typography.spacing(22), ceil(Typography.lineHeight(Typography.sheetTitle)) + 2)
        headingLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: headingHeight)
        y += headingHeight + Typography.spacing(4)

        contextLabel.font = Typography.sheetHint
        let contextH = SheetStyle.wrappedHeight(contextLabel.stringValue, width: innerWidth)
        contextLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: contextH + 2)
        y += contextH + 2 + Typography.spacing(12)

        func placeRow(_ label: NSTextField, _ control: NSView, height: CGFloat? = nil) {
            let rowControlHeight = height ?? fieldHeight
            label.font = Typography.sheetLabel
            label.frame = NSRect(
                x: padding,
                y: y + max(0, (rowControlHeight - labelLineHeight) / 2),
                width: max(30, labelWidth - Typography.spacing(8)),
                height: labelLineHeight
            )
            control.frame = NSRect(x: controlX, y: y, width: controlWidth, height: rowControlHeight)
            y += rowControlHeight + rowGap
        }

        titleField.font = Typography.editorField
        placeRow(titleRowLabel, titleField)
        categoryPopup.font = Typography.editorPopup
        placeRow(categoryRowLabel, categoryPopup)

        weekdayLabel.font = Typography.sheetLabel
        weekdayLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: labelLineHeight + 1)
        y += labelLineHeight + Typography.spacing(3)
        let gap = Typography.spacing(4)
        let buttonWidth = max(24, (innerWidth - gap * 6) / 7)
        let weekdayButtonHeight = max(
            fieldHeight,
            ceil(Typography.lineHeight(Typography.weekdayToggle)) + Typography.spacing(12)
        )
        for (index, button) in weekdayButtons.enumerated() {
            button.font = Typography.weekdayToggle
            button.frame = NSRect(
                x: padding + CGFloat(index) * (buttonWidth + gap),
                y: y,
                width: buttonWidth,
                height: weekdayButtonHeight
            )
        }
        y += weekdayButtonHeight + rowGap

        // Start time
        startRowLabel.font = Typography.sheetLabel
        startRowLabel.frame = NSRect(
            x: padding,
            y: y + max(0, (fieldHeight - labelLineHeight) / 2),
            width: max(30, labelWidth - Typography.spacing(8)),
            height: labelLineHeight
        )
        let checkboxFont = Typography.editorCheckbox
        fixedCheckbox.font = checkboxFont
        let checkboxTextWidth = Draw.textSize("固定时间", font: checkboxFont).width
        let checkboxWidth = max(Typography.spacing(82), ceil(checkboxTextWidth) + Typography.spacing(28))
        let checkboxHeight = max(ceil(Typography.lineHeight(checkboxFont)), Typography.spacing(22))
        fixedCheckbox.frame = NSRect(
            x: controlX,
            y: y + (fieldHeight - checkboxHeight) / 2,
            width: checkboxWidth,
            height: checkboxHeight
        )
        let pickerWidth = max(
            Typography.spacing(72),
            ceil(timePicker.intrinsicContentSize.width) + Typography.spacing(6)
        )
        timePicker.frame = NSRect(
            x: controlX + checkboxWidth + Typography.spacing(2),
            y: y,
            width: pickerWidth,
            height: fieldHeight
        )
        let timeLabelX = timePicker.frame.maxX + Typography.spacing(4)
        let timeLabelWidth = controlX + controlWidth - timeLabelX
        if timeLabelWidth >= Typography.spacing(70) {
            timeLabelField.frame = NSRect(x: timeLabelX, y: y, width: timeLabelWidth, height: fieldHeight)
            y += fieldHeight + rowGap
        } else {
            y += fieldHeight + Typography.spacing(4)
            timeLabelField.frame = NSRect(x: controlX, y: y, width: controlWidth, height: fieldHeight)
            y += fieldHeight + rowGap
        }

        // Duration
        durationRowLabel.font = Typography.sheetLabel
        durationRowLabel.frame = NSRect(
            x: padding,
            y: y + max(0, (fieldHeight - labelLineHeight) / 2),
            width: max(30, labelWidth - Typography.spacing(8)),
            height: labelLineHeight
        )
        durationField.font = Typography.editorField
        let durationWidth = min(
            controlWidth,
            max(
                Typography.spacing(64),
                ceil(Draw.textSize("1440", font: Typography.editorField).width) + Typography.spacing(20)
            )
        )
        durationField.frame = NSRect(x: controlX, y: y, width: durationWidth, height: fieldHeight)
        durationSuffix.font = Typography.sheetHint
        let suffixX = durationField.frame.maxX + Typography.spacing(6)
        let suffixWidth = controlX + controlWidth - suffixX
        if suffixWidth >= Typography.spacing(60) {
            let size = Draw.wrappedTextSize(
                durationSuffix.stringValue,
                font: Typography.sheetHint,
                width: suffixWidth
            )
            durationSuffix.frame = NSRect(
                x: suffixX,
                y: y + (fieldHeight - size.height) / 2,
                width: suffixWidth,
                height: size.height + 1
            )
            y += fieldHeight + rowGap
        } else {
            y += fieldHeight + Typography.spacing(4)
            let size = Draw.wrappedTextSize(
                durationSuffix.stringValue,
                font: Typography.sheetHint,
                width: controlWidth
            )
            durationSuffix.frame = NSRect(x: controlX, y: y, width: controlWidth, height: size.height + 2)
            y += size.height + 2 + rowGap
        }

        errorLabel.font = Typography.sheetHint
        let errorHeight = max(Typography.spacing(16), ceil(Typography.lineHeight(Typography.sheetHint)) + 2)
        errorLabel.frame = NSRect(x: padding, y: y, width: innerWidth, height: errorHeight)
        y += errorHeight + Typography.spacing(6)

        let buttonHeight = max(
            SheetStyle.buttonHeight,
            saveButton.intrinsicContentSize.height,
            cancelButton.intrinsicContentSize.height
        )
        let saveWidth = max(Typography.spacing(84), saveButton.intrinsicContentSize.width)
        let cancelWidth = max(Typography.spacing(68), cancelButton.intrinsicContentSize.width)
        saveButton.frame = NSRect(x: padding + innerWidth - saveWidth, y: y, width: saveWidth, height: buttonHeight)
        cancelButton.frame = NSRect(
            x: saveButton.frame.minX - Typography.spacing(8) - cancelWidth,
            y: y,
            width: cancelWidth,
            height: buttonHeight
        )
        y += buttonHeight + Typography.spacing(20)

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
