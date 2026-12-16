import Foundation
import Darwin

// MARK: - Storage Node Metadata Models

/// 预留文件/目录分类位（一期用于展示图标提示与大文件标签，二期直接复用做空间清理分类汇总）
enum StorageCategory: UInt8, CaseIterable, Sendable, Equatable {
    case general = 0
    case application = 1
    case cache = 2
    case developer = 3
    case logs = 4
    case media = 5
    case archive = 6
    case system = 7

    @MainActor
    var localizedTitle: String {
        switch self {
        case .general: return L10n.t("通用", "General")
        case .application: return L10n.t("应用", "Apps")
        case .cache: return L10n.t("缓存", "Caches")
        case .developer: return L10n.t("开发产物", "Developer")
        case .logs: return L10n.t("日志", "Logs")
        case .media: return L10n.t("媒体", "Media")
        case .archive: return L10n.t("归档镜像", "Archives")
        case .system: return L10n.t("系统", "System")
        }
    }

    static func classify(name: String, isDirectory: Bool) -> StorageCategory {
        let lower = name.lowercased()
        if isDirectory {
            if lower.hasSuffix(".app") || lower == "applications" {
                return .application
            }
            if lower == "caches" || lower == "cache" || lower == ".cache" || lower == "httpstorages" {
                return .cache
            }
            if lower == "deriveddata" || lower == "node_modules" || lower == ".cargo" || lower == ".gradle"
                || lower == "pods" || lower == "build" || lower == ".build" || lower == "coresimulator"
                || lower == "developer" || lower == "homebrew" || lower == "docker" || lower == ".venv" {
                return .developer
            }
            if lower == "logs" || lower == "diagnosticreports" {
                return .logs
            }
            if lower == "system" || lower == "library" {
                return .system
            }
            return .general
        }

        let ext = (lower as NSString).pathExtension
        switch ext {
        case "dmg", "iso", "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "pkg", "xip", "ipsw":
            return .archive
        case "mp4", "mov", "mkv", "avi", "m4v", "webm", "mp3", "wav", "flac", "aac", "m4a",
             "png", "jpg", "jpeg", "heic", "webp", "gif", "psd", "dng", "cr2", "nef", "arw":
            return .media
        case "log", "crash", "ips", "diag":
            return .logs
        case "raw", "qcow2", "vmdk", "vdi", "o", "a", "dylib", "dSYM":
            return .developer
        default:
            return .general
        }
    }
}

struct DiskNodeFlags: OptionSet, Sendable, Equatable {
    let rawValue: UInt8

    static let isDirectory    = DiskNodeFlags(rawValue: 1 << 0)
    static let isPackage      = DiskNodeFlags(rawValue: 1 << 1)
    static let isHidden       = DiskNodeFlags(rawValue: 1 << 2)
    static let isSymlink      = DiskNodeFlags(rawValue: 1 << 3)
    static let isAccessDenied = DiskNodeFlags(rawValue: 1 << 4)
}

/// 面向 UI 渲染的不可变目录/文件摘要快照
struct DiskNodeSummary: Identifiable, Sendable, Equatable {
    var id: String { path }
    var name: String
    var path: String
    var allocatedBytes: UInt64
    var logicalBytes: UInt64
    var fileCount: Int
    var directoryCount: Int
    var modifiedAt: TimeInterval
    var flags: DiskNodeFlags
    var category: StorageCategory
    var omittedSmallFileCount: Int = 0
    var omittedSmallFileBytes: UInt64 = 0

    var isDirectory: Bool { flags.contains(.isDirectory) }
    var isPackage: Bool { flags.contains(.isPackage) }
    var isHidden: Bool { flags.contains(.isHidden) }
    var isSymlink: Bool { flags.contains(.isSymlink) }
    var isAccessDenied: Bool { flags.contains(.isAccessDenied) }

    /// 目录下总项数（文件 + 子目录）
    var totalItemCount: Int { fileCount + directoryCount }
}

/// 面向多层可视化（气泡微缩预览 / 旭日透视环 / 嵌套矩形树图）的不可变子树快照
struct DiskHierarchySlice: Identifiable, Sendable, Equatable {
    var id: String { summary.path }
    var summary: DiskNodeSummary
    var children: [DiskHierarchySlice]
}

/// 大文件 Top 列表项
struct DiskLargeFileItem: Identifiable, Sendable, Equatable {
    var id: String { path }
    var name: String
    var path: String
    var parentPath: String
    var allocatedBytes: UInt64
    var logicalBytes: UInt64
    var modifiedAt: TimeInterval
    var category: StorageCategory
}

/// 扫描过程实时进度快照
struct DiskScanProgress: Sendable, Equatable {
    var rootPath: String
    var scannedBytes: UInt64
    var scannedFiles: Int
    var scannedDirectories: Int
    var skippedProtectedDirs: Int
    var currentPath: String
    var elapsedSeconds: TimeInterval
}

/// 目录扫描被跳过的原因分类
enum DiskSkipReason: UInt8, Codable, Sendable, Equatable {
    /// POSIX 权限不足（EACCES，通常为 root 或其他系统账号专属的 0700/0750 目录）
    case permissionDenied = 0
    /// 系统策略拦截（EPERM，未授完全磁盘访问时的 TCC 隐私目录，或 SIP / DataVault 受保护目录）
    case operationNotPermitted = 1
}

