import Foundation

/// 独立清洁键盘锁子应用 (`TarsierKeyLock.app`) 的公共协议、路径与版本冻结策略。
/// 主应用更新时只要 `helperVersion` 未递增，即不覆盖用户本地已安装的 `TarsierKeyLock.app`，
/// 从而保持其二进制签名哈希（CDHash）永久不变，macOS 辅助功能/输入监控权限跨主程序升级持续有效。
public enum KeyLockProtocol {
    /// 仅在 `TarsierKeyLock` 自身代码发生实质变更时递增。
    public static let helperVersion = "1"
    public static let bundleIdentifier = "com.tarsier.keylock"
    public static let appBundleName = "TarsierKeyLock.app"
    public static let executableName = "TarsierKeyLock"
    public static let displayNameZh = "Tarsier 键盘锁"
    public static let displayNameEn = "Tarsier KeyLock"

    public static let stateChangedNotification = Notification.Name("com.tarsier.keylock.stateChanged")
    public static let stopRequestedNotification = Notification.Name("com.tarsier.keylock.stopRequested")

    public static func supportDirectoryURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Tarsier", isDirectory: true)
    }

    public static func installedAppURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        supportDirectoryURL(homeDirectory: homeDirectory)
            .appendingPathComponent(appBundleName, isDirectory: true)
    }

    public static func stateFileURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        supportDirectoryURL(homeDirectory: homeDirectory)
            .appendingPathComponent("keylock-state.json", isDirectory: false)
    }

    public static func commandFileURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        supportDirectoryURL(homeDirectory: homeDirectory)
            .appendingPathComponent("keylock-command.json", isDirectory: false)
    }

    /// 决定是否需要安装或升级本地 `TarsierKeyLock.app`：
    /// 若已安装且 `CFBundleVersion` 不低于内置版本，返回 `false`（严格不覆盖以保留 CDHash 与 TCC 授权）。
    public static func shouldInstallOrUpgradeHelper(
        installedVersion: String?,
        bundledVersion: String = helperVersion,
        installedBinaryExists: Bool
    ) -> Bool {
        guard installedBinaryExists else { return true }
        guard let installedVersion = installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !installedVersion.isEmpty else {
            return true
        }
        return compareNumericVersions(bundledVersion, installedVersion) > 0
    }

    public static func compareNumericVersions(_ lhs: String, _ rhs: String) -> Int {
        let lParts = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let rParts = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lParts.count, rParts.count)
        for idx in 0..<count {
            let l = idx < lParts.count ? lParts[idx] : 0
            let r = idx < rParts.count ? rParts[idx] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    public static func readBundleVersion(at appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = dict["CFBundleVersion"] as? String else {
            return nil
        }
        return version
    }
}

public struct KeyLockCommandPayload: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        case lock
        case unlock
        case probe
        case promptAccessibility
        case promptInputMonitoring
    }

    public let action: Action
    public let durationSeconds: Int?
    public let languageCode: String
    public let appearance: String
    public let requestID: String
    public let timestamp: TimeInterval

    public init(
        action: Action,
        durationSeconds: Int? = nil,
        languageCode: String = "zh",
        appearance: String = "system",
        requestID: String = UUID().uuidString,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.action = action
        self.durationSeconds = durationSeconds
        self.languageCode = languageCode
        self.appearance = appearance
        self.requestID = requestID
        self.timestamp = timestamp
    }
}

public struct KeyLockStatePayload: Codable, Sendable, Equatable {
    public static let errorNeedsAccessibility = "needsAccessibility"
    public static let errorNeedsInputMonitoring = "needsInputMonitoring"
    public static let errorTapFailed = "tapFailed"

    public let isLocked: Bool
    public let blockedKeyCount: Int
    public let expiresAtEpoch: TimeInterval?
    public let accessibilityGranted: Bool
    public let inputMonitoringGranted: Bool
    public let helperPID: Int32
    public let helperVersion: String
    public let lastRequestID: String?
    public let lastError: String?
    public let updatedAtEpoch: TimeInterval

    public init(
        isLocked: Bool,
        blockedKeyCount: Int,
        expiresAtEpoch: TimeInterval?,
        accessibilityGranted: Bool,
        inputMonitoringGranted: Bool,
        helperPID: Int32,
        helperVersion: String = KeyLockProtocol.helperVersion,
        lastRequestID: String?,
        lastError: String?,
        updatedAtEpoch: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.isLocked = isLocked
        self.blockedKeyCount = blockedKeyCount
        self.expiresAtEpoch = expiresAtEpoch
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.helperPID = helperPID
        self.helperVersion = helperVersion
        self.lastRequestID = lastRequestID
        self.lastError = lastError
        self.updatedAtEpoch = updatedAtEpoch
    }
}
