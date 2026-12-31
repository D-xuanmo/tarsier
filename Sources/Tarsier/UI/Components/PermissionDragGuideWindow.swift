import AppKit
import CoreGraphics
import SwiftUI
import TarsierFanCore

/// 权限引导浮窗坐标计算纯函数（抽离便于单元测试，兼容多显示器与 CoreGraphics/AppKit 坐标系换算）
enum PermissionDragGuideLayout {
    static let cardWidth: CGFloat = 436
    static let shadowPadding: CGFloat = 24
    static let defaultSidebarWidth: CGFloat = 212
    static let settingsFooterHeight: CGFloat = 48

    /// 将 CoreGraphics 左上角原点坐标（主屏顶边向下）转换为 AppKit 左下角原点坐标
    static func convertCGWindowRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> NSRect {
        let nsY = primaryScreenHeight - cgRect.origin.y - cgRect.size.height
        return NSRect(x: cgRect.origin.x, y: nsY, width: cgRect.size.width, height: cgRect.size.height)
    }

    /// 计算引导浮窗（含外围阴影留白）的 AppKit frame origin，使其贴合在系统设置窗口底部列表上方
    static func calculatePanelOrigin(
        settingsWindowRect: NSRect?,
        visibleScreenFrame: NSRect,
        panelSize: NSSize
    ) -> NSPoint {
        let cardW = panelSize.width - shadowPadding * 2
        let cardH = panelSize.height - shadowPadding * 2

        let rawCardOrigin: NSPoint
        if let settings = settingsWindowRect, settings.width > 120, settings.height > 120 {
            let cardX: CGFloat
            if settings.width >= 580 {
                // 系统设置右侧详情列表区域水平居中
                let detailMinX = settings.minX + defaultSidebarWidth
                let detailWidth = settings.width - defaultSidebarWidth
                cardX = detailMinX + (detailWidth - cardW) / 2.0
            } else {
                cardX = settings.midX - cardW / 2.0
            }
            // 连同浮窗的透明边缘一起避开列表下方的「+」「−」按钮。
            let cardY = settings.minY + settingsFooterHeight + shadowPadding
            rawCardOrigin = NSPoint(x: cardX, y: cardY)
        } else {
            // 找不到系统设置窗口时退回屏幕中下方
            let cardX = visibleScreenFrame.midX - cardW / 2.0
            let cardY = visibleScreenFrame.minY + max(84, visibleScreenFrame.height * 0.14)
            rawCardOrigin = NSPoint(x: cardX, y: cardY)
        }

        let minCardX = visibleScreenFrame.minX + 12
        let maxCardX = max(minCardX, visibleScreenFrame.maxX - cardW - 12)
        let minCardY = visibleScreenFrame.minY + 12
        let maxCardY = max(minCardY, visibleScreenFrame.maxY - cardH - 12)

        let clampedCardX = min(max(rawCardOrigin.x, minCardX), maxCardX)
        let clampedCardY = min(max(rawCardOrigin.y, minCardY), maxCardY)

        return NSPoint(x: clampedCardX - shadowPadding, y: clampedCardY - shadowPadding)
    }
}

/// 系统设置联动权限拖拽引导浮窗控制器：
/// 在打开 macOS「系统设置 → 隐私与安全性」对应权限页时，于系统设置底部贴合显示置顶不抢焦点的毛玻璃引导卡，
/// 支持将当前 Tarsier.app 直接拖入上方列表，并统一衔接实时授权检测、重启生效与重置旧 TCC 记录。
@MainActor
final class PermissionDragGuideWindowController {
    static let shared = PermissionDragGuideWindowController()

    @MainActor
    final class GuideModel: ObservableObject {
        enum DragState {
            case ready, dragging, notAccepted, dropped
        }

        @Published private(set) var kind: SystemPermissionKind = .fullDiskAccess
        @Published var dragState: DragState = .ready
        @Published var isGrantedBannerVisible: Bool = false
        @Published var statusNote: String? = nil
        private var helperURL: URL?

