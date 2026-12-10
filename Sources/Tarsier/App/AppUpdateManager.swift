import Foundation
import Observation
import AppKit
import CryptoKit

enum TarsierLinks {
    static let repoOwner = "D-xuanmo"
    static let repoName = "tarsier"
    static let repositoryURLString = "https://github.com/D-xuanmo/tarsier"
    static let repositoryURL = URL(string: "https://github.com/D-xuanmo/tarsier")!
    static let releasesURL = URL(string: "https://github.com/D-xuanmo/tarsier/releases")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/D-xuanmo/tarsier/releases/latest")!
    static let tagsAPIURL = URL(string: "https://api.github.com/repos/D-xuanmo/tarsier/tags?per_page=10")!

    @MainActor
    static func openRepository() {
        NSWorkspace.shared.open(repositoryURL)
    }

    @MainActor
    static func openReleases() {
        NSWorkspace.shared.open(releasesURL)
    }
}

struct AppReleaseInfo: Equatable, Sendable {
    let version: String
    let tagName: String
    let title: String
    let notes: String
    let publishedAt: Date?
    let pageURL: URL
    let downloadURL: URL?
    let downloadAssetName: String?
    let downloadAssetSize: Int64?
    let checksumURL: URL?

    var supportsInAppUpdate: Bool {
        guard let name = downloadAssetName?.lowercased(), downloadURL != nil else {
            return false
        }
        return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
    }
}

struct StagedAppUpdate: Equatable, Sendable {
    let release: AppReleaseInfo
    let stagingDirectory: URL
    let appBundleURL: URL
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
    case readyToInstall(StagedAppUpdate)
    case installing(AppReleaseInfo)
    case failed(error: AppUpdateFailure, checkedAt: Date)
    case installFailed(AppReleaseInfo, error: AppUpdateFailure)
}

@MainActor
@Observable
final class AppUpdateManager {
    static let shared = AppUpdateManager()

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "last_update_check_ts"
    private let autoCheckCooldown: TimeInterval = 12 * 3600

    var status: AppUpdateStatus = .idle
    var lastCheckedAt: Date?

