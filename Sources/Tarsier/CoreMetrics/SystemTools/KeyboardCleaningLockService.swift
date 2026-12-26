import Foundation
import AppKit
import ApplicationServices
import Darwin
import TarsierFanCore

/// 管理独立「版本冻结」清洁键盘锁子应用 (`TarsierKeyLock.app`) 的安装、版本保活与进程间通信。
/// 主程序更新时只要 `KeyLockProtocol.helperVersion` 未递增，即不覆盖用户本地的 `TarsierKeyLock.app`，
/// 使辅助功能 / 输入监控 TCC 权限在主程序升级后依然保持有效。
@MainActor
final class KeyLockHelperManager {
    static let shared = KeyLockHelperManager()

    private var lastProbeTimestamp: TimeInterval = 0
    private var isLaunchingProbe: Bool = false

    private init() {}

    /// 主应用内嵌的 `TarsierKeyLock.app` 路径
    var bundledHelperURL: URL? {
        let candidate = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/\(KeyLockProtocol.appBundleName)", isDirectory: true)
        let exe = candidate.appendingPathComponent("Contents/MacOS/\(KeyLockProtocol.executableName)")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else { return nil }
        return candidate
    }

    /// 持久化释放到用户目录的 `TarsierKeyLock.app` 路径
    var installedHelperURL: URL {
        KeyLockProtocol.installedAppURL()
    }

    var isInstalledBinaryPresent: Bool {
        let exe = installedHelperURL.appendingPathComponent("Contents/MacOS/\(KeyLockProtocol.executableName)")
        return FileManager.default.isExecutableFile(atPath: exe.path)
    }

    /// 是否启用独立键盘锁子应用模式（正式 `.app` 打包运行时启用；纯 `swift run` / 单测无内嵌包时回退进程内模式）
    var isHelperAvailable: Bool {
        bundledHelperURL != nil || isInstalledBinaryPresent
    }

    /// 确保本地 `TarsierKeyLock.app` 已释放就绪。
    /// 若已安装且版本未低于内置版本，严格不覆盖，以保留原有二进制签名哈希（CDHash）与 TCC 授权。
    @discardableResult
    func ensureInstalled() -> URL? {
        let fm = FileManager.default
        let dstURL = installedHelperURL
        let installedExists = isInstalledBinaryPresent
        let installedVersion = installedExists ? KeyLockProtocol.readBundleVersion(at: dstURL) : nil

        guard let bundledURL = bundledHelperURL else {
            return installedExists ? dstURL : nil
        }

        let bundledVersion = KeyLockProtocol.readBundleVersion(at: bundledURL) ?? KeyLockProtocol.helperVersion
        if !KeyLockProtocol.shouldInstallOrUpgradeHelper(
            installedVersion: installedVersion,
            bundledVersion: bundledVersion,
            installedBinaryExists: installedExists
        ) {
            return dstURL
        }

        let supportDir = KeyLockProtocol.supportDirectoryURL()
        let stagingURL = supportDir.appendingPathComponent(".TarsierKeyLock-staging-\(UUID().uuidString).app", isDirectory: true)
        do {
            try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
            try fm.copyItem(at: bundledURL, to: stagingURL)
            if fm.fileExists(atPath: dstURL.path) {
                _ = try fm.replaceItemAt(dstURL, withItemAt: stagingURL)
            } else {
                try fm.moveItem(at: stagingURL, to: dstURL)
            }
            return dstURL
        } catch {
            try? fm.removeItem(at: stagingURL)
            return installedExists ? dstURL : nil
        }
    }

    func readLatestState() -> KeyLockStatePayload? {
        guard let data = try? Data(contentsOf: KeyLockProtocol.stateFileURL()) else { return nil }
        return try? JSONDecoder().decode(KeyLockStatePayload.self, from: data)
    }

