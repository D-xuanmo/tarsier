import Foundation
import AppKit
import ApplicationServices

/// 清洁键盘锁服务：
/// 通过 `CGEventTap` 屏蔽全部键盘按键、修饰键与媒体键，配合置顶解锁浮窗与自动倒计时兜底，确保彻底防误触且永不锁死。
@MainActor
final class KeyboardCleaningLockService {
    private var eventTap: CFMachPort? = nil
    private var runLoopSource: CFRunLoopSource? = nil
    private var countdownTimer: Timer? = nil
    private var overlayWindow: KeyboardLockOverlayWindowController? = nil

    private(set) var isLocked: Bool = false
    private(set) var blockedKeyCount: Int = 0
    private(set) var expiresAt: Date? = nil

    var onStateChange: (() -> Void)?

    var remainingSeconds: Int? {
        guard isLocked, let expiresAt else { return nil }
        return max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
    }

    func start(duration: KeyboardLockDuration) -> SystemToolExecutionOutcome {
        if isLocked {
            return .succeeded(messageZh: "清洁键盘锁已开启", messageEn: "Keyboard Cleaning Lock is already active")
        }

        // 拦截普通按键、修饰键以及系统媒体键 (NX_SYSDEFINED = 14)
        let keyDownMask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let keyUpMask = CGEventMask(1) << CGEventType.keyUp.rawValue
        let flagsMask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
        let mediaMask = CGEventMask(1) << 14
        let fullMask = keyDownMask | keyUpMask | flagsMask | mediaMask
        let basicKeyboardMask = keyDownMask | keyUpMask | flagsMask

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<KeyboardCleaningLockService>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let activeTap = service.eventTap {
                    CGEvent.tapEnable(tap: activeTap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            // 对于 NX_SYSDEFINED (14)，仅拦截键盘媒体/功能按键（subtype == 8），放行其他系统事件
            if type.rawValue == 14 {
                if let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue != 8 {
                    return Unmanaged.passUnretained(event)
                }
            }

            if type == .keyDown || type.rawValue == 14 {
                Task { @MainActor [weak service] in
                    guard let service, service.isLocked else { return }
                    service.blockedKeyCount += 1
                    service.onStateChange?()
                }
            }
            return nil
        }

        // 先实测创建 EventTap（以真实可用为准，避免预检缓存误判；若含媒体键失败则降级尝试纯键盘掩码）
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: fullMask,
            callback: callback,
            userInfo: userInfo
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: basicKeyboardMask,
            callback: callback,
            userInfo: userInfo
        )

        guard let tap else {
            if SystemPermissionService.checkAccessibility() != .granted {
                // 主动调用带 prompt 的系统登记，确保当前版本二进制写入 TCC 列表
                _ = SystemPermissionService.requestAccessibilityWithPrompt()
                return .needsPermission(.accessibility)
            }
            if SystemPermissionService.checkInputMonitoring() != .granted {
                _ = SystemPermissionService.requestInputMonitoring()
                return .needsPermission(.inputMonitoring)
            }
            return .failed(
                messageZh: "系统已显示授权但尚未对当前进程生效，请点「已勾选仍无效」重置或重启 Tarsier",
                messageEn: "Permission appears enabled but not active for this process — reset TCC or relaunch Tarsier"
            )
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return .failed(
                messageZh: "无法创建键盘拦截事件源，请重试",
                messageEn: "Failed to create keyboard event tap source"
            )
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        blockedKeyCount = 0
        isLocked = true

        if let secs = duration.seconds {
            expiresAt = Date().addingTimeInterval(secs)
            startCountdownTimer()
        } else {
            expiresAt = nil
        }

        showOverlay()
        onStateChange?()
        return .succeeded(
            messageZh: "已开启清洁键盘锁（仅支持鼠标解锁）",
            messageEn: "Keyboard Cleaning Lock active (unlock with mouse)"
        )
    }

    func stop(notify: Bool = true) {
        countdownTimer?.invalidate()
        countdownTimer = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }

        overlayWindow?.close()
        overlayWindow = nil

        let wasLocked = isLocked
        isLocked = false
        expiresAt = nil
        blockedKeyCount = 0

        if notify && wasLocked {
            onStateChange?()
        }
    }

    private func showOverlay() {
        let controller = KeyboardLockOverlayWindowController(
            onUnlock: { [weak self] in
                self?.stop(notify: true)
            }
        )
        self.overlayWindow = controller
        controller.show(blockedCount: blockedKeyCount, remainingSeconds: remainingSeconds)
    }

    func syncOverlay() {
        overlayWindow?.update(blockedCount: blockedKeyCount, remainingSeconds: remainingSeconds)
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isLocked else { return }
                if let expiresAt = self.expiresAt, Date() >= expiresAt {
                    self.stop(notify: true)
                } else {
                    self.onStateChange?()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }
}
