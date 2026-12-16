import Foundation
import Darwin

/// 统一挂载卷模型：供「性能 → 磁盘」多卷展示与「存储空间」目录穿透共用，确保容量口径一致
struct DiskVolumeInfo: Identifiable, Sendable, Equatable {
    var id: String { mountPath }
    var name: String
    var mountPath: String
    var deviceID: dev_t
    var fileSystemType: String
    var totalBytes: UInt64
    var availableBytes: UInt64          // 立即可用空间（statfs / volumeAvailableCapacity）
    var importantAvailableBytes: UInt64 // 含 APFS 可清除空间（volumeAvailableCapacityForImportantUsage）
    var isRootVolume: Bool
    var isInternal: Bool
    var isRemovable: Bool
    var isEjectable: Bool
    var isReadOnly: Bool
    var isNetworkVolume: Bool

    /// APFS 可清除空间（本地快照、缓存等系统按需回收空间）
    var purgeableBytes: UInt64 {
        importantAvailableBytes > availableBytes ? (importantAvailableBytes - availableBytes) : 0
    }

    /// 访达口径可用空间（含 APFS 可清除空间：`立即可用 + 可清除`）
    var displayAvailableBytes: UInt64 {
        let effectiveAvail = max(availableBytes, importantAvailableBytes)
        return totalBytes > 0 ? min(totalBytes, effectiveAvail) : effectiveAvail
    }

    /// 实际已用空间（与访达 / 关于本机口径对齐：总容量 - 含可清除在内的可用容量）
    var usedBytes: UInt64 {
        let effectiveAvail = displayAvailableBytes
        return totalBytes > effectiveAvail ? (totalBytes - effectiveAvail) : 0
    }

    /// 含可清除空间在内的总占用占比（按访达口径计算）
    var usedPercentage: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, Double(usedBytes) / Double(totalBytes) * 100.0)
    }

    /// 是否支持安全推出（非根卷且为外接/可移除/网络卷）
    var canEject: Bool {
        !isRootVolume && (isEjectable || isRemovable || !isInternal || isNetworkVolume)
    }

    @MainActor
    var localizedKindLabel: String {
        if isRootVolume {
            return L10n.t("系统卷", "System")
        }
        if isNetworkVolume {
            return L10n.t("网络卷", "Network")
        }
        if isRemovable || !isInternal {
            return L10n.t("外接卷", "External")
        }
        return L10n.t("内置卷", "Internal")
    }
}

/// 多卷发现与容量采集器：同步使用 0ms statfs / resourceValues，
/// 将可能触发 APFS CacheDelete 阻塞的 `volumeAvailableCapacityForImportantUsageKey` 异步低频缓存。
final class DiskVolumeCollector {
    private let importantLock = NSLock()
    private var cachedImportantByPath: [String: UInt64] = [:]
    private var lastAvailableByPath: [String: UInt64] = [:]
    private var inFlightPaths: Set<String> = []
    private var pendingForceRefreshPaths: Set<String> = []
    private var lastImportantFetchByPath: [String: TimeInterval] = [:]
    private var importantCapacityCallback: (() -> Void)?

    /// 外部删文件导致 `availableBytes` 变动超过该阈值（10 MB）时，绕过 30s 缓存立刻重算 APFS 可清除空间
    static let importantRefreshDeltaThresholdBytes: UInt64 = 10_000_000
    static let importantRefreshIntervalSeconds: TimeInterval = 30.0

    private let importantCapacityReader: (String) -> Int64?
    private let refreshQueue: DispatchQueue

    init(
        refreshQueue: DispatchQueue = DispatchQueue.global(qos: .utility),
        importantCapacityReader: ((String) -> Int64?)? = nil
    ) {
        self.refreshQueue = refreshQueue
        self.importantCapacityReader = importantCapacityReader ?? { path in
            let url = URL(fileURLWithPath: path)
            return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
        }
    }

    var onImportantCapacityUpdated: (() -> Void)? {
        get {
            importantLock.lock()
            defer { importantLock.unlock() }
            return importantCapacityCallback
        }
        set {
            importantLock.lock()
            importantCapacityCallback = newValue
            importantLock.unlock()
        }
    }

    private let keys: [URLResourceKey] = [
        .volumeNameKey,
        .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey,
        .volumeIsInternalKey,
        .volumeIsRemovableKey,
        .volumeIsEjectableKey,
        .volumeIsReadOnlyKey,
        .volumeIsLocalKey
    ]

    func collectVolumes(
        now: TimeInterval = Date().timeIntervalSinceReferenceDate,
        forceRefreshImportant: Bool = false
    ) -> [DiskVolumeInfo] {
        var urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        let rootURL = URL(fileURLWithPath: "/")
        if !urls.contains(where: { $0.path == "/" }) {
            urls.insert(rootURL, at: 0)
        }

        var volumes: [DiskVolumeInfo] = []
        var seenPaths = Set<String>()

        for url in urls {
            let path = url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { continue }
            guard let info = readVolumeInfo(
                at: url,
                normalizedPath: path,
                now: now,
                forceRefreshImportant: forceRefreshImportant
            ) else { continue }
            volumes.append(info)
        }

        // 根卷始终排在第一位，其余内置卷优先，其次按总容量降序
        volumes.sort { a, b in
            if a.isRootVolume != b.isRootVolume { return a.isRootVolume }
            if a.isInternal != b.isInternal { return a.isInternal }
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return volumes
    }

    private func readVolumeInfo(
        at url: URL,
        normalizedPath: String,
        now: TimeInterval,
        forceRefreshImportant: Bool
    ) -> DiskVolumeInfo? {
        var st = stat()
        let deviceID: dev_t = (stat(normalizedPath, &st) == 0) ? st.st_dev : 0

        var fs = statfs()
        let fsType: String
        var statfsTotal: UInt64 = 0
        var statfsAvail: UInt64 = 0
        if statfs(normalizedPath, &fs) == 0 {
            let rawFS = withUnsafePointer(to: &fs.f_fstypename) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                    String(cString: $0)
                }
            }
            fsType = Self.friendlyFileSystemName(rawFS)
            statfsTotal = UInt64(fs.f_blocks) &* UInt64(fs.f_bsize)
            statfsAvail = UInt64(fs.f_bavail) &* UInt64(fs.f_bsize)
        } else {
            fsType = "APFS"
        }