    func isHelperProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    func sendCommand(
        _ command: KeyLockCommandPayload,
        activates: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let helperURL = ensureInstalled() else {
            completion?(false)
            return
        }

        let supportDir = KeyLockProtocol.supportDirectoryURL()
        do {
            try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(command)
            try data.write(to: KeyLockProtocol.commandFileURL(), options: .atomic)
        } catch {
            completion?(false)
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = false

        NSWorkspace.shared.openApplication(at: helperURL, configuration: config) { _, error in
            Task { @MainActor in
                completion?(error == nil)
            }
        }
    }

    /// 静默通过 LaunchServices 探测 `TarsierKeyLock.app` 自身的辅助功能与输入监控权限（带节流，避免频繁拉起）
    func requestProbe(force: Bool = false) {
        guard isHelperAvailable else { return }
        let now = Date().timeIntervalSinceReferenceDate
        let minInterval: TimeInterval = force ? 0.65 : 1.15
        guard !isLaunchingProbe, now - lastProbeTimestamp >= minInterval else { return }

        lastProbeTimestamp = now
        isLaunchingProbe = true
        let cmd = KeyLockCommandPayload(
            action: .probe,
            languageCode: currentLanguageCode(),
            appearance: currentAppearanceCode()
        )
        sendCommand(cmd, activates: false) { [weak self] _ in
            self?.isLaunchingProbe = false
        }
    }

    func requestAccessibilityPrompt() {
        guard isHelperAvailable else {
            _ = SystemPermissionService.requestAccessibilityWithPrompt()
            return
        }
        let cmd = KeyLockCommandPayload(
            action: .promptAccessibility,
            languageCode: currentLanguageCode(),
            appearance: currentAppearanceCode()
        )
        sendCommand(cmd, activates: false)
    }

    func requestInputMonitoringPrompt() {
        guard isHelperAvailable else {
            _ = SystemPermissionService.requestInputMonitoring()
            return
        }
        let cmd = KeyLockCommandPayload(
            action: .promptInputMonitoring,
            languageCode: currentLanguageCode(),
            appearance: currentAppearanceCode()
        )
        sendCommand(cmd, activates: false)
    }

    func requestUnlock(forceWriteUnlockCommand: Bool = false) {
        DistributedNotificationCenter.default().postNotificationName(
            KeyLockProtocol.stopRequestedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        if forceWriteUnlockCommand {
            let cmd = KeyLockCommandPayload(
                action: .unlock,
                languageCode: currentLanguageCode(),
                appearance: currentAppearanceCode()
            )
            let supportDir = KeyLockProtocol.supportDirectoryURL()
            try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(cmd) {
                try? data.write(to: KeyLockProtocol.commandFileURL(), options: .atomic)
            }
        }
        if let state = readLatestState(), state.isLocked, isHelperProcessAlive(state.helperPID) {
            let cmd = KeyLockCommandPayload(
                action: .unlock,
                languageCode: currentLanguageCode(),
                appearance: currentAppearanceCode()
            )
            sendCommand(cmd, activates: false)
        }
    }

    func currentLanguageCode() -> String {
        AppSettings.shared.language.resolved == .en ? "en" : "zh"
    }

    func currentAppearanceCode() -> String {
        switch AppSettings.shared.appearanceMode {
        case .light: return "light"
        case .dark: return "dark"
        case .system: return "system"
        }
    }
}

/// 清洁键盘锁服务：
/// 正式打包运行时通过独立「版本冻结」的 `TarsierKeyLock.app` 持有 `CGEventTap` 与辅助功能权限，
/// 使主程序跨版本更新时无需重复授权；开发态无内嵌子应用时自动回退到进程内 `CGEventTap`。
@MainActor
final class KeyboardCleaningLockService {
    private var eventTap: CFMachPort? = nil
    private var runLoopSource: CFRunLoopSource? = nil
    private var countdownTimer: Timer? = nil
    private var overlayWindow: KeyboardLockOverlayWindowController? = nil

    private var helperStateObserver: NSObjectProtocol? = nil
    private var pendingLockRequestID: String? = nil
    private var cancelledLockRequestIDs: Set<String> = []
    private var pendingLockTimeoutWorkItem: DispatchWorkItem? = nil
    private var usingExternalHelper: Bool = false

    private(set) var isLocked: Bool = false
    private(set) var blockedKeyCount: Int = 0
    private(set) var expiresAt: Date? = nil

    var onStateChange: (() -> Void)?
    var onAsyncOutcome: ((SystemToolExecutionOutcome) -> Void)?

    var remainingSeconds: Int? {
        guard isLocked, let expiresAt else { return nil }
        return max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
    }

    init() {
        helperStateObserver = DistributedNotificationCenter.default().addObserver(
            forName: KeyLockProtocol.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleHelperStateNotification()
            }
        }
        syncFromHelperStateFile()
    }

    deinit {
        if let observer = helperStateObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    /// 发起清洁键盘锁：若独立子应用可用则异步拉起子应用（返回 `nil`，结果经 `onAsyncOutcome` 回调），否则同步走进程内回退实现。
    func start(
        duration: KeyboardLockDuration,
        promptIfMissingPermission: Bool = true
    ) -> SystemToolExecutionOutcome? {
        if isLocked {
            return .succeeded(messageZh: "清洁键盘锁已开启", messageEn: "Keyboard Cleaning Lock is already active")
        }

        if KeyLockHelperManager.shared.ensureInstalled() != nil {
            startViaHelper(duration: duration)
            return nil
        }

        return startInProcessFallback(duration: duration, promptIfMissingPermission: promptIfMissingPermission)
    }

    private func startViaHelper(duration: KeyboardLockDuration) {
        usingExternalHelper = true
        let requestID = UUID().uuidString
        pendingLockRequestID = requestID
        pendingLockTimeoutWorkItem?.cancel()

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.pendingLockRequestID == requestID else { return }
            self.pendingLockRequestID = nil
            self.onAsyncOutcome?(.failed(
                messageZh: "启动「Tarsier 键盘锁」超时，请重试或在设置中检查辅助功能权限",
                messageEn: "Timed out launching Tarsier KeyLock — retry or check Accessibility permission"
            ))
        }
        pendingLockTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: timeout)

        let cmd = KeyLockCommandPayload(
            action: .lock,
            durationSeconds: duration.seconds.map { Int($0.rounded()) },
            languageCode: KeyLockHelperManager.shared.currentLanguageCode(),
            appearance: KeyLockHelperManager.shared.currentAppearanceCode(),
            requestID: requestID
        )
        KeyLockHelperManager.shared.sendCommand(cmd, activates: false) { [weak self] launched in
            guard let self, !launched, self.pendingLockRequestID == requestID else { return }
            self.pendingLockTimeoutWorkItem?.cancel()
            self.pendingLockTimeoutWorkItem = nil
            self.pendingLockRequestID = nil
            self.onAsyncOutcome?(.failed(
                messageZh: "无法启动「Tarsier 键盘锁」辅助组件",
                messageEn: "Failed to launch Tarsier KeyLock helper"
            ))
        }
    }

