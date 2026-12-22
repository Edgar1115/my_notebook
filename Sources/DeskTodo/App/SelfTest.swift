import AppKit
import CoreGraphics
import DeskTodoCore

/// In-process smoke test for the real views and controls. It runs against a
/// throwaway data directory and exits with a non-zero code on any failure.
final class SelfTestRunner {
    private let panel: TodoPanel
    private let rootView: RootView
    private let store: TodoStore
    private let weeklyStore: WeeklyPlanStore
    private let dataDirectory: URL
    private let todoFileURL: URL
    private let weeklyFileURL: URL

    private var passed = 0
    private var failures: [String] = []

    init(
        panel: TodoPanel,
        rootView: RootView,
        store: TodoStore,
        weeklyStore: WeeklyPlanStore,
        dataDirectory: URL
    ) {
        self.panel = panel
        self.rootView = rootView
        self.store = store
        self.weeklyStore = weeklyStore
        self.dataDirectory = dataDirectory
        self.todoFileURL = dataDirectory.appendingPathComponent("todos.json")
        self.weeklyFileURL = dataDirectory.appendingPathComponent("weekly-plans.json")
    }

    func run() -> Int32 {
        print("Desk Todo 自检")
        panel.makeKeyAndOrderFront(nil)
        rootView.layoutSubtreeIfNeeded()

        checkWindowGeometry()
        checkInputAndPersistence()
        checkToggleAndSections()
        checkInlineEditing()
        checkLongTitleWrapAndDelete()
        checkClearCompleted()
        checkAllDoneAndUncomplete()
        checkBlankEditAndCancel()
        checkClickAwayCommit()
        checkPinToggle()
        checkClickToRaise()
        checkFinalDeleteAndBlankInput()
        checkWeeklyTabAndGeneration()
        checkWeeklyToggleStatsAndPersistence()
        checkWeeklyNavigationAndWeekView()
        checkWeeklyReviewAndCategories()
        checkWeeklyMinLayout()
        checkEditorSheetsLayout()
        checkImportCommandLockBehavior()
        checkWeeklySaveFailureUI()
        checkWeeklyEditorActualOnlyEdit()
        checkWeeklyReviewSaveStates()
        checkWeeklyReviewFailureNavigation()
        checkWeeklyErrorFeedback()
        checkTaskTimerAndGlobalBar()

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

    // MARK: - Checks

    private func checkWindowGeometry() {
        guard let main = NSScreen.main else {
            expect(false, "找不到主屏幕")
            return
        }
        let frame = WindowGeometry.defaultFrame(on: main)
        expect(frame.size == WindowGeometry.defaultSize, "默认窗口尺寸为 376×620")
        let restored = WindowGeometry.initialFrame(
            saved: FrameState(frame),
            screens: NSScreen.screens,
            mainScreen: main
        )
        expect(restored == frame, "保存的窗口位置与大小可还原")
        let rescued = WindowGeometry.initialFrame(
            saved: FrameState(CGRect(x: -40000, y: -40000, width: 100, height: 100)),
            screens: NSScreen.screens,
            mainScreen: main
        )
        expect(rescued.size == WindowGeometry.defaultSize, "离屏或过小的窗口会回退到默认值")

        expect(AppSettings().pinned == false, "默认偏好为桌面层（不置顶）")
        let desktopLevel = NSWindow.Level(
            rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        )
        expect(TodoPanel.level(pinned: false) == desktopLevel, "桌面层位于壁纸和桌面图标之上")
        expect(TodoPanel.level(pinned: true) == .floating, "始终置顶使用悬浮窗口层级")
        expect(desktopLevel.rawValue < NSWindow.Level.normal.rawValue, "桌面层低于所有普通窗口")
    }

    private func checkInputAndPersistence() {
        let editor = NSTextView()
        rootView.debugInputField.stringValue = "任务 A"
        let handled = rootView.control(
            rootView.debugInputField,
            textView: editor,
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        expect(handled, "输入框拦截回车")
        expect(rootView.debugInputField.stringValue.isEmpty, "提交后输入框清空")
        expect(store.items.map(\.title) == ["任务 A"], "回车添加任务 A")
        expect(jsonContains("任务 A"), "新增任务立即写入 todos.json")

        rootView.debugInputField.stringValue = "  任务   B  "
        _ = rootView.control(
            rootView.debugInputField,
            textView: editor,
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        expect(store.pending.map(\.title) == ["任务 B", "任务 A"], "新任务置顶并压缩多余空白")
        expect(rootView.debugList.debugRows.count == 2, "列表渲染全部待办行")

        let before = store.totalCount
        rootView.debugInputField.stringValue = "   \n  "
        _ = rootView.control(
            rootView.debugInputField,
            textView: editor,
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        expect(store.totalCount == before, "空白输入不会创建任务")
    }

    private func checkToggleAndSections() {
        guard let firstRow = rootView.debugList.debugRows.first else {
            expect(false, "找不到待办行以测试勾选")
            return
        }
        firstRow.debugCheckButton.performClick(nil)
        expect(store.pending.map(\.title) == ["任务 A"], "点击复选框后 B 离开待办区")
        expect(store.completed.map(\.title) == ["任务 B"], "B 进入已完成区")
        expect(rootView.debugList.debugHeaders.count == 1, "出现已完成分区标题")
        expect(rootView.debugList.debugRows.count == 2, "已完成任务仍渲染为一行")
        if let pendingRow = rootView.debugList.debugRows.first,
           let completedRow = rootView.debugList.debugRows.last {
            expect(pendingRow.item.isDone == false && completedRow.item.isDone == true, "待办行排在已完成行之前")
        }
        expect(jsonContains("\"isDone\" : true"), "完成状态写入磁盘")
    }

    private func checkInlineEditing() {
        guard let rowA = rootView.debugList.debugRows.first(where: { !$0.item.isDone }) else {
            expect(false, "找不到待办 A 以测试行内编辑")
            return
        }
        rowA.beginEditingForDebug()
        guard let field = rowA.debugEditField else {
            expect(false, "进入行内编辑后应创建编辑框")
            return
        }
        expect(field.stringValue == "任务 A", "编辑框带入原任务标题")
        field.stringValue = "  任务 A 已编辑  "
        let handled = rowA.control(
            field,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        expect(handled, "行内编辑拦截回车")
        expect(store.pending.map(\.title) == ["任务 A 已编辑"], "回车提交编辑并规范空白")
        expect(jsonContains("任务 A 已编辑"), "编辑结果写入磁盘")
        expect(rootView.debugList.debugRows.count == 2, "编辑后列表行数保持不变")
    }

    private func checkLongTitleWrapAndDelete() {
        let longTitle = "这是一条很长的待办，用来确认标题在卡片里会自动换行，并且不会盖住下面的任务、复选框或删除按钮。"
        submit(longTitle)
        guard let longRow = rootView.debugList.debugRows.first else {
            expect(false, "找不到长标题行")
            return
        }
        expect(longRow.item.title == longTitle, "长标题完整保存")
        expect(longRow.frame.height > 50, "长标题自动换行并撑高行")
        longRow.setHoveredForDebug(true)
        expect(!longRow.debugDeleteButton.isHidden && longRow.debugDeleteButton.isEnabled, "悬停显示可用的删除按钮")
        longRow.debugDeleteButton.performClick(nil)
        expect(store.pending.map(\.title) == ["任务 A 已编辑"], "垃圾桶按钮删除长任务")
        expect(rootView.debugList.debugRows.count == 2, "删除后列表为一条待办加一条已完成")
    }

    private func checkClearCompleted() {
        guard let header = rootView.debugList.debugHeaders.first else {
            expect(false, "找不到已完成分区")
            return
        }
        header.debugClearButton.performClick(nil)
        expect(store.completedCount == 0, "清除已完成移除已完成任务")
        expect(rootView.debugList.debugHeaders.isEmpty, "清空后已完成分区消失")
        expect(rootView.debugList.debugRows.count == 1, "只剩一条待办行")
    }

    private func checkAllDoneAndUncomplete() {
        guard let row = rootView.debugList.debugRows.first else {
            expect(false, "找不到最后一条待办")
            return
        }
        row.debugCheckButton.performClick(nil)
        expect(store.pending.isEmpty && store.completed.map(\.title) == ["任务 A 已编辑"], "最后一条待办可被勾选完成")
        expect(rootView.debugList.debugHeaders.count == 1, "全部完成时仍展示已完成分区")
        guard let doneRow = rootView.debugList.debugRows.first else {
            expect(false, "全部完成后找不到已完成行")
            return
        }
        doneRow.debugCheckButton.performClick(nil)
        expect(store.pending.map(\.title) == ["任务 A 已编辑"] && store.completed.isEmpty, "再次点击可取消完成")
    }

    private func checkBlankEditAndCancel() {
        guard let revertRow = rootView.debugList.debugRows.first else {
            expect(false, "找不到待办行以测试空白编辑")
            return
        }
        revertRow.beginEditingForDebug()
        if let field = revertRow.debugEditField {
            field.stringValue = "   \n  "
            _ = revertRow.control(
                field,
                textView: NSTextView(),
                doCommandBy: #selector(NSResponder.insertNewline(_:))
            )
        } else {
            expect(false, "空白编辑时编辑框不存在")
        }
        expect(store.pending.map(\.title) == ["任务 A 已编辑"], "空标题不会覆盖原任务")

        guard let cancelRow = rootView.debugList.debugRows.first else {
            expect(false, "找不到待办行以测试取消编辑")
            return
        }
        cancelRow.beginEditingForDebug()
        if let field = cancelRow.debugEditField {
            field.stringValue = "不应保存"
            _ = cancelRow.control(
                field,
                textView: NSTextView(),
                doCommandBy: #selector(NSResponder.cancelOperation(_:))
            )
        } else {
            expect(false, "取消编辑时编辑框不存在")
        }
        expect(store.pending.map(\.title) == ["任务 A 已编辑"], "Esc 取消编辑不保存")
        expect(cancelRow.debugEditField == nil, "取消后行内编辑框被移除")
    }

    private func checkClickAwayCommit() {
        guard let row = rootView.debugList.debugRows.first else {
            expect(false, "找不到待办行以测试失焦保存")
            return
        }
        let window = panel
        row.beginEditingForDebug()
        guard let field = row.debugEditField else {
            expect(false, "失焦测试时编辑框不存在")
            return
        }
        field.stringValue = "任务 A 点击别处保存"
        // Exactly what happens when the user clicks another control: the
        // field editor loses first responder status to the input field.
        window.makeFirstResponder(rootView.debugInputField)
        expect(store.pending.map(\.title) == ["任务 A 点击别处保存"], "点击别处会提交行内编辑")
        expect(
            window.firstResponder === rootView.debugInputField.currentEditor(),
            "提交编辑不会抢走新控件的焦点"
        )
        expect(rootView.debugList.debugRows.first?.item.title == "任务 A 点击别处保存", "失焦提交后列表刷新")
    }

    private func checkPinToggle() {
        let pinnedBefore = rootView.pinned
        rootView.debugPinButton.performClick(nil)
        let pinnedAfter = rootView.pinned
        expect(pinnedAfter != pinnedBefore, "点击图钉切换始终置顶状态")
        expect(panel.level == TodoPanel.level(pinned: pinnedAfter), "图钉切换后窗口层级同步变化")
        expect(panel.isVisible, "切换置顶状态后卡片仍然可见")

        rootView.debugPinButton.performClick(nil)
        expect(rootView.pinned == pinnedBefore, "再次点击图钉恢复原状态")
        expect(panel.level == TodoPanel.level(pinned: pinnedBefore), "恢复后窗口回到对应层级")
        expect(panel.isVisible, "恢复后卡片仍然可见")
    }

    private func checkClickToRaise() {
        expect(!rootView.pinned, "点击浮起测试前卡片未置顶")
        expect(panel.level == TodoPanel.level(pinned: false), "未置顶时卡片停在桌面层")

        // A real mouse-down event through TodoPanel.sendEvent, targeting the
        // non-interactive footer so nothing in the list changes.
        expect(rootView.hitTest(NSPoint(x: 20, y: rootView.bounds.height - 20)) === rootView,
               "页脚空白处由卡片本身接收点击")
        clickCard()
        expect(panel.level == TodoPanel.level(pinned: true), "点击桌面层卡片后浮到普通窗口之上")
        expect(panel.level.rawValue > NSWindow.Level.normal.rawValue, "临时浮起层级高于普通窗口")
        expect(panel.isVisible, "点击浮起后卡片仍然可见")
        expect(!rootView.pinned, "点击浮起不会改变「始终置顶」偏好")

        // Leaving for another app/window returns it to the desktop layer.
        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        expect(panel.level == TodoPanel.level(pinned: false), "切到其他应用后卡片回到桌面层")
        expect(panel.isVisible, "回到桌面层后卡片仍然可见")

        // Always-on-top keeps floating after switching away.
        rootView.debugPinButton.performClick(nil)
        expect(rootView.pinned, "图钉可切换为始终置顶")
        clickCard()
        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        expect(panel.level == TodoPanel.level(pinned: true), "始终置顶时切走仍保持悬浮层级")
        rootView.debugPinButton.performClick(nil)
        expect(
            !rootView.pinned && panel.level == TodoPanel.level(pinned: false),
            "取消始终置顶后回到桌面层"
        )
    }

    private func checkFinalDeleteAndBlankInput() {
        guard let row = rootView.debugList.debugRows.first else {
            expect(false, "找不到最后一条待办以测试删除")
            return
        }
        row.setHoveredForDebug(true)
        row.debugDeleteButton.performClick(nil)
        expect(store.totalCount == 0, "删除最后一条任务后列表为空")
        expect(rootView.debugList.debugRows.isEmpty, "空列表不再保留行视图")

        rootView.debugInputField.stringValue = "   "
        _ = rootView.control(
            rootView.debugInputField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        expect(store.totalCount == 0, "只含空格的输入不会创建任务")
    }

    // MARK: - Weekly plan

    private var weeklyToday: LocalDate { weeklyStore.today }
    private var weeklyCurrentStart: LocalDate { weeklyStore.currentWeekStart }

    private func weeklyJSONContains(_ needle: String) -> Bool {
        guard let data = try? Data(contentsOf: weeklyFileURL),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        return text.contains(needle)
    }

    private func reloadWeekly() -> WeeklyPlanView? {
        rootView.reloadAll()
        return rootView.weeklyView
    }

    private func checkWeeklyTabAndGeneration() {
        rootView.debugWeeklyTabButton.performClick(nil)
        guard let weekly = rootView.weeklyView else {
            expect(false, "点击周计划标签后应创建周计划视图")
            return
        }
        expect(rootView.debugActiveTab == .weekly, "点击周计划标签切换标签页")
        expect(rootView.debugInputHidden && rootView.debugTodoListHidden, "周计划标签下隐藏待办输入框和列表")
        expect(!weekly.isHidden, "周计划视图可见")
        expect(weekly.selectedDate == weeklyToday, "周计划默认选中今天")
        expect(weekly.selectedWeekStart == weeklyCurrentStart, "周计划默认显示本周")
        expect(weekly.dayStrip.debugDates.count == 7, "日期选择器展示周一至周日 7 天")
        expect(weekly.dayStrip.debugDates.first == weeklyCurrentStart, "日期范围从周一开始")
        expect(weekly.dayStrip.debugSelectedDate == weeklyToday, "日期选择器高亮今天")
        expect(weekly.documentView.debugShowsDayEmptyState, "没有任务的日期显示空状态")

        let weekday = weeklyToday.weekday(calendar: weeklyStore.calendar)
        let template = weeklyStore.addTemplate(
            title: "周计划自检",
            categoryId: TaskCategory.jobSearchID,
            weekdays: Weekday.allCases,
            startMinute: 9 * 60,
            durationMinutes: 60,
            appliedInWeekStarting: weeklyCurrentStart,
            from: weeklyToday
        )
        expect(template != nil, "可创建周期任务模板")
        expect(weeklyStore.templates.count == 1, "周期模板保存到数据层")
        let todays = weeklyStore.occurrences(on: weeklyToday)
        expect(todays.contains(where: { $0.title == "周计划自检" && $0.startMinute == 540 }), "新周期任务排入所选日期")
        expect(todays.allSatisfy { $0.date == weeklyToday }, "所选日期的任务只属于这一天")

        let oneOff = weeklyStore.addOneOff(
            date: weeklyToday,
            title: "单次自检",
            categoryId: TaskCategory.readingID,
            startMinute: 8 * 60,
            durationMinutes: 25
        )
        expect(oneOff != nil, "可添加单次任务")
        _ = reloadWeekly()
        guard let weeklyAfter = rootView.weeklyView else { return }
        expect(!weeklyAfter.documentView.debugShowsDayEmptyState, "有任务后空状态消失")
        let rows = weeklyAfter.documentView.debugRows
        expect(rows.count == 2, "当日列表渲染两条任务")
        expect(rows.map(\.occurrence.title) == ["单次自检", "周计划自检"], "任务按计划时间排序")
        expect(rows.first?.occurrence.startMinute == 480 && rows.last?.occurrence.startMinute == 540, "较早的任务排在前")
        expect(rows.first?.occurrence.templateId == nil, "单次任务不属于周期模板")
        expect(rows.last?.occurrence.templateId == template?.id, "周期任务关联模板")

        expect(FileManager.default.fileExists(atPath: weeklyFileURL.path), "周计划写入 weekly-plans.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: weeklyFileURL.path),
           let permissions = attrs[.posixPermissions] as? NSNumber {
            expect(permissions.intValue & 0o777 == 0o600, "周计划文件权限为 0600")
        } else {
            expect(false, "无法读取周计划文件权限")
        }
        expect(weeklyJSONContains("\"version\" : 1"), "周计划文件包含版本号")
        expect(weeklyJSONContains("周计划自检"), "周计划内容立即落盘")
        _ = weekday
    }

    private func checkWeeklyToggleStatsAndPersistence() {
        guard let weekly = rootView.weeklyView else {
            expect(false, "周计划视图不存在")
            return
        }
        guard let oneOffRow = weekly.documentView.debugRows.first(where: { $0.occurrence.title == "单次自检" }) else {
            expect(false, "找不到单次自检任务行")
            return
        }
        let oneOffId = oneOffRow.occurrence.id
        oneOffRow.debugCheckButton.performClick(nil)
        let occurrence = weeklyStore.occurrence(id: oneOffId)
        expect(occurrence?.isDone == true, "点击复选框完成任务")
        expect(occurrence?.completedAt != nil, "完成时记录完成时间")
        expect(occurrence?.actualMinutes == nil, "勾选完成不会自动填入实际时长")
        let afterToggle = reloadWeekly()
        expect(afterToggle?.documentView.debugStatRows.first?.title.contains("当日完成率 50%") == true, "当日完成率随勾选更新")
        let metaBefore = afterToggle?.documentView.debugStatRows.first?.meta ?? ""
        expect(metaBefore.contains("计划 85 分钟"), "统计展示计划总时长")
        expect(metaBefore.contains("已勾选计划 25 分钟"), "统计区分已勾选任务的计划时长")
        expect(metaBefore.contains("实际未记录"), "未记录实际时长时明确显示未记录")

        expect(weeklyStore.setActualMinutes(id: oneOffId, minutes: 20), "可单独记录实际学习时长")
        let afterActual = reloadWeekly()
        let metaAfter = afterActual?.documentView.debugStatRows.first?.meta ?? ""
        expect(metaAfter.contains("实际 20 分钟"), "统计展示实际学习时长")
        expect(metaAfter.contains("计划 85 分钟"), "记录实际时长不改变计划时长")

        guard let recurringRow = afterActual?.documentView.debugRows.first(where: { $0.occurrence.title == "周计划自检" }) else {
            expect(false, "找不到周期自检任务行")
            return
        }
        recurringRow.debugCheckButton.performClick(nil)
        let afterAllDone = reloadWeekly()
        expect(afterAllDone?.documentView.debugStatRows.first?.title.contains("当日完成率 100%") == true, "全部完成后当日完成率为 100%")
        let weekMeta = afterAllDone?.documentView.debugStatRows.last?.meta ?? ""
        expect(weekMeta.contains("实际 20 分钟"), "本周统计汇总实际学习时长")

        // Category duration statistics.
        let categoryStats = afterAllDone?.documentView.debugCategoryStats ?? []
        let readingStat = categoryStats.first(where: { $0.name == "阅读" })
        expect(readingStat?.planned == 25, "分类统计汇总计划时长")
        expect(readingStat?.completedPlanned == 25, "分类统计区分已勾选任务的计划时长")
        expect(readingStat?.actual == 20 && readingStat?.actualRecorded == true, "分类统计单独汇总实际学习时长")
        let jobStat = categoryStats.first(where: { $0.name == "求职" })
        expect((jobStat?.planned ?? 0) >= 60, "周期任务计入对应分类的计划时长")
        expect(jobStat?.completedPlanned == 60, "勾选后分类的已勾选计划时长只统计已完成任务")
        expect((jobStat?.planned ?? 0) >= (jobStat?.completedPlanned ?? 0), "已勾选计划时长不超过分类计划总时长")

        // Persistence across a fresh store instance, with no duplicated generation.
        let persisted = WeeklyPlanStore(fileURL: weeklyFileURL, calendar: weeklyStore.calendar)
        persisted.load()
        expect(persisted.lastLoadIssue == nil, "重新加载周计划文件无错误")
        expect(persisted.templates.count == 1, "重新加载后周期模板仍在")
        let persistedToday = persisted.occurrences(on: weeklyToday)
        expect(persistedToday.count == 2, "重新加载后当日任务不丢失")
        expect(persistedToday.first(where: { $0.id == oneOffId })?.isDone == true, "重新加载后完成状态保留")
        expect(persistedToday.first(where: { $0.id == oneOffId })?.actualMinutes == 20, "重新加载后实际时长保留")
        let totalBefore = persisted.occurrences(inWeekStarting: weeklyCurrentStart).count
        _ = persisted.ensureWeek(startingAt: weeklyCurrentStart)
        expect(persisted.occurrences(inWeekStarting: weeklyCurrentStart).count == totalBefore, "重新打开本周不会重复生成周期任务")
        expect(weeklyJSONContains("\"isDone\" : true"), "完成状态写入周计划文件")
    }

    private func checkWeeklyNavigationAndWeekView() {
        guard let weekly = rootView.weeklyView else {
            expect(false, "周计划视图不存在")
            return
        }
        let start = weeklyCurrentStart
        let offset = (0..<7).first { start.adding(days: $0, calendar: weeklyStore.calendar) == weeklyToday } ?? 0
        let firstWeekTotal = weeklyStore.occurrences(inWeekStarting: start).count

        weekly.debugStepWeek(1)
        let nextStart = start.adding(days: 7, calendar: weeklyStore.calendar)
        expect(weekly.selectedWeekStart == nextStart, "下一周切换到下周")
        expect(weekly.selectedDate == nextStart.adding(days: offset, calendar: weeklyStore.calendar), "切周时保留星期几")
        let nextOccurrences = weeklyStore.occurrences(inWeekStarting: nextStart)
        expect(nextOccurrences.filter { $0.title == "周计划自检" }.count == 7, "未来一周按模板自动生成 7 天")
        expect(nextOccurrences.contains(where: { $0.title == "单次自检" }) == false, "单次任务不会重复出现在未来周")

        weekly.debugStepWeek(-1)
        expect(weekly.selectedWeekStart == start, "上一周回到本周")
        let currentAfterNav = weeklyStore.occurrences(inWeekStarting: start)
        expect(currentAfterNav.contains(where: { $0.title == "单次自检" && $0.isDone }), "往返切周不丢失本周完成记录")

        let prevStart = start.adding(days: -7, calendar: weeklyStore.calendar)
        weekly.debugStepWeek(-1)
        expect(weekly.selectedWeekStart == prevStart, "可查看历史周")
        expect(weeklyStore.occurrences(inWeekStarting: prevStart).isEmpty, "模板创建之前的周不会凭空生成任务")
        expect(weekly.documentView.debugShowsDayEmptyState, "历史空周显示空状态")

        weekly.debugGoToCurrentWeek()
        expect(weekly.selectedWeekStart == start && weekly.selectedDate == weeklyToday, "回到本周按钮回到今天")

        weekly.debugWeekViewButton.performClick(nil)
        expect(weekly.isWeekExpanded, "点击周视图展开完整周")
        expect(weekly.debugWeekViewButton.titleText == "日视图", "展开后按钮变为日视图")
        expect(weekly.documentView.debugRows.count == firstWeekTotal, "完整周视图渲染整周任务")
        expect(weekly.documentView.debugHeaderRects.count == 7, "完整周视图包含周一至周日 7 天")
        weekly.debugWeekViewButton.performClick(nil)
        expect(!weekly.isWeekExpanded, "再次点击收起周视图")
        expect(weekly.debugWeekViewButton.titleText == "周视图", "收起后按钮恢复周视图")
        expect(weekly.documentView.debugRows.count == 2, "日视图只显示所选日期任务")

        // Selecting another day through the day strip.
        let strip = weekly.dayStrip
        let otherIndex = (offset + 1) % 7
        strip.debugSelect(index: otherIndex)
        expect(weekly.selectedDate == strip.debugDates[otherIndex], "点击日期选择器切换所选日期")
        expect(weekly.documentView.debugRows.count == weeklyStore.occurrences(on: strip.debugDates[otherIndex]).count, "切换日期后刷新当日任务")
        strip.debugSelect(index: offset)
        expect(weekly.selectedDate == weeklyToday, "可切回今天")

        // Date-change / wake behavior: following today vs browsing history.
        expect(weekly.debugIsFollowingToday, "回到今天后界面处于跟随今天状态")
        let simulatedNextWeekDay = weeklyToday.adding(days: 14, calendar: weeklyStore.calendar)
        let simulatedNextWeekStart = LocalDate.weekStart(for: simulatedNextWeekDay, calendar: weeklyStore.calendar)
        weekly.debugHandleDayOrWakeChange(today: simulatedNextWeekDay)
        expect(
            weekly.selectedDate == simulatedNextWeekDay && weekly.selectedWeekStart == simulatedNextWeekStart,
            "日期变更时跟随今天的界面自动切到新日期"
        )
        expect(weekly.debugIsFollowingToday, "自动切换后仍保持跟随今天")
        expect(
            weeklyStore.occurrences(inWeekStarting: simulatedNextWeekStart).filter { $0.title == "周计划自检" }.count == 7,
            "日期变更时自动生成新的当前周计划"
        )
        weekly.debugGoToCurrentWeek()
        expect(
            weekly.selectedDate == weeklyToday && weekly.selectedWeekStart == weeklyCurrentStart && weekly.debugIsFollowingToday,
            "回到本周后恢复跟随今天"
        )

        weekly.debugStepWeek(-1)
        let historyDate = weekly.selectedDate
        let historyWeek = weekly.selectedWeekStart
        expect(!weekly.debugIsFollowingToday, "查看历史周后不再跟随今天")
        weekly.debugHandleDayOrWakeChange(today: simulatedNextWeekDay)
        expect(
            weekly.selectedDate == historyDate && weekly.selectedWeekStart == historyWeek,
            "日期变更时查看历史周的界面保留用户选择"
        )
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        expect(
            weekly.selectedDate == historyDate && weekly.selectedWeekStart == historyWeek,
            "唤醒通知时历史周选择保持不变"
        )
        weekly.debugGoToCurrentWeek()
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        expect(
            weekly.selectedDate == weeklyToday && weekly.selectedWeekStart == weeklyCurrentStart,
            "日期变更通知后回到当前周并选中今天"
        )
        weekly.debugStepWeek(-1)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        expect(
            weekly.selectedDate == historyDate && weekly.selectedWeekStart == historyWeek,
            "唤醒通知不会把历史周视图拉回今天"
        )
        weekly.debugGoToCurrentWeek()

        // Delete the single-occurrence task through the row's trash button.
        guard let interval = reloadWeekly(),
              let oneOffRow = interval.documentView.debugRows.first(where: { $0.occurrence.title == "单次自检" }) else {
            expect(false, "找不到待删除的单次任务")
            return
        }
        oneOffRow.debugDeleteButton.performClick(nil)
        let afterDelete = reloadWeekly()
        expect(weeklyStore.occurrences(on: weeklyToday).contains(where: { $0.title == "单次自检" }) == false, "删除按钮移除本次任务")
        expect(afterDelete?.documentView.debugRows.count == 1, "删除后列表刷新")
        expect(weeklyStore.templates.count == 1, "删除单次任务不影响周期模板")
    }

    private func checkWeeklyReviewAndCategories() {
        expect(
            weeklyStore.setReview(weekStarting: weeklyCurrentStart, review: "本周自检复盘", nextWeekGoals: "下周目标自检"),
            "可保存周复盘与下周目标"
        )
        expect(weeklyStore.review(weekStarting: weeklyCurrentStart)?.review == "本周自检复盘", "周复盘可读取")
        expect(weeklyJSONContains("下周目标自检"), "周复盘立即写入周计划文件")

        guard let category = weeklyStore.addCategory(name: "自检分类", colorHex: "#123456") else {
            expect(false, "可新增自定义分类")
            return
        }
        expect(weeklyStore.categories.contains(where: { $0.id == category.id && $0.colorHex == "#123456" }), "自定义分类名称与颜色生效")
        expect(weeklyStore.updateCategory(id: category.id, name: "自检分类改", colorHex: "#654321"), "可编辑分类名称和颜色")
        let oneOff = weeklyStore.addOneOff(
            date: weeklyToday,
            title: "分类任务",
            categoryId: category.id,
            startMinute: nil,
            timeLabel: "睡前",
            durationMinutes: 15
        )
        expect(oneOff != nil, "无固定开始时间的单次任务可创建")
        let afterAdd = reloadWeekly()
        guard let categoryRow = afterAdd?.documentView.debugRows.first(where: { $0.occurrence.title == "分类任务" }) else {
            expect(false, "找不到分类任务行")
            return
        }
        let meta = WeeklyTaskRowView.metaText(for: categoryRow.occurrence, categoryName: "自检分类改")
        expect(meta.contains("自检分类改") && meta.contains("睡前") && meta.contains("15 分钟"), "任务行展示分类、无固定时间说明与预计时长")
        expect(categoryRow.occurrence.startMinute == nil && categoryRow.occurrence.timeLabel == "睡前", "无固定开始时间保留文字说明")
        expect(categoryRow.occurrence.isDone == false, "新任务默认未完成")
        expect(weeklyStore.occurrences(on: weeklyToday).last?.title == "分类任务", "无固定时间任务排在固定时间任务之后")

        categoryRow.debugDeleteButton.performClick(nil)
        let afterCleanup = reloadWeekly()
        expect(afterCleanup?.documentView.debugRows.count == 1, "删除分类任务后刷新")
        expect(weeklyStore.deleteCategory(id: category.id), "未被使用的分类可以删除")
        expect(weeklyJSONContains("本周自检复盘"), "复盘内容保留在文件中")
    }

    private func checkWeeklyMinLayout() {
        guard let weekly = rootView.weeklyView else {
            expect(false, "周计划视图不存在")
            return
        }
        let originalFrame = panel.frame
        weekly.debugGoToCurrentWeek()
        let minFrame = NSRect(
            x: originalFrame.minX,
            y: originalFrame.maxY - WindowGeometry.minSize.height,
            width: WindowGeometry.minSize.width,
            height: WindowGeometry.minSize.height
        )
        panel.setFrame(minFrame, display: true)
        rootView.layoutSubtreeIfNeeded()
        weekly.reload()
        rootView.layoutSubtreeIfNeeded()

        expect(rootView.bounds.width == 320 && rootView.bounds.height == 380, "窗口可缩到最小 320×380")
        expect(weekly.frame.minX >= 0 && weekly.frame.maxX <= rootView.bounds.width + 0.5, "最小尺寸下周计划不超出卡片宽度")
        expect(weekly.frame.minY >= 0 && weekly.frame.maxY <= rootView.bounds.height + 0.5, "最小尺寸下周计划不超出卡片高度")

        let actionButtons = weekly.debugActionButtons
        expect(actionButtons.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= weekly.bounds.width + 0.5 }, "最小尺寸下操作按钮都在可见范围内")
        expect(actionButtons.allSatisfy { $0.frame.maxY <= weekly.debugScrollView.frame.minY + 0.5 }, "操作按钮不遮挡下方滚动区域")
        let noOverlap = zip(actionButtons, actionButtons.dropFirst()).allSatisfy { lhs, rhs in
            lhs.frame.maxX <= rhs.frame.minX + 0.5 || lhs.frame.minY != rhs.frame.minY
        }
        expect(noOverlap, "最小尺寸下操作按钮互不重叠")
        expect(weekly.debugScrollView.frame.height >= 60, "最小尺寸下仍保留可用的滚动区域")
        let doc = weekly.documentView
        expect(doc.frame.width == weekly.debugScrollView.contentSize.width, "滚动内容宽度匹配视口")
        expect(doc.debugStatCardRect.maxX <= doc.bounds.width + 0.5, "统计卡片不超出最小宽度")
        expect(doc.debugHeaderRects.allSatisfy { $0.maxX <= doc.bounds.width + 0.5 }, "日期标题不超出最小宽度")
        expect(doc.debugRows.allSatisfy { $0.frame.maxX <= doc.bounds.width + 0.5 }, "任务行不超出最小宽度")
        expect(doc.debugCategoryCardRect.maxX <= doc.bounds.width + 0.5, "分类时长卡片不超出最小宽度")
        expect(weekly.navBar.frame.maxX <= weekly.bounds.width + 0.5, "周导航栏不超出最小宽度")

        // Expanded agenda at the minimum size also stays inside the card.
        weekly.setWeekExpanded(true)
        rootView.layoutSubtreeIfNeeded()
        expect(doc.debugHeaderRects.count == 7, "最小尺寸下仍可展开完整周视图")
        expect(doc.debugRows.allSatisfy { $0.frame.maxX <= doc.bounds.width + 0.5 }, "最小尺寸下周视图任务行不溢出")
        expect(doc.debugRows.allSatisfy { $0.frame.height >= 50 }, "最小尺寸下任务行高度仍可读")
        weekly.setWeekExpanded(false)

        panel.setFrame(originalFrame, display: true)
        rootView.layoutSubtreeIfNeeded()
        weekly.reload()

        // Back to the todo tab; the original todo UI is still intact.
        rootView.debugTodoTabButton.performClick(nil)
        expect(rootView.debugActiveTab == .todo, "可切回待办标签")
        expect(!rootView.debugInputHidden && !rootView.debugTodoListHidden, "切回待办后输入框与列表恢复显示")
        expect(rootView.weeklyView?.isHidden == true, "待办标签下隐藏周计划视图")
    }

    private func allLabelTexts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        var result: [String] = []
        if let field = view as? NSTextField {
            result.append(field.stringValue)
        }
        for subview in view.subviews {
            result.append(contentsOf: allLabelTexts(in: subview))
        }
        return result
    }

    private func expectSubviewsInside(_ panel: NSPanel, _ name: String) {
        guard let content = panel.contentView else {
            expect(false, "\(name) 缺少内容视图")
            return
        }
        content.layoutSubtreeIfNeeded()
        let visible = content.subviews.filter { !$0.isHidden }
        let overflowing = visible.filter { view in
            let frame = view.frame
            return frame.minX < -0.5 || frame.minY < -0.5
                || frame.maxX > content.bounds.width + 0.5
                || frame.maxY > content.bounds.height + 0.5
        }
        expect(overflowing.isEmpty, "\(name) 的控件都位于面板内")
        if !overflowing.isEmpty {
            for view in overflowing {
                print("    overflow: \(type(of: view)) \(view.frame) in \(content.bounds)")
            }
        }
        expect(content.bounds.width >= 400, "\(name) 宽度足够输入")
        expect(content.bounds.height >= 240, "\(name) 高度足够显示表单")
    }

    private struct ImportProcessResult {
        let code: Int32
        let stdout: String
        let stderr: String
    }

    private func runImportProcess(directory: URL, template: URL) -> ImportProcessResult {
        let process = Process()
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        process.executableURL = executable
        process.arguments = ["--import-weekly", template.path]
        var environment = ProcessInfo.processInfo.environment
        environment["DESKTODO_DATA_DIR"] = directory.path
        process.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
            process.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return ImportProcessResult(
                code: process.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return ImportProcessResult(
                code: 1,
                stdout: "",
                stderr: "无法启动导入进程：\(error.localizedDescription)"
            )
        }
    }

    private func checkImportCommandLockBehavior() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoImportSelfTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        } catch {
            expect(false, "无法创建导入自检临时目录")
            return
        }

        let templateURL = base.appendingPathComponent("template.json")
        let templateJSON = """
        {
          "version": 1,
          "categories": [{"name": "学习", "color": "#1F44E6"}],
          "templates": [
            {"title": "导入自检", "category": "学习", "start": "08:00", "durationMinutes": 30, "weekdays": [1, 2, 3, 4, 5, 6, 7]}
          ]
        }
        """
        let badTemplateURL = base.appendingPathComponent("bad-template.json")
        do {
            try Data(templateJSON.utf8).write(to: templateURL)
            try Data("not json".utf8).write(to: badTemplateURL)
        } catch {
            expect(false, "无法写入导入自检模板文件")
            return
        }

        let invalid = runImportProcess(directory: base.appendingPathComponent("invalid"), template: badTemplateURL)
        expect(invalid.code != 0, "导入无效模板返回非零退出码")
        expect(invalid.stderr.contains("导入失败"), "导入无效模板输出错误提示")

        // While another Desk Todo process holds the same InstanceLock, import
        // must refuse and leave the data directory untouched.
        let lockedDirectory = base.appendingPathComponent("locked", isDirectory: true)
        let lockURL = lockedDirectory.appendingPathComponent("instance.lock")
        do {
            try FileManager.default.createDirectory(at: lockedDirectory, withIntermediateDirectories: true)
        } catch {
            expect(false, "无法创建导入锁自检目录")
            return
        }
        let busy: ImportProcessResult
        switch InstanceLock.acquire(at: lockURL) {
        case .acquired(let lock):
            busy = withExtendedLifetime(lock) {
                runImportProcess(directory: lockedDirectory, template: templateURL)
            }
        default:
            expect(false, "自检无法获取临时数据目录锁")
            return
        }
        expect(busy.code != 0, "数据目录已持锁时导入命令返回非零退出码")
        expect(
            !FileManager.default.fileExists(atPath: lockedDirectory.appendingPathComponent("weekly-plans.json").path),
            "持锁时导入命令不会写入周计划文件"
        )

        // Without a competing lock the import succeeds and releases the lock
        // when the command finishes.
        let goodDirectory = base.appendingPathComponent("good", isDirectory: true)
        let good = runImportProcess(directory: goodDirectory, template: templateURL)
        expect(good.code == 0, "未持锁时导入命令成功退出")
        expect(
            FileManager.default.fileExists(atPath: goodDirectory.appendingPathComponent("weekly-plans.json").path),
            "导入命令写入周计划文件"
        )
        switch InstanceLock.acquire(at: goodDirectory.appendingPathComponent("instance.lock")) {
        case .acquired(_):
            expect(true, "导入完成后释放数据目录锁")
        default:
            expect(false, "导入完成后释放数据目录锁")
        }
    }

    private func checkWeeklySaveFailureUI() {
        let blocker = dataDirectory.appendingPathComponent("save-blocker")
        let blockedStoreURL = blocker.appendingPathComponent("weekly-plans.json")
        do {
            try Data("x".utf8).write(to: blocker)
        } catch {
            expect(false, "无法创建保存失败自检占位文件")
            return
        }
        let failingStore = WeeklyPlanStore(fileURL: blockedStoreURL)
        failingStore.load()
        let sheet = WeeklyReviewSheet.debugMakeSheet(
            store: failingStore,
            weekStart: failingStore.currentWeekStart
        )
        sheet.debugReviewTextView.string = "保存失败时不应显示已保存"
        sheet.debugSaveButton.performClick(nil)
        expect(failingStore.review(weekStarting: failingStore.currentWeekStart) == nil, "保存失败时复盘不会写入内存状态")
        expect(
            sheet.debugStatusLabel.stringValue.contains("失败"),
            "保存失败时复盘面板显示错误而不是已保存（实际状态：\(sheet.debugStatusLabel.stringValue)）"
        )
        expect(sheet.debugStatusLabel.stringValue != "已保存", "保存失败时复盘面板不会显示已保存")
    }

    private func checkWeeklyEditorActualOnlyEdit() {
        let directory = dataDirectory.appendingPathComponent(
            "editor-actual-\(UUID().uuidString)",
            isDirectory: true
        )
        let store = WeeklyPlanStore(fileURL: directory.appendingPathComponent("weekly-plans.json"))
        store.load()
        let today = store.today
        guard let template = store.addTemplate(
            title: "实际时长编辑自检",
            categoryId: TaskCategory.readingID,
            weekdays: Weekday.allCases,
            startMinute: 9 * 60,
            durationMinutes: 30,
            appliedInWeekStarting: store.currentWeekStart,
            from: today
        ),
        let occurrence = store.occurrences(on: today).first(where: { $0.templateId == template.id }) else {
            expect(false, "无法准备实际时长编辑自检数据")
            return
        }

        let sheet = TaskEditorSheet.debugMakeEditSheet(store: store, occurrence: occurrence)
        sheet.debugActualField.stringValue = "42"
        sheet.debugSaveButton.performClick(nil)
        let afterActual = store.occurrence(id: occurrence.id)
        expect(afterActual?.actualMinutes == 42, "任务编辑面板仅改实际时长可保存")
        expect(afterActual?.templateId == template.id, "仅改实际时长不脱离周期模板")
        expect(
            store.week(startingAt: store.currentWeekStart)?.exceptions.isEmpty == true,
            "仅改实际时长不创建 modified 例外"
        )
        expect(
            store.templates.first?.title == template.title
                && store.templates.first?.durationMinutes == template.durationMinutes,
            "仅改实际时长不修改周期模板"
        )

        guard let updated = afterActual else { return }
        let clearSheet = TaskEditorSheet.debugMakeEditSheet(store: store, occurrence: updated)
        clearSheet.debugActualField.stringValue = ""
        clearSheet.debugSaveButton.performClick(nil)
        let afterClear = store.occurrence(id: occurrence.id)
        expect(afterClear?.actualMinutes == nil, "任务编辑面板可清空实际时长")
        expect(afterClear?.templateId == template.id, "清空实际时长不脱离周期模板")
        expect(
            store.week(startingAt: store.currentWeekStart)?.exceptions.isEmpty == true,
            "清空实际时长不创建例外"
        )

        guard let cleared = afterClear else { return }
        let timeSheet = TaskEditorSheet.debugMakeEditSheet(store: store, occurrence: cleared)
        let pickedMinute = 7 * 60 + 15
        timeSheet.debugTimePicker.dateValue = SheetStyle.timeDate(minute: pickedMinute, calendar: store.calendar)
        timeSheet.debugSaveButton.performClick(nil)
        let afterTime = store.occurrence(id: occurrence.id)
        expect(afterTime?.startMinute == pickedMinute, "任务编辑时间选择器可保存所选开始时间")
        expect(afterTime?.templateId == template.id, "仅修改开始时间仍保留周期模板关联")
    }

    private func checkWeeklyReviewSaveStates() {
        let directory = dataDirectory.appendingPathComponent(
            "review-ok-\(UUID().uuidString)",
            isDirectory: true
        )
        let store = WeeklyPlanStore(fileURL: directory.appendingPathComponent("weekly-plans.json"))
        store.load()
        let start = store.currentWeekStart
        let sheet = WeeklyReviewSheet.debugMakeSheet(store: store, weekStart: start)
        sheet.debugReviewTextView.string = "复盘内容"
        sheet.debugGoalsTextView.string = "下周目标"
        sheet.debugSaveButton.performClick(nil)
        expect(store.review(weekStarting: start)?.review == "复盘内容", "复盘面板可保存草稿")
        expect(sheet.debugStatusLabel.stringValue == "已保存", "复盘保存成功显示已保存")
        sheet.debugSaveButton.performClick(nil)
        expect(sheet.debugStatusLabel.stringValue == "内容未更改", "复盘内容未改动显示内容未更改")
        expect(store.review(weekStarting: start)?.review == "复盘内容", "未改动保存不改变已存内容")
    }

    private func checkWeeklyReviewFailureNavigation() {
        let blocker = dataDirectory.appendingPathComponent("review-blocker-\(UUID().uuidString)")
        do {
            try Data("x".utf8).write(to: blocker)
        } catch {
            expect(false, "无法创建复盘保存失败占位文件")
            return
        }
        let blockedURL = blocker.appendingPathComponent("weekly-plans.json")
        let store = WeeklyPlanStore(fileURL: blockedURL)
        store.load()
        let sheet = WeeklyReviewSheet.debugMakeSheet(store: store, weekStart: store.currentWeekStart)
        let originalStart = sheet.debugCurrentWeekStart
        let nextStart = originalStart.adding(days: 7, calendar: store.calendar)
        var decisions: [WeeklyReviewSheet.FailedSaveDecision] = []
        sheet.debugFailedSaveDecision = { _ in decisions.removeFirst() }
        sheet.debugReviewTextView.string = "需要保留的复盘草稿"
        sheet.debugGoalsTextView.string = "需要保留的下周目标"

        decisions = [.cancel]
        sheet.debugAttemptSwitch(to: nextStart)
        expect(sheet.debugCurrentWeekStart == originalStart, "复盘保存失败并取消时不切换周")
        expect(
            sheet.debugReviewTextView.string == "需要保留的复盘草稿"
                && sheet.debugGoalsTextView.string == "需要保留的下周目标",
            "复盘保存失败后保留草稿与目标"
        )
        expect(sheet.debugStatusLabel.stringValue.contains("失败"), "复盘保存失败显示错误状态")

        decisions = [.cancel]
        sheet.debugAttemptOpenPlan()
        expect(!sheet.debugDidFinish && sheet.debugResultWeek == nil, "复盘保存失败并取消时不打开周计划")
        expect(sheet.debugReviewTextView.string == "需要保留的复盘草稿", "取消打开周计划后草稿保留")

        decisions = [.cancel]
        sheet.debugAttemptClose()
        expect(!sheet.debugDidFinish, "复盘保存失败并取消时不关闭面板")
        expect(sheet.debugReviewTextView.string == "需要保留的复盘草稿", "取消关闭后草稿保留")

        let discardSheet = WeeklyReviewSheet.debugMakeSheet(store: store, weekStart: originalStart)
        discardSheet.debugReviewTextView.string = "要放弃的草稿"
        discardSheet.debugFailedSaveDecision = { _ in .discard }
        discardSheet.debugAttemptClose()
        expect(discardSheet.debugDidFinish, "明确确认放弃草稿后允许关闭复盘面板")
        expect(store.review(weekStarting: originalStart) == nil, "放弃草稿不会写入失败内容")

        let switchSheet = WeeklyReviewSheet.debugMakeSheet(store: store, weekStart: originalStart)
        switchSheet.debugReviewTextView.string = "放弃并切换"
        switchSheet.debugFailedSaveDecision = { _ in .discard }
        switchSheet.debugAttemptSwitch(to: nextStart)
        expect(switchSheet.debugCurrentWeekStart == nextStart, "明确确认放弃草稿后允许切换周")
        expect(
            switchSheet.debugReviewTextView.string.isEmpty && switchSheet.debugGoalsTextView.string.isEmpty,
            "放弃并切换后加载目标周内容"
        )

        // Retry succeeds once the underlying write failure is resolved.
        let retryBlocker = dataDirectory.appendingPathComponent("review-retry-\(UUID().uuidString)")
        do {
            try Data("x".utf8).write(to: retryBlocker)
        } catch {
            expect(false, "无法创建重试自检占位文件")
            return
        }
        let retryStore = WeeklyPlanStore(fileURL: retryBlocker.appendingPathComponent("weekly-plans.json"))
        retryStore.load()
        let retrySheet = WeeklyReviewSheet.debugMakeSheet(store: retryStore, weekStart: retryStore.currentWeekStart)
        let retryStart = retrySheet.debugCurrentWeekStart
        let retryNext = retryStart.adding(days: 7, calendar: retryStore.calendar)
        var retryPrompts = 0
        retrySheet.debugFailedSaveDecision = { _ in
            retryPrompts += 1
            if retryPrompts == 1 {
                try? FileManager.default.removeItem(at: retryBlocker)
                try? FileManager.default.createDirectory(
                    at: retryBlocker,
                    withIntermediateDirectories: true
                )
                return .retry
            }
            return .cancel
        }
        retrySheet.debugReviewTextView.string = "重试后保存的草稿"
        retrySheet.debugAttemptSwitch(to: retryNext)
        expect(retryPrompts == 1, "复盘保存失败后提示重试")
        expect(
            retryStore.review(weekStarting: retryStart)?.review == "重试后保存的草稿",
            "选择重试后成功保存草稿"
        )
        expect(retrySheet.debugCurrentWeekStart == retryNext, "重试保存成功后继续切换周")
    }

    private func checkWeeklyErrorFeedback() {
        let root = dataDirectory.appendingPathComponent(
            "weekly-error-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            expect(false, "无法创建错误反馈自检目录")
            return
        }
        let store = WeeklyPlanStore(fileURL: root.appendingPathComponent("weekly-plans.json"))
        store.load()
        let today = store.today
        guard let template = store.addTemplate(
            title: "错误反馈自检",
            categoryId: TaskCategory.readingID,
            weekdays: Weekday.allCases,
            startMinute: 9 * 60,
            durationMinutes: 30,
            appliedInWeekStarting: store.currentWeekStart,
            from: today
        ),
        let occurrence = store.occurrences(on: today).first(where: { $0.templateId == template.id }) else {
            expect(false, "无法准备错误反馈自检数据")
            return
        }

        let view = WeeklyPlanView(frame: NSRect(x: 0, y: 0, width: 376, height: 620), store: store)
        view.reload()
        expect(
            view.debugErrorMessage == nil && view.debugErrorBanner.isHidden,
            "正常周计划界面不显示错误条"
        )

        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        } catch {
            expect(false, "无法模拟周计划写入失败")
            return
        }
        view.debugToggleOccurrence(id: occurrence.id)
        expect(
            store.occurrence(id: occurrence.id)?.isDone == false,
            "勾选保存失败时任务状态回滚"
        )
        expect(
            view.debugErrorMessage?.contains("失败") == true,
            "勾选保存失败时界面显示错误提示"
        )
        expect(!view.debugErrorBanner.isHidden, "勾选保存失败显示错误条")

        view.debugDeleteOccurrence(id: occurrence.id)
        expect(store.occurrence(id: occurrence.id) != nil, "删除保存失败时任务未丢失")
        expect(
            view.debugErrorMessage?.contains("失败") == true,
            "删除保存失败时界面显示错误提示"
        )

        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        view.debugToggleOccurrence(id: occurrence.id)
        expect(store.occurrence(id: occurrence.id)?.isDone == true, "恢复写入后勾选成功")
        expect(
            view.debugErrorMessage == nil && view.debugErrorBanner.isHidden,
            "后续成功操作清除错误提示"
        )

        // Week generation failure also surfaces an inline error at min width.
        let blocker = dataDirectory.appendingPathComponent("weekly-gen-blocker-\(UUID().uuidString)")
        do {
            try Data("x".utf8).write(to: blocker)
        } catch {
            expect(false, "无法创建周计划生成失败占位文件")
            return
        }
        let failingStore = WeeklyPlanStore(fileURL: blocker.appendingPathComponent("weekly-plans.json"))
        failingStore.load()
        let failingView = WeeklyPlanView(frame: NSRect(x: 0, y: 0, width: 320, height: 196), store: failingStore)
        failingView.reload()
        failingView.layoutSubtreeIfNeeded()
        expect(
            failingView.debugErrorMessage?.contains("失败") == true,
            "周计划生成失败时界面显示错误提示"
        )
        expect(!failingView.debugErrorBanner.isHidden, "周计划生成失败显示错误条")
        expect(
            failingView.debugErrorBanner.frame.maxX <= failingView.bounds.width + 0.5,
            "生成失败错误条不超出最小宽度"
        )
        expect(failingView.debugScrollView.frame.height >= 60, "显示错误条时最小尺寸仍保留滚动区域")
    }

    private func checkTaskTimerAndGlobalBar() {
        WeeklyTimerDialogs.cancelConfirmationOverride = nil
        rootView.debugWeeklyTabButton.performClick(nil)
        guard let weekly = rootView.weeklyView else {
            expect(false, "任务计时自检找不到周计划视图")
            return
        }
        weekly.debugGoToCurrentWeek()
        weekly.reload()
        rootView.layoutSubtreeIfNeeded()

        guard let taskA = weeklyStore.addOneOff(
            date: weeklyToday,
            title: "计时自检A",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 11 * 60,
            durationMinutes: 30
        ),
        let taskB = weeklyStore.addOneOff(
            date: weeklyToday,
            title: "计时自检B",
            categoryId: TaskCategory.readingID,
            startMinute: 12 * 60,
            durationMinutes: 1
        ) else {
            expect(false, "无法准备任务计时自检数据")
            return
        }
        _ = reloadWeekly()
        weekly.layoutSubtreeIfNeeded()

        guard let rowA = weekly.documentView.debugRows.first(where: { $0.occurrence.id == taskA.id }) else {
            expect(false, "找不到计时自检任务A")
            return
        }
        expect(!rowA.debugStartButton.isHidden, "未开始任务显示开始按钮")
        expect(rowA.debugStartButton.frame.maxX <= rowA.bounds.width + 0.5, "任务行开始按钮不超出行宽")
        rowA.debugStartButton.performClick(nil)

        expect(weeklyStore.occurrence(id: taskA.id)?.timer?.state == .running, "点击开始按钮手动启动任务计时")
        expect(weeklyStore.occurrence(id: taskA.id)?.isDone == false, "开始计时不会自动完成任务")
        expect(
            weeklyStore.occurrences(on: weeklyToday).filter { $0.timer != nil }.count == 1,
            "同一时间仅允许一个任务处于计时状态"
        )
        expect(!rootView.debugTimerBar.isHidden, "活动计时显示全局计时状态栏")
        expect(rootView.debugTimerBar.titleText == "计时自检A", "全局计时栏显示当前任务名称")
        expect(rootView.debugTimerBar.statusText.contains("剩余"), "全局计时栏显示剩余时间")
        expect(rootView.debugTimerTickerActive, "活动计时启动界面刷新计时器")
        expect(weeklyJSONContains("\"timer\""), "计时状态写入周计划文件")

        guard let runningRowA = rootView.weeklyView?.documentView.debugRows.first(where: { $0.occurrence.id == taskA.id }) else {
            expect(false, "计时启动后找不到任务A行")
            return
        }
        expect(!runningRowA.debugTimerToggleButton.isHidden && !runningRowA.debugCompleteButton.isHidden, "进行中任务显示暂停和完成按钮")
        expect(runningRowA.debugStartButton.isHidden && runningRowA.debugDeleteButton.isHidden, "计时中任务隐藏开始和删除按钮")
        expect(runningRowA.debugMetaText(at: Date()).contains("剩余"), "任务行显示倒计时")

        guard let rowB = rootView.weeklyView?.documentView.debugRows.first(where: { $0.occurrence.id == taskB.id }) else {
            expect(false, "找不到计时自检任务B")
            return
        }
        rowB.debugStartButton.performClick(nil)
        expect(weeklyStore.occurrence(id: taskB.id)?.timer == nil, "已有计时任务时不能启动第二个任务")
        expect(rootView.weeklyView?.debugErrorMessage?.contains("已有任务") == true, "切换计时任务前提示先处理当前计时")
        // The rejected click stays in the UI error strip; successful actions clear it.
        // Switching tabs, changing dates and hiding the window must keep timing.

        rootView.debugTodoTabButton.performClick(nil)
        expect(rootView.debugActiveTab == .todo, "计时中可切换到待办标签")
        expect(!rootView.debugTimerBar.isHidden && rootView.debugTimerTickerActive, "切换标签不终止计时")
        rootView.debugWeeklyTabButton.performClick(nil)
        expect(weeklyStore.occurrence(id: taskA.id)?.timer?.state == .running, "切回周计划后计时继续")

        guard let weeklyAfterTabs = rootView.weeklyView else { return }
        let nextDay = weeklyToday.adding(days: 1, calendar: weeklyStore.calendar)
        weeklyAfterTabs.debugSelectDate(nextDay)
        expect(weeklyStore.occurrence(id: taskA.id)?.timer?.state == .running, "切换日期不终止计时")
        expect(!rootView.debugTimerBar.isHidden, "切换日期后全局计时栏仍显示")
        weeklyAfterTabs.debugSelectDate(weeklyToday)

        panel.orderOut(nil)
        expect(
            weeklyStore.occurrence(id: taskA.id)?.timer?.state == .running && rootView.debugTimerTickerActive,
            "隐藏窗口后计时继续运行"
        )
        panel.orderFrontRegardless()

        rootView.debugTimerBar.debugToggleButton.performClick(nil)
        expect(weeklyStore.occurrence(id: taskA.id)?.timer?.state == .paused, "全局计时栏可暂停任务")
        expect(!rootView.debugTimerTickerActive, "暂停后停止界面刷新计时器")
        expect(rootView.debugTimerBar.statusText.contains("已暂停"), "暂停状态显示在全局计时栏")
        guard let pausedRowA = rootView.weeklyView?.documentView.debugRows.first(where: { $0.occurrence.id == taskA.id }) else {
            expect(false, "暂停后找不到任务A行")
            return
        }
        expect((pausedRowA.debugTimerToggleButton as? PillButton)?.titleText == "继续", "暂停任务显示继续按钮")
        expect(pausedRowA.debugMetaText(at: Date()).contains("已暂停"), "任务行显示暂停状态")

        pausedRowA.debugTimerToggleButton.performClick(nil)
        expect(weeklyStore.occurrence(id: taskA.id)?.timer?.state == .running, "点击继续恢复计时")
        expect(rootView.debugTimerTickerActive, "恢复计时后重新启动界面刷新")

        rootView.debugTimerBar.debugCompleteButton.performClick(nil)
        let doneA = weeklyStore.occurrence(id: taskA.id)
        expect(doneA?.isDone == true, "全局计时栏可手动完成任务")
        expect(doneA?.timer == nil && doneA?.execution != nil, "完成任务保存执行记录并停止计时")
        expect(doneA?.actualMinutes != nil, "完成任务记录实际有效时长")
        expect(
            doneA?.completedAt == doneA?.execution?.actualCompletedAt,
            "任务完成时间与执行记录一致"
        )
        expect(rootView.debugTimerBar.isHidden, "完成后隐藏全局计时栏")
        expect(!rootView.debugTimerTickerActive, "完成后停止界面刷新计时器")

        let actualBeforeDuplicate = doneA?.actualMinutes
        expect(!weeklyStore.completeTimedTask(id: taskA.id), "重复完成不会再次触发完成")
        expect(
            weeklyStore.occurrence(id: taskA.id)?.actualMinutes == actualBeforeDuplicate,
            "重复完成不会重复累计实际时长"
        )

        guard let doneRowA = reloadWeekly()?.documentView.debugRows.first(where: { $0.occurrence.id == taskA.id }) else {
            expect(false, "完成后找不到任务A行")
            return
        }
        expect(!doneRowA.debugRecordButton.isHidden, "已完成计时任务提供执行记录按钮")
        expect(doneRowA.debugStartButton.isHidden, "已完成任务不显示开始按钮")
        let doneMeta = doneRowA.debugMetaText(at: Date())
        expect(doneMeta.contains("实际 ") && doneMeta.contains("有效 "), "完成任务行显示实际开始结束时间与有效时长")
        expect(
            doneMeta.contains("提前") || doneMeta.contains("准时") || doneMeta.contains("超时"),
            "完成任务行显示与预计时长的差值"
        )
        if let doneOccurrence = weeklyStore.occurrence(id: taskA.id),
           let detailPanel = TaskExecutionDetailSheet.debugMakePanel(
               occurrence: doneOccurrence,
               calendar: weeklyStore.calendar
           ) {
            expectSubviewsInside(detailPanel, "执行记录面板")
        } else {
            expect(false, "无法生成执行记录面板")
        }

        // Overtime uses a controlled clock: task B is planned for 1 minute and
        // started 2m15s ago, so it is 1m15s past zero and still running.
        let fixedNow = Date()
        expect(
            weeklyStore.startTimer(id: taskB.id, at: fixedNow.addingTimeInterval(-135)),
            "可启动超时自检任务"
        )
        rootView.debugRefreshTimerBar(at: fixedNow)
        expect(rootView.debugTimerBar.statusText.contains("已超时 00:01:15"), "全局计时栏显示正向超时计时")
        expect(
            weeklyStore.occurrence(id: taskB.id)?.timer?.state == .running
                && weeklyStore.occurrence(id: taskB.id)?.isDone == false,
            "倒计时归零后继续计时且不自动完成"
        )
        let alertsAfterCrossing = rootView.debugOvertimeAlertCount
        expect(alertsAfterCrossing >= 1, "倒计时归零时发出提醒")
        rootView.debugRefreshTimerBar(at: fixedNow.addingTimeInterval(1))
        expect(rootView.debugOvertimeAlertCount == alertsAfterCrossing, "同一次超时只提醒一次")
        if let overtimeRow = rootView.weeklyView?.documentView.debugRows.first(where: { $0.occurrence.id == taskB.id }) {
            expect(
                overtimeRow.debugMetaText(at: fixedNow.addingTimeInterval(1)).contains("已超时 00:01:16"),
                "超时任务行显示超时时长"
            )
        } else {
            expect(false, "超时后找不到任务B行")
        }

        WeeklyTimerDialogs.cancelConfirmationOverride = { _ in false }
        rootView.debugTimerBar.debugCancelButton.performClick(nil)
        expect(weeklyStore.occurrence(id: taskB.id)?.timer != nil, "未确认取消时继续保留计时")
        WeeklyTimerDialogs.cancelConfirmationOverride = { _ in true }
        rootView.debugTimerBar.debugCancelButton.performClick(nil)
        WeeklyTimerDialogs.cancelConfirmationOverride = nil
        let cancelledB = weeklyStore.occurrence(id: taskB.id)
        expect(
            cancelledB?.timer == nil && cancelledB?.isDone == false && cancelledB?.execution == nil,
            "确认取消计时后停止计时且不生成执行记录"
        )
        expect(rootView.debugTimerBar.isHidden, "取消计时后隐藏全局计时栏")

        // Minimum window size with an active timer must not overlap or overflow.
        expect(weeklyStore.startTimer(id: taskB.id, at: Date()), "最小尺寸自检可启动计时")
        rootView.debugRefreshTimerBar(at: Date())
        let originalFrame = panel.frame
        panel.setFrame(
            NSRect(
                x: originalFrame.minX,
                y: originalFrame.maxY - WindowGeometry.minSize.height,
                width: WindowGeometry.minSize.width,
                height: WindowGeometry.minSize.height
            ),
            display: true
        )
        rootView.layoutSubtreeIfNeeded()
        rootView.weeklyView?.reload()
        rootView.layoutSubtreeIfNeeded()
        let bar = rootView.debugTimerBar
        expect(!bar.isHidden, "最小尺寸下显示全局计时栏")
        expect(
            bar.frame.minX >= 0 && bar.frame.maxX <= rootView.bounds.width + 0.5
                && bar.frame.maxY <= rootView.bounds.height + 0.5,
            "最小尺寸下全局计时栏位于卡片内"
        )
        let barButtons = [bar.debugToggleButton, bar.debugCompleteButton, bar.debugCancelButton]
            .filter { !$0.isHidden }
        expect(
            barButtons.allSatisfy { $0.frame.minX >= -0.5 && $0.frame.maxX <= bar.bounds.width + 0.5 },
            "最小尺寸下计时栏按钮都在栏内"
        )
        expect(
            zip(barButtons, barButtons.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX + 0.5 },
            "最小尺寸下计时栏按钮互不重叠"
        )
        expect(
            (rootView.weeklyView?.debugScrollView.frame.height ?? 0) >= 60,
            "显示计时栏时最小尺寸仍保留滚动区域"
        )
        panel.setFrame(originalFrame, display: true)
        rootView.layoutSubtreeIfNeeded()

        WeeklyTimerDialogs.cancelConfirmationOverride = { _ in true }
        rootView.debugTimerBar.debugCancelButton.performClick(nil)
        WeeklyTimerDialogs.cancelConfirmationOverride = nil
        expect(weeklyStore.occurrence(id: taskB.id)?.timer == nil, "清理最小尺寸自检的计时状态")

        // Save failure keeps the in-memory timing record and exposes retry.
        expect(weeklyStore.startTimer(id: taskB.id, at: Date()), "可启动保存失败自检计时")
        rootView.debugRefreshTimerBar(at: Date())
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dataDirectory.path)
        } catch {
            expect(false, "无法模拟计时保存失败")
            return
        }
        rootView.debugTimerBar.debugToggleButton.performClick(nil)
        expect(
            weeklyStore.occurrence(id: taskB.id)?.timer?.state == .paused,
            "保存失败时保留内存中的计时状态"
        )
        expect(weeklyStore.hasPendingTimerSave && weeklyStore.lastSaveError != nil, "保存失败标记待重试状态")
        expect(!bar.isHidden && !bar.debugRetryButton.isHidden, "保存失败时全局计时栏提供重试按钮")
        expect(bar.debugCancelButton.isHidden, "保存失败时优先显示重试而不是取消")
        expect(bar.statusText.contains("未保存"), "保存失败时计时栏显示未保存状态")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataDirectory.path)
        bar.debugRetryButton.performClick(nil)
        expect(!weeklyStore.hasPendingTimerSave && weeklyStore.lastSaveError == nil, "恢复写入后可重试保存计时记录")
        expect(bar.debugRetryButton.isHidden && bar.statusText.contains("已暂停"), "重试成功后恢复普通计时栏显示")
        WeeklyTimerDialogs.cancelConfirmationOverride = { _ in true }
        bar.debugCancelButton.performClick(nil)
        WeeklyTimerDialogs.cancelConfirmationOverride = nil
        expect(weeklyStore.occurrence(id: taskB.id)?.timer == nil && bar.isHidden, "保存重试自检后清理计时状态")

