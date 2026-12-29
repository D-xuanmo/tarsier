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
    private var isPopoverOpen = false
    private var isUpdatingReadings = false

    var onLeftClick: ((NSStatusBarButton?) -> Void)?
    var onOpenMainWindow: (() -> Void)?
    var onStatusItemLengthChange: (() -> Void)?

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
        isPopoverOpen = open
        eyeAnimator.setPopoverOpen(open)
    }

    func updateSize(force: Bool = false) {
        let monitor = SystemMonitor.shared
        let settings = AppSettings.shared
        let readings = MenuBarReadings(monitor: monitor, settings: settings)
        // @Published 会同步回调。将这次采样产生的眼睛变化与读数合成一张状态栏图片。
        isUpdatingReadings = true
        eyeAnimator.setActive(visible: readings.showIcon, animationsEnabled: settings.animateMenuBarIcon)
        eyeAnimator.updateMetrics(cpuUsage: monitor.cpu.totalUsage, isAlert: MenuBarStatus.isAlert(monitor.cpu))
        isUpdatingReadings = false

        guard force || readings != renderer.readings || statusItem.button?.image == nil else {
            handlePoseUpdate(eyeAnimator.pose)
            return
        }
        renderer.pose = eyeAnimator.pose
        renderer.readings = readings
        let hint = renderer.hasSuggestion ? L10n.t("，有能效建议", ", efficiency suggestion available") : ""
        statusItem.button?.setAccessibilityLabel(readings.accessibilityLabel + hint)
        let layoutSignature = readings.layoutSignature
        let desired = ceil(max(MenuBarLayout.minimumItemLength, renderer.contentWidth + MenuBarLayout.horizontalPadding * 2))
        if let updatedLength = widthStabilizer.resolveLength(
            desired: desired,
            layoutSignature: layoutSignature,
            force: force,
            allowShrink: !isPopoverOpen
        ) {
            statusItem.length = updatedLength
            onStatusItemLengthChange?()
        }
        refreshButtonImage(desiredWidth: desired)
    }

    var anchorButton: NSStatusBarButton? {
        statusItem.button
    }

    private func handlePoseUpdate(_ pose: TarsierEyeAnimator.Pose) {
        guard !isUpdatingReadings, pose != renderer.pose else { return }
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
    static let metricFontWeight: Font.Weight = .regular
    static let textTracking: CGFloat = -0.25
    static let networkArrowSize: CGFloat = 6.5
    static let networkArrowWidth: CGFloat = 6.5
    static let networkSpacing: CGFloat = 1.5
    static let networkLineSpacing: CGFloat = -1.0
    static let networkFontSize: CGFloat = 8
    static let networkFontWeight: Font.Weight = .medium
    static let networkTextTracking: CGFloat = -0.2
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
        force: Bool,
        allowShrink: Bool = true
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
        guard allowShrink else {
            shrinkStreak = 0
            return nil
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

/// 通过 `NSStatusBarButton.image` 原生链路与纯 CoreGraphics / AppKit 渲染状态栏内容：
/// - 彻底绕开 SwiftUI `ImageRenderer` / Metal / RenderBox，降低后台常驻 CPU 与内存占用；
/// - 纯单色态输出 `isTemplate = true` 模板图，交由系统接管深浅色与多屏非活跃变暗；
/// - 带彩色点缀（高温下划线 / 手动风扇 / 建议绿点）时在绘制回调内按当前外观惰性绘制单张图。
@MainActor
final class MenuBarImageRenderer {
    private struct SymbolKey: Hashable, Sendable {
        let name: String
        let pointSize: CGFloat
        let weightRaw: CGFloat
    }

    private enum TintKind: Hashable, Sendable {
        case templateIcon
        case templateSecondaryIcon
        case lightPrimaryIcon
        case darkPrimaryIcon
        case lightSecondaryIcon
        case darkSecondaryIcon
        case lightWarning
        case darkWarning

        var color: NSColor {
            switch self {
            case .templateIcon:
                return NSColor.black.withAlphaComponent(MenuBarLayout.metricIconOpacity)
            case .templateSecondaryIcon:
                return NSColor.black.withAlphaComponent(0.5)
            case .lightPrimaryIcon:
                return NSColor.black.withAlphaComponent(MenuBarLayout.metricIconOpacity)
            case .darkPrimaryIcon:
                return NSColor.white.withAlphaComponent(MenuBarLayout.metricIconOpacity)
            case .lightSecondaryIcon:
                return NSColor.black.withAlphaComponent(0.5)
            case .darkSecondaryIcon:
                return NSColor.white.withAlphaComponent(0.55)
            case .lightWarning:
                return NSColor(red: 0.82, green: 0.42, blue: 0.04, alpha: 1.0)
            case .darkWarning:
                return NSColor(red: 1.00, green: 0.72, blue: 0.30, alpha: 1.0)
            }
        }
    }

    private struct TintedSymbolKey: Hashable, Sendable {
        let symbol: SymbolKey
        let tint: TintKind
    }

    private enum StripSide: Hashable, Sendable {
        case leading
        case trailing
    }

    private enum StripAppearance: Hashable, Sendable {
        case template
        case light
        case dark
    }

    private struct StripKey: Hashable, Sendable {
        let side: StripSide
        let appearance: StripAppearance
        let height: CGFloat
    }

    private struct StripPalette {
        let textColor: NSColor
        let iconTint: TintKind
        let secondaryIconTint: TintKind
        let warningTint: TintKind
        let warningColor: NSColor
        let dangerColor: NSColor
        let isTemplate: Bool

        init(_ appearance: StripAppearance) {
            switch appearance {
            case .template:
                textColor = .black
                iconTint = .templateIcon
                secondaryIconTint = .templateSecondaryIcon
                warningTint = .templateIcon
                warningColor = .black
                dangerColor = .black
                isTemplate = true
            case .dark:
                textColor = .white
                iconTint = .darkPrimaryIcon
                secondaryIconTint = .darkSecondaryIcon
                warningTint = .darkWarning
                warningColor = TintKind.darkWarning.color
                dangerColor = NSColor(red: 1.00, green: 0.54, blue: 0.52, alpha: 1.0)
                isTemplate = false
            case .light:
                textColor = .black
                iconTint = .lightPrimaryIcon
                secondaryIconTint = .lightSecondaryIcon
                warningTint = .lightWarning
                warningColor = TintKind.lightWarning.color
                dangerColor = NSColor(red: 0.83, green: 0.17, blue: 0.17, alpha: 1.0)
                isTemplate = false
            }
        }
    }

    private enum MeasuredItem: Sendable {
        case sparkline(values: [Double], width: CGFloat, height: CGFloat)
        case scalar(symbol: SymbolKey, spacing: CGFloat, text: String, textSize: CGSize, underline: MenuBarTemperatureLevel?)
        case stackedNetwork(upArrow: SymbolKey, downArrow: SymbolKey, upload: String, uploadSize: CGSize, download: String, downloadSize: CGSize, width: CGFloat, height: CGFloat)
        case stackedFans(symbol: SymbolKey, anyRunning: Bool, hasManual: Bool, line1: String, line1Size: CGSize, line1Manual: Bool, line2: String, line2Size: CGSize, line2Manual: Bool, line2IsUnit: Bool, width: CGFloat, height: CGFloat)

        var width: CGFloat {
            switch self {
            case .sparkline(_, let width, _):
                return width
            case .scalar(let symbol, let spacing, _, let textSize, _):
                return MenuBarImageRenderer.symbolSize(for: symbol).width + spacing + textSize.width
            case .stackedNetwork(_, _, _, _, _, _, let width, _):
                return width
            case .stackedFans(_, _, _, _, _, _, _, _, _, _, let width, _):
                return width
            }
        }

        var height: CGFloat {
            switch self {
            case .sparkline(_, _, let height):
                return height
            case .scalar(let symbol, _, _, let textSize, _):
                return max(MenuBarImageRenderer.symbolSize(for: symbol).height, textSize.height)
            case .stackedNetwork(_, _, _, _, _, _, _, let height):
                return height
            case .stackedFans(_, _, _, _, _, _, _, _, _, _, _, let height):
                return height
            }
        }
    }

    private struct MeasuredGroup: Sendable {
        let items: [MeasuredItem]
        let width: CGFloat
        let height: CGFloat
    }

    /// 缓存已光栅化的左/右指标位图条，避免 24 FPS 眼睛动画帧重复排版文字与重绘 SF Symbol。
    private final class StripCache: @unchecked Sendable {
        static let horizontalBleed: CGFloat = 1

        let leading: MeasuredGroup
        let trailing: MeasuredGroup

        private let lock = NSLock()
        private var strips: [StripKey: NSImage] = [:]
        private var _rasterizeCount: Int = 0

        init(leading: MeasuredGroup, trailing: MeasuredGroup) {
            self.leading = leading
            self.trailing = trailing
        }

        var rasterizeCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _rasterizeCount
        }

        func stripImage(side: StripSide, appearance: StripAppearance, canvasHeight: CGFloat) -> NSImage? {
            let group = side == .leading ? leading : trailing
            guard !group.items.isEmpty, group.width > 0 else { return nil }

            let key = StripKey(side: side, appearance: appearance, height: canvasHeight)
            lock.lock()
            if let cached = strips[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let palette = StripPalette(appearance)
            let size = NSSize(width: group.width + Self.horizontalBleed * 2, height: canvasHeight)
            guard let rendered = MenuBarImageRenderer.rasterizeFlipped(size: size, draw: { cg, rect in
                MenuBarImageRenderer.drawGroup(
                    group,
                    atX: Self.horizontalBleed,
                    midY: rect.midY,
                    in: cg,
                    palette: palette
                )
            }) else {
                return nil
            }

            lock.lock()
            if let existing = strips[key] {
                lock.unlock()
                return existing
            }
            strips[key] = rendered
            _rasterizeCount += 1
            lock.unlock()
            return rendered
        }
    }

    nonisolated(unsafe) private static let metricFont = NSFont.monospacedDigitSystemFont(ofSize: MenuBarLayout.metricFontSize, weight: .regular)
    nonisolated(unsafe) private static let networkFont = NSFont.monospacedDigitSystemFont(ofSize: MenuBarLayout.networkFontSize, weight: .medium)
    nonisolated(unsafe) private static let fanRPMFont = NSFont.monospacedDigitSystemFont(ofSize: MenuBarLayout.fanRPMFontSize, weight: .medium)
    nonisolated(unsafe) private static let fanUnitFont = NSFont.systemFont(ofSize: MenuBarLayout.fanUnitFontSize, weight: .regular)

    nonisolated(unsafe) private static var baseSymbolCache: [SymbolKey: NSImage] = [:]
    nonisolated(unsafe) private static var tintedSymbolCache: [TintedSymbolKey: NSImage] = [:]
    nonisolated private static let symbolCacheLock = NSLock()

    var readings = MenuBarReadings() {
        didSet {
            cachedLeading = nil
            cachedTrailing = nil
            stripCache = nil
        }
    }
    var pose = TarsierEyeAnimator.Pose()
    var hasSuggestion = false

    private var cachedLeading: MeasuredGroup?
    private var cachedTrailing: MeasuredGroup?
    private var stripCache: StripCache?
    private var eyeWidth: CGFloat { MenuBarLayout.iconSize.width }

    var stripRasterizeCountForTesting: Int {
        stripCache?.rasterizeCount ?? 0
    }

    var usesColorAccents: Bool {
        readings.hasColorAccent || hasSuggestion
    }

    private nonisolated static func symbolImage(for key: SymbolKey) -> NSImage? {
        symbolCacheLock.lock()
        if let cached = baseSymbolCache[key] {
            symbolCacheLock.unlock()
            return cached
        }
        symbolCacheLock.unlock()

        let config = NSImage.SymbolConfiguration(pointSize: key.pointSize, weight: NSFont.Weight(rawValue: key.weightRaw))
        guard let image = NSImage(systemSymbolName: key.name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return nil
        }

        symbolCacheLock.lock()
        baseSymbolCache[key] = image
        symbolCacheLock.unlock()
        return image
    }

    private nonisolated static func symbolSize(for key: SymbolKey) -> CGSize {
        symbolImage(for: key)?.size ?? CGSize(width: key.pointSize, height: key.pointSize)
    }

    private nonisolated static func rasterizeFlipped(
        size: NSSize,
        scale: CGFloat = 2,
        draw: (CGContext, NSRect) -> Void
    ) -> NSImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let pxW = max(1, Int((size.width * scale).rounded(.up)))
        let pxH = max(1, Int((size.height * scale).rounded(.up)))
        let logicalSize = NSSize(width: CGFloat(pxW) / scale, height: CGFloat(pxH) / scale)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cg = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        cg.translateBy(x: 0, y: CGFloat(pxH))
        cg.scaleBy(x: scale, y: -scale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw(cg, NSRect(origin: .zero, size: logicalSize))
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = cg.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: logicalSize)
        image.isTemplate = false
        return image
    }

    private nonisolated static func tintedSymbol(for key: SymbolKey, tint: TintKind) -> NSImage? {
        let cacheKey = TintedSymbolKey(symbol: key, tint: tint)
        symbolCacheLock.lock()
        if let cached = tintedSymbolCache[cacheKey] {
            symbolCacheLock.unlock()
            return cached
        }
        symbolCacheLock.unlock()

        guard let base = symbolImage(for: key) else { return nil }
        let size = base.size
        guard size.width > 0, size.height > 0 else { return base }

        let scale: CGFloat = 2
        let pxW = max(1, Int((size.width * scale).rounded(.up)))
        let pxH = max(1, Int((size.height * scale).rounded(.up)))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cg = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return base
        }
        cg.scaleBy(x: scale, y: scale)

        let color = tint.color
        let rect = NSRect(origin: .zero, size: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        color.setFill()
        rect.fill(using: .sourceIn)
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = cg.makeImage() else { return base }
        let rendered = NSImage(cgImage: cgImage, size: size)
        rendered.isTemplate = false

        symbolCacheLock.lock()
        tintedSymbolCache[cacheKey] = rendered
        symbolCacheLock.unlock()
        return rendered
    }

    private nonisolated static func measureText(_ text: String, font: NSFont, tracking: CGFloat) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: tracking
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        return CGSize(width: ceil(size.width * 2) / 2, height: ceil(size.height * 2) / 2)
    }

    private func measureGroup(for displayItems: [MenuBarDisplayItem]) -> MeasuredGroup {
        guard !displayItems.isEmpty else {
            return MeasuredGroup(items: [], width: 0, height: 0)
        }
        var items: [MeasuredItem] = []
        items.reserveCapacity(displayItems.count)
        var totalWidth: CGFloat = 0
        var maxHeight: CGFloat = 0

        for item in displayItems {
            let measured: MeasuredItem?
            switch item {
            case .icon:
                measured = nil
            case .sparkline:
                if let values = readings.sparkline {
                    measured = .sparkline(
                        values: values,
                        width: MenuBarLayout.sparklineSize.width,
                        height: MenuBarLayout.sparklineSize.height
                    )
                } else {
                    measured = nil
                }
            case .cpu:
                if let cpu = readings.cpu {
                    let sym = SymbolKey(name: "cpu", pointSize: MenuBarLayout.metricIconSize, weightRaw: NSFont.Weight.regular.rawValue)
                    let size = Self.measureText(cpu, font: Self.metricFont, tracking: MenuBarLayout.textTracking)
                    measured = .scalar(symbol: sym, spacing: MenuBarLayout.metricIconSpacing, text: cpu, textSize: size, underline: nil)
                } else {
                    measured = nil
                }
            case .temp:
                if let temp = readings.temperature {
                    let sym = SymbolKey(name: "thermometer.medium", pointSize: MenuBarLayout.metricIconSize, weightRaw: NSFont.Weight.regular.rawValue)
                    let size = Self.measureText(temp.text, font: Self.metricFont, tracking: MenuBarLayout.textTracking)
                    measured = .scalar(symbol: sym, spacing: MenuBarLayout.metricIconSpacing + 0.5, text: temp.text, textSize: size, underline: temp.indicatorLevel)
                } else {
                    measured = nil
                }
            case .memory:
                if let mem = readings.memory {
                    let sym = SymbolKey(name: "memorychip", pointSize: MenuBarLayout.metricIconSize, weightRaw: NSFont.Weight.regular.rawValue)
                    let size = Self.measureText(mem, font: Self.metricFont, tracking: MenuBarLayout.textTracking)
                    measured = .scalar(symbol: sym, spacing: MenuBarLayout.metricIconSpacing, text: mem, textSize: size, underline: nil)
                } else {
                    measured = nil
                }
            case .network:
                if let net = readings.network {
                    let upArrow = SymbolKey(name: "arrow.up", pointSize: MenuBarLayout.networkArrowSize, weightRaw: NSFont.Weight.semibold.rawValue)
                    let downArrow = SymbolKey(name: "arrow.down", pointSize: MenuBarLayout.networkArrowSize, weightRaw: NSFont.Weight.semibold.rawValue)
                    let upSize = Self.measureText(net.upload, font: Self.networkFont, tracking: MenuBarLayout.networkTextTracking)
                    let downSize = Self.measureText(net.download, font: Self.networkFont, tracking: MenuBarLayout.networkTextTracking)
                    let textW = max(upSize.width, downSize.width)
                    let width = MenuBarLayout.networkArrowWidth + MenuBarLayout.networkSpacing + textW
                    let height = max(16, upSize.height + downSize.height + MenuBarLayout.networkLineSpacing)
                    measured = .stackedNetwork(
                        upArrow: upArrow,
                        downArrow: downArrow,
                        upload: net.upload,
                        uploadSize: upSize,
                        download: net.download,
                        downloadSize: downSize,
                        width: width,
                        height: height
                    )
                } else {
                    measured = nil
                }
            case .battery:
                if let bat = readings.battery {
                    let sym = SymbolKey(
                        name: readings.batterySymbol ?? TarsierSymbols.batteryLevel,
                        pointSize: MenuBarLayout.batteryIconSize,
                        weightRaw: NSFont.Weight.regular.rawValue
                    )
                    let size = Self.measureText(bat, font: Self.metricFont, tracking: MenuBarLayout.textTracking)
                    measured = .scalar(symbol: sym, spacing: MenuBarLayout.metricIconSpacing, text: bat, textSize: size, underline: nil)
                } else {
                    measured = nil
                }
            case .power:
                if let power = readings.power {
                    let sym = SymbolKey(name: "bolt.fill", pointSize: MenuBarLayout.metricIconSize, weightRaw: NSFont.Weight.regular.rawValue)
                    let size = Self.measureText(power, font: Self.metricFont, tracking: MenuBarLayout.textTracking)
                    measured = .scalar(symbol: sym, spacing: MenuBarLayout.metricIconSpacing, text: power, textSize: size, underline: nil)
                } else {
                    measured = nil
                }
            case .fan:
                if !readings.fans.isEmpty {
                    let hasManual = readings.fans.contains(where: \.isManualMode)
                    let anyRunning = readings.fans.contains { $0.currentRPM >= 50 }
                    let sym = SymbolKey(
                        name: anyRunning ? "fanblades.fill" : "fanblades",
                        pointSize: MenuBarLayout.fanIconSize,
                        weightRaw: NSFont.Weight.regular.rawValue
                    )
                    let line1 = String(Int(round(max(0, readings.fans[0].currentRPM))))
                    let line1Size = Self.measureText(line1, font: Self.fanRPMFont, tracking: MenuBarLayout.fanTextTracking)
                    let line2: String
                    let line2Size: CGSize
                    let line2Manual: Bool
                    let line2IsUnit: Bool
                    if readings.fans.count >= 2 {
                        line2 = String(Int(round(max(0, readings.fans[1].currentRPM))))
                        line2Size = Self.measureText(line2, font: Self.fanRPMFont, tracking: MenuBarLayout.fanTextTracking)
                        line2Manual = readings.fans[1].isManualMode
                        line2IsUnit = false
                    } else {
                        line2 = "RPM"
                        line2Size = Self.measureText(line2, font: Self.fanUnitFont, tracking: MenuBarLayout.fanTextTracking)
                        line2Manual = false
                        line2IsUnit = true
                    }
                    let textW = max(line1Size.width, line2Size.width)
                    let width = MenuBarLayout.fanIconWidth + MenuBarLayout.fanSpacing + textW
                    let height = max(16, line1Size.height + line2Size.height + MenuBarLayout.fanLineSpacing)
                    measured = .stackedFans(
                        symbol: sym,
                        anyRunning: anyRunning,
                        hasManual: hasManual,
                        line1: line1,
                        line1Size: line1Size,
                        line1Manual: readings.fans[0].isManualMode,
                        line2: line2,
                        line2Size: line2Size,
                        line2Manual: line2Manual,
                        line2IsUnit: line2IsUnit,
                        width: width,
                        height: height
                    )
                } else {
                    measured = nil
                }
            }
            if let measured {
                if !items.isEmpty { totalWidth += MenuBarLayout.itemSpacing }
                items.append(measured)
                totalWidth += measured.width
                maxHeight = max(maxHeight, measured.height)
            }
        }
        return MeasuredGroup(items: items, width: totalWidth, height: maxHeight)
    }

    private var leadingGroup: MeasuredGroup {
        if let cachedLeading { return cachedLeading }
        let group = measureGroup(for: readings.leadingMetricItems)
        cachedLeading = group
        return group
    }

    private var trailingGroup: MeasuredGroup {
        if let cachedTrailing { return cachedTrailing }
        let group = measureGroup(for: readings.trailingMetricItems)
        cachedTrailing = group
        return group
    }

    private func currentStripCache() -> StripCache {
        if let stripCache { return stripCache }
        let cache = StripCache(leading: leadingGroup, trailing: trailingGroup)
        stripCache = cache
        return cache
    }

    var contentWidth: CGFloat {
        let leadingW = leadingGroup.width
        let trailingW = trailingGroup.width
        var total = leadingW + trailingW
        if readings.showIcon {
            total += eyeWidth
            if leadingW > 0 { total += MenuBarLayout.iconToLabelSpacing }
            if trailingW > 0 { total += MenuBarLayout.iconToLabelSpacing }
        }
        return total
    }

    private func contentOriginX(for totalWidth: CGFloat, canvasWidth: CGFloat) -> CGFloat {
        let paddedWidth = totalWidth + MenuBarLayout.horizontalPadding * 2
        if canvasWidth > paddedWidth {
            return canvasWidth - MenuBarLayout.horizontalPadding - totalWidth
        }
        return MenuBarLayout.horizontalPadding
    }

    func eyeCenterX(in canvasWidth: CGFloat) -> CGFloat {
        let startX = contentOriginX(for: contentWidth, canvasWidth: canvasWidth)
        let leadingW = leadingGroup.width
        let eyeOriginX = startX + (leadingW > 0 ? leadingW + MenuBarLayout.iconToLabelSpacing : 0)
        return eyeOriginX + eyeWidth * 0.5
    }

    func makeImage(canvasWidth: CGFloat) -> NSImage {
        let cache = currentStripCache()
        let leading = cache.leading
        let trailing = cache.trailing
        let totalWidth = contentWidth
        let width = max(1, canvasWidth)
        let startX = contentOriginX(for: totalWidth, canvasWidth: width)
        let showIcon = readings.showIcon
        let eyeWidth = eyeWidth
        let pose = pose
        let isTemplate = !usesColorAccents
        let hasSuggestion = hasSuggestion
        let maxContentH = max(
            showIcon ? MenuBarLayout.iconSize.height : 0,
            max(leading.height, trailing.height)
        )
        let height = max(MenuBarLayout.canvasHeight, ceil(maxContentH + 2))
        let canvasSize = NSSize(width: width, height: height)

        if isTemplate, let bitmap = Self.rasterizeFlipped(size: canvasSize, draw: { cg, dstRect in
            Self.drawComposite(
                in: cg,
                dstRect: dstRect,
                appearance: .template,
                cache: cache,
                startX: startX,
                showIcon: showIcon,
                eyeWidth: eyeWidth,
                pose: pose,
                hasSuggestion: hasSuggestion
            )
        }) {
            bitmap.isTemplate = true
            return bitmap
        }

        let image = NSImage(size: canvasSize, flipped: true) { dstRect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            let appearance: StripAppearance
            if isTemplate {
                appearance = .template
            } else {
                appearance = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
            }
            Self.drawComposite(
                in: cg,
                dstRect: dstRect,
                appearance: appearance,
                cache: cache,
                startX: startX,
                showIcon: showIcon,
                eyeWidth: eyeWidth,
                pose: pose,
                hasSuggestion: hasSuggestion
            )
            return true
        }
        image.isTemplate = isTemplate
        return image
    }

    private nonisolated static func drawComposite(
        in cg: CGContext,
        dstRect: NSRect,
        appearance: StripAppearance,
        cache: StripCache,
        startX: CGFloat,
        showIcon: Bool,
        eyeWidth: CGFloat,
        pose: TarsierEyeAnimator.Pose,
        hasSuggestion: Bool
    ) {
        let palette = StripPalette(appearance)
        let leading = cache.leading
        let trailing = cache.trailing
        var x = startX

        if !leading.items.isEmpty {
            if let strip = cache.stripImage(side: .leading, appearance: appearance, canvasHeight: dstRect.height) {
                let rect = NSRect(
                    x: x - StripCache.horizontalBleed,
                    y: 0,
                    width: strip.size.width,
                    height: strip.size.height
                )
                strip.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
            x += leading.width
            if showIcon { x += MenuBarLayout.iconToLabelSpacing }
        }

        let eyeOriginX = x
        if showIcon {
            let eyeRect = alignToBackingGrid(NSRect(
                x: x,
                y: dstRect.midY - MenuBarLayout.iconSize.height / 2,
                width: eyeWidth,
                height: MenuBarLayout.iconSize.height
            ))
            TarsierMenuBarIcon.draw(in: cg, rect: eyeRect, pose: pose, color: palette.textColor.cgColor)
            x += eyeWidth
            if !trailing.items.isEmpty { x += MenuBarLayout.iconToLabelSpacing }
        }

        if !trailing.items.isEmpty {
            if let strip = cache.stripImage(side: .trailing, appearance: appearance, canvasHeight: dstRect.height) {
                let rect = NSRect(
                    x: x - StripCache.horizontalBleed,
                    y: 0,
                    width: strip.size.width,
                    height: strip.size.height
                )
                strip.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            }
        }

        if hasSuggestion {
            let dotSize = MenuBarLayout.suggestionDotSize
            let dotX = showIcon ? eyeOriginX + eyeWidth - 3 : max(0, startX - 2)
            let dotRect = CGRect(x: dotX, y: 2, width: dotSize, height: dotSize)
            cg.setFillColor(NSColor.systemGreen.cgColor)
            cg.fillEllipse(in: dotRect)
        }
    }

    private nonisolated static func drawGroup(
        _ group: MeasuredGroup,
        atX startX: CGFloat,
        midY: CGFloat,
        in cg: CGContext,
        palette: StripPalette
    ) {
        let textColor = palette.textColor
        let iconTint = palette.iconTint
        let secondaryIconTint = palette.secondaryIconTint
        let warningTint = palette.warningTint
        let warningColor = palette.warningColor
        let dangerColor = palette.dangerColor
        let isTemplate = palette.isTemplate
        var x = startX
        for (idx, item) in group.items.enumerated() {
            if idx > 0 { x += MenuBarLayout.itemSpacing }
            switch item {
            case .sparkline(let values, let width, let height):
                guard values.count >= 2 else { break }
                let originY = midY - height * 0.5
                let stepX = width / CGFloat(values.count - 1)
                cg.saveGState()
                cg.setStrokeColor(textColor.cgColor)
                cg.setLineWidth(1.25)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.beginPath()
                for (i, v) in values.enumerated() {
                    let px = x + CGFloat(i) * stepX
                    let py = originY + height - CGFloat(min(100, max(0, v)) / 100.0) * (height - 2) - 1
                    if i == 0 { cg.move(to: CGPoint(x: px, y: py)) }
                    else { cg.addLine(to: CGPoint(x: px, y: py)) }
                }
                cg.strokePath()
                cg.restoreGState()

            case .scalar(let symbol, let spacing, let text, let textSize, let underline):
                var cursorX = x
                if let img = tintedSymbol(for: symbol, tint: iconTint) {
                    let rect = alignToBackingGrid(NSRect(
                        x: cursorX,
                        y: midY - img.size.height * 0.5,
                        width: img.size.width,
                        height: img.size.height
                    ))
                    img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                    cursorX += img.size.width + spacing
                } else {
                    cursorX += symbolSize(for: symbol).width + spacing
                }
                let textY = midY - textSize.height * 0.5
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: metricFont,
                    .kern: MenuBarLayout.textTracking,
                    .foregroundColor: textColor
                ]
                (text as NSString).draw(at: NSPoint(x: cursorX, y: textY), withAttributes: attrs)
                if !isTemplate, let underline {
                    let color = underline == .danger ? dangerColor : warningColor
                    let barRect = CGRect(x: cursorX, y: textY + textSize.height - 0.5, width: max(2, textSize.width), height: 1.75)
                    let path = CGPath(roundedRect: barRect, cornerWidth: 0.875, cornerHeight: 0.875, transform: nil)
                    cg.setFillColor(color.cgColor)
                    cg.addPath(path)
                    cg.fillPath()
                }

            case .stackedNetwork(let upArrow, let downArrow, let upload, let uploadSize, let download, let downloadSize, let width, _):
                let blockH = uploadSize.height + downloadSize.height + MenuBarLayout.networkLineSpacing
                let topY = midY - blockH * 0.5
                let textRight = x + width
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: networkFont,
                    .kern: MenuBarLayout.networkTextTracking,
                    .foregroundColor: textColor
                ]
                if let img = tintedSymbol(for: upArrow, tint: iconTint) {
                    let rect = alignToBackingGrid(NSRect(
                        x: x + (MenuBarLayout.networkArrowWidth - img.size.width) * 0.5,
                        y: topY + (uploadSize.height - img.size.height) * 0.5,
                        width: img.size.width,
                        height: img.size.height
                    ))
                    img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
                (upload as NSString).draw(at: NSPoint(x: textRight - uploadSize.width, y: topY), withAttributes: attrs)

                let row2Y = topY + uploadSize.height + MenuBarLayout.networkLineSpacing
                if let img = tintedSymbol(for: downArrow, tint: iconTint) {
                    let rect = alignToBackingGrid(NSRect(
                        x: x + (MenuBarLayout.networkArrowWidth - img.size.width) * 0.5,
                        y: row2Y + (downloadSize.height - img.size.height) * 0.5,
                        width: img.size.width,
                        height: img.size.height
                    ))
                    img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
                (download as NSString).draw(at: NSPoint(x: textRight - downloadSize.width, y: row2Y), withAttributes: attrs)

            case .stackedFans(let symbol, let anyRunning, let hasManual, let line1, let line1Size, let line1Manual, let line2, let line2Size, let line2Manual, let line2IsUnit, let width, _):
                let chosenTint: TintKind = (hasManual && !isTemplate)
                    ? warningTint
                    : (anyRunning ? iconTint : secondaryIconTint)
                if let img = tintedSymbol(for: symbol, tint: chosenTint) {
                    let rect = alignToBackingGrid(NSRect(
                        x: x + (MenuBarLayout.fanIconWidth - img.size.width) * 0.5,
                        y: midY - img.size.height * 0.5,
                        width: img.size.width,
                        height: img.size.height
                    ))
                    img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                }
                let blockH = line1Size.height + line2Size.height + MenuBarLayout.fanLineSpacing
                let topY = midY - blockH * 0.5
                let textRight = x + width
                var rpmAttrs: [NSAttributedString.Key: Any] = [
                    .font: fanRPMFont,
                    .kern: MenuBarLayout.fanTextTracking,
                    .foregroundColor: textColor
                ]
                if line1Manual && !isTemplate {
                    rpmAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    rpmAttrs[.underlineColor] = warningColor
                }
                let line1X = textRight - line1Size.width
                (line1 as NSString).draw(at: NSPoint(x: line1X, y: topY), withAttributes: rpmAttrs)

                let row2Y = topY + line1Size.height + MenuBarLayout.fanLineSpacing
                let line2X = textRight - line2Size.width
                var row2Attrs: [NSAttributedString.Key: Any] = [
                    .font: line2IsUnit ? fanUnitFont : fanRPMFont,
                    .kern: MenuBarLayout.fanTextTracking,
                    .foregroundColor: textColor
                ]
                if line2Manual && !isTemplate {
                    row2Attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    row2Attrs[.underlineColor] = warningColor
                }
                (line2 as NSString).draw(at: NSPoint(x: line2X, y: row2Y), withAttributes: row2Attrs)
            }
            x += item.width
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

    static func networkRate(_ bytesPerSec: Double) -> String {
        let bps = max(0, bytesPerSec)
        if bps >= 1_073_741_824.0 {
            let gb = bps / 1_073_741_824.0
            return gb >= 99.95 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
        }
        if bps >= 1_048_576.0 {
            let mb = bps / 1_048_576.0
            if mb >= 999.5 {
                return String(format: "%.1fG", bps / 1_073_741_824.0)
            }
            return mb >= 99.95 ? String(format: "%.0fM", mb) : String(format: "%.1fM", mb)
        }
        if bps >= 1024.0 {
            let kb = bps / 1024.0
            if kb >= 999.5 {
                return "1.0M"
            }
            return String(format: "%.0fK", kb)
        }
        return "0K"
    }

    static func network(upBytesPerSec: Double, downBytesPerSec: Double) -> MenuBarNetworkReading {
        MenuBarNetworkReading(
            upload: networkRate(upBytesPerSec),
            download: networkRate(downBytesPerSec)
        )
    }

    static func battery(_ percentage: Int) -> String {
        "\(min(100, max(0, percentage)))%"
    }

    static func power(_ watts: Double) -> String {
        EnergyFormat.wattsCompact(watts)
    }
}

struct MenuBarNetworkReading: Equatable {
    let upload: String
    let download: String

    var accessibilityLabel: String {
        "↑\(upload), ↓\(download)"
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
        let itemOrder: [MenuBarDisplayItem]
    }

    var showIcon = false
    var sparkline: [Double]?
    var cpu: String?
    var temperature: MenuBarTemperatureView?
    var memory: String?
    var network: MenuBarNetworkReading?
    var battery: String?
    var batterySymbol: String?
    var power: String?
    var fans: [FanSensorMetrics] = []
    var itemOrder: [MenuBarDisplayItem] = MenuBarDisplayItem.defaultOrder

    var hasMetrics: Bool {
        sparkline != nil || cpu != nil || temperature != nil || memory != nil || network != nil || battery != nil || power != nil || !fans.isEmpty
    }

    func hasValue(for item: MenuBarDisplayItem) -> Bool {
        switch item {
        case .icon: return showIcon
        case .sparkline: return sparkline != nil
        case .cpu: return cpu != nil
        case .temp: return temperature != nil
        case .memory: return memory != nil
        case .network: return network != nil
        case .battery: return battery != nil
        case .power: return power != nil
        case .fan: return !fans.isEmpty
        }
    }

    /// 排在眼睛图标左侧的可见指标（若未显示眼睛图标，则全部指标归入此处）
    var leadingMetricItems: [MenuBarDisplayItem] {
        let order = MenuBarDisplayItem.sanitized(itemOrder)
        guard showIcon, let iconIdx = order.firstIndex(of: .icon) else {
            return order.filter { $0 != .icon && hasValue(for: $0) }
        }
        return order[..<iconIdx].filter { hasValue(for: $0) }
    }

    /// 排在眼睛图标右侧的可见指标
    var trailingMetricItems: [MenuBarDisplayItem] {
        guard showIcon else { return [] }
        let order = MenuBarDisplayItem.sanitized(itemOrder)
        guard let iconIdx = order.firstIndex(of: .icon) else { return [] }
        let nextIdx = order.index(after: iconIdx)
        guard nextIdx < order.endIndex else { return [] }
        return order[nextIdx...].filter { hasValue(for: $0) }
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
            fanSlotCount: min(fans.count, 2),
            itemOrder: MenuBarDisplayItem.sanitized(itemOrder)
        )
    }

    @MainActor
    var accessibilityLabel: String {
        var parts: [String] = ["Tarsier"]
        for item in MenuBarDisplayItem.sanitized(itemOrder) {
            switch item {
            case .icon, .sparkline: break
            case .cpu: if let cpu { parts.append(cpu) }
            case .temp: if let t = temperature?.text { parts.append(t) }
            case .memory: if let memory { parts.append(memory) }
            case .network: if let net = network?.accessibilityLabel { parts.append(net) }
            case .battery: if let battery { parts.append(battery) }
            case .power: if let power { parts.append(power) }
            case .fan: parts.append(contentsOf: fans.prefix(2).map { "\(Int($0.currentRPM.rounded())) RPM" })
            }
        }
        return parts.joined(separator: ", ")
    }

    init() {}

    init(
        showIcon: Bool = false,
        sparkline: [Double]? = nil,
        cpu: String? = nil,
        temperature: MenuBarTemperatureView? = nil,
        memory: String? = nil,
        network: MenuBarNetworkReading? = nil,
        battery: String? = nil,
        batterySymbol: String? = nil,
        power: String? = nil,
        fans: [FanSensorMetrics] = [],
        itemOrder: [MenuBarDisplayItem] = MenuBarDisplayItem.defaultOrder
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
        self.itemOrder = MenuBarDisplayItem.sanitized(itemOrder)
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
        if settings.showMenuBarNetwork {
            network = MenuBarMetricFormat.network(
                upBytesPerSec: monitor.network.upBytesPerSec,
                downBytesPerSec: monitor.network.downBytesPerSec
            )
        }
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
        itemOrder = MenuBarDisplayItem.sanitized(settings.menuBarItemOrder)
    }
}

struct MenuBarStatusLabelView: View {
    let readings: MenuBarReadings
    var items: [MenuBarDisplayItem]? = nil
    var isTemplate: Bool = false

    private var primaryColor: Color {
        isTemplate ? .black : .primary
    }

    private var orderedMetricItems: [MenuBarDisplayItem] {
        let source = items ?? MenuBarDisplayItem.sanitized(readings.itemOrder)
        return source.filter { $0 != .icon && readings.hasValue(for: $0) }
    }

    var body: some View {
        HStack(spacing: MenuBarLayout.itemSpacing) {
            ForEach(orderedMetricItems) { item in
                metricView(for: item)
            }
        }
        .foregroundStyle(primaryColor)
        .fixedSize()
    }

    @ViewBuilder
    private func metricView(for item: MenuBarDisplayItem) -> some View {
        switch item {
        case .icon:
            EmptyView()
        case .sparkline:
            if let values = readings.sparkline {
                MiniMenuBarSparkline(values: values, foreground: primaryColor)
                    .frame(width: MenuBarLayout.sparklineSize.width, height: MenuBarLayout.sparklineSize.height)
            }
        case .cpu:
            if let cpu = readings.cpu {
                metricItem(symbol: "cpu") {
                    Text(cpu)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }
        case .temp:
            if let temperature = readings.temperature {
                metricItem(symbol: "thermometer.medium", spacing: MenuBarLayout.metricIconSpacing + 0.5) {
                    if isTemplate {
                        temperature.content(foreground: .black)
                    } else {
                        temperature
                    }
                }
            }
        case .memory:
            if let memory = readings.memory {
                metricItem(symbol: "memorychip") {
                    Text(memory)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }
        case .network:
            if let network = readings.network {
                MenuBarNetworkSpeedView(network: network, isTemplate: isTemplate)
            }
        case .battery:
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
        case .power:
            if let power = readings.power {
                metricItem(symbol: "bolt.fill") {
                    Text(power)
                        .font(.system(size: MenuBarLayout.metricFontSize, weight: MenuBarLayout.metricFontWeight).monospacedDigit())
                        .tracking(MenuBarLayout.textTracking)
                        .lineLimit(1)
                }
            }
        case .fan:
            if !readings.fans.isEmpty {
                MenuBarFanSpeedView(fans: readings.fans, isTemplate: isTemplate)
            }
        }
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

enum MenuBarTemperatureLevel: Equatable {
    case warning
    case danger
}

enum MenuBarStatus {
    private static let hotTemperatureC = 82.0

    static func isAlert(_ cpu: CPUMetrics) -> Bool {
        cpu.totalUsage >= 85 || (cpu.temperatureC ?? 0) >= hotTemperatureC
    }

    static func temperatureLevel(for celsius: Double) -> MenuBarTemperatureLevel? {
        if celsius >= hotTemperatureC { return .danger }
        if celsius >= 68 { return .warning }
        return nil
    }

    static func temperatureIndicator(for celsius: Double) -> Color? {
        switch temperatureLevel(for: celsius) {
        case .danger: return TarsierPalette.danger
        case .warning: return TarsierPalette.warning
        case nil: return nil
        }
    }
}

struct MenuBarTemperatureView: View, Equatable {
    let text: String
    let indicatorLevel: MenuBarTemperatureLevel?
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
        indicatorLevel = MenuBarStatus.temperatureLevel(for: celsius)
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

struct MenuBarNetworkSpeedView: View {
    let network: MenuBarNetworkReading
    var isTemplate: Bool = false

    private var primaryColor: Color {
        isTemplate ? .black : .primary
    }

    var body: some View {
        Grid(
            alignment: .trailing,
            horizontalSpacing: MenuBarLayout.networkSpacing,
            verticalSpacing: MenuBarLayout.networkLineSpacing
        ) {
            speedRow(symbol: "arrow.up", text: network.upload)
            speedRow(symbol: "arrow.down", text: network.download)
        }
    }

    private func speedRow(symbol: String, text: String) -> some View {
        GridRow {
            Image(systemName: symbol)
                .font(.system(size: MenuBarLayout.networkArrowSize, weight: .semibold))
                .foregroundStyle(primaryColor.opacity(MenuBarLayout.metricIconOpacity))
                .frame(width: MenuBarLayout.networkArrowWidth, alignment: .center)
                .gridColumnAlignment(.center)

            Text(verbatim: text)
                .font(.system(size: MenuBarLayout.networkFontSize, weight: MenuBarLayout.networkFontWeight).monospacedDigit())
                .tracking(MenuBarLayout.networkTextTracking)
                .foregroundStyle(primaryColor)
                .lineLimit(1)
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
