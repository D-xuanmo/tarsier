import Foundation
import Darwin
import CryptoKit

// MARK: - Cleanup Rule & Candidate Models

enum StorageCleanupCategory: String, CaseIterable, Identifiable, Sendable {
    case developer
    case browserCaches
    case appCaches
    case logs
    case trashAndInstallers

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .developer: return L10n.t("开发者产物与包缓存", "Developer & Package Caches")
        case .browserCaches: return L10n.t("浏览器网页缓存", "Browser Caches")
        case .appCaches: return L10n.t("应用缓存", "Application Caches")
        case .logs: return L10n.t("日志与诊断报告", "Logs & Crash Reports")
        case .trashAndInstallers: return L10n.t("废纸篓与旧安装包", "Trash & Old Installers")
        }
    }

    var symbolName: String {
        switch self {
        case .developer: return "hammer.fill"
        case .browserCaches: return "globe"
        case .appCaches: return "tray.full.fill"
        case .logs: return "doc.text.fill"
        case .trashAndInstallers: return "trash.fill"
        }
    }
}

enum CleanupRiskLevel: String, Sendable, Equatable {
    /// 缓存/中间产物，清理后按需自动重建，无数据丢失风险（默认勾选）
    case safe
    /// 可能需要重新下载或包含用户下载的安装包/废纸篓内容（默认不勾选，需人工审阅）
    case review

    @MainActor
    var localizedTitle: String {
        switch self {
        case .safe: return L10n.t("安全可清", "Safe")
        case .review: return L10n.t("建议审阅", "Review")
        }
    }
}

/// 只删除扫描时预览过的废纸篓项目，重新验证废纸篓目录实体以及每个直接子项。
struct TrashSnapshot: Sendable, Equatable {
    /// 废纸篓根目录标识：只校验设备号与 inode（允许访达更新 `.DS_Store` 引起目录 ctime 变动，但防目录替换/符号链接劫持）
    struct DirectoryIdentity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    struct Identity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ path: String, directory: Bool = false) {
            var info = stat()
            guard lstat(path, &info) == 0, !directory || info.st_mode & S_IFMT == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    // 每个顶层条目只保留一份摘要，目录再大也不常驻完整文件树。
    struct Entry: Sendable, Equatable {
        let identity: Identity
        let digest: Data
        let allocatedBytes: UInt64

        init?(_ path: String) {
            guard let initial = Identity(path) else { return nil }
            var hash = SHA256()
            var size: UInt64 = 0
            var pending = [path]
            while let current = pending.popLast() {
                var info = stat()
                guard lstat(current, &info) == 0, info.st_dev == initial.device else { return nil }
                let stamp = info.st_ctimespec
                hash.update(data: Data("\(info.st_ino):\(stamp.tv_sec):\(stamp.tv_nsec):\(current)\0".utf8))
                if info.st_mode & S_IFMT == S_IFDIR {
                    if let names = try? FileManager.default.contentsOfDirectory(atPath: current) {
                        for name in names.sorted() {
                            pending.append((current as NSString).appendingPathComponent(name))
                        }
                    } else {
                        // 子目录如为 0000/0111 等不可读权限，记录不可读标记而非令整份废纸篓快照失效；
                        // 真正删除阶段会在废纸篓边界内先补齐属主读写权限再移除。
                        hash.update(data: Data("UNREADABLE:\(info.st_ino):\(stamp.tv_sec):\(stamp.tv_nsec):\(current)\0".utf8))
                    }
                } else {
                    size &+= UInt64(max(0, info.st_blocks)) &* 512
                }
            }
            guard Identity(path) == initial else { return nil }
            identity = initial
            digest = Data(hash.finalize())
            allocatedBytes = size
        }
    }

    var stats: (allocatedBytes: UInt64, itemCount: Int) {
        (items.values.reduce(0) { $0 &+ $1.allocatedBytes }, items.count)
    }

    let directories: [String: DirectoryIdentity]
    let items: [String: Entry]

    init?(path: String) {
        let norm = StorageActionService.normalizedPath(path)
        self.init(directories: [norm], requirePrimaryPath: norm)
    }

    init?(directories rawPaths: [String], requirePrimaryPath: String? = nil) {
        let normPrimary = requirePrimaryPath.map(StorageActionService.normalizedPath)
        var seenDirs = Set<String>()
        var dirIdentities: [String: DirectoryIdentity] = [:]
        var entries: [String: Entry] = [:]

        for raw in rawPaths {
            let dir = StorageActionService.normalizedPath(raw)
            guard !dir.isEmpty, seenDirs.insert(dir).inserted else { continue }
            let isRequired = (normPrimary != nil && dir == normPrimary)

            guard let dirID = DirectoryIdentity(dir),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
                if isRequired { return nil }
                continue
            }

            for name in names where name != ".DS_Store" {
                let child = StorageActionService.normalizedPath((dir as NSString).appendingPathComponent(name))
                guard let entry = Entry(child) else {
                    if isRequired { return nil }
                    continue
                }
                entries[child] = entry
            }

            guard DirectoryIdentity(dir) == dirID else {
                if isRequired { return nil }
                continue
            }
            dirIdentities[dir] = dirID
        }

        if let normPrimary, dirIdentities[normPrimary] == nil {
            return nil
        }
        guard !dirIdentities.isEmpty else { return nil }
        self.directories = dirIdentities
        self.items = entries
    }
}