        func prepare(for kind: SystemPermissionKind) {
            self.kind = kind
            helperURL = kind.usesKeyLockHelper ? KeyLockHelperManager.shared.ensureInstalled() : nil
            dragState = .ready
            isGrantedBannerVisible = false
            statusNote = nil
        }

        var needsRelaunchCue: Bool {
            kind.requiresAppRelaunchAfterGrant && helperURL == nil
        }

        func beginDrag() {
            statusNote = nil
            dragState = .dragging
        }

        func endDrag(_ operation: NSDragOperation) {
            guard dragState == .dragging else { return }
            // AppKit 只报告拖放结果，无法据此判断接收方或系统开关状态。
            dragState = operation.isEmpty ? .notAccepted : .dropped
        }

        var dragHint: String {
            switch dragState {
            case .ready, .dragging:
                return needsRelaunchCue
                    ? L10n.t("未列出时，向上拖入或点「+」添加。已开启可直接重启。", "Drag up or click + to add the app. If already enabled, just relaunch.")
                    : L10n.t("未列出时，向上拖入或点「+」添加。", "If the app is missing, drag it up or click + to add it.")
            case .notAccepted:
                return needsRelaunchCue
                    ? L10n.t("拖放未完成。未列出请点「+」添加，已开启可直接重启。", "Drop incomplete. Click + if missing, or relaunch if already enabled.")
                    : L10n.t("拖放未完成。未列出请点「+」添加。", "Drop incomplete. Click + if the app is missing.")
            case .dropped:
                return needsRelaunchCue
                    ? L10n.t("请确认开关已打开再重启。未列出请点「+」添加。", "Check the switch before relaunching. Click + if the app is missing.")
                    : L10n.t("请确认开关已打开。未列出请点「+」添加。", "Check the switch. Click + if the app is missing.")
            }
        }

        var appBundleURL: URL {
            (helperURL ?? Bundle.main.bundleURL).standardizedFileURL
        }

        var isAppBundle: Bool {
            appBundleURL.pathExtension == "app"
        }

        var appDisplayName: String {
            if helperURL != nil {
                return L10n.t(KeyLockProtocol.displayNameZh, KeyLockProtocol.displayNameEn)
            }
            return (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? "Tarsier"
        }
    }

    private let model = GuideModel()
    private var panel: NSPanel?
    private var pollTimer: Timer?
    private var moveObserver: NSObjectProtocol?
    private var isProgrammaticMove: Bool = false
    private var userManuallyMovedPanel: Bool = false
    private var sawSystemSettingsWindow: Bool = false
    private var missingSettingsTicks: Int = 0
    private var lastSettingsRect: NSRect? = nil
    private var autoDismissWorkItem: DispatchWorkItem?

    private static let panelWidth: CGFloat = PermissionDragGuideLayout.cardWidth + PermissionDragGuideLayout.shadowPadding * 2
    private static let panelHeight: CGFloat = 236

    private init() {}

