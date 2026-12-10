import Foundation
import Observation
import AppKit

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

enum AppUpdateFailure: Equatable, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)
    case cancelled
    case noInternet
    case timedOut
    case cannotConnect
    case networkError(Int)
    case parseFailed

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
            return L10n.t("已取消检测", "Update check cancelled")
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
        }
    }
}

enum AppUpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(latestVersion: String, checkedAt: Date, note: AppUpdateNote?)
    case updateAvailable(AppReleaseInfo, checkedAt: Date)
    case failed(error: AppUpdateFailure, checkedAt: Date)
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

    private var activeTask: Task<Void, Never>?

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

    var availableRelease: AppReleaseInfo? {
        if case .updateAvailable(let info, _) = status { return info }
        return nil
    }

    var hasUpdateAvailable: Bool {
        availableRelease != nil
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
        if isChecking { return }

        let previousStatus = status
        if userInitiated {
            status = .checking
        }

        let currentVer = currentVersion
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            let outcome = await Self.fetchUpdateOutcome(currentVersion: currentVer)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let now = Date()
                switch outcome {
                case .upToDate(let latest, let note):
                    self.lastCheckedAt = now
                    self.defaults.set(now.timeIntervalSince1970, forKey: self.lastCheckKey)
                    self.status = .upToDate(latestVersion: latest, checkedAt: now, note: note)
                case .updateAvailable(let release):
                    self.lastCheckedAt = now
                    self.defaults.set(now.timeIntervalSince1970, forKey: self.lastCheckKey)
                    self.status = .updateAvailable(release, checkedAt: now)
                case .failed(let error):
                    if userInitiated {
                        self.status = .failed(error: error, checkedAt: now)
                    } else {
                        self.status = previousStatus
                    }
                }
                self.activeTask = nil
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

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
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

    private static func makeRequest(url: URL, currentVersion: String) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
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
                let preferredAssetURL = pickPreferredAssetURL(from: dto.assets ?? [])
                let publishedDate = parseISO8601(dto.publishedAt)
                let info = AppReleaseInfo(
                    version: remoteVersion,
                    tagName: dto.tagName,
                    title: (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty) ?? dto.tagName,
                    notes: (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    publishedAt: publishedDate,
                    pageURL: pageURL,
                    downloadURL: preferredAssetURL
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
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return .failed(.noInternet)
            case .timedOut:
                return .failed(.timedOut)
            case .cannotFindHost, .cannotConnectToHost:
                return .failed(.cannotConnect)
            default:
                return .failed(.networkError(urlError.code.rawValue))
            }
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
                    downloadURL: nil
                )
                return .updateAvailable(info)
            }
            return .upToDate(latestVersion: remoteVersion, note: nil)
        } catch {
            return .upToDate(latestVersion: currentVersion, note: .noPublishedRelease)
        }
    }

    private static func pickPreferredAssetURL(from assets: [GitHubReleaseDTO.Asset]) -> URL? {
        let lowerPriority: [(String) -> Bool] = [
            { $0.hasSuffix(".dmg") },
            { $0.hasSuffix(".pkg") },
            { $0.hasSuffix(".zip") }
        ]
        for matcher in lowerPriority {
            if let asset = assets.first(where: { matcher($0.name.lowercased()) }),
               let url = URL(string: asset.browserDownloadURL) {
                return url
            }
        }
        return nil
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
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

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