/// 单个可清理目标（具体到清晰路径与可解释影响说明）
struct StorageCleanupTarget: Identifiable, Sendable, Equatable {
    var id: String { path }
    var nameZh: String
    var nameEn: String
    var impactZh: String
    var impactEn: String
    var path: String
    var category: StorageCleanupCategory
    var riskLevel: CleanupRiskLevel
    var sizeBytes: UInt64
    var itemCount: Int
    /// true 表示清空目录内的子项（保留空容器目录本身，如 `DerivedData` / `~/.Trash`）；false 表示直接移走该路径本身
    var cleanContentsOnly: Bool
    /// true 表示位于 `~/.Trash` 内，需要永久删除才能立即释放磁盘空间
    var isPermanentTrashEmpty: Bool = false
    var isSelected: Bool
    var trashSnapshot: TrashSnapshot? = nil

    @MainActor
    var localizedName: String { L10n.t(nameZh, nameEn) }

    @MainActor
    var localizedImpact: String { L10n.t(impactZh, impactEn) }
}

struct StorageCleanupScanResult: Sendable, Equatable {
    var targets: [StorageCleanupTarget]
    var scannedAt: Date
    var durationSeconds: TimeInterval

    var totalReclaimableBytes: UInt64 {
        targets.reduce(0) { $0 &+ $1.sizeBytes }
    }

