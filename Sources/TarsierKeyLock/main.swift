import AppKit
import ApplicationServices
import Darwin
import Foundation
import SwiftUI
import TarsierFanCore

private enum HelperPalette {
    static let disk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.62, blue: 0.24, alpha: 1.0)
            : NSColor(srgbRed: 0.88, green: 0.45, blue: 0.08, alpha: 1.0)
    })
    static let accent = Color(nsColor: NSColor.controlAccentColor)
    static let cardBackground = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.145, green: 0.15, blue: 0.17, alpha: 0.96)
            : NSColor(srgbRed: 0.99, green: 0.99, blue: 1.0, alpha: 0.97)
    })
    static let subtleSurface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.05)
    })
    static let controlSurface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.06)
    })
    static let hairline = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.12)
            : NSColor.black.withAlphaComponent(0.09)
    })
}

@MainActor
private final class OverlayModel: ObservableObject {
    @Published var blockedCount: Int = 0
    @Published var remainingSeconds: Int? = nil
    @Published var isEnglish: Bool = false
}

private struct HelperOverlayView: View {
    @ObservedObject var model: OverlayModel
    let onUnlock: () -> Void

    @State private var isHoldingUnlock: Bool = false
    @State private var holdProgress: Double = 0
    @State private var holdTimer: Timer? = nil

    private func t(_ zh: String, _ en: String) -> String {
        model.isEnglish ? en : zh
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(HelperPalette.disk.opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(HelperPalette.disk)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(t("清洁键盘锁已开启", "Keyboard Cleaning Lock Active"))
                        .font(.system(size: 14, weight: .bold))
                    Text(t("所有按键与快捷键已屏蔽，放心擦拭键盘", "All keys & shortcuts blocked — safe to clean"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HelperPalette.disk)
                    Text(t("已拦截 \(model.blockedCount) 次按键", "Blocked \(model.blockedCount) keys"))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(HelperPalette.subtleSurface, in: Capsule())

                if let remaining = model.remainingSeconds {
                    HStack(spacing: 5) {
                        Image(systemName: "timer")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HelperPalette.accent)
                        Text(t("\(formatCountdown(remaining)) 后自动解锁", "Auto-unlock in \(formatCountdown(remaining))"))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(HelperPalette.subtleSurface, in: Capsule())
                }
                Spacer(minLength: 0)
            }

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HelperPalette.controlSurface)

                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(HelperPalette.disk.opacity(0.85))
                        .frame(width: max(0, geo.size.width * holdProgress))
                }

