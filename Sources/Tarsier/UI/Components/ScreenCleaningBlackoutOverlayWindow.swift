import AppKit
import SwiftUI

/// 黑屏擦屏启动决策结果（纯逻辑，便于单元测试覆盖）
enum ScreenCleaningBlackoutAction: Equatable, Sendable {
    case stopBlackout
    case showBlackoutKeepingExistingLock
    case startKeyboardLockAndShowBlackout
    case showBlackoutOnlyWithoutKeyboardLock
}

/// 黑屏擦屏策略与防误触唤出阈值
enum ScreenCleaningBlackoutPolicy {
    /// 黑屏隐藏后需要移动的最小指针位移（pt），过滤擦拭屏幕引起的轻微桌面震动
    static let revealMovementThresholdPoints: CGFloat = 18

    static func launchAction(
        isBlackoutActive: Bool,
        isKeyboardLocked: Bool,
        accessibilityStatus: SystemPermissionStatus
    ) -> ScreenCleaningBlackoutAction {
        if isBlackoutActive {
            return .stopBlackout
        }
        if isKeyboardLocked {
            return .showBlackoutKeepingExistingLock
        }
        if accessibilityStatus == .granted {
            return .startKeyboardLockAndShowBlackout
        }
        return .showBlackoutOnlyWithoutKeyboardLock
    }

    static func shouldRevealHUD(
        from hiddenOrigin: NSPoint?,
        to currentLocation: NSPoint,
        threshold: CGFloat = revealMovementThresholdPoints
    ) -> Bool {
        guard let hiddenOrigin else { return true }
        let dx = currentLocation.x - hiddenOrigin.x
        let dy = currentLocation.y - hiddenOrigin.y
        return hypot(dx, dy) >= threshold
    }
}

private final class ScreenCleaningBlackoutWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 覆盖全部显示器的「黑屏擦屏」全屏纯黑幕布控制器：
/// - 使用 `.screenSaver` 窗口层级覆盖菜单栏、刘海、Dock 与独立键盘锁浮窗，不破坏 `TarsierKeyLock` v1 冻结权限；
/// - 进入后短提示约 2.4 秒即自动隐藏控制条与鼠标指针，呈现 100% 纯黑画面便于观察灰尘与指纹；
/// - 移动鼠标超过防抖阈值后在光标所在屏幕底部柔和浮现低亮度胶囊，支持长按 1.2 秒解锁、仅退出黑屏或直接解锁。
@MainActor
final class ScreenCleaningBlackoutOverlayController {
    @MainActor
    final class Model: ObservableObject {
        @Published var isKeyboardLocked: Bool = false
        @Published var isLockingKeyboard: Bool = false
        @Published var keyboardLockFallbackHint: Bool = false
        @Published var blockedKeyCount: Int = 0
        @Published var remainingSeconds: Int? = nil
        @Published var isHUDVisible: Bool = true
        @Published var activeHUDScreenID: UInt32? = nil
        @Published var isPointerOverHUD: Bool = false
        @Published var isHoldingUnlock: Bool = false
    }

    private struct WindowEntry {
        let screenID: UInt32
        let window: ScreenCleaningBlackoutWindow
    }

    private var entries: [WindowEntry] = []
    private var localEventMonitor: Any?
    private var globalMoveMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var idleHideWorkItem: DispatchWorkItem?
    private var hiddenMouseLocation: NSPoint?
    private var isCursorHidden: Bool = false
    private var presentationGeneration: Int = 0
    private let model = Model()

    private(set) var isActive: Bool = false
    var onStateChange: (() -> Void)?
    var onExitBlackoutOnly: (() -> Void)?
    var onUnlockAll: (() -> Void)?

    func show(
        isKeyboardLocked: Bool,
        isLockingKeyboard: Bool = false,
        keyboardLockFallbackHint: Bool = false,
        blockedCount: Int,
        remainingSeconds: Int?
    ) {
        close()

        guard !NSScreen.screens.isEmpty else { return }

        model.isKeyboardLocked = isKeyboardLocked
        model.isLockingKeyboard = isLockingKeyboard
        model.keyboardLockFallbackHint = keyboardLockFallbackHint
        model.blockedKeyCount = blockedCount
        model.remainingSeconds = remainingSeconds
        model.isHUDVisible = true
        model.isPointerOverHUD = false
        model.isHoldingUnlock = false
        hiddenMouseLocation = nil

        presentationGeneration &+= 1
        let generation = presentationGeneration
        isActive = true
        onStateChange?()

        DispatchQueue.main.async { [weak self] in
            self?.presentWindows(for: generation)
        }
    }

