import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let content = MenuBarContentView()
    private let eyeAnimator = TarsierEyeAnimator(isInteractivePreview: false)
    private var eyeSubscription: AnyCancellable?
    private var suggestionSubscription: AnyCancellable?
    private var lastSuggestionBlink = Date.distantPast
    private var lastAppliedLength: CGFloat = 0

    var onLeftClick: ((NSStatusBarButton?) -> Void)?
    var onOpenMainWindow: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.title = ""
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            content.frame = button.bounds
            content.autoresizingMask = [.width, .height]
            content.onPointerMove = { [weak self] point, bounds in
                self?.handlePointerMove(point: point, bounds: bounds)
            }
            content.onPointerExit = { [weak self] in
                self?.eyeAnimator.endHover()
            }
            button.addSubview(content)
            eyeSubscription = eyeAnimator.$pose.sink { [weak content] pose in
                content?.pose = pose
            }
        }
        suggestionSubscription = SystemMonitor.shared.advisor.$suggestions
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                self.content.hasSuggestion = visible
                self.content.needsDisplay = true
                self.updateSize(force: true)
                if visible && Date().timeIntervalSince(self.lastSuggestionBlink) >= 1800 {
                    self.eyeAnimator.triggerBlink(double: true)
                    self.lastSuggestionBlink = Date()
                }
            }
    }

    func setPopoverOpen(_ open: Bool) {
        eyeAnimator.setPopoverOpen(open)
    }

    func updateSize(force: Bool = false) {
        let monitor = SystemMonitor.shared
        let settings = AppSettings.shared
        let readings = MenuBarReadings(monitor: monitor, settings: settings)
        eyeAnimator.setActive(visible: readings.showIcon, animationsEnabled: settings.animateMenuBarIcon)
        eyeAnimator.updateMetrics(cpuUsage: monitor.cpu.totalUsage, isAlert: MenuBarStatus.isAlert(monitor.cpu))

        guard force || readings != content.readings else { return }
        content.readings = readings
        let hint = content.hasSuggestion ? L10n.t("，有能效建议", ", efficiency suggestion available") : ""
        statusItem.button?.setAccessibilityLabel(readings.accessibilityLabel + hint)
        let desired = ceil(max(28, content.contentWidth + 8))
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
        guard content.readings.showIcon else { return }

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

/// AppKit 为状态栏生成多种外观的快照。按外观复用读数图片，眼睛每帧只更新自身。
private final class MenuBarContentView: NSView {
    var readings = MenuBarReadings() {
        didSet {
            labels.removeAll(keepingCapacity: true)
            needsDisplay = true
        }
    }
    var pose = TarsierEyeAnimator.Pose() {
        didSet {
            eyes.removeAll(keepingCapacity: true)
            if readings.showIcon { needsDisplay = true }
        }
    }
    var hasSuggestion = false
    private var labels: [ColorScheme: NSImage] = [:]
    private var eyes: [ColorScheme: NSImage] = [:]
    private let eyeWidth: CGFloat = 20

    private var scheme: ColorScheme {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    private func render(_ view: some View, scheme: ColorScheme) -> NSImage? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return renderer.nsImage
    }

    private func label(for scheme: ColorScheme) -> NSImage? {
        guard readings.hasMetrics else { return nil }
        if let image = labels[scheme] { return image }
        let image = render(MenuBarStatusLabelView(readings: readings).padding(.vertical, 2), scheme: scheme)
        labels[scheme] = image
        return image
    }

    var contentWidth: CGFloat {
        let labelWidth = label(for: scheme)?.size.width ?? 0
        return labelWidth + (readings.showIcon ? eyeWidth : 0) + (readings.showIcon && labelWidth > 0 ? 6 : 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let scheme = scheme
        var x: CGFloat = 4
        func drawImage(_ image: NSImage) {
            let rect = NSRect(x: x, y: bounds.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height)
            image.draw(in: backingAlignedRect(rect, options: .alignAllEdgesNearest),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if readings.showIcon {
            if eyes[scheme] == nil {
                eyes[scheme] = render(TarsierMenuBarIcon(pose: pose), scheme: scheme)
            }
            if let eye = eyes[scheme] { drawImage(eye) }
            x += eyeWidth + 6
        }
        if let label = label(for: scheme) { drawImage(label) }
        if hasSuggestion {
            let dot = NSRect(x: readings.showIcon ? eyeWidth + 1 : 0, y: 2, width: 5, height: 5)
            NSColor.systemGreen.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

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

/// 只比较菜单栏实际显示的内容，进程、端口和隐藏指标变化无需更新状态栏。
private struct MenuBarReadings: Equatable {
    var showIcon = false
    var sparkline: [Double]?
    var cpu: String?
    var temperature: MenuBarTemperatureView?
    var memory: String?
    var network: String?
    var battery: String?
    var fans: [FanSensorMetrics] = []

    var hasMetrics: Bool {
        sparkline != nil || cpu != nil || temperature != nil || memory != nil || network != nil || battery != nil || !fans.isEmpty
    }

    @MainActor
    var accessibilityLabel: String {
        let readings = ["Tarsier", cpu, temperature?.text, memory, network, battery].compactMap { $0 }
        return (readings + fans.prefix(2).map { "\(Int($0.currentRPM.rounded())) RPM" }).joined(separator: ", ")
    }

    init() {}

    @MainActor
    init(monitor: SystemMonitor, settings: AppSettings) {
        showIcon = settings.effectiveShowMenuBarIcon(
            hasTemperature: monitor.cpu.temperatureC != nil,
            hasBattery: monitor.battery.isPresent,
            hasFans: monitor.thermal.hasFans
        )
        if settings.showMenuBarSparkline { sparkline = Array(monitor.cpuHistory.suffix(18)) }
        if settings.showMenuBarCPU { cpu = String(format: "%.0f%%", monitor.cpu.totalUsage) }
        if settings.showMenuBarTemp, let temp = monitor.cpu.temperatureC {
            temperature = MenuBarTemperatureView(celsius: temp)
        }
        if settings.showMenuBarMemory { memory = ByteFormat.memoryCompact(monitor.memory.usedBytes) }
        if settings.showMenuBarNetwork { network = "↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))" }
        if settings.showMenuBarBattery && monitor.battery.isPresent { battery = "\(monitor.battery.percentage)%" }
        if settings.showMenuBarFan { fans = monitor.thermal.fans }
    }
}

private struct MenuBarStatusLabelView: View {
    let readings: MenuBarReadings

    var body: some View {
        HStack(spacing: 6) {
            if let values = readings.sparkline {
                MiniMenuBarSparkline(values: values)
                    .frame(width: 24, height: 12)
            }

            if let cpu = readings.cpu {
                Text(cpu)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }

            readings.temperature

            if let memory = readings.memory {
                Text(memory)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }

            if let network = readings.network {
                Text(network)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }

            if let battery = readings.battery {
                Text(battery)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }

            if !readings.fans.isEmpty {
                MenuBarFanSpeedView(fans: readings.fans)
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

struct MenuBarTemperatureView: View, Equatable {
    let text: String
    private let indicator: Color?
    private let fontSize: CGFloat

    init(celsius: Double, fontSize: CGFloat = 11) {
        text = String(format: "%.0f°C", celsius)
        indicator = MenuBarStatus.temperatureIndicator(for: celsius)
        self.fontSize = fontSize
    }

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .medium).monospacedDigit())
            .foregroundStyle(.primary)
            .overlay(alignment: .bottom) {
                if let color = indicator {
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