    private func handleHelperStateNotification() {
        guard let state = KeyLockHelperManager.shared.readLatestState() else { return }
        SystemPermissionCenter.shared.applyKeyLockHelperState(state)

        let helperAlive = KeyLockHelperManager.shared.isHelperProcessAlive(state.helperPID)
        let activeLock = state.isLocked && helperAlive
        if activeLock, let reqID = state.lastRequestID, cancelledLockRequestIDs.remove(reqID) != nil {
            KeyLockHelperManager.shared.requestUnlock(forceWriteUnlockCommand: true)
            return
        }
        let wasLocked = isLocked

        usingExternalHelper = activeLock
        isLocked = activeLock
        blockedKeyCount = activeLock ? state.blockedKeyCount : 0
        expiresAt = activeLock ? state.expiresAtEpoch.map { Date(timeIntervalSince1970: $0) } : nil

        if activeLock {
            startExternalCountdownSyncTimer()
        } else {
            countdownTimer?.invalidate()
            countdownTimer = nil
        }

        onStateChange?()

        if let pendingID = pendingLockRequestID, state.lastRequestID == pendingID {
            pendingLockTimeoutWorkItem?.cancel()
            pendingLockTimeoutWorkItem = nil
            pendingLockRequestID = nil

            if activeLock {
                onAsyncOutcome?(.succeeded(
                    messageZh: "已开启清洁键盘锁（仅支持鼠标解锁）",
                    messageEn: "Keyboard Cleaning Lock active (unlock with mouse)"
                ))
            } else if state.lastError == KeyLockStatePayload.errorNeedsAccessibility {
                onAsyncOutcome?(.needsPermission(.accessibility))
            } else if state.lastError == KeyLockStatePayload.errorNeedsInputMonitoring {
                onAsyncOutcome?(.needsPermission(.inputMonitoring))
            } else if state.lastError == KeyLockStatePayload.errorTapFailed {
                onAsyncOutcome?(.failed(
                    messageZh: "「Tarsier 键盘锁」已勾选但尚未生效，请点「重置旧记录」后重新勾选",
                    messageEn: "Tarsier KeyLock appears enabled but inactive — click \"Reset TCC\" and re-enable"
                ))
            }
        } else if wasLocked && !activeLock {
            onAsyncOutcome?(.succeeded(
                messageZh: "已解除清洁键盘锁",
                messageEn: "Keyboard Cleaning Lock disabled"
            ))
        }
    }

