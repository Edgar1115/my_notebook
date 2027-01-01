import AppKit
import DeskTodoCore

final class SelfTestRunner {
    private let panel: TodoPanel
    private let rootView: RootView
    private let store: BulletJournalStore
    private let dataDirectory: URL
    private let appDelegate: AppDelegate
    private let calendar = Calendar.weeklyPlan()
    private var passed = 0
    private var failures: [String] = []

    init(
        panel: TodoPanel,
        rootView: RootView,
        store: BulletJournalStore,
        dataDirectory: URL,
        appDelegate: AppDelegate
    ) {
        self.panel = panel
        self.rootView = rootView
        self.store = store
        self.dataDirectory = dataDirectory
        self.appDelegate = appDelegate
    }

    private var today: LocalDate { store.today }

    private var journal: JournalView { rootView.journalView! }

    func run() -> Int32 {
        checkWindowAndInitialPage()
        checkDailyRapidLoggingAndActions()
        checkDailyMigrationAndReflectionsAndScroll()
        checkReflectionWheelPassThrough()
        checkMonthlyLog()
        checkFutureLog()
        checkCollections()
        checkCollectionSelectionOnMonthlyAndFuture()
        checkInlineCollectionCreation()
        checkTaskEventAssignment()
        checkInlinePaletteNearRows()
        checkIndex()
        checkFailedReflections()
        checkMigrationDisplay()
        checkWriteProtectionUI()
        checkShortcutsAppearanceAndPin()
        checkAdaptiveLayouts()
        print("")
        if failures.isEmpty {
            print("通过 \(passed) 项检查。")
            return 0
        }
        print("\(passed) 项通过，\(failures.count) 项失败：")
        for failure in failures {
            print("  ✗ \(failure)")
        }
        return 1
    }