/// 被跳过目录的轻量样本记录（供扫描结果详情气泡查看）
struct DiskSkippedDirectory: Identifiable, Codable, Sendable, Equatable {
    var id: String { path }
    var path: String
    var reason: DiskSkipReason
}

/// 可跨进程序列化的目录树节点快照（供特权补扫子进程回传并合并到主索引）
struct DiskTreeNodeSnapshot: Codable, Sendable, Equatable {
    var name: String
    var allocatedBytes: UInt64
    var logicalBytes: UInt64
    var fileCount: Int
    var directoryCount: Int
    var modifiedAt: TimeInterval
    var flagsRaw: UInt8
    var categoryRaw: UInt8
    var omittedSmallFileCount: Int
    var omittedSmallFileBytes: UInt64
    var children: [DiskTreeNodeSnapshot]
}

/// 扫描结果汇总
struct DiskScanResult: Sendable {
    var index: DiskTreeIndex
    var rootPath: String
    var rootDeviceID: dev_t
    var totalAllocatedBytes: UInt64
    var totalFiles: Int
    var totalDirectories: Int
    var skippedProtectedDirs: Int
    var skippedPermissionDeniedDirs: Int = 0
    var skippedOperationNotPermittedDirs: Int = 0
    var skippedProtectedSamples: [DiskSkippedDirectory] = []
    var didRunPrivilegedSupplementScan: Bool = false
    var durationSeconds: TimeInterval
    var completedAt: Date
    var wasCancelled: Bool
}

// MARK: - Compact In-Memory Directory Tree Index

/// 紧凑内存目录树索引：
/// - 节点只保存相对文件名（路径按需拼接），并对单目录下极大量小文件做受控裁剪保留汇总，确保全盘扫描内存可控。
/// - 内置线程安全锁，提供 O(depth) 路径定位、即时下钻、子树大文件提取以及删除/重扫增量更新接口（Mutator）。
final class DiskTreeIndex: @unchecked Sendable {
    fileprivate final class Node {
        let name: String
        var allocatedBytes: UInt64
        var logicalBytes: UInt64
        var fileCount: Int
        var directoryCount: Int
        var modifiedAt: TimeInterval
        var flags: DiskNodeFlags
        var category: StorageCategory
        var omittedSmallFileCount: Int
        var omittedSmallFileBytes: UInt64
        weak var parent: Node?
        var children: [Node]

        init(
            name: String,
            allocatedBytes: UInt64 = 0,
            logicalBytes: UInt64 = 0,
            fileCount: Int = 0,
            directoryCount: Int = 0,
            modifiedAt: TimeInterval = 0,
            flags: DiskNodeFlags = [],
            category: StorageCategory = .general,
            omittedSmallFileCount: Int = 0,
            omittedSmallFileBytes: UInt64 = 0,
            parent: Node? = nil,
            children: [Node] = []
        ) {
            self.name = name
            self.allocatedBytes = allocatedBytes
            self.logicalBytes = logicalBytes
            self.fileCount = fileCount
            self.directoryCount = directoryCount
            self.modifiedAt = modifiedAt
            self.flags = flags
            self.category = category
            self.omittedSmallFileCount = omittedSmallFileCount
            self.omittedSmallFileBytes = omittedSmallFileBytes
            self.parent = parent
            self.children = children
        }
    }

    let rootPath: String
    private let rootNode: Node
    private let lock = NSLock()

    fileprivate init(rootPath: String, rootNode: Node) {
        self.rootPath = StorageActionService.normalizedPath(rootPath)
        self.rootNode = rootNode
    }

    convenience init(rootPath: String, snapshot: DiskTreeNodeSnapshot) {
        func buildNode(_ snap: DiskTreeNodeSnapshot, parent: Node?) -> Node {
            let node = Node(
                name: snap.name,
                allocatedBytes: snap.allocatedBytes,
                logicalBytes: snap.logicalBytes,
                fileCount: snap.fileCount,
                directoryCount: snap.directoryCount,
                modifiedAt: snap.modifiedAt,
                flags: DiskNodeFlags(rawValue: snap.flagsRaw),
                category: StorageCategory(rawValue: snap.categoryRaw) ?? .general,
                omittedSmallFileCount: snap.omittedSmallFileCount,
                omittedSmallFileBytes: snap.omittedSmallFileBytes,
                parent: parent
            )
            node.children = snap.children.map { buildNode($0, parent: node) }
            return node
        }
        let root = buildNode(snapshot, parent: nil)
        self.init(rootPath: rootPath, rootNode: root)
    }

