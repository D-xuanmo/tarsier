import Foundation
import Combine
import AppKit
import CryptoKit
import Security

enum UpdateTrust: Equatable, Sendable {
    case adHoc
    case publisher(String)

    static let current: UpdateTrust? = {
        var code: SecCode?
        var signed: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed else { return nil }
        return identity(of: signed)
    }()

    static func identity(of signed: SecStaticCode) -> UpdateTrust? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(signed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let metadata = info as? [String: Any],
              metadata[kSecCodeInfoIdentifier as String] as? String == "com.tarsier.monitor",
              let flags = metadata[kSecCodeInfoFlags as String] as? NSNumber else { return nil }

        // 只有系统明确标为临时签名的构建可使用此路径。读取失败或缺少团队信息不能降级。
        if SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc),
           metadata[kSecCodeInfoTeamIdentifier as String] == nil {
            return .adHoc
        }

        var requirement: SecRequirement?
        var expression: CFString?
        guard let team = metadata[kSecCodeInfoTeamIdentifier as String] as? String,
              team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              SecCodeCopyDesignatedRequirement(signed, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &expression) == errSecSuccess, let expression else { return nil }
        return .publisher("(\(expression)) and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"")
    }

    func requirement(for version: String) -> String? {
        guard version.first?.isNumber == true,
              version.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) else { return nil }
        let app = "identifier \"com.tarsier.monitor\" and info[CFBundleShortVersionString] = \"\(version)\""
        switch self {
        case .adHoc: return app
        case .publisher(let publisher): return "\(publisher) and \(app)"
        }
    }

    static func checksum(in manifest: String, for asset: String) -> String? {
        var match: String?
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            guard name == asset else { continue }
            guard match == nil, parts[0].utf8.count == 64, parts[0].allSatisfy(\.isHexDigit) else { return nil }
            match = parts[0].lowercased()
        }
        return match
    }
}

enum TarsierLinks {
    static let repositoryURLString = "https://github.com/D-xuanmo/tarsier"
    static let repositoryURL = URL(string: repositoryURLString)!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/D-xuanmo/tarsier/releases/latest")!

    @MainActor
    static func openRepository() {
        NSWorkspace.shared.open(repositoryURL)
    }
}

struct AppReleaseInfo: Equatable, Sendable {
    let releaseData: Data
    let version: String
    let tagName: String
    let title: String
    let notes: String
    let publishedAt: Date?
    let downloadURL: URL
    let downloadAssetSize: Int64?
    let assetDigest: String?
    let checksumURL: URL
    let signatureRequirement: String

    func matchesPackage(of other: AppReleaseInfo) -> Bool {
        downloadURL == other.downloadURL && assetDigest == other.assetDigest &&
        downloadAssetSize == other.downloadAssetSize && signatureRequirement == other.signatureRequirement
    }
}

struct StagedAppUpdate: Equatable, Sendable {
    var release: AppReleaseInfo
    let stagingDirectory: URL
    let appBundleURL: URL
    let archiveSHA256: String
    let executableSHA256: String
    let targetInstallURL: URL
    let replacesCurrentBundle: Bool
}

enum AppUpdateNote: Equatable, Sendable {
    case noPublishedRelease

    @MainActor
    var localizedText: String {
        switch self {
        case .noPublishedRelease:
            return L10n.t("仓库暂未发布 Release", "No releases published yet")
        }
    }
}

enum AppUpdateFailure: Error, Equatable, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)
    case cancelled
    case noInternet
    case timedOut
    case cannotConnect
    case networkError(Int)
    case parseFailed
    case noDownloadableAsset
    case downloadFailed(String)
    case cachedPackageUnavailable
    case missingChecksum
    case invalidPublisher
    case checksumMismatch
    case extractFailed(String)
    case invalidAppBundle
    case installFailed(String)

    @MainActor
    var localizedMessage: String {
        switch self {
        case .invalidResponse:
            return L10n.t("服务器响应异常", "Invalid server response")
        case .rateLimited:
            return L10n.t("GitHub API 请求受限，请稍后再试", "GitHub API rate limit exceeded. Please try again later.")
        case .httpStatus(let code):
            return L10n.t("GitHub 返回状态码 \(code)", "GitHub returned status code \(code)")
        case .cancelled:
            return L10n.t("已取消更新", "Update cancelled")
        case .noInternet:
            return L10n.t("当前网络不可用", "No internet connection")
        case .timedOut:
            return L10n.t("连接 GitHub 超时", "Connection to GitHub timed out")
        case .cannotConnect:
            return L10n.t("无法连接到 GitHub", "Unable to connect to GitHub")
        case .networkError(let code):
            return L10n.t("网络请求失败 (\(code))", "Network request failed (\(code))")
        case .parseFailed:
            return L10n.t("解析版本信息失败", "Failed to parse version info")
        case .noDownloadableAsset:
            return L10n.t("该版本未提供可自动安装的安装包", "No auto-installable package found for this release")
        case .downloadFailed(let reason):
            return L10n.t("下载更新包失败：\(reason)", "Download failed: \(reason)")
        case .cachedPackageUnavailable:
            return L10n.t("已下载的安装包不可用，请重新下载。", "The saved package is unavailable. Download it again.")
        case .missingChecksum:
            return L10n.t("无法获取有效的安装包校验值，已停止更新", "No valid checksum available. Update stopped.")
        case .invalidPublisher:
            return L10n.t("无法验证应用签名或版本，已停止更新", "Could not verify the app signature or version. Update stopped.")
        case .checksumMismatch:
            return L10n.t("安装包 SHA256 校验失败，已中止更新", "Package SHA256 verification failed. Update aborted.")
        case .extractFailed(let reason):
            return L10n.t("解压更新包失败：\(reason)", "Failed to extract update package: \(reason)")
        case .invalidAppBundle:
            return L10n.t("更新包内未找到有效的 Tarsier.app", "Valid Tarsier.app bundle not found in update package")
        case .installFailed(let reason):
            return L10n.t("安装更新失败：\(reason)", "Failed to install update: \(reason)")
        }
    }
}