    var safeReclaimableBytes: UInt64 {
        targets.filter { $0.riskLevel == .safe }.reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedBytes: UInt64 {
        targets.filter(\.isSelected).reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedCount: Int {
        targets.filter(\.isSelected).count
    }

    mutating func toggleSelection(path: String) {
        guard let index = targets.firstIndex(where: { $0.path == path }) else { return }
        targets[index].isSelected.toggle()
        guard targets[index].isSelected else { return }
        let permanent = targets[index].isPermanentTrashEmpty
        for i in targets.indices where targets[i].isPermanentTrashEmpty != permanent {
            targets[i].isSelected = false
        }
    }

    var hasPermanentTrashSelected: Bool {
        targets.contains { $0.isSelected && $0.isPermanentTrashEmpty }
    }
}

struct StorageCleanupExecutionReport: Sendable, Equatable {
    var cleanedTargetCount: Int
    var movedToTrashBytes: UInt64
    var permanentlyFreedBytes: UInt64
    var lockedPaths: [String]
    var failedTargets: [(name: String, path: String, reason: String)]

    var totalHandledBytes: UInt64 {
        movedToTrashBytes &+ permanentlyFreedBytes
    }

    static func == (lhs: StorageCleanupExecutionReport, rhs: StorageCleanupExecutionReport) -> Bool {
        lhs.cleanedTargetCount == rhs.cleanedTargetCount
            && lhs.movedToTrashBytes == rhs.movedToTrashBytes
            && lhs.permanentlyFreedBytes == rhs.permanentlyFreedBytes
            && lhs.lockedPaths == rhs.lockedPaths
            && lhs.failedTargets.count == rhs.failedTargets.count
    }
}

// MARK: - Storage Cleanup Rule Engine

/// 可插拔的存储空间清理规则扫描与执行引擎：
/// - 零黑盒：每条规则标明精确路径、安全级别与影响说明。
/// - 非废纸篓目标全部经 `StorageActionService.moveToTrash` 安全可逆移除；仅显式勾选的废纸篓条目走受限永久清空。
final class StorageCleanupService: @unchecked Sendable {
    private struct FixedRule {
        let nameZh: String
        let nameEn: String
        let impactZh: String
        let impactEn: String
        let relativePath: String
        let category: StorageCleanupCategory
        let riskLevel: CleanupRiskLevel
        let cleanContentsOnly: Bool
        let isTrash: Bool
    }

    private static let minDynamicAppCacheBytes: UInt64 = 5 * 1024 * 1024 // 5 MB
    private static let minOldInstallerBytes: UInt64 = 10 * 1024 * 1024   // 10 MB
    private static let oldInstallerAgeSeconds: TimeInterval = 7 * 86400  // 7 天
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "xip", "iso"]

    private static let builtInRules: [FixedRule] = [
        // 1. 开发者产物与包管理器缓存
        FixedRule(
            nameZh: "Xcode 编译中间产物 (DerivedData)",
            nameEn: "Xcode DerivedData",
            impactZh: "可安全清理，下次在 Xcode 中打开项目时自动重新编译索引",
            impactEn: "Safe to clean; Xcode rebuilds indexes and build products automatically",
            relativePath: "Library/Developer/Xcode/DerivedData",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Xcode 模拟器缓存 (CoreSimulator Caches)",
            nameEn: "CoreSimulator Caches",
            impactZh: "模拟器运行缓存，清理后按需自动重建",
            impactEn: "Simulator runtime caches; rebuilt automatically on next launch",
            relativePath: "Library/Developer/CoreSimulator/Caches",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Xcode iOS 真机调试符号 (DeviceSupport)",
            nameEn: "Xcode iOS DeviceSupport",
            impactZh: "历史 iOS 版本真机调试符号；若后续再连旧版本真机将重新拉取",
            impactEn: "Debug symbols for connected iOS versions; re-downloaded if reconnecting older devices",
            relativePath: "Library/Developer/Xcode/iOS DeviceSupport",
            category: .developer,
            riskLevel: .review,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Xcode 历史归档包 (Archives)",
            nameEn: "Xcode Archives",
            impactZh: "包含历史 Release 打包产物与 dSYM 符号，清理前请确认不再需要导出或符号化",
            impactEn: "Contains historical release archives and dSYMs; review before removing",
            relativePath: "Library/Developer/Xcode/Archives",
            category: .developer,
            riskLevel: .review,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Homebrew 下载缓存",
            nameEn: "Homebrew Download Cache",
            impactZh: "已安装软件的离线瓶装缓存，清理不影响已装 Formula/Cask",
            impactEn: "Downloaded bottle cache; removing does not affect installed packages",
            relativePath: "Library/Caches/Homebrew",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "SwiftPM 包缓存",
            nameEn: "Swift Package Manager Cache",
            impactZh: "Swift 依赖仓库缓存，下次解析包时按需拉取",
            impactEn: "Cached Swift packages; fetched again on next build if needed",
            relativePath: "Library/Caches/org.swift.swiftpm",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "CocoaPods 缓存",
            nameEn: "CocoaPods Cache",
            impactZh: "已下载的 Pod 源码包缓存，清理不影响项目内已安装的 Pods",
            impactEn: "Downloaded Pod archive cache; safe to remove",
            relativePath: "Library/Caches/CocoaPods",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "npm 包缓存 (~/.npm/_cacache)",
            nameEn: "npm Package Cache",
            impactZh: "npm 下载缓存，清理不影响任何项目的 node_modules",
            impactEn: "npm download cache; existing node_modules are unaffected",
            relativePath: ".npm/_cacache",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "pnpm 缓存",
            nameEn: "pnpm Cache",
            impactZh: "pnpm 元数据与临时下载缓存，可安全清理",
            impactEn: "pnpm metadata cache; safe to remove",
            relativePath: "Library/Caches/pnpm",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Yarn 缓存",
            nameEn: "Yarn Cache",
            impactZh: "Yarn 离线包缓存，清理后按需重新下载",
            impactEn: "Yarn package cache; re-downloaded on demand",
            relativePath: "Library/Caches/Yarn",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Python pip 缓存",
            nameEn: "Python pip Cache",
            impactZh: "pip wheel 与源码包下载缓存，不影响已安装的虚拟环境",
            impactEn: "pip wheel cache; installed Python environments are unaffected",
            relativePath: "Library/Caches/pip",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Python uv 缓存",
            nameEn: "Python uv Cache",
            impactZh: "uv 包管理器本地缓存，清理后按需重建",
            impactEn: "uv package cache; rebuilt automatically as needed",
            relativePath: "Library/Caches/uv",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Go 构建缓存 (go-build)",
            nameEn: "Go Build Cache",
            impactZh: "Go 编译器增量构建缓存，清理后首次编译略慢但完全无损",
            impactEn: "Go incremental build cache; safe to remove",
            relativePath: "Library/Caches/go-build",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Rust Cargo 下载缓存",
            nameEn: "Cargo Registry Cache",
            impactZh: "已下载的 crate 压缩包缓存，下次编译按需重新拉取",
            impactEn: "Cached crate archives; fetched again if needed",
            relativePath: ".cargo/registry/cache",
            category: .developer,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Gradle 构建与依赖缓存",
            nameEn: "Gradle Caches",
            impactZh: "清理后下次 Gradle/Android 构建会重新下载依赖和编译缓存",
            impactEn: "Next Gradle build will re-download dependencies and rebuild caches",
            relativePath: ".gradle/caches",
            category: .developer,
            riskLevel: .review,
            cleanContentsOnly: true,
            isTrash: false
        ),

        // 2. 浏览器静态网页缓存（不碰书签/历史/Cookie/密码）
        FixedRule(
            nameZh: "Google Chrome 网页缓存",
            nameEn: "Google Chrome Cache",
            impactZh: "仅清理静态网页与图片缓存，不触碰书签、登录状态与扩展",
            impactEn: "Static web cache only; bookmarks, cookies, and extensions stay untouched",
            relativePath: "Library/Caches/Google/Chrome",
            category: .browserCaches,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Safari 网页缓存",
            nameEn: "Safari Web Cache",
            impactZh: "仅清理浏览器临时缓存，不影响书签、密码与历史记录",
            impactEn: "Temporary browser cache only; bookmarks and history remain intact",
            relativePath: "Library/Caches/com.apple.Safari",
            category: .browserCaches,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Arc 浏览器缓存",
            nameEn: "Arc Browser Cache",
            impactZh: "仅清理静态资源缓存，不触碰 Space、标签页与账号数据",
            impactEn: "Static asset cache only; Spaces and tabs remain untouched",
            relativePath: "Library/Caches/company.thebrowser.Browser",
            category: .browserCaches,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Microsoft Edge 网页缓存",
            nameEn: "Microsoft Edge Cache",
            impactZh: "仅清理静态网页缓存，不影响收藏夹与登录态",
            impactEn: "Static web cache only; favorites and sessions remain intact",
            relativePath: "Library/Caches/Microsoft Edge",
            category: .browserCaches,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "Firefox 网页缓存",
            nameEn: "Firefox Cache",
            impactZh: "仅清理浏览器本地缓存，不影响配置与书签",
            impactEn: "Local browser cache only; profiles and bookmarks remain intact",
            relativePath: "Library/Caches/Firefox",
            category: .browserCaches,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),

        // 3. 日志与崩溃诊断报告
        FixedRule(
            nameZh: "应用崩溃与诊断报告",
            nameEn: "Diagnostic & Crash Reports",
            impactZh: "历史崩溃日志 (.ips / .crash)，清理后不影响任何应用运行",
            impactEn: "Historical crash logs (.ips / .crash); completely safe to remove",
            relativePath: "Library/Logs/DiagnosticReports",
            category: .logs,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),
        FixedRule(
            nameZh: "用户应用运行日志 (~/Library/Logs)",
            nameEn: "User Application Logs",
            impactZh: "各类桌面应用输出的历史文本日志，按需会自动重新生成",
            impactEn: "Historical application log files; recreated automatically if needed",
            relativePath: "Library/Logs",
            category: .logs,
            riskLevel: .safe,
            cleanContentsOnly: true,
            isTrash: false
        ),

        // 4. 废纸篓
        FixedRule(
            nameZh: "废纸篓中已删除的文件",
            nameEn: "Items in Trash",
            impactZh: "单独执行，勾选后取消其他选择。永久删除后无法还原",
            impactEn: "Selecting Trash deselects other items. Permanent deletion cannot be undone.",
            relativePath: ".Trash",
            category: .trashAndInstallers,
            riskLevel: .review,
            cleanContentsOnly: true,
            isTrash: true
        )
    ]

    enum TrashInspectionResult: Sendable, Equatable {
        case ready(StorageCleanupTarget)
        case empty
        case permissionDenied
        case unavailable(reasonZh: String, reasonEn: String)
    }

    /// 发现当前用户关联的全部有效废纸篓目录：
    /// 1) 本地主废纸篓 `<home>/.Trash`
    /// 2) iCloud 云盘废纸篓 `<home>/Library/Mobile Documents/.Trash`（开启 iCloud 桌面/文稿后删除的文件在此）
    /// 3) 已挂载外接卷的当前用户废纸篓 `/Volumes/<Vol>/.Trashes/<uid>`（仅在真实主目录或显式开启时扫描，确保单测隔离）
    static func discoverTrashDirectories(
        homeDirectory: String = NSHomeDirectory(),
        volumeMountPaths: [String] = [],
        includeExternalVolumes: Bool? = nil
    ) -> [String] {
        let normHome = StorageActionService.normalizedPath(homeDirectory)
        let primaryTrash = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent(".Trash"))
        var dirs: [String] = [primaryTrash]
        var seen: Set<String> = [primaryTrash]

        let icloudTrash = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Library/Mobile Documents/.Trash"))
        var st = stat()
        if lstat(icloudTrash, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, seen.insert(icloudTrash).inserted {
            dirs.append(icloudTrash)
        }

        let shouldScanExternal = includeExternalVolumes ?? (normHome == StorageActionService.normalizedPath(NSHomeDirectory()))
        if shouldScanExternal {
            let uid = getuid()
            var candidateMounts: [String] = volumeMountPaths.map(StorageActionService.normalizedPath)
            if let volumeEntries = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
                for entry in volumeEntries where !entry.hasPrefix(".") {
                    candidateMounts.append(StorageActionService.normalizedPath("/Volumes/\(entry)"))
                }
            }
            var seenMounts = Set<String>()
            for mount in candidateMounts {
                guard !mount.isEmpty, mount != "/", seenMounts.insert(mount).inserted else { continue }
                var mountStat = stat()
                // 跳过指向启动盘的符号链接（如 /Volumes/Macintosh HD -> /）
                guard lstat(mount, &mountStat) == 0, (mountStat.st_mode & S_IFMT) == S_IFDIR else { continue }
                let volTrash = StorageActionService.normalizedPath((mount as NSString).appendingPathComponent(".Trashes/\(uid)"))
                var volTrashStat = stat()
                if lstat(volTrash, &volTrashStat) == 0,
                   (volTrashStat.st_mode & S_IFMT) == S_IFDIR,
                   seen.insert(volTrash).inserted {
                    dirs.append(volTrash)
                }
            }
        }
        return dirs
    }

