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
}

struct StagedAppUpdate: Equatable, Sendable {
    let release: AppReleaseInfo
    let stagingDirectory: URL
    let appBundleURL: URL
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
    case readyToInstall(StagedAppUpdate)
    case installing(AppReleaseInfo)
    case failed(error: AppUpdateFailure, checkedAt: Date)
    case installFailed(AppReleaseInfo, error: AppUpdateFailure)
}

@MainActor
final class AppUpdateManager: ObservableObject {
    static let shared = AppUpdateManager()

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "last_update_check_ts"
    private let autoCheckCooldown: TimeInterval = 12 * 3600

    @Published var status: AppUpdateStatus = .idle
    @Published var lastCheckedAt: Date?

    private var activeCheckTask: Task<Void, Never>?
    private var activeUpdateTask: Task<Void, Never>?
    private var activeDownloader: ReleaseAssetDownloader?
    private var restartWindowController: UpdateConfirmationWindowController?
    private(set) var isRelaunching = false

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
                    self.restartWindowController?.close()
                    self.restartWindowController = nil
                    if let existingStaged {
                        Self.cleanupDirectory(existingStaged.stagingDirectory)
                    }
                    self.status = .upToDate(latestVersion: latest, checkedAt: now, note: note)

                case .updateAvailable(let release):
                    self.lastCheckedAt = now
                    self.defaults.set(now.timeIntervalSince1970, forKey: self.lastCheckKey)
                    if let existingStaged,
                       existingStaged.release == release,
                       FileManager.default.fileExists(atPath: existingStaged.appBundleURL.path) {
                        self.status = .readyToInstall(existingStaged)
                    } else {
                        self.restartWindowController?.close()
                        self.restartWindowController = nil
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

        if let existingStaged = stagedUpdate {
            restartWindowController?.close()
            restartWindowController = nil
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

        let destinationArchiveURL = stagingRoot.appendingPathComponent(release.downloadURL.lastPathComponent)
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
                    from: release.downloadURL,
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
                    let checksum = try await Self.fetchExpectedSHA256(for: release, currentVersion: currentVer)
                    return try Self.verifyAndExtractUpdate(
                        release: release,
                        archiveURL: destinationArchiveURL,
                        stagingDirectory: stagingRoot,
                        expectedSHA256: checksum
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

    /// 弹出原生风格的确认重启窗口（支持 Markdown 渲染与滚动浏览）
    func presentRestartConfirmation() {
        guard case .readyToInstall(let staged) = status else { return }

        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
            restartWindowController?.close()
            restartWindowController = nil
            status = .installFailed(staged.release, error: .invalidAppBundle)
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
            }
        )
    }

    private func installAndRelaunch(_ staged: StagedAppUpdate) {
        guard FileManager.default.fileExists(atPath: staged.appBundleURL.path) else {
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
                return try parseRelease(data, currentVersion: currentVersion, trust: UpdateTrust.current)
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

    nonisolated static func verifyAndExtractUpdate(
        release: AppReleaseInfo,
        archiveURL: URL,
        stagingDirectory: URL,
        expectedSHA256: String
    ) throws -> StagedAppUpdate {
        try Task.checkCancellation()

        if let digest = release.assetDigest, digest != "sha256:" + expectedSHA256 {
            throw AppUpdateFailure.checksumMismatch
        }
        guard try computeSHA256(for: archiveURL) == expectedSHA256 else {
            throw AppUpdateFailure.checksumMismatch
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

        // 3. 校验解压出的 .app Bundle 结构
        guard let extractedApp = findAppBundle(in: extractDir),
              isValidAppBundle(extractedApp) else {
            throw AppUpdateFailure.invalidAppBundle
        }

        let check = runProcess("/usr/bin/codesign", arguments: [
            "--verify", "--strict", "--deep", "-R=\(release.signatureRequirement)", extractedApp.path
        ])
        guard check.exitCode == 0 else { throw AppUpdateFailure.invalidPublisher }

        // 清理已不再需要的压缩包文件，释放临时空间
        try? FileManager.default.removeItem(at: archiveURL)

        let (targetURL, replacesCurrent) = resolveTargetInstallURL()
        return StagedAppUpdate(
            release: release,
            stagingDirectory: stagingDirectory,
            appBundleURL: extractedApp,
            executableSHA256: try computeSHA256(for: extractedApp.appendingPathComponent("Contents/MacOS/Tarsier")),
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