enum AppUpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(latestVersion: String, checkedAt: Date, note: AppUpdateNote?)
    case updateAvailable(AppReleaseInfo, checkedAt: Date)
    case downloading(AppReleaseInfo, progress: Double?, receivedBytes: Int64, totalBytes: Int64?)
    case preparing(AppReleaseInfo)
    case downloaded(AppReleaseInfo, error: AppUpdateFailure?)
    case readyToInstall(StagedAppUpdate)
    case installing(AppReleaseInfo)
    case failed(error: AppUpdateFailure, checkedAt: Date)
    case installFailed(AppReleaseInfo, error: AppUpdateFailure)
}

@MainActor
final class AppUpdateManager: ObservableObject {
    static let shared = AppUpdateManager()

    private let defaults: UserDefaults
    private let cacheDirectory: URL
    private let trust: UpdateTrust?
    private let now: () -> Date
    private let fetch: @MainActor (String, UpdateTrust?) async -> FetchOutcome
    private let fetchChecksum: @MainActor (AppReleaseInfo, String) async throws -> String
    private let lastCheckKey = "last_update_check_ts"
    private let pendingUpdateKey = "pending_update"
    private static let checkInterval: TimeInterval = 12 * 3600
    private var checkTimer: Timer?
    private var observations = Set<AnyCancellable>()
    private var autoCheckEnabled = false

    @Published private(set) var status: AppUpdateStatus = .idle
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var refreshError: AppUpdateFailure?

    private(set) var activeCheckTask: Task<Void, Never>?
    private var activeUpdateTask: Task<Void, Never>?
    private var activeDownloader: ReleaseAssetDownloader?
    private var restartWindowController: UpdateConfirmationWindowController?
    private(set) var isRelaunching = false

    let currentVersion: String