        // Multiple timing sessions on the same task keep independent history
        // records and never overwrite manual or earlier timed actual minutes.
        let historyBase = Date()
        expect(weeklyStore.startTimer(
            id: taskB.id,
            at: historyBase,
            monotonicNow: 2000
        ), "可为历史记录自检开始第一次计时")
        expect(weeklyStore.completeTimedTask(
            id: taskB.id,
            at: historyBase.addingTimeInterval(600),
            monotonicNow: 2600
        ), "第一次计时可手动完成")
        expect(weeklyStore.toggleOccurrence(id: taskB.id), "完成任务可重新标记为未完成")
        expect(
            weeklyStore.occurrence(id: taskB.id)?.executions.count == 1
                && weeklyStore.occurrence(id: taskB.id)?.actualMinutes == 10,
            "重新标记未完成保留已有执行记录与实际时长"
        )
        expect(weeklyStore.startTimer(
            id: taskB.id,
            at: historyBase.addingTimeInterval(900),
            monotonicNow: 3000
        ), "可对同一任务开始第二次计时")
        expect(weeklyStore.completeTimedTask(
            id: taskB.id,
            at: historyBase.addingTimeInterval(1200),
            monotonicNow: 3300
        ), "第二次计时可手动完成")
        let historyOccurrence = weeklyStore.occurrence(id: taskB.id)
        expect(historyOccurrence?.executions.count == 2, "同一任务保留两条独立执行记录")
        expect(historyOccurrence?.executions.first?.effectiveSeconds == 600, "第一次执行记录未被覆盖")
        expect(historyOccurrence?.executions.last?.effectiveSeconds == 300, "第二次执行记录独立保存")
        expect(historyOccurrence?.actualMinutes == 15, "多次计时实际时长累加且不重复")
        expect(weeklyJSONContains("\"executions\""), "多条执行记录写入周计划文件")
        if let historyOccurrence,
           let detailPanel = TaskExecutionDetailSheet.debugMakePanel(
               occurrence: historyOccurrence,
               calendar: weeklyStore.calendar
           ) {
            expectSubviewsInside(detailPanel, "历史执行记录面板")
            let texts = allLabelTexts(in: detailPanel.contentView)
            expect(texts.contains(where: { $0.contains("共 2 条计时记录") }), "执行记录面板显示历史记录汇总")
            expect(
                texts.contains(where: { $0.contains("第 2 次计时") })
                    && texts.contains(where: { $0.contains("第 1 次计时") }),
                "执行记录面板可查看全部历史计时"
            )
        } else {
            expect(false, "无法生成历史执行记录面板")
        }

