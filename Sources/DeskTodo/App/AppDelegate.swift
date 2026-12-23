import AppKit
import DeskTodoCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: LaunchOptions
    private var pendingWindowSave: DispatchWorkItem?
    private var windowStateReady = false

    private var dataDirectory: URL!
    private var instanceLock: InstanceLock?
    private var store: TodoStore!
    private var weeklyStore: WeeklyPlanStore!
    private var settingsStore: SettingsStore!
    private var panel: TodoPanel!
    private var rootView: RootView!
    private var statusItem: NSStatusItem?
    private var signalSources: [DispatchSourceSignal] = []

    /// User preference: false (default) keeps the card on the desktop layer
    /// beneath normal windows; true keeps it always-on-top.
    private var isPinned = false
    /// True only while a desktop-layer card is temporarily lifted to the front
    /// — summoned from the menu bar icon, `⌘N`, a repeated `./todo`, or simply
    /// clicked on the desktop. It floats until the user switches away, then
    /// settles back onto the desktop.
    private var isPeeking = false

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

        store = TodoStore(fileURL: dataDirectory.appendingPathComponent("todos.json"))
        store.onError = { message in
            fputs("Desk Todo: \(message)\n", stderr)
        }
        store.load()
        if options.demo && !options.selfTest {
            seedDemoIfNeeded()
        }
        if let issue = store.lastLoadIssue {
            fputs("Desk Todo: \(issue)\n", stderr)
        }

        weeklyStore = WeeklyPlanStore(fileURL: dataDirectory.appendingPathComponent("weekly-plans.json"))
        weeklyStore.onError = { message in
            fputs("Desk Todo: \(message)\n", stderr)
        }
        weeklyStore.load()
        if options.demo && !options.selfTest {
            seedDemoWeeklyIfNeeded()
        }
        if let issue = weeklyStore.lastLoadIssue {
            fputs("Desk Todo: \(issue)\n", stderr)
        }
        weeklyStore.ensureCurrentWeek()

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
            weeklyStore: weeklyStore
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
        panel.onMouseDown = { [weak self] in self?.handleCardClick() }
        panel.delegate = self
        windowStateReady = true

        store.onChange = { [weak self] in self?.rootView?.reloadAll() }
        weeklyStore.onChange = { [weak self] in self?.rootView?.reloadAll() }
        rootView.reloadAll()

        setupStatusItem()
        setupObservers()
        setupSignalHandlers()

        panel.applyLevel(pinned: isPinned)
        if !options.selfTest {
            printStartupBanner()
        }
        showInitialWindow()
        if options.snapshotTab?.lowercased() == "weekly" {
            rootView.selectTab(.weekly)
            if options.snapshotWeekView {
                rootView.weeklyView?.setWeekExpanded(true)
            } else {
                rootView.weeklyView?.reload()
            }
        } else if options.snapshotTab?.lowercased() == "stats" {
            rootView.selectTab(.stats)
        }
        if options.selfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.runSelfTest()
            }
            return
        }
        prepareSnapshotStateIfNeeded()
        scheduleSnapshotIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.presentTimerRecoveryAlertIfNeeded()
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

    /// Re-clamps the card after a display configuration change (monitor
    /// plugged/unplugged, resolution changed, or font scale change).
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

    /// Applies and persists a new global font scale; font changes are
    /// independent from window resizing and never touch timers or data.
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

    /// Restores the default card size (already scaled to the current font
    /// size) near the top-right of the current display.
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

    private func presentTimerRecoveryAlertIfNeeded() {
        guard let notice = weeklyStore.timerRecoveryNotice else { return }
        let confirmed = WeeklyTimerFormat.durationText(seconds: notice.confirmedSeconds)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "发现未正常结束的任务计时"
        alert.informativeText = "任务「\(notice.title)」上次没有正常暂停就退出了。离线期间无法确认的时间不会计入实际有效执行时长，已按之前确认的进度（\(confirmed)）暂停。确认后可手动继续、完成或取消计时。"
        alert.addButton(withTitle: "知道了")
        _ = alert.runModal()
        _ = weeklyStore.confirmTimerRecovery()
        rootView.reloadAll()
    }

    private func runSelfTest() {
        let runner = SelfTestRunner(
            panel: panel,
            rootView: rootView,
            store: store,
            weeklyStore: weeklyStore,
            dataDirectory: dataDirectory,
            appDelegate: self
        )
        let code = runner.run()
        try? FileManager.default.removeItem(at: dataDirectory)
        fflush(stdout)
        exit(code)
    }

    private func prepareSnapshotStateIfNeeded() {
        guard options.snapshotHover || options.snapshotEdit else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if self.options.snapshotEdit {
                self.panel.makeKeyAndOrderFront(nil)
                self.activateApp()
                self.rootView.debugEditFirstRow()
            } else if self.options.snapshotHover {
                self.rootView.debugHoverFirstRow()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let weeklyStore else { return .terminateNow }
        let outcome = WeeklyTerminationGuard.prepareForTermination(store: weeklyStore) { [weak self] error in
            self?.promptTerminationSaveFailure(error) ?? .cancel
        }
        return outcome == .cancelled ? .terminateCancel : .terminateNow
    }

    private func promptTerminationSaveFailure(_ error: String?) -> WeeklyTerminationSaveChoice {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "计时记录尚未保存"
        var detail = "退出前暂停了正在运行的计时，但写入计时数据失败。请选择重试保存，或取消退出后处理。只有明确确认放弃，才会丢失本次未保存的计时进度。"
        if let error, !error.isEmpty {
            detail += "\n\n\(error)"
        }
        alert.informativeText = detail
        alert.addButton(withTitle: "重试保存")
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "放弃未保存数据并退出")
        let response = alert.runModal()
        let buttonIndex = response.rawValue
            - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return WeeklyTerminationSaveChoice(alertButtonIndex: buttonIndex)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Timer persistence, pause and the retry/cancel/discard decision are
        // handled earlier in applicationShouldTerminate. Only window state and
        // observers remain here.
        if !options.snapshotOnly {
            saveWindowState()
        }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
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

        let zoomInItem = NSMenuItem(
            title: "放大字体",
            action: #selector(zoomInFont),
            keyEquivalent: "+"
        )
        zoomInItem.keyEquivalentModifierMask = [.command]
        zoomInItem.target = self
        appearanceMenu.addItem(zoomInItem)

        let zoomOutItem = NSMenuItem(
            title: "缩小字体",
            action: #selector(zoomOutFont),
            keyEquivalent: "-"
        )
        zoomOutItem.keyEquivalentModifierMask = [.command]
        zoomOutItem.target = self
        appearanceMenu.addItem(zoomOutItem)

        let resetFontItem = NSMenuItem(
            title: "恢复默认字体大小",
            action: #selector(resetFontScale),
            keyEquivalent: "0"
        )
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

        let itemMenuItem = NSMenuItem()
        mainMenu.addItem(itemMenuItem)
        let itemMenu = NSMenu(title: "待办")
        let newItem = NSMenuItem(title: "新建待办", action: #selector(newTodoAction), keyEquivalent: "n")
        newItem.target = self
        itemMenu.addItem(newItem)
        let hideItem = NSMenuItem(title: "隐藏窗口", action: #selector(hidePanelAction), keyEquivalent: "w")
        hideItem.target = self
        itemMenu.addItem(hideItem)
        itemMenuItem.submenu = itemMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "Desk Todo")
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

        let toggleTitle = panel.isVisible ? "隐藏待办" : "显示待办"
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
        let appearanceItem = NSMenuItem(
            title: "外观设置…",
            action: #selector(openAppearanceSettings),
            keyEquivalent: ""
        )
        appearanceItem.target = self
        menu.addItem(appearanceItem)
        let resetSizeItem = NSMenuItem(
            title: "恢复默认窗口大小",
            action: #selector(menuResetWindowSize),
            keyEquivalent: ""
        )
        resetSizeItem.target = self
        menu.addItem(resetSizeItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Desk Todo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quitItem)
        return menu
    }

    func debugMakeStatusMenu() -> NSMenu {
        makeStatusMenu()
    }

    func debugSettingsFileContents() -> String {
        guard let data = try? Data(contentsOf: settingsStore.fileURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    func debugPanelFrame() -> NSRect? {
        panel?.frame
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
        if isPinned {
            // Always-on-top is an explicit preference: show it and focus input.
            showPanel(focus: true)
        } else {
            // Default: rest on the desktop layer without floating over apps or
            // stealing keyboard focus from the terminal or the current app.
            isPeeking = false
            panel.applyLevel(pinned: false)
            panel.orderFrontRegardless()
            updateStatusItemTooltip()
        }
    }

    private func showPanel(focus: Bool) {
        // Summoning a desktop-layer card brings it forward temporarily so it
        // is reachable even when windows cover the desktop. It returns to the
        // desktop as soon as the user switches away.
        if isPinned {
            isPeeking = false
        } else if focus {
            isPeeking = true
        }
        panel.applyLevel(pinned: isPinned || isPeeking)
        panel.orderFrontRegardless()
        if focus {
            panel.makeKeyAndOrderFront(nil)
            activateApp()
            rootView.focusInput()
        }
        updateStatusItemTooltip()
    }

    // MARK: - Clicking the card

    /// Clicking a card that rests on the desktop lifts it above ordinary
    /// windows — like clicking a sticky note. Other windows are untouched
    /// (nothing gets minimized); as soon as the user switches to another app
    /// or window, the card settles back onto the desktop layer.
    private func handleCardClick() {
        guard !isPinned else {
            panel.orderFrontRegardless()
            return
        }
        if !isPeeking {
            isPeeking = true
            panel.applyLevel(pinned: true)
        }
        panel.orderFrontRegardless()
    }

    private func hidePanel() {
        isPeeking = false
        panel.orderOut(nil)
        panel.applyLevel(pinned: isPinned)
        if NSApp.isActive {
            NSApp.deactivate()
        }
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

    @objc private func menuTogglePin() {
        togglePin()
    }

    @objc private func menuResetPosition() {
        resetDefaultWindowSize(focus: true)
    }

    @objc private func newTodoAction() {
        if panel.isVisible && NSApp.isActive && panel.isKeyWindow {
            rootView.focusInput()
        } else {
            showPanel(focus: true)
        }
    }

    @objc private func hidePanelAction() {
        hidePanel()
    }

    // MARK: - Pinning

    private func togglePin() {
        isPinned.toggle()
        let pinnedNow = isPinned
        isPeeking = false
        settingsStore.update { settings in
            settings.pinned = pinnedNow
            if let frame = self.panel?.frame {
                settings.frame = FrameState(frame)
            }
        }
        rootView.pinned = isPinned
        panel.applyLevel(pinned: isPinned)
        panel.orderFrontRegardless()
        updateStatusItemTooltip()

        if isPinned {
            // Entering always-on-top: make sure the card is visible in front.
            if !(NSApp.isActive && panel.isKeyWindow && panel.isVisible) {
                showPanel(focus: true)
            }
        } else if panel.isVisible && NSApp.isActive {
            // Returning to the desktop releases keyboard focus so the previous
            // app (or the desktop) becomes active again.
            NSApp.deactivate()
        }
    }

    // MARK: - Observers

    private func setupObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(panelDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )
        center.addObserver(
            self,
            selector: #selector(appDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        center.addObserver(
            self,
            selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func panelDidResignKey(_ notification: Notification) {
        settlePeekIfNeeded()
    }

    @objc private func appDidResignActive(_ notification: Notification) {
        settlePeekIfNeeded()
    }

    /// An unpinned card that was summoned to the front gently returns to the
    /// ordinary window level as soon as the user leaves it.
    private func settlePeekIfNeeded() {
        guard isPeeking else { return }
        isPeeking = false
        if !isPinned {
            panel.applyLevel(pinned: false)
        }
    }

    // MARK: - Signals

    private func setupSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }

        // Re-running `./todo` while the background instance is alive sends
        // SIGUSR1: summon the card to the front temporarily, exactly like
        // clicking the menu bar icon. It settles back onto the desktop when
        // the user switches to another app.
        signal(SIGUSR1, SIG_IGN)
        let summonSource = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        summonSource.setEventHandler { [weak self] in
            self?.showPanel(focus: true)
        }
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
        let layer = isPinned ? "始终置顶" : "桌面层（不置顶）"
        statusItem?.button?.toolTip = "Desk Todo · \(layer) · 左键显示/隐藏，右键更多"
    }

    // MARK: - Demo data

    private func seedDemoIfNeeded() {
        guard store.items.isEmpty else { return }
        let pending = [
            "买咖啡豆",
            "周五前订好周末的餐厅",
            "给妈妈回电话",
            "完成桌面待办应用的第一版"
        ]
        for title in pending {
            store.add(title: title)
        }
        if let first = store.add(title: "回复设计邮件") {
            store.toggle(id: first.id)
        }
        if let second = store.add(title: "提交周报") {
            store.toggle(id: second.id)
        }
    }

    private func seedDemoWeeklyIfNeeded() {
        guard weeklyStore.templates.isEmpty else { return }
        let hasOccurrences = weeklyStore.weeks.contains { !$0.occurrences.isEmpty }
        guard !hasOccurrences else { return }

        // Generic sample plan for --demo only. Personal schedules belong in a
        // local import file (see `--import-weekly`), not in the repository.
        let plan = WeeklyPlanImport(templates: [
            .init(
                title: "晨间阅读",
                categoryName: "阅读",
                weekdays: Weekday.allCases,
                startMinute: 8 * 60,
                durationMinutes: 30
            ),
            .init(
                title: "项目学习",
                categoryName: "求职",
                weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday],
                startMinute: 9 * 60 + 30,
                durationMinutes: 90
            ),
            .init(
                title: "英语听力",
                categoryName: "语言学习",
                weekdays: [.monday, .wednesday, .friday],
                startMinute: 20 * 60,
                durationMinutes: 20
            ),
            .init(
                title: "跑步",
                categoryName: "健身",
                weekdays: [.tuesday, .thursday, .saturday],
                startMinute: 18 * 60,
                durationMinutes: 40
            ),
            .init(
                title: "睡前整理",
                categoryName: "其他",
                weekdays: Weekday.allCases,
                startMinute: nil,
                timeLabel: "睡前",
                durationMinutes: 10
            )
        ])
        _ = try? weeklyStore.importPlan(plan)

        // Complete a couple of today's demo tasks so the statistics are alive.
        let todays = weeklyStore.occurrences(on: weeklyStore.today)
        if let first = todays.first {
            weeklyStore.toggleOccurrence(id: first.id)
            weeklyStore.setActualMinutes(id: first.id, minutes: 25)
        }
        if todays.count > 1 {
            let completedAt = Date()
            let startedAt = completedAt.addingTimeInterval(-3900)
            if weeklyStore.startTimer(id: todays[1].id, at: startedAt, monotonicNow: 0) {
                _ = weeklyStore.completeTimedTask(id: todays[1].id, at: completedAt, monotonicNow: 3900)
            } else {
                weeklyStore.toggleOccurrence(id: todays[1].id)
            }
        }
        if let english = todays.first(where: { $0.title == "英语听力" && !$0.isDone && $0.timer == nil }) {
            let completedAt = Date()
            let startedAt = completedAt.addingTimeInterval(-1080)
            if weeklyStore.startTimer(id: english.id, at: startedAt, monotonicNow: 0) {
                _ = weeklyStore.completeTimedTask(id: english.id, at: completedAt, monotonicNow: 1080)
            }
        }
    }

    // MARK: - Console

    private func printStartupBanner() {
        let mode = isPinned ? "始终置顶" : "桌面层（不置顶）"
        print("")
        print("Desk Todo \(AppInfo.version) 已启动（PID \(getpid())）")
        print("  窗口    \(Int(panel.frame.width))×\(Int(panel.frame.height)) · \(mode)")
        print("  数据    \(AppPaths.displayPath(dataDirectory.appendingPathComponent("todos.json")))")
        print("  周计划  \(AppPaths.displayPath(dataDirectory.appendingPathComponent("weekly-plans.json")))")
        print("  置顶    点一下卡片会临时浮到其他窗口前，切走后回桌面；右上角图钉切换「始终置顶」")
        if options.daemonChild {
            let stopCommand = options.demo ? "./todo --demo --stop" : "./todo --stop"
            print("  运行    后台常驻，关闭终端不会退出")
            if !isPinned {
                print("  查看    卡片在桌面层、不遮挡普通窗口；点一下卡片、点菜单栏图标或再次运行 ./todo 可带到前台")
            }
            print("  退出    右键菜单栏图标 →「退出 Desk Todo」，或运行 \(stopCommand)")
        } else {
            print("  提示    终端暂时没有提示符是正常的：应用正在前台运行，按 Ctrl+C 才退出")
            print("  退出    终端按 Ctrl+C，或右键菜单栏图标选择「退出 Desk Todo」")
        }
        print("")
        fflush(stdout)
    }

    // MARK: - In-app snapshot (design verification without screen recording)

    private func scheduleSnapshotIfNeeded() {
        guard let path = options.snapshotPath else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let ok = self.writeSnapshot(to: path)
            if self.options.snapshotOnly {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    NSApp.terminate(nil)
                }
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
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            fputs("快照失败：\(error.localizedDescription)\n", stderr)
            return false
        }
    }
}