    var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "1"
    }

    var isChecking: Bool {
        if case .checking = status { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = status { return true }
        return false
    }

    var isPreparing: Bool {
        if case .preparing = status { return true }
        return false
    }

    var isInstalling: Bool {
        if case .installing = status { return true }
        return false
    }

    var isUpdating: Bool {
        isDownloading || isPreparing || isInstalling
    }

    var isReadyToInstall: Bool {
        if case .readyToInstall = status { return true }
        return false
    }

    var availableRelease: AppReleaseInfo? {
        switch status {
        case .updateAvailable(let info, _),
             .downloading(let info, _, _, _),
             .preparing(let info),
             .downloaded(let info, _),
             .installing(let info),
             .installFailed(let info, _):
            return info
        case .readyToInstall(let staged):
            return staged.release
        default:
            return nil
        }
    }

    var hasUpdateAvailable: Bool {
        availableRelease != nil
    }

    /// 控制界面黄色圆点提示：有可用更新、已下载待重启、或上次更新失败待重试时显示
    var shouldShowUpdateDot: Bool {
        switch status {
        case .updateAvailable, .downloaded, .readyToInstall, .installFailed:
            return true
        default:
            return false
        }
    }

    var downloadProgress: Double? {
        if case .downloading(_, let progress, _, _) = status {
            return progress
        }
        return nil
    }

    init(
        defaults: UserDefaults = .standard,
        cacheDirectory: URL = URL.cachesDirectory.appending(path: "com.tarsier.monitor/Updates"),
        currentVersion: String? = nil,
        trust: UpdateTrust? = UpdateTrust.current,
        now: @escaping () -> Date = Date.init,
        fetch: (@MainActor (String, UpdateTrust?) async -> FetchOutcome)? = nil,
        fetchChecksum: (@MainActor (AppReleaseInfo, String) async throws -> String)? = nil
    ) {
        self.defaults = defaults
        self.cacheDirectory = cacheDirectory
        self.currentVersion = currentVersion ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "0.0.1"
        self.trust = trust
        self.now = now
        self.fetch = fetch ?? Self.fetchUpdateOutcome
        self.fetchChecksum = fetchChecksum ?? Self.fetchExpectedSHA256
        let ts = defaults.double(forKey: lastCheckKey)
        if ts > 0, ts.isFinite {
            lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
        restorePendingUpdate()
    }

    deinit {
        checkTimer?.invalidate()
    }

    // MARK: - Automatic checks

    func startAutomaticChecks(enabled: Published<Bool>.Publisher, notifications: NotificationCenter) {
        guard observations.isEmpty else { return }
        notifications.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkAutomaticallyIfDue() }
            .store(in: &observations)
        enabled.removeDuplicates().sink { [weak self] enabled in
            guard let self else { return }
            self.autoCheckEnabled = enabled
            if !enabled { self.cancelBackgroundCheck() }
            self.checkAutomaticallyIfDue()
        }.store(in: &observations)
    }

    // 每次只安排下一个到期点。手动检查成功也会重算，唤醒时只补查一次。
    private func checkAutomaticallyIfDue(afterFailure: Bool = false) {
        checkTimer?.invalidate()
        checkTimer = nil
        guard autoCheckEnabled, activeCheckTask == nil, !isUpdating,
              restartWindowController == nil else { return }
        let now = now()
        if let last = lastCheckedAt, last <= now, now.timeIntervalSince(last) < Self.checkInterval {
            scheduleCheck(at: last.addingTimeInterval(Self.checkInterval))
        } else if afterFailure {
            // 保留上次成功时间，避免已过期的定时器反复请求。下次唤醒仍可补查。
            scheduleCheck(at: now.addingTimeInterval(Self.checkInterval))
        } else {
            checkForUpdates(userInitiated: false)
        }
    }

    private func scheduleCheck(at date: Date) {
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.checkAutomaticallyIfDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        checkTimer = timer
    }

    private func cancelBackgroundCheck() {
        guard !isChecking else { return }
        activeCheckTask?.cancel()
        activeCheckTask = nil
    }

    func checkForUpdates(userInitiated: Bool = true) {
        guard !isUpdating, restartWindowController == nil else { return }
        let previous = status
        // 如果用户点检查时已有后台请求，直接显示这次请求的进度和结果。
        if userInitiated {
            refreshError = nil
            status = .checking
        }
        guard activeCheckTask == nil else { return }
        checkTimer?.invalidate()
        checkTimer = nil
        activeCheckTask = Task { [weak self, fetch, currentVersion, trust] in
            guard !Task.isCancelled else { return }
            let outcome = await fetch(currentVersion, trust)
            guard let self, !Task.isCancelled else { return }
            self.activeCheckTask = nil
            self.finishCheck(outcome, previous: previous)
        }
    }

    private func finishCheck(_ outcome: FetchOutcome, previous: AppUpdateStatus) {
        let now = now()
        switch outcome {
        case .failed(let error):
            if isChecking {
                switch previous {
                case .updateAvailable, .downloaded, .readyToInstall, .installFailed:
                    // 复查失败不代表已知版本已撤回，保留原操作并单独显示错误。
                    refreshError = error
                    status = previous
                default:
                    status = .failed(error: error, checkedAt: now)
                }
            }
            checkAutomaticallyIfDue(afterFailure: true)
            return

        case .upToDate(let latest, let note):
            savePendingUpdate(nil)
            status = .upToDate(latestVersion: latest, checkedAt: now, note: note)

        case .updateAvailable(let release):
            switch previous {
            case .readyToInstall(var staged) where staged.release.matchesPackage(of: release) &&
                FileManager.default.fileExists(atPath: staged.appBundleURL.path):
                staged.release = release
                markReadyToInstall(staged)
            case .downloaded(let old, _) where old.matchesPackage(of: release):
                if let saved = savedArchive(for: release), let checksum = pendingChecksum {
                    savePendingUpdate(release, directory: saved.deletingLastPathComponent(), sha256: checksum)
                    status = .downloaded(release, error: nil)
                } else {
                    savePendingUpdate(release)
                    status = .installFailed(release, error: .cachedPackageUnavailable)
                }
            default:
                savePendingUpdate(release)
                status = .updateAvailable(release, checkedAt: now)
            }
        }
        refreshError = nil
        lastCheckedAt = now
        defaults.set(now.timeIntervalSince1970, forKey: lastCheckKey)
        checkAutomaticallyIfDue()
    }

    // MARK: - Pending updates

    // 只保存 Release 原始数据、缓存子目录的 UUID 和已验证的安装包摘要。
    // 安装目标、下载链接和签名要求始终按当前运行环境重新确定。
    private var pendingDirectory: URL? {
        guard let name = defaults.dictionary(forKey: pendingUpdateKey)?["directory"] as? String,
              let id = UUID(uuidString: name) else { return nil }
        return cacheDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private var pendingChecksum: String? {
        defaults.dictionary(forKey: pendingUpdateKey)?["sha256"] as? String
    }

    private func savedArchive(for release: AppReleaseInfo) -> URL? {
        guard let saved = pendingDirectory?.appendingPathComponent(release.downloadURL.lastPathComponent),
              FileManager.default.fileExists(atPath: saved.path) else { return nil }
        return saved
    }

    private func savePendingUpdate(_ release: AppReleaseInfo?, directory: URL? = nil, sha256: String? = nil) {
        if let previous = pendingDirectory, previous.lastPathComponent != directory?.lastPathComponent {
            Self.cleanupDirectory(previous)
        }
        guard let release else {
            defaults.removeObject(forKey: pendingUpdateKey)
            return
        }
        var pending: [String: Any] = ["release": release.releaseData]
        pending["directory"] = directory?.lastPathComponent
        pending["sha256"] = sha256
        defaults.set(pending, forKey: pendingUpdateKey)
    }

    func markReadyToInstall(_ staged: StagedAppUpdate) {
        savePendingUpdate(staged.release, directory: staged.stagingDirectory, sha256: staged.archiveSHA256)
        status = .readyToInstall(staged)
    }

    private func restorePendingUpdate() {
        guard let pending = defaults.dictionary(forKey: pendingUpdateKey) else { return }
        guard let data = pending["release"] as? Data,
              let lastCheckedAt,
              case .updateAvailable(let release) = try? Self.parseRelease(data, currentVersion: currentVersion, trust: trust)
        else {
            savePendingUpdate(nil)
            return
        }
        guard let directory = pendingDirectory, let sha256 = pendingChecksum else {
            // 意外退出留下的半成品不能继续使用。
            if pending["directory"] != nil { savePendingUpdate(release) }
            status = .updateAvailable(release, checkedAt: lastCheckedAt)
            return
        }

        // 缓存只用于恢复下载状态。跨进程不复用解压出的可执行文件，也不从偏好设置恢复安装权限。
        let archive = directory.appendingPathComponent(release.downloadURL.lastPathComponent)
        status = .preparing(release)
        activeUpdateTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) {
                    try Self.verifyArchive(release: release, archiveURL: archive, expectedSHA256: sha256)
                    Self.cleanupDirectory(directory.appendingPathComponent("extracted"))
                }.value
                self?.status = .downloaded(release, error: nil)
            } catch {
                self?.savePendingUpdate(release)
                self?.status = .installFailed(release, error: error as? AppUpdateFailure ?? .cachedPackageUnavailable)
            }
            self?.activeUpdateTask = nil
            self?.checkAutomaticallyIfDue()
        }
    }

    /// 仅由用户发起。继续更新时重新获取校验清单，用已下载的原包在新目录中验证并解压。
    func startUpdate(for release: AppReleaseInfo) {
        guard !isUpdating, availableRelease == release else { return }
        if isReadyToInstall {
            presentRestartConfirmation()
            return
        }

        cancelBackgroundCheck()
        refreshError = nil
        let stagingRoot = cacheDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let filename = release.downloadURL.lastPathComponent
        let archive = stagingRoot.appendingPathComponent(filename)
        let cached: URL?
        if case .downloaded = status {
            guard let saved = savedArchive(for: release) else {
                savePendingUpdate(release)
                status = .installFailed(release, error: .cachedPackageUnavailable)
                checkAutomaticallyIfDue()
                return
            }
            cached = saved
            status = .preparing(release)
        } else {
            cached = nil
            status = .downloading(release, progress: 0, receivedBytes: 0, totalBytes: release.downloadAssetSize)
        }

        activeUpdateTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeDownloader = nil
                self.activeUpdateTask = nil
                self.checkAutomaticallyIfDue()
            }
            do {
                try Task.checkCancellation()
                if cached == nil {
                    try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                    self.savePendingUpdate(release, directory: stagingRoot)
                    try await self.download(release, to: archive)
                    try Task.checkCancellation()
                    self.activeDownloader = nil
                    self.status = .preparing(release)
                }

                let checksum: String
                do {
                    checksum = try await self.fetchChecksum(release, self.currentVersion)
                } catch let failure as AppUpdateFailure where cached != nil {
                    // 离线时保留原包，让用户稍后重试校验。
                    self.status = .downloaded(release, error: failure)
                    return
                }
                let staged = try await Task.detached(priority: .userInitiated) {
                    if let cached {
                        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: cached, to: archive)
                    }
                    return try Self.verifyAndExtractUpdate(
                        release: release, archiveURL: archive, stagingDirectory: stagingRoot, expectedSHA256: checksum
                    )
                }.value
                self.markReadyToInstall(staged)
                self.presentRestartConfirmation()
            } catch {
                if cached != nil { Self.cleanupDirectory(stagingRoot) }
                self.savePendingUpdate(release)
                if error is CancellationError || error as? AppUpdateFailure == .cancelled {
                    self.status = .updateAvailable(release, checkedAt: self.lastCheckedAt ?? self.now())
                } else {
                    let failure = error as? AppUpdateFailure ?? .downloadFailed(error.localizedDescription)
                    self.status = .installFailed(release, error: failure)
                }
            }
        }
    }

    private func download(_ release: AppReleaseInfo, to archive: URL) async throws {
        let downloader = ReleaseAssetDownloader(currentVersion: currentVersion)
        activeDownloader = downloader
        try await downloader.download(from: release.downloadURL, to: archive, expectedBytes: release.downloadAssetSize) {
            [weak self] received, total in
            Task { @MainActor [weak self] in
                guard let self, self.activeDownloader === downloader, self.isDownloading else { return }
                let effectiveTotal = (total ?? release.downloadAssetSize).flatMap { $0 > 0 ? $0 : nil }
                let progress = effectiveTotal.map { min(1.0, max(0.0, Double(received) / Double($0))) }
                self.status = .downloading(release, progress: progress, receivedBytes: received, totalBytes: effectiveTotal)
            }
        }
    }

    func cancelDownload() {
        guard isDownloading else { return }
        activeDownloader?.cancel()
        activeUpdateTask?.cancel()
    }

    /// 弹出原生风格的确认重启窗口（支持 Markdown 渲染与滚动浏览）
    func presentRestartConfirmation() {
        guard case .readyToInstall(let staged) = status else { return }
        cancelBackgroundCheck()
        refreshError = nil

        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
            restartWindowController?.close()
            restartWindowController = nil
            savePendingUpdate(staged.release)
            status = .installFailed(staged.release, error: .invalidAppBundle)
            checkAutomaticallyIfDue()
            return
        }

        let controller = restartWindowController ?? UpdateConfirmationWindowController()
        restartWindowController = controller

        controller.show(
            staged: staged,
            currentVersion: currentVersion,
            onConfirmRestart: { [weak self] in
                self?.installAndRelaunch(staged)
            },
            onDismiss: { [weak self] in
                self?.restartWindowController = nil
                self?.checkAutomaticallyIfDue()
            }
        )
    }

    private func installAndRelaunch(_ staged: StagedAppUpdate) {
        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
            savePendingUpdate(staged.release)
            status = .installFailed(staged.release, error: .invalidAppBundle)
            return
        }

        // 在替换应用或启动独立更新脚本前完成温控确认。取消时保留待安装的更新。
        guard !isInstalling, TarsierAppDelegate.confirmFanControlBeforeQuit() == .terminateNow else { return }
        status = .installing(staged.release)

        let targetURL = staged.targetInstallURL
        let canDirect = Self.canDirectInstall(to: targetURL)
        let currentPID = ProcessInfo.processInfo.processIdentifier

        if canDirect {
            do {
                try Self.launchDetachedSwapAndRelaunch(oldPID: currentPID, staged: staged)
                quitForRelaunch()
            } catch {
                status = .installFailed(staged.release, error: .installFailed(error.localizedDescription))
            }
        } else {
            // 目标路径需要管理员权限（如 root 所有的 /Applications/Tarsier.app）：先通过系统授权替换，再重启
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Self.performPrivilegedInstall(staged)
                }.value

                await MainActor.run {
                    guard let self else { return }
                    defer { self.checkAutomaticallyIfDue() }
                    switch result {
                    case .success:
                        do {
                            try Self.launchDetachedRelaunchOnly(
                                oldPID: currentPID,
                                targetAppURL: targetURL,
                                stagingDirectory: staged.stagingDirectory
                            )
                            self.quitForRelaunch()
                        } catch {
                            self.status = .installFailed(staged.release, error: .installFailed(error.localizedDescription))
                        }
                    case .cancelled:
                        self.status = .readyToInstall(staged)
                    case .failed(let message):
                        self.status = .installFailed(staged.release, error: .installFailed(message))
                    }
                }
            }
        }
    }

    private func quitForRelaunch() {
        isRelaunching = true
        defer { isRelaunching = false }
        NSApp.terminate(nil)
    }

    // MARK: - Networking & Parsing

    enum FetchOutcome: Equatable, Sendable {
        case upToDate(latestVersion: String, note: AppUpdateNote?)
        case updateAvailable(AppReleaseInfo)
        case failed(AppUpdateFailure)
    }

    private struct GitHubReleaseDTO: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String
            let size: Int64?
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size, digest
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let publishedAt: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case publishedAt = "published_at"
            case draft
            case prerelease
            case assets
        }
    }

    nonisolated fileprivate static func makeRequest(url: URL, currentVersion: String, acceptGitHubJSON: Bool = true) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if acceptGitHubJSON {
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        req.setValue("Tarsier/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        return req
    }

    private static func fetchUpdateOutcome(currentVersion: String, trust: UpdateTrust?) async -> FetchOutcome {
        let session = URLSession.shared
        let releaseReq = makeRequest(url: TarsierLinks.latestReleaseAPIURL, currentVersion: currentVersion)

        do {
            let (data, response) = try await session.data(for: releaseReq)
            guard let http = response as? HTTPURLResponse else {
                return .failed(.invalidResponse)
            }

            switch http.statusCode {
            case 200:
                return try parseRelease(data, currentVersion: currentVersion, trust: trust)
            case 404:
                // 单独的 Git 标签没有可验证的安装包。
                return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
            case 403:
                return .failed(.rateLimited)

            default:
                return .failed(.httpStatus(http.statusCode))
            }
        } catch is CancellationError {
            return .failed(.cancelled)
        } catch let urlError as URLError {
            return .failed(mapURLError(urlError))
        } catch {
            return .failed(.parseFailed)
        }
    }

    static func parseRelease(_ data: Data, currentVersion: String, trust: UpdateTrust?) throws -> FetchOutcome {
        let dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        let version = normalizeVersion(dto.tagName)
        guard dto.draft != true, dto.prerelease != true, version.first?.isNumber == true else {
            return .failed(.invalidResponse)
        }
        guard compareVersions(version, currentVersion) > 0 else {
            return .upToDate(latestVersion: version, note: nil)
        }
        guard let trust, let requirement = trust.requirement(for: version) else {
            return .failed(.invalidPublisher)
        }

        // 安装包和校验清单必须来自本仓库的同一发布版本。
        let assets = dto.assets ?? []
        let base = "\(TarsierLinks.repositoryURLString)/releases/download/\(dto.tagName)/"
        func assetURL(_ asset: GitHubReleaseDTO.Asset) -> URL? {
            guard asset.name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }),
                  asset.browserDownloadURL == base + asset.name else { return nil }
            return URL(string: asset.browserDownloadURL)
        }

        guard let package = assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
                ?? assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") }),
              let downloadURL = assetURL(package) else { return .failed(.noDownloadableAsset) }
        guard let manifest = assets.first(where: { $0.name.lowercased() == "sha256sums.txt" }),
              let checksumURL = assetURL(manifest) else { return .failed(.missingChecksum) }

        // 临时签名没有可跨版本验证的团队身份，同时要求 Release API 的独立摘要字段。
        if let digest = package.digest {
            guard digest.hasPrefix("sha256:"), digest.utf8.count == 71,
                  digest.dropFirst(7).allSatisfy(\.isHexDigit) else { return .failed(.missingChecksum) }
        } else if trust == .adHoc {
            return .failed(.missingChecksum)
        }

        return .updateAvailable(AppReleaseInfo(
            releaseData: data,
            version: version,
            tagName: dto.tagName,
            title: dto.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? dto.tagName,
            notes: (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: parseISO8601(dto.publishedAt),
            downloadURL: downloadURL,
            downloadAssetSize: package.size,
            assetDigest: package.digest?.lowercased(),
            checksumURL: checksumURL,
            signatureRequirement: requirement
        ))
    }

    nonisolated fileprivate static func mapURLError(_ urlError: URLError) -> AppUpdateFailure {
        switch urlError.code {
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet, .networkConnectionLost:
            return .noInternet
        case .timedOut:
            return .timedOut
        case .cannotFindHost, .cannotConnectToHost:
            return .cannotConnect
        default:
            return .networkError(urlError.code.rawValue)
        }
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    // MARK: - Verify, Extract & Install

    nonisolated private static func verifyArchive(
        release: AppReleaseInfo, archiveURL: URL, expectedSHA256: String
    ) throws {
        let directory = archiveURL.deletingLastPathComponent()
        guard let parent = try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]),
              parent.isSymbolicLink != true,
              let values = try? archiveURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            throw AppUpdateFailure.cachedPackageUnavailable
        }
        guard release.assetDigest == nil || release.assetDigest == "sha256:" + expectedSHA256,
              try computeSHA256(for: archiveURL) == expectedSHA256 else {
            throw AppUpdateFailure.checksumMismatch
        }
    }

    nonisolated static func verifyAndExtractUpdate(
        release: AppReleaseInfo,
        archiveURL: URL,
        stagingDirectory: URL,
        expectedSHA256: String
    ) throws -> StagedAppUpdate {
        try Task.checkCancellation()

        try verifyArchive(release: release, archiveURL: archiveURL, expectedSHA256: expectedSHA256)
        try Task.checkCancellation()

        // 2. 解压安装包 (.zip 或 .dmg)
        let extractDir = stagingDirectory.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let lowerExt = archiveURL.pathExtension.lowercased()
        if lowerExt == "zip" {
            let res = runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archiveURL.path, extractDir.path])
            guard res.exitCode == 0 else {
                throw AppUpdateFailure.extractFailed(res.output.nonEmpty ?? "ditto exit \(res.exitCode)")
            }
        } else if lowerExt == "dmg" {
            let mountDir = stagingDirectory.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
            let attachRes = runProcess(
                "/usr/bin/hdiutil",
                arguments: ["attach", archiveURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
            )
            guard attachRes.exitCode == 0 else {
                throw AppUpdateFailure.extractFailed(attachRes.output.nonEmpty ?? "hdiutil attach failed")
            }
            defer {
                _ = runProcess("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
            }

            guard let mountedApp = findAppBundle(in: mountDir) else {
                throw AppUpdateFailure.invalidAppBundle
            }
            let copiedApp = extractDir.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
            let copyRes = runProcess("/usr/bin/ditto", arguments: [mountedApp.path, copiedApp.path])
            guard copyRes.exitCode == 0 else {
                throw AppUpdateFailure.extractFailed(copyRes.output.nonEmpty ?? "ditto copy from dmg failed")
            }
        } else {
            throw AppUpdateFailure.noDownloadableAsset
        }

        try Task.checkCancellation()

        // 只从本次新建的解压目录加载应用，保留原包供下次启动后重新校验。
        guard let extractedApp = findAppBundle(in: extractDir),
              extractedApp.resolvingSymlinksInPath().path.hasPrefix(extractDir.resolvingSymlinksInPath().path + "/"),
              isValidAppBundle(extractedApp) else {
            throw AppUpdateFailure.invalidAppBundle
        }

        let check = runProcess("/usr/bin/codesign", arguments: [
            "--verify", "--strict", "--deep", "-R=\(release.signatureRequirement)", extractedApp.path
        ])
        guard check.exitCode == 0 else { throw AppUpdateFailure.invalidPublisher }

        let hash = try computeSHA256(for: extractedApp.appendingPathComponent("Contents/MacOS/Tarsier"))
        let (targetURL, replacesCurrent) = resolveTargetInstallURL()
        return StagedAppUpdate(
            release: release,
            stagingDirectory: stagingDirectory,
            appBundleURL: extractedApp,
            archiveSHA256: expectedSHA256,
            executableSHA256: hash,
            targetInstallURL: targetURL,
            replacesCurrentBundle: replacesCurrent
        )
    }

    nonisolated private static func fetchExpectedSHA256(for release: AppReleaseInfo, currentVersion: String) async throws -> String {
        let req = makeRequest(url: release.checksumURL, currentVersion: currentVersion, acceptGitHubJSON: false)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw AppUpdateFailure.invalidResponse }
            guard (200...299).contains(http.statusCode) else { throw AppUpdateFailure.httpStatus(http.statusCode) }
            guard let content = String(data: data, encoding: .utf8),
                  let hash = UpdateTrust.checksum(in: content, for: release.downloadURL.lastPathComponent)
            else { throw AppUpdateFailure.missingChecksum }
            return hash
        } catch let error as URLError {
            throw mapURLError(error)
        }
    }

    nonisolated private static func computeSHA256(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 262_144)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        if let directMatch = items.first(where: { $0.lastPathComponent.lowercased() == "tarsier.app" }) {
            return directMatch
        }
        if let anyApp = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return anyApp
        }

        // 检查一层子目录（防止压缩包外层包了一层目录）
        for item in items {
            if let subItems = try? fm.contentsOfDirectory(
                at: item,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                if let match = subItems.first(where: { $0.lastPathComponent.lowercased() == "tarsier.app" }) {
                    return match
                }
                if let anyApp = subItems.first(where: { $0.pathExtension.lowercased() == "app" }) {
                    return anyApp
                }
            }
        }
        return nil
    }

    nonisolated private static func isValidAppBundle(_ appURL: URL) -> Bool {
        let fm = FileManager.default
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard appURL.lastPathComponent == "Tarsier.app",
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == "com.tarsier.monitor",
              plist["CFBundleExecutable"] as? String == "Tarsier",
              fm.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/Tarsier").path)
        else { return false }
        return true
    }

    nonisolated private static func resolveTargetInstallURL() -> (URL, Bool) {
        let currentURL = Bundle.main.bundleURL.standardizedFileURL
        let isAppBundle = currentURL.pathExtension.lowercased() == "app"
        let isTranslocated = currentURL.path.contains("/AppTranslocation/")
        let isReadOnlyVolume = (try? currentURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true

        if isAppBundle && !isTranslocated && !isReadOnlyVolume {
            return (currentURL, true)
        }
        return (URL(fileURLWithPath: "/Applications/Tarsier.app"), false)
    }

    private static func canDirectInstall(to targetAppURL: URL) -> Bool {
        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parentDir.path) else {
            return false
        }
        if fm.fileExists(atPath: targetAppURL.path) {
            return fm.isWritableFile(atPath: targetAppURL.path)
        }
        return true
    }

    // 临时签名可由其他构建重签。普通和授权安装都要确认落盘的主程序与校验时完全一致。
    nonisolated static func replacementScript(for staged: StagedAppUpdate) -> String {
        let target = staged.targetInstallURL.path
        return """
        STAGED_APP=\(shellQuote(staged.appBundleURL.path))
        TARGET_APP=\(shellQuote(target))
        BACKUP_APP=\(shellQuote(target + ".tarsier-backup-" + UUID().uuidString))
        if [ -d "$TARGET_APP" ]; then
            /bin/mv "$TARGET_APP" "$BACKUP_APP" || exit 1
        fi
        if /usr/bin/ditto "$STAGED_APP" "$TARGET_APP" &&
            /usr/bin/codesign --verify --strict --deep \(shellQuote("-R=" + staged.release.signatureRequirement)) "$TARGET_APP" &&
            [ "$(/usr/bin/shasum -a 256 < "$TARGET_APP/Contents/MacOS/Tarsier")" = \(shellQuote(staged.executableSHA256 + "  -")) ]; then
            /usr/bin/touch "$TARGET_APP" >/dev/null 2>&1 || true
            /bin/rm -rf "$BACKUP_APP"
        else
            /bin/rm -rf "$TARGET_APP"
            if [ -d "$BACKUP_APP" ]; then
                /bin/mv "$BACKUP_APP" "$TARGET_APP"
            fi
            exit 1
        fi
        """
    }

    private static func launchDetachedSwapAndRelaunch(oldPID: Int32, staged: StagedAppUpdate) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-updater-\(UUID().uuidString).sh")

        let script = """
        #!/bin/sh
        OLD_PID="$1"
        STAGING_DIR="$2"
        trap '/bin/rm -f "$0"' EXIT

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        sleep 0.3

        \(replacementScript(for: staged))
        /bin/rm -rf "$STAGING_DIR"
        /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || /usr/bin/open "$TARGET_APP" >/dev/null 2>&1
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            scriptURL.path,
            String(oldPID),
            staged.stagingDirectory.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private static func launchDetachedRelaunchOnly(
        oldPID: Int32,
        targetAppURL: URL,
        stagingDirectory: URL
    ) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-relaunch-\(UUID().uuidString).sh")

        let script = """
        #!/bin/sh
        OLD_PID="$1"
        TARGET_APP="$2"
        STAGING_DIR="$3"
        SELF_SCRIPT="$0"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        sleep 0.3

        rm -rf "$STAGING_DIR"
        /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || /usr/bin/open "$TARGET_APP" >/dev/null 2>&1
        rm -f "$SELF_SCRIPT"
        exit 0
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            scriptURL.path,
            String(oldPID),
            targetAppURL.path,
            stagingDirectory.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private enum PrivilegedInstallOutcome: Sendable {
        case success
        case cancelled
        case failed(String)
    }

    nonisolated private static func performPrivilegedInstall(_ staged: StagedAppUpdate) -> PrivilegedInstallOutcome {
        let script = replacementScript(for: staged)
        let cmd = "/bin/sh -c " + shellQuote(script)
        let escapedCmd = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let appleScript = "do shell script \"\(escapedCmd)\" with administrator privileges"
        let res = runProcess("/usr/bin/osascript", arguments: ["-e", appleScript])
        if res.exitCode == 0 {
            return .success
        }
        let lower = res.output.lowercased()
        if lower.contains("user canceled") || lower.contains("-128") {
            return .cancelled
        }
        return .failed(res.output.nonEmpty ?? "osascript exit \(res.exitCode)")
    }

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func runProcess(_ executablePath: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, text)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    nonisolated private static func cleanupDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Semver Comparison

    static func normalizeVersion(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    /// 比较两个语义化版本号：lhs > rhs 返回 1，相等返回 0，lhs < rhs 返回 -1
    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let lNorm = normalizeVersion(lhs)
        let rNorm = normalizeVersion(rhs)

        let lSplit = lNorm.split(separator: "-", maxSplits: 1)
        let rSplit = rNorm.split(separator: "-", maxSplits: 1)

        let lNums = lSplit[0].split(separator: ".").map { Int($0) ?? 0 }
        let rNums = rSplit[0].split(separator: ".").map { Int($0) ?? 0 }

        let count = max(lNums.count, rNums.count)
        for i in 0..<count {
            let lv = i < lNums.count ? lNums[i] : 0
            let rv = i < rNums.count ? rNums[i] : 0
            if lv != rv {
                return lv > rv ? 1 : -1
            }
        }

        // 正式版 > 预发布版（如 1.0.0 > 1.0.0-beta.1）
        let lPre = lSplit.count > 1 ? String(lSplit[1]) : nil
        let rPre = rSplit.count > 1 ? String(rSplit[1]) : nil
        switch (lPre, rPre) {
        case (nil, nil): return 0
        case (nil, .some): return 1
        case (.some, nil): return -1
        case (.some(let lp), .some(let rp)):
            if lp == rp { return 0 }
            return lp.localizedStandardCompare(rp) == .orderedDescending ? 1 : -1
        }
    }
}

