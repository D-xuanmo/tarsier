import AppKit
import SwiftUI

@MainActor
final class FloatingPanelController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private weak var hostingController: NSHostingController<MenuBarPopoverView>?
    private weak var anchorButton: NSStatusBarButton?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private(set) var isPinned: Bool = false

    var isVisible: Bool { popover.isShown }

    var onOpenMainWindow: ((MainNavTab, PerformanceSubTab?) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?

    private static let cardWidth: CGFloat = 416
    private static let cardHeight: CGFloat = 610

    override init() {
        super.init()
        popover.contentSize = NSSize(width: Self.cardWidth, height: Self.cardHeight)
        popover.animates = true
        // 使用 .applicationDefined 并由事件监听器统一处理外部点击收起，
        // 避免 .transient 点击状态栏图标时出现「先关闭再重开」的二次触发，同时支持 Pin 置顶。
        popover.behavior = .applicationDefined
        popover.delegate = self
    }

    func toggle(relativeTo anchorButton: NSStatusBarButton?) {
        if popover.isShown {
            hide()
        } else {
            show(relativeTo: anchorButton)
        }
    }

    func show(relativeTo anchorButton: NSStatusBarButton?) {
        guard let button = anchorButton, button.window != nil else { return }
        self.anchorButton = button

        SystemMonitor.shared.setPopoverVisible(true)
        let hosting = NSHostingController(rootView: makeRootView())
        hosting.view.frame = NSRect(x: 0, y: 0, width: Self.cardWidth, height: Self.cardHeight)
        popover.contentViewController = hosting
        popover.contentSize = NSSize(width: Self.cardWidth, height: Self.cardHeight)
        hostingController = hosting

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        onVisibilityChange?(true)

        installMonitors()
    }

    func hide() {
        removeMonitors()
        if popover.isShown {
            popover.performClose(nil)
        } else {
            cleanupAfterClose()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        cleanupAfterClose()
    }

    private func cleanupAfterClose() {
        removeMonitors()
        SystemMonitor.shared.setPopoverVisible(false)
        onVisibilityChange?(false)
        // 关闭后卸载 SwiftUI 视图树，停止后台订阅与 Canvas 重绘
        popover.contentViewController = nil
        hostingController = nil
    }

    private func makeRootView() -> MenuBarPopoverView {
        MenuBarPopoverView(
            monitor: SystemMonitor.shared,
            settings: AppSettings.shared,
            isPinned: isPinned,
            onTogglePin: { [weak self] in
                guard let self else { return }
                self.isPinned.toggle()
                self.hostingController?.rootView = self.makeRootView()
                if self.isPinned {
                    self.removeMonitors()
                } else if self.popover.isShown {
                    self.installMonitors()
                }
                SystemMonitor.shared.showToast(self.isPinned ? L10n.t("浮窗已置顶 (Pin)", "Popover pinned") : L10n.t("已取消置顶", "Popover unpinned"))
            },
            onOpenMainWindow: { [weak self] tab, perfTab in
                guard let self else { return }
                if !self.isPinned {
                    self.hide()
                }
                DispatchQueue.main.async { [weak self] in
                    self?.onOpenMainWindow?(tab, perfTab)
                }
            }
        )
    }

    private func installMonitors() {
        removeMonitors()
        guard !isPinned else { return }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil else { return }
                self.hide()
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil else { return event }
            let popoverWindow = self.popover.contentViewController?.view.window
            let statusWindow = self.anchorButton?.window
            if event.window !== popoverWindow && event.window !== statusWindow {
                self.hide()
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // ESC
                Task { @MainActor in
                    guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil else { return }
                    self.hide()
                }
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localClickMonitor {
            NSEvent.removeMonitor(m)
            localClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }
}
