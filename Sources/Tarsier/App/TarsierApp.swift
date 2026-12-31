import AppKit
import Combine

@MainActor
final class TarsierAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var menuLanguageSubscription: AnyCancellable?
    private let floatingPanel = FloatingPanelController()
    private let mainWindow = MainWindowController()
    private var didAutoShowPopover = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        menuLanguageSubscription = AppSettings.shared.$language.sink { language in
            NSApp.mainMenu = Self.makeMainMenu(language: language.resolved)
        }
    }

    private static func makeMainMenu(language: ResolvedLanguage) -> NSMenu {
        let english = language == .en
        let menu = NSMenu()
        let appMenu = NSMenu(title: "Tarsier")
        menu.addItem(withTitle: appMenu.title, action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(
            withTitle: english ? "Quit Tarsier" : "退出 Tarsier",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: ""
        )

        // 纯 AppKit 入口不会自动生成编辑菜单。保留空 target，让当前编辑器处理快捷键。
        let edit = NSMenu(title: english ? "Edit" : "编辑")
        menu.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: english ? "Cut" : "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: english ? "Copy" : "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: english ? "Paste" : "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(.separator())
        edit.addItem(withTitle: english ? "Select All" : "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppSettings.shared.applyAppearance()

        let menuBar = MenuBarController()
        self.menuBarController = menuBar

        menuBar.onLeftClick = { [weak self] anchor in
            self?.floatingPanel.toggle(relativeTo: anchor)
        }
        menuBar.onStatusItemLengthChange = { [weak self] in
            self?.floatingPanel.syncPopoverAnchorIfNeeded()
        }
        menuBar.onOpenMainWindow = { [weak self] in
            self?.mainWindow.show()
        }

        floatingPanel.onOpenMainWindow = { [weak self] tab, perfTab in
            self?.mainWindow.show(tab: tab, perfTab: perfTab)
        }
        floatingPanel.onVisibilityChange = { [weak menuBar] isOpen in
            menuBar?.setPopoverOpen(isOpen)
        }

        SystemMonitor.shared.onMenuBarUpdate = { [weak menuBar] in
            menuBar?.updateSize(force: false)
        }
        SystemMonitor.shared.onMenuBarLayoutChange = { [weak menuBar] in
            menuBar?.updateSize(force: true)
        }
        SystemMonitor.shared.onOpenMainWindowTab = { [weak self] tab in
            self?.mainWindow.show(tab: tab)
        }

        let monitor = SystemMonitor.shared
        monitor.advisor.showPopover = { [weak self] in
            guard let self, !self.floatingPanel.isVisible else { return }
            self.floatingPanel.show(relativeTo: self.menuBarController?.anchorButton)
        }
        monitor.advisor.feedback = { [weak monitor] message in monitor?.showToast(message) }
        monitor.advisor.refresh = { [weak monitor] in monitor?.sampleNow(forceAll: true) }
        SystemToolManager.shared.onToast = { [weak monitor] message in monitor?.showToast(message) }
        SystemToolManager.shared.onWillStartScreenTest = { [weak self] in
            guard let self, self.floatingPanel.isVisible, !self.floatingPanel.isPinned else { return }
            self.floatingPanel.hide()
        }
        SystemToolManager.shared.bootstrapChargeLimit()
        // 首次启动时等待首帧完整采样就绪后再展开浮窗（并保留短超时兜底），避免弹出全 0 空白界面
        monitor.onInitialSampleComplete = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self?.showInitialPopoverIfNeeded()
            }
        }
        monitor.advisor.start()
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.showInitialPopoverIfNeeded()
        }

        // 首帧采样后再开始自动检查。开关在本次运行期间也会生效。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            AppUpdateManager.shared.startAutomaticChecks(
                enabled: AppSettings.shared.$autoCheckUpdates,
                notifications: NSWorkspace.shared.notificationCenter
            )
        }
    }

    private func showInitialPopoverIfNeeded() {
        guard !didAutoShowPopover else { return }
        didAutoShowPopover = true
        guard !floatingPanel.isVisible else { return }
        floatingPanel.show(relativeTo: menuBarController?.anchorButton)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 安装更新或权限重启之前已经确认过温控，避免重复弹出确认框。
        let updater = AppUpdateManager.shared
        if updater.isInstalling {
            return updater.isRelaunching ? .terminateNow : .terminateCancel
        }
        if SystemPermissionCenter.shared.isRelaunching {
            return .terminateNow
        }
        return Self.confirmFanControlBeforeQuit()
    }

    static func confirmFanControlBeforeQuit() -> NSApplication.TerminateReply {
        let monitor = SystemMonitor.shared
        guard !monitor.isUpdatingFanControl else {
            let busy = NSAlert()
            busy.messageText = L10n.t("正在调节风扇，请稍后再退出。", "Please wait for the fan adjustment to finish before quitting.")
            busy.runModal()
            return .terminateCancel
        }
        guard monitor.thermal.needsFanControlCheck else {
            return .terminateNow
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = monitor.thermal.hasManualFanMode
            ? L10n.t("风扇当前处于手动调速模式", "Fans Are in Manual Speed Mode")
            : L10n.t("无法确认风扇控制模式", "Unable to Verify Fan Control Mode")
        alert.informativeText = L10n.t(
            "退出 Tarsier 前建议恢复为 macOS 系统自动温控，避免风扇停留在固定转速导致过热或持续高噪音。",
            "Before quitting Tarsier, restoring macOS automatic fan control is recommended to prevent overheating or sustained fan noise."
        )
        alert.addButton(withTitle: L10n.t("恢复自动并退出", "Restore Auto & Quit"))
        alert.addButton(withTitle: L10n.t("保持当前转速退出", "Quit Without Restoring"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        return fanQuitReply(choice: alert.runModal(), restore: {
            let prompt = L10n.t(
                "Tarsier 需要管理员权限，在退出前将风扇恢复为 macOS 系统自动温控。",
                "Tarsier needs administrator privileges to restore automatic macOS fan control before quitting."
            )
            return FanControlService.restoreAllAutoBlocking(prompt: prompt)
        }, reportFailure: { message in
            let error = NSAlert()
            error.alertStyle = .critical
            error.messageText = L10n.t("未能恢复自动温控，已取消退出", "Could Not Restore Automatic Fan Control")
            error.informativeText = L10n.t(
                "请在「性能 → 散热与传感器」中重试恢复自动温控。\n\n\(message)",
                "Tarsier will stay open. Retry in Performance → Thermal & Sensors.\n\n\(message)"
            )
            error.runModal()
        })
    }

    static func fanQuitReply(
        choice: NSApplication.ModalResponse,
        restore: () -> FanControlResult,
        reportFailure: (String) -> Void
    ) -> NSApplication.TerminateReply {
        switch choice {
        case .alertFirstButtonReturn:
            switch restore() {
            case .success:
                return .terminateNow
            case .cancelled:
                return .terminateCancel
            case .failure(let message):
                reportFailure(message)
                return .terminateCancel
            }
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        PermissionDragGuideWindowController.shared.close()
        SystemToolManager.shared.cleanupOnAppTerminate()
        SystemMonitor.shared.advisor.stop()
        SystemMonitor.shared.stop()
    }
}

@main
enum TarsierMain {
    @MainActor
    static func main() {
        // 特权风扇写入子命令：无界面快速执行 SMC 写入后直接退出
        if let exitCode = FanControlService.handleCLIIfNeeded() {
            Foundation.exit(exitCode)
        }
        // 特权磁盘补扫子命令：只读扫描受限目录并回写临时结果文件后退出
        if let exitCode = DiskPrivilegedScanService.handleCLIIfNeeded() {
            Foundation.exit(exitCode)
        }
        let app = NSApplication.shared
        let delegate = TarsierAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