        // Migrated legacy records must clearly separate raw history from the
        // amount actually included in statistics.
        let legacyExecution = WeeklyTaskExecution(
            plannedStartMinute: 9 * 60,
            plannedDurationMinutes: 30,
            actualStartedAt: historyBase.addingTimeInterval(-7200),
            actualCompletedAt: historyBase.addingTimeInterval(-5400),
            pausedSeconds: 0,
            effectiveSeconds: 1800
        )
        let newExecution = WeeklyTaskExecution(
            plannedStartMinute: 9 * 60,
            plannedDurationMinutes: 30,
            actualStartedAt: historyBase,
            actualCompletedAt: historyBase.addingTimeInterval(300),
            pausedSeconds: 0,
            effectiveSeconds: 300
        )
        let migration = LegacyActualMinutesMigration(
            originalActualMinutes: 10,
            includedExecutionCount: 1
        )
        let migratedOccurrence = WeeklyTaskOccurrence(
            date: weeklyToday,
            title: "迁移详情自检",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 30,
            isDone: true,
            completedAt: historyBase,
            actualMinutes: 15,
            manualActualMinutes: nil,
            actualMinutesMigration: migration,
            executions: [legacyExecution, newExecution],
            createdAt: historyBase
        )
        if let migratedPanel = TaskExecutionDetailSheet.debugMakePanel(
            occurrence: migratedOccurrence,
            calendar: weeklyStore.calendar
        ) {
            expectSubviewsInside(migratedPanel, "迁移执行记录面板")
            let texts = allLabelTexts(in: migratedPanel.contentView)
            expect(
                texts.contains(where: { $0.contains("原始有效合计 35 分钟") }),
                "迁移详情区分原始计时记录合计"
            )
            expect(
                texts.contains(where: { $0.contains("迁移保留 1 条历史记录（不计入统计）") }),
                "迁移详情注明保留的历史记录不计入统计"
            )
            expect(
                texts.contains(where: { $0.contains("当前实际纳入统计 15 分钟") }),
                "迁移详情显示实际纳入统计的时长"
            )
        } else {
            expect(false, "无法生成迁移执行记录面板")
        }
        let singleMigrated = WeeklyTaskOccurrence(
            date: weeklyToday,
            title: "单条迁移详情",
            categoryId: TaskCategory.readingID,
            startMinute: nil,
            durationMinutes: 30,
            isDone: true,
            actualMinutes: 10,
            manualActualMinutes: nil,
            actualMinutesMigration: LegacyActualMinutesMigration(
                originalActualMinutes: 10,
                includedExecutionCount: 1
            ),
            executions: [legacyExecution],
            createdAt: historyBase
        )
        let singleSummary = WeeklyTimerPresentation.executionHistorySummary(for: singleMigrated)
        expect(
            singleSummary?.contains("原始有效合计 30 分钟") == true
                && singleSummary?.contains("迁移保留 1 条历史记录（不计入统计）") == true
                && singleSummary?.contains("当前实际纳入统计 10 分钟") == true,
            "单条迁移记录也明确区分原始记录与纳入统计时长"
        )
    }

    private func checkEditorSheetsLayout() {
        let today = weeklyToday
        let addSingle = TaskEditorSheet.debugMakeAdd(store: weeklyStore, date: today, recurring: false)
        expectSubviewsInside(addSingle, "添加单次任务面板")
        let addRecurring = TaskEditorSheet.debugMakeAdd(store: weeklyStore, date: today, recurring: true)
        expectSubviewsInside(addRecurring, "添加周期任务面板")
        expect(addSingle.frame.width == PlanSheet.width && addRecurring.frame.width == PlanSheet.width, "任务编辑面板宽度一致")
        expect(addRecurring.frame.height > addSingle.frame.height, "周期任务面板为重复星期留出空间")

        if let occurrence = weeklyStore.occurrences(on: today).first(where: { $0.isRecurring }) {
            let editSheet = TaskEditorSheet.debugMakeEditSheet(store: weeklyStore, occurrence: occurrence)
            let editRecurring = editSheet.debugPanel
            expectSubviewsInside(editRecurring, "编辑周期任务面板")
            expect(editRecurring.frame.height > addSingle.frame.height, "编辑周期任务面板容纳范围与实际时长")
            let picker = editSheet.debugTimePicker
            let loadedMinute = SheetStyle.minute(fromTime: picker.dateValue, calendar: weeklyStore.calendar)
            let loadedCorrectly = occurrence.startMinute.map { loadedMinute == $0 } ?? true
            picker.dateValue = SheetStyle.timeDate(minute: 13 * 60 + 45, calendar: weeklyStore.calendar)
            let selectedMinute = SheetStyle.minute(fromTime: picker.dateValue, calendar: weeklyStore.calendar)
            expect(
                picker.datePickerStyle == .textFieldAndStepper
                    && picker.datePickerElements == [.hourMinute]
                    && picker.locale?.identifier == "en_GB"
                    && loadedCorrectly
                    && selectedMinute == 13 * 60 + 45,
                "任务编辑使用可选时分的 24 小时时间选择器"
            )
            expect(
                picker.frame.width >= picker.intrinsicContentSize.width + 4,
                "时间选择器宽度足以完整显示"
            )
        } else {
            expect(false, "自检找不到可编辑的周期任务")
        }

        if let oneOff = weeklyStore.addOneOff(
            date: today,
            title: "面板自检单次",
            categoryId: TaskCategory.otherID,
            startMinute: nil,
            timeLabel: "睡前",
            durationMinutes: 20
        ) {
            let editOneOff = TaskEditorSheet.debugMakeEdit(store: weeklyStore, occurrence: oneOff)
            expectSubviewsInside(editOneOff, "编辑单次任务面板")
            expect(editOneOff.frame.height < addRecurring.frame.height, "单次编辑面板不显示重复星期区域")
            _ = weeklyStore.deleteOccurrence(id: oneOff.id)
        } else {
            expect(false, "无法创建用于编辑面板自检的单次任务")
        }

        let newTemplate = TemplateEditorSheet.debugMakeNew(store: weeklyStore, selectedDate: today)
        expectSubviewsInside(newTemplate, "新建周期模板面板")
        if let template = weeklyStore.templates.first {
            let editTemplate = TemplateEditorSheet.debugMakeEdit(store: weeklyStore, template: template)
            expectSubviewsInside(editTemplate, "编辑周期模板面板")
            expect(editTemplate.frame.height >= newTemplate.frame.height, "编辑模板面板容纳说明文字")
        } else {
            expect(false, "自检缺少周期模板")
        }

        let manager = TemplateManagerSheet.debugMakePanel(store: weeklyStore)
        expectSubviewsInside(manager, "周期任务管理面板")
        let category = CategoryManagerSheet.debugMakePanel(store: weeklyStore)
        expectSubviewsInside(category, "分类管理面板")
        let review = WeeklyReviewSheet.debugMakePanel(store: weeklyStore, weekStart: weeklyCurrentStart)
        expectSubviewsInside(review, "周复盘面板")
    }

    // MARK: - Helpers

    /// Delivers a synthetic left mouse-down to the panel the same way AppKit
    /// does for a physical click: straight through TodoPanel.sendEvent.
    private func clickCard() {
        let pointInRoot = NSPoint(x: 20, y: rootView.bounds.height - 20)
        let pointInWindow = rootView.convert(pointInRoot, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: pointInWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else {
            expect(false, "无法构造合成鼠标点击事件")
            return
        }
        panel.sendEvent(event)
    }

    private func submit(_ title: String) {
        rootView.debugInputField.stringValue = title
        _ = rootView.control(
            rootView.debugInputField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
    }

    private func jsonContains(_ needle: String) -> Bool {
        guard let data = try? Data(contentsOf: todoFileURL),
              let text = String(data: data, encoding: .utf8) else {
            return false
        }
        return text.contains(needle)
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
}