        let vals = try? url.resourceValues(forKeys: Set(keys))
        let total = UInt64(max(0, vals?.volumeTotalCapacity ?? 0))
        let avail = UInt64(max(0, vals?.volumeAvailableCapacity ?? 0))
        let effectiveTotal = total > 0 ? total : statfsTotal
        let effectiveAvail = avail > 0 ? avail : statfsAvail

        // 跳过 0 字节的虚拟挂载点（除非是根卷）
        let isRoot = normalizedPath == "/"
        guard effectiveTotal > 0 || isRoot else { return nil }

        let name: String = {
            if let vName = vals?.volumeName, !vName.isEmpty { return vName }
            if isRoot { return "Macintosh HD" }
            return (normalizedPath as NSString).lastPathComponent
        }()

        let isLocal = vals?.volumeIsLocal ?? true
        let isInternal = vals?.volumeIsInternal ?? isRoot
        let isRemovable = vals?.volumeIsRemovable ?? false
        let isEjectable = vals?.volumeIsEjectable ?? false
        let isReadOnly = vals?.volumeIsReadOnly ?? false

        // 仅对本地可写 APFS/根卷异步查询 ImportantUsage（APFS Purgeable 空间），避免网络卷卡顿
        if isLocal && !isReadOnly {
            let availDeltaTriggered = recordAvailableAndCheckDelta(for: normalizedPath, availableBytes: effectiveAvail)
            refreshImportantCapacityAsync(
                for: normalizedPath,
                now: now,
                force: forceRefreshImportant || availDeltaTriggered
            )
        }
        let cachedImportant = readCachedImportantCapacity(for: normalizedPath)
        let effectiveImportant = max(effectiveAvail, cachedImportant ?? effectiveAvail)

        return DiskVolumeInfo(
            name: name,
            mountPath: normalizedPath,
            deviceID: deviceID,
            fileSystemType: fsType,
            totalBytes: effectiveTotal,
            availableBytes: effectiveAvail,
            importantAvailableBytes: min(effectiveTotal, effectiveImportant),
            isRootVolume: isRoot,
            isInternal: isInternal,
            isRemovable: isRemovable,
            isEjectable: isEjectable,
            isReadOnly: isReadOnly,
            isNetworkVolume: !isLocal
        )
    }

    /// 记录当前 `availableBytes`，若较上次变动达到阈值则返回 `true`，触发 APFS 可清除空间重算
    func recordAvailableAndCheckDelta(for path: String, availableBytes: UInt64) -> Bool {
        importantLock.lock()
        defer { importantLock.unlock() }
        defer { lastAvailableByPath[path] = availableBytes }
        guard let previous = lastAvailableByPath[path] else { return false }
        let delta = availableBytes >= previous ? (availableBytes - previous) : (previous - availableBytes)
        return delta >= Self.importantRefreshDeltaThresholdBytes
    }

    func readCachedImportantCapacity(for path: String) -> UInt64? {
        importantLock.lock()
        defer { importantLock.unlock() }
        return cachedImportantByPath[path]
    }

    func refreshImportantCapacityAsync(for path: String, now: TimeInterval, force: Bool = false) {
        importantLock.lock()
        let lastFetch = lastImportantFetchByPath[path] ?? 0
        if inFlightPaths.contains(path) {
            if force {
                pendingForceRefreshPaths.insert(path)
            }
            importantLock.unlock()
            return
        }
        let shouldFetch = force || lastFetch == 0 || (now - lastFetch) >= Self.importantRefreshIntervalSeconds
        if shouldFetch {
            inFlightPaths.insert(path)
        }
        importantLock.unlock()
        guard shouldFetch else { return }

        let reader = self.importantCapacityReader
        refreshQueue.async { [weak self] in
            let important = reader(path)
            let finishedAt = Date().timeIntervalSinceReferenceDate
            guard let self else { return }
            self.importantLock.lock()
            let previous = self.cachedImportantByPath[path]
            var didChange = false
            if let important, important >= 0 {
                let updated = UInt64(important)
                self.cachedImportantByPath[path] = updated
                didChange = (previous != updated)
            }
            self.lastImportantFetchByPath[path] = finishedAt
            self.inFlightPaths.remove(path)
            let needsFollowUp = self.pendingForceRefreshPaths.remove(path) != nil
            let callback = self.importantCapacityCallback
            self.importantLock.unlock()

            if didChange || force {
                callback?()
            }
            if needsFollowUp {
                self.refreshImportantCapacityAsync(for: path, now: finishedAt, force: true)
            }
        }
    }

    static func friendlyFileSystemName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "apfs": return "APFS"
        case "hfs": return "Mac OS Extended (HFS+)"
        case "exfat": return "ExFAT"
        case "msdos": return "FAT32"
        case "ntfs": return "NTFS"
        case "smbfs": return "SMB"
        case "nfs": return "NFS"
        case "webdav": return "WebDAV"
        case "udf": return "UDF"
        case "cd9660": return "ISO 9660"
        default:
            return raw.isEmpty ? "Unknown" : raw.uppercased()
        }
    }
}
