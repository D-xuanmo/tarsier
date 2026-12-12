import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let hostingView: NSHostingView<MenuBarStatusLabelView>
    private let eyeAnimator = TarsierEyeAnimator(isInteractivePreview: false)
    private var hoverTrackerView: StatusBarHoverTrackerView?
    private var lastAppliedLength: CGFloat = 0

    var onLeftClick: ((NSStatusBarButton?) -> Void)?
    var onOpenMainWindow: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.hostingView = NSHostingView(
            rootView: MenuBarStatusLabelView(
                monitor: SystemMonitor.shared,
                settings: AppSettings.shared,
                eyeAnimator: eyeAnimator
            )
        )
        super.init()

        if let button = statusItem.button {
            button.title = ""
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            hostingView.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
                hostingView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
                hostingView.topAnchor.constraint(equalTo: button.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])

            // 透明鼠标悬停追踪层：hitTest 返回 nil，不拦截左右键点击与 Cmd 拖拽排序
            let tracker = StatusBarHoverTrackerView()
            tracker.translatesAutoresizingMaskIntoConstraints = false
            tracker.onPointerMove = { [weak self] point, bounds in
                self?.handlePointerMove(point: point, bounds: bounds)
            }
            tracker.onPointerExit = { [weak self] in
                self?.eyeAnimator.endHover()
            }
            button.addSubview(tracker)
            NSLayoutConstraint.activate([
                tracker.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                tracker.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                tracker.topAnchor.constraint(equalTo: button.topAnchor),
                tracker.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
            self.hoverTrackerView = tracker
        }
        syncEyeState()
        updateSize(force: true)
    }

    func setPopoverOpen(_ open: Bool) {
        eyeAnimator.setPopoverOpen(open)
    }

    func syncEyeState() {
        let monitor = SystemMonitor.shared
        let settings = AppSettings.shared
        let hasTemp = monitor.cpu.temperatureC != nil
        let hasBattery = monitor.battery.isPresent
        let hasFans = monitor.thermal.hasFans
        let iconVisible = settings.effectiveShowMenuBarIcon(hasTemperature: hasTemp, hasBattery: hasBattery, hasFans: hasFans)
        eyeAnimator.setActive(visible: iconVisible, animationsEnabled: settings.animateMenuBarIcon)
        eyeAnimator.updateMetrics(cpuUsage: monitor.cpu.totalUsage, isAlert: MenuBarStatus.isAlert(monitor.cpu))
    }

    func updateSize(force: Bool = false) {
        syncEyeState()
        applyMeasuredSize(force: force)
        if force {
            // SwiftUI NSHostingView 的内容变更在当前事件循环末尾提交，额外异步复测一次确保开关切换后宽度立即收敛
            DispatchQueue.main.async { [weak self] in
                self?.applyMeasuredSize(force: true)
            }
        }
    }

    private func applyMeasuredSize(force: Bool) {
        if force {
            hostingView.layoutSubtreeIfNeeded()
        }
        let fitting = hostingView.fittingSize
        let desired = ceil(max(28, fitting.width + 8))
        // 避免每秒细微宽度跳动反复触发布局与 WindowServer 重排：
        // 需要变宽时立即扩展，变窄超过 8pt 或显式刷新（如切换显示项）时才收缩
        if force || lastAppliedLength == 0 || desired > lastAppliedLength || (lastAppliedLength - desired) >= 8 {
            lastAppliedLength = desired
            statusItem.length = desired
        }
    }

    var anchorButton: NSStatusBarButton? {
        statusItem.button
    }

    private func handlePointerMove(point: NSPoint, bounds: NSRect) {
        let settings = AppSettings.shared
        guard settings.animateMenuBarIcon else { return }
        let monitor = SystemMonitor.shared
        guard settings.effectiveShowMenuBarIcon(
            hasTemperature: monitor.cpu.temperatureC != nil,
            hasBattery: monitor.battery.isPresent,
            hasFans: monitor.thermal.hasFans
        ) else { return }

        // 眼睛图标位于 button 左侧 4pt 内边距起宽 20pt，中心 X ≈ 14pt
        let eyeCenterX: CGFloat = 14.0
        let eyeCenterY = bounds.midY
        let nx = (point.x - eyeCenterX) / 26.0
        let ny = (point.y - eyeCenterY) / max(8.0, bounds.height * 0.48)
        eyeAnimator.updateHover(normalizedX: nx, normalizedY: ny)
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            eyeAnimator.triggerBlink(double: false)
            showContextMenu(from: sender)
        } else {
            onLeftClick?(sender)
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.t("打开 / 收起浮窗", "Toggle Popover"), action: #selector(menuTogglePopover), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.t("展开完整主窗口", "Open Main Window"), action: #selector(menuOpenMain), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("立即刷新数据", "Refresh Now"), action: #selector(menuRefresh), keyEquivalent: "r").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.t("退出 Tarsier", "Quit Tarsier"), action: #selector(menuQuit), keyEquivalent: "q").target = self
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTogglePopover() { onLeftClick?(statusItem.button) }
    @objc private func menuOpenMain() { onOpenMainWindow?() }
    @objc private func menuRefresh() {
        eyeAnimator.triggerBlink(double: false)
        SystemMonitor.shared.sampleNow(includeConnections: true, forceAll: true)
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

private final class StatusBarHoverTrackerView: NSView {
    var onPointerMove: ((NSPoint, NSRect) -> Void)?
    var onPointerExit: (() -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPointerMove?(point, bounds)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPointerMove?(point, bounds)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerExit?()
    }
}

private struct MenuBarStatusLabelView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings: AppSettings
    let eyeAnimator: TarsierEyeAnimator

    private var shouldShowIcon: Bool {
        settings.effectiveShowMenuBarIcon(
            hasTemperature: monitor.cpu.temperatureC != nil,
            hasBattery: monitor.battery.isPresent,
            hasFans: monitor.thermal.hasFans
        )
    }

    var body: some View {
        HStack(spacing: 6) {
            if shouldShowIcon {
                TarsierAnimatedMenuBarIcon(animator: eyeAnimator)
            }

            if settings.showMenuBarSparkline {
                MiniMenuBarSparkline(values: Array(monitor.cpuHistory.suffix(18)))
                    .frame(width: 24, height: 12)
            }

            if settings.showMenuBarCPU {
                Text(String(format: "%.0f%%", monitor.cpu.totalUsage))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }

            if settings.showMenuBarTemp, let tempC = monitor.cpu.temperatureC {
                MenuBarTemperatureView(celsius: tempC)
            }

            if settings.showMenuBarMemory {
                Text(ByteFormat.memoryCompact(monitor.memory.usedBytes))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }

            if settings.showMenuBarNetwork {
                Text("↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }

            if settings.showMenuBarBattery && monitor.battery.isPresent {
                Text("\(monitor.battery.percentage)%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }

            if settings.showMenuBarFan && monitor.thermal.hasFans {
                MenuBarFanSpeedView(fans: monitor.thermal.fans)
            }
        }
        .fixedSize()
    }
}

enum MenuBarStatus {
    private static let hotTemperatureC = 82.0

    static func isAlert(_ cpu: CPUMetrics) -> Bool {
        cpu.totalUsage >= 85 || (cpu.temperatureC ?? 0) >= hotTemperatureC
    }

    static func temperatureIndicator(for celsius: Double) -> Color? {
        if celsius >= hotTemperatureC { return TarsierPalette.danger }
        if celsius >= 68 { return TarsierPalette.warning }
        return nil
    }
}

struct MenuBarTemperatureView: View {
    let celsius: Double
    var fontSize: CGFloat = 11

    var body: some View {
        Text(String(format: "%.0f°C", celsius))
            .font(.system(size: fontSize, weight: .medium).monospacedDigit())
            .foregroundStyle(.primary)
            .overlay(alignment: .bottom) {
                if let color = MenuBarStatus.temperatureIndicator(for: celsius) {
                    Capsule()
                        .fill(color)
                        .frame(height: 2)
                        .offset(y: 2)
                }
            }
    }
}

struct MenuBarFanSpeedView: View {
    let fans: [FanSensorMetrics]

    var body: some View {
        let hasManual = fans.contains(where: \.isManualMode)
        let anyRunning = fans.contains { $0.currentRPM >= 50 }
        let iconTint: Color = hasManual ? TarsierPalette.warning : (anyRunning ? .primary : .secondary)

        HStack(spacing: 3) {
            Image(systemName: anyRunning ? "fanblades.fill" : "fanblades")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(iconTint)

            VStack(alignment: .trailing, spacing: -0.5) {
                if fans.count >= 2 {
                    fanLine(rpm: fans[0].currentRPM, isManual: fans[0].isManualMode)
                    fanLine(rpm: fans[1].currentRPM, isManual: fans[1].isManualMode)
                } else if let first = fans.first {
                    fanLine(rpm: first.currentRPM, isManual: first.isManualMode)
                    Text("RPM")
                        .font(.system(size: 7.5, weight: .medium))
                        .lineLimit(1)
                }
            }
        }
    }

    private func fanLine(rpm: Double, isManual: Bool) -> some View {
        let rounded = Int(round(max(0, rpm)))
        return Text(verbatim: String(rounded))
            .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.primary)
            .underline(isManual, color: TarsierPalette.warning)
            .lineLimit(1)
    }
}

private struct MiniMenuBarSparkline: View {
    let values: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2 else { return }
            let stepX = size.width / CGFloat(values.count - 1)
            var path = Path()
            for (i, v) in values.enumerated() {
                let x = CGFloat(i) * stepX
                let y = size.height - CGFloat(min(100, max(0, v)) / 100.0) * (size.height - 2) - 1
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(.primary), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
    }
}
