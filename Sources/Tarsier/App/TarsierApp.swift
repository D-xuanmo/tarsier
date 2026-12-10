import AppKit

@MainActor
final class TarsierAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private let floatingPanel = FloatingPanelController()
    private let mainWindow = MainWindowController()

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

        SystemMonitor.shared.start()

        // 首次启动时自动展开一次菜单栏浮窗，方便用户立即看到效果
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.floatingPanel.show(relativeTo: self.menuBarController?.anchorButton)
        }

        // 启动后静默检测版本更新（遵循 12 小时冷却与用户开关）
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            AppUpdateManager.shared.checkForUpdatesOnLaunchIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SystemMonitor.shared.stop()
    }
}

@main
enum TarsierMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = TarsierAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
