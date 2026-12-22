import AppKit
import SwiftUI

/// Maintains a popover anchor rect at a constant distance from a status bar button's fixed right edge.
struct RightAnchoredPopoverPositioning: Equatable {
    private(set) var distanceFromRight: CGFloat = 0

    mutating func anchorToCenter(of bounds: NSRect) -> NSRect {
        let width = min(1, max(0, bounds.width))
        let x = bounds.minX + max(0, floor((bounds.width - width) * 0.5))
        let rect = NSRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        distanceFromRight = bounds.maxX - rect.midX
        return rect
    }

    mutating func resolveRect(in bounds: NSRect) -> NSRect {
        let width = min(1, max(0, bounds.width))
        let desiredX = bounds.maxX - distanceFromRight - width * 0.5
        let maxX = max(bounds.minX, bounds.maxX - width)
        let clampedX = min(max(desiredX, bounds.minX), maxX)
        let rect = NSRect(x: clampedX, y: bounds.minY, width: width, height: bounds.height)
        if clampedX != desiredX {
            distanceFromRight = bounds.maxX - rect.midX
        }
        return rect
    }
}

@MainActor
final class FloatingPanelController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private weak var hostingController: NSHostingController<MenuBarPopoverView>?
    private weak var anchorButton: NSStatusBarButton?
    private weak var observedAnchorButton: NSStatusBarButton?
    private var anchorPositioning = RightAnchoredPopoverPositioning()
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var systemAppearanceObservation: NSKeyValueObservation?
    private(set) var isPinned: Bool = false

    var isVisible: Bool { popover.isShown }

    var onOpenMainWindow: ((MainNavTab, PerformanceSubTab?) -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?

    private static let cardWidth: CGFloat = PopoverLayoutConfig.fixedPanelWidth
    private static let defaultMaxCardHeight: CGFloat = PopoverLayoutConfig.defaultMaxPanelHeight

    private func resolvedCardHeight() -> CGFloat {
        let screenMaxHeight: CGFloat = {
            let screen = anchorButton?.window?.screen ?? NSScreen.main
            guard let visible = screen?.visibleFrame.height else { return Self.defaultMaxCardHeight }
            return min(Self.defaultMaxCardHeight, max(PopoverLayoutConfig.minPanelHeight, visible - 72))
        }()
        return AppSettings.shared.popoverLayout.estimatedPanelHeight(
            hasEfficiencySuggestions: !SystemMonitor.shared.advisor.suggestions.isEmpty,
            maxHeight: screenMaxHeight
        )
    }

    override init() {
        super.init()
        popover.contentSize = NSSize(width: Self.cardWidth, height: Self.defaultMaxCardHeight)
        popover.animates = true
        // 使用 .applicationDefined 并由事件监听器统一处理外部点击收起，
        // 避免 .transient 点击状态栏图标时出现「先关闭再重开」的二次触发，同时支持 Pin 置顶。
        popover.behavior = .applicationDefined
        popover.delegate = self

        // NSPopover 锚定在 NSStatusBarButton 上时默认继承状态栏按钮外观而非 NSApp.appearance，
        // 因此需要显式同步应用内主题设置，并在「跟随系统」模式下监听系统外观切换。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppearanceDidChange),
            name: AppSettings.appearanceDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePopoverLayoutDidChange),
            name: AppSettings.popoverLayoutDidChangeNotification,
            object: nil
        )
        systemAppearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.applyAppearance()
            }
        }
        applyAppearance()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleAppearanceDidChange() {
        applyAppearance()
    }

    @objc private func handlePopoverLayoutDidChange() {
        syncPopoverSizeIfVisible()
    }

    func syncPopoverSizeIfVisible() {
        guard popover.isShown else { return }
        let targetHeight = resolvedCardHeight()
        let targetSize = NSSize(width: Self.cardWidth, height: targetHeight)
        popover.contentSize = targetSize
        if let hosting = hostingController {
            hosting.view.frame = NSRect(origin: .zero, size: targetSize)
        }
    }

    func applyAppearance() {
        let appearance = AppSettings.shared.resolvedNSAppearance
        popover.appearance = appearance
        guard let hostingView = hostingController?.view else { return }
        hostingView.appearance = appearance
        hostingView.needsDisplay = true
        if let popoverWindow = hostingView.window {
            popoverWindow.appearance = appearance
            popoverWindow.contentView?.needsDisplay = true
            popoverWindow.viewsNeedDisplay = true
            popoverWindow.invalidateShadow()
        }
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
        removeAnchorFrameObserver()
        self.anchorButton = button
        button.postsFrameChangedNotifications = true

        SystemMonitor.shared.setPopoverVisible(true)
        let targetHeight = resolvedCardHeight()
        let targetSize = NSSize(width: Self.cardWidth, height: targetHeight)
        let hosting = NSHostingController(rootView: makeRootView())
        hosting.view.frame = NSRect(origin: .zero, size: targetSize)
        popover.contentViewController = hosting
        popover.contentSize = targetSize
        hostingController = hosting
        applyAppearance()

        let initialRect = anchorPositioning.anchorToCenter(of: button.bounds)
        popover.show(relativeTo: initialRect, of: button, preferredEdge: .minY)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAnchorButtonFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: button
        )
        observedAnchorButton = button
        applyAppearance()
        popover.contentViewController?.view.window?.makeKey()
        onVisibilityChange?(true)

        installMonitors()
    }

    @objc private func handleAnchorButtonFrameDidChange(_ notification: Notification) {
        syncPopoverAnchorIfNeeded()
    }

    func syncPopoverAnchorIfNeeded() {
        guard popover.isShown, let button = anchorButton else { return }
        let targetRect = anchorPositioning.resolveRect(in: button.bounds)
        if popover.positioningRect != targetRect {
            popover.positioningRect = targetRect
        }
    }

    private func removeAnchorFrameObserver() {
        guard let observedAnchorButton else { return }
        NotificationCenter.default.removeObserver(
            self,
            name: NSView.frameDidChangeNotification,
            object: observedAnchorButton
        )
        self.observedAnchorButton = nil
    }

    func popoverWillShow(_ notification: Notification) {
        applyAppearance()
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
        // 快速关闭又重开时，旧关闭动画的回调不应把新打开的浮窗标记为隐藏。
        guard !popover.isShown else { return }
        cleanupAfterClose()
    }

    private func cleanupAfterClose() {
        removeMonitors()
        removeAnchorFrameObserver()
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
                guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil, !SystemMonitor.shared.isUpdatingFanControl else { return }
                self.hide()
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil, !SystemMonitor.shared.isUpdatingFanControl else { return event }
            let popoverWindow = self.popover.contentViewController?.view.window
            let statusWindow = self.anchorButton?.window
            let isStatusBarClick = event.window === statusWindow || event.window?.level == .statusBar
            if event.window !== popoverWindow && !isStatusBarClick {
                self.hide()
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // ESC
                guard let self, !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil, !SystemToolManager.shared.isScreenTestActive else {
                    return event
                }
                Task { @MainActor in
                    guard !self.isPinned, self.popover.isShown, NSApp.modalWindow == nil, !SystemToolManager.shared.isScreenTestActive else { return }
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
