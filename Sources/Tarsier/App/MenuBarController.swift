import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let renderer = MenuBarImageRenderer()
    private let trackingView = MenuBarPointerTrackingView()
    private let eyeAnimator = TarsierEyeAnimator(isInteractivePreview: false)
    private var eyeSubscription: AnyCancellable?
    private var suggestionSubscription: AnyCancellable?
    private var lastSuggestionBlink = Date.distantPast
    private var widthStabilizer = MenuBarWidthStabilizer()

    var onLeftClick: ((NSStatusBarButton?) -> Void)?
    var onOpenMainWindow: (() -> Void)?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.title = ""
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            trackingView.frame = button.bounds
            trackingView.autoresizingMask = [.width, .height]
            trackingView.onPointerMove = { [weak self] point, bounds in
                self?.handlePointerMove(point: point, bounds: bounds)
            }
            trackingView.onPointerExit = { [weak self] in
                self?.eyeAnimator.endHover()
            }
            button.addSubview(trackingView)
            eyeSubscription = eyeAnimator.$pose.sink { [weak self] pose in
                self?.handlePoseUpdate(pose)
            }
        }
        suggestionSubscription = SystemMonitor.shared.advisor.$suggestions
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                self.renderer.hasSuggestion = visible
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

        guard force || readings != renderer.readings || statusItem.button?.image == nil else { return }
        renderer.readings = readings
        let hint = renderer.hasSuggestion ? L10n.t("，有能效建议", ", efficiency suggestion available") : ""
        statusItem.button?.setAccessibilityLabel(readings.accessibilityLabel + hint)
        let layoutSignature = readings.layoutSignature
        let desired = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        if let updatedLength = widthStabilizer.resolveLength(
            desired: desired,
            layoutSignature: layoutSignature,
            force: force
        ) {
            statusItem.length = updatedLength
        }
        refreshButtonImage(desiredWidth: desired)
    }

    var anchorButton: NSStatusBarButton? {
        statusItem.button
    }

    private func handlePoseUpdate(_ pose: TarsierEyeAnimator.Pose) {
        renderer.pose = pose
        guard renderer.readings.showIcon else { return }
        let desired = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        refreshButtonImage(desiredWidth: desired)
    }

    private func refreshButtonImage(desiredWidth: CGFloat) {
        guard let button = statusItem.button else { return }
        let canvasWidth = max(widthStabilizer.appliedLength, desiredWidth)
        button.image = renderer.makeImage(canvasWidth: canvasWidth)
    }

    private func handlePointerMove(point: NSPoint, bounds: NSRect) {
        let settings = AppSettings.shared
        guard settings.animateMenuBarIcon else { return }
        guard renderer.readings.showIcon else { return }

        let eyeCenterX = renderer.eyeCenterX(in: bounds.width)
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

enum MenuBarLayout {
    static let horizontalPadding: CGFloat = 2
    static let minimumItemLength: CGFloat = 20
    static let canvasHeight: CGFloat = 22
    static let iconSize = CGSize(width: 17, height: 14)
    static let iconToLabelSpacing: CGFloat = 3.5
    static let itemSpacing: CGFloat = 4.5
    static let metricIconSpacing: CGFloat = 1.5
    static let metricIconSize: CGFloat = 9
    static let batteryIconSize: CGFloat = 8.5
    static let metricIconWeight: Font.Weight = .regular
    static let metricIconOpacity: Double = 0.76
    static let sparklineSize = CGSize(width: 16, height: 10)
    static let metricFontSize: CGFloat = 10.5
    static let networkFontSize: CGFloat = 10
    static let metricFontWeight: Font.Weight = .regular
    static let textTracking: CGFloat = -0.25
    static let fanIconSize: CGFloat = 9.5
    static let fanIconWidth: CGFloat = 9.5
    static let fanSpacing: CGFloat = 1.5
    static let fanLineSpacing: CGFloat = -1.0
    static let fanRPMFontSize: CGFloat = 8
    static let fanRPMFontWeight: Font.Weight = .medium
    static let fanUnitFontSize: CGFloat = 7
    static let fanTextTracking: CGFloat = -0.2
    static let suggestionDotSize: CGFloat = 4.5
}

/// 保持紧凑内容宽度的同时对收缩做滞后防抖，避免位数临界跳变导致状态栏反复重排。
struct MenuBarWidthStabilizer {
    private(set) var appliedLength: CGFloat = 0
    private var lastLayoutSignature: MenuBarReadings.LayoutSignature?
    private var shrinkStreak: Int = 0

    static let shrinkThreshold: CGFloat = 4
    static let shrinkConfirmationCount: Int = 6

    mutating func resolveLength(
        desired: CGFloat,
        layoutSignature: MenuBarReadings.LayoutSignature,
        force: Bool
    ) -> CGFloat? {
        let layoutChanged = layoutSignature != lastLayoutSignature
        if force || appliedLength == 0 || layoutChanged {
            lastLayoutSignature = layoutSignature
            appliedLength = desired
            shrinkStreak = 0
            return desired
        }
        if desired > appliedLength {
            appliedLength = desired
            shrinkStreak = 0
            return desired
        }
        if appliedLength - desired >= Self.shrinkThreshold {
            shrinkStreak += 1
            if shrinkStreak >= Self.shrinkConfirmationCount {
                appliedLength = desired
                shrinkStreak = 0
                return desired
            }
        } else {
            shrinkStreak = 0
        }
        return nil
    }
}

/// 通过 `NSStatusBarButton.image` 原生链路渲染状态栏内容：
/// - 纯单色态输出 `isTemplate = true` 模板图，交由系统接管深浅色与多屏非活跃变暗；
/// - 带彩色点缀（高温下划线 / 手动风扇 / 建议绿点）时输出按当前绘制外观自适应的动态图。
/// 读数图片与眼睛动画分别缓存，眼睛每帧只重绘自身。
@MainActor
final class MenuBarImageRenderer {
    var readings = MenuBarReadings() {
        didSet {
            templateLabel = nil
            coloredLabels.removeAll(keepingCapacity: true)
        }
    }
    var pose = TarsierEyeAnimator.Pose() {
        didSet {
            templateEye = nil
            coloredEyes.removeAll(keepingCapacity: true)
        }
    }
    var hasSuggestion = false

    private var templateLabel: NSImage?
    private var templateEye: NSImage?
    private var coloredLabels: [ColorScheme: NSImage] = [:]
    private var coloredEyes: [ColorScheme: NSImage] = [:]
    private var eyeWidth: CGFloat { MenuBarLayout.iconSize.width }

    var usesColorAccents: Bool {
        readings.hasColorAccent || hasSuggestion
    }

    private func render(_ view: some View, scheme: ColorScheme) -> NSImage? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return renderer.nsImage
    }

    private func templateLabelImage() -> NSImage? {
        guard readings.hasMetrics else { return nil }
        if let image = templateLabel { return image }
        let image = render(MenuBarStatusLabelView(readings: readings, isTemplate: true).padding(.vertical, 2), scheme: .light)
        templateLabel = image
        return image
    }

    private func templateEyeImage() -> NSImage? {
        guard readings.showIcon else { return nil }
        if let image = templateEye { return image }
        let image = render(TarsierMenuBarIcon(pose: pose, color: .black), scheme: .light)
        templateEye = image
        return image
    }

    private func coloredLabelImage(for scheme: ColorScheme) -> NSImage? {
        guard readings.hasMetrics else { return nil }
        if let image = coloredLabels[scheme] { return image }
        let image = render(MenuBarStatusLabelView(readings: readings).padding(.vertical, 2), scheme: scheme)
        coloredLabels[scheme] = image
        return image
    }

    private func coloredEyeImage(for scheme: ColorScheme) -> NSImage? {
        guard readings.showIcon else { return nil }
        if let image = coloredEyes[scheme] { return image }
        let image = render(TarsierMenuBarIcon(pose: pose), scheme: scheme)
        coloredEyes[scheme] = image
        return image
    }

    var contentWidth: CGFloat {
        let labelWidth: CGFloat
        if usesColorAccents {
            labelWidth = coloredLabelImage(for: .light)?.size.width ?? 0
        } else {
            labelWidth = templateLabelImage()?.size.width ?? 0
        }
        return labelWidth
            + (readings.showIcon ? eyeWidth : 0)
            + (readings.showIcon && labelWidth > 0 ? MenuBarLayout.iconToLabelSpacing : 0)
    }

    private func contentOriginX(for totalWidth: CGFloat, canvasWidth: CGFloat) -> CGFloat {
        let paddedWidth = totalWidth + MenuBarLayout.horizontalPadding * 2
        if canvasWidth > paddedWidth {
            return canvasWidth - MenuBarLayout.horizontalPadding - totalWidth
        }
        return MenuBarLayout.horizontalPadding
    }

    func eyeCenterX(in canvasWidth: CGFloat) -> CGFloat {
        contentOriginX(for: contentWidth, canvasWidth: canvasWidth) + eyeWidth * 0.5
    }

    func makeImage(canvasWidth: CGFloat) -> NSImage {
        let totalWidth = contentWidth
        let width = max(1, canvasWidth)
        let startX = contentOriginX(for: totalWidth, canvasWidth: width)
        let showIcon = readings.showIcon
        let eyeWidth = eyeWidth

        if !usesColorAccents {
            let eye = templateEyeImage()
            let label = templateLabelImage()
            let height = max(MenuBarLayout.canvasHeight, ceil(max(eye?.size.height ?? 0, label?.size.height ?? 0)))
            let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { dstRect in
                Self.drawComponents(
                    in: dstRect,
                    startX: startX,
                    showIcon: showIcon,
                    eyeWidth: eyeWidth,
                    eye: eye,
                    label: label,
                    hasSuggestion: false
                )
                return true
            }
            image.isTemplate = true
            return image
        }

        let lightEye = coloredEyeImage(for: .light)
        let darkEye = coloredEyeImage(for: .dark)
        let lightLabel = coloredLabelImage(for: .light)
        let darkLabel = coloredLabelImage(for: .dark)
        let hasSuggestion = hasSuggestion
        let height = max(MenuBarLayout.canvasHeight, ceil(max(lightEye?.size.height ?? 0, lightLabel?.size.height ?? 0)))

        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { dstRect in
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            Self.drawComponents(
                in: dstRect,
                startX: startX,
                showIcon: showIcon,
                eyeWidth: eyeWidth,
                eye: isDark ? darkEye : lightEye,
                label: isDark ? darkLabel : lightLabel,
                hasSuggestion: hasSuggestion
            )
            return true
        }
        image.isTemplate = false
        return image
    }

    private nonisolated static func drawComponents(
        in dstRect: NSRect,
        startX: CGFloat,
        showIcon: Bool,
        eyeWidth: CGFloat,
        eye: NSImage?,
        label: NSImage?,
        hasSuggestion: Bool
    ) {
        var x = startX
        func drawImage(_ image: NSImage) {
            let rect = NSRect(
                x: x,
                y: dstRect.midY - image.size.height / 2,
                width: image.size.width,
                height: image.size.height
            )
            image.draw(
                in: alignToBackingGrid(rect),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        }
        if showIcon {
            if let eye { drawImage(eye) }
            x += eyeWidth + MenuBarLayout.iconToLabelSpacing
        }
        if let label { drawImage(label) }
        if hasSuggestion {
            let dotSize = MenuBarLayout.suggestionDotSize
            let dotX = showIcon ? startX + eyeWidth - 3 : max(0, startX - 2)
            let dot = NSRect(x: dotX, y: 2, width: dotSize, height: dotSize)
            NSColor.systemGreen.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private nonisolated static func alignToBackingGrid(_ rect: NSRect, scale: CGFloat = 2) -> NSRect {
        let minX = (rect.minX * scale).rounded() / scale
        let minY = (rect.minY * scale).rounded() / scale
        let maxX = (rect.maxX * scale).rounded() / scale
        let maxY = (rect.maxY * scale).rounded() / scale
        return NSRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }
}

/// 透明悬停追踪层，不参与像素绘制，仅负责驱动眼睛跟随鼠标移动。
private final class MenuBarPointerTrackingView: NSView {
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

enum MenuBarMetricFormat {
    static func cpu(_ usage: Double) -> String {
        String(format: "%.0f%%", min(100, max(0, usage)))
    }

    static func memory(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 99.95 {
            return String(format: "%.0fG", gb)
        }
        if gb >= 1.0 {
            return String(format: "%.1fG", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 999.5 {
            return "1.0G"
        }
        return String(format: "%.0fM", max(0, mb))
    }

    static func network(_ bytesPerSec: Double) -> String {
        let bps = max(0, bytesPerSec)
        if bps >= 1_073_741_824.0 {
            let gb = bps / 1_073_741_824.0
            return gb >= 99.95 ? String(format: "↓%.0fG", gb) : String(format: "↓%.1fG", gb)
        }
        if bps >= 1_048_576.0 {
            let mb = bps / 1_048_576.0
            if mb >= 999.5 {
                return String(format: "↓%.1fG", bps / 1_073_741_824.0)
            }
            return mb >= 99.95 ? String(format: "↓%.0fM", mb) : String(format: "↓%.1fM", mb)
        }
        if bps >= 1024.0 {
            let kb = bps / 1024.0
            if kb >= 999.5 {
                return "↓1.0M"
            }
            return String(format: "↓%.0fK", kb)
        }
        return "↓0K"
    }

    static func battery(_ percentage: Int) -> String {
        "\(min(100, max(0, percentage)))%"
    }

    static func power(_ watts: Double) -> String {
        EnergyFormat.wattsCompact(watts)
    }
}

/// 只比较菜单栏实际显示的内容，进程、端口和隐藏指标变化无需更新状态栏。
struct MenuBarReadings: Equatable {
    struct LayoutSignature: Equatable {
        let showIcon: Bool
        let hasSparkline: Bool
        let hasCPU: Bool
        let hasTemperature: Bool
        let hasMemory: Bool
        let hasNetwork: Bool
        let hasBattery: Bool
        let hasPower: Bool
        let fanSlotCount: Int
    }

    var showIcon = false
    var sparkline: [Double]?
    var cpu: String?
    var temperature: MenuBarTemperatureView?
    var memory: String?
    var network: String?
    var battery: String?
    var batterySymbol: String?
    var power: String?
    var fans: [FanSensorMetrics] = []

    var hasMetrics: Bool {
        sparkline != nil || cpu != nil || temperature != nil || memory != nil || network != nil || battery != nil || power != nil || !fans.isEmpty
    }

    var hasColorAccent: Bool {
        temperature?.hasIndicator == true || fans.contains(where: \.isManualMode)
    }

    var layoutSignature: LayoutSignature {
        LayoutSignature(
            showIcon: showIcon,
            hasSparkline: sparkline != nil,
            hasCPU: cpu != nil,
            hasTemperature: temperature != nil,
            hasMemory: memory != nil,
            hasNetwork: network != nil,
            hasBattery: battery != nil,
            hasPower: power != nil,
            fanSlotCount: min(fans.count, 2)
        )
    }

    @MainActor
    var accessibilityLabel: String {
        let readings = ["Tarsier", cpu, temperature?.text, memory, network, battery, power].compactMap { $0 }
        return (readings + fans.prefix(2).map { "\(Int($0.currentRPM.rounded())) RPM" }).joined(separator: ", ")
    }

    init() {}

    init(
        showIcon: Bool = false,
        sparkline: [Double]? = nil,
        cpu: String? = nil,
        temperature: MenuBarTemperatureView? = nil,
        memory: String? = nil,
        network: String? = nil,
        battery: String? = nil,
        batterySymbol: String? = nil,
        power: String? = nil,
        fans: [FanSensorMetrics] = []
    ) {
        self.showIcon = showIcon
        self.sparkline = sparkline
        self.cpu = cpu
        self.temperature = temperature
        self.memory = memory
        self.network = network
        self.battery = battery
        self.batterySymbol = batterySymbol
        self.power = power
        self.fans = fans
    }

    @MainActor
    init(monitor: SystemMonitor, settings: AppSettings) {
        let systemPower = monitor.thermal.effectiveSystemPowerWatts
        showIcon = settings.effectiveShowMenuBarIcon(
            hasTemperature: monitor.cpu.temperatureC != nil,
            hasBattery: monitor.battery.isPresent,
            hasFans: monitor.thermal.hasFans,
            hasPower: systemPower != nil
        )
        if settings.showMenuBarSparkline { sparkline = Array(monitor.cpuHistory.suffix(18)) }
        if settings.showMenuBarCPU { cpu = MenuBarMetricFormat.cpu(monitor.cpu.totalUsage) }
        if settings.showMenuBarTemp, let temp = monitor.cpu.temperatureC {
            temperature = MenuBarTemperatureView(celsius: temp)
        }
        if settings.showMenuBarMemory { memory = MenuBarMetricFormat.memory(monitor.memory.usedBytes) }
        if settings.showMenuBarNetwork { network = MenuBarMetricFormat.network(monitor.network.downBytesPerSec) }
        if settings.showMenuBarBattery && monitor.battery.isPresent {
            battery = MenuBarMetricFormat.battery(monitor.battery.percentage)
            batterySymbol = TarsierSymbols.batterySymbol(
                percentage: monitor.battery.percentage,
                isCharging: monitor.battery.isCharging
            )
        }
        if settings.showMenuBarPower, let watts = systemPower {
            power = MenuBarMetricFormat.power(watts)
        }
        if settings.showMenuBarFan { fans = monitor.thermal.fans }
    }
}

struct MenuBarStatusLabelView: View {
    let readings: MenuBarReadings
    var isTemplate: Bool = false

    private var primaryColor: Color {
        isTemplate ? .black : .primary
    }

    var body: some View {
        HStack(spacing: MenuBarLayout.itemSpacing) {
            if let values = readings.sparkline {
                MiniMenuBarSparkline(values: values, foreground: primaryColor)
                    .frame(width: MenuBarLayout.sparklineSize.width, height: MenuBarLayout.sparklineSize.height)
            }

            if let cpu = readings.cpu {
                metricItem(symbol: "cpu") {
                    Text(cpu)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }

            if let temperature = readings.temperature {
                metricItem(symbol: "thermometer.medium", spacing: MenuBarLayout.metricIconSpacing + 0.5) {
                    if isTemplate {
                        temperature.content(foreground: .black)
                    } else {
                        temperature
                    }
                }
            }

            if let memory = readings.memory {
                metricItem(symbol: "memorychip") {
                    Text(memory)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }

            if let network = readings.network {
                let displayText = network.hasPrefix("↓") ? String(network.dropFirst()) : network
                metricItem(symbol: "arrow.down.circle", iconSize: MenuBarLayout.metricIconSize) {
                    Text(displayText)
                        .font(.system(size: MenuBarLayout.networkFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }

            if let battery = readings.battery {
                metricItem(
                    symbol: readings.batterySymbol ?? TarsierSymbols.batteryLevel,
                    iconSize: MenuBarLayout.batteryIconSize
                ) {
                    Text(battery)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }

            if let power = readings.power {
                metricItem(symbol: "bolt.fill") {
                    Text(power)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }

            if !readings.fans.isEmpty {
                MenuBarFanSpeedView(fans: readings.fans, isTemplate: isTemplate)
            }
        }
        .foregroundStyle(primaryColor)
        .fixedSize()
    }

    private func metricItem<Content: View>(
        symbol: String,
        iconSize: CGFloat = MenuBarLayout.metricIconSize,
        spacing: CGFloat = MenuBarLayout.metricIconSpacing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: spacing) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: MenuBarLayout.metricIconWeight))
                .foregroundStyle(primaryColor.opacity(MenuBarLayout.metricIconOpacity))
            content()
        }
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
    private let tracking: CGFloat

    var hasIndicator: Bool {
        indicator != nil
    }

    init(
        celsius: Double,
        fontSize: CGFloat = MenuBarLayout.metricFontSize,
        tracking: CGFloat = MenuBarLayout.textTracking
    ) {
        text = String(format: "%.0f°C", celsius)
        indicator = MenuBarStatus.temperatureIndicator(for: celsius)
        self.fontSize = fontSize
        self.tracking = tracking
    }

    var body: some View {
        content(foreground: .primary)
    }

    @ViewBuilder
    func content(foreground: Color) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
            .tracking(tracking)
            .foregroundStyle(foreground)
            .overlay(alignment: .bottom) {
                if let color = indicator {
                    Capsule()
                        .fill(color)
                        .frame(height: 1.75)
                        .offset(y: 1.75)
                }
            }
    }
}

struct MenuBarFanSpeedView: View {
    let fans: [FanSensorMetrics]
    var isTemplate: Bool = false

    private var primaryColor: Color {
        isTemplate ? .black : .primary
    }

    private var secondaryColor: Color {
        isTemplate ? .black.opacity(0.5) : .secondary
    }

    var body: some View {
        let hasManual = fans.contains(where: \.isManualMode)
        let anyRunning = fans.contains { $0.currentRPM >= 50 }
        let iconTint: Color = hasManual && !isTemplate
            ? TarsierPalette.warning
            : (anyRunning ? primaryColor.opacity(MenuBarLayout.metricIconOpacity) : secondaryColor)

        HStack(spacing: MenuBarLayout.fanSpacing) {
            Image(systemName: anyRunning ? "fanblades.fill" : "fanblades")
                .font(.system(size: MenuBarLayout.fanIconSize, weight: MenuBarLayout.metricIconWeight))
                .foregroundStyle(iconTint)
                .frame(width: MenuBarLayout.fanIconWidth, alignment: .center)

            VStack(alignment: .trailing, spacing: MenuBarLayout.fanLineSpacing) {
                if fans.count >= 2 {
                    fanLine(rpm: fans[0].currentRPM, isManual: fans[0].isManualMode)
                    fanLine(rpm: fans[1].currentRPM, isManual: fans[1].isManualMode)
                } else if let first = fans.first {
                    fanLine(rpm: first.currentRPM, isManual: first.isManualMode)
                    Text("RPM")
                        .font(.system(size: MenuBarLayout.fanUnitFontSize, weight: .regular))
                        .tracking(MenuBarLayout.fanTextTracking)
                        .foregroundStyle(primaryColor)
                        .lineLimit(1)
                }
            }
        }
    }

    private func fanLine(rpm: Double, isManual: Bool) -> some View {
        let rounded = Int(round(max(0, rpm)))
        return Text(verbatim: String(rounded))
            .font(.system(size: MenuBarLayout.fanRPMFontSize, weight: MenuBarLayout.fanRPMFontWeight).monospacedDigit())
            .tracking(MenuBarLayout.fanTextTracking)
            .foregroundStyle(primaryColor)
            .underline(isManual && !isTemplate, color: TarsierPalette.warning)
            .lineLimit(1)
    }
}

private struct MiniMenuBarSparkline: View {
    let values: [Double]
    var foreground: Color = .primary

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
            ctx.stroke(path, with: .color(foreground), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
    }
}