    func show(for kind: SystemPermissionKind) {
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil

        model.prepare(for: kind)
        userManuallyMovedPanel = false
        sawSystemSettingsWindow = false
        missingSettingsTicks = 0
        lastSettingsRect = nil

        if panel == nil {
            createPanel()
        } else {
            panel?.appearance = AppSettings.shared.resolvedNSAppearance
        }

        repositionRelativeToSystemSettings(force: true)
        panel?.orderFrontRegardless()
        startPolling()

        // 系统设置首次冷启动可能慢于 openURL，补几次轻量贴合确保自动落位并保持置顶
        for delay in [0.25, 0.6, 1.1] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.panel != nil, !self.userManuallyMovedPanel, self.model.dragState != .dragging else { return }
                self.repositionRelativeToSystemSettings(force: false)
                self.panel?.orderFrontRegardless()
            }
        }
    }

    func close() {
        autoDismissWorkItem?.cancel()
        autoDismissWorkItem = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if let obs = moveObserver {
            NotificationCenter.default.removeObserver(obs)
            moveObserver = nil
        }
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil
        lastSettingsRect = nil
        sawSystemSettingsWindow = false
        missingSettingsTicks = 0
        userManuallyMovedPanel = false
    }

    private func createPanel() {
        let contentView = PermissionDragGuideContentView(
            model: model,
            permissions: SystemPermissionCenter.shared,
            onClose: { [weak self] in self?.close() },
            onDragStarted: { [weak self] in
                self?.model.beginDrag()
            },
            onDragEnded: { [weak self] operation in
                guard let self else { return }
                self.model.endDrag(operation)
                if self.model.kind.usesKeyLockHelper {
                    KeyLockHelperManager.shared.requestProbe(force: true)
                }
                self.handlePollTick()
            },
            onResetTCC: { [weak self] in
                guard let self else { return }
                let targetKind = self.model.kind
                SystemPermissionCenter.shared.resetRecord(for: targetKind, showGuide: false) { [weak self] ok in
                    guard let self, self.model.kind == targetKind else { return }
                    self.model.dragState = .ready
                    self.model.statusNote = ok ? targetKind.localizedResetSuccessMessage : targetKind.localizedResetFallbackMessage
                    self.repositionRelativeToSystemSettings(force: true)
                    self.panel?.orderFrontRegardless()
                }
            },
            onRelaunch: { [weak self] in
                guard let self else { return }
                if !SystemPermissionCenter.shared.relaunchApplication() {
                    self.model.statusNote = L10n.t(
                        "请从菜单栏彻底退出 Tarsier 后重新打开以使权限生效",
                        "Quit Tarsier completely from the menu bar and reopen it to apply"
                    )
                }
            },
            onRevealInFinder: { [weak self] in
                guard let self else { return }
                NSWorkspace.shared.activateFileViewerSelecting([self.model.appBundleURL])
            }
        )

        let panelSize = NSSize(width: Self.panelWidth, height: Self.panelHeight)
        let hosting = NSHostingController(rootView: contentView)
        hosting.sizingOptions = []
        hosting.view.frame = NSRect(origin: .zero, size: panelSize)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.contentViewController = hosting
        p.setContentSize(panelSize)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.appearance = AppSettings.shared.resolvedNSAppearance

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: p,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isProgrammaticMove else { return }
                self.userManuallyMovedPanel = true
            }
        }

        panel = p
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handlePollTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func handlePollTick() {
        guard panel != nil else {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }

        // 拖放期间保留原生拖拽源，不移动浮窗或用成功提示替换拖拽条。
        guard model.dragState != .dragging else { return }
        // 1. 实时刷新当前目标权限状态，已授权时展示绿勾并自动收起
        let kind = model.kind
        SystemPermissionCenter.shared.refresh(kind)
        if SystemPermissionCenter.shared.status(for: kind) == .granted {
            if !model.isGrantedBannerVisible {
                model.isGrantedBannerVisible = true
                let work = DispatchWorkItem { [weak self] in
                    self?.close()
                }
                autoDismissWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
            }
            return
        }

        if model.isGrantedBannerVisible {
            autoDismissWorkItem?.cancel()
            autoDismissWorkItem = nil
            model.isGrantedBannerVisible = false
        }

        // 2. 跟踪系统设置窗口位置，若用户关闭系统设置则自动收起浮层
        if let rect = findSystemSettingsWindowRect() {
            sawSystemSettingsWindow = true
            missingSettingsTicks = 0
            if !userManuallyMovedPanel {
                let changed = lastSettingsRect.map {
                    abs($0.minX - rect.minX) > 2 || abs($0.minY - rect.minY) > 2 || abs($0.width - rect.width) > 2
                } ?? true
                if changed {
                    reposition(toSettingsRect: rect)
                }
            }
        } else if sawSystemSettingsWindow {
            missingSettingsTicks += 1
            // 系统设置关闭超过 ~1.8 秒后自动收起，避免浮层孤立残留在桌面上
            if missingSettingsTicks >= 4 {
                close()
            }
        }
    }

    private func repositionRelativeToSystemSettings(force: Bool) {
        let rect = findSystemSettingsWindowRect()
        if let rect {
            sawSystemSettingsWindow = true
            reposition(toSettingsRect: rect)
        } else if force {
            reposition(toSettingsRect: nil)
        }
    }

    private func reposition(toSettingsRect settingsRect: NSRect?) {
        guard let panel else { return }
        lastSettingsRect = settingsRect

        let targetScreen: NSScreen = {
            if let settingsRect {
                let center = NSPoint(x: settingsRect.midX, y: settingsRect.midY)
                if let matched = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                    return matched
                }
            }
            return NSScreen.main ?? NSScreen.screens.first!
        }()

        let origin = PermissionDragGuideLayout.calculatePanelOrigin(
            settingsWindowRect: settingsRect,
            visibleScreenFrame: targetScreen.visibleFrame,
            panelSize: panel.frame.size
        )

        isProgrammaticMove = true
        panel.setFrameOrigin(origin)
        isProgrammaticMove = false
    }

    /// 通过 `CGWindowListCopyWindowInfo` 查找系统设置主窗口坐标（仅读 PID 与 Bounds，无需录屏权限）
    private func findSystemSettingsWindowRect() -> NSRect? {
        let settingsApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        let settingsPIDs = Set(settingsApps.map(\.processIdentifier))
        guard !settingsPIDs.isEmpty else { return nil }

        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        guard let primaryHeight = NSScreen.screens.first?.frame.height, primaryHeight > 0 else {
            return nil
        }

        var bestRect: NSRect? = nil
        var bestArea: CGFloat = 0

        for info in infoList {
            guard let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  settingsPIDs.contains(pidNum.int32Value) else {
                continue
            }
            if let layer = info[kCGWindowLayer as String] as? NSNumber, layer.intValue != 0 {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 320, cgRect.height >= 260 else {
                continue
            }
            let area = cgRect.width * cgRect.height
            if area > bestArea {
                bestArea = area
                bestRect = PermissionDragGuideLayout.convertCGWindowRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)
            }
        }
        return bestRect
    }
}