// MARK: - Streaming Download Helper

private final class ReleaseAssetDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let currentVersion: String
    private let lock = NSLock()
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var destinationURL: URL?
    private var expectedBytes: Int64?
    private var onProgress: (@Sendable (Int64, Int64?) -> Void)?
    private var lastProgressReportTime: CFAbsoluteTime = 0
    private var finished = false

    init(currentVersion: String) {
        self.currentVersion = currentVersion
        super.init()
    }

    // 在主线程登记 URLSession 任务，避免取消操作先于 downloadTask 的赋值。
    @MainActor
    func download(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64?,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.name = "com.tarsier.update.download"

            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600
            let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: queue)

            var request = AppUpdateManager.makeRequest(url: url, currentVersion: currentVersion, acceptGitHubJSON: false)
            request.timeoutInterval = 30

            let task = urlSession.downloadTask(with: request)

            lock.lock()
            self.session = urlSession
            self.downloadTask = task
            self.continuation = cont
            self.destinationURL = destination
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
            self.finished = false
            lock.unlock()

            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        let task = downloadTask
        let sess = session
        lock.unlock()

        task?.cancel()
        sess?.invalidateAndCancel()
    }

    private func complete(with result: Result<Void, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        let sess = session
        continuation = nil
        downloadTask = nil
        session = nil
        onProgress = nil
        lock.unlock()

        sess?.finishTasksAndInvalidate()
        switch result {
        case .success:
            cont?.resume()
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let callback = onProgress
        let fallbackExpected = expectedBytes
        let shouldEmit = (now - lastProgressReportTime) >= 0.06 || totalBytesWritten == totalBytesExpectedToWrite
        if shouldEmit {
            lastProgressReportTime = now
        }
        lock.unlock()

        guard shouldEmit, let callback else { return }
        let total: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : fallbackExpected
        callback(totalBytesWritten, total)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            complete(with: .failure(AppUpdateFailure.httpStatus(http.statusCode)))
            return
        }

        lock.lock()
        let dest = destinationURL
        let callback = onProgress
        lock.unlock()

        guard let dest else {
            complete(with: .failure(AppUpdateFailure.downloadFailed("Missing destination path")))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            let fileSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64)
            if let fileSize, let callback {
                callback(fileSize, fileSize)
            }
            complete(with: .success(()))
        } catch {
            complete(with: .failure(AppUpdateFailure.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        if let urlError = error as? URLError {
            complete(with: .failure(AppUpdateManager.mapURLError(urlError)))
        } else {
            complete(with: .failure(AppUpdateFailure.downloadFailed(error.localizedDescription)))
        }
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