    @ObservationIgnored private var activeCheckTask: Task<Void, Never>?
    @ObservationIgnored private var activeUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var activeDownloader: ReleaseAssetDownloader?
    @ObservationIgnored private var isPresentingRestartAlert = false

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "0.0.1"
    }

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

    var stagedUpdate: StagedAppUpdate? {
        if case .readyToInstall(let staged) = status { return staged }
        return nil
    }

    var availableRelease: AppReleaseInfo? {
        switch status {
        case .updateAvailable(let info, _),
             .downloading(let info, _, _, _),
             .preparing(let info),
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
        case .updateAvailable, .readyToInstall, .installFailed:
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

    private init() {
        let ts = defaults.double(forKey: lastCheckKey)
        if ts > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    func checkForUpdatesOnLaunchIfNeeded() {
        guard AppSettings.shared.autoCheckUpdates else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < autoCheckCooldown {
            return
        }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool = true) {
        if isChecking || isUpdating { return }
        if isReadyToInstall && !userInitiated { return }

        let previousStatus = status
        let existingStaged = stagedUpdate
        if userInitiated {
            status = .checking
        }

        let currentVer = currentVersion
        activeCheckTask?.cancel()
        activeCheckTask = Task { [weak self] in
            let outcome = await Self.fetchUpdateOutcome(currentVersion: currentVer)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let now = Date()
                switch outcome {
                case .upToDate(let latest, let note):
                    self.lastCheckedAt = now
                    self.defaults.set(now.timeIntervalSince1970, forKey: self.lastCheckKey)
                    if let existingStaged {
                        Self.cleanupDirectory(existingStaged.stagingDirectory)
                    }
                    self.status = .upToDate(latestVersion: latest, checkedAt: now, note: note)

                case .updateAvailable(let release):
                    self.lastCheckedAt = now
                    self.defaults.set(now.timeIntervalSince1970, forKey: self.lastCheckKey)
                    if let existingStaged,
                       existingStaged.release.version == release.version,
                       FileManager.default.fileExists(atPath: existingStaged.appBundleURL.path) {
                        self.status = .readyToInstall(existingStaged)
                    } else {
                        if let existingStaged {
                            Self.cleanupDirectory(existingStaged.stagingDirectory)
                        }
                        self.status = .updateAvailable(release, checkedAt: now)
                    }

                case .failed(let error):
                    if userInitiated {
                        if let existingStaged,
                           FileManager.default.fileExists(atPath: existingStaged.appBundleURL.path) {
                            self.status = .readyToInstall(existingStaged)
                        } else {
                            self.status = .failed(error: error, checkedAt: now)
                        }
                    } else {
                        self.status = previousStatus
                    }
                }
                self.activeCheckTask = nil
            }
        }
    }

    /// 开始应用内下载、校验并解压更新；就绪后自动弹出确认重启框
    func startUpdate(for release: AppReleaseInfo) {
        if case .readyToInstall(let staged) = status,
           staged.release.version == release.version,
           FileManager.default.fileExists(atPath: staged.appBundleURL.path) {
            presentRestartConfirmation()
            return
        }

        if isUpdating { return }

        guard release.supportsInAppUpdate,
              let downloadURL = release.downloadURL,
              let assetName = release.downloadAssetName else {
            openDownload(for: release)
            return
        }

        if let existingStaged = stagedUpdate {
            Self.cleanupDirectory(existingStaged.stagingDirectory)
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.tarsier.monitor.updates", isDirectory: true)
            .appendingPathComponent("\(release.version)-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        } catch {
            status = .installFailed(release, error: .downloadFailed(error.localizedDescription))
            return
        }

        let destinationArchiveURL = stagingRoot.appendingPathComponent(assetName)
        status = .downloading(
            release,
            progress: 0,
            receivedBytes: 0,
            totalBytes: release.downloadAssetSize
        )

        let currentVer = currentVersion
        let downloader = ReleaseAssetDownloader(currentVersion: currentVer)
        activeDownloader = downloader

        activeUpdateTask?.cancel()
        activeUpdateTask = Task { [weak self] in
            do {
                try await downloader.download(
                    from: downloadURL,
                    to: destinationArchiveURL,
                    expectedBytes: release.downloadAssetSize
                ) { [weak self] received, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard case .downloading(let currentRelease, _, _, _) = self.status,
                              currentRelease.version == release.version else { return }
                        let effectiveTotal = (total ?? release.downloadAssetSize).flatMap { $0 > 0 ? $0 : nil }
                        let progress = effectiveTotal.map { min(1.0, max(0.0, Double(received) / Double($0))) }
                        self.status = .downloading(
                            release,
                            progress: progress,
                            receivedBytes: received,
                            totalBytes: effectiveTotal
                        )
                    }
                }

                try Task.checkCancellation()

                await MainActor.run {
                    guard let self else { return }
                    self.activeDownloader = nil
                    self.status = .preparing(release)
                }

                let staged = try await Task.detached(priority: .userInitiated) {
                    try await Self.verifyAndExtractUpdate(
                        release: release,
                        archiveURL: destinationArchiveURL,
                        stagingDirectory: stagingRoot,
                        currentVersion: currentVer
                    )
                }.value

                try Task.checkCancellation()

                await MainActor.run {
                    guard let self else { return }
                    self.status = .readyToInstall(staged)
                    self.activeUpdateTask = nil
                    self.presentRestartConfirmation()
                }
            } catch is CancellationError {
                Self.cleanupDirectory(stagingRoot)
                await MainActor.run {
                    guard let self else { return }
                    self.activeDownloader = nil
                    self.activeUpdateTask = nil
                    self.status = .updateAvailable(release, checkedAt: Date())
                }
            } catch let failure as AppUpdateFailure {
                Self.cleanupDirectory(stagingRoot)
                await MainActor.run {
                    guard let self else { return }
                    self.activeDownloader = nil
                    self.activeUpdateTask = nil
                    if failure == .cancelled {
                        self.status = .updateAvailable(release, checkedAt: Date())
                    } else {
                        self.status = .installFailed(release, error: failure)
                    }
                }
            } catch {
                Self.cleanupDirectory(stagingRoot)
                await MainActor.run {
                    guard let self else { return }
                    self.activeDownloader = nil
                    self.activeUpdateTask = nil
                    self.status = .installFailed(release, error: .downloadFailed(error.localizedDescription))
                }
            }
        }
    }

    func cancelDownload() {
        let currentRelease = availableRelease
        activeDownloader?.cancel()
        activeDownloader = nil
        activeUpdateTask?.cancel()
        activeUpdateTask = nil

        if let release = currentRelease {
            status = .updateAvailable(release, checkedAt: Date())
        }
    }

    /// 弹出原生确认重启框
    func presentRestartConfirmation() {
        guard case .readyToInstall(let staged) = status else { return }
        guard !isPresentingRestartAlert else { return }

        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
            status = .installFailed(staged.release, error: .invalidAppBundle)
            return
        }

        isPresentingRestartAlert = true
        defer { isPresentingRestartAlert = false }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        if let appIcon = NSApp.applicationIconImage {
            alert.icon = appIcon
        }
        alert.messageText = L10n.t(
            "新版本 v\(staged.release.version) 已下载完成",
            "Tarsier v\(staged.release.version) Is Ready"
        )

        var details = L10n.t(
            "当前版本 v\(currentVersion) → 新版本 v\(staged.release.version)。\n确认后将自动替换应用并重新启动 Tarsier。",
            "Current v\(currentVersion) → New v\(staged.release.version).\nTarsier will replace the app and restart automatically."
        )

        if !staged.replacesCurrentBundle {
            details += L10n.t(
                "\n\n当前运行位置不可直接覆盖，将自动安装到 \(staged.targetInstallURL.path) 并启动新版本。",
                "\n\nThe current location is read-only. The update will be installed to \(staged.targetInstallURL.path) and relaunched."
            )
        }

        if let summary = Self.briefReleaseNotes(from: staged.release.notes) {
            details += L10n.t("\n\n更新内容：\n\(summary)", "\n\nWhat's New:\n\(summary)")
        }

        alert.informativeText = details
        alert.addButton(withTitle: L10n.t("立即重启并更新", "Restart & Update"))
        alert.addButton(withTitle: L10n.t("稍后重启", "Later"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            installAndRelaunch(staged)
        }
    }

    private func installAndRelaunch(_ staged: StagedAppUpdate) {
        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
            status = .installFailed(staged.release, error: .invalidAppBundle)
            return
        }

        status = .installing(staged.release)

        let targetURL = staged.targetInstallURL
        let canDirect = Self.canDirectInstall(to: targetURL)
        let currentPID = ProcessInfo.processInfo.processIdentifier

        if canDirect {
            do {
                try Self.launchDetachedSwapAndRelaunch(
                    oldPID: currentPID,
                    stagedAppURL: staged.appBundleURL,
                    targetAppURL: targetURL,
                    stagingDirectory: staged.stagingDirectory
                )
                NSApp.terminate(nil)
            } catch {
                status = .installFailed(staged.release, error: .installFailed(error.localizedDescription))
            }
        } else {
            // 目标路径需要管理员权限（如 root 所有的 /Applications/Tarsier.app）：先通过系统授权替换，再重启
            Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Self.performPrivilegedInstall(
                        stagedAppURL: staged.appBundleURL,
                        targetAppURL: targetURL
                    )
                }.value

                await MainActor.run {
                    guard let self else { return }
                    switch result {
                    case .success:
                        do {
                            try Self.launchDetachedRelaunchOnly(
                                oldPID: currentPID,
                                targetAppURL: targetURL,
                                stagingDirectory: staged.stagingDirectory
                            )
                            NSApp.terminate(nil)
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

    func openDownload(for release: AppReleaseInfo) {
        NSWorkspace.shared.open(release.downloadURL ?? release.pageURL)
    }

    func openReleasePage(for release: AppReleaseInfo) {
        NSWorkspace.shared.open(release.pageURL)
    }

    // MARK: - Networking & Parsing

    private enum FetchOutcome: Sendable {
        case upToDate(latestVersion: String, note: AppUpdateNote?)
        case updateAvailable(AppReleaseInfo)
        case failed(AppUpdateFailure)
    }

    private struct GitHubReleaseDTO: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String
            let size: Int64?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let publishedAt: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case draft
            case prerelease
            case assets
        }
    }

    private struct GitHubTagDTO: Decodable {
        let name: String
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

    private static func fetchUpdateOutcome(currentVersion: String) async -> FetchOutcome {
        let session = URLSession.shared
        let releaseReq = makeRequest(url: TarsierLinks.latestReleaseAPIURL, currentVersion: currentVersion)

        do {
            let (data, response) = try await session.data(for: releaseReq)
            guard let http = response as? HTTPURLResponse else {
                return .failed(.invalidResponse)
            }

            switch http.statusCode {
            case 200:
                let dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
                let remoteVersion = normalizeVersion(dto.tagName)
                let pageURL = URL(string: dto.htmlURL) ?? TarsierLinks.releasesURL
                let assets = dto.assets ?? []
                let preferredAsset = pickPreferredAsset(from: assets)
                let checksumURL = pickChecksumAssetURL(from: assets)
                let publishedDate = parseISO8601(dto.publishedAt)
                let info = AppReleaseInfo(
                    version: remoteVersion,
                    tagName: dto.tagName,
                    title: (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty) ?? dto.tagName,
                    notes: (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    publishedAt: publishedDate,
                    pageURL: pageURL,
                    downloadURL: preferredAsset.flatMap { URL(string: $0.browserDownloadURL) },
                    downloadAssetName: preferredAsset?.name,
                    downloadAssetSize: preferredAsset?.size,
                    checksumURL: checksumURL
                )
                if compareVersions(remoteVersion, currentVersion) > 0 {
                    return .updateAvailable(info)
                } else {
                    return .upToDate(latestVersion: remoteVersion, note: nil)
                }

            case 404:
                // 仓库尚无正式 Release 时回退检查 Git Tags
                return await fetchFromTagsFallback(currentVersion: currentVersion, session: session)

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

    private static func fetchFromTagsFallback(currentVersion: String, session: URLSession) async -> FetchOutcome {
        let tagReq = makeRequest(url: TarsierLinks.tagsAPIURL, currentVersion: currentVersion)
        do {
            let (data, response) = try await session.data(for: tagReq)
            guard let http = response as? HTTPURLResponse else {
                return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
            }
            guard http.statusCode == 200 else {
                return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
            }

            let tags = try JSONDecoder().decode([GitHubTagDTO].self, from: data)
            let semverTags = tags.filter { isLikelySemver($0.name) }
            guard let best = semverTags.max(by: { compareVersions($0.name, $1.name) < 0 }) else {
                return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
            }

            let remoteVersion = normalizeVersion(best.name)
            if compareVersions(remoteVersion, currentVersion) > 0 {
                let encodedTag = best.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? best.name
                let tagURL = URL(string: "\(TarsierLinks.repositoryURLString)/releases/tag/\(encodedTag)") ?? TarsierLinks.releasesURL
                let info = AppReleaseInfo(
                    version: remoteVersion,
                    tagName: best.name,
                    title: best.name,
                    notes: "",
                    publishedAt: nil,
                    pageURL: tagURL,
                    downloadURL: nil,
                    downloadAssetName: nil,
                    downloadAssetSize: nil,
                    checksumURL: nil
                )
                return .updateAvailable(info)
            }
            return .upToDate(latestVersion: remoteVersion, note: nil)
        } catch {
            return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
        }
    }

    /// 应用内更新优先选用 .zip（可直接 ditto 解压），其次回退 .dmg，最后 .pkg
    private static func pickPreferredAsset(from assets: [GitHubReleaseDTO.Asset]) -> GitHubReleaseDTO.Asset? {
        let matchers: [(String) -> Bool] = [
            { $0.hasSuffix(".zip") },
            { $0.hasSuffix(".dmg") },
            { $0.hasSuffix(".pkg") }
        ]
        for matcher in matchers {
            if let asset = assets.first(where: { matcher($0.name.lowercased()) }),
               URL(string: asset.browserDownloadURL) != nil {
                return asset
            }
        }
        return nil
    }

    private static func pickChecksumAssetURL(from assets: [GitHubReleaseDTO.Asset]) -> URL? {
        if let asset = assets.first(where: {
            let lower = $0.name.lowercased()
            return lower == "sha256sums.txt" || lower.contains("sha256")
        }) {
            return URL(string: asset.browserDownloadURL)
        }
        return nil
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

    nonisolated private static func verifyAndExtractUpdate(
        release: AppReleaseInfo,
        archiveURL: URL,
        stagingDirectory: URL,
        currentVersion: String
    ) async throws -> StagedAppUpdate {
        try Task.checkCancellation()

        // 1. 如 Release 附带 SHA256SUMS.txt，则严格校验下载包完整性
        if let checksumURL = release.checksumURL, let assetName = release.downloadAssetName {
            if let expectedHash = await fetchExpectedSHA256(
                from: checksumURL,
                assetName: assetName,
                currentVersion: currentVersion
            ) {
                let actualHash = try computeSHA256(for: archiveURL)
                if actualHash.lowercased() != expectedHash.lowercased() {
                    throw AppUpdateFailure.checksumMismatch
                }
            }
        }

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
                arguments: ["attach", archiveURL.path, "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountDir.path]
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

        // 3. 校验解压出的 .app Bundle 结构
        guard let extractedApp = findAppBundle(in: extractDir),
              isValidAppBundle(extractedApp) else {
            throw AppUpdateFailure.invalidAppBundle
        }

        // 预先移除隔离标记，避免重启后被 Gatekeeper 拦截
        _ = runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", extractedApp.path])

        // 清理已不再需要的压缩包文件，释放临时空间
        try? FileManager.default.removeItem(at: archiveURL)

        let (targetURL, replacesCurrent) = resolveTargetInstallURL()
        return StagedAppUpdate(
            release: release,
            stagingDirectory: stagingDirectory,
            appBundleURL: extractedApp,
            targetInstallURL: targetURL,
            replacesCurrentBundle: replacesCurrent
        )
    }

    nonisolated private static func fetchExpectedSHA256(
        from checksumURL: URL,
        assetName: String,
        currentVersion: String
    ) async -> String? {
        let req = makeRequest(url: checksumURL, currentVersion: currentVersion, acceptGitHubJSON: false)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let content = String(data: data, encoding: .utf8) else {
                return nil
            }
            for rawLine in content.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                guard parts.count == 2 else { continue }
                let hash = String(parts[0])
                var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("*") {
                    name.removeFirst()
                }
                let fileName = URL(fileURLWithPath: name).lastPathComponent
                if hash.count == 64, fileName.caseInsensitiveCompare(assetName) == .orderedSame {
                    return hash
                }
            }
        } catch {
            return nil
        }
        return nil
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
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        guard fm.fileExists(atPath: plistURL.path),
              let binaries = try? fm.contentsOfDirectory(at: macOSDir, includingPropertiesForKeys: nil),
              binaries.contains(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            return false
        }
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

    private static func launchDetachedSwapAndRelaunch(
        oldPID: Int32,
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingDirectory: URL
    ) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-updater-\(UUID().uuidString).sh")

        let script = """
        #!/bin/sh
        OLD_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        SELF_SCRIPT="$0"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        sleep 0.3

        BACKUP_APP="${TARGET_APP}.tarsier-backup-$$"
        rm -rf "$BACKUP_APP"

        if [ -d "$TARGET_APP" ]; then
            if ! mv "$TARGET_APP" "$BACKUP_APP"; then
                rm -f "$SELF_SCRIPT"
                exit 1
            fi
        fi

        if /usr/bin/ditto "$STAGED_APP" "$TARGET_APP"; then
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" >/dev/null 2>&1 || true
            /usr/bin/touch "$TARGET_APP" >/dev/null 2>&1 || true
            rm -rf "$BACKUP_APP" "$STAGING_DIR"
            /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || /usr/bin/open "$TARGET_APP" >/dev/null 2>&1
            rm -f "$SELF_SCRIPT"
            exit 0
        else
            if [ -d "$BACKUP_APP" ]; then
                rm -rf "$TARGET_APP"
                mv "$BACKUP_APP" "$TARGET_APP"
            fi
            rm -f "$SELF_SCRIPT"
            exit 1
        fi
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            scriptURL.path,
            String(oldPID),
            stagedAppURL.path,
            targetAppURL.path,
            stagingDirectory.path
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

    nonisolated private static func performPrivilegedInstall(
        stagedAppURL: URL,
        targetAppURL: URL
    ) -> PrivilegedInstallOutcome {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-priv-install-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let stagedQ = shellQuote(stagedAppURL.path)
        let targetQ = shellQuote(targetAppURL.path)
        let backupQ = shellQuote("\(targetAppURL.path).tarsier-backup-\(UUID().uuidString)")

        let script = """
        #!/bin/sh
        set -e
        if [ -d \(targetQ) ]; then
            mv \(targetQ) \(backupQ)
        fi
        if /usr/bin/ditto \(stagedQ) \(targetQ); then
            /usr/bin/xattr -dr com.apple.quarantine \(targetQ) >/dev/null 2>&1 || true
            /usr/bin/touch \(targetQ) >/dev/null 2>&1 || true
            rm -rf \(backupQ)
        else
            if [ -d \(backupQ) ]; then
                rm -rf \(targetQ)
                mv \(backupQ) \(targetQ)
            fi
            exit 1
        fi
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            return .failed(error.localizedDescription)
        }

        let cmd = "/bin/sh \(shellQuote(scriptURL.path))"
        let escapedCmd = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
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

    private static func briefReleaseNotes(from notes: String) -> String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 去掉 Release 自动附带的安装说明与校验和区块（位于 --- 分隔线之后）
        let mainSection = trimmed.components(separatedBy: "\n---").first ?? trimmed
        let lines = mainSection
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let preview = Array(lines.prefix(5))
        var result = preview.joined(separator: "\n")
        if lines.count > 5 {
            result += "\n..."
        }
        return result
    }

    // MARK: - Semver Comparison

    static func normalizeVersion(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    private static func isLikelySemver(_ raw: String) -> Bool {
        let core = normalizeVersion(raw).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let parts = core.split(separator: ".")
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { Int($0) != nil }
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
