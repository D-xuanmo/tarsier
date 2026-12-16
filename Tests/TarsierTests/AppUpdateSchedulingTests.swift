import AppKit
import Combine
import Testing
@testable import Tarsier

@MainActor
final class AppUpdateSchedulingTests {
    private let suite = "TarsierUpdateTests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let notifications = NotificationCenter()
    private let interval: TimeInterval = 12 * 3600
    private var now = Date()
    private var requests = 0
    private var result = AppUpdateManager.FetchOutcome.upToDate(latestVersion: "0.9", note: nil)
    @Published private var enabled = true

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    private func manager(currentVersion: String = "0.9") -> AppUpdateManager {
        AppUpdateManager(
            defaults: defaults,
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
            currentVersion: currentVersion,
            trust: .adHoc,
            now: { self.now },
            fetch: { _, _ in
                self.requests += 1
                return self.result
            }
        )
    }

    private func start(_ manager: AppUpdateManager) {
        manager.startAutomaticChecks(enabled: $enabled, notifications: notifications)
    }

    private func wake(_ manager: AppUpdateManager) async {
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        // 通知通过主队列投递。等这次通知先入队并处理，再等它实际启动的请求。
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await manager.activeCheckTask?.value
    }

    private func release() throws -> AppReleaseInfo {
        let url = "https://github.com/D-xuanmo/tarsier/releases/download/v1.0/"
        let package = ["name": "Tarsier.zip", "browser_download_url": url + "Tarsier.zip",
                       "digest": "sha256:" + String(repeating: "a", count: 64)]
        let checksum = ["name": "SHA256SUMS.txt", "browser_download_url": url + "SHA256SUMS.txt"]
        let data = try JSONSerialization.data(withJSONObject: ["tag_name": "v1.0", "assets": [package, checksum]])
        guard case .updateAvailable(let release) = try AppUpdateManager.parseRelease(
            data, currentVersion: "0.9", trust: .adHoc
        ) else { throw AppUpdateFailure.invalidResponse }
        return release
    }

    @Test func timerUsesRemainingTimeSinceLastSuccess() async throws {
        let previous = Date().addingTimeInterval(-interval + 0.5)
        defaults.set(previous.timeIntervalSince1970, forKey: "last_update_check_ts")
        let manager = manager()
        now = Date()
        start(manager)
        start(manager)
        #expect(requests == 0)
        now = previous.addingTimeInterval(interval + 1)
        for _ in 0..<300 where requests == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(requests == 1)
        #expect(manager.lastCheckedAt == now)
    }

    @Test func wakeCatchesUpOnceAndManualSuccessResetsDeadline() async {
        let manager = manager()
        start(manager)
        await manager.activeCheckTask?.value
        #expect(requests == 1)
        now.addTimeInterval(interval - 1)
        await wake(manager)
        #expect(requests == 1)
        manager.checkForUpdates()
        await manager.activeCheckTask?.value
        #expect(requests == 2)
        now.addTimeInterval(interval - 1)
        await wake(manager)
        #expect(requests == 2)
        now.addTimeInterval(1)
        await wake(manager)
        #expect(requests == 3)
        now.addTimeInterval(5 * interval)
        notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        await wake(manager)
        #expect(requests == 4)
        #expect(manager.lastCheckedAt == now)
    }

    @Test func disablingChecksCancelsBackgroundWorkAndLeavesManualChecksAvailable() async {
        let manager = manager()
        start(manager)
        enabled = false
        await wake(manager)
        #expect(requests == 0)
        manager.checkForUpdates()
        await manager.activeCheckTask?.value
        #expect(requests == 1)
        now.addTimeInterval(interval)
        await wake(manager)
        #expect(requests == 1)
        enabled = true
        await manager.activeCheckTask?.value
        #expect(requests == 2)
    }

    @Test func simultaneousManualCheckSharesBackgroundRequestAndReportsFailure() async {
        result = .failed(.noInternet)
        let manager = manager()
        start(manager)
        manager.checkForUpdates()
        enabled = false
        await wake(manager)
        #expect(requests == 1)
        #expect(manager.status == .failed(error: .noInternet, checkedAt: now))
        #expect(manager.lastCheckedAt == nil)
    }

    @Test func failedManualRefreshKeepsPendingReleaseAndItsLastSuccessfulCheck() async throws {
        let release = try release()
        let instance = manager()
        result = .updateAvailable(release)
        instance.checkForUpdates()
        await instance.activeCheckTask?.value
        let previous = instance.status
        let last = instance.lastCheckedAt

        now.addTimeInterval(60)
        result = .failed(.noInternet)
        instance.checkForUpdates()
        await instance.activeCheckTask?.value
        #expect(instance.status == previous)
        #expect(instance.shouldShowUpdateDot)
        #expect(instance.refreshError == .noInternet)
        #expect(instance.lastCheckedAt == last)
        #expect(manager().availableRelease == release)

        result = .upToDate(latestVersion: "0.9", note: nil)
        instance.checkForUpdates()
        await instance.activeCheckTask?.value
        #expect(instance.refreshError == nil)
        #expect(!instance.shouldShowUpdateDot)
    }

    @Test func cancellingBeforeTransferRestoresTheOfferWithoutStartingAnotherDownload() async throws {
        let release = try release()
        result = .updateAvailable(release)
        let instance = manager()
        instance.checkForUpdates()
        await instance.activeCheckTask?.value
        try #require(instance.availableRelease == release)
        instance.startUpdate(for: release)
        #expect(instance.isDownloading)
        instance.cancelDownload()
        for _ in 0..<100 where instance.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(instance.availableRelease == release)
        #expect(!instance.isUpdating)
        let restarted = manager()
        #expect(restarted.availableRelease == release)
        #expect(!restarted.isUpdating)
        #expect(requests == 1)
    }

    @Test func availableUpdateSurvivesRestartAndFailedChecksUntilItIsInstalledOrWithdrawn() async throws {
        let release = try release()
        result = .updateAvailable(release)
        do {
            let first = manager()
            start(first)
            await first.activeCheckTask?.value
            #expect(first.shouldShowUpdateDot)
            #expect(!first.isUpdating)
        }
        let next = manager()
        #expect(next.availableRelease == release)
        #expect(!next.isUpdating)
        #expect(!next.isReadyToInstall)
        let last = next.lastCheckedAt
        result = .failed(.timedOut)
        now.addTimeInterval(interval + 1)
        start(next)
        await next.activeCheckTask?.value
        #expect(requests == 2)
        #expect(next.lastCheckedAt == last)
        #expect(next.availableRelease == release)
        #expect(manager().availableRelease == release)
        result = .upToDate(latestVersion: "0.9", note: nil)
        next.checkForUpdates()
        await next.activeCheckTask?.value
        #expect(!manager().hasUpdateAvailable)
        result = .updateAvailable(release)
        next.checkForUpdates()
        await next.activeCheckTask?.value
        #expect(manager(currentVersion: "1.0").availableRelease == nil)
        #expect(!manager().hasUpdateAvailable)
    }
}