    private func expect(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
            print("  ✓ \(message)")
        } else {
            failures.append(message)
            print("  ✗ \(message)")
        }
    }

    private func active(_ button: NSButton) -> Bool {
        (button as? PillButton)?.isActivePage ?? false
    }

    private func layoutNow() {
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
    }

    // MARK: - Layout verification helpers

    private func deepLayoutIssue(in view: NSView, path: String) -> String? {
        guard !view.isHidden else { return nil }
        let bounds = view.bounds
        if bounds.width < 1 || bounds.height < 1 {
            return "\(path) 尺寸为空 \(bounds.size)"
        }
        var visible: [NSView] = []
        for sub in view.subviews where !sub.isHidden {
            let f = sub.frame
            if f.width <= 0.5 || f.height <= 0.5 {
                return "\(path).\(type(of: sub)) 尺寸为空 \(f)"
            }
            if f.minX < -1 || f.maxX > bounds.width + 1 || f.minY < -1 || f.maxY > bounds.height + 1 {
                return "\(path).\(type(of: sub)) 超出父视图 \(f) / \(bounds.size)"
            }
            visible.append(sub)
        }
        for i in visible.indices {
            for j in visible.indices where j > i {
                let a = visible[i].frame
                let b = visible[j].frame
                let overlap = a.intersection(b)
                if overlap.width > 0.75 && overlap.height > 0.75 {
                    return "\(path).\(type(of: visible[i])) \(a) 与 \(type(of: visible[j])) \(b) 重叠"
                }
            }
        }
        for sub in visible {
            if let button = sub as? NSButton {
                let intrinsic = button.intrinsicContentSize
                if intrinsic.height > 0, button.frame.height + 0.5 < intrinsic.height {
                    return "\(path).\(type(of: button)) 高度不足 \(button.frame.height) < \(intrinsic.height)"
                }
                if intrinsic.width > 0,
                   intrinsic.width <= bounds.width + 0.5,
                   button.frame.width + 0.5 < intrinsic.width {
                    return "\(path).\(type(of: button)) 宽度不足 \(button.frame.width) < \(intrinsic.width)"
                }
            }
            if let label = sub as? NSTextField, !label.isEditable, !label.stringValue.isEmpty,
               label.maximumNumberOfLines == 0 {
                let attributed = label.attributedStringValue
                let rect = attributed.boundingRect(
                    with: NSSize(
                        width: max(20, label.frame.width - Typography.spacing(4)),
                        height: .greatestFiniteMagnitude
                    ),
                    options: [.usesLineFragmentOrigin, .usesFontLeading]
                )
                if ceil(rect.height) > label.frame.height + 1.5 {
                    return "\(path).\(type(of: label))「\(label.stringValue.prefix(12))」文字高度不足 \(label.frame.height) < \(ceil(rect.height))"
                }
            }
            if sub is NSControl || sub is NSScrollView || sub is NSClipView || sub is NSTextView {
                continue
            }
            if let issue = deepLayoutIssue(in: sub, path: "\(path).\(type(of: sub))") {
                return issue
            }
        }
        return nil
    }

    private func pageLayoutIssue() -> String? {
        guard let document = rootView.debugScrollView.documentView else { return "找不到当前文档视图" }
        let viewport = rootView.debugScrollView.contentSize
        if viewport.width < 100 || viewport.height < 100 {
            return "滚动视口过小 \(viewport)"
        }
        if abs(document.frame.width - viewport.width) > 1 {
            return "文档宽度未贴合滚动区 \(document.frame.width) / \(viewport.width)"
        }
        if document.frame.height + 0.5 < viewport.height {
            return "文档高度小于视口 \(document.frame.height) < \(viewport.height)"
        }
        if let rootIssue = deepLayoutIssue(in: rootView, path: "Root") {
            return rootIssue
        }
        if let issue = deepLayoutIssue(in: document, path: "\(type(of: document))") {
            return issue
        }
        return nil
    }

    private func expectPageLayoutOK(_ message: String) {
        layoutNow()
        if let issue = pageLayoutIssue() {
            expect(false, "\(message)（\(issue)）")
        } else {
            expect(true, message)
        }
    }

    private func submit(_ bar: JournalEntryInputBar, _ text: String) -> Bool {
        bar.textField.stringValue = text
        return bar.debugSubmit()
    }

    private func fire(_ control: NSControl) {
        if let action = control.action {
            _ = control.sendAction(action, to: control.target)
        }
    }

    private func userEdit(_ editor: JournalReflectionEditor, _ text: String) {
        editor.string = text
        editor.onTextChange?()
    }

    private func row(in rows: [JournalEntryRowView], title: String) -> JournalEntryRowView? {
        rows.first(where: { $0.entry.text == title })
    }

    private func scrollDocumentY() -> CGFloat {
        rootView.debugScrollView.contentView.bounds.origin.y
    }

    private func setScrollDocumentY(_ y: CGFloat) {
        layoutNow()
        let scroll = rootView.debugScrollView
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height)
        let target = min(max(0, y), maxY)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: - Initial window and navigation

    private func checkWindowAndInitialPage() {
        layoutNow()
        expect(
            panel.frame.size == WindowGeometry.defaultSize,
            "首次启动使用默认卡片尺寸 \(Int(WindowGeometry.defaultSize.width))×\(Int(WindowGeometry.defaultSize.height))"
        )
        expect(
            NSApp.activationPolicy() == .regular
                && panel.styleMask.contains(.nonactivatingPanel) == false
                && panel.canBecomeKey
                && panel.canBecomeMain
                && panel.collectionBehavior.contains(.stationary) == false
                && panel.collectionBehavior.contains(.ignoresCycle) == false,
            "以普通 macOS 应用窗口运行，显示在 Dock 与 ⌘Tab，参与窗口循环"
        )
        expect(
            TodoPanel.level(pinned: false) == .normal && panel.level == .normal,
            "默认使用普通窗口层级，不再贴在桌面层"
        )
        expect(
            TodoPanel.level(pinned: true) == .floating && panel.hidesOnDeactivate == false,
            "置顶模式使用悬浮层级，失焦时窗口保持可见"
        )
        expect(
            rootView.debugActiveTab == .journal
                && rootView.debugActiveDocument === rootView.journalView
                && journal.debugMode == .daily
                && active(journal.debugDailyButton)
                && !active(journal.debugMonthlyButton)
                && rootView.debugJournalTabButton.isSelected
                && !rootView.debugCollectionsTabButton.isSelected,
            "启动后显示日志·日记，顶部「日志」和「日记」按钮高亮"
        )
        expectPageLayoutOK("初始日记在主窗口共享滚动区布局不重叠不溢出")
        expect(
            FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent("journal.json").path),
            "启动时创建独立的 journal.json 数据文件"
        )
    }

    // MARK: - Daily log rapid logging and row actions

    private func checkDailyRapidLoggingAndActions() {
        guard let daily = journal.debugDailyView else {
            expect(false, "找不到日记视图")
            return
        }
        let panel = daily.debugRapidPanel
        expect(daily.date == today, "日记默认显示今天")
        expect(daily.debugDateTitleLabel.stringValue.contains(JournalDateFormat.longDate(today)), "日期标题显示完整日期与星期")
        let inputBar = panel.debugInputBar
        let inputField = inputBar.debugTextField
        expect(
            abs(inputField.frame.height - ceil(Typography.lineHeight(Typography.input))) <= 0.5
                && abs(inputField.frame.midY - inputBar.bounds.midY) <= 0.5,
            "快速记录输入文字在输入框内上下居中"
        )
        expect(
            !panel.debugRecordDateLabel.isHidden
                && !panel.debugRecordDatePicker.isHidden
                && panel.debugRecordDateForSubmission == today
                && !panel.debugCollectionPicker.isHidden
                && panel.debugCollectionPicker.debugPopup.itemTitles == ["不加入合集"]
                && panel.selectedCollectionID == nil,
            "日记默认任务显示记录日期（当天）与可选合集选择器（默认不加入）"
        )

        let accepted = submit(panel.debugInputBar, "  买咖啡  豆 ")
        expect(
            accepted
                && panel.debugInputBar.debugTextField.stringValue.isEmpty
                && store.dailyEntries(on: today).map(\.text) == ["买咖啡 豆"]
                && store.dailyEntries(on: today).first?.kind == .task
                && store.dailyEntries(on: today).first?.state == .open,
            "快速记录默认添加任务并规范空白、清空输入框"
        )
        expect(submit(panel.debugInputBar, "○ 团队会议"), "快速记录 ○ 前缀添加事件")
        expect(submit(panel.debugInputBar, "– 灵感 记录"), "快速记录 – 前缀添加笔记")
        expect(
            store.dailyEntries(on: today).suffix(2).map(\.kind) == [.event, .note],
            "前缀解析为事件与笔记类型"
        )

        expect(
            panel.debugKindHintLabel.stringValue.hasPrefix("任务：")
                && panel.debugKindHintLabel.isHidden == false,
            "默认选中任务时显示任务类型的简短说明"
        )
        panel.kindButtons[1].performClick(nil)
        expect(
            panel.selectedKind == .event
                && active(panel.kindButtons[1])
                && panel.debugKindHintLabel.stringValue.hasPrefix("事件：")
                && !panel.debugRecordDatePicker.isHidden
                && panel.debugRecordDateForSubmission == today
                && panel.debugEventPicker.isHidden
                && panel.debugSelectedEventID == nil,
            "切换事件后高亮按钮、更新事件说明、保留记录日期并隐藏归属事件选择器"
        )
        let eventDateFrame = panel.debugRecordDatePicker.frame
        let eventCollectionFrame = panel.debugCollectionPicker.frame
        let eventPanelHeight = panel.frame.height
        expect(
            eventDateFrame.height > 0 && eventCollectionFrame.height > 0,
            "事件状态记录日期与合集选择器均有有效布局"
        )
        expect(submit(panel.debugInputBar, "无符号事件"), "选择事件类型后无前缀也可记录事件")
        expect(store.dailyEntries(on: today).last?.kind == .event, "无前缀事件保存为事件")
        panel.kindButtons[2].performClick(nil)
        expect(
            panel.selectedKind == .note
                && panel.debugKindHintLabel.stringValue.hasPrefix("笔记：")
                && panel.debugRecordDatePicker.isHidden
                && panel.debugRecordDateLabel.isHidden
                && panel.debugRecordDateForSubmission == nil
                && !panel.debugCollectionPicker.isHidden
                && panel.debugEventPicker.isHidden
                && panel.debugCollectionPicker.frame.minX == 0
                && panel.debugCollectionPicker.frame != eventCollectionFrame,
            "切换笔记后隐藏记录日期与归属事件并立即重排合集选择器，不保留旧位置"
        )
        expect(submit(panel.debugInputBar, "• 显式任务"), "文本前缀优先于当前选中的笔记类型")
        expect(store.dailyEntries(on: today).last?.kind == .task, "显式 • 前缀记录为任务")
        panel.kindButtons[0].performClick(nil)
        expect(
            panel.selectedKind == .task
                && panel.debugKindHintLabel.stringValue.hasPrefix("任务：")
                && !panel.debugRecordDatePicker.isHidden
                && panel.debugRecordDateForSubmission == today
                && panel.debugRecordDatePicker.frame.height > 0
                && panel.debugCollectionPicker.frame == eventCollectionFrame
                && !panel.debugEventPicker.isHidden
                && panel.debugEventPicker.frame.height > 0
                && panel.frame.height >= eventPanelHeight,
            "从笔记切回任务时立即恢复记录日期与合集选择器并显示归属事件选择器"
        )

        let beforeBlank = store.entries.count
        expect(!submit(panel.debugInputBar, "   "), "空白快速记录被拒绝")
        expect(store.entries.count == beforeBlank, "空白输入不会创建记录")
        panel.debugInputBar.textField.stringValue = ""

        layoutNow()
        expect(daily.debugRows.count == store.dailyEntries(on: today).count, "日记行数与数据一致")
        expect(
            daily.debugRows.map(\.entry.text) == store.dailyEntries(on: today).map(\.text),
            "日记保持快速记录的原始顺序"
        )
        expectPageLayoutOK("日记含多种条目和嵌套行布局无重叠无溢出")

        if let titleLabel = daily.debugRows.first?.debugTextLabel {
            _ = self.panel.makeFirstResponder(titleLabel)
            let isFirstResponder = self.panel.firstResponder === titleLabel
            expect(
                !titleLabel.isSelectable
                    && !titleLabel.isEditable
                    && !titleLabel.acceptsFirstResponder
                    && !isFirstResponder
                    && titleLabel.stringValue.isEmpty == false,
                "点击记录标题不会进入可选择/编辑状态，标题文字保持显示"
            )
        } else {
            expect(false, "找不到记录标题控件")
        }
        if let detailLabel = daily.debugRows.first?.debugDetailLabel {
            expect(
                !detailLabel.isSelectable && !detailLabel.isEditable && detailLabel.refusesFirstResponder,
                "记录详情文字同样不可选中，点击不会影响标题显示"
            )
        }

        // Complete / reopen / cancel / reopen.
        if let taskRow = row(in: daily.debugRows, title: "买咖啡 豆") {
            taskRow.debugCompleteButton.performClick(nil)
            expect(store.dailyEntries(on: today).first?.state == .completed, "点击完成将任务标记为已完成（×）")
            layoutNow()
            if let completedRow = row(in: daily.debugRows, title: "买咖啡 豆") {
                expect(completedRow.entry.state == .completed && completedRow.debugReopenButton.isHidden == false, "已完成任务行保留并显示重开按钮")
                completedRow.debugCancelButton.performClick(nil)
                expect(store.dailyEntries(on: today).first?.state == .completed, "已完成任务不能直接取消")
                completedRow.debugReopenButton.performClick(nil)
                expect(store.dailyEntries(on: today).first?.state == .open, "点击重开恢复任务为未完成")
            } else {
                expect(false, "完成后找不到任务行")
            }
        } else {
            expect(false, "找不到新建任务行")
        }
        layoutNow()
        if let openRow = row(in: daily.debugRows, title: "买咖啡 豆") {
            openRow.debugCancelButton.performClick(nil)
            expect(store.dailyEntries(on: today).first?.state == .cancelled, "点击取消将任务标记为已取消（~）")
            layoutNow()
            if let cancelledRow = row(in: daily.debugRows, title: "买咖啡 豆") {
                cancelledRow.debugReopenButton.performClick(nil)
                expect(store.dailyEntries(on: today).first?.state == .open, "已取消任务可恢复为未完成")
            }
        }

        // Inline editing: click title directly, ✓ commits, ×/blank cancels,
        // and the card height must not shrink while editing.
        layoutNow()
        if let editRow = row(in: daily.debugRows, title: "买咖啡 豆") {
            let normalHeight = editRow.frame.height
            let editButtonPresent = editRow.debugVisibleButtons.contains(where: {
                ($0 as? PillButton)?.titleText == "编辑"
            })
            expect(
                editRow.debugTitleHasClickGesture && !editButtonPresent,
                "条目行移除「编辑」按钮并启用点击标题直接编辑"
            )
            editRow.debugClickTitle()
            layoutNow()
            let editingLabelFont = editRow.debugTextLabel.attributedStringValue
                .attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            let editingStateOK = editRow.debugIsEditing
                && !editRow.debugEditField.isHidden
                && !editRow.debugConfirmEditButton.isHidden
                && !editRow.debugCancelEditButton.isHidden
                && editRow.debugConfirmEditButton.frame.width > 0
                && editRow.debugCancelEditButton.frame.width > 0
                && editRow.debugCancelEditButton.frame.minX > editRow.debugEditField.frame.maxX - 1
                && editRow.debugConfirmEditButton.frame.minX > editRow.debugCancelEditButton.frame.minX
                && editRow.debugVisibleButtons.allSatisfy {
                    !$0.isHidden && $0.frame.width > 0 && $0.frame.height > 0
                }
                && !editRow.debugCompleteButton.isHidden
                && editingLabelFont != nil
                && editRow.debugEditField.font == editingLabelFont
                && editRow.debugHasOutsideClickMonitor
                && abs(editRow.frame.height - normalHeight) <= 0.5
            expect(
                editingStateOK,
                "点击标题进入编辑，字体、操作按钮行与任务框高度均保持不变，最右侧显示叉/勾按钮"
            )
            expectPageLayoutOK("标题编辑状态含叉/勾按钮布局不重叠不溢出")
            editRow.debugEditField.stringValue = "  买 咖啡豆  "
            editRow.debugConfirmEditButton.performClick(nil)
            layoutNow()
            expect(
                store.dailyEntries(on: today).contains(where: { $0.text == "买 咖啡豆" })
                    && !editRow.debugHasOutsideClickMonitor,
                "点击勾确认名称修改并规范空白"
            )
        } else {
            expect(false, "找不到可编辑行")
        }
        layoutNow()
        if let blankEditRow = row(in: daily.debugRows, title: "买 咖啡豆") {
            let countBefore = store.entries.count
            blankEditRow.debugClickTitle()
            layoutNow()
            blankEditRow.debugEditField.stringValue = "   "
            blankEditRow.debugConfirmEditButton.performClick(nil)
            layoutNow()
            expect(
                !blankEditRow.debugIsEditing
                    && !blankEditRow.debugHasOutsideClickMonitor
                    && store.entry(id: blankEditRow.entry.id)?.text == "买 咖啡豆"
                    && store.entries.count == countBefore,
                "空白名称点勾不会覆盖原文"
            )
        }
        layoutNow()
        if let cancelEditRow = row(in: daily.debugRows, title: "买 咖啡豆") {
            let normalHeight = cancelEditRow.frame.height
            cancelEditRow.debugClickTitle()
            layoutNow()
            cancelEditRow.debugEditField.stringValue = "不应保存的新名字"
            cancelEditRow.debugCancelEditButton.performClick(nil)
            layoutNow()
            expect(
                !cancelEditRow.debugIsEditing
                    && !cancelEditRow.debugHasOutsideClickMonitor
                    && store.dailyEntries(on: today).contains(where: { $0.text == "买 咖啡豆" })
                    && !store.entries.contains(where: { $0.text == "不应保存的新名字" })
                    && abs(cancelEditRow.frame.height - normalHeight) <= 0.5
                    && cancelEditRow.debugConfirmEditButton.isHidden
                    && cancelEditRow.debugCancelEditButton.isHidden,
                "点击叉取消名称修改并保留原文，任务框高度恢复不变"
            )
            expectPageLayoutOK("取消名称编辑后日记布局正常")
        } else {
            expect(false, "取消编辑测试找不到目标行")
        }

        // Clicking outside the title edit box commits valid text and exits;
        // clicks inside the field keep editing, and blank restores the original.
        layoutNow()
        if let outsideEditRow = row(in: daily.debugRows, title: "买 咖啡豆") {
            outsideEditRow.debugClickTitle()
            layoutNow()
            outsideEditRow.debugEditField.stringValue = "买 咖啡豆 框外保存"
            outsideEditRow.debugSimulateEditingClick(
                atLocalPoint: NSPoint(
                    x: outsideEditRow.debugEditField.frame.midX,
                    y: outsideEditRow.debugEditField.frame.midY
                )
            )
            expect(
                outsideEditRow.debugIsEditing && outsideEditRow.debugHasOutsideClickMonitor,
                "点击标题编辑框内仍保持编辑状态"
            )
            outsideEditRow.debugSimulateEditingClick(
                atLocalPoint: NSPoint(x: -10, y: -10)
            )
            layoutNow()
            expect(
                !outsideEditRow.debugIsEditing
                    && !outsideEditRow.debugHasOutsideClickMonitor
                    && store.entry(id: outsideEditRow.entry.id)?.text == "买 咖啡豆 框外保存",
                "点击标题编辑框外直接退出编辑并保存有效修改"
            )
            layoutNow()
            if let outsideBlankRow = row(in: daily.debugRows, title: "买 咖啡豆 框外保存") {
                outsideBlankRow.debugClickTitle()
                layoutNow()
                outsideBlankRow.debugEditField.stringValue = "   "
                outsideBlankRow.debugSimulateEditingClick(
                    atLocalPoint: NSPoint(x: -10, y: -10)
                )
                layoutNow()
                expect(
                    !outsideBlankRow.debugIsEditing
                        && !outsideBlankRow.debugHasOutsideClickMonitor
                        && store.entry(id: outsideBlankRow.entry.id)?.text == "买 咖啡豆 框外保存",
                    "点击编辑框外退出时空白内容不会覆盖原文"
                )
            } else {
                expect(false, "点击框外退出测试找不到修改后的行")
            }
            layoutNow()
            if let restoreRow = row(in: daily.debugRows, title: "买 咖啡豆 框外保存") {
                restoreRow.debugClickTitle()
                layoutNow()
                restoreRow.debugEditField.stringValue = "买 咖啡豆"
                restoreRow.debugSimulateEditingClick(
                    atLocalPoint: NSPoint(x: -10, y: -10)
                )
                layoutNow()
                expect(
                    store.entry(id: restoreRow.entry.id)?.text == "买 咖啡豆",
                    "点击框外退出测试后恢复原文"
                )
            } else {
                expect(false, "点击框外退出测试找不到待恢复行")
            }
        } else {
            expect(false, "点击框外退出编辑测试找不到目标行")
        }

        // Delete confirmation.
        _ = submit(panel.debugInputBar, "待删除任务")
        layoutNow()
        if let deleteRow = row(in: daily.debugRows, title: "待删除任务") {
            var asked = 0
            var allow = false
            daily.confirmDelete = { _ in
                asked += 1
                return allow
            }
            deleteRow.debugDeleteButton.performClick(nil)
            expect(asked == 1 && store.entries.contains(where: { $0.id == deleteRow.entry.id }), "删除记录前要求确认，取消则保留")
            allow = true
            deleteRow.debugDeleteButton.performClick(nil)
            expect(asked == 2 && !store.entries.contains(where: { $0.id == deleteRow.entry.id }), "确认后删除记录")
            daily.confirmDelete = nil
        } else {
            expect(false, "找不到待删除任务")
        }

        // Collection palette with no collections yet.
        layoutNow()
        if let collectionRow = row(in: daily.debugRows, title: "显式任务") {
            collectionRow.debugCollectionButton.performClick(nil)
            expect(
                daily.debugPalette?.action == .addToCollection
                    && daily.debugPalette?.debugEmptyCollectionsLabel.isHidden == false
                    && daily.debugPalette?.debugCollectionButtons.isEmpty == true,
                "还没有合集时点击合集显示内联提示而不是弹窗"
            )
            expectPageLayoutOK("加入合集内联面板布局不重叠不溢出")
            daily.debugPalette?.debugCancelButton.performClick(nil)
            expect(daily.debugPalette == nil, "取消后关闭内联操作面板")
        } else {
            expect(false, "找不到用于合集面板的任务")
        }

        // Record-date selection: tasks/events can be logged to another day;
        // notes stay on the current daily page and hide the date control.
        let tomorrow = today.adding(days: 1, calendar: calendar)
        let datePicker = panel.debugRecordDatePicker
        datePicker.dateValue = tomorrow.date(in: calendar)
        fire(datePicker)
        expect(
            panel.debugRecordDateForSubmission == tomorrow
                && panel.selectedRecordDate == tomorrow,
            "修改记录日期后任务将写入所选日期"
        )
        let todayCountBefore = store.dailyEntries(on: today).count
        let tomorrowCountBefore = store.dailyEntries(on: tomorrow).count
        expect(submit(panel.debugInputBar, "明天的任务"), "按所选记录日期提交任务成功并清空输入")
        let loggedTomorrow = store.dailyEntries(on: tomorrow).last
        expect(
            loggedTomorrow?.text == "明天的任务"
                && loggedTomorrow?.location == .daily(tomorrow)
                && loggedTomorrow?.collectionIds.isEmpty == true
                && store.dailyEntries(on: today).count == todayCountBefore
                && store.dailyEntries(on: tomorrow).count == tomorrowCountBefore + 1
                && daily.debugFeedbackLabel.stringValue.contains(JournalDateFormat.longDate(tomorrow)),
            "记录日期选择把任务写入目标日记并提示记录去向，不误写到当前日"
        )
        panel.kindButtons[2].performClick(nil)
        expect(
            panel.debugRecordDatePicker.isHidden && panel.debugRecordDateForSubmission == nil,
            "笔记不显示记录日期，提交时使用当前日记"
        )
        expect(submit(panel.debugInputBar, "今天随手记"), "选择笔记时提交仍成功")
        expect(
            store.dailyEntries(on: today).last?.text == "今天随手记"
                && store.dailyEntries(on: today).last?.kind == .note
                && store.dailyEntries(on: tomorrow).contains(where: { $0.text == "今天随手记" }) == false,
            "笔记写入当前日记而不是此前选择的日期"
        )
        panel.kindButtons[0].performClick(nil)
        datePicker.dateValue = today.date(in: calendar)
        fire(datePicker)
        expect(
            !panel.debugRecordDatePicker.isHidden && panel.debugRecordDateForSubmission == today,
            "切回任务并把记录日期改回当天"
        )
        layoutNow()
        expectPageLayoutOK("含记录日期与合集选择器的日记布局不重叠不溢出")
    }

    // MARK: - Migration, reflection drafts and scroll restoration

    private func checkDailyMigrationAndReflectionsAndScroll() {
        guard let daily = journal.debugDailyView else { return }
        let tomorrow = today.adding(days: 1, calendar: calendar)
        _ = submit(daily.debugRapidPanel.debugInputBar, "迁移测试")
        layoutNow()

        guard let migrateRow = row(in: daily.debugRows, title: "迁移测试") else {
            expect(false, "找不到迁移测试任务行")
            return
        }
        migrateRow.debugMigrateButton.performClick(nil)
        expect(
            daily.debugPalette?.action == .migrate
                && daily.debugPalette?.debugDatePicker.isHidden == false,
            "点击迁移显示内联目标日期/月日志/未来日志选择面板"
        )
        expectPageLayoutOK("迁移选择面板布局不重叠不溢出")
        daily.debugPalette?.debugDatePicker.dateValue = tomorrow.date(in: calendar)
        daily.debugPalette?.debugDateButton.performClick(nil)
        layoutNow()
        let source = store.entry(id: migrateRow.entry.id)
        let migratedTarget = source?.migratedToId.flatMap { store.entry(id: $0) }
        expect(
            source?.state == .migrated
                && migratedTarget?.location == .daily(tomorrow)
                && migratedTarget?.state == .open
                && migratedTarget?.migratedFromId == source?.id
                && daily.debugPalette == nil,
            "迁移到所选日期：原任务保留为已迁移并生成关联的新任务"
        )

        daily.debugNextButton.performClick(nil)
        layoutNow()
        expect(daily.date == tomorrow, "点击后一天切换到目标日期并保留数据")
        guard let nextTargetRow = row(in: daily.debugRows, title: "迁移测试") else {
            expect(false, "目标日期找不到迁移生成的任务")
            return
        }
        expect(
            nextTargetRow.entry.migratedFromId == source?.id
                && nextTargetRow.debugDetailLabel.stringValue.contains("来自"),
            "目标行显示来自原日期的迁移关联"
        )
        let targetID = nextTargetRow.entry.id
        nextTargetRow.debugPlanButton.performClick(nil)
        expect(
            daily.debugPalette?.action == .plan
                && daily.debugPalette?.debugDateButton.isHidden == true
                && daily.debugPalette?.debugMonthlyButton.isHidden == true
                && daily.debugPalette?.debugFutureButton.isHidden == false,
            "点击计划仅显示未来日志月份选择"
        )
        let plannedMonth = daily.debugPalette?.selectedMonth
        daily.debugPalette?.debugFutureButton.performClick(nil)
        layoutNow()
        let scheduledSource = store.entry(id: targetID)
        let futureTarget = scheduledSource?.migratedToId.flatMap { store.entry(id: $0) }
        expect(
            scheduledSource?.state == .scheduled
                && futureTarget?.location == .future(plannedMonth ?? JournalMonth(date: today))
                && daily.debugPalette == nil,
            "计划到未来日志：原任务标记为已计划（<）并生成未来日志条目"
        )
        expectPageLayoutOK("目标日期日记布局正常")

        daily.debugTodayButton.performClick(nil)
        layoutNow()
        expect(daily.date == today, "点击今天返回当天日记")

        // Ensure daily content is tall enough to test scroll positions.
        for index in 0..<6 {
            _ = submit(daily.debugRapidPanel.debugInputBar, "滚动记录 \(index) 一条较长的快速记录，用来确认换行与滚动位置恢复")
        }
        layoutNow()
        let dailyMaxScroll = max(0, (rootView.debugScrollView.documentView?.frame.height ?? 0) - rootView.debugScrollView.contentSize.height)
        expect(dailyMaxScroll > 80, "日记内容超过窗口高度时可滚动")
        setScrollDocumentY(96)
        let savedDailyY = scrollDocumentY()
        expect(savedDailyY > 4, "可将日记滚动到中间位置")

        // Daily draft survives mode switching, tab switching and date switching.
        userEdit(daily.debugReflectionEditor, "未保存的今日反思")
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        expect(
            journal.debugMode == .monthly
                && active(journal.debugMonthlyButton)
                && !active(journal.debugDailyButton)
                && journal.debugDailyView?.isHidden == true
                && journal.debugMonthlyView?.isHidden == false,
            "点击月日志在主窗口共享滚动区切换并高亮当前子页面"
        )
        expectPageLayoutOK("月日志初始布局不重叠不溢出")
        let monthlyMaxScroll = max(0, (rootView.debugScrollView.documentView?.frame.height ?? 0) - rootView.debugScrollView.contentSize.height)
        if monthlyMaxScroll > 20 {
            setScrollDocumentY(40)
        }
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        let restoredDailyY = scrollDocumentY()
        expect(
            journal.debugMode == .daily
                && abs(restoredDailyY - savedDailyY) <= 1.5,
            "返回日记时恢复原有滚动位置（\(Int(savedDailyY)) → \(Int(restoredDailyY))）"
        )
        expect(
            daily.date == today
                && daily.debugReflectionEditor.string == "未保存的今日反思",
            "切换子页面保留所选日期与未保存的日反思草稿"
        )
        rootView.debugCollectionsTabButton.performClick(nil)
        layoutNow()
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        expect(
            rootView.debugActiveTab == .journal
                && journal.debugMode == .daily
                && daily.date == today
                && daily.debugReflectionEditor.string == "未保存的今日反思",
            "切换顶部标签再返回仍保留子页面、日期与未保存草稿"
        )
        expect(
            abs(scrollDocumentY() - restoredDailyY) <= 1.5,
            "切换顶部标签再返回仍恢复日记滚动位置"
        )

        // Save / unchanged / draft across dates / discard.
        daily.debugSaveReflectionButton.performClick(nil)
        layoutNow()
        expect(
            store.dailyReflection(on: today)?.text == "未保存的今日反思"
                && daily.debugReflectionStatusLabel.stringValue == "已保存",
            "保存日反思写入数据层并显示「已保存」"
        )
        daily.debugSaveReflectionButton.performClick(nil)
        layoutNow()
        expect(daily.debugReflectionStatusLabel.stringValue == "内容未更改", "未改动再次保存显示「内容未更改」")

        userEdit(daily.debugReflectionEditor, "跨日期保留的草稿")
        daily.debugNextButton.performClick(nil)
        layoutNow()
        expect(
            daily.date == tomorrow && daily.debugReflectionEditor.string.isEmpty,
            "切换日期后显示目标日期自己的反思内容"
        )
        daily.debugPrevButton.performClick(nil)
        layoutNow()
        expect(
            daily.date == today
                && daily.debugReflectionEditor.string == "跨日期保留的草稿"
                && daily.debugReflectionStatusLabel.stringValue.contains("恢复"),
            "返回原日期恢复未保存的反思草稿"
        )
        daily.debugDiscardReflectionButton.performClick(nil)
        layoutNow()
        expect(
            daily.debugReflectionEditor.string == "未保存的今日反思"
                && daily.debugReflectionStatusLabel.stringValue.contains("已恢复为已保存内容"),
            "放弃草稿后恢复为已保存的反思内容"
        )
        expectPageLayoutOK("包含长草稿和草稿状态提示的日记布局正常")
    }

    // MARK: - Monthly log

    private func checkReflectionWheelPassThrough() {
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        guard let daily = journal.debugDailyView else {
            expect(false, "找不到日记视图")
            return
        }
        daily.debugTodayButton.performClick(nil)
        layoutNow()
        let editor = daily.debugReflectionEditor
        let inner = editor.debugScrollView
        let outer = rootView.debugScrollView
        let original = editor.string
        editor.string = ""
        layoutNow()
        editor.layoutSubtreeIfNeeded()
        editor.textView.layoutSubtreeIfNeeded()
        expect(
            inner.enclosingScrollView === outer
                && !inner.canScrollVertically,
            "日反思无溢出内容时由外层页面滚动区接管滚轮"
        )
        setScrollDocumentY(24)
        let before = scrollDocumentY()
        if let event = makeWheelEvent(deltaY: -12) {
            editor.textView.scrollWheel(with: event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let after = scrollDocumentY()
            expect(
                abs(after - before) > 0.5,
                "鼠标位于日反思框内且内容未溢出时滚轮仍可滚动页面（\(before) → \(after)）"
            )
        } else {
            expect(false, "无法创建滚轮测试事件")
        }
        editor.string = original
        layoutNow()
    }

    private func makeWheelEvent(deltaY: Int32) -> NSEvent? {
        guard let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: deltaY,
            wheel2: 0,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: cgEvent)
    }

    private func checkMonthlyLog() {
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        guard let monthly = journal.debugMonthlyView else {
            expect(false, "找不到月日志视图")
            return
        }
        let currentMonth = JournalMonth(date: today)
        expect(
            monthly.month == currentMonth
                && monthly.debugMonthTitleLabel.stringValue.contains(currentMonth.title),
            "月日志默认显示当前月份"
        )
        expectPageLayoutOK("月日志视图（月历、记录区、反思区）布局不重叠不溢出")

        // Jump to a different day in the displayed month, then return.
        let dayOffset = today.day == 1 ? 1 : -1
        let targetDay = today.adding(days: dayOffset, calendar: calendar)
        if let rect = monthly.debugCalendarView.debugDayRect(for: targetDay) {
            expect(rect.minX >= 0 && rect.maxX <= monthly.debugCalendarView.bounds.width + 0.5 && rect.maxY <= monthly.debugCalendarView.bounds.height + 0.5, "月历日期格均在日历视图内")
        } else {
            expect(false, "月历中找不到目标日期格")
        }
        monthly.debugCalendarView.onSelectDate?(targetDay)
        layoutNow()
        expect(
            journal.debugMode == .daily
                && journal.debugDailyView?.date == targetDay
                && active(journal.debugDailyButton),
            "点击月历日期跳到对应日记并高亮日记按钮"
        )
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        expect(journal.debugMode == .monthly && monthly.month == currentMonth, "返回月日志仍保留所选月份")

        // Calendar marks active days.
        expect(
            monthly.debugCalendarView.debugDayRect(for: today) != nil
                && store.activeDates(in: currentMonth).contains(today),
            "有记录的日期出现在月历活动日期中"
        )

        // Add monthly entries via rapid panel.
        let panel = monthly.debugRapidPanel
        expect(submit(panel.debugInputBar, "本月目标 完成重构"), "月日志可添加无前缀任务")
        panel.kindButtons[2].performClick(nil)
        expect(submit(panel.debugInputBar, "月度速记"), "月日志可选择笔记类型添加条目")
        panel.kindButtons[0].performClick(nil)
        layoutNow()
        expect(
            store.monthlyEntries(in: currentMonth).map(\.text) == ["本月目标 完成重构", "月度速记"]
                && store.monthlyEntries(in: currentMonth).map(\.kind) == [.task, .note],
            "月志条目按顺序保存并保留类型"
        )
        expect(monthly.debugMonthlyRows.count == 2, "月志行视图与数据一致")
        expectPageLayoutOK("月日志含月志条目后布局正常")

        // Reflection save, unchanged, draft across months and discard.
        userEdit(monthly.debugReviewEditor, "本月回顾草稿")
        userEdit(monthly.debugFocusEditor, "下月重点草稿")
        monthly.debugSaveReflectionButton.performClick(nil)
        layoutNow()
        expect(
            store.monthlyReflection(for: currentMonth)?.review == "本月回顾草稿"
                && store.monthlyReflection(for: currentMonth)?.nextFocus == "下月重点草稿"
                && monthly.debugReflectionStatusLabel.stringValue == "已保存",
            "保存月度反思（本月回顾与下月重点）成功"
        )
        monthly.debugSaveReflectionButton.performClick(nil)
        layoutNow()
        expect(monthly.debugReflectionStatusLabel.stringValue == "内容未更改", "未改动月度反思显示「内容未更改」")
        userEdit(monthly.debugReviewEditor, "未保存的月度回顾")
        monthly.debugNextButton.performClick(nil)
        layoutNow()
        let nextMonth = currentMonth.adding(months: 1, calendar: calendar)
        expect(
            monthly.month == nextMonth
                && monthly.debugReviewEditor.string.isEmpty
                && monthly.debugFocusEditor.string.isEmpty,
            "切换到下个月显示下个月自己的反思（当前为空）"
        )
        monthly.debugPrevButton.performClick(nil)
        layoutNow()
        expect(
            monthly.month == currentMonth
                && monthly.debugReviewEditor.string == "未保存的月度回顾"
                && monthly.debugFocusEditor.string == "下月重点草稿"
                && monthly.debugReflectionStatusLabel.stringValue.contains("恢复"),
            "返回原月份恢复未保存的月度反思草稿"
        )
        monthly.debugDiscardReflectionButton.performClick(nil)
        layoutNow()
        expect(
            monthly.debugReviewEditor.string == "本月回顾草稿"
                && monthly.debugFocusEditor.string == "下月重点草稿"
                && monthly.debugReflectionStatusLabel.stringValue.contains("放弃"),
            "放弃月度草稿后恢复已保存内容"
        )

        // One-click migration of the month's open daily tasks.
        let openBefore = monthly.debugOpenRows.count
        expect(openBefore > 0 && !monthly.debugMigrateMonthButton.isHidden, "本月日记未完成任务显示并可一键迁移")
        let nextMonthBefore = store.monthlyEntries(in: nextMonth).count
        monthly.debugMigrateMonthButton.performClick(nil)
        layoutNow()
        let migratedToNext = store.monthlyEntries(in: nextMonth).dropFirst(nextMonthBefore)
        expect(
            monthly.debugOpenRows.isEmpty
                && migratedToNext.count == openBefore
                && migratedToNext.allSatisfy { $0.kind == .task && $0.state == .open }
                && monthly.debugFeedbackLabel.stringValue.contains("已迁移 \(openBefore) 条"),
            "一键将本月未完成日任务迁移到下月月日志（\(openBefore) 条）"
        )
        expect(monthly.debugMigrateMonthButton.isHidden, "迁移完成后按钮隐藏且无遗留未完成任务")
        expectPageLayoutOK("月日志批量迁移后布局正常")

        // Next month now contains migrated rows.
        monthly.debugNextButton.performClick(nil)
        layoutNow()
        expect(
            monthly.month == nextMonth
                && monthly.debugMonthlyRows.count == nextMonthBefore + openBefore
                && monthly.debugMonthlyRows.contains(where: { $0.entry.migratedFromId != nil }),
            "下个月月日志显示迁入的任务并带迁移来源"
        )
        expectPageLayoutOK("下个月月日志布局正常")
        monthly.debugCurrentButton.performClick(nil)
        layoutNow()
        expect(monthly.month == currentMonth, "点击本月回到当前月")

        // Switching away to future and back preserves selected month.
        journal.debugFutureButton.performClick(nil)
        layoutNow()
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        expect(monthly.month == currentMonth && journal.debugMode == .monthly, "切换未来日志再返回保留月日志所选月份")
    }

    // MARK: - Future log

    private func checkFutureLog() {
        journal.debugFutureButton.performClick(nil)
        layoutNow()
        guard let future = journal.debugFutureView else {
            expect(false, "找不到未来日志视图")
            return
        }
        expect(
            future.sections.count == 6
                && future.sections.first?.month == JournalMonth(date: today)
                && future.debugRangeLabel.stringValue.contains("–"),
            "未来日志显示连续 6 个月的范围"
        )
        expectPageLayoutOK("未来日志 6 个月卡片布局不重叠不溢出")

        // Move the planned future entry created earlier into a daily log.
        if let planned = store.entries.first(where: { entry in
            entry.state == .open && entry.location.isFuture && entry.text == "迁移测试"
        }), case .future(let plannedMonth) = planned.location,
           let section = future.sections.first(where: { $0.month == plannedMonth }),
           let plannedRow = row(in: section.debugRows, title: "迁移测试") {
            plannedRow.debugMoveButton.performClick(nil)
            expect(
                future.debugPalette?.action == .move
                    && future.debugPalette?.debugDateButton.isHidden == false,
                "未来日志行点击「移到」显示内联移动面板"
            )
            let moveDate = today.adding(days: 2, calendar: calendar)
            future.debugPalette?.debugDatePicker.dateValue = moveDate.date(in: calendar)
            future.debugPalette?.debugDateButton.performClick(nil)
            layoutNow()
            expect(
                store.entry(id: planned.id)?.location == .daily(moveDate)
                    && store.entry(id: planned.id)?.state == .open
                    && future.debugPalette == nil,
                "未来条目移到指定日期，不复制记录"
            )
        } else {
            expect(false, "找不到待移动的未来日志计划任务")
        }

        // Add entries directly in a future month.
        guard let addSection = future.sections.dropFirst(2).first else {
            expect(false, "找不到未来日志目标月份卡片")
            return
        }
        let addMonth = addSection.month
        expect(submit(addSection.debugInputBar, "• 未来整理"), "未来日志月份卡片可直接添加任务")
        expect(submit(addSection.debugInputBar, "○ 未来活动"), "未来日志月份卡片可按前缀添加事件")
        layoutNow()
        expect(
            store.futureEntries(in: addMonth).map(\.text) == ["未来整理", "未来活动"]
                && store.futureEntries(in: addMonth).map(\.kind) == [.task, .event],
            "未来日志直接添加的条目保存到对应月份并保留类型"
        )
        expect(addSection.debugRows.count == 2, "未来月份卡片行视图与数据一致")
        expectPageLayoutOK("未来月份卡片含多数条目后布局正常")

        // Move a future task into that month's monthly log.
        if let task = store.futureEntries(in: addMonth).first(where: { $0.kind == .task }),
           let taskRow = row(in: addSection.debugRows, title: task.text) {
            taskRow.debugMoveButton.performClick(nil)
            future.debugPalette?.debugMonthPopup.selectItem(at: 0)
            future.debugPalette?.debugMonthlyButton.performClick(nil)
            layoutNow()
            expect(
                store.entry(id: task.id)?.location == .monthly(addMonth)
                    && store.futureEntries(in: addMonth).contains(where: { $0.id == task.id }) == false
                    && store.monthlyEntries(in: addMonth).contains(where: { $0.id == task.id }),
                "未来条目可移到该月月日志且不重复"
            )
        } else {
            expect(false, "找不到可移到月日志的未来任务行")
        }

        // Range navigation.
        let anchor = future.anchorMonth
        future.debugNextButton.performClick(nil)
        layoutNow()
        expect(
            future.anchorMonth == anchor.adding(months: 6, calendar: calendar)
                && future.sections.first?.month == future.anchorMonth,
            "未来日志可向后浏览 6 个月"
        )
        future.debugPrevButton.performClick(nil)
        layoutNow()
        expect(future.anchorMonth == anchor, "未来日志可向前返回原范围")
        future.debugCurrentButton.performClick(nil)
        layoutNow()
        expect(future.anchorMonth == JournalMonth(date: today), "回到本月恢复当前开始的 6 个月")
    }

    // MARK: - Collections

    private func checkCollections() {
        rootView.debugCollectionsTabButton.performClick(nil)
        layoutNow()
        guard let collections = rootView.collectionsView else {
            expect(false, "找不到合集视图")
            return
        }
        expect(
            rootView.debugActiveTab == .collections
                && rootView.debugActiveDocument === collections
                && rootView.debugCollectionsTabButton.isSelected
                && !rootView.debugJournalTabButton.isSelected,
            "顶部标签切换到合集页并高亮"
        )
        expectPageLayoutOK("合集列表空状态布局正常")

        let form = collections.debugFormBar
        expect(
            !collections.debugNewButton.isHidden
                && form.isHidden
                && collections.debugFormHintLabel.isHidden
                && collections.debugFormCancelButton.isHidden
                && !collections.debugIsCreatingCollection,
            "合集列表默认收起新建表单，仅显示新建合集入口"
        )
        collections.debugNewButton.performClick(nil)
        layoutNow()
        expect(
            collections.debugNewButton.isHidden
                && !form.isHidden
                && !collections.debugFormHintLabel.isHidden
                && !collections.debugFormCancelButton.isHidden
                && (collections.debugFormCancelButton as? PillButton)?.titleText == "取消新建"
                && collections.debugIsCreatingCollection,
            "点击新建合集展开创建表单并隐藏重复入口"
        )
        expectPageLayoutOK("展开新建合集表单布局正常")
        collections.debugFormCancelButton.performClick(nil)
        layoutNow()
        expect(
            form.isHidden
                && !collections.debugNewButton.isHidden
                && !collections.debugIsCreatingCollection,
            "取消新建收起表单并恢复新建合集入口"
        )
        collections.debugNewButton.performClick(nil)
        layoutNow()
        expect(!submit(form, "   "), "空白合集名称被拒绝")
        layoutNow()
        expect(
            collections.debugListFeedbackLabel.stringValue == "合集名称不能为空"
                && collections.debugFeedbackHidden == false
                && !form.isHidden,
            "空白合集名称显示内联校验错误"
        )
        expect(submit(form, " 阅读 "), "创建合集「阅读」")
        layoutNow()
        expect(
            store.collections.contains(where: { $0.name == "阅读" })
                && form.textField.stringValue.isEmpty
                && form.isHidden
                && !collections.debugNewButton.isHidden
                && collections.debugListFeedbackLabel.stringValue.contains("已创建"),
            "创建合集成功并清空表单、收起创建栏"
        )
        collections.debugNewButton.performClick(nil)
        layoutNow()
        expect(submit(form, "项目"), "创建合集「项目」")
        layoutNow()
        collections.debugNewButton.performClick(nil)
        layoutNow()
        expect(submit(form, "临时"), "创建合集「临时」")
        layoutNow()
        expect(
            collections.debugActiveRows.count == 3,
            "合集列表显示三个活动合集"
        )
        collections.debugNewButton.performClick(nil)
        layoutNow()
        let countBeforeDuplicate = store.collections.count
        expect(!submit(form, "阅读"), "重复合集名称被拒绝")
        expect(
            collections.debugListFeedbackLabel.stringValue == "合集名称重复"
                && store.collections.count == countBeforeDuplicate
                && form.textField.stringValue == "阅读"
                && !form.isHidden,
            "重复合集名称显示错误并保留输入"
        )
        layoutNow()
        expectPageLayoutOK("合集列表含多个合集卡片和错误提示布局正常")

        // Rename and duplicate validation.
        guard let reading = store.collections.first(where: { $0.name == "阅读" }),
              let readingRow = collections.debugActiveRows.first(where: { $0.collection.id == reading.id }) else {
            expect(false, "找不到阅读合集行")
            return
        }
        readingRow.debugRenameButton.performClick(nil)
        layoutNow()
        expect(
            form.textField.stringValue == "阅读"
                && collections.debugNewButton.isHidden
                && collections.debugFormBar.isHidden == false
                && collections.debugFormCancelButton.isHidden == false
                && (collections.debugFormCancelButton as? PillButton)?.titleText == "取消重命名"
                && collections.debugListFeedbackLabel.stringValue.isEmpty,
            "点击重命名进入编辑状态并带入原名称"
        )
        expect(submit(form, "阅读计划"), "保存合集新名称")
        layoutNow()
        expect(
            store.collection(id: reading.id)?.name == "阅读计划"
                && collections.debugFormCancelButton.isHidden
                && form.isHidden
                && !collections.debugNewButton.isHidden
                && collections.debugListFeedbackLabel.stringValue.contains("已重命名"),
            "重命名合集成功并退出编辑状态"
        )
        guard let renamedRow = collections.debugActiveRows.first(where: { $0.collection.id == reading.id }) else {
            expect(false, "重命名后找不到合集行")
            return
        }
        renamedRow.debugRenameButton.performClick(nil)
        layoutNow()
        expect(!submit(form, "项目"), "重命名为其他已存在合集名被拒绝")
        expect(
            collections.debugListFeedbackLabel.stringValue == "合集名称重复"
                && store.collection(id: reading.id)?.name == "阅读计划"
                && collections.debugFormCancelButton.isHidden == false
                && !form.isHidden,
            "重名错误保留当前编辑")
        collections.debugFormCancelButton.performClick(nil)
        layoutNow()
        expect(
            form.textField.stringValue.isEmpty
                && form.textField.isEditable
                && form.isHidden
                && !collections.debugNewButton.isHidden
                && collections.debugFormCancelButton.isHidden,
            "取消重命名清空并收起表单"
        )

        // Archive and restore.
        guard let projectRow = collections.debugActiveRows.first(where: { $0.collection.name == "项目" }) else {
            expect(false, "找不到项目合集行")
            return
        }
        projectRow.debugArchiveButton.performClick(nil)
        layoutNow()
        expect(
            store.collections.first(where: { $0.name == "项目" })?.isArchived == true
                && collections.debugArchivedRows.count == 1
                && collections.debugActiveRows.count == 2,
            "归档合集后移入已归档区域"
        )
        if let archivedRow = collections.debugArchivedRows.first {
            archivedRow.debugArchiveButton.performClick(nil)
            layoutNow()
        }
        expect(
            store.collections.first(where: { $0.name == "项目" })?.isArchived == false
                && collections.debugArchivedRows.isEmpty,
            "已归档合集可恢复"
        )

        // Delete confirmation.
        guard let tempCollection = store.collections.first(where: { $0.name == "临时" }),
              let tempRow = collections.debugActiveRows.first(where: { $0.collection.id == tempCollection.id }) else {
            expect(false, "找不到临时合集行")
            return
        }
        var allowDelete = false
        var deletePrompts = 0
        collections.confirmDeleteCollection = { _ in
            deletePrompts += 1
            return allowDelete
        }
        tempRow.debugDeleteButton.performClick(nil)
        expect(deletePrompts == 1 && store.collection(id: tempCollection.id) != nil, "删除合集前要求确认，取消则保留")
        allowDelete = true
        tempRow.debugDeleteButton.performClick(nil)
        expect(deletePrompts == 2 && store.collection(id: tempCollection.id) == nil, "确认后删除合集")
        collections.confirmDeleteCollection = nil

        // Open reading-plan collection detail.
        layoutNow()
        guard let openRow = collections.debugActiveRows.first(where: { $0.collection.id == reading.id }) else {
            expect(false, "找不到打开合集行")
            return
        }
        openRow.debugOpenButton.performClick(nil)
        layoutNow()
        expect(
            collections.debugSelectedCollectionID == reading.id
                && collections.debugDetailTitleLabel.stringValue == "阅读计划"
                && collections.debugDetailEmptyLabel.isHidden == false,
            "打开合集显示详情视图与空状态"
        )
        expectPageLayoutOK("合集详情空状态布局正常")

        let detailPanel = collections.debugDetailRapidPanel
        let project = store.collections.first(where: { $0.name == "项目" })
        expect(
            detailPanel.debugRecordDatePicker.isHidden
                && detailPanel.debugCollectionPicker.debugPopup.itemTitles == ["不加入合集", "阅读计划", "项目"]
                && detailPanel.selectedCollectionID == nil,
            "合集详情新增条目提供刷新后的可选合集选择，且不显示记录日期"
        )
        expect(submit(detailPanel.debugInputBar, "• 读完一本书"), "合集内直接添加任务")
        if let project {
            detailPanel.debugCollectionPicker.debugPopup.selectItem(at: 2)
            fire(detailPanel.debugCollectionPicker.debugPopup)
            expect(detailPanel.selectedCollectionID == project.id, "合集内可为新条目选择额外合集引用")
        }
        detailPanel.kindButtons[2].performClick(nil)
        expect(submit(detailPanel.debugInputBar, "书摘第一条"), "合集内选择笔记类型并加入所选合集后提交")
        detailPanel.kindButtons[0].performClick(nil)
        layoutNow()
        let ownedNote = store.entries.first(where: { $0.text == "书摘第一条" })
        expect(
            store.collectionEntries(id: reading.id).map(\.text) == ["读完一本书", "书摘第一条"]
                && store.collectionEntries(id: reading.id).allSatisfy { $0.location == .collection(reading.id) }
                && ownedNote?.collectionIds == [project?.id].compactMap { $0 }
                && project.map { store.collectionEntries(id: $0.id).contains(where: { $0.text == "书摘第一条" }) } == true,
            "合集新增条目保留所属合集，同时按选择引用加入另一个合集而不复制"
        )
        detailPanel.selectCollection(id: nil)
        expect(detailPanel.selectedCollectionID == nil, "合集详情选择器可切回不加入其他合集")
        expect(collections.debugDetailRows.count == 2, "合集详情行视图与数据一致")
        expectPageLayoutOK("合集详情含条目的布局正常")

        // Complete and migrate inside collection.
        if let ownedRow = row(in: collections.debugDetailRows, title: "读完一本书") {
            ownedRow.debugCompleteButton.performClick(nil)
            layoutNow()
            expect(store.entry(id: ownedRow.entry.id)?.state == .completed, "合集内任务可完成")
        }
        expect(submit(detailPanel.debugInputBar, "合集迁移任务"), "合集内添加待迁移任务")
        layoutNow()
        if let migrateRow = row(in: collections.debugDetailRows, title: "合集迁移任务") {
            let sourceID = migrateRow.entry.id
            migrateRow.debugMigrateButton.performClick(nil)
            layoutNow()
            expect(collections.debugPalette?.action == .migrate, "合集条目也显示内联迁移面板")
            expectPageLayoutOK("合集详情内迁移面板布局正常")
            let targetDate = today.adding(days: 1, calendar: calendar)
            collections.debugPalette?.debugDatePicker.dateValue = targetDate.date(in: calendar)
            collections.debugPalette?.debugDateButton.performClick(nil)
            layoutNow()
            let migrated = store.entry(id: sourceID)?.migratedToId.flatMap { store.entry(id: $0) }
            expect(
                store.entry(id: sourceID)?.state == .migrated
                    && migrated?.location == .daily(targetDate)
                    && collections.debugPalette == nil,
                "合集任务迁移到日期后原条目保留并生成关联任务"
            )
        } else {
            expect(false, "找不到合集内待迁移任务行")
        }

        // Add a referenced daily entry to the collection via daily log palette.
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        guard let daily = journal.debugDailyView else { return }
        daily.debugTodayButton.performClick(nil)
        layoutNow()
        let dailyPanel = daily.debugRapidPanel
        guard let readingPlan = store.collections.first(where: { $0.name == "阅读计划" }),
              store.collections.contains(where: { $0.name == "项目" }) else {
            expect(false, "找不到后续测试所需合集")
            return
        }
        expect(
            dailyPanel.debugCollectionPicker.debugPopup.itemTitles == ["不加入合集", "阅读计划", "项目"]
                && dailyPanel.selectedCollectionID == nil,
            "返回日记后合集选择器刷新为当前活动合集，默认仍不加入"
        )
        dailyPanel.debugCollectionPicker.debugPopup.selectItem(at: 1)
        fire(dailyPanel.debugCollectionPicker.debugPopup)
        expect(dailyPanel.selectedCollectionID == readingPlan.id, "在日记选择器选择阅读计划合集")
        expect(submit(dailyPanel.debugInputBar, "带合集任务"), "带所选合集记录新任务成功")
        layoutNow()
        let taggedEntry = store.entries.first(where: { $0.text == "带合集任务" })
        expect(
            taggedEntry?.collectionIds == [readingPlan.id]
                && taggedEntry?.location == .daily(today)
                && row(in: daily.debugRows, title: "带合集任务")?.debugDetailLabel.stringValue.contains("合集：阅读计划") == true
                && daily.debugFeedbackLabel.stringValue.contains("已加入合集「阅读计划」"),
            "新增任务按合集选择建立引用并在行内显示合集归属与提示"
        )
        dailyPanel.debugCollectionPicker.debugPopup.selectItem(at: 0)
        fire(dailyPanel.debugCollectionPicker.debugPopup)
        expect(dailyPanel.selectedCollectionID == nil, "日记合集选择器可切回不加入合集")
        _ = submit(dailyPanel.debugInputBar, "引用任务")
        layoutNow()
        guard let refRow = row(in: daily.debugRows, title: "引用任务") else {
            expect(false, "找不到引用任务行")
            return
        }
        refRow.debugCollectionButton.performClick(nil)
        layoutNow()
        let palette = daily.debugPalette
        expect(
            palette?.action == .addToCollection
                && palette?.debugCollectionButtons.count == store.collections.filter { !$0.isArchived }.count
                && palette?.debugCompleteButton.isHidden == false
                && palette?.debugHasOutsideClickMonitor == true,
            "合集面板列出全部活动合集并提供完成按钮"
        )
        if let targetButton = palette?.debugCollectionButtons.first(where: { ($0 as? PillButton)?.titleText == "阅读计划" }) {
            targetButton.performClick(nil)
        } else {
            expect(false, "加入合集面板找不到阅读计划")
        }
        layoutNow()
        let refEntry = store.entries.first(where: { $0.text == "引用任务" })
        expect(
            (palette?.debugCollectionButtons.first(where: {
                ($0 as? PillButton)?.titleText == "✓ 阅读计划"
            }) != nil)
                && palette?.debugSelectedCollectionIDs.contains(reading.id) == true
                && refEntry?.collectionIds.contains(reading.id) == false
                && daily.debugPalette != nil,
            "勾选合集只更新面板选择，点击完成或框外前不写入"
        )
        expectPageLayoutOK("合集面板勾选后布局不重叠不溢出")
        palette?.debugCompleteButton.performClick(nil)
        layoutNow()
        let completedEntry = store.entries.first(where: { $0.text == "引用任务" })
        expect(
            completedEntry?.collectionIds.contains(reading.id) == true
                && daily.debugPalette == nil
                && palette?.debugHasOutsideClickMonitor == false,
            "点击完成后保存本次合集编辑且只建立引用"
        )
        expectPageLayoutOK("日记点击完成合集编辑后布局正常")

        // Reopen: unchecking stays pending until complete/outside; cancel discards.
        layoutNow()
        if let editRow = row(in: daily.debugRows, title: "引用任务") {
            editRow.debugCollectionButton.performClick(nil)
            layoutNow()
            guard let editPalette = daily.debugPalette else {
                expect(false, "重新打开合集面板失败")
                return
            }
            let checkedButton = editPalette.debugCollectionButtons.first(where: {
                ($0 as? PillButton)?.titleText == "✓ 阅读计划"
            })
            expect(
                checkedButton != nil && editPalette.debugHasOutsideClickMonitor,
                "已加入的合集在编辑面板中显示勾选标记"
            )
            checkedButton?.performClick(nil)
            layoutNow()
            expect(
                (checkedButton as? PillButton)?.titleText == "阅读计划"
                    && editPalette.debugSelectedCollectionIDs.contains(reading.id) == false
                    && store.entries.first(where: { $0.text == "引用任务" })?.collectionIds.contains(reading.id) == true,
                "取消勾选仅改变面板选择，完成前不写入"
            )
            expectPageLayoutOK("合集面板取消勾选后布局不重叠不溢出")
            editPalette.debugCancelButton.performClick(nil)
            layoutNow()
            expect(
                daily.debugPalette == nil
                    && store.entries.first(where: { $0.text == "引用任务" })?.collectionIds.contains(reading.id) == true,
                "取消合集编辑会丢弃尚未完成的勾选改动"
            )

            // Reopen, uncheck, then simulate clicking outside the palette.
            layoutNow()
            if let outsideRow = row(in: daily.debugRows, title: "引用任务") {
                outsideRow.debugCollectionButton.performClick(nil)
                layoutNow()
                guard let outsidePalette = daily.debugPalette else {
                    expect(false, "框外完成测试找不到合集面板")
                    return
                }
                let outsideChecked = outsidePalette.debugCollectionButtons.first(where: {
                    ($0 as? PillButton)?.titleText == "✓ 阅读计划"
                })
                outsideChecked?.performClick(nil)
                layoutNow()
                outsidePalette.debugSimulateOutsideClick()
                layoutNow()
                expect(
                    store.entries.first(where: { $0.text == "引用任务" })?.collectionIds.contains(reading.id) == false
                        && daily.debugPalette == nil
                        && daily.debugFeedbackLabel.stringValue.contains("已从合集移出：阅读计划")
                        && row(in: daily.debugRows, title: "引用任务")?.debugDetailLabel.stringValue.contains("合集：阅读计划") == false,
                    "点击面板外完成合集编辑并移出合集引用"
                )
                expectPageLayoutOK("点击面板外完成合集编辑后界面布局正常")
            } else {
                expect(false, "框外完成测试找不到引用任务行")
            }

            // Re-add for the collection-detail tests below.
            layoutNow()
            if let readdRow = row(in: daily.debugRows, title: "引用任务") {
                readdRow.debugCollectionButton.performClick(nil)
                layoutNow()
                if let readdButton = daily.debugPalette?.debugCollectionButtons.first(where: {
                    ($0 as? PillButton)?.titleText == "阅读计划"
                }) {
                    readdButton.performClick(nil)
                    layoutNow()
                    daily.debugPalette?.debugCompleteButton.performClick(nil)
                    layoutNow()
                    expect(
                        store.entries.first(where: { $0.text == "引用任务" })?.collectionIds.contains(reading.id) == true,
                        "移出后可在合集面板重新勾选并完成加入"
                    )
                } else {
                    expect(false, "重新加入合集面板找不到阅读计划")
                }
            } else {
                expect(false, "重新加入合集测试找不到引用任务行")
            }
        } else {
            expect(false, "合集面板勾选测试找不到引用任务行")
        }

        // Return to collections and remove referenced entry without deleting it.
        rootView.debugCollectionsTabButton.performClick(nil)
        layoutNow()
        expect(
            collections.debugSelectedCollectionID == reading.id
                && collections.debugDetailRows.contains(where: { $0.entry.id == refEntry?.id }),
            "切回合集仍停留在原合集详情并显示引用条目"
        )
        if let refDetailRow = collections.debugDetailRows.first(where: { $0.entry.id == refEntry?.id }) {
            expect(
                refDetailRow.debugDetailLabel.stringValue.contains("来自 日记")
                    && refDetailRow.debugRemoveCollectionButton.isHidden == false,
                "引用的日记条目显示来源与「移出合集」按钮"
            )
            refDetailRow.debugRemoveCollectionButton.performClick(nil)
            layoutNow()
            expect(
                store.entry(id: refEntry?.id ?? UUID()) != nil
                    && store.entry(id: refEntry?.id ?? UUID())?.collectionIds.contains(reading.id) == false
                    && collections.debugDetailFeedbackLabel.stringValue.contains("已从合集移出"),
                "移出合集只取消引用，不删除原日志记录"
            )
        }
        expectPageLayoutOK("合集详情含引用与操作反馈后布局正常")

        // Back to list.
        collections.debugBackButton.performClick(nil)
        layoutNow()
        expect(
            collections.debugSelectedCollectionID == nil
                && collections.debugActiveRows.count == store.collections.filter { !$0.isArchived }.count,
            "返回合集列表并显示全部活动合集"
        )
        expectPageLayoutOK("返回合集列表布局正常")
    }

    // MARK: - Collection selection on monthly & future logs

    private func checkCollectionSelectionOnMonthlyAndFuture() {
        guard let reading = store.collections.first(where: { $0.name == "阅读计划" }) else {
            expect(false, "找不到阅读计划合集")
            return
        }
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        guard let monthly = journal.debugMonthlyView else {
            expect(false, "找不到月日志视图")
            return
        }
        let monthlyPanel = monthly.debugRapidPanel
        expect(
            monthlyPanel.debugRecordDatePicker.isHidden
                && monthlyPanel.debugCollectionPicker.debugPopup.itemTitles == ["不加入合集", "阅读计划", "项目"],
            "月日志不显示记录日期，但新增条目提供合集选择"
        )
        monthlyPanel.debugCollectionPicker.debugPopup.selectItem(at: 1)
        fire(monthlyPanel.debugCollectionPicker.debugPopup)
        expect(monthlyPanel.selectedCollectionID == reading.id, "月日志选择器可选择阅读计划合集")
        expect(submit(monthlyPanel.debugInputBar, "月度合集任务"), "月日志按所选合集添加任务")
        let month = JournalMonth(date: today)
        let monthlyEntry = store.monthlyEntries(in: month).first(where: { $0.text == "月度合集任务" })
        expect(
            monthlyEntry?.collectionIds == [reading.id]
                && monthlyEntry?.location == .monthly(month)
                && monthly.debugFeedbackLabel.stringValue.contains("已加入合集「阅读计划」"),
            "月日志新条目保留月志位置并引用所选合集"
        )
        monthlyPanel.debugCollectionPicker.debugPopup.selectItem(at: 0)
        fire(monthlyPanel.debugCollectionPicker.debugPopup)

        journal.debugFutureButton.performClick(nil)
        layoutNow()
        guard let future = journal.debugFutureView,
              let section = future.sections.first else {
            expect(false, "找不到未来日志月份卡片")
            return
        }
        let sectionPicker = section.debugCollectionPicker
        expect(
            sectionPicker.debugPopup.itemTitles == ["不加入合集", "阅读计划", "项目"],
            "未来日志月份卡片的新增条目提供合集选择"
        )
        sectionPicker.debugPopup.selectItem(at: 1)
        fire(sectionPicker.debugPopup)
        expect(sectionPicker.selectedCollectionID == reading.id, "未来日志卡片可选择阅读计划合集")
        _ = submit(section.debugInputBar, "未来合集任务")
        let futureEntry = store.futureEntries(in: section.month).first(where: { $0.text == "未来合集任务" })
        expect(
            futureEntry?.collectionIds == [reading.id]
                && futureEntry?.location == .future(section.month)
                && future.debugFeedbackLabel.stringValue.contains("已加入合集「阅读计划」"),
            "未来日志新条目保留月份位置并引用所选合集"
        )
        layoutNow()
        expectPageLayoutOK("未来日志含合集选择器与带合集条目布局不重叠不溢出")
    }

    // MARK: - Inline collection creation

    private func checkInlineCollectionCreation() {
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        guard let daily = journal.debugDailyView else {
            expect(false, "找不到日记视图")
            return
        }
        daily.debugTodayButton.performClick(nil)
        layoutNow()
        let panel = daily.debugRapidPanel
        let picker = panel.debugCollectionPicker
        expect(
            picker.debugTrailingItemTitle == "＋ 新建合集"
                && picker.popup.onTrailingAction != nil,
            "合集下拉菜单末尾提供「＋ 新建合集」入口"
        )

        picker.popup.onTrailingAction?()
        layoutNow()
        expect(
            picker.debugIsCreating
                && !picker.debugCreatorBar.isHidden
                && !picker.debugCancelCreateButton.isHidden,
            "点击新建合集后在当前面板展开内联创建表单"
        )
        expectPageLayoutOK("展开内联创建合集表单布局不重叠不溢出")

        expect(
            !submit(picker.debugCreatorBar, "   ")
                && picker.debugIsCreating
                && picker.debugCreateErrorLabel.stringValue == "合集名称不能为空"
                && !picker.debugCreateErrorLabel.isHidden,
            "新建合集拒绝空名称并保留表单与错误提示"
        )
        expectPageLayoutOK("新建合集空名称错误提示布局正常")

        expect(
            !submit(picker.debugCreatorBar, "阅读计划")
                && picker.debugIsCreating
                && picker.debugCreateErrorLabel.stringValue == "合集名称重复",
            "新建合集拒绝重复名称并保留表单"
        )
        expectPageLayoutOK("新建合集重名错误提示布局正常")

        expect(
            submit(picker.debugCreatorBar, "灵感收集")
                && !picker.debugIsCreating
                && picker.debugCreatorBar.isHidden
                && picker.debugCancelCreateButton.isHidden
                && picker.debugCreateErrorLabel.isHidden,
            "输入有效名称后创建合集并收起内联表单"
        )
        guard let created = store.collections.first(where: { $0.name == "灵感收集" }) else {
            expect(false, "新合集未保存到存储")
            return
        }
        expect(
            picker.debugSelectedCollectionID == created.id
                && picker.debugPopup.itemTitles.contains("灵感收集")
                && picker.debugPopup.itemTitles.first == "不加入合集",
            "新合集自动加入下拉选项并默认选中"
        )
        expectPageLayoutOK("创建合集后日记布局正常")

        expect(submit(panel.debugInputBar, "记录到新合集"), "使用新建合集添加日记条目")
        let createdEntry = store.dailyEntries(on: today).first(where: { $0.text == "记录到新合集" })
        expect(
            createdEntry?.collectionIds == [created.id]
                && daily.debugFeedbackLabel.stringValue.contains("已加入合集「灵感收集」"),
            "新条目引用刚创建的合集并给出反馈"
        )
        panel.selectCollection(id: nil)
        expectPageLayoutOK("新建合集条目布局正常")

        picker.popup.onTrailingAction?()
        layoutNow()
        expect(picker.debugIsCreating, "再次打开新建合集表单")
        picker.debugCancelCreateButton.performClick(nil)
        layoutNow()
        expect(
            !picker.debugIsCreating
                && picker.debugCreatorBar.isHidden
                && picker.debugCancelCreateButton.isHidden
                && picker.debugCreateErrorLabel.isHidden
                && picker.debugPopup.itemTitles.filter { $0 == "灵感收集" }.count == 1,
            "取消新建合集会收起表单且不产生重复选项"
        )
        expectPageLayoutOK("取消新建合集后布局恢复")

        journal.debugFutureButton.performClick(nil)
        layoutNow()
        if let section = journal.debugFutureView?.sections.first {
            let sectionPicker = section.debugCollectionPicker
            sectionPicker.beginCreatingCollection()
            layoutNow()
            expect(
                sectionPicker.debugIsCreating
                    && !sectionPicker.debugCreatorBar.isHidden,
                "未来日志月份卡片也支持内联新建合集"
            )
            expect(
                !submit(sectionPicker.debugCreatorBar, "阅读计划")
                    && sectionPicker.debugCreateErrorLabel.stringValue == "合集名称重复",
                "未来日志新建合集复用名称校验"
            )
            expectPageLayoutOK("未来日志展开新建合集表单布局正常")
            sectionPicker.cancelCreatingCollection()
            layoutNow()
            expect(!sectionPicker.debugIsCreating, "取消未来日志新建合集表单")
            expectPageLayoutOK("未来日志取消新建合集后布局恢复")
        } else {
            expect(false, "找不到未来日志月份卡片")
        }
    }

    // MARK: - Task assignment to events

    private func checkTaskEventAssignment() {
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        guard let daily = journal.debugDailyView else {
            expect(false, "找不到日记视图")
            return
        }
        daily.debugTodayButton.performClick(nil)
        layoutNow()
        let panel = daily.debugRapidPanel
        let picker = panel.debugEventPicker

        // Create an event first: the task event picker refreshes its options.
        panel.selectEvent(id: nil)
        panel.kindButtons[1].performClick(nil)
        expect(submit(panel.debugInputBar, "英语六级考试"), "日记可先记录作为归属目标的事件")
        guard let exam = store.dailyEntries(on: today).first(where: {
            $0.kind == .event && $0.text == "英语六级考试"
        }) else {
            expect(false, "找不到新建的英语六级考试事件")
            return
        }
        panel.kindButtons[0].performClick(nil)
        expect(
            panel.selectedKind == .task
                && !picker.isHidden
                && picker.debugPopup.itemTitles.first == "不归属事件"
                && picker.debugPopup.itemTitles.contains(where: { $0.contains("英语六级考试") })
                && panel.debugSelectedEventID == nil,
            "任务显示归属事件选择器并自动包含新建事件，默认不归属"
        )
        layoutNow()
        expectPageLayoutOK("日记任务归属事件选择器布局正常")

        guard let examItemIndex = picker.debugPopup.itemTitles.firstIndex(where: {
            $0.contains("英语六级考试")
        }) else {
            expect(false, "事件选择器找不到英语六级考试")
            return
        }
        picker.debugPopup.selectItem(at: examItemIndex)
        fire(picker.debugPopup)
        expect(panel.debugSelectedEventID == exam.id, "归属事件选择器可选择具体事件")
        expect(submit(panel.debugInputBar, "复习英语真题"), "按所选归属事件提交任务")
        layoutNow()
        let prepEntry = store.dailyEntries(on: today).first(where: { $0.text == "复习英语真题" })
        expect(
            prepEntry?.eventId == exam.id
                && prepEntry?.kind == .task
                && daily.debugFeedbackLabel.stringValue.contains("已归属事件「英语六级考试」"),
            "新任务保存归属事件并给出反馈"
        )
        layoutNow()
        let prepRow = row(in: daily.debugRows, title: "复习英语真题")
        let examRow = row(in: daily.debugRows, title: "英语六级考试")
        let groupedRows = daily.debugRows
        let examIndex = groupedRows.firstIndex(where: { $0.entry.id == exam.id })
        let prepIndex = groupedRows.firstIndex(where: { $0.entry.text == "复习英语真题" })
        expect(
            prepRow?.debugIsNested == true
                && examRow?.debugIsNested == false
                && examIndex != nil
                && prepIndex == examIndex.map({ $0 + 1 })
                && prepRow?.debugDetailLabel.stringValue.contains("归属事件：○ 英语六级考试") == true
                && examRow?.debugDetailLabel.stringValue.contains("归属任务") != true,
            "归属任务作为二级条目紧排在所属事件下方，事件行不重复汇总"
        )
        if let prepRow, let examRow {
            expect(
                prepRow.frame.minX > examRow.frame.minX + 4
                    && prepRow.frame.maxX <= examRow.frame.maxX + 0.5,
                "二级任务行缩进于所属事件之下且不超出内容区"
            )
        } else {
            expect(false, "找不到事件或归属任务行以检查缩进")
        }
        layoutNow()
        expectPageLayoutOK("带归属事件二级任务的日记布局正常")

        // Completing the task keeps it nested under the event.
        if let prepRow, !prepRow.debugCompleteButton.isHidden {
            prepRow.debugCompleteButton.performClick(nil)
            layoutNow()
        }
        let completedRows = daily.debugRows
        let completedPrepRow = row(in: completedRows, title: "复习英语真题")
        let completedExamRow = row(in: completedRows, title: "英语六级考试")
        let completedExamIndex = completedRows.firstIndex(where: { $0.entry.id == exam.id })
        let completedPrepIndex = completedRows.firstIndex(where: { $0.entry.text == "复习英语真题" })
        expect(
            store.entry(id: prepEntry?.id ?? UUID())?.state == .completed
                && completedPrepRow?.entry.state == .completed
                && completedPrepRow?.debugIsNested == true
                && completedExamRow?.debugIsNested == false
                && completedPrepIndex == completedExamIndex.map({ $0 + 1 }),
            "归属任务完成后仍保持在事件二级条目中"
        )

        // Choosing "不归属事件" leaves a new task independent.
        picker.debugPopup.selectItem(at: 0)
        fire(picker.debugPopup)
        expect(panel.debugSelectedEventID == nil, "归属事件选择器可切回不归属事件")
        expect(submit(panel.debugInputBar, "独立任务"), "不归属事件时提交任务")
        let independent = store.dailyEntries(on: today).first(where: { $0.text == "独立任务" })
        expect(independent?.eventId == nil, "不归属事件的任务不保存 eventId")
        layoutNow()
        let independentRow = row(in: daily.debugRows, title: "独立任务")
        let noteRows = daily.debugRows.filter { $0.entry.kind == .note }
        expect(
            independentRow?.debugIsNested == false
                && independentRow?.debugDetailLabel.stringValue.contains("归属事件") != true
                && !noteRows.isEmpty
                && noteRows.allSatisfy { !$0.debugIsNested },
            "未归属任务与笔记仍为顶层条目"
        )

        // A task whose event is not in today's entries stays top-level with
        // its event context shown instead of disappearing into another page.
        let otherMonth = JournalMonth(date: today).adding(months: 1, calendar: calendar)
        if let crossDayEvent = store.addEntry(
            kind: .event,
            text: "跨日目标事件",
            location: .future(otherMonth)
        ) {
            daily.reloadFromStorePreservingState()
            layoutNow()
            panel.kindButtons[0].performClick(nil)
            picker.selectEvent(id: crossDayEvent.id)
            expect(panel.debugSelectedEventID == crossDayEvent.id, "归属事件选择器包含其他页面的已有事件")
            expect(submit(panel.debugInputBar, "跨日归属任务"), "按其他页面的归属事件提交任务")
            layoutNow()
            let crossTask = store.dailyEntries(on: today).first(where: { $0.text == "跨日归属任务" })
            let crossRow = row(in: daily.debugRows, title: "跨日归属任务")
            expect(
                crossTask?.eventId == crossDayEvent.id
                    && crossRow?.debugIsNested == false
                    && crossRow?.debugDetailLabel.stringValue.contains("归属事件：○ 跨日目标事件") == true,
                "归属事件不在今日记录中的任务保留为顶层并显示归属说明"
            )
            expectPageLayoutOK("含跨日归属任务的日记布局正常")
            picker.selectEvent(id: nil)
        } else {
            expect(false, "无法创建跨日测试事件")
        }

        // Existing tasks can be assigned, changed and unassigned from the row.
        panel.kindButtons[1].performClick(nil)
        expect(submit(panel.debugInputBar, "毕业答辩"), "再记录第二个事件用于改归属")
        guard let defense = store.dailyEntries(on: today).first(where: {
            $0.kind == .event && $0.text == "毕业答辩"
        }) else {
            expect(false, "找不到毕业答辩事件")
            return
        }
        panel.kindButtons[0].performClick(nil)
        picker.debugPopup.selectItem(at: 0)
        fire(picker.debugPopup)
        expect(submit(panel.debugInputBar, "准备答辩 PPT"), "添加未归属事件的任务")
        layoutNow()
        guard let openRow = row(in: daily.debugRows, title: "准备答辩 PPT") else {
            expect(false, "找不到准备答辩 PPT 任务行")
            return
        }
        expect(
            !openRow.debugEventButton.isHidden,
            "任务行提供「归属事件」操作按钮"
        )
        openRow.debugEventButton.performClick(nil)
        layoutNow()
        guard let assignPalette = daily.debugPalette else {
            expect(false, "点击任务「归属事件」应打开内联面板")
            return
        }
        expect(
            assignPalette.debugTitleLabel.stringValue.contains("归属事件")
                && assignPalette.debugEventButtons.count >= 2
                && !assignPalette.debugUnassignEventButton.isHidden
                && (assignPalette.debugUnassignEventButton as? PillButton)?.titleText == "✓ 不归属事件",
            "归属事件面板列出事件并标记当前不归属"
        )
        expectPageLayoutOK("归属事件内联面板布局不重叠不溢出")
        if let defenseButton = assignPalette.debugEventButtons
            .compactMap({ $0 as? PillButton })
            .first(where: { $0.titleText.contains("毕业答辩") }) {
            defenseButton.performClick(nil)
        } else {
            expect(false, "归属事件面板找不到毕业答辩按钮")
        }
        layoutNow()
        let defenseEntry = store.dailyEntries(on: today).first(where: { $0.text == "准备答辩 PPT" })
        expect(
            defenseEntry?.eventId == defense.id
                && daily.debugFeedbackLabel.stringValue.contains("已归属事件「毕业答辩」")
                && daily.debugPalette == nil,
            "任务行可归属到事件并关闭面板"
        )
        layoutNow()
        let defenseEventRow = row(in: daily.debugRows, title: "毕业答辩")
        let defenseTaskRow = row(in: daily.debugRows, title: "准备答辩 PPT")
        let assignedRows = daily.debugRows
        let defenseEventIndex = assignedRows.firstIndex(where: { $0.entry.id == defense.id })
        let defenseTaskIndex = assignedRows.firstIndex(where: { $0.entry.text == "准备答辩 PPT" })
        let defenseIndentOK: Bool
        if let defenseTaskRow, let defenseEventRow {
            defenseIndentOK = defenseTaskRow.frame.minX > defenseEventRow.frame.minX + 4
        } else {
            defenseIndentOK = false
        }
        expect(
            defenseTaskRow?.debugIsNested == true
                && defenseEventRow?.debugIsNested == false
                && defenseTaskIndex == defenseEventIndex.map({ $0 + 1 })
                && defenseTaskRow?.debugDetailLabel.stringValue.contains("归属事件：○ 毕业答辩") == true
                && defenseIndentOK,
            "任务归属后成为事件下方的二级条目并缩进显示"
        )

        // Reopen palette on the assigned task, verify current selection, detach.
        if let assignedRow = row(in: daily.debugRows, title: "准备答辩 PPT") {
            assignedRow.debugEventButton.performClick(nil)
            layoutNow()
            if let palette = daily.debugPalette {
                expect(
                    (palette.debugUnassignEventButton as? PillButton)?.titleText == "不归属事件"
                        && palette.debugEventButtons
                            .compactMap({ $0 as? PillButton })
                            .contains(where: { $0.titleText.hasPrefix("✓") && $0.titleText.contains("毕业答辩") }),
                    "已归属任务在面板中标记当前事件"
                )
                expectPageLayoutOK("已归属任务的内联面板布局正常")
                palette.debugUnassignEventButton.performClick(nil)
                layoutNow()
                let detached = store.dailyEntries(on: today).first(where: { $0.text == "准备答辩 PPT" })
                let detachedRow = row(in: daily.debugRows, title: "准备答辩 PPT")
                expect(
                    detached?.eventId == nil
                        && daily.debugFeedbackLabel.stringValue.contains("已取消事件归属")
                        && detachedRow?.debugIsNested == false
                        && detachedRow?.debugDetailLabel.stringValue.contains("归属事件") != true,
                    "任务行可取消事件归属并回到顶层"
                )
            } else {
                expect(false, "已归属任务未打开归属事件面板")
            }
        } else {
            expect(false, "归属事件后找不到任务行")
        }
        layoutNow()
        expectPageLayoutOK("事件归属操作后的日记布局正常")

        // Future log month cards expose the same optional event selector.
        journal.debugFutureButton.performClick(nil)
        layoutNow()
        guard let future = journal.debugFutureView,
              let section = future.debugSections.first else {
            expect(false, "找不到未来日志月份卡片")
            return
        }
        let futurePicker = section.debugEventPicker
        expect(
            futurePicker.debugPopup.itemTitles.first == "不归属事件"
                && futurePicker.debugPopup.itemTitles.contains(where: { $0.contains("英语六级考试") }),
            "未来日志月份卡片提供归属事件选择器"
        )
        futurePicker.selectEvent(id: exam.id)
        expect(futurePicker.debugSelectedEventID == exam.id, "未来日志卡片可选择归属事件")
        expect(submit(section.debugInputBar, "未来备考任务"), "未来日志卡片按所选事件添加任务")
        let futureTask = store.futureEntries(in: section.month).first(where: { $0.text == "未来备考任务" })
        expect(
            futureTask?.eventId == exam.id
                && section.debugRows
                    .first(where: { $0.entry.text == "未来备考任务" })?
                    .debugDetailLabel.stringValue.contains("归属事件：○ 英语六级考试") == true,
            "未来日志任务保存并显示归属事件"
        )
        layoutNow()
        expectPageLayoutOK("未来日志含归属事件选择器与归属任务布局正常")

        // Monthly log uses the same optional event picker.
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        guard let monthly = journal.debugMonthlyView else {
            expect(false, "找不到月日志视图")
            return
        }
        let monthlyPanel = monthly.debugRapidPanel
        expect(
            monthlyPanel.debugEventPicker.debugPopup.itemTitles.contains(where: { $0.contains("英语六级考试") })
                && monthlyPanel.debugEventPicker.debugPopup.itemTitles.first == "不归属事件",
            "月日志提供归属事件选择器并刷新事件列表"
        )
        monthlyPanel.selectEvent(id: exam.id)
        expect(monthlyPanel.debugSelectedEventID == exam.id, "月日志可选择归属事件")
        expect(submit(monthlyPanel.debugInputBar, "月度备考任务"), "月日志按所选事件添加任务")
        let month = JournalMonth(date: today)
        let monthlyTask = store.monthlyEntries(in: month).first(where: { $0.text == "月度备考任务" })
        expect(
            monthlyTask?.eventId == exam.id
                && monthly.debugMonthlyRows
                    .first(where: { $0.entry.text == "月度备考任务" })?
                    .debugDetailLabel.stringValue.contains("归属事件：○ 英语六级考试") == true,
            "月日志任务保存并显示归属事件"
        )
        layoutNow()
        expectPageLayoutOK("月日志含归属事件选择器布局正常")

        // Collection detail creation also accepts the event assignment.
        rootView.debugCollectionsTabButton.performClick(nil)
        layoutNow()
        guard let collections = rootView.collectionsView,
              let reading = store.collections.first(where: { $0.name == "阅读计划" }) else {
            expect(false, "找不到合集视图或阅读计划合集")
            return
        }
        layoutNow()
        if let readingRow = collections.debugActiveRows.first(where: { $0.collection.id == reading.id }) {
            readingRow.debugOpenButton.performClick(nil)
            layoutNow()
            let detailPanel = collections.debugDetailRapidPanel
            expect(
                detailPanel.debugEventPicker.debugPopup.itemTitles.contains(where: {
                    $0.contains("英语六级考试")
                }),
                "合集详情提供归属事件选择器及事件列表"
            )
            detailPanel.selectEvent(id: exam.id)
            expect(submit(detailPanel.debugInputBar, "合集备考任务"), "合集详情按所选事件添加任务")
            let collectionTask = store.collectionEntries(id: reading.id)
                .first(where: { $0.text == "合集备考任务" })
            expect(
                collectionTask?.eventId == exam.id
                    && collections.debugDetailRows
                        .first(where: { $0.entry.text == "合集备考任务" })?
                        .debugDetailLabel.stringValue.contains("归属事件：○ 英语六级考试") == true,
                "合集详情任务保存并显示归属事件"
            )
            layoutNow()
            expectPageLayoutOK("合集详情含归属事件选择器布局正常")
        } else {
            expect(false, "找不到阅读计划合集行")
        }
    }


    // MARK: - Row-local action palettes

    private func expectInlinePalette(
        _ palette: JournalInlinePalette?,
        below row: JournalEntryRowView,
        _ message: String
    ) {
        guard let palette else {
            expect(false, "\(message)（面板未打开）")
            return
        }
        let sameParent = row.superview != nil && row.superview === palette.superview
        let gap = palette.frame.minY - row.frame.maxY
        expect(
            sameParent
                && palette.frame.width >= row.frame.width - 1
                && palette.frame.height > 1
                && gap >= -0.5
                && gap <= 12
                && abs(palette.frame.minX - row.frame.minX) <= 1,
            message
        )
    }

    private func checkInlinePaletteNearRows() {
        rootView.debugJournalTabButton.performClick(nil)
        layoutNow()
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        guard let daily = journal.debugDailyView else {
            expect(false, "找不到日记视图")
            return
        }
        daily.debugTodayButton.performClick(nil)
        layoutNow()
        guard let taskRow = daily.debugRows.first(where: {
            $0.entry.isOpenTask
                && !$0.debugEventButton.isHidden
                && !$0.debugMigrateButton.isHidden
                && !$0.debugPlanButton.isHidden
                && !$0.debugCollectionButton.isHidden
        }) else {
            expect(false, "找不到用于测试行内面板定位的可操作任务行")
            return
        }

        setScrollDocumentY(16)
        let staleHoverButton = PillButton(title: "计划")
        staleHoverButton.debugSetHovered(true)
        expect(
            !staleHoverButton.debugShowsHover,
            "鼠标不在按钮上时不会残留蓝色悬停高亮"
        )
        let dailyScrollBefore = scrollDocumentY()
        let dailyActions: [(String, () -> Void)] = [
            ("归属事件", { taskRow.debugEventButton.performClick(nil) }),
            ("合集", { taskRow.debugCollectionButton.performClick(nil) }),
            ("迁移", { taskRow.debugMigrateButton.performClick(nil) }),
            ("计划", { taskRow.debugPlanButton.performClick(nil) })
        ]
        for (name, open) in dailyActions {
            open()
            layoutNow()
            expectInlinePalette(
                daily.debugPalette,
                below: taskRow,
                "日记任务行「\(name)」面板紧贴该任务下方展开"
            )
            expect(
                abs(scrollDocumentY() - dailyScrollBefore) <= 1,
                "日记打开「\(name)」面板保持页面滚动位置不变"
            )
            expectPageLayoutOK("日记行内「\(name)」面板布局不重叠不溢出")
            open()
            layoutNow()
            expect(daily.debugPalette == nil, "再次点击日记「\(name)」按钮收起行内面板")
        }

        if let nestedRow = daily.debugRows.first(where: {
            $0.debugIsNested && !$0.debugEventButton.isHidden
        }) {
            let before = scrollDocumentY()
            nestedRow.debugEventButton.performClick(nil)
            layoutNow()
            expectInlinePalette(
                daily.debugPalette,
                below: nestedRow,
                "二级任务行的归属事件面板保持二级缩进并紧贴其下"
            )
            expect(abs(scrollDocumentY() - before) <= 1, "二级任务行打开面板不改变滚动位置")
            expectPageLayoutOK("二级任务行内归属事件面板布局不重叠不溢出")
            nestedRow.debugEventButton.performClick(nil)
            layoutNow()
            expect(daily.debugPalette == nil, "再次点击二级任务行「归属事件」可收起面板")
        } else {
            expect(false, "找不到用于二级面板定位测试的任务行")
        }

        // Monthly log row-local palette.
        journal.debugMonthlyButton.performClick(nil)
        layoutNow()
        guard let monthly = journal.debugMonthlyView else {
            expect(false, "找不到月日志视图")
            return
        }
        if let monthlyRow = (monthly.debugMonthlyRows + monthly.debugOpenRows).first(where: {
            !$0.debugMigrateButton.isHidden
        }) {
            setScrollDocumentY(16)
            let before = scrollDocumentY()
            monthlyRow.debugMigrateButton.performClick(nil)
            layoutNow()
            expectInlinePalette(
                monthly.debugPalette,
                below: monthlyRow,
                "月日志任务行「迁移」面板紧贴该任务下方展开"
            )
            expect(abs(scrollDocumentY() - before) <= 1, "月日志打开行内面板保持滚动位置不变")
            expectPageLayoutOK("月日志行内迁移面板布局不重叠不溢出")
            monthlyRow.debugMigrateButton.performClick(nil)
            layoutNow()
            expect(monthly.debugPalette == nil, "再次点击月日志「迁移」可收起行内面板")
        } else {
            expect(false, "找不到月日志可迁移任务行")
        }

        // Future log palette is hosted by the month card that owns the row.
        journal.debugFutureButton.performClick(nil)
        layoutNow()
        guard let future = journal.debugFutureView else {
            expect(false, "找不到未来日志视图")
            return
        }
        var futureSection: FutureMonthSectionView?
        var futureRow: JournalEntryRowView?
        for section in future.debugSections {
            if let row = section.debugRows.first(where: { !$0.debugPlanButton.isHidden }) {
                futureSection = section
                futureRow = row
                break
            }
        }
        if let futureSection, let futureRow {
            setScrollDocumentY(16)
            let before = scrollDocumentY()
            futureRow.debugPlanButton.performClick(nil)
            layoutNow()
            expectInlinePalette(
                future.debugPalette,
                below: futureRow,
                "未来日志任务行「计划」面板在所属月份卡片内紧贴该任务下方展开"
            )
            expect(
                future.debugPalette?.superview === futureSection,
                "未来日志行内面板由该任务所属月份卡片承载"
            )
            expect(abs(scrollDocumentY() - before) <= 1, "未来日志打开行内面板保持滚动位置不变")
            expectPageLayoutOK("未来日志月份卡片内行内面板布局不重叠不溢出")
            futureRow.debugPlanButton.performClick(nil)
            layoutNow()
            expect(future.debugPalette == nil, "再次点击未来日志「计划」可收起月份卡片行内面板")
        } else {
            expect(false, "找不到未来日志可计划任务行")
        }

        // Collections detail palette sits directly below the clicked row.
        rootView.debugCollectionsTabButton.performClick(nil)
        layoutNow()
        guard let collections = rootView.collectionsView,
              let reading = store.collections.first(where: { $0.name == "阅读计划" }) else {
            expect(false, "找不到合集视图或阅读计划合集")
            return
        }
        if collections.debugSelectedCollectionID != reading.id {
            layoutNow()
            if let readingRow = collections.debugActiveRows.first(where: {
                $0.collection.id == reading.id
            }) {
                readingRow.debugOpenButton.performClick(nil)
                layoutNow()
            }
        }
        if collections.debugSelectedCollectionID == reading.id,
           let detailRow = collections.debugDetailRows.first(where: { !$0.debugMigrateButton.isHidden }) {
            setScrollDocumentY(16)
            let before = scrollDocumentY()
            detailRow.debugMigrateButton.performClick(nil)
            layoutNow()
            expectInlinePalette(
                collections.debugPalette,
                below: detailRow,
                "合集详情任务行「迁移」面板紧贴该任务下方展开"
            )
            expect(abs(scrollDocumentY() - before) <= 1, "合集详情打开行内面板保持滚动位置不变")
            expectPageLayoutOK("合集详情行内面板布局不重叠不溢出")
            detailRow.debugMigrateButton.performClick(nil)
            layoutNow()
            expect(collections.debugPalette == nil, "再次点击合集详情「迁移」可收起行内面板")
        } else {
            expect(false, "找不到合集详情可迁移任务行")
        }
    }

    // MARK: - Index

    private func checkIndex() {
        rootView.debugIndexTabButton.performClick(nil)
        layoutNow()
        guard let index = rootView.indexView else {
            expect(false, "找不到索引视图")
            return
        }
        expect(
            rootView.debugActiveTab == .index
                && rootView.debugActiveDocument === index
                && rootView.debugIndexTabButton.isSelected,
            "顶部标签切换到索引页并高亮"
        )
        let allItems = store.indexItems()
        expect(
            index.debugRows.count == allItems.count
                && index.debugSummaryLabel.stringValue.contains("共 \(allItems.count) 条索引")
                && index.debugGroupHeaders.isEmpty == false,
            "索引自动汇总全部日志、合集与反思并按月份分组"
        )
        expectPageLayoutOK("索引页布局不重叠不溢出")

        // Live search.
        index.debugSearchBar.textField.stringValue = "书摘"
        index.debugSearchBar.onTextChanged?("书摘")
        layoutNow()
        expect(
            index.query == "书摘"
                && index.debugRows.isEmpty == false
                && index.debugRows.allSatisfy { $0.item.searchText.localizedCaseInsensitiveContains("书摘") }
                && index.debugSummaryLabel.stringValue.contains("搜索「书摘」"),
            "索引搜索按关键字过滤日志、合集与反思"
        )
        expectPageLayoutOK("索引搜索结果布局正常")
        index.debugSearchBar.textField.stringValue = "一定不存在的关键字"
        index.debugSearchBar.onTextChanged?("一定不存在的关键字")
        layoutNow()
        expect(index.debugRows.isEmpty && index.debugEmptyLabel.isHidden == false, "索引搜索无结果显示空状态")
        index.setQuery("")
        layoutNow()
        expect(index.debugRows.count == store.indexItems().count && index.debugEmptyLabel.isHidden, "清空搜索恢复全部索引")

        // Scroll restore when jumping from Index.
        layoutNow()
        let indexMaxY = max(0, (rootView.debugScrollView.documentView?.frame.height ?? 0) - rootView.debugScrollView.contentSize.height)
        if indexMaxY > 40 {
            setScrollDocumentY(40)
        }
        let savedIndexY = scrollDocumentY()

        // Jump to a daily reflection.
        guard let dailyReflectionItem = index.debugRows.first(where: {
            $0.item.isReflection && $0.item.target == .daily(today)
        }) else {
            expect(false, "索引中找不到今天的日反思")
            return
        }
        dailyReflectionItem.debugOpenButton.performClick(nil)
        layoutNow()
        expect(
            rootView.debugActiveTab == .journal
                && journal.debugMode == .daily
                && journal.debugDailyView?.date == today
                && active(journal.debugDailyButton),
            "点击日反思索引跳转到对应日记"
        )
        rootView.debugIndexTabButton.performClick(nil)
        layoutNow()
        expect(abs(scrollDocumentY() - savedIndexY) <= 1.5, "从索引跳转后返回仍恢复索引滚动位置")

        // Jump to a monthly reflection.
        let currentMonth = JournalMonth(date: today)
        guard let monthlyItem = index.debugRows.first(where: {
            $0.item.isReflection && $0.item.target == .monthly(currentMonth)
        }) else {
            expect(false, "索引中找不到本月月度反思")
            return
        }
        monthlyItem.debugOpenButton.performClick(nil)
        layoutNow()
        expect(
            rootView.debugActiveTab == .journal
                && journal.debugMode == .monthly
                && journal.debugMonthlyView?.month == currentMonth
                && active(journal.debugMonthlyButton),
            "点击月度反思索引跳转到对应月日志"
        )

        // Jump to a future log entry.
        rootView.debugIndexTabButton.performClick(nil)
        layoutNow()
        guard let futureItem = index.debugRows.first(where: {
            if case .future = $0.item.target,
               let entryID = $0.item.entryId,
               let entry = store.entry(id: entryID),
               entry.location.isFuture {
                return true
            }
            return false
        }), case .future(let futureMonth) = futureItem.item.target else {
            expect(false, "索引中找不到未来日志条目")
            return
        }
        futureItem.debugOpenButton.performClick(nil)
        layoutNow()
        expect(
            rootView.debugActiveTab == .journal
                && journal.debugMode == .future
                && journal.debugFutureView?.sections.contains(where: { $0.month == futureMonth }) == true,
            "点击未来日志索引跳转到对应月份的未来日志"
        )

        // Jump to a collection item.
        guard let reading = store.collections.first(where: { $0.name == "阅读计划" }) else { return }
        rootView.debugIndexTabButton.performClick(nil)
        layoutNow()
        guard let collectionItem = index.debugRows.first(where: {
            $0.item.target == .collection(reading.id) && $0.item.isReflection == false
        }) else {
            expect(false, "索引中找不到合集条目")
            return
        }
        collectionItem.debugOpenButton.performClick(nil)
        layoutNow()
        expect(
            rootView.debugActiveTab == .collections
                && rootView.collectionsView?.debugSelectedCollectionID == reading.id
                && rootView.collectionsView?.debugDetailTitleLabel.stringValue == "阅读计划",
            "点击合集索引跳转到对应合集详情"
        )
        expectPageLayoutOK("索引跳转后的合集详情布局正常")
    }

    // MARK: - Reflection save failure

    private func checkFailedReflections() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoFailUI-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let blocked = base.appendingPathComponent("blocked.json", isDirectory: true)
        try? FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let failingStore = BulletJournalStore(fileURL: blocked, calendar: calendar)
        failingStore.load()

        let daily = DailyLogView(store: failingStore, calendar: calendar, date: today)
        daily.frame = NSRect(x: 0, y: 0, width: 360, height: 900)
        let dailyHeight = daily.updateLayout(width: 360)
        daily.frame = NSRect(x: 0, y: 0, width: 360, height: dailyHeight)
        userEdit(daily.debugReflectionEditor, "保存失败时要保留的日反思草稿")
        daily.debugSaveReflectionButton.performClick(nil)
        expect(
            failingStore.dailyReflection(on: today) == nil
                && daily.debugReflectionEditor.string == "保存失败时要保留的日反思草稿"
                && daily.debugReflectionStatusLabel.stringValue.contains("失败")
                && daily.debugReflectionStatusLabel.stringValue.contains("草稿已保留"),
            "日反思保存失败时保留草稿并显示重试/放弃提示"
        )
        daily.debugSaveReflectionButton.performClick(nil)
        expect(daily.debugReflectionEditor.string == "保存失败时要保留的日反思草稿", "日反思保存失败后重试仍保留草稿")
        daily.debugDiscardReflectionButton.performClick(nil)
        expect(
            daily.debugReflectionEditor.string.isEmpty
                && daily.debugReflectionStatusLabel.stringValue.contains("放弃"),
            "日反思可明确放弃未保存草稿"
        )
        daily.layoutSubtreeIfNeeded()
        if let issue = deepLayoutIssue(in: daily, path: "FailingDaily") {
            expect(false, "保存失败反馈的日记布局异常：\(issue)")
        } else {
            expect(true, "保存失败反馈的日记布局不重叠不溢出")
        }

        let blockedMonthly = base.appendingPathComponent("blocked-monthly.json", isDirectory: true)
        try? FileManager.default.createDirectory(at: blockedMonthly, withIntermediateDirectories: true)
        let failingMonthlyStore = BulletJournalStore(fileURL: blockedMonthly, calendar: calendar)
        failingMonthlyStore.load()
        let monthly = MonthlyLogView(store: failingMonthlyStore, calendar: calendar, month: JournalMonth(date: today))
        monthly.frame = NSRect(x: 0, y: 0, width: 360, height: 1200)
        let monthlyHeight = monthly.updateLayout(width: 360)
        monthly.frame = NSRect(x: 0, y: 0, width: 360, height: monthlyHeight)
        userEdit(monthly.debugReviewEditor, "失败保留的月度回顾")
        userEdit(monthly.debugFocusEditor, "失败保留的下月重点")
        monthly.debugSaveReflectionButton.performClick(nil)
        expect(
            failingMonthlyStore.monthlyReflection(for: JournalMonth(date: today)) == nil
                && monthly.debugReviewEditor.string == "失败保留的月度回顾"
                && monthly.debugFocusEditor.string == "失败保留的下月重点"
                && monthly.debugReflectionStatusLabel.stringValue.contains("草稿已保留"),
            "月度反思保存失败时保留两份草稿并提示重试或放弃"
        )
        monthly.debugDiscardReflectionButton.performClick(nil)
        expect(
            monthly.debugReviewEditor.string.isEmpty
                && monthly.debugFocusEditor.string.isEmpty
                && monthly.debugReflectionStatusLabel.stringValue.contains("放弃"),
            "月度反思可明确放弃未保存草稿"
        )
    }

    // MARK: - Migration display

    private func checkMigrationDisplay() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoMigrationUI-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let legacyDate = LocalDate(year: 2026, month: 12, day: 20)
        let legacyJSON = """
        {
          "version": 1,
          "items": [
            {
              "id": "11111111-1111-4111-8111-111111111111",
              "title": "旧版待办迁移显示",
              "isDone": false,
              "createdAt": "2026-12-20T12:00:00Z"
            }
          ]
        }
        """
        let legacyURL = base.appendingPathComponent("todos.json")
        _ = try? legacyJSON.write(to: legacyURL, atomically: true, encoding: .utf8)
        let originalData = try? Data(contentsOf: legacyURL)
        let unchangedLegacy = ((try? Data(contentsOf: legacyURL)) ?? nil) == originalData
        let migratedStore = BulletJournalStore(fileURL: base.appendingPathComponent("journal.json"), calendar: calendar)
        let report = JournalMigration.migrateIfNeeded(dataDirectory: base, store: migratedStore, calendar: calendar)
        migratedStore.load()
        expect(
            report.performed
                && report.importedTodos == 1
                && report.backups.count == 1
                && migratedStore.entries.count == 1
                && unchangedLegacy,
            "首次启动把旧版待办迁入 journal.json，同时保留并备份原文件"
        )
        let view = DailyLogView(store: migratedStore, calendar: calendar, date: legacyDate)
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 700)
        let height = view.updateLayout(width: 360)
        view.frame = NSRect(x: 0, y: 0, width: 360, height: height)
        if let row = row(in: view.debugRows, title: "旧版待办迁移显示") {
            expect(
                row.debugDetailLabel.stringValue.contains("旧版记录"),
                "迁移后的条目在日记中显示只读旧版详情"
            )
        } else {
            expect(false, "迁移后的日记找不到旧版待办行")
        }
        view.layoutSubtreeIfNeeded()
        if let issue = deepLayoutIssue(in: view, path: "MigratedDaily") {
            expect(false, "迁移条目日记布局异常：\(issue)")
        } else {
            expect(true, "迁移条目日记布局不重叠不溢出")
        }
    }

    // MARK: - Write protection UI

    private func checkWriteProtectionUI() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoProtectionUI-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let journalURL = base.appendingPathComponent("journal.json")
        let unknownEnumJSON = """
        {
          "collections": [],
          "dailyReflections": [],
          "entries": [
            {
              "collectionIds": [],
              "createdAt": "2026-12-23T08:00:00.000Z",
              "id": "99999999-9999-4999-8999-999999999999",
              "kind": "futureTask",
              "location": { "date": "2026-12-23", "kind": "daily" },
              "state": "open",
              "text": "未知枚举保护样例",
              "updatedAt": "2026-12-23T08:00:00.000Z"
            }
          ],
          "monthlyReflections": [],
          "version": 1
        }
        """
        _ = try? unknownEnumJSON.write(to: journalURL, atomically: true, encoding: .utf8)
        let originalData = try? Data(contentsOf: journalURL)
        let protectedStore = BulletJournalStore(fileURL: journalURL, calendar: calendar)
        protectedStore.load()
        expect(
            protectedStore.writeProtection?.kind == .unknownEnumValue
                && !protectedStore.isWritable,
            "未知枚举值进入兼容性写保护而不是损坏恢复"
        )

        let incompatibleURL = base.appendingPathComponent("incompatible.json")
        let incompatibleJSON = """
        {"version":1,"entries":[],"collections":[],"dailyReflections":[]}
        """
        _ = try? incompatibleJSON.write(to: incompatibleURL, atomically: true, encoding: .utf8)
        let incompatibleOriginal = try? Data(contentsOf: incompatibleURL)
        let incompatibleStore = BulletJournalStore(fileURL: incompatibleURL, calendar: calendar)
        incompatibleStore.load()
        expect(
            incompatibleStore.writeProtection?.kind == .incompatibleStructure
                && !incompatibleStore.isWritable
                && incompatibleStore.lastLoadIssue?.contains("monthlyReflections") == true
                && ((try? Data(contentsOf: incompatibleURL)) ?? nil) == incompatibleOriginal,
            "语法合法但缺少必要字段的日志进入结构不兼容写保护且保留原文件"
        )

        let root = RootView(
            frame: NSRect(x: 0, y: 0, width: 420, height: 820),
            store: protectedStore,
            calendar: calendar
        )
        var retryCount = 0
        root.onRetryDataProtection = { retryCount += 1 }
        root.reloadAll()
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()

        let banner = root.debugProtectionBanner
        expect(
            !banner.isHidden
                && banner.protection?.kind == .unknownEnumValue
                && banner.debugMessageLabel.stringValue.contains("未知类型")
                && (banner.debugActionButton as? PillButton)?.titleText == "重新载入"
                && banner.debugActionButton.isEnabled,
            "写保护横幅持续显示原因并提供重新载入入口"
        )
        banner.debugActionButton.performClick(nil)
        expect(retryCount == 1, "写保护横幅按钮触发重新载入回调")
        expect(
            root.debugPinButton.isEnabled
                && root.debugCloseButton.isEnabled
                && root.debugJournalTabButton.isEnabled
                && root.debugCollectionsTabButton.isEnabled
                && root.debugIndexTabButton.isEnabled,
            "写保护下窗口控制与页签仍可操作"
        )
        expect(
            ((try? Data(contentsOf: journalURL)) ?? nil) == originalData,
            "写保护界面操作后原日志文件字节保持不变"
        )

        guard let daily = root.journalView?.debugDailyView else {
            expect(false, "写保护下找不到日记页")
            return
        }
        let rapid = daily.debugRapidPanel
        expect(
            !rapid.debugInputBar.debugTextField.isEnabled
                && !rapid.debugInputBar.debugTextField.isEditable
                && !rapid.debugInputBar.debugSubmitButton.isEnabled
                && !rapid.debugInputBar.debugSubmit(),
            "写保护下日记快速记录输入与提交被禁用"
        )
        expect(
            !rapid.debugRecordDatePicker.isEnabled
                && !rapid.debugCollectionPicker.debugPopup.isEnabled
                && !rapid.debugEventPicker.debugPopup.isEnabled,
            "写保护下记录日期、合集与事件选择器被禁用"
        )
        expect(
            !daily.debugReflectionEditor.debugIsEditable
                && !daily.debugSaveReflectionButton.isEnabled,
            "写保护下日反思编辑与保存被禁用"
        )

        root.journalView?.debugMonthlyButton.performClick(nil)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        if let monthly = root.journalView?.debugMonthlyView {
            expect(
                !monthly.debugRapidPanel.debugInputBar.debugSubmitButton.isEnabled
                    && !monthly.debugReviewEditor.debugIsEditable
                    && !monthly.debugFocusEditor.debugIsEditable
                    && !monthly.debugSaveReflectionButton.isEnabled
                    && !monthly.debugMigrateMonthButton.isEnabled,
                "写保护下月日志快速记录、迁移与月度反思被禁用"
            )
        } else {
            expect(false, "写保护下找不到月日志页")
        }

        root.journalView?.debugFutureButton.performClick(nil)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        if let future = root.journalView?.debugFutureView, let section = future.debugSections.first {
            expect(
                !section.debugInputBar.debugTextField.isEnabled
                    && !section.debugInputBar.debugSubmitButton.isEnabled
                    && !section.debugCollectionPicker.debugPopup.isEnabled
                    && !section.debugEventPicker.debugPopup.isEnabled,
                "写保护下未来日志各月份输入与选择器被禁用"
            )
        } else {
            expect(false, "写保护下找不到未来日志月份分区")
        }

        root.debugCollectionsTabButton.performClick(nil)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        if let collections = root.collectionsView {
            expect(
                root.debugActiveTab == .collections
                    && !collections.debugNewButton.isEnabled
                    && !collections.debugFormBar.debugTextField.isEnabled
                    && !collections.debugFormBar.debugSubmitButton.isEnabled
                    && !collections.debugIsCreatingCollection
                    && !banner.isHidden,
                "写保护下合集新建与详情修改被禁用但页签可切换且横幅持续显示"
            )
        } else {
            expect(false, "写保护下找不到合集页")
        }
        root.debugJournalTabButton.performClick(nil)
        root.journalView?.debugDailyButton.performClick(nil)
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        expectPageLayoutOK("写保护横幅与禁用状态页面布局正常")

        let originalScale = Double(Typography.scale)
        for scale in [1.0, 2.0] {
            Typography.applyScale(CGFloat(scale))
            root.applyTypographyChange()
            let minSize = WindowGeometry.minimumSize(fontScale: CGFloat(scale))
            root.frame = NSRect(
                x: 0,
                y: 0,
                width: max(360, minSize.width),
                height: max(760, minSize.height)
            )
            root.needsLayout = true
            root.layoutSubtreeIfNeeded()
            if let issue = deepLayoutIssue(in: root, path: "ProtectedRoot") {
                expect(false, "写保护横幅在 \(Int(scale * 100))% 字体下布局异常：\(issue)")
            } else {
                expect(true, "写保护横幅在 \(Int(scale * 100))% 字体下不重叠不溢出")
            }
        }
        Typography.applyScale(CGFloat(originalScale))

        let retryBanner = WriteProtectionBanner(
            frame: NSRect(x: 0, y: 0, width: 360, height: 120)
        )
        retryBanner.update(protection: JournalWriteProtection(
            kind: .legacyMigrationFailed,
            title: "旧版数据迁移未完成",
            message: "备份失败，原文件已保留；请重试迁移。",
            canRetryMigration: true
        ))
        retryBanner.updateLayout(width: 360)
        expect(
            !retryBanner.isHidden
                && (retryBanner.debugActionButton as? PillButton)?.titleText == "重新尝试迁移"
                && retryBanner.debugMessageLabel.stringValue.contains("迁移"),
            "首次迁移失败横幅显示原因与重新尝试迁移入口"
        )
    }

    // MARK: - Shortcuts, appearance, pin & hide

    private func keyEquivalent(_ characters: String, modifiers: NSEvent.ModifierFlags = [.command]) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 0
        ) else { return false }
        return rootView.performKeyEquivalent(with: event)
    }

    private func checkShortcutsAppearanceAndPin() {
        let originalScale = Double(Typography.scale)
        let originalFrame = panel.frame
        rootView.debugIndexTabButton.performClick(nil)
        expect(keyEquivalent("1") && rootView.debugActiveTab == .journal, "⌘1 切换回日志")
        expect(keyEquivalent("2") && rootView.debugActiveTab == .collections, "⌘2 切换到合集")
        expect(keyEquivalent("3") && rootView.debugActiveTab == .index, "⌘3 切换到索引")
        expect(keyEquivalent("1") && rootView.debugActiveTab == .journal, "⌘1 再次切换回日志")

        // Pin toggle persists and changes window level.
        let initialPinned = rootView.pinned
        rootView.debugPinButton.performClick(nil)
        let toggledPinned = rootView.pinned
        expect(toggledPinned != initialPinned && panel.level == TodoPanel.level(pinned: toggledPinned), "点击图钉切换置顶状态与窗口层级")
        if let data = try? Data(contentsOf: dataDirectory.appendingPathComponent("settings.json")),
           let settings = try? JSONDecoder().decode(AppSettings.self, from: data) {
            expect(settings.pinned == toggledPinned, "置顶偏好立即写入 settings.json")
        } else {
            expect(false, "读取 settings.json 失败")
        }
        rootView.debugPinButton.performClick(nil)
        expect(rootView.pinned == initialPinned, "再次点击图钉恢复原置顶状态")

        // Close and reopen like a regular application window.
        rootView.debugCloseButton.performClick(nil)
        expect(
            !panel.isVisible && NSApp.activationPolicy() == .regular,
            "点击关闭按钮关闭窗口，但应用仍驻留 Dock 与菜单栏"
        )
        _ = appDelegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        layoutNow()
        expect(
            panel.isVisible
                && panel.level == TodoPanel.level(pinned: rootView.pinned)
                && NSApp.activationPolicy() == .regular,
            "点击 Dock 图标（重新打开）恢复普通应用窗口并保持当前置顶设置"
        )
        appDelegate.debugShowPanelForTest()
        layoutNow()

        // Font shortcuts.
        expect(keyEquivalent("+") && Int((Typography.scale * 100).rounded()) == min(200, Int((originalScale * 100).rounded()) + 5), "⌘+ 放大字体 5%")
        expect(keyEquivalent("-") && Int((Typography.scale * 100).rounded()) == Int((originalScale * 100).rounded()), "⌘- 缩小字体 5%")
        expect(keyEquivalent("0") && Typography.scalePercent == 100, "⌘0 恢复默认字体 100%")
        if let data = try? Data(contentsOf: dataDirectory.appendingPathComponent("settings.json")),
           let settings = try? JSONDecoder().decode(AppSettings.self, from: data) {
            expect(abs(settings.fontScale - 1.0) < 0.001, "字体缩放设置持久化到 settings.json")
        } else {
            expect(false, "字体缩放后 settings.json 无法读取")
        }
        // Restore the original scale for subsequent tests.
        rootView.onSetFontScale?(originalScale)
        panel.setFrame(originalFrame, display: true)
        layoutNow()
        expect(
            abs(Double(Typography.scale) - originalScale) < 0.001 && panel.frame.size == originalFrame.size,
            "快捷键测试后可恢复原字体比例与窗口尺寸"
        )
    }

    // MARK: - Adaptive layouts

    private func checkAdaptiveLayouts() {
        let originalScale = Double(Typography.scale)
        let originalFrame = panel.frame
        let screen = panel.screen ?? NSScreen.main
        // Long title for wrap checks at every scale/width.
        if let existing = store.dailyEntries(on: today).first(where: { $0.kind == .task }) {
            _ = store.updateEntry(id: existing.id, text: "一条用于检查窄窗口和较大字体自动换行的较长任务标题，确认末尾的文字不会被截断")
        }
        rootView.reloadAll()

        let scales: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]
        for scale in scales {
            rootView.onSetFontScale?(scale)
            let minSize = WindowGeometry.minimumSize(fontScale: CGFloat(scale))
            let maxSize = WindowGeometry.maximumSize(for: screen)
            var widths: [CGFloat] = [min(maxSize.width, minSize.width)]
            let extraWidths: [CGFloat] = [max(minSize.width, 376), max(minSize.width, 520)]
            for width in extraWidths where width <= maxSize.width + 0.5 {
                let clamped = min(max(width, minSize.width), maxSize.width)
                if !widths.contains(where: { abs($0 - clamped) < 0.5 }) { widths.append(clamped) }
            }
            var heights: [CGFloat] = [min(maxSize.height, minSize.height)]
            if minSize.height + 1 < max(minSize.height, 680) {
                heights.append(min(max(minSize.height, 680), maxSize.height))
            }
            var issues: [String] = []
            var checkedPages = 0
            for width in widths {
                for height in heights {
                    let frame = NSRect(
                        x: originalFrame.minX,
                        y: originalFrame.maxY - height,
                        width: width,
                        height: height
                    )
                    panel.setFrame(frame, display: false)
                    layoutNow()
                    // Journal: daily, monthly, future.
                    for (button, name) in [
                        (journal.debugDailyButton, "日记"),
                        (journal.debugMonthlyButton, "月日志"),
                        (journal.debugFutureButton, "未来日志")
                    ] {
                        button.performClick(nil)
                        layoutNow()
                        checkedPages += 1
                        if let issue = pageLayoutIssue() {
                            issues.append("\(Int(scale * 100))% \(Int(width))×\(Int(height)) \(name): \(issue)")
                        }
                    }
                    // Collections list and a detail view.
                    rootView.debugCollectionsTabButton.performClick(nil)
                    layoutNow()
                    checkedPages += 1
                    if let issue = pageLayoutIssue() {
                        issues.append("\(Int(scale * 100))% \(Int(width))×\(Int(height)) 合集列表: \(issue)")
                    }
                    if let reading = store.collections.first(where: { $0.name == "阅读计划" }) {
                        rootView.collectionsView?.open(collectionID: reading.id)
                        layoutNow()
                        checkedPages += 1
                        if let issue = pageLayoutIssue() {
                            issues.append("\(Int(scale * 100))% \(Int(width))×\(Int(height)) 合集详情: \(issue)")
                        }
                        rootView.collectionsView?.open(collectionID: nil)
                        layoutNow()
                    }
                    // Index.
                    rootView.debugIndexTabButton.performClick(nil)
                    layoutNow()
                    checkedPages += 1
                    if let issue = pageLayoutIssue() {
                        issues.append("\(Int(scale * 100))% \(Int(width))×\(Int(height)) 索引: \(issue)")
                    }
                    // Inline palette at this scale.
                    rootView.debugJournalTabButton.performClick(nil)
                    layoutNow()
                    journal.debugDailyButton.performClick(nil)
                    layoutNow()
                    if let daily = journal.debugDailyView,
                       let taskRow = daily.debugRows.first(where: { $0.entry.kind == .task && $0.entry.state == .open }) {
                        taskRow.debugMigrateButton.performClick(nil)
                        layoutNow()
                        checkedPages += 1
                        if let issue = pageLayoutIssue() {
                            issues.append("\(Int(scale * 100))% \(Int(width))×\(Int(height)) 迁移面板: \(issue)")
                        }
                        daily.debugPalette?.debugCancelButton.performClick(nil)
                        layoutNow()
                    }
                }
            }
            expect(
                issues.isEmpty,
                "\(Int(scale * 100))% 字体下多种窗口宽高与全部页面（含迁移面板）自适应布局不重叠不溢出（检查 \(checkedPages) 组）"
                    + (issues.first.map { "：\($0)" } ?? "")
            )
        }
        rootView.onSetFontScale?(originalScale)
        panel.setFrame(originalFrame, display: true)
        rootView.debugJournalTabButton.performClick(nil)
        journal.debugDailyButton.performClick(nil)
        layoutNow()
        expectPageLayoutOK("恢复原始字体与窗口尺寸后页面布局正常")
    }
}

private extension CollectionRowView {
    var debugCollection: JournalCollection { collection }
}