    private func syncFromHelperStateFile() {
        guard let state = KeyLockHelperManager.shared.readLatestState() else { return }
        SystemPermissionCenter.shared.applyKeyLockHelperState(state)
        let alive = KeyLockHelperManager.shared.isHelperProcessAlive(state.helperPID)
        if state.isLocked && alive {
            usingExternalHelper = true
            isLocked = true
            blockedKeyCount = state.blockedKeyCount
            expiresAt = state.expiresAtEpoch.map { Date(timeIntervalSince1970: $0) }
            startExternalCountdownSyncTimer()
        }
    }

    private func startExternalCountdownSyncTimer() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isLocked, self.usingExternalHelper else { return }
                if let state = KeyLockHelperManager.shared.readLatestState(),
                   !state.isLocked || !KeyLockHelperManager.shared.isHelperProcessAlive(state.helperPID) {
                    self.isLocked = false
                    self.usingExternalHelper = false
                    self.blockedKeyCount = 0
                    self.expiresAt = nil
                    self.countdownTimer?.invalidate()
                    self.countdownTimer = nil
                    self.onStateChange?()
                    return
                }
                self.onStateChange?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func startInProcessFallback(
        duration: KeyboardLockDuration,
        promptIfMissingPermission: Bool = true
    ) -> SystemToolExecutionOutcome {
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
                if promptIfMissingPermission {
                    _ = SystemPermissionService.requestAccessibilityWithPrompt()
                }
                return .needsPermission(.accessibility)
            }
            if SystemPermissionService.checkInputMonitoring() != .granted {
                if promptIfMissingPermission {
                    _ = SystemPermissionService.requestInputMonitoring()
                }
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
        usingExternalHelper = false

        if let secs = duration.seconds {
            expiresAt = Date().addingTimeInterval(TimeInterval(secs))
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
        let hadPendingRequest = pendingLockRequestID != nil
        if let pendingID = pendingLockRequestID {
            cancelledLockRequestIDs.insert(pendingID)
        }
        pendingLockTimeoutWorkItem?.cancel()
        pendingLockTimeoutWorkItem = nil
        pendingLockRequestID = nil

        countdownTimer?.invalidate()
        countdownTimer = nil

        if usingExternalHelper || hadPendingRequest {
            KeyLockHelperManager.shared.requestUnlock(forceWriteUnlockCommand: hadPendingRequest)
            usingExternalHelper = false
        }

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
        let controller = KeyboardLockOverlayWindowController { [weak self] in
            self?.stop(notify: true)
        }
        overlayWindow = controller
        controller.show(blockedCount: blockedKeyCount, remainingSeconds: remainingSeconds)
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isLocked else { return }
                if let expiresAt = self.expiresAt, Date() >= expiresAt {
                    self.stop(notify: true)
                    return
                }
                self.overlayWindow?.update(blockedCount: self.blockedKeyCount, remainingSeconds: self.remainingSeconds)
                self.onStateChange?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    func syncOverlay() {
        guard !usingExternalHelper else { return }
        overlayWindow?.update(blockedCount: blockedKeyCount, remainingSeconds: remainingSeconds)
    }
}