                HStack(spacing: 6) {
                    Image(systemName: isHoldingUnlock ? "lock.open.fill" : "cursorarrow.click.2")
                        .font(.system(size: 12, weight: .semibold))
                    Text(
                        isHoldingUnlock
                            ? t("保持按住鼠标以解锁...", "Keep holding to unlock...")
                            : t("按住鼠标 1.2 秒解锁键盘", "Hold mouse for 1.2s to unlock")
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(holdProgress > 0.45 ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 36)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(HelperPalette.disk.opacity(0.35), lineWidth: 0.85)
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
                Text(t("拖动卡片可移动位置", "Drag card to move"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(t("直接解锁", "Unlock Now")) {
                    cancelHoldToUnlock()
                    onUnlock()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(HelperPalette.accent)
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(HelperPalette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(HelperPalette.hairline, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
        .padding(24)
        .onDisappear {
            cancelHoldToUnlock()
        }
    }

    private func beginHoldToUnlock() {
        isHoldingUnlock = true
        holdProgress = 0
        holdTimer?.invalidate()
        let start = Date()
        let duration: TimeInterval = 1.2
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            let elapsed = Date().timeIntervalSince(start)
            let p = min(1.0, elapsed / duration)
            holdProgress = p
            if p >= 1.0 {
                cancelHoldToUnlock()
                onUnlock()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func cancelHoldToUnlock() {
        holdTimer?.invalidate()
        holdTimer = nil
        isHoldingUnlock = false
        holdProgress = 0
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}

@MainActor
private final class KeyLockHelperDelegate: NSObject, NSApplicationDelegate {
    private var eventTap: CFMachPort? = nil
    private var runLoopSource: CFRunLoopSource? = nil
    private var countdownTimer: Timer? = nil
    private var panel: NSPanel? = nil
    private let model = OverlayModel()

    private var isLocked: Bool = false
    private var blockedKeyCount: Int = 0
    private var expiresAt: Date? = nil
    private var lastRequestID: String? = nil
    private var lastBroadcastTime: TimeInterval = 0
    private var stopObserver: NSObjectProtocol? = nil
    private var termSource: DispatchSourceSignal? = nil
    private var intSource: DispatchSourceSignal? = nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installSignalHandlers()
        stopObserver = DistributedNotificationCenter.default().addObserver(
            forName: KeyLockProtocol.stopRequestedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.unlockAndTerminate()
            }
        }
        processLatestCommand()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        processLatestCommand()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isLocked {
            tearDownLock(writeState: true)
        }
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            self?.unlockAndTerminate()
        }
        term.resume()
        termSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler { [weak self] in
            self?.unlockAndTerminate()
        }
        intr.resume()
        intSource = intr
    }

    private func readCommand() -> KeyLockCommandPayload? {
        let url = KeyLockProtocol.commandFileURL()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(KeyLockCommandPayload.self, from: data)
    }

    private func processLatestCommand() {
        let cmd = readCommand() ?? KeyLockCommandPayload(action: .probe)
        lastRequestID = cmd.requestID
        model.isEnglish = (cmd.languageCode == "en")

        switch cmd.action {
        case .probe:
            publishState(lastError: nil)
            if !isLocked {
                terminateSoon()
            }
        case .promptAccessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            publishState(lastError: nil)
            if !isLocked {
                terminateSoon()
            }
        case .promptInputMonitoring:
            _ = CGRequestListenEventAccess()
            publishState(lastError: nil)
            if !isLocked {
                terminateSoon()
            }
        case .unlock:
            unlockAndTerminate()
        case .lock:
            startLock(durationSeconds: cmd.durationSeconds, appearance: cmd.appearance)
        }
    }

    private func startLock(durationSeconds: Int?, appearance: String) {
        if isLocked {
            if let seconds = durationSeconds {
                expiresAt = Date().addingTimeInterval(TimeInterval(seconds))
                startCountdownTimer()
            } else {
                expiresAt = nil
                countdownTimer?.invalidate()
                countdownTimer = nil
            }
            syncOverlay(appearance: appearance)
            publishState(lastError: nil)
            return
        }

        let keyDownMask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let keyUpMask = CGEventMask(1) << CGEventType.keyUp.rawValue
        let flagsMask = CGEventMask(1) << CGEventType.flagsChanged.rawValue
        let mediaMask = CGEventMask(1) << 14
        let fullMask = keyDownMask | keyUpMask | flagsMask | mediaMask
        let basicKeyboardMask = keyDownMask | keyUpMask | flagsMask

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let delegate = Unmanaged<KeyLockHelperDelegate>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let activeTap = delegate.eventTap {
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
                Task { @MainActor [weak delegate] in
                    delegate?.recordBlockedKey()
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
            let axTrusted = AXIsProcessTrusted()
            if !axTrusted {
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                publishState(lastError: KeyLockStatePayload.errorNeedsAccessibility)
            } else if !CGPreflightListenEventAccess() {
                _ = CGRequestListenEventAccess()
                publishState(lastError: KeyLockStatePayload.errorNeedsInputMonitoring)
            } else {
                publishState(lastError: KeyLockStatePayload.errorTapFailed)
            }
            terminateSoon()
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            publishState(lastError: KeyLockStatePayload.errorTapFailed)
            terminateSoon()
            return
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        blockedKeyCount = 0
        isLocked = true
        if let seconds = durationSeconds, seconds > 0 {
            expiresAt = Date().addingTimeInterval(TimeInterval(seconds))
            startCountdownTimer()
        } else {
            expiresAt = nil
        }

        showOverlay(appearance: appearance)
        publishState(lastError: nil)
    }

    private func recordBlockedKey() {
        guard isLocked else { return }
        blockedKeyCount += 1
        model.blockedCount = blockedKeyCount
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastBroadcastTime >= 0.25 {
            lastBroadcastTime = now
            publishState(lastError: nil)
        }
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleCountdownTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func handleCountdownTick() {
        guard isLocked else { return }
        if let expiresAt, Date() >= expiresAt {
            unlockAndTerminate()
            return
        }
        model.remainingSeconds = remainingSeconds()
        publishState(lastError: nil)
    }

    private func remainingSeconds() -> Int? {
        guard isLocked, let expiresAt else { return nil }
        return max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
    }

    private func resolvedAppearance(_ raw: String) -> NSAppearance? {
        switch raw {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    private func showOverlay(appearance: String) {
        model.blockedCount = blockedKeyCount
        model.remainingSeconds = remainingSeconds()

        if panel == nil {
            let view = HelperOverlayView(model: model) { [weak self] in
                self?.unlockAndTerminate()
            }
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 388, height: 248),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.contentViewController = hosting
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            p.appearance = resolvedAppearance(appearance)
            p.center()
            panel = p
        } else {
            panel?.appearance = resolvedAppearance(appearance)
        }
        panel?.orderFrontRegardless()
    }

    private func syncOverlay(appearance: String) {
        model.blockedCount = blockedKeyCount
        model.remainingSeconds = remainingSeconds()
        panel?.appearance = resolvedAppearance(appearance)
        panel?.orderFrontRegardless()
    }

    private func tearDownLock(writeState: Bool) {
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
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil

        isLocked = false
        expiresAt = nil
        if writeState {
            publishState(lastError: nil)
        }
    }

    private func unlockAndTerminate() {
        tearDownLock(writeState: true)
        terminateSoon()
    }

    private func publishState(lastError: String?) {
        let state = KeyLockStatePayload(
            isLocked: isLocked,
            blockedKeyCount: blockedKeyCount,
            expiresAtEpoch: expiresAt?.timeIntervalSince1970,
            accessibilityGranted: AXIsProcessTrusted(),
            inputMonitoringGranted: CGPreflightListenEventAccess(),
            helperPID: ProcessInfo.processInfo.processIdentifier,
            helperVersion: KeyLockProtocol.helperVersion,
            lastRequestID: lastRequestID,
            lastError: lastError
        )
        let dir = KeyLockProtocol.supportDirectoryURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: KeyLockProtocol.stateFileURL(), options: .atomic)
        }
        DistributedNotificationCenter.default().postNotificationName(
            KeyLockProtocol.stateChangedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func terminateSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.terminate(nil)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = KeyLockHelperDelegate()
    app.delegate = delegate
    app.run()
}