    /// 轻量检查用户废纸篓（`~/.Trash`、iCloud 云盘及外接卷废纸篓）并生成安全快照，供浮窗一键清空前确认使用
    func inspectTrash(
        homeDirectory: String = NSHomeDirectory(),
        volumeMountPaths: [String] = [],
        includeExternalVolumes: Bool? = nil
    ) -> TrashInspectionResult {
        let normHome = StorageActionService.normalizedPath(homeDirectory)
        let trashPath = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent(".Trash"))
        let allTrashDirs = Self.discoverTrashDirectories(
            homeDirectory: normHome,
            volumeMountPaths: volumeMountPaths,
            includeExternalVolumes: includeExternalVolumes
        )

        var st = stat()
        var primaryAccessible = false
        if lstat(trashPath, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFDIR {
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: trashPath)
                    primaryAccessible = true
                } catch let error as NSError {
                    if (error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoPermissionError || error.code == NSFileWriteNoPermissionError))
                        || (error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM))) {
                        return .permissionDenied
                    }
                    return .unavailable(reasonZh: error.localizedDescription, reasonEn: error.localizedDescription)
                }
            } else {
                return .unavailable(
                    reasonZh: "废纸篓目录异常或已被替换",
                    reasonEn: "Trash directory is invalid or replaced"
                )
            }
        } else {
            let code = errno
            if code == EACCES || code == EPERM { return .permissionDenied }
            if code != ENOENT {
                let message = String(cString: strerror(code))
                return .unavailable(reasonZh: message, reasonEn: message)
            }
        }

        let snapshot = TrashSnapshot(
            directories: allTrashDirs,
            requirePrimaryPath: primaryAccessible ? trashPath : nil
        )
        guard let snapshot else {
            if !primaryAccessible && allTrashDirs.count == 1 {
                return .empty
            }
            if access(trashPath, R_OK | X_OK) != 0 && (errno == EACCES || errno == EPERM) {
                return .permissionDenied
            }
            return .unavailable(
                reasonZh: "废纸篓正在变动或部分文件受系统保护",
                reasonEn: "Trash is changing or contains protected items"
            )
        }

        let stats = snapshot.stats
        guard stats.itemCount > 0 else { return .empty }

        let target = StorageCleanupTarget(
            nameZh: "废纸篓中已删除的文件",
            nameEn: "Items in Trash",
            impactZh: "永久删除后无法还原",
            impactEn: "Permanent deletion cannot be undone.",
            path: trashPath,
            category: .trashAndInstallers,
            riskLevel: .review,
            sizeBytes: stats.allocatedBytes,
            itemCount: stats.itemCount,
            cleanContentsOnly: true,
            isPermanentTrashEmpty: true,
            isSelected: true,
            trashSnapshot: snapshot
        )
        return .ready(target)
    }

    /// 扫描全部清理规则、动态大体积第三方应用缓存以及下载目录中的旧安装包
    func scan(
        homeDirectory: String = NSHomeDirectory(),
        volumeMountPaths: [String] = [],
        includeExternalVolumes: Bool? = nil,
        minDynamicAppCacheBytes: UInt64 = StorageCleanupService.minDynamicAppCacheBytes,
        minOldInstallerBytes: UInt64 = StorageCleanupService.minOldInstallerBytes,
        oldInstallerAgeSeconds: TimeInterval = StorageCleanupService.oldInstallerAgeSeconds,
        now: Date = Date()
    ) -> StorageCleanupScanResult {
        let start = Date().timeIntervalSinceReferenceDate
        let normHome = StorageActionService.normalizedPath(homeDirectory)
        var targets: [StorageCleanupTarget] = []
        var coveredPaths = Set<String>()

        // 1. 固定专项规则
        for rule in Self.builtInRules {
            let fullPath = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent(rule.relativePath))
            coveredPaths.insert(fullPath)

            // 特殊处理 ~/Library/Logs：如果已经单独收录了 DiagnosticReports，跳过它避免重复计入
            let excludedSubpaths: Set<String> = rule.relativePath == "Library/Logs"
                ? [StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Library/Logs/DiagnosticReports"))]
                : []

            let snapshot: TrashSnapshot?
            if rule.isTrash {
                let trashDirs = Self.discoverTrashDirectories(
                    homeDirectory: normHome,
                    volumeMountPaths: volumeMountPaths,
                    includeExternalVolumes: includeExternalVolumes
                )
                var primaryStat = stat()
                let requirePrimary: String? = (lstat(fullPath, &primaryStat) != 0 && errno == ENOENT) ? nil : fullPath
                snapshot = TrashSnapshot(directories: trashDirs, requirePrimaryPath: requirePrimary)
            } else {
                snapshot = nil
            }
            guard !rule.isTrash || snapshot != nil else { continue }
            let stats = snapshot?.stats ?? Self.measureDirectory(atPath: fullPath, excludingPaths: excludedSubpaths)
            // 废纸篓里即使只剩空文件夹、符号链接或 0 字节文件（itemCount > 0），也必须展示以便彻底清空
            guard stats.itemCount > 0, (rule.isTrash || stats.allocatedBytes > 0) else { continue }

            targets.append(StorageCleanupTarget(
                nameZh: rule.nameZh,
                nameEn: rule.nameEn,
                impactZh: rule.impactZh,
                impactEn: rule.impactEn,
                path: fullPath,
                category: rule.category,
                riskLevel: rule.riskLevel,
                sizeBytes: stats.allocatedBytes,
                itemCount: stats.itemCount,
                cleanContentsOnly: rule.cleanContentsOnly,
                isPermanentTrashEmpty: rule.isTrash,
                isSelected: rule.riskLevel == .safe,
                trashSnapshot: snapshot
            ))
        }

        // 2. 动态扫描 ~/Library/Caches 下超过阈值的大型第三方应用缓存
        let cachesRoot = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Library/Caches"))
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: cachesRoot) {
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let lower = entry.lowercased()
                // 跳过系统核心缓存与 Tarsier 自身
                if lower.hasPrefix("com.apple.") || lower == "cloudkit" || lower == "com.tarsier.monitor" {
                    continue
                }
                let fullPath = StorageActionService.normalizedPath((cachesRoot as NSString).appendingPathComponent(entry))
                // 若该目录或其子目录已被专项规则覆盖（如 Google/Chrome、Homebrew、pip 等），跳过防止重复
                if coveredPaths.contains(fullPath) || coveredPaths.contains(where: { $0.hasPrefix(fullPath + "/") }) {
                    continue
                }

                let stats = Self.measureDirectory(atPath: fullPath, excludingPaths: [])
                guard stats.allocatedBytes >= minDynamicAppCacheBytes else { continue }

                targets.append(StorageCleanupTarget(
                    nameZh: "\(entry) 缓存",
                    nameEn: "\(entry) Cache",
                    impactZh: "第三方应用在 ~/Library/Caches 产生的临时缓存，移至废纸篓后按需自动重建",
                    impactEn: "App cache inside ~/Library/Caches; recreated automatically if needed",
                    path: fullPath,
                    category: .appCaches,
                    riskLevel: .safe,
                    sizeBytes: stats.allocatedBytes,
                    itemCount: max(1, stats.itemCount),
                    cleanContentsOnly: false,
                    isPermanentTrashEmpty: false,
                    isSelected: true
                ))
            }
        }

        // 3. 扫描 ~/Downloads 中超过指定天数的旧安装包（.dmg / .pkg / .xip / .iso），默认不勾选供审阅
        let downloadsDir = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Downloads"))
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: downloadsDir) {
            let cutoffTimestamp = now.timeIntervalSince1970 - oldInstallerAgeSeconds
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let ext = (entry as NSString).pathExtension.lowercased()
                guard Self.installerExtensions.contains(ext) else { continue }

                let fullPath = StorageActionService.normalizedPath((downloadsDir as NSString).appendingPathComponent(entry))
                var st = stat()
                guard lstat(fullPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                let alloc = UInt64(max(0, st.st_blocks)) &* 512
                let mtime = TimeInterval(st.st_mtimespec.tv_sec)
                guard alloc >= minOldInstallerBytes, mtime <= cutoffTimestamp else { continue }

                let daysOld = max(1, Int((now.timeIntervalSince1970 - mtime) / 86400))
                targets.append(StorageCleanupTarget(
                    nameZh: entry,
                    nameEn: entry,
                    impactZh: "下载目录中已存放 \(daysOld) 天的安装镜像/安装包，确认装完后可移至废纸篓",
                    impactEn: "Installer archive sitting in Downloads for \(daysOld) days — safe to trash if already installed",
                    path: fullPath,
                    category: .trashAndInstallers,
                    riskLevel: .review,
                    sizeBytes: alloc,
                    itemCount: 1,
                    cleanContentsOnly: false,
                    isPermanentTrashEmpty: false,
                    isSelected: false
                ))
            }
        }

        targets.sort { a, b in
            if a.sizeBytes != b.sizeBytes { return a.sizeBytes > b.sizeBytes }
            return a.nameEn.localizedCaseInsensitiveCompare(b.nameEn) == .orderedAscending
        }

        let elapsed = max(0.001, Date().timeIntervalSinceReferenceDate - start)
        return StorageCleanupScanResult(
            targets: targets,
            scannedAt: Date(),
            durationSeconds: elapsed
        )
    }

    /// 执行清理计划：
    /// - 普通目标严格经 `StorageActionService.moveToTrash` 移至废纸篓（安全可逆）。
    /// - 仅显式勾选且路径严格位于受验废纸篓目录（`<home>/.Trash`、iCloud 云盘及外接卷当前用户 `.Trashes/<uid>`）内的条目才执行永久删除。
    func execute(
        selectedTargets: [StorageCleanupTarget],
        volumeMountPaths: [String] = [],
        homeDirectory: String = NSHomeDirectory(),
        includeExternalVolumes: Bool? = nil
    ) -> StorageCleanupExecutionReport {
        let normHome = StorageActionService.normalizedPath(homeDirectory)
        let expectedTrashDir = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent(".Trash"))
        let excludedLogsSubpath = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Library/Logs/DiagnosticReports"))
        let userLogsDir = StorageActionService.normalizedPath((normHome as NSString).appendingPathComponent("Library/Logs"))

        var cleanedTargetCount = 0
        var movedToTrashBytes: UInt64 = 0
        var permanentlyFreedBytes: UInt64 = 0
        var lockedPaths: [String] = []
        var failedTargets: [(name: String, path: String, reason: String)] = []

        let trashTargets = selectedTargets.filter(\.isPermanentTrashEmpty)
        if let trash = trashTargets.first, selectedTargets.count != 1 {
            return StorageCleanupExecutionReport(
                cleanedTargetCount: 0, movedToTrashBytes: 0, permanentlyFreedBytes: 0, lockedPaths: [],
                failedTargets: [(trash.nameEn, trash.path, "Empty Trash must be confirmed separately")]
            )
        }

        for target in selectedTargets where !target.isPermanentTrashEmpty {
            let normPath = StorageActionService.normalizedPath(target.path)
            if target.cleanContentsOnly {
                var info = stat()
                guard lstat(normPath, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                    failedTargets.append((target.nameEn, normPath, "Directory unavailable or replaced"))
                    continue
                }
                let children: [String]
                do {
                    children = try FileManager.default.contentsOfDirectory(atPath: normPath)
                } catch {
                    failedTargets.append((target.nameEn, normPath, error.localizedDescription))
                    continue
                }
                var targetHadFailure = false
                var targetMovedBytes: UInt64 = 0

                for child in children {
                    if child == ".DS_Store" { continue }
                    let childPath = StorageActionService.normalizedPath((normPath as NSString).appendingPathComponent(child))
                    // 如果单独在清理 ~/Library/Logs，跳过 DiagnosticReports（由独立规则控制）
                    if normPath == userLogsDir && childPath == excludedLogsSubpath {
                        continue
                    }
                    let childSize = AppUninstallerService.calculateAllocatedSize(atPath: childPath)
                    let outcome = StorageActionService.moveToTrash(path: childPath, volumeMountPaths: volumeMountPaths)
                    switch outcome {
                    case .succeeded:
                        targetMovedBytes &+= childSize
                    case .notFound:
                        targetHadFailure = true
                        failedTargets.append((target.nameEn, childPath, "Item no longer exists"))
                    case .busyOrLocked(let p, let msg):
                        targetHadFailure = true
                        lockedPaths.append(p)
                        failedTargets.append((target.nameEn, p, msg))
                    case .protectedPath(_, let en):
                        targetHadFailure = true
                        failedTargets.append((target.nameEn, childPath, en))
                    case .permissionDenied(let p, let msg):
                        targetHadFailure = true
                        failedTargets.append((target.nameEn, p, msg))
                    case .failed(let msg):
                        targetHadFailure = true
                        failedTargets.append((target.nameEn, childPath, msg))
                    }
                }
                movedToTrashBytes &+= targetMovedBytes
                if !targetHadFailure {
                    cleanedTargetCount += 1
                }
            } else {
                let outcome = StorageActionService.moveToTrash(path: normPath, volumeMountPaths: volumeMountPaths)
                switch outcome {
                case .succeeded:
                    cleanedTargetCount += 1
                    movedToTrashBytes &+= target.sizeBytes
                case .notFound:
                    failedTargets.append((target.nameEn, normPath, "Item no longer exists"))
                case .busyOrLocked(let p, let msg):
                    lockedPaths.append(p)
                    failedTargets.append((target.nameEn, p, msg))
                case .protectedPath(_, let en):
                    failedTargets.append((target.nameEn, normPath, en))
                case .permissionDenied(let p, let msg):
                    failedTargets.append((target.nameEn, p, msg))
                case .failed(let msg):
                    failedTargets.append((target.nameEn, normPath, msg))
                }
            }
        }

        // 受严格路径边界保护的废纸篓永久清空（仅允许删除经快照确认的各废纸篓目录直接子项）
        let allowedTrashDirs = Self.discoverTrashDirectories(
            homeDirectory: normHome,
            volumeMountPaths: volumeMountPaths,
            includeExternalVolumes: includeExternalVolumes
        )
        let allowedTrashDirSet = Set(allowedTrashDirs)

        for target in trashTargets {
            let normPath = StorageActionService.normalizedPath(target.path)
            guard normPath == expectedTrashDir else {
                failedTargets.append((target.nameEn, normPath, "Refused permanent delete outside Trash"))
                continue
            }
            guard let snapshot = target.trashSnapshot,
                  snapshot.items.count == target.itemCount,
                  !snapshot.directories.isEmpty,
                  snapshot.directories.keys.allSatisfy({ allowedTrashDirSet.contains($0) }),
                  TrashSnapshot(directories: allowedTrashDirs, requirePrimaryPath: snapshot.directories[expectedTrashDir] != nil ? expectedTrashDir : nil) == snapshot else {
                failedTargets.append((target.nameEn, normPath, "Trash changed or unavailable. Review the new scan."))
                continue
            }
            var freed: UInt64 = 0
            var hadFailure = false
            for (childPath, entry) in snapshot.items {
                let normChild = StorageActionService.normalizedPath(childPath)
                let parentDir = StorageActionService.normalizedPath((normChild as NSString).deletingLastPathComponent)
                let child = (normChild as NSString).lastPathComponent
                guard let expectedParentID = snapshot.directories[parentDir],
                      TrashSnapshot.DirectoryIdentity(parentDir) == expectedParentID else {
                    hadFailure = true
                    failedTargets.append((child, normChild, "Trash directory changed or replaced"))
                    continue
                }
                guard TrashSnapshot.Entry(normChild) == entry else {
                    hadFailure = true
                    failedTargets.append((child, normChild, "Item changed since scan"))
                    continue
                }
                let removalError = Self.removeTrashItemReliably(
                    atPath: normChild,
                    expectedDevice: entry.identity.device
                )
                if let removalError {
                    let outcome = StorageActionService.classifyTrashError(removalError, path: normChild)
                    switch outcome {
                    case .notFound:
                        freed &+= entry.allocatedBytes
                    case .busyOrLocked(let p, let msg):
                        hadFailure = true
                        lockedPaths.append(p)
                        failedTargets.append((child, p, msg))
                    case .permissionDenied(let p, let msg):
                        hadFailure = true
                        failedTargets.append((child, p, msg))
                    case .protectedPath(_, let en):
                        hadFailure = true
                        failedTargets.append((child, normChild, en))
                    case .failed(let msg):
                        hadFailure = true
                        failedTargets.append((child, normChild, msg))
                    case .succeeded:
                        freed &+= entry.allocatedBytes
                    }
                } else {
                    freed &+= entry.allocatedBytes
                }
            }
            permanentlyFreedBytes &+= freed
            if !hadFailure {
                cleanedTargetCount += 1
            }
        }

        return StorageCleanupExecutionReport(
            cleanedTargetCount: cleanedTargetCount,
            movedToTrashBytes: movedToTrashBytes,
            permanentlyFreedBytes: permanentlyFreedBytes,
            lockedPaths: lockedPaths,
            failedTargets: failedTargets
        )
    }

    // MARK: - Helper

    /// 安全删除已验证位于废纸篓内的单个条目：
    /// 首次直接删除；若因只读目录（0555/0000）或用户锁定标志（UF_IMMUTABLE / uchg）报权限失败，
    /// 则在不跟随符号链接且严格校验同设备的前提下解除只读/锁定标志后再重试删除。
    private static func removeTrashItemReliably(atPath path: String, expectedDevice: dev_t) -> NSError? {
        let fm = FileManager.default
        do {
            try fm.removeItem(atPath: path)
            return nil
        } catch let firstError as NSError {
            var st = stat()
            if lstat(path, &st) != 0 && errno == ENOENT {
                return nil
            }
            let classified = StorageActionService.classifyTrashError(firstError, path: path)
            guard case .permissionDenied = classified else {
                return firstError
            }

            prepareTrashSubtreeForRemoval(atPath: path, expectedDevice: expectedDevice)

            do {
                try fm.removeItem(atPath: path)
                return nil
            } catch let retryError as NSError {
                var retryStat = stat()
                if lstat(path, &retryStat) != 0 && errno == ENOENT {
                    return nil
                }
                return retryError
            }
        }
    }

    /// 迭代解除废纸篓子树内的用户锁定标志（`UF_IMMUTABLE`/`UF_APPEND`）与只读目录权限（`u+rwx`/`u+w`），
    /// 绝不跟随符号链接且始终校验 `st_dev == expectedDevice`。
    private static func prepareTrashSubtreeForRemoval(atPath rootPath: String, expectedDevice: dev_t) {
        let unlockMask = UInt32(UF_IMMUTABLE | UF_APPEND)
        var stack: [String] = [rootPath]

        while let current = stack.popLast() {
            var st = stat()
            guard lstat(current, &st) == 0, st.st_dev == expectedDevice else { continue }
            let fileType = st.st_mode & S_IFMT
            // 符号链接本身由父目录删除即可，绝不对符号链接执行 chflags/chmod 以防影响目标文件
            if fileType == S_IFLNK { continue }

            if (st.st_flags & unlockMask) != 0 {
                _ = chflags(current, st.st_flags & ~unlockMask)
            }

            if fileType == S_IFDIR {
                if (st.st_mode & 0o700) != 0o700 {
                    _ = chmod(current, (st.st_mode & 0o7777) | 0o700)
                }
                guard let dir = opendir(current) else { continue }
                while let entryPtr = readdir(dir) {
                    let nameLen = Int(entryPtr.pointee.d_namlen)
                    let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                            String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self)
                        }
                    }
                    if name == "." || name == ".." { continue }
                    stack.append((current as NSString).appendingPathComponent(name))
                }
                closedir(dir)
            } else if fileType == S_IFREG {
                if (st.st_mode & 0o200) == 0 {
                    _ = chmod(current, (st.st_mode & 0o7777) | 0o200)
                }
            }
        }
    }

    private static func measureDirectory(
        atPath path: String,
        excludingPaths: Set<String>
    ) -> (allocatedBytes: UInt64, itemCount: Int) {
        var rootStat = stat()
        guard lstat(path, &rootStat) == 0 else { return (0, 0) }
        if (rootStat.st_mode & S_IFMT) != S_IFDIR {
            return (UInt64(max(0, rootStat.st_blocks)) &* 512, 1)
        }

        guard let topEntries = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return (0, 0)
        }

        var totalBytes: UInt64 = 0
        var count = 0
        for entry in topEntries {
            if entry == ".DS_Store" { continue }
            let childPath = StorageActionService.normalizedPath((path as NSString).appendingPathComponent(entry))
            if excludingPaths.contains(childPath) { continue }
            let size = AppUninstallerService.calculateAllocatedSize(atPath: childPath)
            totalBytes &+= size
            count += 1
        }
        return (totalBytes, count)
    }
}
