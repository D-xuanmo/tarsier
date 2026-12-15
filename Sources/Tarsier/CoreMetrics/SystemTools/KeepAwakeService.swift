import Foundation
import IOKit.pwr_mgt

/// 基于原生 IOKit `IOPMAssertion` 的防休眠服务（零权限、零副作用、退出自动释放）
@MainActor
final class KeepAwakeService {
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion: Bool = false
    private var countdownTimer: Timer? = nil

    private(set) var isActive: Bool = false
    private(set) var mode: KeepAwakeMode = .systemAndDisplay
    private(set) var expiresAt: Date? = nil

    var onStateChange: (() -> Void)?

    var remainingSeconds: Int? {
        guard isActive, let expiresAt else { return nil }
        return max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
    }

    @discardableResult
    func start(mode: KeepAwakeMode, duration: KeepAwakeDuration) -> Bool {
        stop(notify: false)

        let assertionType: CFString = {
            switch mode {
            case .systemAndDisplay:
                return kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
            case .systemOnly:
                return kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
            }
        }()

        let reason = "Tarsier Keep Awake" as CFString
        var newID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &newID
        )
        guard status == kIOReturnSuccess else {
            return false
        }

        assertionID = newID
        hasAssertion = true
        self.mode = mode
        isActive = true

        if let secs = duration.seconds {
            expiresAt = Date().addingTimeInterval(secs)
            startCountdownTimer()
        } else {
            expiresAt = nil
        }

        onStateChange?()
        return true
    }

    func stop(notify: Bool = true) {
        countdownTimer?.invalidate()
        countdownTimer = nil

        if hasAssertion {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            hasAssertion = false
        }

        let wasActive = isActive
        isActive = false
        expiresAt = nil

        if notify && wasActive {
            onStateChange?()
        }
    }

    private func startCountdownTimer() {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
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

    deinit {
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
        }
    }
}