    func update(
        isKeyboardLocked: Bool,
        isLockingKeyboard: Bool = false,
        keyboardLockFallbackHint: Bool = false,
        blockedCount: Int,
        remainingSeconds: Int?
    ) {
        let newlyDegraded = !model.keyboardLockFallbackHint && keyboardLockFallbackHint
        model.isKeyboardLocked = isKeyboardLocked
        model.isLockingKeyboard = isLockingKeyboard
        model.keyboardLockFallbackHint = keyboardLockFallbackHint
        model.blockedKeyCount = blockedCount
        model.remainingSeconds = remainingSeconds

        if isActive && newlyDegraded {
            revealHUD(at: NSEvent.mouseLocation, hideAfter: 3.4)
        }
    }

    func close() {
        presentationGeneration &+= 1
        idleHideWorkItem?.cancel()
        idleHideWorkItem = nil
        hiddenMouseLocation = nil
        setCursorHidden(false)

        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            screenChangeObserver = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }

        let existing = entries
        entries.removeAll()
        for entry in existing {
            entry.window.orderOut(nil)
            entry.window.contentViewController = nil
            entry.window.contentView = nil
        }

        model.isPointerOverHUD = false
        model.isHoldingUnlock = false
        model.isHUDVisible = false
        model.activeHUDScreenID = nil