// MARK: - SwiftUI Overlay Content

private struct PermissionDragGuideContentView: View {
    @ObservedObject var model: PermissionDragGuideWindowController.GuideModel
    @ObservedObject var permissions: SystemPermissionCenter
    @ObservedObject private var settings = AppSettings.shared
    let onClose: () -> Void
    let onDragStarted: () -> Void
    let onDragEnded: (NSDragOperation) -> Void
    let onResetTCC: () -> Void
    let onRelaunch: () -> Void
    let onRevealInFinder: () -> Void

    @State private var arrowFloatingUp: Bool = false

    private var isResetting: Bool {
        permissions.isResetting(model.kind)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // 左侧返回/关闭圆钮（与系统设置风格保持一致）
            Button(action: onClose) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(TarsierPalette.subtleSurface, in: Circle())
                    .overlay(
                        Circle().strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.t("收起引导浮层", "Dismiss guide"))

            VStack(alignment: .leading, spacing: 10) {
                headerRow

                if model.isGrantedBannerVisible {
                    grantedRow
                } else if model.isAppBundle {
                    AppBundleDraggablePill(
                        bundleURL: model.appBundleURL,
                        appName: model.appDisplayName,
                        isDragging: model.dragState == .dragging,
                        hasDropped: model.dragState == .dropped,
                        onDragStarted: onDragStarted,
                        onDragEnded: onDragEnded
                    )
                    .frame(height: 44)
                } else {
                    nonBundleFallbackRow
                }

                if !model.isGrantedBannerVisible {
                    footerRow
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(width: PermissionDragGuideLayout.cardWidth)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
        .padding(PermissionDragGuideLayout.shadowPadding)
        .frame(
            width: PermissionDragGuideLayout.cardWidth + PermissionDragGuideLayout.shadowPadding * 2,
            height: 236,
            alignment: .bottom
        )
        .onAppear {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                arrowFloatingUp = true
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            if model.isGrantedBannerVisible {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(TarsierPalette.success)
            } else {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13.5, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        LinearGradient(
                            colors: [TarsierPalette.accent, TarsierPalette.accentSolid],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .offset(y: arrowFloatingUp ? -2.5 : 1.5)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                headerTitleText
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if !model.isGrantedBannerVisible && (model.statusNote != nil || model.isAppBundle) {
                    Text(model.statusNote ?? model.dragHint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(model.statusNote != nil || model.dragState == .notAccepted ? TarsierPalette.warning : Color.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var headerTitleText: some View {
        if model.isGrantedBannerVisible {
            Text(L10n.t(
                "已获得「\(model.kind.localizedTitle)」，即将自动收起",
                "\(model.kind.localizedTitle) granted"
            ))
            .fontWeight(.semibold)
            .foregroundStyle(TarsierPalette.success)
        } else {
            Text(L10n.t(
                "在「\(model.kind.localizedTitle)」中开启 \(model.appDisplayName)",
                "Enable \(model.appDisplayName) in \(model.kind.localizedTitle)"
            ))
            .fontWeight(.semibold)
        }
    }

    private var grantedRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 16))
                .foregroundStyle(TarsierPalette.success)
            Text(L10n.t("权限已生效，可以继续使用对应功能", "Permission is now active"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(TarsierPalette.success)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(TarsierPalette.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TarsierPalette.success.opacity(0.32), lineWidth: 0.75)
        )
    }

    private var nonBundleFallbackRow: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
            Text(L10n.t("当前为开发二进制运行，请点「+」手动添加 Tarsier.app", "Running outside .app bundle — click '+' to add Tarsier.app"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(L10n.t("定位", "Reveal"), action: onRevealInFinder)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(TarsierPalette.accent)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(TarsierPalette.cardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
        )
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            Button(action: onResetTCC) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(isResetting
                         ? L10n.t("重置中...", "Resetting...")
                         : L10n.t("重置旧记录", "Reset Old Entry"))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isResetting)

            Spacer(minLength: 4)

            if model.isAppBundle {
                Button(L10n.t("访达定位", "Show in Finder"), action: onRevealInFinder)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(TarsierPalette.accent)
            }
            if model.needsRelaunchCue {
                Button(action: onRelaunch) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(L10n.t("重启 Tarsier", "Relaunch Tarsier"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.accentSolid, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 5) {
                    Circle()
                        .fill(TarsierPalette.accent.opacity(0.75))
                        .frame(width: 5.5, height: 5.5)
                    Text(L10n.t("等待授权自动识别…", "Waiting for grant…"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// MARK: - Native AppKit Drag Source Pill

/// 使用原生 AppKit `NSDraggingSource` 实现的 `.app` 文件拖拽条：
/// 支持在 `.nonactivatingPanel` 非激活状态下首击即拖（`acceptsFirstMouse = true`），
/// 不抢夺系统设置焦点，拖入隐私列表时呈现原生应用图标与绿色 `+` 徽标。
private struct AppBundleDraggablePill: NSViewRepresentable {
    let bundleURL: URL
    let appName: String
    let isDragging: Bool
    let hasDropped: Bool
    let onDragStarted: () -> Void
    let onDragEnded: (NSDragOperation) -> Void

    func makeNSView(context: Context) -> AppBundleDragNSView {
        let view = AppBundleDragNSView(bundleURL: bundleURL, appName: appName)
        view.onDragStarted = onDragStarted
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: AppBundleDragNSView, context: Context) {
        nsView.update(
            bundleURL: bundleURL,
            appName: appName,
            isDragging: isDragging,
            hasDropped: hasDropped
        )
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

final class AppBundleDragNSView: NSView, NSDraggingSource {
    private var bundleURL: URL
    private var appName: String
    private var isHovered: Bool = false
    private var isDraggingVisual: Bool = false
    private var hasDroppedVisual: Bool = false
    private var mouseDownEvent: NSEvent?
    private var mouseDownPoint: NSPoint = .zero
    private var didStartDragForCurrentPress: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    var onDragStarted: (() -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let gripImageView = NSImageView()

    init(bundleURL: URL, appName: String) {
        self.bundleURL = bundleURL
        self.appName = appName
        super.init(frame: .zero)
        setupUI()
        refreshContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // 图标和文字仅用于展示。让整行接收非激活浮窗的首击，避免子控件吃掉按下事件或拖动窗口。
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private func setupUI() {
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.setContentHuggingPriority(.required, for: .horizontal)

        gripImageView.translatesAutoresizingMaskIntoConstraints = false
        gripImageView.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        gripImageView.contentTintColor = .tertiaryLabelColor

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(hintLabel)
        addSubview(gripImageView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            gripImageView.leadingAnchor.constraint(equalTo: hintLabel.trailingAnchor, constant: 6),
            gripImageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            gripImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            gripImageView.widthAnchor.constraint(equalToConstant: 13),
            gripImageView.heightAnchor.constraint(equalToConstant: 13)
        ])
    }

    func update(bundleURL: URL, appName: String, isDragging: Bool, hasDropped: Bool) {
        self.bundleURL = bundleURL
        self.appName = appName
        self.isDraggingVisual = isDragging
        self.hasDroppedVisual = hasDropped
        refreshContent()
    }

    private func refreshContent() {
        let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        iconView.image = icon
        nameLabel.stringValue = appName
        if isDraggingVisual {
            hintLabel.stringValue = L10n.t("松手添加到列表", "Drop into list")
        } else if hasDroppedVisual {
            hintLabel.stringValue = L10n.t("可再次拖动", "Drag again")
        } else {
            hintLabel.stringValue = L10n.t("按住向上拖", "Drag up")
        }
        updateVisualAppearance()
    }

    private func updateVisualAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bg: NSColor
            let border: NSColor
            if isDraggingVisual {
                bg = NSColor.controlAccentColor.withAlphaComponent(0.14)
                border = NSColor.controlAccentColor.withAlphaComponent(0.55)
            } else if isHovered {
                bg = NSColor.controlBackgroundColor.withAlphaComponent(0.96)
                border = NSColor.controlAccentColor.withAlphaComponent(0.45)
            } else {
                bg = NSColor.controlBackgroundColor.withAlphaComponent(0.84)
                border = NSColor.separatorColor.withAlphaComponent(0.7)
            }
            layer?.backgroundColor = bg.cgColor
            layer?.borderColor = border.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDraggingVisual ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisualAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDragForCurrentPress = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDragForCurrentPress else { return }
        let current = convert(event.locationInWindow, from: nil)
        let dist = hypot(current.x - mouseDownPoint.x, current.y - mouseDownPoint.y)
        guard dist >= 3 else { return }

        didStartDragForCurrentPress = true
        let dragItem = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let dragIcon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        let iconSize = NSSize(width: 48, height: 48)
        dragIcon.size = iconSize
        let origin = NSPoint(x: current.x - iconSize.width / 2, y: current.y - iconSize.height / 2)
        dragItem.setDraggingFrame(NSRect(origin: origin, size: iconSize), contents: dragIcon)

        isDraggingVisual = true
        refreshContent()
        window?.invalidateCursorRects(for: self)
        onDragStarted?()

        beginDraggingSession(with: [dragItem], event: mouseDownEvent ?? event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        didStartDragForCurrentPress = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isDraggingVisual = false
            self.refreshContent()
            self.window?.invalidateCursorRects(for: self)
            self.onDragEnded?(operation)
        }
    }
}
