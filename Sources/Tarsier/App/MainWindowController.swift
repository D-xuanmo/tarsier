import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var savedFrame: NSRect?

    func show(tab: MainNavTab? = nil, perfTab: PerformanceSubTab? = nil) {
        if let tab { SystemMonitor.shared.selectNav(tab) }
        if let perfTab { SystemMonitor.shared.activePerfTab = perfTab }

        if window == nil {
            let root = MainShellView(monitor: SystemMonitor.shared, settings: AppSettings.shared)
            let hosting = NSHostingController(rootView: root)
            // 避免 NSHostingController 自动约束干扰窗口缩放（zoom）与自由拉伸
            hosting.sizingOptions = []

            let win = TarsierMainWindow(contentViewController: hosting)
            win.title = "Tarsier"
            let minWindowSize = NSSize(width: 1080, height: 660)
            let defaultSize = NSSize(width: 1360, height: 840)
            let initialSize: NSSize
            if let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                initialSize = NSSize(
                    width: min(defaultSize.width, max(minWindowSize.width, floor(visibleFrame.width - 48))),
                    height: min(defaultSize.height, max(minWindowSize.height, floor(visibleFrame.height - 48)))
                )
            } else {
                initialSize = defaultSize
            }
            win.setContentSize(initialSize)
            win.minSize = minWindowSize
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.backgroundColor = TarsierPalette.canvasNSColor
            win.isReleasedWhenClosed = false
            if let savedFrame {
                win.setFrame(savedFrame, display: false)
            } else {
                win.center()
            }
            win.delegate = self
            self.window = win
        }

        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        SystemMonitor.shared.setMainWindowVisible(true)
    }

    func windowWillClose(_ notification: Notification) {
        if let win = window {
            savedFrame = win.frame
            // 释放隐藏主窗口的 SwiftUI 视图树，杜绝后台订阅重绘与内存常驻
            win.contentViewController = nil
        }
        window = nil
        SystemMonitor.shared.setMainWindowVisible(false)

        if AppSettings.shared.hideDockWhenMainWindowClosed {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        SystemMonitor.shared.setMainWindowVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        SystemMonitor.shared.setMainWindowVisible(true)
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }
}

/// 支持自定义透明 40pt 顶栏双击放大/缩放与整区拖动的主窗口
private final class TarsierMainWindow: NSWindow {
    private static let customTitleBarHeight: CGFloat = 40
    private static let edgeResizeInset: CGFloat = 4

    private var pendingTitleBarDragEvent: NSEvent?
    private var handledTitleBarDoubleClick = false

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pendingTitleBarDragEvent = nil
            handledTitleBarDoubleClick = false

            if !styleMask.contains(.fullScreen), isInCustomTitleBar(event) {
                if event.clickCount == 2 {
                    handledTitleBarDoubleClick = true
                    if !isKeyWindow {
                        makeKeyAndOrderFront(nil)
                    }
                    return
                } else if event.clickCount == 1 {
                    let topOffset = frame.height - event.locationInWindow.y
                    let nativeTitleBarHeight = max(0, frame.height - contentLayoutRect.maxY)
                    if topOffset > nativeTitleBarHeight {
                        pendingTitleBarDragEvent = event
                    }
                }
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if let dragDownEvent = pendingTitleBarDragEvent {
                pendingTitleBarDragEvent = nil
                performDrag(with: dragDownEvent)
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            pendingTitleBarDragEvent = nil
            if handledTitleBarDoubleClick {
                handledTitleBarDoubleClick = false
                if isInCustomTitleBar(event) {
                    handleTitleBarDoubleClick()
                }
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func isInCustomTitleBar(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        let topOffset = frame.height - point.y
        guard topOffset >= Self.edgeResizeInset,
              topOffset <= Self.customTitleBarHeight,
              point.x >= Self.edgeResizeInset,
              point.x <= frame.width - Self.edgeResizeInset else {
            return false
        }

        // 排除左上角红黄绿窗口按钮，避免干扰原生按钮点击
        let trafficLights: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for buttonType in trafficLights {
            if let button = standardWindowButton(buttonType) {
                let rectInWindow = button.convert(button.bounds, to: nil)
                if rectInWindow.insetBy(dx: -2, dy: -2).contains(point) {
                    return false
                }
            }
        }

        // 排除顶栏内的 AppKit 控件（如未来增加的原生按钮）
        if let hitView = contentView?.superview?.hitTest(point), hitView is NSControl {
            return false
        }

        return true
    }

    private func handleTitleBarDoubleClick() {
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "Minimize":
            performMiniaturize(nil)
        case "None":
            break
        default:
            // "Maximize"、"Fill" 或默认：放大填满可用屏幕 / 再次双击还原
            performZoom(nil)
        }
    }
}
