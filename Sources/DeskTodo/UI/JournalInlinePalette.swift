import AppKit
import DeskTodoCore

/// Inline action palette shown inside a log page (not a separate window) when
/// the user migrates/plans/moves an entry or adds it to a collection.
final class JournalInlinePalette: NSView {
    enum Action {
        case migrate
        case plan
        case move
        case addToCollection
        case assignEvent
    }

    let action: Action
    let entry: JournalEntry
    let collections: [JournalCollection]
    let eventOptions: [JournalEventOption]
    let assignedEventID: UUID?
    let referenceMonth: JournalMonth
    let defaultDate: LocalDate
    let calendar: Calendar
    let months: [JournalMonth]

    var onPickDate: ((LocalDate) -> Void)?
    var onPickMonthly: ((JournalMonth) -> Void)?
    var onPickFuture: ((JournalMonth) -> Void)?
    var onCompleteCollections: ((Set<UUID>) -> Void)?
    var onPickEvent: ((UUID?) -> Void)?
    var onCancel: (() -> Void)?
    var onLayoutRequest: (() -> Void)?

    private let titleLabel = JournalUI.wrappingLabel(font: Typography.sheetLabel, color: Palette.ink)
    private let hintLabel = JournalUI.wrappingLabel(font: Typography.sheetHint, color: Palette.inkSecondary)
    private let datePicker = NSDatePicker()
    private let monthPopup = SheetPopupButton(frame: .zero)
    private let dateButton: PillButton
    private let monthlyButton: PillButton
    private let futureButton: PillButton
    private let completeButton = PillButton(title: "完成", prominent: true)
    private let cancelButton = PillButton(title: "取消")
    private let emptyCollectionsLabel = JournalUI.wrappingLabel(
        "还没有合集，请到「合集」标签创建。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    private let unassignEventButton = PillButton(title: "不归属事件")
    private let emptyEventsLabel = JournalUI.wrappingLabel(
        "还没有事件可供归属；请先在日志中记录一条 ○ 事件。",
        font: Typography.sheetHint,
        color: Palette.inkTertiary
    )
    private var collectionButtons: [PillButton] = []
    private var eventButtons: [PillButton] = []
    private var selectedCollectionIDs: Set<UUID> = []
    private var outsideClickMonitor: Any?
    private var titleFrame: NSRect = .zero
    private var hintFrame: NSRect = .zero
    private(set) var requiredHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(
        action: Action,
        entry: JournalEntry,
        collections: [JournalCollection] = [],
        eventOptions: [JournalEventOption] = [],
        assignedEventID: UUID? = nil,
        referenceMonth: JournalMonth,
        defaultDate: LocalDate,
        calendar: Calendar = .weeklyPlan()
    ) {
        self.action = action
        self.entry = entry
        self.collections = collections
        self.eventOptions = eventOptions
        self.assignedEventID = assignedEventID
        self.referenceMonth = referenceMonth
        self.defaultDate = defaultDate
        self.calendar = calendar
        self.months = (0..<6).map { referenceMonth.adding(months: $0, calendar: calendar) }
        self.selectedCollectionIDs = Set(
            collections.filter { entry.collectionIds.contains($0.id) }.map(\.id)
        )
        switch action {
        case .migrate:
            dateButton = PillButton(title: "迁移到所选日期")
            monthlyButton = PillButton(title: "迁移到该月月日志")
            futureButton = PillButton(title: "迁移到该月未来日志")
        case .move:
            dateButton = PillButton(title: "移到所选日期")
            monthlyButton = PillButton(title: "移到该月月日志")
            futureButton = PillButton(title: "移到该月未来日志")
        case .plan:
            dateButton = PillButton(title: "迁移到所选日期")
            monthlyButton = PillButton(title: "迁移到该月月日志")
            futureButton = PillButton(title: "计划到未来日志")
        case .addToCollection:
            dateButton = PillButton(title: "迁移到所选日期")
            monthlyButton = PillButton(title: "迁移到该月月日志")
            futureButton = PillButton(title: "迁移到该月未来日志")
        case .assignEvent:
            dateButton = PillButton(title: "迁移到所选日期")
            monthlyButton = PillButton(title: "迁移到该月月日志")
            futureButton = PillButton(title: "迁移到该月未来日志")
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Typography.spacing(12)
        layer?.backgroundColor = Palette.accentSoft.withAlphaComponent(0.55).cgColor
        layer?.borderColor = Palette.accent.withAlphaComponent(0.35).cgColor
        layer?.borderWidth = 1

        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        addSubview(titleLabel)
        hintLabel.maximumNumberOfLines = 0
        hintLabel.lineBreakMode = .byWordWrapping
        addSubview(hintLabel)
        emptyCollectionsLabel.maximumNumberOfLines = 0
        emptyCollectionsLabel.lineBreakMode = .byWordWrapping
        addSubview(emptyCollectionsLabel)
        emptyEventsLabel.maximumNumberOfLines = 0
        emptyEventsLabel.lineBreakMode = .byWordWrapping
        emptyEventsLabel.isHidden = true
        addSubview(emptyEventsLabel)
        unassignEventButton.isHidden = true

        configureTitleAndHint()
        configureControls()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && action == .addToCollection {
            installOutsideClickMonitor()
        } else {
            removeOutsideClickMonitor()
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.action == .addToCollection, let window = self.window else {
                return event
            }
            guard event.window === window else { return event }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            if self.bounds.contains(localPoint) {
                return event
            }
            self.completePressed()
            return nil
        }
    }

    private func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    private func configureTitleAndHint() {
        let actionTitle: String
        switch action {
        case .migrate: actionTitle = "迁移未完成任务"
        case .plan: actionTitle = "计划到未来日志"
        case .move: actionTitle = "移动记录"
        case .addToCollection: actionTitle = "加入或移出合集"
        case .assignEvent: actionTitle = "归属事件"
        }
        titleLabel.stringValue = "\(actionTitle)：「\(entry.text)」"
        switch action {
        case .migrate, .move:
            hintLabel.stringValue = "选择目标日期，或按月份归入月日志 / 未来日志。"
            hintLabel.isHidden = false
        case .plan:
            hintLabel.stringValue = "选择未来日志的月份；原记录标记为已计划（<）并保留链接。"
            hintLabel.isHidden = false
        case .addToCollection:
            hintLabel.stringValue = "点击合集勾选或取消；点击「完成」或框外保存本次合集编辑。合集仅引用同一条记录，不会复制内容。"
            hintLabel.isHidden = false
        case .assignEvent:
            if let assignedEventID,
               let current = eventOptions.first(where: { $0.id == assignedEventID }) {
                hintLabel.stringValue = "当前归属：\(current.title)。选择其他事件可改归属，或选择「不归属事件」取消归属。"
            } else if eventOptions.isEmpty {
                hintLabel.stringValue = "还没有事件可供归属；请先在日志中记录一条 ○ 事件。"
            } else {
                hintLabel.stringValue = "选择一个事件，把这条任务归到它下面；也可以选择「不归属事件」。"
            }
            hintLabel.isHidden = false
        }
    }

    private func configureControls() {
        for button in [dateButton, monthlyButton, futureButton, unassignEventButton, completeButton, cancelButton] {
            button.appearance = NSAppearance(named: .aqua)
            button.target = self
            addSubview(button)
        }
        dateButton.action = #selector(datePressed)
        monthlyButton.action = #selector(monthlyPressed)
        futureButton.action = #selector(futurePressed)
        unassignEventButton.action = #selector(unassignEventPressed)
        completeButton.action = #selector(completePressed)
        cancelButton.action = #selector(cancelPressed)
        completeButton.isHidden = action != .addToCollection

        switch action {
        case .addToCollection:
            datePicker.isHidden = true
            monthPopup.isHidden = true
            dateButton.isHidden = true
            monthlyButton.isHidden = true
            futureButton.isHidden = true
            emptyEventsLabel.isHidden = true
            unassignEventButton.isHidden = true
            emptyCollectionsLabel.isHidden = !collections.isEmpty
            for (index, collection) in collections.enumerated() {
                let button = PillButton(title: collection.name)
                button.appearance = NSAppearance(named: .aqua)
                button.tag = index
                button.target = self
                button.action = #selector(collectionPressed(_:))
                updateCollectionButton(button, collection: collection)
                addSubview(button)
                collectionButtons.append(button)
            }
        case .assignEvent:
            datePicker.isHidden = true
            monthPopup.isHidden = true
            dateButton.isHidden = true
            monthlyButton.isHidden = true
            futureButton.isHidden = true
            emptyCollectionsLabel.isHidden = true
            emptyEventsLabel.isHidden = !eventOptions.isEmpty
            unassignEventButton.isHidden = eventOptions.isEmpty
            unassignEventButton.titleText = assignedEventID == nil ? "✓ 不归属事件" : "不归属事件"
            for (index, option) in eventOptions.enumerated() {
                let isCurrent = option.id == assignedEventID
                let button = PillButton(title: isCurrent ? "✓ \(option.title)" : option.title)
                button.appearance = NSAppearance(named: .aqua)
                button.tag = index
                button.target = self
                button.action = #selector(eventPressed(_:))
                addSubview(button)
                eventButtons.append(button)
            }
        case .migrate, .move, .plan:
            datePicker.datePickerStyle = .textFieldAndStepper
            datePicker.datePickerMode = .single
            datePicker.datePickerElements = [.yearMonthDay]
            datePicker.locale = Locale(identifier: "en_GB")
            datePicker.calendar = calendar
            datePicker.timeZone = calendar.timeZone
            datePicker.font = Typography.editorField
            datePicker.appearance = NSAppearance(named: .aqua)
            datePicker.dateValue = defaultDate.date(in: calendar)
            datePicker.setAccessibilityLabel("目标日期")
            datePicker.isHidden = action == .plan
            addSubview(datePicker)

            monthPopup.appearance = NSAppearance(named: .aqua)
            for (index, month) in months.enumerated() {
                monthPopup.addItem(withTitle: month.title)
                _ = index
            }
            monthPopup.selectItem(at: min(1, max(0, months.count - 1)))
            monthPopup.setAccessibilityLabel("目标月份")
            addSubview(monthPopup)
            dateButton.isHidden = action == .plan
            monthlyButton.isHidden = action == .plan
            futureButton.isHidden = false
            emptyCollectionsLabel.isHidden = true
            emptyEventsLabel.isHidden = true
            unassignEventButton.isHidden = true
        }
    }

    func applyTypographyChange() {
        titleLabel.font = Typography.sheetLabel
        hintLabel.font = Typography.sheetHint
        emptyCollectionsLabel.font = Typography.sheetHint
        datePicker.font = Typography.editorField
        for button in [dateButton, monthlyButton, futureButton, unassignEventButton, completeButton, cancelButton]
            + collectionButtons + eventButtons {
            button.invalidateIntrinsicContentSize()
        }
        monthPopup.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @discardableResult
    func updateLayout(width: CGFloat) -> CGFloat {
        let pad = Typography.spacing(12)
        let innerWidth = max(60, width - pad * 2)
        var y = pad

        titleLabel.font = Typography.sheetLabel
        let titleHeight = max(
            ceil(Typography.lineHeight(Typography.sheetLabel)) + 1,
            JournalUI.wrappedHeight(titleLabel.stringValue, font: Typography.sheetLabel, width: innerWidth)
        )
        titleFrame = NSRect(x: pad, y: y, width: innerWidth, height: titleHeight + 1)
        titleLabel.frame = titleFrame
        y = titleFrame.maxY + Typography.spacing(3)

        if !hintLabel.isHidden {
            hintLabel.font = Typography.sheetHint
            let height = max(
                ceil(Typography.lineHeight(Typography.sheetHint)) + 1,
                JournalUI.wrappedHeight(hintLabel.stringValue, font: Typography.sheetHint, width: innerWidth)
            )
            hintFrame = NSRect(x: pad, y: y, width: innerWidth, height: height + 1)
            hintLabel.frame = hintFrame
            y = hintFrame.maxY + Typography.spacing(8)
        }

        switch action {
        case .addToCollection:
            if collections.isEmpty {
                emptyCollectionsLabel.font = Typography.sheetHint
                let h = JournalUI.wrappedHeight(
                    emptyCollectionsLabel.stringValue,
                    font: Typography.sheetHint,
                    width: innerWidth
                )
                emptyCollectionsLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: h + 1)
                y += h + 1 + Typography.spacing(8)
            } else {
                y = JournalUI.flowButtons(
                    collectionButtons,
                    x: pad,
                    startY: y,
                    maxWidth: innerWidth
                ) + Typography.spacing(8)
            }
            y = JournalUI.flowButtons([completeButton, cancelButton], x: pad, startY: y, maxWidth: innerWidth)
        case .assignEvent:
            if eventOptions.isEmpty {
                emptyEventsLabel.font = Typography.sheetHint
                let h = JournalUI.wrappedHeight(
                    emptyEventsLabel.stringValue,
                    font: Typography.sheetHint,
                    width: innerWidth
                )
                emptyEventsLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: h + 1)
                y += h + 1 + Typography.spacing(8)
            } else {
                var buttons: [NSButton] = [unassignEventButton]
                buttons.append(contentsOf: eventButtons)
                y = JournalUI.flowButtons(buttons, x: pad, startY: y, maxWidth: innerWidth)
                    + Typography.spacing(8)
            }
            y = JournalUI.flowButtons([cancelButton], x: pad, startY: y, maxWidth: innerWidth)
        case .migrate, .move, .plan:
            if !datePicker.isHidden {
                let pickerHeight = max(
                    SheetPopupButton.fieldHeight,
                    ceil(datePicker.intrinsicContentSize.height)
                )
                let pickerWidth = min(
                    innerWidth,
                    max(Typography.spacing(140), ceil(datePicker.intrinsicContentSize.width))
                )
                let dateSize = dateButton.intrinsicContentSize
                let buttonWidth = min(innerWidth, max(Typography.spacing(60), dateSize.width))
                let buttonHeight = max(Typography.spacing(26), dateSize.height)
                let fitsInline = pickerWidth + Typography.spacing(8) + buttonWidth <= innerWidth + 0.5
                datePicker.frame = NSRect(
                    x: pad,
                    y: y,
                    width: fitsInline ? pickerWidth : innerWidth,
                    height: pickerHeight
                )
                if fitsInline {
                    dateButton.frame = NSRect(
                        x: datePicker.frame.maxX + Typography.spacing(8),
                        y: y + ((pickerHeight - buttonHeight) / 2).rounded(),
                        width: buttonWidth,
                        height: buttonHeight
                    )
                    y = datePicker.frame.maxY + Typography.spacing(8)
                } else {
                    y = datePicker.frame.maxY + Typography.spacing(6)
                    dateButton.frame = NSRect(x: pad, y: y, width: buttonWidth, height: buttonHeight)
                    y += buttonHeight + Typography.spacing(8)
                }
            }
            let popupWidth = min(
                innerWidth,
                max(Typography.spacing(110), ceil(monthPopup.intrinsicContentSize.width))
            )
            monthPopup.frame = NSRect(
                x: pad,
                y: y,
                width: popupWidth,
                height: SheetPopupButton.fieldHeight
            )
            y = monthPopup.frame.maxY + Typography.spacing(8)
            var monthButtons: [NSButton] = []
            if !monthlyButton.isHidden { monthButtons.append(monthlyButton) }
            if !futureButton.isHidden { monthButtons.append(futureButton) }
            monthButtons.append(cancelButton)
            y = JournalUI.flowButtons(monthButtons, x: pad, startY: y, maxWidth: innerWidth)
        }
        requiredHeight = y + pad
        if abs(frame.height - requiredHeight) > 0.5 || abs(frame.width - width) > 0.5 {
            frame = NSRect(x: frame.minX, y: frame.minY, width: width, height: requiredHeight)
        }
        return requiredHeight
    }

    var selectedMonth: JournalMonth {
        let index = monthPopup.indexOfSelectedItem
        guard months.indices.contains(index) else { return months.first ?? referenceMonth }
        return months[index]
    }

    @objc private func datePressed() {
        let date = LocalDate(date: datePicker.dateValue, calendar: calendar)
        onPickDate?(date)
    }

    @objc private func monthlyPressed() {
        onPickMonthly?(selectedMonth)
    }

    @objc private func futurePressed() {
        onPickFuture?(selectedMonth)
    }

    @objc private func collectionPressed(_ sender: NSButton) {
        guard collections.indices.contains(sender.tag) else { return }
        let collection = collections[sender.tag]
        if selectedCollectionIDs.contains(collection.id) {
            selectedCollectionIDs.remove(collection.id)
        } else {
            selectedCollectionIDs.insert(collection.id)
        }
        if let button = sender as? PillButton {
            updateCollectionButton(button, collection: collection)
        }
        onLayoutRequest?()
    }

    private func updateCollectionButton(_ button: PillButton, collection: JournalCollection) {
        let isSelected = selectedCollectionIDs.contains(collection.id)
        button.titleText = isSelected ? "✓ \(collection.name)" : collection.name
        button.toolTip = isSelected
            ? "移出合集：\(collection.name)"
            : "加入合集：\(collection.name)"
    }

    @objc private func completePressed() {
        onCompleteCollections?(selectedCollectionIDs)
    }

    @objc private func unassignEventPressed() {
        onPickEvent?(nil)
    }

    @objc private func eventPressed(_ sender: NSButton) {
        guard eventOptions.indices.contains(sender.tag) else { return }
        onPickEvent?(eventOptions[sender.tag].id)
    }

    @objc private func cancelPressed() {
        onCancel?()
    }

    // MARK: - Debug hooks

    var debugDatePicker: NSDatePicker { datePicker }
    var debugMonthPopup: SheetPopupButton { monthPopup }
    var debugDateButton: NSButton { dateButton }
    var debugMonthlyButton: NSButton { monthlyButton }
    var debugFutureButton: NSButton { futureButton }
    var debugCompleteButton: NSButton { completeButton }
    var debugCancelButton: NSButton { cancelButton }
    var debugCollectionButtons: [NSButton] { collectionButtons }
    var debugSelectedCollectionIDs: Set<UUID> { selectedCollectionIDs }
    var debugHasOutsideClickMonitor: Bool { outsideClickMonitor != nil }
    func debugSimulateOutsideClick() {
        guard action == .addToCollection else { return }
        completePressed()
    }
    var debugUnassignEventButton: NSButton { unassignEventButton }
    var debugEventButtons: [NSButton] { eventButtons }
    var debugEmptyEventsLabel: NSTextField { emptyEventsLabel }
    var debugTitleLabel: NSTextField { titleLabel }
    var debugHintLabel: NSTextField { hintLabel }
    var debugEmptyCollectionsLabel: NSTextField { emptyCollectionsLabel }
}
