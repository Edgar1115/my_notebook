import AppKit
import DeskTodoCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: LaunchOptions
    private var pendingWindowSave: DispatchWorkItem?
    private var windowStateReady = false

    private var dataDirectory: URL!
    private var instanceLock: InstanceLock?
    private var store: BulletJournalStore!
    private var migrationReport: JournalMigrationReport?
    private var settingsStore: SettingsStore!
    private var panel: TodoPanel!
    private var rootView: RootView!
    private var statusItem: NSStatusItem?
    private var signalSources: [DispatchSourceSignal] = []

    /// User preference: false (default) is a normal app window; true keeps
    /// the window always-on-top.
    private var isPinned = false

    init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        if options.selfTest {
            dataDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("DeskTodoSelfTest-\(getpid())", isDirectory: true)
            try? FileManager.default.removeItem(at: dataDirectory)
        } else {
            dataDirectory = AppPaths.dataDirectory(demo: options.demo)
        }

        do {
            try FileManager.default.createDirectory(
                at: dataDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            fputs("Desk Todo: 无法创建数据目录 \(dataDirectory.path)：\(error.localizedDescription)\n", stderr)
            exit(1)
        }

        switch InstanceLock.acquire(at: dataDirectory.appendingPathComponent("instance.lock")) {
        case .acquired(let lock):
            instanceLock = lock
        case .alreadyRunning:
            print("Desk Todo 已经在运行（数据目录：\(AppPaths.displayPath(dataDirectory))）。")
            print("请从菜单栏图标打开，或先退出已有实例。")
            exit(0)
        case .failed(let reason):
            fputs("Desk Todo: 无法创建单实例锁：\(reason)\n", stderr)
            exit(1)
        }

        settingsStore = SettingsStore(directory: dataDirectory)
        isPinned = settingsStore.settings.pinned
        Typography.applyScale(CGFloat(FontScale.normalized(settingsStore.settings.fontScale)))

        let calendar = Calendar.weeklyPlan()
        store = BulletJournalStore(
            fileURL: dataDirectory.appendingPathComponent("journal.json"),
            calendar: calendar
        )
        store.onError = { message in
            fputs("Desk Todo: \(message)\n", stderr)
        }

        store.load()
        if store.loadState == .missing,
           !JournalMigration.hasLegacyFiles(in: dataDirectory) {
            // Only a genuinely fresh data directory gets an empty journal.
            // Legacy files are imported below, and an interrupted/aborted
            // migration must leave no placeholder that could block a retry.
            _ = store.initializeEmptyJournalIfNeeded()
        }
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: dataDirectory,
            store: store,
            calendar: calendar
        )
        if report.performed || report.error != nil {
            migrationReport = report
        }
        if let issue = store.lastLoadIssue {
            fputs("Desk Todo: \(issue)\n", stderr)
        }
        if options.demo && !options.selfTest && migrationReport == nil {
            seedDemoIfNeeded()
        }

        setupMainMenu()

        let initialFrame = WindowGeometry.initialFrame(
            saved: settingsStore.settings.frame,
            screens: NSScreen.screens,
            mainScreen: NSScreen.main,
            fontScale: Typography.scale
        )
        panel = TodoPanel(frame: initialFrame)
        rootView = RootView(
            frame: NSRect(origin: .zero, size: initialFrame.size),
            store: store,
            calendar: calendar
        )
        panel.contentView = rootView
        panel.setFrame(initialFrame, display: false)
        panel.invalidateShadow()

        rootView.pinned = isPinned
        rootView.onTogglePin = { [weak self] in self?.togglePin() }
        rootView.onHide = { [weak self] in self?.hidePanel() }
        rootView.onFrameSettled = { [weak self] in self?.saveWindowState() }
        rootView.onFontScaleCommand = { [weak self] command in
            self?.handleFontScaleCommand(command)
        }
        rootView.onSetFontScale = { [weak self] scale in
            self?.applyFontScale(scale)
        }
        rootView.onRetryDataProtection = { [weak self] in
            self?.retryDataProtection()
        }
        panel.delegate = self
        windowStateReady = true
        rootView.reloadAll()

        setupStatusItem()
        setupObservers()
        setupSignalHandlers()

        panel.applyLevel(pinned: isPinned)
        if !options.selfTest {
            printStartupBanner()
        }
        showInitialWindow()
        configureSnapshotTabIfNeeded()

        if options.selfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.runSelfTest()
            }
            return
        }
        scheduleSnapshotIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.presentMigrationNoticeIfNeeded()
        }
    }

    // MARK: - Window geometry & appearance persistence

    func windowDidMove(_ notification: Notification) {
        scheduleWindowStateSave()
    }

    func windowDidResize(_ notification: Notification) {
        scheduleWindowStateSave()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        saveWindowState()
    }

    private func scheduleWindowStateSave() {
        guard windowStateReady else { return }
        pendingWindowSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingWindowSave = nil
            self?.saveWindowState()
        }
        pendingWindowSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func refitWindowForCurrentScreens(save: Bool) {
        guard let panel else { return }
        let refitted = WindowGeometry.refittedFrame(
            panel.frame,
            screens: NSScreen.screens,
            mainScreen: NSScreen.main,
            fontScale: Typography.scale
        )
        if refitted != panel.frame {
            panel.setFrame(refitted, display: true)
            panel.invalidateShadow()
            rootView?.needsLayout = true
            rootView?.layoutSubtreeIfNeeded()
        }
        if save {
            saveWindowState()
        }
    }

    @objc private func screenParametersChanged(_ notification: Notification) {
        refitWindowForCurrentScreens(save: true)
    }

    private func handleFontScaleCommand(_ command: FontScaleCommand) {
        let current = Double(Typography.scale)
        switch command {
        case .increase:
            applyFontScale(FontScale.increased(current))
        case .decrease:
            applyFontScale(FontScale.decreased(current))
        case .reset:
            applyFontScale(FontScale.defaultValue)
        }
    }

    private func applyFontScale(_ raw: Double) {
        let clamped = FontScale.clamped(raw)
        Typography.applyScale(CGFloat(clamped))
        refitWindowForCurrentScreens(save: false)
        rootView?.applyTypographyChange()
        guard let panel else { return }
        let frame = FrameState(panel.frame)
        settingsStore?.update { settings in
            settings.fontScale = clamped
            settings.frame = frame
        }
    }

    @objc private func openAppearanceSettings() {
        guard let panel else { return }
        if !panel.isVisible {
            showPanel(focus: false)
        }
        panel.makeKeyAndOrderFront(nil)
        activateApp()
        AppearanceSettingsSheet.present(
            currentScale: Typography.scale,
            parentWindow: panel,
            onApplyScale: { [weak self] scale in
                self?.applyFontScale(scale)
            },
            onResetWindow: { [weak self] in
                self?.resetDefaultWindowSize(focus: false)
            }
        )
    }

    @objc private func zoomInFont() {
        handleFontScaleCommand(.increase)
    }

    @objc private func zoomOutFont() {
        handleFontScaleCommand(.decrease)
    }

    @objc private func resetFontScale() {
        handleFontScaleCommand(.reset)
    }

    @objc private func menuResetWindowSize() {
        resetDefaultWindowSize(focus: true)
    }

    private func resetDefaultWindowSize(focus: Bool) {
        guard let panel else { return }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let frame = WindowGeometry.defaultFrame(on: screen, fontScale: Typography.scale)
        panel.setFrame(frame, display: true, animate: !options.selfTest)
        panel.invalidateShadow()
        rootView?.needsLayout = true
        rootView?.layoutSubtreeIfNeeded()
        saveWindowState()
        if focus {
            showPanel(focus: true)
        }
    }

    private func retryDataProtection() {
        guard let store else { return }
        guard store.writeProtection != nil else {
            rootView?.reloadAll()
            return
        }
        let wasMigrationRetry = store.writeProtection?.canRetryMigration == true
        if !wasMigrationRetry {
            store.load()
            if store.loadState == .missing,
               !JournalMigration.hasLegacyFiles(in: dataDirectory) {
                _ = store.initializeEmptyJournalIfNeeded()
            }
            if let issue = store.lastLoadIssue {
                fputs("Desk Todo: \(issue)\n", stderr)
            }
        }
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: dataDirectory,
            store: store,
            calendar: store.calendar
        )
        if report.performed || report.error != nil {
            migrationReport = report
        }
        if let error = report.error {
            fputs("Desk Todo: \(error)\n", stderr)
        }
        rootView?.reloadAll()
        rootView?.needsLayout = true
        rootView?.layoutSubtreeIfNeeded()
    }

    private func presentMigrationNoticeIfNeeded() {
        guard let report = migrationReport else { return }
        if let error = report.error {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "旧版数据迁移未完成"
            alert.informativeText = "\(error)\n\n旧版文件已原样保留；窗口顶部会持续显示写保护提示，修复问题后可点击「重新尝试迁移」，重新启动也会再次尝试。"
            alert.addButton(withTitle: "知道了")
            _ = alert.runModal()
            return
        }
        let hasIssues = !report.issues.isEmpty
        let alert = NSAlert()
        alert.alertStyle = hasIssues ? .warning : .informational
        alert.messageText = hasIssues ? "旧版数据已部分迁移" : "旧版数据已迁移"
        var lines: [String] = []
        if report.importedTodos > 0 { lines.append("待办 \(report.importedTodos) 条") }
        if report.importedOccurrences > 0 { lines.append("周计划任务 \(report.importedOccurrences) 条") }
        if report.importedTemplates > 0 { lines.append("周期模板 \(report.importedTemplates) 个") }
        if report.importedReviews > 0 { lines.append("周复盘 \(report.importedReviews) 份") }
        var text = lines.isEmpty ? "已创建子弹日记数据文件。" : "已迁入：\(lines.joined(separator: "、"))。"
        text += "\n旧版文件保持原样，并已另存时间戳备份：\(report.backups.joined(separator: "、"))。"
        if hasIssues {
            text += "\n\n注意：\n" + report.issues.joined(separator: "\n")
        }
        if !report.pendingSources.isEmpty {
            text += "\n\n待重试文件：\(report.pendingSources.joined(separator: "、"))。下次启动只会重试这些文件，已成功迁入的数据不会重复导入。"
        }
        alert.informativeText = text
        alert.addButton(withTitle: "知道了")
        _ = alert.runModal()
    }

    private func configureSnapshotTabIfNeeded() {
        guard let raw = options.snapshotTab?.lowercased() else { return }
        switch raw {
        case "collections":
            rootView.selectTab(.collections)
        case "index":
            rootView.selectTab(.index)
        case "monthly":
            rootView.selectTab(.journal)
            rootView.journalView?.openMonthly(JournalMonth(date: store.today))
        case "future":
            rootView.selectTab(.journal)
            rootView.journalView?.openFuture(JournalMonth(date: store.today))
        case "daily", "journal":
            rootView.selectTab(.journal)
            rootView.journalView?.openDaily(store.today)
        default:
            break
        }
        rootView.layoutSubtreeIfNeeded()
    }

    private func runSelfTest() {
        let runner = SelfTestRunner(
            panel: panel,
            rootView: rootView,
            store: store,
            dataDirectory: dataDirectory,
            appDelegate: self
        )
        let code = runner.run()
        try? FileManager.default.removeItem(at: dataDirectory)
        fflush(stdout)
        exit(code)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !options.snapshotOnly {
            saveWindowState()
        }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.applyLevel(pinned: isPinned)
        panel.makeKeyAndOrderFront(nil)
        activateApp()
        updateStatusItemTooltip()
        return true
    }

    // MARK: - Menus

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: AppInfo.name)
        appMenu.addItem(
            withTitle: "隐藏 Desk Todo",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(
            title: "外观设置…",
            action: #selector(openAppearanceSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 Desk Todo",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let appearanceMenuItem = NSMenuItem()
        mainMenu.addItem(appearanceMenuItem)
        let appearanceMenu = NSMenu(title: "外观")
        let appearanceEntry = NSMenuItem(
            title: "外观设置…",
            action: #selector(openAppearanceSettings),
            keyEquivalent: ""
        )
        appearanceEntry.target = self
        appearanceMenu.addItem(appearanceEntry)
        appearanceMenu.addItem(.separator())
        let zoomInItem = NSMenuItem(title: "放大字体", action: #selector(zoomInFont), keyEquivalent: "+")
        zoomInItem.keyEquivalentModifierMask = [.command]
        zoomInItem.target = self
        appearanceMenu.addItem(zoomInItem)
        let zoomOutItem = NSMenuItem(title: "缩小字体", action: #selector(zoomOutFont), keyEquivalent: "-")
        zoomOutItem.keyEquivalentModifierMask = [.command]
        zoomOutItem.target = self
        appearanceMenu.addItem(zoomOutItem)
        let resetFontItem = NSMenuItem(title: "恢复默认字体大小", action: #selector(resetFontScale), keyEquivalent: "0")
        resetFontItem.keyEquivalentModifierMask = [.command]
        resetFontItem.target = self
        appearanceMenu.addItem(resetFontItem)
        appearanceMenu.addItem(.separator())
        let resetWindowItem = NSMenuItem(
            title: "恢复默认窗口大小",
            action: #selector(menuResetWindowSize),
            keyEquivalent: ""
        )
        resetWindowItem.target = self
        appearanceMenu.addItem(resetWindowItem)
        appearanceMenuItem.submenu = appearanceMenu

        let journalMenuItem = NSMenuItem()
        mainMenu.addItem(journalMenuItem)
        let journalMenu = NSMenu(title: "日志")
        let newItem = NSMenuItem(title: "新建日志条目", action: #selector(newEntryAction), keyEquivalent: "n")
        newItem.target = self
        journalMenu.addItem(newItem)
        let hideItem = NSMenuItem(title: "隐藏窗口", action: #selector(hidePanelAction), keyEquivalent: "w")
        hideItem.target = self
        journalMenu.addItem(hideItem)
        journalMenuItem.submenu = journalMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "book.closed", accessibilityDescription: "Desk Todo")
                ?? NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Desk Todo")
                ?? NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Desk Todo")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            _ = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Desk Todo 菜单栏图标")
        }
        statusItem = item
        updateStatusItemTooltip()
    }

    private func showStatusMenu() {
        guard let statusItem, let button = statusItem.button else { return }
        let menu = makeStatusMenu()
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let toggleTitle = panel.isVisible ? "隐藏日志卡片" : "显示日志卡片"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuTogglePanel), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let pinItem = NSMenuItem(title: "始终置顶", action: #selector(menuTogglePin), keyEquivalent: "")
        pinItem.target = self
        pinItem.state = isPinned ? .on : .off
        menu.addItem(pinItem)

        let resetItem = NSMenuItem(title: "回到屏幕右上角", action: #selector(menuResetPosition), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())
        let appearanceItem = NSMenuItem(title: "外观设置…", action: #selector(openAppearanceSettings), keyEquivalent: "")
        appearanceItem.target = self
        menu.addItem(appearanceItem)
        let resetSizeItem = NSMenuItem(title: "恢复默认窗口大小", action: #selector(menuResetWindowSize), keyEquivalent: "")
        resetSizeItem.target = self
        menu.addItem(resetSizeItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Desk Todo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quitItem)
        return menu
    }

    func debugMakeStatusMenu() -> NSMenu { makeStatusMenu() }

    func debugSettingsFileContents() -> String {
        guard let data = try? Data(contentsOf: settingsStore.fileURL),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    func debugPanelFrame() -> NSRect? { panel?.frame }

    func debugShowPanelForTest() {
        showPanel(focus: false)
    }

    func debugHidePanelForTest() {
        hidePanel()
    }

    // MARK: - Showing & hiding

    private func showInitialWindow() {
        if options.snapshotOnly {
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
            rootView.layoutSubtreeIfNeeded()
            rootView.displayIfNeeded()
            return
        }
        panel.applyLevel(pinned: isPinned)
        panel.makeKeyAndOrderFront(nil)
        activateApp()
        updateStatusItemTooltip()
    }

    private func showPanel(focus: Bool) {
        panel.applyLevel(pinned: isPinned)
        if focus {
            panel.makeKeyAndOrderFront(nil)
            activateApp()
            if options.selfTest {
                rootView.window?.makeFirstResponder(nil)
            } else {
                rootView.focusInput()
            }
        } else {
            panel.orderFront(nil)
        }
        updateStatusItemTooltip()
    }

    private func hidePanel() {
        panel.orderOut(nil)
        updateStatusItemTooltip()
    }

    private func activateApp() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Status item actions

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
        if isSecondary {
            showStatusMenu()
            return
        }
        if panel.isVisible && NSApp.isActive && panel.isKeyWindow {
            hidePanel()
        } else {
            showPanel(focus: true)
        }
    }

    @objc private func menuTogglePanel() {
        if panel.isVisible && NSApp.isActive && panel.isKeyWindow {
            hidePanel()
        } else {
            showPanel(focus: true)
        }
    }

    @objc private func menuTogglePin() { togglePin() }

    @objc private func menuResetPosition() { resetDefaultWindowSize(focus: true) }

    @objc private func newEntryAction() {
        if panel.isVisible && NSApp.isActive && panel.isKeyWindow {
            rootView.focusInput()
        } else {
            showPanel(focus: true)
        }
    }

    @objc private func hidePanelAction() { hidePanel() }

    // MARK: - Pinning

    private func togglePin() {
        isPinned.toggle()
        let pinnedNow = isPinned
        settingsStore.update { settings in
            settings.pinned = pinnedNow
            if let frame = self.panel?.frame {
                settings.frame = FrameState(frame)
            }
        }
        rootView.pinned = isPinned
        panel.applyLevel(pinned: isPinned)
        if panel.isVisible {
            panel.orderFront(nil)
        }
        updateStatusItemTooltip()
    }

    // MARK: - Observers

    private func setupObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        // Follow date changes while the app runs so the masthead and "today"
        // affordances stay current without a polling timer.
        center.addObserver(
            self,
            selector: #selector(dayDidChange(_:)),
            name: .NSCalendarDayChanged,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(dayDidChange(_:)),
            name: .NSSystemClockDidChange,
            object: nil
        )
    }

    @objc private func dayDidChange(_ notification: Notification) {
        guard let rootView else { return }
        rootView.needsDisplay = true
        rootView.reloadAll()
    }

    // MARK: - Signals

    private func setupSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        signal(SIGUSR1, SIG_IGN)
        let summonSource = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        summonSource.setEventHandler { [weak self] in self?.showPanel(focus: true) }
        summonSource.resume()
        signalSources.append(summonSource)
    }

    // MARK: - Persistence helpers

    private func saveWindowState() {
        pendingWindowSave?.cancel()
        pendingWindowSave = nil
        guard windowStateReady, let panel, let settingsStore else { return }
        let frame = FrameState(panel.frame)
        let pinnedNow = isPinned
        settingsStore.update { settings in
            settings.frame = frame
            settings.pinned = pinnedNow
        }
    }

    private func updateStatusItemTooltip() {
        let layer = isPinned ? "始终置顶" : "普通窗口"
        statusItem?.button?.toolTip = "Desk Todo 子弹日记 · \(layer) · 左键显示/隐藏，右键更多"
    }

    // MARK: - Demo data

    private func seedDemoIfNeeded() {
        guard store.entries.isEmpty && store.collections.isEmpty else { return }
        let today = store.today
        let yesterday = today.adding(days: -1)
        let month = JournalMonth(date: today)
        let nextMonth = month.adding(months: 1)
        let reading = store.addCollection(name: "阅读", colorHex: "#B4690E")
        let ideas = store.addCollection(name: "灵感", colorHex: "#6D4AE6")
        let task = store.addEntry(kind: .task, text: "买咖啡豆", location: .daily(today))
        if let task, let reading {
            _ = store.addEntryToCollection(entryID: task.id, collectionID: reading.id)
        }
        _ = store.addEntry(kind: .event, text: "周五晚上和朋友吃饭", location: .daily(today))
        _ = store.addEntry(kind: .note, text: "把想法记下来，比记在脑子里可靠", location: .daily(today))
        _ = store.addEntry(kind: .task, text: "整理书架", location: .daily(yesterday))
        _ = store.addEntry(kind: .task, text: "读完本月选的书", location: .monthly(month))
        if let reading {
            _ = store.addEntry(kind: .note, text: "想读清单：一本小说、一本随笔", location: .collection(reading.id))
        }
        if let ideas {
            _ = store.addEntry(kind: .note, text: "周末去逛独立书店", location: .collection(ideas.id))
        }
        _ = store.addEntry(kind: .task, text: "预约年度体检", location: .future(nextMonth))
        _ = store.addEntry(kind: .event, text: "朋友生日", location: .future(nextMonth))
        _ = store.saveDailyReflection(date: today, text: "今天试着用符号记下每件事：• 任务、○ 事件、– 笔记。")
    }

    // MARK: - Console

    private func printStartupBanner() {
        let mode = isPinned ? "始终置顶" : "普通窗口"
        print("")
        print("Desk Todo \(AppInfo.version) · 子弹日记 已启动（PID \(getpid())）")
        print("  窗口    \(Int(panel.frame.width))×\(Int(panel.frame.height)) · \(mode)")
        if let report = migrationReport {
            if let error = report.error {
                print("  迁移    旧版数据迁移未完成：\(error)")
            } else {
                var summary = "  迁移    已从旧版数据迁移（待办 \(report.importedTodos)、周计划任务 \(report.importedOccurrences)、模板 \(report.importedTemplates)、复盘 \(report.importedReviews)），原文件已备份"
                if !report.pendingSources.isEmpty {
                    summary += "；待重试：\(report.pendingSources.joined(separator: "、"))"
                }
                print(summary)
            }
        }
        if let protection = store.writeProtection {
            print("  保护    \(protection.title)：\(protection.message)")
        }
        print("  日志    \(AppPaths.displayPath(dataDirectory.appendingPathComponent("journal.json")))")
        print("  窗口    普通 macOS 应用窗口，显示在 Dock 与 ⌘Tab；右上角图钉可切换「始终置顶」")
        print("  打开    点击 Dock 图标、菜单栏图标或再次运行 ./todo 可重新显示并切到前台")
        if options.daemonChild {
            let stopCommand = options.demo ? "./todo --demo --stop" : "./todo --stop"
            print("  运行    后台常驻，关闭终端不会退出")
            print("  退出    右键菜单栏图标 →「退出 Desk Todo」，或运行 \(stopCommand)")
        } else {
            print("  提示    终端暂时没有提示符是正常的：应用正在前台运行，按 Ctrl+C 才退出")
            print("  退出    终端按 Ctrl+C，或右键菜单栏图标选择「退出 Desk Todo」")
        }
        print("")
        fflush(stdout)
    }

    // MARK: - In-app snapshot

    private func scheduleSnapshotIfNeeded() {
        guard let path = options.snapshotPath else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let ok = self.writeSnapshot(to: path)
            if self.options.snapshotOnly {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NSApp.terminate(nil) }
            } else if ok {
                print("快照已保存：\(path)")
                fflush(stdout)
            }
        }
    }

    @discardableResult
    private func writeSnapshot(to path: String) -> Bool {
        let view = rootView!
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            fputs("快照失败：无法创建位图\n", stderr)
            return false
        }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            fputs("快照失败：PNG 编码失败\n", stderr)
            return false
        }
        var target = path
        if !target.hasPrefix("/") {
            target = FileManager.default.currentDirectoryPath + "/" + target
        }
        do {
            let url = URL(fileURLWithPath: target)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            fputs("快照失败：\(error.localizedDescription)\n", stderr)
            return false
        }
    }
}
