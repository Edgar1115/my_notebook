import AppKit
import CoreGraphics
import DeskTodoCore

/// In-process smoke test for the real views and controls. It runs against a
/// throwaway data directory and exits with a non-zero code on any failure.
final class SelfTestRunner {
    private let panel: TodoPanel
    private let rootView: RootView
    private let store: TodoStore
    private let dataDirectory: URL
    private let todoFileURL: URL

    private var passed = 0
    private var failures: [String] = []

    init(panel: TodoPanel, rootView: RootView, store: TodoStore, dataDirectory: URL) {
        self.panel = panel
        self.rootView = rootView
        self.store = store
        self.dataDirectory = dataDirectory
        self.todoFileURL = dataDirectory.appendingPathComponent("todos.json")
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
