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
    private let appDelegate: AppDelegate?

    private var passed = 0
    private var failures: [String] = []

    init(
        panel: TodoPanel,
        rootView: RootView,
        store: TodoStore,
        weeklyStore: WeeklyPlanStore,
        dataDirectory: URL,
        appDelegate: AppDelegate? = nil
    ) {
        self.panel = panel
        self.rootView = rootView
        self.store = store
        self.weeklyStore = weeklyStore
        self.dataDirectory = dataDirectory
        self.todoFileURL = dataDirectory.appendingPathComponent("todos.json")
        self.weeklyFileURL = dataDirectory.appendingPathComponent("weekly-plans.json")
        self.appDelegate = appDelegate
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
        checkWeeklyEmbeddedPages()
        checkEditorSheetsLayout()
        checkImportCommandLockBehavior()
        checkWeeklySaveFailureUI()
        checkWeeklyEditorActualOnlyEdit()
        checkWeeklyReviewSaveStates()
        checkWeeklyReviewFailureNavigation()
        checkWeeklyErrorFeedback()
        checkTaskTimerAndGlobalBar()
        checkWindowResizeAndPersistence()
        checkFontScaleAndAdaptiveLayouts()
        checkAppearanceSettingsAndMenus()
        checkTimerSurvivesWindowAndFontAdjustments()
        checkTimeStatsTab()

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

    private func checkWeeklyEmbeddedPages() {
        // MARK: Root main-window navigation (no secondary windows)
        let originalFrame = panel.frame
        let originalExpanded = rootView.weeklyView?.isWeekExpanded ?? false
        defer {
            if let weekly = rootView.weeklyView {
                if weekly.debugActivePage != .plan {
                    weekly.debugWeekViewButton.performClick(nil)
                }
                weekly.setWeekExpanded(originalExpanded)
                weekly.debugGoToCurrentWeek()
            }
            rootView.debugTodoTabButton.performClick(nil)
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.layoutSubtreeIfNeeded()
        }
        rootView.debugWeeklyTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        guard let weekly = rootView.weeklyView else {
            expect(false, "周计划内嵌页面自检找不到周计划视图")
            return
        }
        weekly.debugGoToCurrentWeek()
        rootView.layoutSubtreeIfNeeded()
        let selectedDate = weekly.selectedDate
        let selectedWeek = weekly.selectedWeekStart
        weekly.setWeekExpanded(true)
        rootView.layoutSubtreeIfNeeded()
        expect(
            weekly.debugActivePage == .plan
                && weekly.debugWeekViewButton.isActivePage
                && !weekly.debugReviewButton.isActivePage
                && !weekly.debugTemplatesButton.isActivePage
                && !weekly.debugCategoriesButton.isActivePage,
            "周计划计划页高亮日/周视图按钮且其他页面按钮不高亮"
        )

        let scroll = weekly.debugScrollView
        let maxPlanScroll = max(0, weekly.documentView.frame.height - scroll.contentSize.height)
        let targetScrollY = min(maxPlanScroll, 48)
        if maxPlanScroll > 1 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: targetScrollY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let savedScrollY = scroll.contentView.bounds.origin.y
        let baselineWindows = Set(
            NSApp.windows
                .filter { $0.isVisible && $0 !== panel }
                .map { ObjectIdentifier($0) }
        )

        let pages: [(String, PillButton, WeeklyPlanView.Subpage)] = [
            ("周复盘", weekly.debugReviewButton, .review),
            ("周期", weekly.debugTemplatesButton, .templates),
            ("分类", weekly.debugCategoriesButton, .categories)
        ]
        for (name, button, page) in pages {
            button.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
            let currentWindows = Set(
                NSApp.windows
                    .filter { $0.isVisible && $0 !== panel }
                    .map { ObjectIdentifier($0) }
            )
            let expectedDocument: NSView?
            switch page {
            case .review: expectedDocument = weekly.debugReviewPage
            case .templates: expectedDocument = weekly.debugTemplatesPage
            case .categories: expectedDocument = weekly.debugCategoriesPage
            case .plan: expectedDocument = weekly.documentView
            }
            let embeddedOK = weekly.debugActivePage == page
                && scroll.documentView === expectedDocument
                && expectedDocument?.window === panel
            let highlightOK = button.isActivePage
                && !weekly.debugWeekViewButton.isActivePage
                && pages.filter { $0.2 != page }.allSatisfy { !$0.1.isActivePage }
            let stateOK = weekly.selectedDate == selectedDate
                && weekly.selectedWeekStart == selectedWeek
                && weekly.isWeekExpanded
                && rootView.debugActiveTab == .weekly
                && !weekly.isHidden
            let windowOK = currentWindows == baselineWindows && NSApp.modalWindow == nil
            let layoutIssue = weeklySubpageLayoutIssue(for: weekly)
            expect(
                embeddedOK && highlightOK && stateOK && windowOK && layoutIssue == nil,
                "点击「\(name)」在主窗口滚动区切换、按钮高亮，不创建独立窗口且保留日期周"
                    + (layoutIssue.map { "（\($0)）" } ?? "")
            )
        }

        weekly.debugWeekViewButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        let scrollRestored = maxPlanScroll <= 1
            || abs(scroll.contentView.bounds.origin.y - savedScrollY) <= 1.5
        expect(
            weekly.debugActivePage == .plan
                && scroll.documentView === weekly.documentView
                && weekly.debugWeekViewButton.isActivePage
                && !weekly.debugReviewButton.isActivePage
                && !weekly.debugTemplatesButton.isActivePage
                && !weekly.debugCategoriesButton.isActivePage
                && weekly.selectedDate == selectedDate
                && weekly.selectedWeekStart == selectedWeek
                && weekly.isWeekExpanded
                && scrollRestored,
            "点击日/周视图返回任务列表，恢复滚动位置并保留日期、周与展开状态"
        )

        // Switching top tabs from an embedded page returns to the plan page
        // without changing the chosen date/week.
        weekly.debugReviewButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        rootView.debugTodoTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        expect(
            rootView.debugActiveTab == .todo
                && weekly.debugActivePage == .plan
                && weekly.selectedDate == selectedDate
                && weekly.selectedWeekStart == selectedWeek
                && weekly.isWeekExpanded,
            "从周复盘子页面切换到其他顶部标签时回到计划页并保留日期周"
        )
        rootView.debugWeeklyTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        let afterTabScroll = maxPlanScroll <= 1
            || abs(scroll.contentView.bounds.origin.y - savedScrollY) <= 1.5
        expect(
            rootView.debugActiveTab == .weekly
                && weekly.debugActivePage == .plan
                && scroll.documentView === weekly.documentView
                && weekly.selectedDate == selectedDate
                && weekly.selectedWeekStart == selectedWeek
                && afterTabScroll,
            "切回周计划标签仍显示任务列表、日期周和滚动位置"
        )

        // MARK: Isolated embedded page workflows (drafts, categories, templates)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoEmbeddedSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        let fixedNow = calendar.date(from: DateComponents(
            year: 2026, month: 1, day: 15, hour: 12, minute: 0, second: 0
        ))!
        let store = WeeklyPlanStore(
            fileURL: tempDir.appendingPathComponent("weekly-plans.json"),
            calendar: calendar,
            now: { fixedNow }
        )
        store.load()
        let today = store.today
        let yesterday = today.adding(days: -1, calendar: calendar)
        guard let template = store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: Weekday.allCases,
            startMinute: 8 * 60,
            durationMinutes: 30,
            appliedInWeekStarting: store.currentWeekStart,
            from: today
        ), let tempTemplate = store.addTemplate(
            title: "临时周期",
            categoryId: TaskCategory.otherID,
            weekdays: [.monday],
            startMinute: 7 * 60,
            durationMinutes: 20,
            appliedInWeekStarting: store.currentWeekStart,
            from: today
        ) else {
            expect(false, "内嵌页面自检无法创建周期模板")
            return
        }
        var scrollTaskIds: [UUID] = []
        for index in 0..<12 {
            if let task = store.addOneOff(
                date: yesterday,
                title: "滚动任务\(index)",
                categoryId: TaskCategory.readingID,
                startMinute: 8 * 60 + index * 30,
                durationMinutes: 15
            ) {
                scrollTaskIds.append(task.id)
            }
        }
        let view = WeeklyPlanView(frame: NSRect(x: 0, y: 0, width: 376, height: 620), store: store)
        view.layoutSubtreeIfNeeded()
        view.debugSelectDate(yesterday)
        view.layoutSubtreeIfNeeded()
        let workflowWeek = view.selectedWeekStart
        expect(
            view.debugActivePage == .plan && view.selectedDate == yesterday,
            "内嵌页面自检可先选择历史日期"
        )
        let planScroll = view.debugScrollView
        let planMaxScroll = max(0, view.documentView.frame.height - planScroll.contentSize.height)
        let planTargetY = min(planMaxScroll, 42)
        if planMaxScroll > 1 {
            planScroll.contentView.scroll(to: NSPoint(x: 0, y: planTargetY))
            planScroll.reflectScrolledClipView(planScroll.contentView)
        }
        let planSavedY = planScroll.contentView.bounds.origin.y

        view.debugReviewButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        guard let review = view.debugReviewPage else {
            expect(false, "周复盘未嵌入周计划页面")
            return
        }
        expect(
            view.debugActivePage == .review
                && view.debugReviewButton.isActivePage
                && !view.debugWeekViewButton.isActivePage
                && view.debugScrollView.documentView === review
                && review.currentWeekStart == workflowWeek
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek,
            "点击周复盘在主窗口内容区显示该周复盘并保留已选日期周"
        )
        if let issue = weeklySubpageLayoutIssue(for: view) {
            expect(false, "周复盘内嵌布局异常：\(issue)")
        } else {
            expect(true, "周复盘内嵌布局完整不溢出")
        }

        // Draft autosaves when leaving the review subpage.
        review.debugReviewTextView.string = "草稿保留"
        review.debugGoalsTextView.string = "下周目标保留"
        view.debugTemplatesButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        guard let templates = view.debugTemplatesPage else {
            expect(false, "周期管理未嵌入周计划页面")
            return
        }
        expect(
            view.debugActivePage == .templates
                && templates.debugListView.debugRows.count == store.templates.count
                && store.review(weekStarting: workflowWeek)?.review == "草稿保留"
                && store.review(weekStarting: workflowWeek)?.nextWeekGoals == "下周目标保留"
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek,
            "切换子页面时周复盘草稿自动保存并保留已选日期周"
        )
        if let issue = weeklySubpageLayoutIssue(for: view) {
            expect(false, "周期管理内嵌布局异常：\(issue)")
        } else {
            expect(true, "周期管理内嵌布局完整不溢出")
        }

        if let tempRow = templates.debugListView.debugRows.first(where: { $0.template.id == tempTemplate.id }) {
            tempRow.debugDeleteButton.performClick(nil)
            view.layoutSubtreeIfNeeded()
            expect(
                store.templates.count == 1
                    && templates.debugListView.debugRows.count == 1
                    && store.templates.allSatisfy { $0.id != tempTemplate.id }
                    && view.selectedDate == yesterday,
                "周期管理内嵌页可删除模板并即时更新列表"
            )
        } else {
            expect(false, "周期管理内嵌页找不到待删除模板行")
        }
        let templateProbe = TemplateManagerView.debugMakeView(store: store)
        var newRequested = false
        var editRequested: UUID?
        templateProbe.onNew = { newRequested = true }
        templateProbe.onEdit = { editRequested = $0 }
        templateProbe.debugNewButton.performClick(nil)
        templateProbe.debugListView.debugRows.first?.debugEditButton.performClick(nil)
        expect(
            newRequested && editRequested == template.id,
            "周期管理内嵌页新建/编辑按钮保留原有编辑入口"
        )

        // Returning to review reloads the saved draft; entering categories
        // works from the same shared scroll area.
        view.debugReviewButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            view.debugActivePage == .review
                && view.debugReviewPage?.debugReviewTextView.string == "草稿保留"
                && view.debugReviewPage?.debugGoalsTextView.string == "下周目标保留"
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek,
            "返回周复盘子页面恢复已保存草稿与所选周"
        )
        view.debugCategoriesButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        guard let categories = view.debugCategoriesPage else {
            expect(false, "分类管理未嵌入周计划页面")
            return
        }
        expect(
            view.debugActivePage == .categories
                && view.debugCategoriesButton.isActivePage
                && !view.debugReviewButton.isActivePage
                && categories.debugListView.debugRows.count == store.categories.count
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek,
            "点击分类在主窗口内容区显示分类管理并保留已选日期周"
        )
        if let issue = weeklySubpageLayoutIssue(for: view) {
            expect(false, "分类管理内嵌布局异常：\(issue)")
        } else {
            expect(true, "分类管理内嵌布局完整不溢出")
        }
        let readingRow = categories.debugListView.debugRows.first(where: { $0.categoryId == TaskCategory.readingID })
        expect(
            readingRow?.deleteButton.isEnabled == false,
            "正在使用的分类不允许删除"
        )

        let baselineCategories = store.categories.count
        categories.debugAddButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            categories.debugListView.debugRows.count == baselineCategories + 1
                && weeklySubpageLayoutIssue(for: view) == nil,
            "分类管理可添加草稿行且布局随内容扩展"
        )
        categories.debugSaveButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            categories.debugErrorLabel.stringValue == "分类名称不能为空"
                && store.categories.count == baselineCategories
                && weeklySubpageLayoutIssue(for: view) == nil,
            "分类名称为空时内嵌页显示错误且不保存"
        )

        guard let draftRow = categories.debugListView.debugRows.last else {
            expect(false, "找不到新建分类草稿行")
            return
        }
        draftRow.nameField.stringValue = "新分类"
        draftRow.colorWell.color = NSColor(hex: "#123456") ?? Palette.accent
        categories.debugSaveButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let newCategory = store.categories.first(where: { $0.name == "新分类" })
        expect(
            categories.debugErrorLabel.stringValue == "已保存"
                && newCategory != nil
                && ColorHex.normalize(newCategory?.colorHex ?? "") == "#123456"
                && categories.debugListView.debugRows.count == store.categories.count
                && view.debugActivePage == .categories
                && weeklySubpageLayoutIssue(for: view) == nil,
            "分类管理内嵌页可保存新分类名称与颜色并保持当前页面"
        )

        // Duplicate validation keeps the draft row intact.
        categories.debugAddButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        guard let duplicateRow = categories.debugListView.debugRows.last else {
            expect(false, "找不到重复分类测试行")
            return
        }
        duplicateRow.nameField.stringValue = "阅读"
        categories.debugSaveButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            categories.debugErrorLabel.stringValue.contains("分类名称重复")
                && store.categories.count == baselineCategories + 1
                && categories.debugListView.debugRows.contains { $0 === duplicateRow }
                && weeklySubpageLayoutIssue(for: view) == nil,
            "分类名称重复时显示错误并保留草稿行"
        )
        duplicateRow.deleteButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            !categories.debugListView.debugRows.contains { $0 === duplicateRow }
                && weeklySubpageLayoutIssue(for: view) == nil,
            "分类草稿行可删除并更新布局"
        )

        // Unsaved category draft survives switching subpages and returns.
        guard let readingDraftRow = categories.debugListView.debugRows.first(where: {
            $0.categoryId == TaskCategory.readingID
        }) else {
            expect(false, "找不到阅读分类行")
            return
        }
        readingDraftRow.nameField.stringValue = "阅读临时"
        view.debugTemplatesButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            view.debugActivePage == .templates
                && store.category(id: TaskCategory.readingID)?.name == "阅读",
            "分类未保存修改不会提前写入数据层"
        )
        view.debugCategoriesButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let returnedReadingRow = categories.debugListView.debugRows.first(where: {
            $0.categoryId == TaskCategory.readingID
        })
        expect(
            view.debugActivePage == .categories
                && returnedReadingRow?.nameField.stringValue == "阅读临时"
                && store.category(id: TaskCategory.readingID)?.name == "阅读"
                && weeklySubpageLayoutIssue(for: view) == nil,
            "切换子页面后返回分类管理仍保留未保存草稿"
        )
        categories.debugSaveButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        expect(
            store.category(id: TaskCategory.readingID)?.name == "阅读临时"
                && categories.debugErrorLabel.stringValue == "已保存",
            "分类草稿可在返回后保存到数据层"
        )
        if let revertRow = categories.debugListView.debugRows.first(where: {
            $0.categoryId == TaskCategory.readingID
        }) {
            revertRow.nameField.stringValue = "阅读"
            categories.debugSaveButton.performClick(nil)
            view.layoutSubtreeIfNeeded()
        }

        // Deleting an unused existing category persists on save.
        if let otherRow = categories.debugListView.debugRows.first(where: {
            $0.categoryId == TaskCategory.otherID
        }) {
            expect(otherRow.deleteButton.isEnabled, "未使用的分类可删除")
            otherRow.deleteButton.performClick(nil)
            view.layoutSubtreeIfNeeded()
            categories.debugSaveButton.performClick(nil)
            view.layoutSubtreeIfNeeded()
            expect(
                !store.categories.contains { $0.id == TaskCategory.otherID }
                    && categories.debugErrorLabel.stringValue == "已保存"
                    && weeklySubpageLayoutIssue(for: view) == nil,
                "删除未使用分类并保存后数据层移除该分类"
            )
        } else {
            expect(false, "找不到未使用的默认分类行")
        }

        // Back to plan: selected date/week and scroll position restore.
        view.debugWeekViewButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let planScrollRestored = planMaxScroll <= 1
            || abs(planScroll.contentView.bounds.origin.y - planSavedY) <= 1.5
        expect(
            view.debugActivePage == .plan
                && view.debugScrollView.documentView === view.documentView
                && view.debugWeekViewButton.isActivePage
                && !view.debugCategoriesButton.isActivePage
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek
                && planScrollRestored,
            "从子页面返回任务列表恢复原有滚动位置并保留已选日期周"
        )

        // Leaving for another top-level tab auto-saves review and restores plan.
        view.debugReviewButton.performClick(nil)
        view.layoutSubtreeIfNeeded()
        view.debugReviewPage?.debugReviewTextView.string = "切换标签前自动保存"
        let leaveOK = view.prepareToLeaveTab()
        view.layoutSubtreeIfNeeded()
        expect(
            leaveOK
                && view.debugActivePage == .plan
                && store.review(weekStarting: workflowWeek)?.review == "切换标签前自动保存"
                && view.selectedDate == yesterday
                && view.selectedWeekStart == workflowWeek,
            "从周复盘离开到其他标签前自动保存草稿并回到任务列表"
        )

        // Review save failure while switching subpages: cancel stays and keeps
        // the draft; discard explicitly gives it up and allows switching.
        let blocker = tempDir.appendingPathComponent("embedded-review-blocker")
        do {
            try Data("x".utf8).write(to: blocker)
        } catch {
            expect(false, "无法创建内嵌复盘保存失败占位文件")
            return
        }
        let failingStore = WeeklyPlanStore(
            fileURL: blocker.appendingPathComponent("weekly-plans.json"),
            calendar: calendar,
            now: { fixedNow }
        )
        failingStore.load()
        let failingView = WeeklyPlanView(frame: NSRect(x: 0, y: 0, width: 376, height: 620), store: failingStore)
        failingView.layoutSubtreeIfNeeded()
        failingView.debugReviewButton.performClick(nil)
        failingView.layoutSubtreeIfNeeded()
        guard let failingReview = failingView.debugReviewPage else {
            expect(false, "保存失败自检找不到内嵌复盘页")
            return
        }
        failingReview.debugReviewTextView.string = "需要保留的草稿"
        failingReview.debugGoalsTextView.string = "需要保留的目标"
        failingReview.debugFailedSaveDecision = { _ in .cancel }
        failingView.debugTemplatesButton.performClick(nil)
        failingView.layoutSubtreeIfNeeded()
        expect(
            failingView.debugActivePage == .review
                && failingView.debugReviewButton.isActivePage
                && failingReview.debugReviewTextView.string == "需要保留的草稿"
                && failingReview.debugGoalsTextView.string == "需要保留的目标"
                && failingReview.debugStatusLabel.stringValue.contains("失败")
                && failingStore.review(weekStarting: failingStore.currentWeekStart) == nil,
            "切换子页面时复盘保存失败并取消则留在原页并保留草稿"
        )
        failingReview.debugFailedSaveDecision = { _ in .discard }
        failingView.debugTemplatesButton.performClick(nil)
        failingView.layoutSubtreeIfNeeded()
        expect(
            failingView.debugActivePage == .templates
                && failingStore.review(weekStarting: failingStore.currentWeekStart) == nil
                && failingReview.debugReviewTextView.string.isEmpty,
            "明确确认放弃复盘草稿后才切换到其他子页面"
        )

        // Retry saves and continues switching after the write failure clears.
        let retryBlocker = tempDir.appendingPathComponent("embedded-review-retry")
        do {
            try Data("x".utf8).write(to: retryBlocker)
        } catch {
            expect(false, "无法创建内嵌复盘重试占位文件")
            return
        }
        let retryStore = WeeklyPlanStore(
            fileURL: retryBlocker.appendingPathComponent("weekly-plans.json"),
            calendar: calendar,
            now: { fixedNow }
        )
        retryStore.load()
        let retryView = WeeklyPlanView(frame: NSRect(x: 0, y: 0, width: 376, height: 620), store: retryStore)
        retryView.layoutSubtreeIfNeeded()
        retryView.debugReviewButton.performClick(nil)
        retryView.layoutSubtreeIfNeeded()
        let retryReview = retryView.debugReviewPage
        retryReview?.debugReviewTextView.string = "重试后保存的草稿"
        var retryPrompts = 0
        retryReview?.debugFailedSaveDecision = { _ in
            retryPrompts += 1
            if retryPrompts == 1 {
                try? FileManager.default.removeItem(at: retryBlocker)
                try? FileManager.default.createDirectory(at: retryBlocker, withIntermediateDirectories: true)
                return .retry
            }
            return .cancel
        }
        retryView.debugTemplatesButton.performClick(nil)
        retryView.layoutSubtreeIfNeeded()
        expect(
            retryPrompts == 1
                && retryView.debugActivePage == .templates
                && retryStore.review(weekStarting: retryStore.currentWeekStart)?.review == "重试后保存的草稿",
            "切换子页面时复盘保存失败可重试并继续切换"
        )
        _ = scrollTaskIds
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
        let sheet = WeeklyReviewView.debugMakeView(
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
        let sheet = WeeklyReviewView.debugMakeView(store: store, weekStart: start)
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
        let sheet = WeeklyReviewView.debugMakeView(store: store, weekStart: store.currentWeekStart)
        let originalStart = sheet.debugCurrentWeekStart
        let nextStart = originalStart.adding(days: 7, calendar: store.calendar)
        var decisions: [WeeklyReviewView.FailedSaveDecision] = []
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

        var openedWeek: LocalDate?
        sheet.onOpenPlan = { openedWeek = $0 }
        decisions = [.cancel]
        sheet.debugAttemptOpenPlan()
        expect(openedWeek == nil, "复盘保存失败并取消时不打开周计划")
        expect(sheet.debugReviewTextView.string == "需要保留的复盘草稿", "取消打开周计划后草稿保留")

        decisions = [.cancel]
        expect(!sheet.confirmSaveBeforeLeaving(), "复盘保存失败并取消时不会离开复盘页面")
        expect(
            sheet.debugReviewTextView.string == "需要保留的复盘草稿"
                && sheet.debugGoalsTextView.string == "需要保留的下周目标",
            "取消离开复盘页面后草稿与目标保留"
        )

        let discardSheet = WeeklyReviewView.debugMakeView(store: store, weekStart: originalStart)
        discardSheet.debugReviewTextView.string = "要放弃的草稿"
        discardSheet.debugFailedSaveDecision = { _ in .discard }
        expect(discardSheet.confirmSaveBeforeLeaving(), "明确确认放弃草稿后允许离开复盘页面")
        expect(store.review(weekStarting: originalStart) == nil, "放弃草稿不会写入失败内容")
        expect(discardSheet.debugReviewTextView.string.isEmpty, "明确放弃草稿后清除未保存草稿")

        let switchSheet = WeeklyReviewView.debugMakeView(store: store, weekStart: originalStart)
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
        let retrySheet = WeeklyReviewView.debugMakeView(store: retryStore, weekStart: retryStore.currentWeekStart)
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

        let healthyDirectory = dataDirectory.appendingPathComponent(
            "review-open-plan-\(UUID().uuidString)",
            isDirectory: true
        )
        let healthyStore = WeeklyPlanStore(fileURL: healthyDirectory.appendingPathComponent("weekly-plans.json"))
        healthyStore.load()
        let openView = WeeklyReviewView.debugMakeView(store: healthyStore, weekStart: healthyStore.currentWeekStart)
        openView.debugReviewTextView.string = "打开计划前自动保存"
        openView.debugGoalsTextView.string = "下周目标"
        var jumpedWeek: LocalDate?
        openView.onOpenPlan = { jumpedWeek = $0 }
        openView.debugOpenPlanButton.performClick(nil)
        expect(
            jumpedWeek == healthyStore.currentWeekStart
                && healthyStore.review(weekStarting: healthyStore.currentWeekStart)?.review == "打开计划前自动保存",
            "点击打开这周计划会先自动保存再返回计划页"
        )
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

    }

    // MARK: - Window resize & font scaling

    private func keyEvent(_ characters: String, flags: NSEvent.ModifierFlags) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 0
        )
    }

    private func rootTodoLayoutOK() -> Bool {
        rootView.debugTodoTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        let bounds = rootView.bounds
        guard bounds.width > 1, bounds.height > 1 else { return false }

        let field = rootView.debugInputField
        guard let container = field.superview else { return false }
        let containerRect = container.convert(container.bounds, to: rootView)
        if containerRect.minX < -0.5 || containerRect.maxX > bounds.width + 0.5
            || containerRect.minY < -0.5 || containerRect.maxY > bounds.height + 0.5 {
            return false
        }
        let fieldRect = field.convert(field.bounds, to: rootView)
        if fieldRect.minX < containerRect.minX - 0.5 || fieldRect.maxX > containerRect.maxX + 0.5
            || fieldRect.minY < containerRect.minY - 0.5 || fieldRect.maxY > containerRect.maxY + 0.5 {
            return false
        }
        if containerRect.height + 0.5 < Typography.lineHeight(Typography.input) {
            return false
        }

        let headerButtons = [
            rootView.debugPinButton,
            rootView.debugCloseButton,
            rootView.debugTodoTabButton,
            rootView.debugWeeklyTabButton,
            rootView.debugStatsTabButton
        ]
        for button in headerButtons {
            let rect = button.convert(button.bounds, to: rootView)
            if rect.minX < -0.5 || rect.maxX > bounds.width + 0.5
                || rect.minY < -0.5 || rect.maxY > bounds.height + 0.5 {
                return false
            }
        }
        for i in headerButtons.indices {
            for j in headerButtons.indices where j > i {
                let a = headerButtons[i].convert(headerButtons[i].bounds, to: rootView)
                let b = headerButtons[j].convert(headerButtons[j].bounds, to: rootView)
                if a.intersects(b.insetBy(dx: 0.5, dy: 0.5)) { return false }
            }
        }

        let list = rootView.debugList
        var lastMaxY: CGFloat = -CGFloat.greatestFiniteMagnitude
        for row in list.debugRows {
            if row.frame.minX < -0.5 || row.frame.maxX > list.bounds.width + 0.5 { return false }
            if row.frame.minY < lastMaxY - 0.5 { return false }
            lastMaxY = row.frame.maxY
            if row.frame.height + 0.5 < Typography.lineHeight(Typography.row) { return false }
            let rowButtons = [row.debugCheckButton, row.debugDeleteButton].filter { !$0.isHidden }
            for button in rowButtons {
                let rect = button.frame
                if rect.minX < -0.5 || rect.maxX > row.bounds.width + 0.5
                    || rect.minY < -0.5 || rect.maxY > row.bounds.height + 0.5 {
                    return false
                }
            }
            for i in rowButtons.indices {
                for j in rowButtons.indices where j > i {
                    if rowButtons[i].frame.intersects(rowButtons[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                        return false
                    }
                }
            }
        }

        let bar = rootView.debugTimerBar
        if !bar.isHidden {
            let barRect = bar.convert(bar.bounds, to: rootView)
            if barRect.minX < -0.5 || barRect.maxX > bounds.width + 0.5
                || barRect.maxY > bounds.height + 0.5 {
                return false
            }
        }
        return true
    }

    private func embeddedPageSubviewIssue(_ page: NSView) -> String? {
        let bounds = page.bounds
        let visible = page.subviews.filter { !$0.isHidden }
        for sub in visible {
            let frame = sub.frame
            if frame.width < 1 || frame.height < 1 {
                return "\(type(of: sub)) 尺寸为空 \(frame)"
            }
            if frame.minX < -0.5 || frame.maxX > bounds.width + 0.5
                || frame.minY < -0.5 || frame.maxY > bounds.height + 0.5 {
                return "\(type(of: sub)) 超出页面 \(frame) / \(bounds.size)"
            }
        }
        for i in visible.indices {
            for j in visible.indices where j > i {
                if visible[i].frame.intersects(visible[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                    return "\(type(of: visible[i])) 与 \(type(of: visible[j])) 重叠"
                }
            }
        }
        return nil
    }

    /// Checks the embedded review / template / category page currently shown
    /// inside the weekly page's shared scroll area.
    private func weeklySubpageLayoutIssue(for weekly: WeeklyPlanView) -> String? {
        let active = weekly.debugActivePage
        guard active != .plan else { return "当前不在子页面" }
        let scroll = weekly.debugScrollView
        let bounds = weekly.bounds
        let scrollFrame = scroll.frame
        let actionBottom = weekly.debugActionButtons
            .filter { !$0.isHidden }
            .map { $0.frame.maxY }
            .max() ?? 0
        if scrollFrame.minY < actionBottom - 0.5
            || scrollFrame.maxY > bounds.height + 0.5
            || scrollFrame.minX < -0.5
            || scrollFrame.maxX > bounds.width + 0.5 {
            return "共享滚动区未位于操作栏下方或溢出 \(scrollFrame)"
        }
        if scrollFrame.height < 30 { return "子页面滚动区高度不足 \(scrollFrame.height)" }
        let contentSize = scroll.contentSize
        guard let doc = scroll.documentView else { return "子页面滚动区没有内容视图" }

        let page: NSView
        let requiredHeight: CGFloat
        let expectedActive: (PillButton, String)
        switch active {
        case .review:
            guard let review = weekly.debugReviewPage, doc === review else {
                return "周复盘未嵌入共享滚动区"
            }
            page = review
            requiredHeight = review.debugContentHeight
            expectedActive = (weekly.debugReviewButton, "周复盘")
            if let issue = embeddedPageSubviewIssue(review) { return "周复盘：\(issue)" }
            let save = review.debugSaveButton
            let open = review.debugOpenPlanButton
            for button in [save, open] {
                if button.frame.height + 0.5 < button.intrinsicContentSize.height {
                    return "周复盘按钮高度不足 \(button.frame.height) < \(button.intrinsicContentSize.height)"
                }
                if button.frame.maxX > review.bounds.width + 0.5
                    || button.frame.maxY > review.bounds.height + 0.5 {
                    return "周复盘按钮被裁切 \(button.frame)"
                }
            }
            let reviewBox = review.debugReviewTextView.frame
            let goalsBox = review.debugGoalsTextView.frame
            if reviewBox.width < 60 || goalsBox.width < 60
                || reviewBox.height + 0.5 < Typography.lineHeight(Typography.reviewText) * 6
                || goalsBox.height + 0.5 < Typography.lineHeight(Typography.reviewText) * 4 {
                return "周复盘输入区尺寸异常"
            }
        case .templates:
            guard let templates = weekly.debugTemplatesPage, doc === templates else {
                return "周期管理未嵌入共享滚动区"
            }
            page = templates
            requiredHeight = templates.contentHeight
            expectedActive = (weekly.debugTemplatesButton, "周期")
            if let issue = embeddedPageSubviewIssue(templates) { return "周期管理：\(issue)" }
            let list = templates.debugListView
            for (index, row) in list.debugRows.enumerated() {
                let frame = row.frame
                if frame.minX < -0.5 || frame.maxX > list.bounds.width + 0.5
                    || frame.minY < -0.5 || frame.maxY > list.bounds.height + 0.5 {
                    return "周期行 \(index) 溢出列表 \(frame) / \(list.bounds.size)"
                }
                if frame.height + 0.5 < TemplateRowView.minimumRowHeight {
                    return "周期行 \(index) 高度不足 \(frame.height)"
                }
                if let issue = embeddedPageSubviewIssue(row) {
                    return "周期行 \(index)：\(issue)"
                }
            }
            for i in list.debugRows.indices {
                for j in list.debugRows.indices where j > i {
                    if list.debugRows[i].frame.intersects(
                        list.debugRows[j].frame.insetBy(dx: 0.5, dy: 0.5)
                    ) {
                        return "周期行 \(i) 与 \(j) 重叠"
                    }
                }
            }
            let new = templates.debugNewButton
            if new.frame.height + 0.5 < new.intrinsicContentSize.height
                || new.frame.maxX > templates.bounds.width + 0.5
                || new.frame.maxY > templates.bounds.height + 0.5 {
                return "周期管理新建按钮被裁切 \(new.frame)"
            }
        case .categories:
            guard let categories = weekly.debugCategoriesPage, doc === categories else {
                return "分类管理未嵌入共享滚动区"
            }
            page = categories
            requiredHeight = categories.contentHeight
            expectedActive = (weekly.debugCategoriesButton, "分类")
            if let issue = embeddedPageSubviewIssue(categories) { return "分类管理：\(issue)" }
            let list = categories.debugListView
            for (index, row) in list.debugRows.enumerated() {
                let frame = row.frame
                if frame.minX < -0.5 || frame.maxX > list.bounds.width + 0.5
                    || frame.minY < -0.5 || frame.maxY > list.bounds.height + 0.5 {
                    return "分类行 \(index) 溢出列表 \(frame) / \(list.bounds.size)"
                }
                if frame.height + 0.5 < CategoryRowView.rowHeight {
                    return "分类行 \(index) 高度不足 \(frame.height)"
                }
                if let issue = embeddedPageSubviewIssue(row) {
                    return "分类行 \(index)：\(issue)"
                }
                if row.nameField.frame.width < 40 {
                    return "分类行 \(index) 名称输入框过窄 \(row.nameField.frame.width)"
                }
            }
            for i in list.debugRows.indices {
                for j in list.debugRows.indices where j > i {
                    if list.debugRows[i].frame.intersects(
                        list.debugRows[j].frame.insetBy(dx: 0.5, dy: 0.5)
                    ) {
                        return "分类行 \(i) 与 \(j) 重叠"
                    }
                }
            }
            for button in [categories.debugAddButton, categories.debugSaveButton] {
                if button.frame.height + 0.5 < button.intrinsicContentSize.height
                    || button.frame.maxX > categories.bounds.width + 0.5
                    || button.frame.maxY > categories.bounds.height + 0.5 {
                    return "分类管理按钮被裁切 \(button.frame)"
                }
            }
        case .plan:
            return "当前不在子页面"
        }

        if weekly.debugActivePage != active { return "子页面状态不一致" }
        let pageButtons: [(PillButton, Bool, String)] = [
            (weekly.debugWeekViewButton, false, "日/周视图"),
            (weekly.debugReviewButton, active == .review, "周复盘"),
            (weekly.debugTemplatesButton, active == .templates, "周期"),
            (weekly.debugCategoriesButton, active == .categories, "分类")
        ]
        if expectedActive.0.isActivePage == false {
            return "当前子页面按钮未高亮：\(expectedActive.1)"
        }
        for (button, shouldBeActive, name) in pageButtons where button.isActivePage != shouldBeActive {
            return "页面按钮高亮状态异常：\(name)"
        }

        if abs(page.frame.width - contentSize.width) > 1 {
            return "子页面内容宽度与滚动视口不一致 \(page.frame.width) / \(contentSize.width)"
        }
        if page.frame.minX < -0.5 || page.frame.height + 0.5 < contentSize.height {
            return "子页面内容高度不足视口 \(page.frame) / \(contentSize)"
        }
        if page.frame.height + 0.5 < requiredHeight {
            return "子页面内容被截断 \(page.frame.height) < \(requiredHeight)"
        }
        if page.frame.height < 60 { return "子页面内容高度过小" }
        return nil
    }

    /// Clicks each weekly subpage button (review / templates / categories) and
    /// then returns to the plan page through the day/week button. Verifies the
    /// selected date/week and expanded state survive every switch.
    private func weeklyEmbeddedPagesLayoutIssue() -> String? {
        guard let weekly = rootView.weeklyView else { return "找不到周计划视图" }
        let savedDate = weekly.selectedDate
        let savedWeek = weekly.selectedWeekStart
        let savedExpanded = weekly.isWeekExpanded
        let cases: [(WeeklyPlanView.Subpage, PillButton, String)] = [
            (.review, weekly.debugReviewButton, "周复盘"),
            (.templates, weekly.debugTemplatesButton, "周期"),
            (.categories, weekly.debugCategoriesButton, "分类")
        ]
        var result: String?
        for (page, button, name) in cases {
            button.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
            if weekly.debugActivePage != page {
                result = "点击\(name)未切换到对应页面"
                break
            }
            if weekly.selectedDate != savedDate || weekly.selectedWeekStart != savedWeek {
                result = "切换到\(name)时改变了已选日期/周"
                break
            }
            if let issue = weeklySubpageLayoutIssue(for: weekly) {
                result = "\(name)：\(issue)"
                break
            }
        }
        if weekly.debugActivePage != .plan {
            weekly.debugWeekViewButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
        }
        if result == nil {
            if weekly.debugActivePage != .plan {
                result = "点击日视图/周视图未返回任务列表"
            } else if weekly.isWeekExpanded != savedExpanded {
                result = "从子页面返回时改变了日/周视图状态"
            } else if weekly.selectedDate != savedDate || weekly.selectedWeekStart != savedWeek {
                result = "从子页面返回时改变了已选日期/周"
            } else if weekly.debugScrollView.documentView !== weekly.debugPlanDocumentView {
                result = "返回后滚动区未恢复任务列表"
            } else if !weekly.debugWeekViewButton.isActivePage
                || weekly.debugReviewButton.isActivePage
                || weekly.debugTemplatesButton.isActivePage
                || weekly.debugCategoriesButton.isActivePage {
                result = "返回任务列表后页面按钮高亮未恢复"
            }
        }
        return result
    }

    private func weeklyLayoutOK() -> Bool {
        rootView.debugWeeklyTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        guard let weekly = rootView.weeklyView else { return false }
        weekly.layoutSubtreeIfNeeded()
        let bounds = weekly.bounds
        guard bounds.width > 50, bounds.height > 60 else { return false }

        let nav = weekly.navBar.frame
        let strip = weekly.dayStrip.frame
        if nav.maxX > bounds.width + 0.5 || strip.maxX > bounds.width + 0.5
            || strip.maxY > bounds.height + 0.5 {
            return false
        }

        let actionButtons = weekly.debugActionButtons.filter { !$0.isHidden }
        for button in actionButtons {
            let rect = button.frame
            if rect.minX < -0.5 || rect.maxX > bounds.width + 0.5
                || rect.maxY > bounds.height + 0.5
                || rect.height + 0.5 < button.intrinsicContentSize.height {
                return false
            }
        }
        for i in actionButtons.indices {
            for j in actionButtons.indices where j > i {
                if actionButtons[i].frame.intersects(actionButtons[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                    return false
                }
            }
        }

        let scroll = weekly.debugScrollView.frame
        if scroll.minY < 0 || scroll.maxY > bounds.height + 0.5 || scroll.height < 30 { return false }
        if !actionButtons.allSatisfy({ $0.frame.maxY <= scroll.minY + 0.5 }) { return false }
        let banner = weekly.debugErrorBanner
        if !banner.isHidden {
            if banner.frame.maxX > bounds.width + 0.5 || banner.frame.maxY > scroll.minY + 0.5 {
                return false
            }
        }

        let doc = weekly.documentView
        if abs(doc.frame.width - weekly.debugScrollView.contentSize.width) > 1 { return false }
        if doc.debugStatCardRect.maxX > doc.bounds.width + 0.5 { return false }
        if doc.debugCategoryCardRect.maxX > doc.bounds.width + 0.5 { return false }
        if !doc.debugHeaderRects.allSatisfy({ $0.maxX <= doc.bounds.width + 0.5 }) { return false }
        for rect in doc.debugCategoryRowRects {
            if rect.minX < doc.debugCategoryCardRect.minX - 0.5
                || rect.maxX > doc.debugCategoryCardRect.maxX + 0.5
                || rect.minY < doc.debugCategoryCardRect.minY - 0.5
                || rect.maxY > doc.debugCategoryCardRect.maxY + 0.5 {
                return false
            }
        }
        for row in doc.debugRows {
            if row.frame.minX < -0.5 || row.frame.maxX > doc.bounds.width + 0.5 { return false }
            let title = row.debugTitleRect
            let meta = row.debugMetaRect
            if title.maxX > row.bounds.width + 0.5 || title.maxY > row.bounds.height + 0.5
                || meta.maxX > row.bounds.width + 0.5 || meta.maxY > row.bounds.height + 0.5 {
                return false
            }
            if meta.minY < title.minY { return false }
            let rowButtons = [
                row.debugCheckButton, row.debugEditButton, row.debugDeleteButton,
                row.debugStartButton, row.debugTimerToggleButton,
                row.debugCompleteButton, row.debugRecordButton
            ].filter { !$0.isHidden }
            for button in rowButtons {
                let rect = button.frame
                if rect.minX < -0.5 || rect.maxX > row.bounds.width + 0.5
                    || rect.minY < -0.5 || rect.maxY > row.bounds.height + 0.5 {
                    return false
                }
            }
            for i in rowButtons.indices {
                for j in rowButtons.indices where j > i {
                    if rowButtons[i].frame.intersects(rowButtons[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                        return false
                    }
                }
            }
        }
        return true
    }

    private func sheetLayoutIssue(_ panel: NSPanel) -> String? {
        guard let content = panel.contentView else { return "缺少内容视图" }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if panel.frame.width > screen.width + 1 || panel.frame.height > screen.height + 1 {
            return "面板超出屏幕：\(panel.frame.size) 屏幕 \(screen.size)"
        }
        let container: NSView
        if let scroll = content as? NSScrollView, let document = scroll.documentView {
            container = document
        } else {
            container = content
        }
        container.layoutSubtreeIfNeeded()
        let bounds = container.bounds
        if bounds.width < 360 || bounds.height < 200 {
            return "内容尺寸过小：\(bounds.size)"
        }
        if let issue = containerLayoutIssue(container, depth: 0) {
            return issue
        }
        return nil
    }

    private func containerLayoutIssue(_ view: NSView, depth: Int) -> String? {
        if depth > 8 { return "视图嵌套过深" }
        if view is NSTextView { return nil }
        let bounds = view.bounds
        let visible = view.subviews.filter { !$0.isHidden }
        for sub in visible {
            if sub is NSClipView { continue }
            let frame = sub.frame
            if frame.minX < -0.5 || frame.minY < -0.5
                || frame.maxX > bounds.width + 0.5 || frame.maxY > bounds.height + 0.5 {
                return "\(type(of: sub)) \(frame) 超出 \(type(of: view)) \(bounds.size)"
            }
            if frame.width < 1 || frame.height < 1 {
                return "\(type(of: sub)) 尺寸为空"
            }
        }
        for i in visible.indices {
            for j in visible.indices where j > i {
                if visible[i] is NSClipView || visible[j] is NSClipView { continue }
                if visible[i].frame.intersects(visible[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                    return "\(type(of: visible[i])) 与 \(type(of: visible[j])) 重叠"
                }
            }
        }
        for sub in visible {
            if sub is NSClipView { continue }
            if let scroll = sub as? NSScrollView {
                if let document = scroll.documentView, !(document is NSTextView) {
                    if let issue = containerLayoutIssue(document, depth: depth + 1) { return issue }
                }
                continue
            }
            if sub is NSButton || sub is NSTextField || sub is NSTextView || sub is NSSlider
                || sub is NSPopUpButton || sub is NSSegmentedControl || sub is NSDatePicker
                || sub is NSColorWell {
                continue
            }
            if let issue = containerLayoutIssue(sub, depth: depth + 1) { return issue }
        }
        return nil
    }

    private func checkWindowResizeAndPersistence() {
        guard let main = NSScreen.main ?? NSScreen.screens.first else {
            expect(false, "找不到主屏幕")
            return
        }
        let visible = main.visibleFrame
        let maximum = WindowGeometry.maximumSize(for: main)
        expect(
            abs(maximum.width - (visible.width - WindowGeometry.edgeMargin * 2)) < 0.5
                && abs(maximum.height - (visible.height - WindowGeometry.edgeMargin * 2)) < 0.5,
            "最大窗口尺寸跟随当前屏幕可用区域"
        )
        let cappedOld = maximum.width > 560 || maximum.height > 900
        let oldCapApplied = maximum.width <= 560 + 0.5 && maximum.height <= 900 + 0.5
        expect(!(oldCapApplied && cappedOld), "不再固定限制为 560×900")

        let min100 = WindowGeometry.minimumSize(fontScale: 1.0)
        let min200 = WindowGeometry.minimumSize(fontScale: 2.0)
        expect(min100 == CGSize(width: 320, height: 380), "100% 字体时最小窗口尺寸保持 320×380")
        expect(
            min200.width > min100.width && min200.height > min100.height,
            "最小窗口尺寸随字体缩放动态增大"
        )

        let largeFrame = NSRect(
            x: visible.minX + WindowGeometry.edgeMargin,
            y: visible.minY + WindowGeometry.edgeMargin,
            width: min(visible.width - WindowGeometry.edgeMargin * 2, 1200),
            height: min(visible.height - WindowGeometry.edgeMargin * 2, 950)
        )
        let restored = WindowGeometry.initialFrame(
            saved: FrameState(largeFrame),
            screens: NSScreen.screens,
            mainScreen: main,
            fontScale: 1.0
        )
        expect(
            abs(restored.width - largeFrame.width) < 1 && abs(restored.height - largeFrame.height) < 1,
            "超过旧版上限的窗口尺寸可在启动时恢复"
        )
        let offscreen = WindowGeometry.initialFrame(
            saved: FrameState(CGRect(x: -40000, y: -40000, width: 800, height: 700)),
            screens: NSScreen.screens,
            mainScreen: main,
            fontScale: 1.0
        )
        expect(
            offscreen.size == WindowGeometry.defaultSize,
            "离屏保存的窗口回退到默认尺寸与主屏位置"
        )

        // Portions of the interactive resize run during the scale/layout pass.
        let originalFrame = panel.frame
        let originalScale = Typography.scale
        defer {
            rootView.onSetFontScale?(Double(originalScale))
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.layoutSubtreeIfNeeded()
        }

        rootView.onSetFontScale?(1.0)
        let start = NSRect(x: visible.minX + 60, y: visible.maxY - 500, width: 400, height: 460)
        let wider = WindowGeometry.resizedFrame(
            from: start,
            delta: CGSize(width: 260, height: 0),
            screen: main,
            fontScale: 1.0
        )
        expect(
            abs(wider.width - 660) < 0.5 && abs(wider.height - 460) < 0.5
                && abs(wider.minX - start.minX) < 0.5 && abs(wider.maxY - start.maxY) < 0.5,
            "独立水平缩放只改变宽度，不锁定宽高比"
        )
        let taller = WindowGeometry.resizedFrame(
            from: start,
            delta: CGSize(width: 0, height: 180),
            screen: main,
            fontScale: 1.0
        )
        expect(
            abs(taller.width - 400) < 0.5 && abs(taller.height - 640) < 0.5
                && abs(taller.minX - start.minX) < 0.5 && abs(taller.maxY - start.maxY) < 0.5,
            "独立垂直缩放只改变高度"
        )
        // Live grip drags feed raw pointer movement (AppKit y grows upward):
        // dragging down must make the card taller, dragging up shorter.
        let draggedDown = WindowGeometry.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: -140),
            screen: main,
            fontScale: 1.0
        )
        expect(
            abs(draggedDown.width - 400) < 0.5 && abs(draggedDown.height - 600) < 0.5
                && abs(draggedDown.minX - start.minX) < 0.5 && abs(draggedDown.maxY - start.maxY) < 0.5,
            "向下拖动右下角可增大窗口高度"
        )
        let draggedUp = WindowGeometry.resizedFrame(
            from: start,
            pointerDelta: CGSize(width: 0, height: 60),
            screen: main,
            fontScale: 1.0
        )
        expect(
            abs(draggedUp.width - 400) < 0.5 && abs(draggedUp.height - 400) < 0.5
                && abs(draggedUp.maxY - start.maxY) < 0.5,
            "向上拖动右下角可减小窗口高度"
        )
        let minAtTwoX = WindowGeometry.minimumSize(fontScale: 2.0)
        let atMinLarge = NSRect(
            x: visible.minX + 80,
            y: visible.maxY - 40 - minAtTwoX.height,
            width: minAtTwoX.width,
            height: minAtTwoX.height
        )
        let grownFromMin = WindowGeometry.resizedFrame(
            from: atMinLarge,
            pointerDelta: CGSize(width: 0, height: -90),
            screen: main,
            fontScale: 2.0
        )
        expect(
            grownFromMin.height > minAtTwoX.height + 80 && abs(grownFromMin.maxY - atMinLarge.maxY) < 0.5,
            "大字体最小高度下向下拖动仍可继续增高"
        )
        let nearCorner = NSRect(
            x: visible.minX + 12,
            y: visible.minY + 12,
            width: 420,
            height: 420
        )
        let grown = WindowGeometry.resizedFrame(
            from: nearCorner,
            delta: CGSize(width: 5000, height: 5000),
            screen: main,
            fontScale: 1.0
        )
        expect(
            grown.maxX <= visible.maxX - WindowGeometry.edgeMargin + 0.5
                && grown.minY >= visible.minY + WindowGeometry.edgeMargin - 0.5,
            "拖拽放大不会超出当前屏幕可用区域"
        )
        if visible.width - WindowGeometry.edgeMargin * 2 - 12 > 560.5 {
            expect(grown.width > 560.5, "拖拽水平缩放可超过旧版 560 宽度上限")
        }

        // Auto-save frame + font scale, and simulate a restart from settings.
        let savedFrame = NSRect(
            x: visible.minX + 40,
            y: visible.maxY - 700,
            width: max(620, min(900, visible.width - 100)),
            height: max(600, min(760, visible.height - 80))
        ).integral
        panel.setFrame(savedFrame, display: true)
        rootView.onFrameSettled?()
        rootView.onSetFontScale?(1.25)
        rootView.onFrameSettled?()
        let persistedFrame = panel.frame
        let persisted = SettingsStore(directory: dataDirectory)
        expect(abs(persisted.settings.fontScale - 1.25) < 0.001, "字体缩放写入 settings.json")
        if let frame = persisted.settings.frame?.rect {
            expect(
                abs(frame.minX - persistedFrame.minX) < 1 && abs(frame.minY - persistedFrame.minY) < 1
                    && abs(frame.width - persistedFrame.width) < 1 && abs(frame.height - persistedFrame.height) < 1,
                "窗口位置和大小自动保存到 settings.json"
            )
        } else {
            expect(false, "settings.json 应包含窗口位置和大小")
        }
        let restartFrame = WindowGeometry.initialFrame(
            saved: persisted.settings.frame,
            screens: NSScreen.screens,
            mainScreen: main,
            fontScale: CGFloat(persisted.settings.fontScale)
        )
        expect(
            abs(restartFrame.width - persistedFrame.width) < 1
                && abs(restartFrame.height - persistedFrame.height) < 1
                && abs(restartFrame.minX - persistedFrame.minX) < 1
                && abs(restartFrame.minY - persistedFrame.minY) < 1,
            "重启后恢复保存的窗口大小和位置"
        )

        // Multi-display / resolution change: a huge saved frame is clamped to
        // the display it overlaps, and a frame on a disconnected display is
        // refitted onto the current main display.
        let huge = NSRect(
            x: visible.minX,
            y: visible.minY,
            width: visible.width + 800,
            height: visible.height + 800
        )
        let refitted = WindowGeometry.refittedFrame(
            huge,
            screens: NSScreen.screens,
            mainScreen: main,
            fontScale: 1.5
        )
        expect(
            refitted.maxX <= visible.maxX - WindowGeometry.edgeMargin + 0.5
                && refitted.maxY <= visible.maxY - WindowGeometry.edgeMargin + 0.5
                && refitted.width >= WindowGeometry.minimumSize(fontScale: 1.5).width - 0.5,
            "显示器分辨率变化后窗口重新适配当前可用区域"
        )
        let disconnected = WindowGeometry.refittedFrame(
            NSRect(x: -20000, y: -20000, width: 500, height: 480),
            screens: NSScreen.screens,
            mainScreen: main,
            fontScale: 1.0
        )
        let mainVisible = main.visibleFrame
        expect(
            disconnected.minX >= mainVisible.minX + WindowGeometry.edgeMargin - 0.5
                && disconnected.maxX <= mainVisible.maxX - WindowGeometry.edgeMargin + 0.5
                && disconnected.minY >= mainVisible.minY + WindowGeometry.edgeMargin - 0.5
                && disconnected.maxY <= mainVisible.maxY - WindowGeometry.edgeMargin + 0.5,
            "显示器断开后离屏窗口回收到当前主屏幕"
        )

        // Legacy settings.json without fontScale remains readable.
        let legacyDir = dataDirectory.appendingPathComponent("legacy-settings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try? Data("{\"pinned\":true}".utf8).write(to: legacyDir.appendingPathComponent("settings.json"))
        let legacy = SettingsStore(directory: legacyDir)
        expect(legacy.settings.pinned && legacy.settings.fontScale == 1.0, "兼容旧版 settings.json（缺省字体缩放 100%）")
        let malformedScaleDir = dataDirectory.appendingPathComponent("scale-settings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: malformedScaleDir, withIntermediateDirectories: true)
        try? Data("{\"fontScale\":9.9,\"pinned\":false}".utf8)
            .write(to: malformedScaleDir.appendingPathComponent("settings.json"))
        let clampedSettings = SettingsStore(directory: malformedScaleDir)
        expect(clampedSettings.settings.fontScale == FontScale.maximum, "越界字体缩放读取时限制在 200%")
        try? FileManager.default.removeItem(at: legacyDir)
        try? FileManager.default.removeItem(at: malformedScaleDir)
    }

    private func checkFontScaleAndAdaptiveLayouts() {
        guard let main = NSScreen.main ?? NSScreen.screens.first else {
            expect(false, "找不到主屏幕")
            return
        }
        let originalFrame = panel.frame
        let originalScale = Typography.scale
        defer {
            rootView.onSetFontScale?(Double(originalScale))
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.layoutSubtreeIfNeeded()
        }

        // Font scaling is independent from window scaling: changing the
        // window size keeps font point sizes, and changing font size keeps an
        // already-large window size.
        rootView.onSetFontScale?(1.0)
        let wide = NSRect(x: originalFrame.minX, y: originalFrame.minY, width: 1000, height: 800)
        panel.setFrame(wide, display: true)
        rootView.layoutSubtreeIfNeeded()
        let inputSizeBefore = Typography.input.pointSize
        panel.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 760, height: 700), display: true)
        rootView.layoutSubtreeIfNeeded()
        expect(
            abs(Typography.input.pointSize - inputSizeBefore) < 0.01,
            "窗口缩放不会改变字体大小"
        )
        panel.setFrame(wide, display: true)
        rootView.onSetFontScale?(2.0)
        rootView.layoutSubtreeIfNeeded()
        expect(
            abs(panel.frame.width - wide.width) < 1 && abs(panel.frame.height - wide.height) < 1,
            "字体放大不会按比例缩放窗口尺寸"
        )
        expect(
            abs(Typography.input.pointSize - inputSizeBefore * 2) < 0.05,
            "200% 字体实际放大到两倍字号"
        )
        rootView.onSetFontScale?(1.0)

        let scales: [CGFloat] = [0.75, 1.0, 1.25, 1.5, 2.0]
        let execution = WeeklyTaskExecution(
            plannedStartMinute: 9 * 60,
            plannedDurationMinutes: 30,
            actualStartedAt: Date(timeIntervalSince1970: 1_000),
            actualCompletedAt: Date(timeIntervalSince1970: 1_600),
            pausedSeconds: 60,
            effectiveSeconds: 540
        )
        let detailOccurrence = WeeklyTaskOccurrence(
            date: weeklyToday,
            title: "缩放执行记录自检",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 30,
            isDone: true,
            completedAt: Date(timeIntervalSince1970: 1_600),
            actualMinutes: 9,
            manualActualMinutes: nil,
            actualMinutesMigration: nil,
            executions: [execution],
            createdAt: Date(timeIntervalSince1970: 900)
        )
        let templates = weeklyStore.templates
        let occurrences = weeklyStore.occurrences(on: weeklyToday)
        let recurringOccurrence = occurrences.first(where: { $0.isRecurring }) ?? occurrences.first
        rootView.debugWeeklyTabButton.performClick(nil)

        for scale in scales {
            rootView.onSetFontScale?(Double(scale))
            let pct = Int((scale * 100).rounded())
            expect(abs(Typography.scale - scale) < 0.001, "可设置 \(pct)% 字体缩放")
            expect(
                abs(Typography.input.pointSize - 14.5 * scale) < 0.05
                    && abs(Typography.row.pointSize - 14.5 * scale) < 0.05
                    && abs(Typography.sheetTitle.pointSize - 16 * scale) < 0.05,
                "\(pct)% 时界面字体按统一比例放大"
            )
            let minSize = WindowGeometry.minimumSize(fontScale: scale)
            expect(
                panel.frame.width >= minSize.width - 0.5 && panel.frame.height >= minSize.height - 0.5,
                "\(pct)% 时窗口自动满足动态最小尺寸"
            )

            let maxSize = WindowGeometry.maximumSize(for: panel.screen ?? main)
            let widthCandidates: [CGFloat] = [
                minSize.width,
                min(maxSize.width, max(minSize.width + 180, 720)),
                min(maxSize.width, 1180)
            ]
            let heightCandidates: [CGFloat] = [
                minSize.height,
                min(maxSize.height, minSize.height + 200)
            ]
            var todoOK = true
            var weeklyOK = true
            var embeddedOK = true
            var embeddedIssue = ""
            var statsOK = true
            var statsIssue = ""
            for width in widthCandidates {
                for height in heightCandidates {
                    let clampedWidth = min(max(width, minSize.width), maxSize.width)
                    let clampedHeight = min(max(height, minSize.height), maxSize.height)
                    let frame = NSRect(
                        x: main.visibleFrame.minX + WindowGeometry.edgeMargin,
                        y: main.visibleFrame.maxY - WindowGeometry.edgeMargin - clampedHeight,
                        width: clampedWidth,
                        height: clampedHeight
                    )
                    panel.setFrame(frame, display: false)
                    rootView.layoutSubtreeIfNeeded()
                    if !rootTodoLayoutOK() { todoOK = false }
                    if !weeklyLayoutOK() { weeklyOK = false }
                    if let issue = weeklyEmbeddedPagesLayoutIssue() {
                        embeddedOK = false
                        if embeddedIssue.isEmpty { embeddedIssue = issue }
                    }
                    if let issue = rootStatsLayoutIssue() {
                        statsOK = false
                        if statsIssue.isEmpty { statsIssue = issue }
                    }
                }
            }
            expect(todoOK, "\(pct)% 字体下不同窗口宽高待办布局不重叠不溢出")
            expect(weeklyOK, "\(pct)% 字体下不同窗口宽高周计划布局不重叠不溢出")
            expect(
                embeddedOK,
                "\(pct)% 字体下不同窗口宽高周复盘/周期/分类子页面布局不重叠不溢出"
                    + (embeddedIssue.isEmpty ? "" : "（\(embeddedIssue)）")
            )
            expect(
                statsOK,
                "\(pct)% 字体下不同窗口宽高统计布局不重叠不溢出"
                    + (statsIssue.isEmpty ? "" : "（\(statsIssue)）")
            )
            rootView.debugWeeklyTabButton.performClick(nil)
            let weekly = rootView.weeklyView
            let weekExpandedOK: Bool = {
                weekly?.setWeekExpanded(true)
                rootView.layoutSubtreeIfNeeded()
                let ok = weeklyLayoutOK()
                weekly?.setWeekExpanded(false)
                rootView.layoutSubtreeIfNeeded()
                return ok
            }()
            expect(weekExpandedOK, "\(pct)% 字体下周视图展开布局正常")

            // Sheets and editors at this scale.
            var panels: [(String, NSPanel)] = [
                ("外观设置", AppearanceSettingsSheet.debugMakeSheet().debugPanel),
                ("添加单次任务", TaskEditorSheet.debugMakeAdd(store: weeklyStore, date: weeklyToday, recurring: false)),
                ("添加周期任务", TaskEditorSheet.debugMakeAdd(store: weeklyStore, date: weeklyToday, recurring: true)),
                ("新建周期模板", TemplateEditorSheet.debugMakeNew(store: weeklyStore, selectedDate: weeklyToday)),
                ("执行记录详情", TaskExecutionDetailSheet.debugMakePanel(
                    occurrence: detailOccurrence,
                    calendar: weeklyStore.calendar
                ) ?? PlanSheetWindow(contentSize: .zero))
            ]
            if let occurrence = recurringOccurrence {
                panels.append((
                    "编辑任务",
                    TaskEditorSheet.debugMakeEdit(store: weeklyStore, occurrence: occurrence)
                ))
            }
            if let template = templates.first {
                panels.append((
                    "编辑周期模板",
                    TemplateEditorSheet.debugMakeEdit(store: weeklyStore, template: template)
                ))
            }
            var sheetIssues: [String] = []
            for (name, sheetPanel) in panels {
                if let issue = sheetLayoutIssue(sheetPanel) {
                    sheetIssues.append("\(name): \(issue)")
                }
            }
            expect(
                sheetIssues.isEmpty,
                "\(pct)% 字体下所有设置/编辑/复盘/执行记录面板控件不溢出"
                    + (sheetIssues.isEmpty ? "" : "（\(sheetIssues.joined(separator: "; "))）")
            )
            if let editPanel = panels.first(where: { $0.0 == "编辑任务" })?.1 as? PlanSheetWindow,
               let popup = editPanel.contentView?.subviews.compactMap({ $0 as? SheetPopupButton }).first {
                expect(
                    abs((popup.font?.pointSize ?? 0) - 13 * scale) < 0.05,
                    "\(pct)% 字体下编辑弹窗控件字号同步"
                )
                let ink = popup.titleInkRect(for: popup.titleText)
                let topGap = popup.bounds.maxY - ink.maxY
                let bottomGap = ink.minY
                expect(
                    !popup.titleText.isEmpty && ink.height > 0 && abs(topGap - bottomGap) < 0.75,
                    "\(pct)% 字体下编辑弹窗分类选择文字上下边距一致"
                )
            }
            if let reviewPanel = panels.first(where: { $0.0 == "周复盘" })?.1,
               let scroll = reviewPanel.contentView as? NSScrollView,
               let document = scroll.documentView {
                expect(
                    scroll.frame.height <= (NSScreen.main?.visibleFrame.height ?? 900) + 1
                        && document.frame.height >= scroll.frame.height - 0.5
                        && abs(document.frame.width - reviewPanel.frame.width) < 1,
                    "\(pct)% 字体下周复盘内容可容纳并在需要时滚动"
                )
                let visible = scroll.documentVisibleRect
                expect(
                    !scroll.automaticallyAdjustsContentInsets
                        && visible.minY >= -0.5 && visible.minY <= 0.5
                        && visible.minX >= -0.5 && visible.minX <= 0.5,
                    "\(pct)% 字体下复盘滚动内容从顶部完整显示（不被标题栏安全区下移）"
                )
                if let save = document.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.titleText == "保存" }) {
                    let fits = document.frame.height <= scroll.frame.height + 0.5
                    expect(
                        save.frame.maxY <= document.bounds.height + 0.5
                            && (!fits || save.frame.maxY <= visible.maxY + 0.5)
                            && save.frame.maxX <= document.bounds.width + 0.5,
                        "\(pct)% 字体下周复盘保存按钮完整显示不裁切"
                    )
                } else {
                    expect(false, "\(pct)% 字体下找不到周复盘保存按钮")
                }
                if let historyPopup = document.subviews.compactMap({ $0 as? SheetPopupButton }).first {
                    let ink = historyPopup.titleInkRect(for: historyPopup.titleText)
                    let topGap = historyPopup.bounds.maxY - ink.maxY
                    let bottomGap = ink.minY
                    expect(
                        !historyPopup.titleText.isEmpty
                            && abs(topGap - bottomGap) < 0.75
                            && ink.maxX <= historyPopup.bounds.width - Typography.spacing(20) + 0.5
                            && historyPopup.frame.height >= ceil(Typography.lineHeight(Typography.editorPopup)),
                        "\(pct)% 字体下历史记录日期框文字垂直居中且完整显示"
                    )
                    expect(
                        historyPopup.numberOfItems > 0
                            && historyPopup.titleText == historyPopup.itemTitles[historyPopup.indexOfSelectedItem],
                        "\(pct)% 字体下历史记录日期框保留所选周"
                    )
                } else {
                    expect(false, "\(pct)% 字体下找不到历史记录日期框")
                }
            }
        }
        // Restore default 100% before menu tests.
        rootView.onSetFontScale?(FontScale.defaultValue)
        rootView.layoutSubtreeIfNeeded()
        panel.setFrame(originalFrame, display: true)
        rootView.onFrameSettled?()
    }

    private func checkAppearanceSettingsAndMenus() {
        let originalFrame = panel.frame
        let originalScale = Typography.scale
        defer {
            rootView.onSetFontScale?(Double(originalScale))
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.layoutSubtreeIfNeeded()
        }
        rootView.onSetFontScale?(1.0)

        var applied: [Double] = []
        var resetWindowCount = 0
        let sheet = AppearanceSettingsSheet.debugMakeSheet(
            currentScale: 1.0,
            onApplyScale: { applied.append($0) },
            onResetWindow: { resetWindowCount += 1 }
        )
        let slider = sheet.debugSlider
        expect(
            slider.minValue == 75 && slider.maxValue == 200 && slider.isContinuous,
            "外观设置提供 75%–200% 连续字体滑块"
        )
        expect(
            sheet.debugPercentLabel.stringValue.contains("100%"),
            "外观设置显示当前字体缩放百分比"
        )
        slider.doubleValue = 125
        _ = NSApp.sendAction(slider.action!, to: slider.target, from: slider)
        expect(
            applied.last == 1.25 && sheet.debugPercentLabel.stringValue.contains("125%"),
            "拖动滑块实时更新 125% 字体缩放"
        )
        slider.doubleValue = 133
        _ = NSApp.sendAction(slider.action!, to: slider.target, from: slider)
        expect(
            applied.last == 1.35 && abs(slider.doubleValue - 135) < 0.01
                && sheet.debugPercentLabel.stringValue.contains("135%"),
            "滑块数值按 5% 步进取整"
        )
        slider.doubleValue = 200
        _ = NSApp.sendAction(slider.action!, to: slider.target, from: slider)
        expect(applied.last == 2.0, "滑块可调到 200%")
        slider.doubleValue = 75
        _ = NSApp.sendAction(slider.action!, to: slider.target, from: slider)
        expect(applied.last == 0.75, "滑块可调到 75%")
        sheet.debugResetFontButton.performClick(nil)
        expect(applied.last == 1.0, "恢复默认设置按钮把字体恢复为 100%")
        sheet.debugResetWindowButton.performClick(nil)
        expect(resetWindowCount == 1, "外观设置提供恢复默认窗口大小按钮")

        // Appearance slider wired to the real app updates live and persists.
        let wired = AppearanceSettingsSheet.debugMakeSheet(
            currentScale: Typography.scale,
            onApplyScale: { [weak self] value in self?.rootView.onSetFontScale?(value) },
            onResetWindow: {}
        )
        wired.debugSlider.doubleValue = 150
        _ = NSApp.sendAction(
            wired.debugSlider.action!,
            to: wired.debugSlider.target,
            from: wired.debugSlider
        )
        expect(
            abs(Typography.scale - 1.5) < 0.001
                && SettingsStore(directory: dataDirectory).settings.fontScale == 1.5,
            "通过外观设置调整字体即时生效并写入设置文件"
        )
        rootView.onSetFontScale?(1.0)

        // Main menu entries and shortcuts.
        let mainMenu = NSApp.mainMenu
        let appMenu = mainMenu?.items.first?.submenu
        let appearanceMenu = mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "外观" })
        expect(
            appMenu?.items.contains(where: { $0.title == "外观设置…" && $0.keyEquivalent == "," }) == true,
            "应用主菜单包含「外观设置…」入口"
        )
        expect(appearanceMenu != nil, "主菜单包含「外观」菜单")
        let zoomIn = appearanceMenu?.items.first(where: { $0.title == "放大字体" })
        let zoomOut = appearanceMenu?.items.first(where: { $0.title == "缩小字体" })
        let resetFont = appearanceMenu?.items.first(where: { $0.title == "恢复默认字体大小" })
        let resetWindow = appearanceMenu?.items.first(where: { $0.title == "恢复默认窗口大小" })
        expect(
            zoomIn?.keyEquivalent == "+" && zoomOut?.keyEquivalent == "-"
                && resetFont?.keyEquivalent == "0",
            "主菜单提供 ⌘+ / ⌘- / ⌘0 字体快捷键"
        )
        expect(resetWindow != nil, "主菜单提供恢复默认窗口大小入口")
        let statusMenu = appDelegate?.debugMakeStatusMenu()
        expect(
            statusMenu?.items.contains(where: { $0.title == "外观设置…" }) == true
                && statusMenu?.items.contains(where: { $0.title == "恢复默认窗口大小" }) == true,
            "菜单栏右键菜单包含外观设置与恢复默认窗口大小"
        )

        rootView.onSetFontScale?(1.0)
        let plusEvent = keyEvent("=", flags: [.command])
        let increaseHandled = plusEvent.map { rootView.performKeyEquivalent(with: $0) } ?? false
        let afterPlus = Typography.scale
        let minusEvent = keyEvent("-", flags: [.command])
        let decreaseHandled = minusEvent.map { rootView.performKeyEquivalent(with: $0) } ?? false
        let afterMinus = Typography.scale
        rootView.onSetFontScale?(1.5)
        let zeroEvent = keyEvent("0", flags: [.command])
        let resetHandled = zeroEvent.map { rootView.performKeyEquivalent(with: $0) } ?? false
        expect(
            increaseHandled && abs(afterPlus - 1.05) < 0.001,
            "⌘+ 放大字体 5% 并即时生效"
        )
        expect(
            decreaseHandled && abs(afterMinus - 1.0) < 0.001,
            "⌘- 缩小字体 5% 并即时生效"
        )
        expect(resetHandled && abs(Typography.scale - 1.0) < 0.001, "⌘0 恢复默认 100% 字体")
        let shiftPlusEvent = keyEvent("+", flags: [.command, .shift])
        let shiftHandled = shiftPlusEvent.map { rootView.performKeyEquivalent(with: $0) } ?? false
        expect(shiftHandled && abs(Typography.scale - 1.05) < 0.001, "⌘⇧+ 也可放大字体")
        rootView.onSetFontScale?(1.0)

        // Menu command resets the window to default size for the current scale.
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let custom = NSRect(
            x: visible.minX + 20,
            y: visible.minY + 20,
            width: min(visible.width - 40, 880),
            height: min(visible.height - 40, 700)
        )
        panel.setFrame(custom, display: true)
        rootView.layoutSubtreeIfNeeded()
        if let action = resetWindow?.action {
            _ = NSApp.sendAction(action, to: resetWindow?.target, from: resetWindow)
        }
        rootView.layoutSubtreeIfNeeded()
        let expectedDefault = WindowGeometry.defaultFrame(
            on: panel.screen ?? NSScreen.main ?? NSScreen.screens[0],
            fontScale: Typography.scale
        )
        expect(
            abs(panel.frame.width - expectedDefault.width) < 1
                && abs(panel.frame.height - expectedDefault.height) < 1,
            "恢复默认窗口大小功能重置窗口尺寸"
        )
        rootView.debugTodoTabButton.performClick(nil)
    }

    private func checkTimerSurvivesWindowAndFontAdjustments() {
        rootView.debugWeeklyTabButton.performClick(nil)
        guard let weekly = rootView.weeklyView else {
            expect(false, "计时缩放自检找不到周计划视图")
            return
        }
        weekly.debugGoToCurrentWeek()
        weekly.reload()
        rootView.layoutSubtreeIfNeeded()
        guard let task = weeklyStore.addOneOff(
            date: weeklyToday,
            title: "缩放计时自检",
            categoryId: TaskCategory.readingID,
            startMinute: 14 * 60,
            durationMinutes: 5
        ) else {
            expect(false, "无法创建缩放计时自检任务")
            return
        }
        let originalFrame = panel.frame
        let originalScale = Typography.scale
        defer {
            rootView.onSetFontScale?(Double(originalScale))
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.debugTodoTabButton.performClick(nil)
        }
        let baseDate = Date()
        expect(weeklyStore.startTimer(id: task.id, at: baseDate, monotonicNow: 1000), "缩放计时自检测试可启动计时")
        rootView.reloadAll()
        rootView.debugWeeklyTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        let startedAt = weeklyStore.occurrence(id: task.id)?.timer?.startedAt
        let before = weeklyStore.activeTimerStatus(
            at: baseDate.addingTimeInterval(12),
            monotonicNow: 1012
        )
        expect(
            !rootView.debugTimerBar.isHidden && rootView.debugTimerTickerActive,
            "缩放计时自检开始时底栏与刷新器运行"
        )

        let scales: [CGFloat] = [1.25, 1.5, 2.0, 0.75, 1.0]
        var keptTimer = true
        var barLayoutOK = true
        var statsBarIssue = ""
        for scale in scales {
            rootView.onSetFontScale?(Double(scale))
            let minSize = WindowGeometry.minimumSize(fontScale: scale)
            let maxSize = WindowGeometry.maximumSize(for: panel.screen ?? NSScreen.main)
            let targetWidth = min(max(minSize.width + 80, 560), maxSize.width)
            let targetHeight = min(max(minSize.height + 60, 520), maxSize.height)
            panel.setFrame(
                NSRect(
                    x: originalFrame.minX,
                    y: originalFrame.maxY - targetHeight,
                    width: targetWidth,
                    height: targetHeight
                ),
                display: true
            )
            rootView.layoutSubtreeIfNeeded()
            rootView.debugWeeklyTabButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()

            let occurrence = weeklyStore.occurrence(id: task.id)
            let after = weeklyStore.activeTimerStatus(
                at: baseDate.addingTimeInterval(12),
                monotonicNow: 1012
            )
            if occurrence?.timer?.state != .running
                || occurrence?.timer?.startedAt != startedAt
                || after?.status.effectiveSeconds != before?.status.effectiveSeconds
                || after?.status.remainingSeconds != before?.status.remainingSeconds
                || occurrence?.executions.isEmpty == false {
                keptTimer = false
            }
            if rootView.debugTimerBar.isHidden
                || !rootView.debugTimerTickerActive
                || rootView.debugTimerBar.titleText != "缩放计时自检" {
                keptTimer = false
            }
            let bar = rootView.debugTimerBar
            let barRect = bar.convert(bar.bounds, to: rootView)
            if barRect.minX < -0.5 || barRect.maxX > rootView.bounds.width + 0.5
                || barRect.maxY > rootView.bounds.height + 0.5 {
                barLayoutOK = false
            }
            let barButtons = [
                bar.debugToggleButton, bar.debugCompleteButton, bar.debugCancelButton, bar.debugRetryButton
            ].filter { !$0.isHidden }
            for button in barButtons {
                let rect = button.frame
                if rect.minX < -0.5 || rect.maxX > bar.bounds.width + 0.5
                    || rect.minY < -0.5 || rect.maxY > bar.bounds.height + 0.5 {
                    barLayoutOK = false
                }
            }
            for i in barButtons.indices {
                for j in barButtons.indices where j > i {
                    if barButtons[i].frame.intersects(barButtons[j].frame.insetBy(dx: 0.5, dy: 0.5)) {
                        barLayoutOK = false
                    }
                }
            }
            if !weeklyLayoutOK() { barLayoutOK = false }

            // Switching to the stats tab while timing must keep the running
            // timer, ticker and global timer bar untouched, and the running
            // timer must not be counted before a record exists.
            rootView.debugStatsTabButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
            if let statsView = rootView.statsView {
                let stillRunning = weeklyStore.occurrence(id: task.id)?.timer?.state == .running
                let statsNow = weeklyStore.activeTimerStatus(
                    at: baseDate.addingTimeInterval(12),
                    monotonicNow: 1012
                )
                let statsTasks = statsView.debugCurrentStats.categories.flatMap(\.tasks)
                if !stillRunning
                    || statsNow?.status.effectiveSeconds != before?.status.effectiveSeconds
                    || statsTasks.contains(where: { $0.id == task.id }) {
                    keptTimer = false
                }
                if rootView.debugTimerBar.isHidden
                    || !rootView.debugTimerTickerActive
                    || rootView.debugTimerBar.titleText != "缩放计时自检" {
                    barLayoutOK = false
                }
                if let issue = statsLayoutIssue(for: statsView) {
                    barLayoutOK = false
                    if statsBarIssue.isEmpty { statsBarIssue = issue }
                }
            } else {
                keptTimer = false
                barLayoutOK = false
                statsBarIssue = "统计页切换计时任务失败"
            }

            // Switching to the embedded weekly subpages while timing must
            // leave the running timer, ticker and global timer bar intact and
            // lay each subpage out inside the shared main-window scroll area.
            rootView.debugWeeklyTabButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
            let subpages: [(String, PillButton, WeeklyPlanView.Subpage, NSView?)] = [
                ("周复盘", weekly.debugReviewButton, .review, weekly.debugReviewPage),
                ("周期", weekly.debugTemplatesButton, .templates, weekly.debugTemplatesPage),
                ("分类", weekly.debugCategoriesButton, .categories, weekly.debugCategoriesPage)
            ]
            for (subpageName, button, page, _) in subpages {
                button.performClick(nil)
                rootView.layoutSubtreeIfNeeded()
                let subOccurrence = weeklyStore.occurrence(id: task.id)
                let subNow = weeklyStore.activeTimerStatus(
                    at: baseDate.addingTimeInterval(12),
                    monotonicNow: 1012
                )
                if subOccurrence?.timer?.state != .running
                    || subOccurrence?.timer?.startedAt != startedAt
                    || subNow?.status.effectiveSeconds != before?.status.effectiveSeconds
                    || subNow?.status.remainingSeconds != before?.status.remainingSeconds
                    || subOccurrence?.executions.isEmpty == false
                    || weekly.debugActivePage != page
                    || !button.isActivePage {
                    keptTimer = false
                }
                let currentBar = rootView.debugTimerBar
                if currentBar.isHidden
                    || !rootView.debugTimerTickerActive
                    || currentBar.titleText != "缩放计时自检"
                    || !currentBar.debugToggleButton.isEnabled
                    || !currentBar.debugCompleteButton.isEnabled
                    || !currentBar.debugCancelButton.isEnabled {
                    barLayoutOK = false
                    if statsBarIssue.isEmpty { statsBarIssue = "计时中切入\(subpageName)页时底栏不可用" }
                }
                if let issue = weeklySubpageLayoutIssue(for: weekly) {
                    barLayoutOK = false
                    if statsBarIssue.isEmpty { statsBarIssue = "\(subpageName)：\(issue)" }
                }
            }
            weekly.debugWeekViewButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
            let backOccurrence = weeklyStore.occurrence(id: task.id)
            if weekly.debugActivePage != .plan
                || weekly.debugScrollView.documentView !== weekly.documentView
                || backOccurrence?.timer?.state != .running
                || backOccurrence?.timer?.startedAt != startedAt {
                keptTimer = false
            }
        }
        expect(keptTimer, "计时期间调整窗口与字体、切换统计页及周计划子页面不会停止、重置计时或产生重复记录")
        expect(
            barLayoutOK,
            "计时期间调整窗口与字体、切换统计页及周计划子页面后底栏按钮仍可见、可操作、不重叠、不溢出"
                + (statsBarIssue.isEmpty ? "" : "（\(statsBarIssue)）")
        )

        expect(
            weeklyStore.completeTimedTask(
                id: task.id,
                at: baseDate.addingTimeInterval(20),
                monotonicNow: 1020
            ),
            "窗口和字体调整后仍可手动完成计时"
        )
        let finished = weeklyStore.occurrence(id: task.id)
        expect(
            finished?.timer == nil
                && finished?.executions.count == 1
                && finished?.executions.first?.effectiveSeconds == 20,
            "调整后完成只生成一条完整执行记录，有效秒数不丢失"
        )
        rootView.reloadAll()
        rootView.layoutSubtreeIfNeeded()
        rootView.debugStatsTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        let refreshedStats = rootView.statsView?.debugCurrentStats
        let refreshedTask = refreshedStats?.categories.flatMap(\.tasks).first(where: { $0.id == task.id })
        expect(
            refreshedTask?.totalSeconds == 20
                && refreshedTask?.executionCount == 1
                && refreshedStats?.categories.flatMap(\.tasks).filter { $0.id == task.id }.count == 1,
            "运行中的计时不提前计入统计，手动完成生成执行记录后统计自动刷新且只计一次"
        )
        _ = weeklyStore.deleteOccurrence(id: task.id)
        rootView.reloadAll()
        rootView.debugTodoTabButton.performClick(nil)
    }

    private func rootStatsLayoutIssue() -> String? {
        rootView.debugStatsTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        guard let stats = rootView.statsView else { return "找不到统计视图" }
        return statsLayoutIssue(for: stats)
    }

    /// Verifies the stats page's visible geometry at the current size: header
    /// flow wrap, responsive donut/legend placement, chart sectors/center
    /// text, legend rows, detail card and empty state all stay in bounds
    /// without overlapping each other or overflowing the scroll document.
    private func statsLayoutIssue(for stats: TimeStatsView) -> String? {
        stats.needsLayout = true
        stats.layoutSubtreeIfNeeded()
        let bounds = stats.bounds
        guard bounds.width > 50, bounds.height > 60 else {
            return "统计视图尺寸过小 \(bounds.size)"
        }
        let scroll = stats.debugScrollView
        let doc = stats.debugDocumentView
        let scrollFrame = scroll.frame
        if scrollFrame.minX < -0.5 || scrollFrame.minY < -0.5
            || abs(scrollFrame.width - bounds.width) > 1
            || abs(scrollFrame.height - bounds.height) > 1 {
            return "统计滚动区未铺满视图 \(scrollFrame) / \(bounds.size)"
        }
        let docWidth = doc.bounds.width
        let docHeight = doc.frame.height
        let visibleHeight = scroll.contentSize.height
        if doc.frame.minX < -0.5 || doc.frame.maxX > scrollFrame.width + 1 {
            return "统计文档水平溢出 \(doc.frame) / \(scrollFrame)"
        }
        if docHeight < visibleHeight - 0.5 || docHeight < 1 {
            return "统计文档高度不足 \(docHeight) < \(visibleHeight)"
        }
        let sideInset = Typography.spacing(14)
        let contentWidth = docWidth - sideInset * 2
        if contentWidth < 40 { return "统计内容宽度过小 \(contentWidth)" }

        // Header: period selector + history buttons, allowed to wrap.
        let headerViews: [NSView] = [
            stats.periodSelector, stats.prevButton, stats.todayButton, stats.nextButton
        ]
        for view in headerViews where !view.isHidden {
            let frame = view.frame
            let intrinsic = view.intrinsicContentSize
            if frame.minX < sideInset - 0.5 || frame.maxX > docWidth - sideInset + 0.5
                || frame.minY < -0.5 || frame.maxY > docHeight + 0.5 {
                return "统计头部控件溢出 \(type(of: view)) \(frame)"
            }
            if frame.height + 0.5 < intrinsic.height {
                return "统计头部控件高度不足 \(type(of: view)) \(frame.height) < \(intrinsic.height)"
            }
            if intrinsic.width <= contentWidth + 0.5 && frame.width + 0.5 < intrinsic.width {
                return "统计头部控件宽度不足 \(type(of: view)) \(frame.width) < \(intrinsic.width)"
            }
        }
        for i in headerViews.indices {
            for j in headerViews.indices where j > i {
                let a = headerViews[i].frame
                let b = headerViews[j].frame
                if a.intersects(b.insetBy(dx: 0.5, dy: 0.5)) {
                    return "统计头部控件重叠 \(type(of: headerViews[i])) / \(type(of: headerViews[j]))"
                }
            }
        }
        if stats.periodSelector.frame.height + 0.5 < StatsPeriodSelector.preferredHeight() {
            return "统计周期选择器高度不足"
        }

        let rangeFrame = stats.rangeLabel.frame
        if rangeFrame.minX < sideInset - 0.5
            || rangeFrame.maxX > docWidth - sideInset + 0.5
            || rangeFrame.minY < -0.5 || rangeFrame.maxY > docHeight + 0.5 {
            return "统计日期标题溢出 \(rangeFrame)"
        }
        let expectedRangeHeight = stats.rangeLabel.height(for: rangeFrame.width)
        if rangeFrame.height + 1.0 < expectedRangeHeight
            || stats.rangeLabel.titleText.isEmpty {
            return "统计日期标题高度不足 \(rangeFrame.height) < \(expectedRangeHeight)"
        }
        for view in headerViews where !view.isHidden {
            if view.frame.maxY > rangeFrame.minY + 0.5 {
                return "统计日期标题与头部控件重叠"
            }
        }

        let current = stats.debugCurrentStats
        if current.isEmpty {
            if stats.emptyView.isHidden || !stats.chartView.isHidden
                || !stats.legendView.isHidden || !stats.detailView.isHidden {
                return "统计空状态显隐不正确"
            }
            if !stats.chartView.debugSectors.isEmpty {
                return "统计空状态不应生成扇区"
            }
            let frame = stats.emptyView.frame
            if frame.minX < sideInset - 0.5 || frame.maxX > docWidth - sideInset + 0.5
                || frame.minY < rangeFrame.maxY - 0.5 || frame.maxY > docHeight + 0.5 {
                return "统计空状态溢出 \(frame)"
            }
            let ring = stats.emptyView.ringRect
            let title = stats.emptyView.titleRect
            let body = stats.emptyView.bodyRect
            if ring.width < 20 || ring.height < 20
                || ring.minX < -0.5 || ring.maxX > frame.width + 0.5
                || ring.maxY > frame.height + 0.5
                || title.minX < -0.5 || title.maxX > frame.width + 0.5
                || title.maxY > frame.height + 0.5
                || body.minX < -0.5 || body.maxX > frame.width + 0.5
                || body.maxY > frame.height + 0.5
                || title.minY < ring.maxY - 0.5 || body.minY < title.maxY - 0.5 {
                return "统计空状态内容溢出或重叠"
            }
            if stats.debugContentBottom > docHeight + 1 {
                return "统计空状态内容超出文档"
            }
            return nil
        }

        if !stats.emptyView.isHidden || stats.chartView.isHidden || stats.legendView.isHidden {
            return "统计有数据时显隐不正确"
        }
        let chartFrame = stats.chartView.frame
        let legendFrame = stats.legendView.frame
        if abs(chartFrame.width - chartFrame.height) > 0.5 || chartFrame.width < 30 {
            return "环形图尺寸异常 \(chartFrame)"
        }
        if chartFrame.minX < sideInset - 0.5 || chartFrame.maxX > docWidth - sideInset + 0.5
            || chartFrame.minY < rangeFrame.maxY - 0.5 || chartFrame.maxY > docHeight + 0.5 {
            return "环形图溢出 \(chartFrame)"
        }
        if legendFrame.minX < sideInset - 0.5 || legendFrame.maxX > docWidth - sideInset + 0.5
            || legendFrame.minY < rangeFrame.maxY - 0.5 || legendFrame.maxY > docHeight + 0.5 {
            return "图例溢出 \(legendFrame)"
        }

        // Sectors: one per category using raw fractions and category colors.
        let categories = current.categories
        let sectors = stats.chartView.debugSectors
        if sectors.count != categories.count {
            return "扇区数量 \(sectors.count) != 分类数量 \(categories.count)"
        }
        if abs(stats.chartView.totalSeconds - current.totalSeconds) > 0.01
            || stats.chartView.totalText.isEmpty {
            return "环形图总时长与统计数据不一致"
        }
        let categorySum = categories.reduce(0) { $0 + $1.totalSeconds }
        if abs(categorySum - current.totalSeconds) > 0.01 {
            return "分类时长之和与总时长不一致"
        }
        let fractionSum = categories.reduce(0.0) { $0 + $1.fraction }
        if abs(fractionSum - 1) > 0.000_01 {
            return "分类占比之和不为 1"
        }
        if statisticsOrderBroken(categories) {
            return "分类未按实际时长从高到低排列"
        }
        let twoPi = CGFloat.pi * 2
        if abs((sectors.first?.startAngle ?? 0) - CGFloat.pi / 2) > 0.001 {
            return "环形图未从顶部开始"
        }
        for (index, category) in categories.enumerated() {
            let sector = sectors[index]
            if sector.categoryId != category.categoryId || sector.colorHex != category.colorHex {
                return "扇区分类或颜色不匹配"
            }
            if abs(sector.fraction - category.fraction) > 0.000_001 {
                return "扇区占比使用值不匹配"
            }
            let sweep = abs(sector.startAngle - sector.endAngle)
            let normalized = fractionSum > 0 ? category.fraction / fractionSum : 0
            if abs(sweep - CGFloat(normalized) * twoPi) > 0.002 {
                return "扇区角度与占比不一致"
            }
        }
        if abs((sectors.last?.endAngle ?? 0) - (CGFloat.pi / 2 - twoPi)) > 0.002 {
            return "环形图未闭合"
        }

        // Center total text stays inside the ring hole at all font scales.
        let layout = stats.chartView.centerTextLayout()
        let center = stats.chartView.debugChartCenter
        let inner = stats.chartView.debugInnerRadius
        let outer = stats.chartView.debugOuterRadius
        if inner <= 0 || outer <= inner {
            return "环形图内外半径异常"
        }
        for rect in [layout.total, layout.caption] {
            if rect.minX < center.x - inner - 1 || rect.maxX > center.x + inner + 1
                || rect.minY < center.y - inner - 1 || rect.maxY > center.y + inner + 1
                || rect.minX < -0.5 || rect.maxX > chartFrame.width + 0.5
                || rect.minY < -0.5 || rect.maxY > chartFrame.height + 0.5 {
                return "环形图中心文字超出内圈 \(rect)"
            }
        }

        // Legend rows: count, bounds and wrapping.
        if stats.legendView.debugRowCount != categories.count {
            return "图例行数不匹配"
        }
        if stats.legendView.contentHeight > legendFrame.height + 1 {
            return "图例内容超出图例高度"
        }
        for (index, row) in stats.legendView.rowRects.enumerated() {
            if row.minX < -0.5 || row.maxX > legendFrame.width + 0.5
                || row.minY < -0.5 || row.maxY > legendFrame.height + 0.5
                || row.height + 0.5 < ceil(Typography.lineHeight(Typography.statsLegendName)) {
                return "图例行 \(index) 溢出或过矮 \(row)"
            }
            if stats.legendView.nameRects.indices.contains(index) {
                let name = stats.legendView.nameRects[index]
                if name.minX < -0.5 || name.maxX > legendFrame.width + 0.5
                    || name.minY < row.minY - 0.5 || name.maxY > row.maxY + 0.5 {
                    return "图例分类名称溢出 \(index)"
                }
            }
            if stats.legendView.metaRects.indices.contains(index) {
                let meta = stats.legendView.metaRects[index]
                if meta.minX < -0.5 || meta.maxX > legendFrame.width + 0.5
                    || meta.minY < row.minY - 0.5 || meta.maxY > row.maxY + 0.5 {
                    return "图例时长占比溢出 \(index)"
                }
            }
            if stats.legendView.metaTexts.indices.contains(index),
               stats.legendView.metaTexts[index].isEmpty {
                return "图例时长占比为空"
            }
        }
        for i in stats.legendView.rowRects.indices {
            for j in stats.legendView.rowRects.indices where j > i {
                if stats.legendView.rowRects[i].intersects(
                    stats.legendView.rowRects[j].insetBy(dx: 0.5, dy: 0.5)
                ) {
                    return "图例行重叠"
                }
            }
        }

        // Narrow window: legend below. Wide window: legend to the right.
        let expectedWide = contentWidth >= Typography.spacing(520)
            && contentWidth - chartFrame.width - Typography.spacing(16) >= Typography.spacing(120)
        if expectedWide {
            if legendFrame.minX < chartFrame.maxX - 0.5 {
                return "宽窗口图例未位于环形图右侧"
            }
            if legendFrame.maxY <= chartFrame.minY + 0.5
                || legendFrame.minY >= chartFrame.maxY - 0.5 {
                return "宽窗口图例与环形图没有并排"
            }
        } else {
            if legendFrame.minY < chartFrame.maxY - 0.5 {
                return "窄窗口图例未位于环形图下方"
            }
            if abs(legendFrame.width - contentWidth) > 1
                || abs(chartFrame.midX - docWidth / 2) > 1.5 {
                return "窄窗口环形图未居中或图例宽度异常"
            }
        }

        // Detail card for the selected category.
        if let selectedId = stats.debugSelectedCategoryId {
            guard let category = current.category(selectedId) else {
                return "选中的分类不在统计中"
            }
            if stats.detailView.isHidden {
                return "选中分类后明细未显示"
            }
            let detailFrame = stats.detailView.frame
            if detailFrame.minX < sideInset - 0.5 || detailFrame.maxX > docWidth - sideInset + 0.5
                || detailFrame.minY < max(chartFrame.maxY, legendFrame.maxY) - 0.5
                || detailFrame.maxY > docHeight + 0.5 {
                return "分类明细卡片溢出或重叠 \(detailFrame)"
            }
            if stats.detailView.category?.categoryId != selectedId
                || stats.detailView.debugRowCount != category.tasks.count
                || stats.detailView.debugRowTitles.count != category.tasks.count
                || stats.detailView.debugRowSources.count != category.tasks.count
                || stats.detailView.debugRowDurations.count != category.tasks.count {
                return "分类明细内容与任务数量不匹配"
            }
            if stats.detailView.debugRowTitles.contains(where: { $0.isEmpty })
                || stats.detailView.debugRowSources.contains(where: { $0.isEmpty })
                || stats.detailView.debugRowDurations.contains(where: { $0.isEmpty }) {
                return "分类明细行存在空字段"
            }
        } else if !stats.detailView.isHidden {
            return "未选中分类时明细应隐藏"
        }
        if stats.debugContentBottom > docHeight + 1 {
            return "统计内容超出文档高度"
        }
        return nil
    }

    private func statisticsOrderBroken(_ categories: [CategoryTimeStat]) -> Bool {
        for i in 1..<max(1, categories.count) where categories[i].totalSeconds > categories[i - 1].totalSeconds + 0.000_1 {
            return true
        }
        return false
    }

    private func statsApproximatelyEqual(_ a: TimeStats, _ b: TimeStats) -> Bool {
        guard a.granularity == b.granularity,
              a.anchorDate == b.anchorDate,
              a.range == b.range,
              abs(a.totalSeconds - b.totalSeconds) < 0.001,
              a.recordedTaskCount == b.recordedTaskCount,
              a.categories.count == b.categories.count else { return false }
        for (x, y) in zip(a.categories, b.categories) {
            if x.categoryId != y.categoryId
                || abs(x.totalSeconds - y.totalSeconds) > 0.001
                || abs(x.fraction - y.fraction) > 0.000_001
                || x.tasks.map(\.id) != y.tasks.map(\.id) {
                return false
            }
        }
        return true
    }

    private func checkTimeStatsTab() {
        let originalScale = Typography.scale
        let originalFrame = panel.frame
        defer {
            rootView.onSetFontScale?(Double(originalScale))
            panel.setFrame(originalFrame, display: true)
            rootView.onFrameSettled?()
            rootView.debugTodoTabButton.performClick(nil)
            rootView.layoutSubtreeIfNeeded()
        }

        // MARK: Root integration (tab entry, navigation, tab switching)

        rootView.layoutSubtreeIfNeeded()
        rootView.debugStatsTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        guard let statsView = rootView.statsView else {
            expect(false, "统计标签应创建统计页面")
            return
        }
        expect(
            rootView.debugActiveTab == .stats
                && rootView.debugStatsTabButton.isSelected
                && !rootView.debugTodoTabButton.isSelected
                && !rootView.debugWeeklyTabButton.isSelected
                && rootView.debugInputHidden
                && rootView.debugTodoListHidden
                && (rootView.weeklyView?.isHidden ?? true)
                && !statsView.isHidden,
            "顶部「统计」标签可切换并保留其余页面隐藏与整体风格"
        )
        if let issue = statsLayoutIssue(for: statsView) {
            expect(false, "统计页默认布局异常：\(issue)")
        } else {
            expect(true, "统计页默认布局不重叠不溢出")
        }
        let rootToday = weeklyStore.today
        let rootCalendar = weeklyStore.calendar
        let initialExpected = weeklyStore.timeStats(for: rootToday, granularity: .day)
        let initialTitle = "\(rootToday.year)年\(rootToday.month)月\(rootToday.day)日 · "
            + rootToday.weekday(calendar: rootCalendar).chineseName
        expect(
            statsView.debugGranularity == .day
                && statsView.debugSelectedDate == rootToday
                && statsView.debugIsFollowingToday
                && statsApproximatelyEqual(statsView.debugCurrentStats, initialExpected)
                && statsView.rangeLabel.titleText == initialTitle
                && statsView.periodSelector.selected == .day,
            "统计默认展示今天的按日数据与日期标题"
        )

        statsView.periodSelector.debugClick(.week)
        rootView.layoutSubtreeIfNeeded()
        let weekStart = LocalDate.weekStart(for: rootToday, calendar: rootCalendar)
        let weekExpected = weeklyStore.timeStats(for: rootToday, granularity: .week)
        expect(
            statsView.debugGranularity == .week
                && statsApproximatelyEqual(statsView.debugCurrentStats, weekExpected)
                && statsView.rangeLabel.titleText == WeekFormat.longRange(weekStart: weekStart),
            "统计可切换到本周数据并显示周范围"
        )
        statsView.periodSelector.debugClick(.month)
        rootView.layoutSubtreeIfNeeded()
        let monthExpected = weeklyStore.timeStats(for: rootToday, granularity: .month)
        expect(
            statsView.debugGranularity == .month
                && statsApproximatelyEqual(statsView.debugCurrentStats, monthExpected)
                && statsView.rangeLabel.titleText == "\(rootToday.year)年\(rootToday.month)月",
            "统计可切换到本月数据并显示月份"
        )
        statsView.periodSelector.debugClick(.day)
        rootView.layoutSubtreeIfNeeded()
        expect(
            statsView.debugGranularity == .day
                && statsApproximatelyEqual(statsView.debugCurrentStats, initialExpected),
            "统计可切回按日数据"
        )

        statsView.debugStep(-1)
        rootView.layoutSubtreeIfNeeded()
        let yesterday = rootToday.adding(days: -1, calendar: rootCalendar)
        let yesterdayExpected = weeklyStore.timeStats(for: yesterday, granularity: .day)
        expect(
            statsView.debugSelectedDate == yesterday
                && !statsView.debugIsFollowingToday
                && statsApproximatelyEqual(statsView.debugCurrentStats, yesterdayExpected)
                && statsView.rangeLabel.titleText.hasPrefix("\(yesterday.year)年\(yesterday.month)月\(yesterday.day)日"),
            "统计「上一期」可查询历史日期数据"
        )
        if let issue = statsLayoutIssue(for: statsView) {
            expect(false, "统计历史日期布局异常：\(issue)")
        } else {
            expect(true, "统计历史日期页面不重叠不溢出")
        }
        // A day/wake change must keep a browsed historical date.
        statsView.debugHandleDayOrWakeChange(today: rootToday.adding(days: 2, calendar: rootCalendar))
        rootView.layoutSubtreeIfNeeded()
        expect(
            statsView.debugSelectedDate == yesterday,
            "浏览历史日期时跨天/唤醒不会跳走所选日期"
        )
        // Switching tabs preserves the browsed period and the same stats view.
        rootView.debugWeeklyTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        rootView.debugTodoTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        rootView.debugStatsTabButton.performClick(nil)
        rootView.layoutSubtreeIfNeeded()
        expect(
            rootView.statsView === statsView && rootView.statsView?.debugSelectedDate == yesterday,
            "切换标签后返回统计仍保留所选历史日期"
        )
        statsView.debugGoToToday()
        rootView.layoutSubtreeIfNeeded()
        expect(
            statsView.debugSelectedDate == rootToday
                && statsView.debugIsFollowingToday
                && statsApproximatelyEqual(statsView.debugCurrentStats, initialExpected),
            "统计「今天」可回到当天数据"
        )
        statsView.debugStep(1)
        rootView.layoutSubtreeIfNeeded()
        let tomorrow = rootToday.adding(days: 1, calendar: rootCalendar)
        expect(
            statsView.debugSelectedDate == tomorrow && !statsView.debugIsFollowingToday,
            "统计「下一期」可切换日期"
        )
        statsView.debugGoToToday()
        statsView.debugHandleDayOrWakeChange(today: tomorrow)
        rootView.layoutSubtreeIfNeeded()
        expect(
            statsView.debugSelectedDate == tomorrow && statsView.debugIsFollowingToday,
            "停留在今天时跨天/唤醒会跟随到新的今天"
        )
        statsView.debugGoToToday()
        rootView.layoutSubtreeIfNeeded()

        // MARK: Isolated data-driven interactions

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoStatsSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        let fixedNow = calendar.date(from: DateComponents(
            year: 2026, month: 1, day: 15, hour: 12, minute: 0, second: 0
        ))!
        let statsStore = WeeklyPlanStore(
            fileURL: tempDir.appendingPathComponent("weekly-plans.json"),
            calendar: calendar,
            now: { fixedNow }
        )
        statsStore.load()
        let today = statsStore.today
        let dayBefore = today.adding(days: -1, calendar: calendar)

        func addTask(
            date: LocalDate,
            title: String,
            category: UUID,
            manualMinutes: Int? = nil
        ) -> WeeklyTaskOccurrence? {
            statsStore.addOneOff(
                date: date,
                title: title,
                categoryId: category,
                startMinute: 9 * 60,
                durationMinutes: 30,
                actualMinutes: manualMinutes
            )
        }
        func completeTimer(id: UUID, start: Date, seconds: TimeInterval, monotonic: TimeInterval) {
            _ = statsStore.startTimer(id: id, at: start, monotonicNow: monotonic)
            _ = statsStore.completeTimedTask(
                id: id,
                at: start.addingTimeInterval(seconds),
                monotonicNow: monotonic + seconds
            )
        }

        guard let jobTask = addTask(date: today, title: "投递简历", category: TaskCategory.jobSearchID, manualMinutes: 30),
              let readingManual = addTask(date: today, title: "晨间阅读", category: TaskCategory.readingID, manualMinutes: 15),
              let readingTimed = addTask(date: today, title: "精读文章", category: TaskCategory.readingID),
              let languageTask = addTask(date: today, title: "英语听力", category: TaskCategory.languageID),
              let plannedOnly = addTask(date: today, title: "整理房间", category: TaskCategory.otherID),
              let activeTask = addTask(date: today, title: "健身训练", category: TaskCategory.fitnessID),
              let historyTask = addTask(date: dayBefore, title: "昨日复盘", category: TaskCategory.languageID, manualMinutes: 25) else {
            expect(false, "统计自检无法创建测试任务")
            return
        }
        _ = readingManual
        _ = historyTask
        completeTimer(
            id: jobTask.id,
            start: fixedNow.addingTimeInterval(-3600),
            seconds: 300,
            monotonic: 0
        )
        completeTimer(
            id: readingTimed.id,
            start: fixedNow.addingTimeInterval(-1200),
            seconds: 60,
            monotonic: 0
        )
        completeTimer(
            id: languageTask.id,
            start: fixedNow.addingTimeInterval(-900),
            seconds: 420,
            monotonic: 0
        )
        _ = statsStore.toggleOccurrence(id: plannedOnly.id)
        expect(
            statsStore.startTimer(
                id: activeTask.id,
                at: fixedNow.addingTimeInterval(-120),
                monotonicNow: 1_000
            ),
            "统计自检可启动进行中的计时"
        )

        let view = TimeStatsView(frame: NSRect(x: 0, y: 0, width: 376, height: 760), store: statsStore)
        view.layoutSubtreeIfNeeded()

        let expectedToday = statsStore.timeStats(for: today, granularity: .day)
        expect(
            expectedToday.totalSeconds == 3_480
                && expectedToday.categories.map(\.categoryId) == [
                    TaskCategory.jobSearchID, TaskCategory.readingID, TaskCategory.languageID
                ]
                && expectedToday.categories.map(\.totalSeconds) == [2_100, 960, 420],
            "统计自检数据按实际秒数聚合只有手动/计时记录的分类"
        )
        expect(
            statsApproximatelyEqual(view.debugCurrentStats, expectedToday)
                && view.chartView.debugSectors.count == 3
                && view.legendView.debugRowCount == 3
                && !view.detailView.isHidden == false,
            "统计页默认展示按日分类扇区与图例且不显示明细"
        )
        expect(
            view.chartView.totalText == TimeStatsFormat.durationText(seconds: 3_480)
                && view.chartView.totalSeconds == 3_480
                && view.legendView.metaTexts == [
                    "35 分钟 · 60.3%", "16 分钟 · 27.6%", "7 分钟 · 12.1%"
                ],
            "环形图中央与图例显示实际时长和原始秒数占比百分比"
        )
        if let issue = statsLayoutIssue(for: view) {
            expect(false, "统计自检默认窄布局异常：\(issue)")
        } else {
            expect(true, "统计自检默认窄布局图例在环形图下方")
        }

        // Click a legend row: selects category, shows task detail; same row
        // again toggles it off.
        view.legendView.debugClickRow(1)
        view.layoutSubtreeIfNeeded()
        expect(
            view.debugSelectedCategoryId == TaskCategory.readingID
                && !view.detailView.isHidden
                && view.detailView.debugRowCount == 2
                && view.detailView.debugRowTitles == ["晨间阅读", "精读文章"]
                && view.detailView.debugRowSources.contains(where: { $0.contains("手动 15 分钟") })
                && view.detailView.debugRowSources.contains(where: { $0.contains("计时 1 次 1 分钟") }),
            "点击图例选中分类并显示该分类任务耗时明细"
        )
        if let issue = statsLayoutIssue(for: view) {
            expect(false, "统计图例选中明细布局异常：\(issue)")
        } else {
            expect(true, "统计明细卡片展开后布局不重叠不溢出")
        }

        // Click a sector: selects that category and replaces the detail.
        if let jobSector = view.chartView.debugSectors.first(where: { $0.categoryId == TaskCategory.jobSearchID }) {
            let hitPoint = view.chartView.debugSectorHitPoint(for: jobSector, radiusFraction: 0.5)
            view.chartView.debugClick(at: hitPoint)
            view.layoutSubtreeIfNeeded()
            expect(
                view.debugSelectedCategoryId == TaskCategory.jobSearchID
                    && view.detailView.debugRowCount == 1
                    && view.detailView.debugRowTitles == ["投递简历"]
                    && view.detailView.debugRowSources.contains(where: {
                        $0.contains("手动 30 分钟") && $0.contains("计时 1 次 5 分钟")
                    }),
                "点击环形图扇区可查看对应分类的任务耗时明细"
            )
            // Clicking the inner hole must not change selection.
            view.chartView.debugClick(at: view.chartView.debugChartCenter)
            expect(
                view.debugSelectedCategoryId == TaskCategory.jobSearchID,
                "点击环形图中心空洞不会切换分类"
            )
            // Clicking the selected sector again toggles it off.
            view.chartView.debugClick(at: hitPoint)
            view.layoutSubtreeIfNeeded()
            expect(
                view.debugSelectedCategoryId == nil && view.detailView.isHidden,
                "再次点击已选扇区可收起分类明细"
            )
        } else {
            expect(false, "统计自检找不到求职扇区")
        }
        if let readingSector = view.chartView.debugSectors.first(where: { $0.categoryId == TaskCategory.readingID }) {
            view.chartView.debugClick(at: view.chartView.debugSectorHitPoint(for: readingSector, radiusFraction: 0.5))
            view.layoutSubtreeIfNeeded()
            expect(
                view.debugSelectedCategoryId == TaskCategory.readingID
                    && view.detailView.debugRowCount == 2,
                "点击其他扇区可切换明细到对应分类"
            )
            view.debugToggleCategory(TaskCategory.readingID)
            view.layoutSubtreeIfNeeded()
        }

        // Historical navigation and zero-data state.
        view.debugStep(-1)
        view.layoutSubtreeIfNeeded()
        let historyStats = statsStore.timeStats(for: dayBefore, granularity: .day)
        expect(
            view.debugSelectedDate == dayBefore
                && !view.debugIsFollowingToday
                && statsApproximatelyEqual(view.debugCurrentStats, historyStats)
                && historyStats.totalSeconds == 1_500
                && view.debugSelectedCategoryId == nil,
            "统计页可查询历史日期数据并清除不适用的选中分类"
        )
        view.debugStep(-1)
        view.layoutSubtreeIfNeeded()
        if let issue = statsLayoutIssue(for: view) {
            expect(false, "统计零数据空状态布局异常：\(issue)")
        } else {
            expect(
                view.debugCurrentStats.isEmpty
                    && !view.emptyView.isHidden && view.chartView.isHidden
                    && view.legendView.isHidden && view.detailView.isHidden
                    && view.chartView.debugSectors.isEmpty,
                "无实际记录日期显示空状态且不生成虚假扇区或图例"
            )
        }
        view.debugGoToToday()
        view.layoutSubtreeIfNeeded()

        // Week / month aggregation includes history plus today once.
        view.debugSelectGranularity(.week)
        view.layoutSubtreeIfNeeded()
        let weekStats = statsStore.timeStats(for: today, granularity: .week)
        expect(
            weekStats.totalSeconds == 4_980
                && statsApproximatelyEqual(view.debugCurrentStats, weekStats)
                && view.legendView.debugRowCount == weekStats.categories.count,
            "统计页按周聚合跨日期分类时长"
        )
        view.debugSelectGranularity(.month)
        view.layoutSubtreeIfNeeded()
        let monthStats = statsStore.timeStats(for: today, granularity: .month)
        expect(
            monthStats.totalSeconds == 4_980
                && statsApproximatelyEqual(view.debugCurrentStats, monthStats),
            "统计页按月聚合分类时长"
        )
        if let issue = statsLayoutIssue(for: view) {
            expect(false, "统计月视图布局异常：\(issue)")
        } else {
            expect(true, "统计周/月视图布局保持不重叠不溢出")
        }
        view.debugSelectGranularity(.day)
        view.layoutSubtreeIfNeeded()

        // Running timer is excluded; completion refreshes once.
        expect(
            !view.debugCurrentStats.categories.flatMap(\.tasks).contains(where: { $0.id == activeTask.id }),
            "未完成的当前计时不计入统计"
        )
        let activeOccurrence = statsStore.occurrence(id: activeTask.id)
        expect(
            activeOccurrence?.timer?.state == .running
                && statsStore.occurrences(on: today).contains(where: { $0.id == activeTask.id }),
            "创建统计页后正在运行的计时保持运行"
        )
        expect(
            statsStore.completeTimedTask(
                id: activeTask.id,
                at: fixedNow,
                monotonicNow: 1_120
            ),
            "统计自检可手动完成进行中的计时"
        )
        expect(!statsStore.completeTimedTask(id: activeTask.id), "重复完成计时不会生成第二条记录")
        view.reload()
        view.layoutSubtreeIfNeeded()
        let afterStats = statsStore.timeStats(for: today, granularity: .day)
        expect(
            afterStats.totalSeconds == 3_600
                && afterStats.categories.count == 4
                && afterStats.categories.last?.categoryId == TaskCategory.fitnessID
                && afterStats.categories.last?.totalSeconds == 120
                && view.debugCurrentStats.categories.flatMap(\.tasks).filter { $0.id == activeTask.id }.count == 1
                && statsApproximatelyEqual(view.debugCurrentStats, afterStats)
                && view.chartView.debugSectors.count == 4
                && view.legendView.debugRowCount == 4,
            "手动完成并生成执行记录后统计自动刷新，且多次计时/重复完成不重复累计"
        )
        // Selecting a category, then reloading keeps valid selection.
        view.debugToggleCategory(TaskCategory.fitnessID)
        view.reload()
        view.layoutSubtreeIfNeeded()
        expect(
            view.debugSelectedCategoryId == TaskCategory.fitnessID
                && view.detailView.debugRowCount == 1
                && view.detailView.debugRowTitles == ["健身训练"],
            "统计刷新后保留仍存在的分类选择与明细"
        )
        view.debugToggleCategory(TaskCategory.fitnessID)
        view.layoutSubtreeIfNeeded()

        // Responsive sizes: narrow (legend below) vs wide (legend right),
        // and donut size follows the available width.
        let wideFrame = NSRect(x: 0, y: 0, width: 900, height: 760)
        let narrowFrame = NSRect(x: 0, y: 0, width: 320, height: 760)
        view.frame = narrowFrame
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let narrowChartWidth = view.chartView.frame.width
        let narrowLegendBelow = !view.legendView.isHidden
            && view.legendView.frame.minY >= view.chartView.frame.maxY - 0.5
        var responsiveIssue: String?
        if let issue = statsLayoutIssue(for: view) {
            responsiveIssue = "窄窗口：\(issue)"
        }
        view.frame = wideFrame
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let wideChartWidth = view.chartView.frame.width
        let wideLegendRight = view.legendView.frame.minX >= view.chartView.frame.maxX - 0.5
            && view.legendView.frame.maxY > view.chartView.frame.minY + 0.5
            && view.legendView.frame.minY < view.chartView.frame.maxY - 0.5
        if responsiveIssue == nil, let issue = statsLayoutIssue(for: view) {
            responsiveIssue = "宽窗口：\(issue)"
        }
        expect(
            narrowLegendBelow && wideLegendRight && wideChartWidth > narrowChartWidth + 1
                && responsiveIssue == nil,
            "统计环形图随窗口宽度调整大小，窄窗口图例在下、宽窗口图例在右"
                + (responsiveIssue.map { "（\($0)）" } ?? "")
        )

        // Font scales 75%–200%: layout and center text fit at narrow/wide.
        var scaleIssues: [String] = []
        var scaleDonutOK = true
        for scale in [CGFloat(0.75), 1.0, 1.25, 1.5, 2.0] {
            rootView.onSetFontScale?(Double(scale))
            view.applyTypographyChange()
            let minWidth = WindowGeometry.minimumSize(fontScale: scale).width
            let narrow = NSRect(x: 0, y: 0, width: minWidth, height: 860)
            view.frame = narrow
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            let smallDonut = view.chartView.frame.width
            if let issue = statsLayoutIssue(for: view) {
                scaleIssues.append("\(Int((scale * 100).rounded()))% 窄：\(issue)")
            }
            view.frame = wideFrame
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            let bigDonut = view.chartView.frame.width
            if let issue = statsLayoutIssue(for: view) {
                scaleIssues.append("\(Int((scale * 100).rounded()))% 宽：\(issue)")
            }
            if bigDonut + 0.5 < smallDonut {
                scaleDonutOK = false
            }
            if view.chartView.debugSectors.count != view.debugCurrentStats.categories.count {
                scaleIssues.append("\(Int((scale * 100).rounded()))% 扇区数量异常")
            }
        }
        expect(
            scaleIssues.isEmpty && scaleDonutOK,
            "75%–200% 字体缩放下统计窄/宽布局不重叠不溢出，环形图与中心总时长自适应"
                + (scaleIssues.isEmpty ? "" : "（\(scaleIssues.joined(separator: "; "))）")
        )
        rootView.onSetFontScale?(Double(originalScale))
        rootView.layoutSubtreeIfNeeded()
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
