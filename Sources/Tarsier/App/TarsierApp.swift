import AppKit

@MainActor
final class TarsierAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private let floatingPanel = FloatingPanelController()
    private let mainWindow = MainWindowController()
    private var didAutoShowPopover = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppSettings.shared.applyAppearance()
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }

        let menuBar = MenuBarController()
        self.menuBarController = menuBar

        menuBar.onLeftClick = { [weak self] anchor in
            self?.floatingPanel.toggle(relativeTo: anchor)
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

        let monitor = SystemMonitor.shared
        monitor.advisor.showPopover = { [weak self] in
            guard let self, !self.floatingPanel.isVisible else { return }
            self.floatingPanel.show(relativeTo: self.menuBarController?.anchorButton)
        }
        monitor.advisor.feedback = { [weak monitor] message in monitor?.showToast(message) }
        monitor.advisor.refresh = { [weak monitor] in monitor?.sampleNow(forceAll: true) }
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

        // 启动后静默检测版本更新（遵循 12 小时冷却与用户开关）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            AppUpdateManager.shared.checkForUpdatesOnLaunchIfNeeded()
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
        guard SystemMonitor.shared.thermal.hasManualFanMode else {
            return .terminateNow
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("风扇当前处于手动调速模式", "Fans Are in Manual Speed Mode")
        alert.informativeText = L10n.t(
            "退出 Tarsier 前建议恢复为 macOS 系统自动温控，避免风扇停留在固定转速导致过热或持续高噪音。",
            "Before quitting Tarsier, restoring macOS automatic fan control is recommended to prevent overheating or sustained fan noise."
        )
        alert.addButton(withTitle: L10n.t("恢复自动并退出", "Restore Auto & Quit"))
        alert.addButton(withTitle: L10n.t("保持当前转速退出", "Quit Without Restoring"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            let prompt = L10n.t(
                "Tarsier 需要管理员权限，在退出前将风扇恢复为 macOS 系统自动温控。",
                "Tarsier needs administrator privileges to restore automatic macOS fan control before quitting."
            )
            let result = FanControlService.restoreAllAutoBlocking(prompt: prompt)
            if result == .cancelled {
                return .terminateCancel
            }
            return .terminateNow
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        let app = NSApplication.shared
        let delegate = TarsierAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