        let wasActive = isActive
        isActive = false
        if wasActive {
            onStateChange?()
        }
    }

    private func presentWindows(for generation: Int) {
        guard isActive, presentationGeneration == generation else { return }
        rebuildWindows(initialRevealDelay: 2.4)
        installEventMonitors()
        installObservers()
    }

    private func rebuildWindows(initialRevealDelay: TimeInterval) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            close()
            return
        }

        for entry in entries {
            entry.window.orderOut(nil)
            entry.window.contentViewController = nil
            entry.window.contentView = nil
        }
        entries.removeAll()

        let pointerLocation = NSEvent.mouseLocation
        let targetScreen = Self.screen(containing: pointerLocation, in: screens) ?? NSScreen.main ?? screens[0]
        let targetScreenID = Self.screenID(for: targetScreen)
        model.activeHUDScreenID = targetScreenID

        var created: [WindowEntry] = []
        var keyWindow: ScreenCleaningBlackoutWindow?

        for screen in screens {
            let sid = Self.screenID(for: screen)
            let view = ScreenCleaningBlackoutView(
                model: model,
                screenID: sid,
                onHUDHoverChanged: { [weak self] hovering in
                    self?.handleHUDHoverChanged(hovering)
                },
                onHoldStateChanged: { [weak self] holding in
                    self?.handleHoldStateChanged(holding)
                },
                onExitBlackoutOnly: { [weak self] in
                    self?.triggerExitBlackoutOnly()
                },
                onUnlockAll: { [weak self] in
                    self?.triggerUnlockAll()
                }
            )
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            hosting.view.frame = NSRect(origin: .zero, size: screen.frame.size)
            hosting.view.autoresizingMask = [.width, .height]

            let window = ScreenCleaningBlackoutWindow(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isFloatingPanel = true
            window.becomesKeyOnlyIfNeeded = false
            window.hidesOnDeactivate = false
            window.acceptsMouseMovedEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.hasShadow = false
            window.backgroundColor = .black
            window.ignoresMouseEvents = false
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: .darkAqua)

            window.contentViewController = hosting
            window.setFrame(screen.frame, display: true)
            hosting.view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            window.orderFrontRegardless()

            created.append(WindowEntry(screenID: sid, window: window))
            if sid == targetScreenID {
                keyWindow = window
            }
        }

        entries = created
        NSApp.activate(ignoringOtherApps: true)
        (keyWindow ?? created.first?.window)?.makeKeyAndOrderFront(nil)
        for entry in created {
            entry.window.orderFrontRegardless()
        }

        model.isHUDVisible = true
        setCursorHidden(false)
        scheduleIdleHide(after: initialRevealDelay)
    }

    private func installEventMonitors() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
            globalMoveMonitor = nil
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self, self.isActive else { return event }

            switch event.type {
            case .keyDown:
                // 仅纯黑屏（键盘未锁定）时允许 ESC / Q 立即退出，同时吞掉裸按键避免系统“咚”提示音
                if !self.model.isKeyboardLocked && !self.model.isLockingKeyboard {
                    if event.keyCode == 53 || event.charactersIgnoringModifiers?.lowercased() == "q" {
                        self.triggerExitBlackoutOnly()
                        return nil
                    }
                    let mods = event.modifierFlags.intersection([.command, .control, .option])
                    if mods.isEmpty {
                        return nil
                    }
                }
                return event

            case .mouseMoved, .leftMouseDragged:
                self.handlePointerActivity(at: NSEvent.mouseLocation, forceReveal: false)
                return event

            case .leftMouseDown:
                if !self.model.isHUDVisible {
                    self.handlePointerActivity(at: NSEvent.mouseLocation, forceReveal: true)
                    return nil
                }
                self.scheduleIdleHide(after: 3.2)
                return event

            case .rightMouseDown:
                // 擦拭触控板时易触发双指右键，只唤出控制条而不直接关闭或弹出菜单
                self.handlePointerActivity(at: NSEvent.mouseLocation, forceReveal: true)
                return nil

            default:
                return event
            }
        }

        globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.handlePointerActivity(at: NSEvent.mouseLocation, forceReveal: false)
            }
        }
    }

    private func installObservers() {
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            screenChangeObserver = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.rebuildWindows(initialRevealDelay: 2.0)
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.setCursorHidden(false)
            }
        }
    }

    private func handlePointerActivity(at location: NSPoint, forceReveal: Bool) {
        guard isActive else { return }

        if !model.isHUDVisible {
            guard forceReveal || ScreenCleaningBlackoutPolicy.shouldRevealHUD(from: hiddenMouseLocation, to: location) else {
                return
            }
            revealHUD(at: location, hideAfter: 3.2)
            return
        }

        if let activeScreen = Self.screen(containing: location, in: NSScreen.screens) {
            let sid = Self.screenID(for: activeScreen)
            if model.activeHUDScreenID != sid {
                model.activeHUDScreenID = sid
            }
        }
        setCursorHidden(false)
        scheduleIdleHide(after: 3.2)
    }

    private func revealHUD(at location: NSPoint, hideAfter delay: TimeInterval) {
        hiddenMouseLocation = nil
        if let activeScreen = Self.screen(containing: location, in: NSScreen.screens) {
            model.activeHUDScreenID = Self.screenID(for: activeScreen)
        } else if model.activeHUDScreenID == nil, let first = entries.first {
            model.activeHUDScreenID = first.screenID
        }
        setCursorHidden(false)
        if !model.isHUDVisible {
            model.isHUDVisible = true
        }
        scheduleIdleHide(after: delay)
    }

    private func handleHUDHoverChanged(_ hovering: Bool) {
        model.isPointerOverHUD = hovering
        if hovering {
            idleHideWorkItem?.cancel()
            idleHideWorkItem = nil
            setCursorHidden(false)
        } else {
            scheduleIdleHide(after: 2.4)
        }
    }

    private func handleHoldStateChanged(_ holding: Bool) {
        model.isHoldingUnlock = holding
        if holding {
            idleHideWorkItem?.cancel()
            idleHideWorkItem = nil
            setCursorHidden(false)
        } else {
            scheduleIdleHide(after: 2.6)
        }
    }

    private func scheduleIdleHide(after delay: TimeInterval) {
        idleHideWorkItem?.cancel()
        idleHideWorkItem = nil
        guard isActive, !model.isPointerOverHUD, !model.isHoldingUnlock else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, !self.model.isPointerOverHUD, !self.model.isHoldingUnlock else { return }
            self.hiddenMouseLocation = NSEvent.mouseLocation
            self.model.isHUDVisible = false
            self.setCursorHidden(true)
        }
        idleHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setCursorHidden(_ hidden: Bool) {
        guard isCursorHidden != hidden else { return }
        isCursorHidden = hidden
        if hidden {
            NSCursor.hide()
        } else {
            NSCursor.unhide()
        }
    }

    private func triggerExitBlackoutOnly() {
        if let handler = onExitBlackoutOnly {
            handler()
        } else {
            close()
        }
    }

    private func triggerUnlockAll() {
        if let handler = onUnlockAll {
            handler()
        } else {
            close()
        }
    }

    private static func screenID(for screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private static func screen(containing point: NSPoint, in screens: [NSScreen]) -> NSScreen? {
        screens.first { $0.frame.contains(point) }
    }

    deinit {
        idleHideWorkItem?.cancel()
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = globalMoveMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if isCursorHidden {
            DispatchQueue.main.async {
                NSCursor.unhide()
            }
        }
    }
}

private struct ScreenCleaningBlackoutView: View {
    @ObservedObject var model: ScreenCleaningBlackoutOverlayController.Model
    let screenID: UInt32
    let onHUDHoverChanged: (Bool) -> Void
    let onHoldStateChanged: (Bool) -> Void
    let onExitBlackoutOnly: () -> Void
    let onUnlockAll: () -> Void

    @State private var isHoldingUnlock: Bool = false
    @State private var holdProgress: Double = 0
    @State private var holdTimer: Timer? = nil

    private var shouldShowHUD: Bool {
        model.isHUDVisible && model.activeHUDScreenID == screenID
    }