    /// 导出整棵索引树的可序列化快照（用于特权扫描子进程向主进程回传子树）
    func exportSnapshot() -> DiskTreeNodeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        func encode(_ node: Node) -> DiskTreeNodeSnapshot {
            DiskTreeNodeSnapshot(
                name: node.name,
                allocatedBytes: node.allocatedBytes,
                logicalBytes: node.logicalBytes,
                fileCount: node.fileCount,
                directoryCount: node.directoryCount,
                modifiedAt: node.modifiedAt,
                flagsRaw: node.flags.rawValue,
                categoryRaw: node.category.rawValue,
                omittedSmallFileCount: node.omittedSmallFileCount,
                omittedSmallFileBytes: node.omittedSmallFileBytes,
                children: node.children.map(encode)
            )
        }
        return encode(rootNode)
    }

    /// 收集指定子树下所有因权限受限而跳过的目录路径（仅遍历目录节点，返回互不包含的叶子受限路径）
    func accessDeniedDirectoryPaths(underPath path: String? = nil) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let startNode: Node
        if let path, let located = locateNodeLocked(path: path) {
            startNode = located
        } else {
            startNode = rootNode
        }
        let startPath = fullPathLocked(for: startNode)
        var denied: [String] = []

        func visit(_ node: Node, currentPath: String) {
            guard node.flags.contains(.isDirectory) else { return }
            if node.flags.contains(.isAccessDenied) {
                denied.append(currentPath)
                return
            }
            for child in node.children where child.flags.contains(.isDirectory) {
                visit(child, currentPath: joinPath(base: currentPath, name: child.name))
            }
        }

        visit(startNode, currentPath: startPath)
        return denied.sorted()
    }

    /// 获取指定路径节点的摘要（若未找到则返回 nil）
    func summary(atPath path: String) -> DiskNodeSummary? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = locateNodeLocked(path: path) else { return nil }
        return makeSummaryLocked(node: node, fullPath: fullPathLocked(for: node))
    }

    /// 获取指定路径的直接子节点摘要列表（已按实际占块降序排列）
    func children(atPath path: String) -> [DiskNodeSummary] {
        lock.lock()
        defer { lock.unlock() }
        guard let node = locateNodeLocked(path: path) else { return [] }
        let base = fullPathLocked(for: node)
        return node.children.map { child in
            let childPath = joinPath(base: base, name: child.name)
            return makeSummaryLocked(node: child, fullPath: childPath)
        }
    }

    /// 提取指定路径下最多 maxDepth 层的高占比子树快照，供多层旭日环与嵌套矩形树图使用
    func hierarchy(atPath path: String, maxDepth: Int = 3, maxChildrenPerLevel: Int = 12) -> [DiskHierarchySlice] {
        lock.lock()
        defer { lock.unlock() }
        guard maxDepth >= 1, let root = locateNodeLocked(path: path) else { return [] }
        let basePath = fullPathLocked(for: root)
        let cap = max(1, maxChildrenPerLevel)

        func build(_ parentNode: Node, parentPath: String, depth: Int) -> [DiskHierarchySlice] {
            guard depth <= maxDepth, !parentNode.children.isEmpty else { return [] }
            let slice = parentNode.children.prefix(cap)
            var result: [DiskHierarchySlice] = []
            result.reserveCapacity(slice.count)
            for child in slice where child.allocatedBytes > 0 {
                let childPath = joinPath(base: parentPath, name: child.name)
                let summary = makeSummaryLocked(node: child, fullPath: childPath)
                let grandChildren: [DiskHierarchySlice] = (depth < maxDepth && child.flags.contains(.isDirectory))
                    ? build(child, parentPath: childPath, depth: depth + 1)
                    : []
                result.append(DiskHierarchySlice(summary: summary, children: grandChildren))
            }
            return result
        }

        return build(root, parentPath: basePath, depth: 1)
    }

    /// 获取从扫描根到指定路径的面包屑序列
    func breadcrumbs(toPath path: String) -> [(name: String, path: String)] {
        lock.lock()
        defer { lock.unlock() }
        guard let target = locateNodeLocked(path: path) else {
            return [(rootNode.name, rootPath)]
        }
        var chain: [(String, String)] = []
        var cursor: Node? = target
        while let current = cursor {
            chain.append((current.name, fullPathLocked(for: current)))
            cursor = current.parent
        }
        return chain.reversed()
    }

    /// 提取指定子树下体积最大的 Top N 个单个文件（O(tree) 线性扫描 + 截断维护）
    func largestFiles(underPath path: String? = nil, limit: Int = 100, minBytes: UInt64 = 1_048_576) -> [DiskLargeFileItem] {
        lock.lock()
        defer { lock.unlock() }
        let startNode: Node
        if let path, let located = locateNodeLocked(path: path) {
            startNode = located
        } else {
            startNode = rootNode
        }
        let startPath = fullPathLocked(for: startNode)
        let cap = max(1, limit)
        var top: [DiskLargeFileItem] = []
        top.reserveCapacity(cap + 1)
        var thresholdBytes = minBytes

        func visit(_ node: Node, currentPath: String) {
            if !node.flags.contains(.isDirectory) {
                guard node.allocatedBytes >= thresholdBytes else { return }
                let parentPath = (currentPath as NSString).deletingLastPathComponent
                let item = DiskLargeFileItem(
                    name: node.name,
                    path: currentPath,
                    parentPath: parentPath.isEmpty ? "/" : parentPath,
                    allocatedBytes: node.allocatedBytes,
                    logicalBytes: node.logicalBytes,
                    modifiedAt: node.modifiedAt,
                    category: node.category
                )
                // 插入保持降序，超过上限时抬高阈值剪枝
                let idx = top.firstIndex(where: { $0.allocatedBytes < item.allocatedBytes }) ?? top.count
                if idx < cap {
                    top.insert(item, at: idx)
                    if top.count > cap {
                        top.removeLast()
                    }
                    if top.count == cap, let minInTop = top.last?.allocatedBytes {
                        thresholdBytes = max(minBytes, minInTop)
                    }
                }
                return
            }

            // 整棵目录总大小都低于当前门槛时直接剪枝，极大加速大文件提取
            guard node.allocatedBytes >= thresholdBytes else { return }
            for child in node.children {
                visit(child, currentPath: joinPath(base: currentPath, name: child.name))
            }
        }

        visit(startNode, currentPath: startPath)
        return top
    }

    /// 增量变更（Mutator）：移除指定路径节点，并沿父链向上实时扣减体积与计数，无需整盘重扫
    @discardableResult
    func removeNode(atPath path: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let target = locateNodeLocked(path: path), let parent = target.parent else {
            return 0
        }

        let removedAllocated = target.allocatedBytes
        let removedLogical = target.logicalBytes
        let removedFiles = target.flags.contains(.isDirectory) ? target.fileCount : 1
        let removedDirs = target.flags.contains(.isDirectory) ? (target.directoryCount + 1) : 0

        if let idx = parent.children.firstIndex(where: { $0 === target }) {
            parent.children.remove(at: idx)
        }
        target.parent = nil

        var cursor: Node? = parent
        while let current = cursor {
            current.allocatedBytes = current.allocatedBytes >= removedAllocated ? (current.allocatedBytes - removedAllocated) : 0
            current.logicalBytes = current.logicalBytes >= removedLogical ? (current.logicalBytes - removedLogical) : 0
            current.fileCount = max(0, current.fileCount - removedFiles)
            current.directoryCount = max(0, current.directoryCount - removedDirs)
            current.children.sort { lhs, rhs in
                if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            cursor = current.parent
        }

        return removedAllocated
    }

    /// 增量变更（Mutator）：局部重扫某个子目录后，替换原树对应分支并向上同步差值
    func replaceSubtree(atPath path: String, with freshIndex: DiskTreeIndex) {
        lock.lock()
        defer { lock.unlock() }
        let norm = StorageActionService.normalizedPath(path)
        guard let existing = locateNodeLocked(path: norm) else { return }

        freshIndex.lock.lock()
        let freshRoot = freshIndex.rootNode
        freshIndex.lock.unlock()

        let oldAlloc = existing.allocatedBytes
        let oldLogical = existing.logicalBytes
        let oldFiles = existing.fileCount
        let oldDirs = existing.directoryCount

        existing.allocatedBytes = freshRoot.allocatedBytes
        existing.logicalBytes = freshRoot.logicalBytes
        existing.fileCount = freshRoot.fileCount
        existing.directoryCount = freshRoot.directoryCount
        existing.modifiedAt = freshRoot.modifiedAt
        existing.flags = freshRoot.flags
        existing.category = freshRoot.category
        existing.omittedSmallFileCount = freshRoot.omittedSmallFileCount
        existing.omittedSmallFileBytes = freshRoot.omittedSmallFileBytes
        existing.children = freshRoot.children
        for child in existing.children {
            child.parent = existing
        }

        let dAlloc = Int64(existing.allocatedBytes) - Int64(oldAlloc)
        let dLogical = Int64(existing.logicalBytes) - Int64(oldLogical)
        let dFiles = existing.fileCount - oldFiles
        let dDirs = existing.directoryCount - oldDirs

        var cursor = existing.parent
        while let current = cursor {
            current.allocatedBytes = UInt64(max(0, Int64(current.allocatedBytes) + dAlloc))
            current.logicalBytes = UInt64(max(0, Int64(current.logicalBytes) + dLogical))
            current.fileCount = max(0, current.fileCount + dFiles)
            current.directoryCount = max(0, current.directoryCount + dDirs)
            current.children.sort { lhs, rhs in
                if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            cursor = current.parent
        }
    }

    // MARK: - Internal Path Helpers (must hold lock)

    private func locateNodeLocked(path: String) -> Node? {
        let norm = StorageActionService.normalizedPath(path)
        if norm == rootPath { return rootNode }

        let relative: String
        if rootPath == "/" {
            guard norm.hasPrefix("/") else { return nil }
            relative = String(norm.dropFirst())
        } else {
            guard norm.hasPrefix(rootPath + "/") else { return nil }
            relative = String(norm.dropFirst(rootPath.count + 1))
        }

        var cursor = rootNode
        for component in relative.split(separator: "/") {
            let name = String(component)
            guard let next = cursor.children.first(where: { $0.name == name }) else {
                return nil
            }
            cursor = next
        }
        return cursor
    }

    private func fullPathLocked(for node: Node) -> String {
        if node === rootNode { return rootPath }
        var components: [String] = []
        var cursor: Node? = node
        while let current = cursor, current !== rootNode {
            components.append(current.name)
            cursor = current.parent
        }
        var result = rootPath
        for component in components.reversed() {
            result = joinPath(base: result, name: component)
        }
        return result
    }

    private func joinPath(base: String, name: String) -> String {
        if base == "/" { return "/" + name }
        return base + "/" + name
    }

    private func makeSummaryLocked(node: Node, fullPath: String) -> DiskNodeSummary {
        DiskNodeSummary(
            name: node.name,
            path: fullPath,
            allocatedBytes: node.allocatedBytes,
            logicalBytes: node.logicalBytes,
            fileCount: node.fileCount,
            directoryCount: node.directoryCount,
            modifiedAt: node.modifiedAt,
            flags: node.flags,
            category: node.category,
            omittedSmallFileCount: node.omittedSmallFileCount,
            omittedSmallFileBytes: node.omittedSmallFileBytes
        )
    }
}

// MARK: - High-Performance APFS Disk Scan Engine

/// 高速并发 APFS 目录扫描引擎：
/// - 基于 POSIX `opendir` + `readdir` + `fstatat(..., AT_SYMLINK_NOFOLLOW)` 与多核并发，兼容 APFS/ExFAT/HFS+/SMB。
/// - 统计 `st_blocks * 512` 实际占块（免疫稀疏文件与未下载 iCloud 占位文件虚高）。
/// - 正确处理 macOS Catalina+ APFS 根卷与 `/System/Volumes/Data` Firmlink 边界，杜绝重复统计或跨入外接卷。
/// - 硬链接按 `(st_dev, st_ino)` 去重，符号链接永不跟随。
final class DiskScanEngine: @unchecked Sendable {
    /// 单目录内最多保留的直接文件节点数（所有子目录与 >= 1MB 文件一律保留；超出此上限的极小文件聚合到目录统计，控制全盘内存占用）
    static let maxRetainedSmallFilesPerDirectory = 120
    static let alwaysRetainFileMinBytes: UInt64 = 1_048_576 // 1 MB
    /// 扫描结果中保留的被跳过受限目录样本上限
    static let maxRetainedSkippedSamples = 200

    /// 扫描根卷 `/` 时必须跳过的重复挂载/虚拟文件系统入口（避免重复统计 `/System/Volumes/Data` 与外接卷）
    static let rootExcludedPaths: Set<String> = [
        "/System/Volumes",
        "/Volumes",
        "/dev",
        "/net",
        "/home",
        "/cores"
    ]

    /// 常见 macOS 包目录扩展名（轻量识别，避免在热路径调用昂贵的 LaunchServices API）
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "kext", "plugin", "prefpane", "xpc",
        "xcodeproj", "xcworkspace", "xcarchive", "playground",
        "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle",
        "rtfd", "pages", "numbers", "key", "vmwarevm", "pvm", "sparsebundle"
    ]

    /// 取消令牌（线程安全）
    final class CancellationToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private struct HardLinkKey: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    private final class ScanSharedState: @unchecked Sendable {
        let rootPath: String
        let allowedDevices: Set<dev_t>
        let excludedPaths: Set<String>
        let token: CancellationToken
        let startTime: TimeInterval
        let onProgress: (@Sendable (DiskScanProgress) -> Void)?

        private let stateLock = NSLock()
        private var seenHardLinks = Set<HardLinkKey>()
        private var scannedBytes: UInt64 = 0
        private var scannedFiles: Int = 0
        private var scannedDirs: Int = 0
        private var skippedProtectedDirs: Int = 0
        private var skippedPermissionDeniedDirs: Int = 0
        private var skippedOperationNotPermittedDirs: Int = 0
        private var skippedSamples: [DiskSkippedDirectory] = []
        private var lastProgressEmitTime: TimeInterval = 0

        init(
            rootPath: String,
            allowedDevices: Set<dev_t>,
            excludedPaths: Set<String>,
            token: CancellationToken,
            startTime: TimeInterval,
            onProgress: (@Sendable (DiskScanProgress) -> Void)?
        ) {
            self.rootPath = rootPath
            self.allowedDevices = allowedDevices
            self.excludedPaths = excludedPaths
            self.token = token
            self.startTime = startTime
            self.onProgress = onProgress
        }

        func claimHardLink(dev: dev_t, ino: ino_t) -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return seenHardLinks.insert(HardLinkKey(dev: dev, ino: ino)).inserted
        }

        func addStats(
            bytes: UInt64,
            files: Int,
            dirs: Int,
            skippedProtected: Int,
            skipReason: DiskSkipReason? = nil,
            samplePath: String
        ) {
            var progressToEmit: DiskScanProgress? = nil
            stateLock.lock()
            scannedBytes &+= bytes
            scannedFiles += files
            scannedDirs += dirs
            skippedProtectedDirs += skippedProtected
            if skippedProtected > 0, let skipReason {
                switch skipReason {
                case .permissionDenied:
                    skippedPermissionDeniedDirs += skippedProtected
                case .operationNotPermitted:
                    skippedOperationNotPermittedDirs += skippedProtected
                }
                if skippedSamples.count < DiskScanEngine.maxRetainedSkippedSamples {
                    skippedSamples.append(DiskSkippedDirectory(path: samplePath, reason: skipReason))
                }
            }

            let now = Date().timeIntervalSinceReferenceDate
            if onProgress != nil && (now - lastProgressEmitTime) >= 0.14 {
                lastProgressEmitTime = now
                progressToEmit = DiskScanProgress(
                    rootPath: rootPath,
                    scannedBytes: scannedBytes,
                    scannedFiles: scannedFiles,
                    scannedDirectories: scannedDirs,
                    skippedProtectedDirs: skippedProtectedDirs,
                    currentPath: samplePath,
                    elapsedSeconds: max(0, now - startTime)
                )
            }
            stateLock.unlock()

            if let progressToEmit {
                onProgress?(progressToEmit)
            }
        }

        func snapshotTotals() -> (
            bytes: UInt64,
            files: Int,
            dirs: Int,
            skipped: Int,
            skippedPermissionDenied: Int,
            skippedOperationNotPermitted: Int,
            skippedSamples: [DiskSkippedDirectory]
        ) {
            stateLock.lock()
            defer { stateLock.unlock() }
            let sortedSamples = skippedSamples.sorted { $0.path < $1.path }
            return (
                scannedBytes,
                scannedFiles,
                scannedDirs,
                skippedProtectedDirs,
                skippedPermissionDeniedDirs,
                skippedOperationNotPermittedDirs,
                sortedSamples
            )
        }
    }

    /// 执行目录扫描（同步阻塞，请在后台线程调用）
    func scan(
        rootPath rawPath: String,
        displayName: String? = nil,
        excludedPathsOverride: Set<String>? = nil,
        extraAllowedDevices: Set<dev_t> = [],
        token: CancellationToken = CancellationToken(),
        onProgress: (@Sendable (DiskScanProgress) -> Void)? = nil
    ) -> DiskScanResult {
        let startTime = Date().timeIntervalSinceReferenceDate
        let rootPath = StorageActionService.normalizedPath(rawPath)

        var rootStat = stat()
        let hasRootStat = lstat(rootPath, &rootStat) == 0
        let rootDev: dev_t = hasRootStat ? rootStat.st_dev : 0

        // macOS APFS 根卷特殊处理：
        // `/` 是只读 Sealed System Volume，而 `/Users`、`/Applications`、`/Library` 等通过 Firmlink 映射到 `/System/Volumes/Data`（不同 st_dev）。
        // 因此扫描 `/` 时需要允许根卷与 Data 卷两个 st_dev，同时排除 `/System/Volumes` 与 `/Volumes` 防止双算。
        var allowedDevices: Set<dev_t> = hasRootStat ? [rootDev] : []
        allowedDevices.formUnion(extraAllowedDevices)
        var excludedPaths: Set<String> = excludedPathsOverride ?? []
        if rootPath == "/" {
            excludedPaths.formUnion(Self.rootExcludedPaths)
            var dataStat = stat()
            if stat("/System/Volumes/Data", &dataStat) == 0 {
                allowedDevices.insert(dataStat.st_dev)
            }
        }

        let shared = ScanSharedState(
            rootPath: rootPath,
            allowedDevices: allowedDevices,
            excludedPaths: excludedPaths,
            token: token,
            startTime: startTime,
            onProgress: onProgress
        )

        let rootDisplayName: String = {
            if let displayName, !displayName.isEmpty { return displayName }
            if rootPath == "/" { return "Macintosh HD" }
            let last = (rootPath as NSString).lastPathComponent
            return last.isEmpty ? rootPath : last
        }()

        let rootNode = scanRootConcurrently(
            rootPath: rootPath,
            rootDisplayName: rootDisplayName,
            rootStat: hasRootStat ? rootStat : nil,
            shared: shared
        )

        let totals = shared.snapshotTotals()
        let elapsed = max(0.001, Date().timeIntervalSinceReferenceDate - startTime)
        let index = DiskTreeIndex(rootPath: rootPath, rootNode: rootNode)

        return DiskScanResult(
            index: index,
            rootPath: rootPath,
            rootDeviceID: rootDev,
            totalAllocatedBytes: rootNode.allocatedBytes,
            totalFiles: rootNode.fileCount,
            totalDirectories: rootNode.directoryCount,
            skippedProtectedDirs: totals.skipped,
            skippedPermissionDeniedDirs: totals.skippedPermissionDenied,
            skippedOperationNotPermittedDirs: totals.skippedOperationNotPermitted,
            skippedProtectedSamples: totals.skippedSamples,
            durationSeconds: elapsed,
            completedAt: Date(),
            wasCancelled: token.isCancelled
        )
    }

    /// 顶层目录并发调度：将顶层子目录分发到受控并发队列（最多 6~8 线程），兼顾 NVMe 高吞吐与低 CPU 占用
    private func scanRootConcurrently(
        rootPath: String,
        rootDisplayName: String,
        rootStat: stat?,
        shared: ScanSharedState
    ) -> DiskTreeIndex.Node {
        let rootNode = DiskTreeIndex.Node(
            name: rootDisplayName,
            modifiedAt: rootStat.map { TimeInterval($0.st_mtimespec.tv_sec) } ?? 0,
            flags: [.isDirectory],
            category: StorageCategory.classify(name: rootDisplayName, isDirectory: true)
        )

        guard let dir = opendir(rootPath) else {
            let err = errno
            if err == EACCES || err == EPERM {
                rootNode.flags.insert(.isAccessDenied)
                let reason: DiskSkipReason = err == EACCES ? .permissionDenied : .operationNotPermitted
                shared.addStats(bytes: 0, files: 0, dirs: 0, skippedProtected: 1, skipReason: reason, samplePath: rootPath)
            }
            return rootNode
        }

        let dirFD = dirfd(dir)
        var subDirsToScan: [(name: String, path: String, st: stat)] = []
        var directFiles: [DiskTreeIndex.Node] = []
        var directAlloc: UInt64 = 0
        var directLogical: UInt64 = 0
        var directFileCount = 0

        while let entryPtr = readdir(dir) {
            if shared.token.isCancelled { break }
            let name = Self.entryName(entryPtr)
            if name == "." || name == ".." { continue }

            let childPath = rootPath == "/" ? "/\(name)" : "\(rootPath)/\(name)"
            if shared.excludedPaths.contains(childPath) { continue }

            var st = stat()
            guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                continue
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                if !shared.allowedDevices.isEmpty && !shared.allowedDevices.contains(st.st_dev) {
                    continue
                }
                subDirsToScan.append((name, childPath, st))
            } else {
                let fileNode = buildFileNode(name: name, st: st, fileType: fileType, shared: shared)
                directAlloc &+= fileNode.allocatedBytes
                directLogical &+= fileNode.logicalBytes
                directFileCount += 1
                directFiles.append(fileNode)
            }
        }
        closedir(dir)

        if directFileCount > 0 {
            shared.addStats(bytes: directAlloc, files: directFileCount, dirs: 0, skippedProtected: 0, samplePath: rootPath)
        }

        // 并发扫描顶层各子目录（限制并发度，避免打满 SSD 与线程爆炸）
        let maxConcurrency = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount))
        let semaphore = DispatchSemaphore(value: maxConcurrency)
        let queue = DispatchQueue(label: "com.tarsier.diskscan.workers", qos: .utility, attributes: .concurrent)
        let group = DispatchGroup()
        let resultsLock = NSLock()
        var subDirNodes: [DiskTreeIndex.Node] = []
        subDirNodes.reserveCapacity(subDirsToScan.count)

        for item in subDirsToScan {
            if shared.token.isCancelled { break }
            semaphore.wait()
            group.enter()
            queue.async {
                defer {
                    semaphore.signal()
                    group.leave()
                }
                guard !shared.token.isCancelled else { return }
                let childNode = self.scanDirectoryRecursive(
                    path: item.path,
                    name: item.name,
                    dirStat: item.st,
                    shared: shared
                )
                resultsLock.lock()
                subDirNodes.append(childNode)
                resultsLock.unlock()
            }
        }
        group.wait()

        // 汇总顶层结果并组装紧凑子节点列表
        let (retainedFiles, omittedCount, omittedBytes) = compactDirectFiles(directFiles)

        var totalAlloc = directAlloc
        var totalLogical = directLogical
        var totalFiles = directFileCount
        var totalDirs = subDirNodes.count

        for sub in subDirNodes {
            sub.parent = rootNode
            totalAlloc &+= sub.allocatedBytes
            totalLogical &+= sub.logicalBytes
            totalFiles += sub.fileCount
            totalDirs += sub.directoryCount
        }
        for file in retainedFiles {
            file.parent = rootNode
        }

        var allChildren = subDirNodes
        allChildren.append(contentsOf: retainedFiles)
        allChildren.sort { lhs, rhs in
            if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        rootNode.allocatedBytes = totalAlloc
        rootNode.logicalBytes = totalLogical
        rootNode.fileCount = totalFiles
        rootNode.directoryCount = totalDirs
        rootNode.omittedSmallFileCount = omittedCount
        rootNode.omittedSmallFileBytes = omittedBytes
        rootNode.children = allChildren
        return rootNode
    }

    /// 递归扫描单个目录（在工作线程内深度优先遍历）
    private func scanDirectoryRecursive(
        path: String,
        name: String,
        dirStat: stat,
        shared: ScanSharedState
    ) -> DiskTreeIndex.Node {
        var flags: DiskNodeFlags = [.isDirectory]
        if name.hasPrefix(".") { flags.insert(.isHidden) }
        if Self.isPackageName(name) { flags.insert(.isPackage) }

        let node = DiskTreeIndex.Node(
            name: name,
            modifiedAt: TimeInterval(dirStat.st_mtimespec.tv_sec),
            flags: flags,
            category: StorageCategory.classify(name: name, isDirectory: true)
        )

        if shared.token.isCancelled { return node }

        guard let dir = opendir(path) else {
            let err = errno
            if err == EACCES || err == EPERM {
                node.flags.insert(.isAccessDenied)
                let reason: DiskSkipReason = err == EACCES ? .permissionDenied : .operationNotPermitted
                shared.addStats(bytes: 0, files: 0, dirs: 1, skippedProtected: 1, skipReason: reason, samplePath: path)
            }
            return node
        }

        let dirFD = dirfd(dir)
        var subDirNodes: [DiskTreeIndex.Node] = []
        var directFiles: [DiskTreeIndex.Node] = []
        var batchAlloc: UInt64 = 0
        var batchFiles = 0

        var totalAlloc: UInt64 = 0
        var totalLogical: UInt64 = 0
        var totalFiles = 0
        var totalDirs = 0

        while let entryPtr = readdir(dir) {
            if shared.token.isCancelled { break }
            let entryName = Self.entryName(entryPtr)
            if entryName == "." || entryName == ".." { continue }

            let childPath = path == "/" ? "/\(entryName)" : "\(path)/\(entryName)"
            if shared.excludedPaths.contains(childPath) { continue }

            var st = stat()
            guard fstatat(dirFD, entryName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                continue
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                if !shared.allowedDevices.isEmpty && !shared.allowedDevices.contains(st.st_dev) {
                    continue
                }
                let sub = scanDirectoryRecursive(path: childPath, name: entryName, dirStat: st, shared: shared)
                sub.parent = node
                subDirNodes.append(sub)
                totalAlloc &+= sub.allocatedBytes
                totalLogical &+= sub.logicalBytes
                totalFiles += sub.fileCount
                totalDirs += sub.directoryCount + 1
            } else {
                let fileNode = buildFileNode(name: entryName, st: st, fileType: fileType, shared: shared)
                totalAlloc &+= fileNode.allocatedBytes
                totalLogical &+= fileNode.logicalBytes
                totalFiles += 1
                batchAlloc &+= fileNode.allocatedBytes
                batchFiles += 1
                directFiles.append(fileNode)
            }
        }
        closedir(dir)

        shared.addStats(bytes: batchAlloc, files: batchFiles, dirs: 1, skippedProtected: 0, samplePath: path)

        let (retainedFiles, omittedCount, omittedBytes) = compactDirectFiles(directFiles)
        for file in retainedFiles {
            file.parent = node
        }

        var allChildren = subDirNodes
        allChildren.append(contentsOf: retainedFiles)
        allChildren.sort { lhs, rhs in
            if lhs.allocatedBytes != rhs.allocatedBytes { return lhs.allocatedBytes > rhs.allocatedBytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        node.allocatedBytes = totalAlloc
        node.logicalBytes = totalLogical
        node.fileCount = totalFiles
        node.directoryCount = totalDirs
        node.omittedSmallFileCount = omittedCount
        node.omittedSmallFileBytes = omittedBytes
        node.children = allChildren
        return node
    }

    private func buildFileNode(
        name: String,
        st: stat,
        fileType: mode_t,
        shared: ScanSharedState
    ) -> DiskTreeIndex.Node {
        var flags: DiskNodeFlags = []
        if name.hasPrefix(".") { flags.insert(.isHidden) }
        if fileType == S_IFLNK { flags.insert(.isSymlink) }

        let logical = UInt64(max(0, st.st_size))
        // POSIX st_blocks 固定以 512 字节为单位，代表实际占用磁盘块数（自动规避稀疏文件与未下载 iCloud 占位文件虚高）
        var allocated = UInt64(max(0, st.st_blocks)) &* 512

        // 硬链接去重：同一设备下 link count > 1 的非目录文件仅首次计入磁盘占块
        if fileType != S_IFLNK && st.st_nlink > 1 {
            if !shared.claimHardLink(dev: st.st_dev, ino: st.st_ino) {
                allocated = 0
            }
        }

        return DiskTreeIndex.Node(
            name: name,
            allocatedBytes: allocated,
            logicalBytes: logical,
            fileCount: 0,
            directoryCount: 0,
            modifiedAt: TimeInterval(st.st_mtimespec.tv_sec),
            flags: flags,
            category: StorageCategory.classify(name: name, isDirectory: false)
        )
    }

    /// 内存裁剪策略：保留全部 >= 1MB 的文件及体积前 N 的小文件，其余极小文件仅保留计数与总大小汇总
    private func compactDirectFiles(_ files: [DiskTreeIndex.Node]) -> (retained: [DiskTreeIndex.Node], omittedCount: Int, omittedBytes: UInt64) {
        guard files.count > Self.maxRetainedSmallFilesPerDirectory else {
            return (files, 0, 0)
        }

        let sorted = files.sorted { $0.allocatedBytes > $1.allocatedBytes }
        var retained: [DiskTreeIndex.Node] = []
        retained.reserveCapacity(Self.maxRetainedSmallFilesPerDirectory)
        var omittedCount = 0
        var omittedBytes: UInt64 = 0

        for (index, file) in sorted.enumerated() {
            if index < Self.maxRetainedSmallFilesPerDirectory || file.allocatedBytes >= Self.alwaysRetainFileMinBytes {
                retained.append(file)
            } else {
                omittedCount += 1
                omittedBytes &+= file.allocatedBytes
            }
        }
        return (retained, omittedCount, omittedBytes)
    }

    private static func isPackageName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        let ext = name[name.index(after: dot)...].lowercased()
        return packageExtensions.contains(ext)
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        let nameLen = Int(entry.pointee.d_namlen)
        return withUnsafePointer(to: &entry.pointee.d_name) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self)
            }
        }
    }
}