    private var isKeyLockMode: Bool {
        model.isKeyboardLocked || model.isLockingKeyboard
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            if shouldShowHUD {
                hudCard
                    .padding(.bottom, 42)
                    .transition(.opacity)
                    .onHover { hovering in
                        onHUDHoverChanged(hovering)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.22), value: shouldShowHUD)
        .onChangeCompat(of: shouldShowHUD) { visible in
            if !visible {
                cancelHoldToUnlock()
            }
        }
        .onDisappear {
            cancelHoldToUnlock()
        }
    }

    private var hudCard: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isKeyLockMode ? Color.orange.opacity(0.16) : Color.white.opacity(0.08))
                        .frame(width: 32, height: 32)
                    Image(systemName: isKeyLockMode ? "keyboard.badge.ellipsis" : "display")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isKeyLockMode ? Color.orange.opacity(0.92) : Color.white.opacity(0.76))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                    Text(headerSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }

            if isKeyLockMode {
                HStack(spacing: 8) {
                    HStack(spacing: 4.5) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color.orange.opacity(0.85))
                        Text(L10n.t("已拦截 \(model.blockedKeyCount) 次按键", "Blocked \(model.blockedKeyCount) keys"))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.68))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.06), in: Capsule())

                    if let remaining = model.remainingSeconds {
                        HStack(spacing: 4.5) {
                            Image(systemName: "timer")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Color.white.opacity(0.62))
                            Text(L10n.t("\(formatCountdown(remaining)) 后自动解锁", "Auto-unlock in \(formatCountdown(remaining))"))
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.68))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.06), in: Capsule())
                    }

                    Spacer(minLength: 0)
                }

                // 鼠标长按 1.2 秒解锁主条（防擦拭掌托/触控板时误退出）
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.07))

                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.orange.opacity(0.72))
                            .frame(width: max(0, geo.size.width * holdProgress))
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isHoldingUnlock ? "lock.open.fill" : "cursorarrow.click.2")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(
                            isHoldingUnlock
                                ? L10n.t("保持按住鼠标以解除锁定...", "Keep holding to unlock...")
                                : L10n.t("按住鼠标 1.2 秒解除全部锁定", "Hold mouse 1.2s to unlock all")
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(holdProgress > 0.45 ? Color.white : Color.white.opacity(0.84))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !isHoldingUnlock {
                                beginHoldToUnlock()
                            }
                        }
                        .onEnded { _ in
                            cancelHoldToUnlock()
                        }
                )

                HStack {
                    Button {
                        cancelHoldToUnlock()
                        onExitBlackoutOnly()
                    } label: {
                        Text(L10n.t("仅退出黑屏（保持锁键盘）", "Exit Black Screen Only"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.56))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isLockingKeyboard)

                    Spacer()

                    Button {
                        cancelHoldToUnlock()
                        onUnlockAll()
                    } label: {
                        Text(L10n.t("直接解锁", "Unlock Now"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.orange.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    onExitBlackoutOnly()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("退出黑屏 (ESC)", "Exit Black Screen (ESC)"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.86))
                    .frame(maxWidth: .infinity)
                    .frame(height: 33)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 356)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(white: 0.085).opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 8)
    }

    private var headerTitle: String {
        if model.isLockingKeyboard {
            return L10n.t("黑屏擦屏中 · 正在锁定键盘...", "Black Screen · Locking Keys...")
        }
        if model.isKeyboardLocked {
            return L10n.t("黑屏擦屏中 · 键盘已锁定", "Black Screen · Keys Locked")
        }
        return L10n.t("黑屏擦屏中（纯黑模式）", "Black Screen Cleaning")
    }

    private var headerSubtitle: String {
        if isKeyLockMode {
            return L10n.t("静止片刻自动全黑隐藏，移动鼠标可唤出控制条", "Auto-hides to pure black when idle · Move mouse to reveal")
        }
        if model.keyboardLockFallbackHint {
            return L10n.t("辅助功能未生效，键盘未锁定 · 按 ESC 或点击下方退出", "Accessibility inactive, keys unlocked · Press ESC or click below")
        }
        return L10n.t("未锁定键盘 · 静止后自动全黑隐藏，按 ESC 随时退出", "Keys unlocked · Auto-hides when idle, press ESC anytime")
    }

    private func beginHoldToUnlock() {
        isHoldingUnlock = true
        onHoldStateChanged(true)
        holdProgress = 0
        holdTimer?.invalidate()
        let start = Date()
        let duration: TimeInterval = 1.2
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard isHoldingUnlock else { return }
                let elapsed = Date().timeIntervalSince(start)
                let p = min(1.0, elapsed / duration)
                holdProgress = p
                if p >= 1.0 {
                    cancelHoldToUnlock()
                    onUnlockAll()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func cancelHoldToUnlock() {
        holdTimer?.invalidate()
        holdTimer = nil
        if isHoldingUnlock {
            isHoldingUnlock = false
            onHoldStateChanged(false)
        }
        holdProgress = 0
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
