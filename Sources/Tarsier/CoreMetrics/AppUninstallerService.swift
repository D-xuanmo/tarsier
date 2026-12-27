import Foundation
import AppKit
import Darwin

// MARK: - App Uninstaller Models

enum AppBinaryArchitecture: String, CaseIterable, Sendable, Equatable {
    case appleSilicon
    case universal
    case intel
    case unknown

    @MainActor
    var localizedTitle: String {
        switch self {
        case .appleSilicon: return "Apple"
        case .universal: return L10n.t("通用", "Universal")
        case .intel: return "Intel (Rosetta)"
        case .unknown: return "--"
        }
    }
}

struct InstalledAppInfo: Identifiable, Sendable, Equatable {
    var id: String { bundlePath }
    var name: String
    var bundleName: String
    var bundlePath: String
    var bundleIdentifier: String?
    var version: String
    var executableName: String?
    var architecture: AppBinaryArchitecture
    var bundleSizeBytes: UInt64
    var lastModifiedDate: Date?
    var isSystemProtected: Bool
    var isSelfApp: Bool
    var hasMeasuredSize = true

    var canUninstall: Bool {
        !isSystemProtected && !isSelfApp
    }
}

enum AppRemnantCategory: String, CaseIterable, Identifiable, Sendable {
    case appBundle
    case supportData
    case caches
    case preferences
    case containers
    case logs
    case launchAgents

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .appBundle: return L10n.t("应用本体", "Application")
        case .supportData: return L10n.t("应用数据", "App Data")
        case .caches: return L10n.t("缓存文件", "Caches")
        case .preferences: return L10n.t("偏好设置", "Preferences")
        case .containers: return L10n.t("沙盒容器", "Containers")
        case .logs: return L10n.t("日志与状态", "Logs & State")
        case .launchAgents: return L10n.t("启动项配置", "Launch Agents")
        }
    }

    var symbolName: String {
        switch self {
        case .appBundle: return "app.fill"
        case .supportData: return "folder.fill"
        case .caches: return "tray.full.fill"
        case .preferences: return "slider.horizontal.3"
        case .containers: return "shippingbox.fill"
        case .logs: return "doc.text"
        case .launchAgents: return "power"
        }
    }
}

struct AppRemnantItem: Identifiable, Sendable, Equatable {
    var id: String { path }
    var name: String
    var path: String
    var category: AppRemnantCategory
    var sizeBytes: UInt64
    var isDirectory: Bool
    var isSystemScope: Bool
    var isSelected: Bool = true
    var needsReview = false
}

struct AppUninstallPlan: Sendable {
    var app: InstalledAppInfo
    var remnants: [AppRemnantItem]
    var runningProcesses: [ProcessCollector.ProcessIdentity]
    var runningProcessPIDs: [Int32] { runningProcesses.map(\.pid) }
    var relatedStartupItems: [StartupItem]

    mutating func updateAppSize(from measured: InstalledAppInfo) {
        guard measured.bundlePath == app.bundlePath, measured.hasMeasuredSize,
              let index = remnants.firstIndex(where: { $0.category == .appBundle }) else { return }
        app = measured
        remnants[index].sizeBytes = measured.bundleSizeBytes
    }

    var totalBytes: UInt64 {
        remnants.reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedBytes: UInt64 {
        remnants.filter(\.isSelected).reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedCount: Int {
        remnants.filter(\.isSelected).count
    }
}

struct OrphanRemnantGroup: Identifiable, Sendable, Equatable {
    var id: String { bundleIdentifier.lowercased() }
    var bundleIdentifier: String
    var displayName: String
    var items: [AppRemnantItem]

    var totalBytes: UInt64 {
        items.reduce(0) { $0 &+ $1.sizeBytes }
    }
}

struct UninstallExecutionReport: Sendable, Equatable {
    var removedCount: Int
    var freedBytes: UInt64
    var lockedPaths: [String]
    var failedItems: [(path: String, reason: String)]
    var appName: String? = nil

    static func == (lhs: UninstallExecutionReport, rhs: UninstallExecutionReport) -> Bool {
        lhs.removedCount == rhs.removedCount
            && lhs.freedBytes == rhs.freedBytes
            && lhs.lockedPaths == rhs.lockedPaths
            && lhs.failedItems.count == rhs.failedItems.count
            && lhs.appName == rhs.appName
    }
}

struct UninstallApplyResult: Sendable {
    var updatedApps: [InstalledAppInfo]
    var updatedPlan: AppUninstallPlan?
    var nextSelectedAppPath: String?
    var appBundleRemoved: Bool
    var report: UninstallExecutionReport
}

enum OrphanTrashFailureKind: Equatable, Sendable {
    case permissionDenied
    case busyOrLocked
    case protectedPath
    case other
}

struct OrphanTrashFailureItem: Identifiable, Equatable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var category: AppRemnantCategory
    var kind: OrphanTrashFailureKind
    var detail: String
    var detailZh: String? = nil

    @MainActor
    var localizedDetail: String {
        if let detailZh {
            return L10n.t(detailZh, detail)
        }
        return detail
    }
}

struct OrphanTrashReport: Equatable, Sendable {
    var groupID: String
    var groupDisplayName: String
    var bundleIdentifier: String
    var removedCount: Int
    var freedBytes: UInt64
    var failedItems: [OrphanTrashFailureItem]

    var hasPermissionFailure: Bool {
        failedItems.contains { $0.kind == .permissionDenied }
    }

    var hasContainerPermissionFailure: Bool {
        failedItems.contains { $0.kind == .permissionDenied && $0.category == .containers }
    }

    var lockedPaths: [String] {
        failedItems.filter { $0.kind == .busyOrLocked }.map(\.path)
    }
}

// MARK: - App Uninstaller Service

/// 原生 macOS 应用卸载与残留扫描引擎：
/// - 零第三方依赖，基于 Mach-O 头部识别架构、基于 Bundle ID + 严格安全词匹配残留，杜绝误删无关应用。
/// - 孤儿残留扫描自动排除 `/System/Applications`、已装 App 及其内嵌子包、LaunchServices 注册项、运行中进程与有效启动项白名单。
final class AppUninstallerService: @unchecked Sendable {
    static let selfBundleID = Bundle.main.bundleIdentifier ?? "com.tarsier.monitor"

    /// 宽泛通用名黑名单：避免仅凭名称把系统/无关目录误匹配为某应用残留
    private static let genericNameStopList: Set<String> = [
        "app", "apps", "helper", "agent", "client", "mac", "macos", "desktop",
        "system", "apple", "data", "cache", "caches", "logs", "log", "core",
        "sync", "tool", "tools", "util", "utils", "service", "services",
        "server", "monitor", "studio", "code", "mail", "notes", "music",
        "photos", "messages", "settings", "preferences", "updater", "installer",
        "launcher", "daemon", "viewer", "player", "reader", "editor", "browser"
    ]

    /// 常见合法反域名顶级前缀（用于孤儿残留识别，避免把普通非 Bundle ID 文件夹误判为孤儿）
    private static let reverseDomainPrefixes: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "me", "co", "ai", "cn", "jp", "de", "uk", "edu", "gov", "tv", "cc", "xyz", "tech", "software"
    ]

    /// 嵌套子包扩展名（用于在已装 .app 内部采集内嵌子应用/扩展/XPC/框架的 Bundle ID，防止误判为孤儿）
    private static let embeddedBundleExtensions: Set<String> = [
        "app", "appex", "xpc", "framework", "bundle", "plugin",
        "service", "qlgenerator", "mdimporter", "prefpane"
    ]

    /// 遍历 .app/Contents 时可安全跳过的纯资源/源码/大体积非包目录
    private static let embeddedScanPrunedDirNames: Set<String> = [
        ".git", "__pycache__", "_codesignature", "headers", "privateheaders",
        "modules", "man", "include", "locales", "locale", "l10n", "i18n",
        "images", "assets", "fonts", "icons", "sounds", "audio", "video",
        "media", "textures", "shaders", "docs", "documentation", "examples",
        "test", "tests", "__tests__", "spec", "types", "@types", "site-packages",
        "venv", "strings"
    ]

    /// 顶层 Contents 下可安全跳过的大型非第三方组件子树（如 Xcode 的 Developer SDK/Toolchains）
    private static let topLevelContentsPrunedDirNames: Set<String> = [
        "developer", "_codesignature", "monobundle", "java"
    ]

    /// 首屏只读元数据。体积在列表显示后独立计算。
    /// 扫描已安装的第三方应用程序（`/Applications` 与 `~/Applications`）
    func discoverInstalledApps(
        searchRoots: [String]? = nil,
        homeDirectory: String = NSHomeDirectory()
    ) -> [InstalledAppInfo] {
        let roots = searchRoots ?? [
            "/Applications",
            (homeDirectory as NSString).appendingPathComponent("Applications")
        ]

        let fm = FileManager.default
        var discovered: [InstalledAppInfo] = []
        var seenPaths = Set<String>()

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let fullPath = (root as NSString).appendingPathComponent(entry)
                if entry.hasSuffix(".app") {
                    let norm = StorageActionService.normalizedPath(fullPath)
                    if seenPaths.insert(norm).inserted, let info = inspectAppBundle(at: norm) {
                        discovered.append(info)
                    }
                } else {
                    // 支持一级分类子目录（如 /Applications/Setapp、/Applications/JetBrains 等）
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }
                    guard let subEntries = try? fm.contentsOfDirectory(atPath: fullPath) else { continue }
                    for sub in subEntries where sub.hasSuffix(".app") {
                        let subPath = StorageActionService.normalizedPath((fullPath as NSString).appendingPathComponent(sub))
                        if seenPaths.insert(subPath).inserted, let info = inspectAppBundle(at: subPath) {
                            discovered.append(info)
                        }
                    }
                }
            }
        }

        return discovered.sorted { a, b in
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// 读取单个应用包元数据和 Mach-O 架构
    func inspectAppBundle(at bundlePath: String) -> InstalledAppInfo? {
        let norm = StorageActionService.normalizedPath(bundlePath)
        var st = stat()
        guard lstat(norm, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }

        let fileName = (norm as NSString).lastPathComponent
        let bundleStem = fileName.hasSuffix(".app") ? String(fileName.dropLast(4)) : fileName
        let plistPath = (norm as NSString).appendingPathComponent("Contents/Info.plist")

        var displayName = bundleStem
        var bundleID: String? = nil
        var version = ""
        var executableName: String? = nil

        if let data = FileManager.default.contents(atPath: plistPath),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let dn = (dict["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !dn.isEmpty {
                displayName = dn
            } else if let bn = (dict["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !bn.isEmpty {
                displayName = bn
            }
            if let bid = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
                bundleID = bid
            }
            if let v = dict["CFBundleShortVersionString"] as? String, !v.isEmpty {
                version = v
            } else if let v = dict["CFBundleVersion"] as? String, !v.isEmpty {
                version = v
            }
            if let exec = dict["CFBundleExecutable"] as? String, !exec.isEmpty {
                executableName = exec
            }
        }

        let arch: AppBinaryArchitecture
        if let executableName {
            let execPath = (norm as NSString).appendingPathComponent("Contents/MacOS/\(executableName)")
            arch = Self.detectMachOArchitecture(atPath: execPath)
        } else {
            arch = .unknown
        }

        let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        let isSystemProtected = norm.hasPrefix("/System/")
        let isSelf = (bundleID?.lowercased() == Self.selfBundleID.lowercased())

        return InstalledAppInfo(
            name: displayName,
            bundleName: bundleStem,
            bundlePath: norm,
            bundleIdentifier: bundleID,
            version: version,
            executableName: executableName,
            architecture: arch,
            bundleSizeBytes: 0,
            lastModifiedDate: modDate,
            isSystemProtected: isSystemProtected,
            isSelfApp: isSelf,
            hasMeasuredSize: false
        )
    }

    /// 为指定应用构建完整的卸载清单（应用本体 + 各目录精准关联残留 + 运行中进程 + 关联启动项）
    func buildUninstallPlan(
        for app: InstalledAppInfo,
        installedApps: [InstalledAppInfo] = [],
        processes: [ProcessItem] = [],
        startupItems: [StartupItem] = [],
        homeDirectory: String = NSHomeDirectory(),
        includeSystemLibrary: Bool = true
    ) -> AppUninstallPlan {
        var remnants: [AppRemnantItem] = [
            AppRemnantItem(
                name: (app.bundlePath as NSString).lastPathComponent,
                path: app.bundlePath,
                category: .appBundle,
                sizeBytes: app.bundleSizeBytes,
                isDirectory: true,
                isSystemScope: false,
                isSelected: true
            )
        ]

        let userLib = (homeDirectory as NSString).appendingPathComponent("Library")
        var searchLocations: [(dir: String, category: AppRemnantCategory, isSystem: Bool)] = [
            ("\(userLib)/Application Support", .supportData, false),
            ("\(userLib)/Caches", .caches, false),
            ("\(userLib)/HTTPStorages", .caches, false),
            ("\(userLib)/WebKit", .caches, false),
            ("\(userLib)/Preferences", .preferences, false),
            ("\(userLib)/Containers", .containers, false),
            ("\(userLib)/Group Containers", .containers, false),
            ("\(userLib)/Saved Application State", .logs, false),
            ("\(userLib)/Logs", .logs, false),
            ("\(userLib)/Application Scripts", .supportData, false),
            ("\(userLib)/LaunchAgents", .launchAgents, false)
        ]

        if includeSystemLibrary {
            searchLocations.append(contentsOf: [
                ("/Library/Application Support", .supportData, true),
                ("/Library/Caches", .caches, true),
                ("/Library/Preferences", .preferences, true),
                ("/Library/LaunchAgents", .launchAgents, true)
            ])
        }

        var seenPaths: Set<String> = [StorageActionService.normalizedPath(app.bundlePath)]
        let fm = FileManager.default
        let otherIDs = Set(installedApps.filter { $0.bundlePath != app.bundlePath }
            .compactMap { $0.bundleIdentifier?.lowercased() })
        let ownID = app.bundleIdentifier?.lowercased()

        for loc in searchLocations {
            if Task.isCancelled { break }
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.dir) else { continue }
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                guard Self.matchesApp(entryName: entry, app: app, category: loc.category) else { continue }

                let key = Self.stripKnownRemnantSuffix(entry.lowercased())
                guard !otherIDs.contains(key), !otherIDs.contains(entry.lowercased()) else { continue }
                let needsReview = loc.isSystem || loc.dir.hasSuffix("/Group Containers") || key != ownID
                let fullPath = StorageActionService.normalizedPath((loc.dir as NSString).appendingPathComponent(entry))
                guard seenPaths.insert(fullPath).inserted else { continue }

                var st = stat()
                guard lstat(fullPath, &st) == 0 else { continue }
                let isDir = (st.st_mode & S_IFMT) == S_IFDIR
                let bytes = isDir ? Self.calculateAllocatedSize(atPath: fullPath) : (UInt64(max(0, st.st_blocks)) &* 512)

                remnants.append(AppRemnantItem(
                    name: entry,
                    path: fullPath,
                    category: loc.category,
                    sizeBytes: bytes,
                    isDirectory: isDir,
                    isSystemScope: loc.isSystem,
                    isSelected: !needsReview,
                    needsReview: needsReview
                ))
            }
        }

        let running = Self.runningProcesses(for: app, in: processes)
        let bundlePrefix = app.bundlePath + "/"
        // 查找关联启动项
        let relatedStartups = startupItems.filter { item in
            guard !otherIDs.contains(item.label.lowercased()) else { return false }
            if item.program.hasPrefix(bundlePrefix) || item.program == app.bundlePath {
                return true
            }
            if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
                let lbl = item.label.lowercased()
                return lbl == bid || lbl.hasPrefix(bid + ".")
            }
            return false
        }

        // 将未收录但已关联的用户级 LaunchAgent plist 也补充进残留列表
        for startup in relatedStartups where startup.scope == .userAgent {
            let plistPath = StorageActionService.normalizedPath(startup.plistPath)
            if seenPaths.insert(plistPath).inserted {
                var st = stat()
                if lstat(plistPath, &st) == 0 {
                    remnants.append(AppRemnantItem(
                        name: (plistPath as NSString).lastPathComponent,
                        path: plistPath,
                        category: .launchAgents,
                        sizeBytes: UInt64(max(0, st.st_blocks)) &* 512,
                        isDirectory: false,
                        isSystemScope: false,
                        isSelected: false,
                        needsReview: true
                    ))
                }
            }
        }

        remnants.sort { a, b in
            if (a.category == .appBundle) != (b.category == .appBundle) {
                return a.category == .appBundle
            }
            if a.sizeBytes != b.sizeBytes { return a.sizeBytes > b.sizeBytes }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        return AppUninstallPlan(
            app: app,
            remnants: remnants,
            runningProcesses: running,
            relatedStartupItems: relatedStartups
        )
    }

    /// 孤儿残留扫描：查找用户 Library 中具备明确反域名 Bundle ID 但对应应用已不在本机的残留文件/目录
    func scanOrphanRemnants(
        installedApps: [InstalledAppInfo],
        processes: [ProcessItem] = [],
        startupItems: [StartupItem] = [],
        homeDirectory: String = NSHomeDirectory(),
        includeSystemAppsInWhitelist: Bool = true,
        resolveRegisteredBundleURLs: ((String) -> [URL])? = nil,
        installHistoryPath: String? = nil
    ) -> [OrphanRemnantGroup] {
        let fm = FileManager.default
        var knownBundleIDs = Set(installedApps.compactMap { $0.bundleIdentifier?.lowercased() })
        knownBundleIDs.insert(Self.selfBundleID.lowercased())

        // 1. 采集已安装 .app 内部嵌套子包（子 .app / .xpc / .appex / .framework / .bundle 等）的 Bundle ID
        //    防止如 ChatGPT.app 内嵌的 com.openai.sky.CUAService 被误判为孤儿残留
        for app in installedApps {
            for embeddedID in Self.collectEmbeddedBundleIDs(inAppBundlePath: app.bundlePath) {
                knownBundleIDs.insert(embeddedID)
            }
        }

        // 2. 排除正在运行的进程及其所属包
        for proc in processes {
            if let bundlePath = proc.bundlePath, !bundlePath.isEmpty {
                for bid in Self.collectEnclosingBundleIDs(forPath: bundlePath) {
                    knownBundleIDs.insert(bid)
                }
            }
            if !proc.executablePath.isEmpty {
                for bid in Self.collectEnclosingBundleIDs(forPath: proc.executablePath) {
                    knownBundleIDs.insert(bid)
                }
            }
        }

        // 3. 排除指向现存可执行文件或正在运行的 LaunchAgent / LaunchDaemon
        var staleStartupAppNames: [String: String] = [:]
        for item in startupItems {
            let programExists = !item.program.isEmpty && fm.fileExists(atPath: item.program)
            let labelLower = item.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard item.isRunning || programExists else {
                if !labelLower.isEmpty, let appName = Self.extractAppName(fromBundlePath: item.program) {
                    staleStartupAppNames[labelLower] = appName
                }
                continue
            }
            if !labelLower.isEmpty {
                knownBundleIDs.insert(labelLower)
            }
            if programExists {
                for bid in Self.collectEnclosingBundleIDs(forPath: item.program) {
                    knownBundleIDs.insert(bid)
                }
            }
        }

        if includeSystemAppsInWhitelist {
            for bid in collectSystemInstalledBundleIDs(homeDirectory: homeDirectory) {
                knownBundleIDs.insert(bid)
            }
            for runningApp in NSWorkspace.shared.runningApplications {
                if let bid = runningApp.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
                    knownBundleIDs.insert(bid.lowercased())
                }
            }
        }

        let launchServicesResolver: ((String) -> [URL])? = resolveRegisteredBundleURLs ?? (
            includeSystemAppsInWhitelist
                ? { bundleID in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID) }
                : nil
        )
        var launchServicesCache: [String: Bool] = [:]
        var launchServicesURLHints: [String: URL] = [:]

        let userLib = (homeDirectory as NSString).appendingPathComponent("Library")
        let scanDirs: [(dir: String, category: AppRemnantCategory)] = [
            ("\(userLib)/Containers", .containers),
            ("\(userLib)/Saved Application State", .logs),
            ("\(userLib)/Caches", .caches),
            ("\(userLib)/HTTPStorages", .caches),
            ("\(userLib)/Preferences", .preferences)
        ]

        var grouped: [String: [AppRemnantItem]] = [:]
        var preferredBundleIDByLowerID: [String: String] = [:]

        for loc in scanDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.dir) else { continue }
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                guard let candidateID = Self.extractCandidateBundleID(from: entry, category: loc.category) else {
                    continue
                }
                let lowerID = candidateID.lowercased()

                // 严格排除 Apple 系统组件与一切已知已装应用（含其内嵌组件与子 helper 前缀）
                if lowerID.hasPrefix("com.apple.") || lowerID.hasPrefix("group.com.apple.") {
                    continue
                }
                if Self.isKnownInstalledBundleID(lowerID, knownBundleIDs: knownBundleIDs) {
                    continue
                }
                // 4. LaunchServices 兜底校验：系统已注册且实体仍存在于非废纸篓/非临时目录的 Bundle ID 直接排除
                if let resolver = launchServicesResolver,
                   Self.isRegisteredInLaunchServices(
                       candidateID: candidateID,
                       lowerID: lowerID,
                       resolver: resolver,
                       cache: &launchServicesCache,
                       fallbackURLHints: &launchServicesURLHints
                   ) {
                    knownBundleIDs.insert(lowerID)
                    continue
                }

                let fullPath = StorageActionService.normalizedPath((loc.dir as NSString).appendingPathComponent(entry))
                var st = stat()
                guard lstat(fullPath, &st) == 0 else { continue }
                let isDir = (st.st_mode & S_IFMT) == S_IFDIR

                // 5. 沙盒容器反向校验：若容器元数据指向的宿主 .app / .appex 实体仍存在于磁盘上（如深层目录或 /Library 扩展），
                //    则该容器并非孤儿残留，加入已知白名单并跳过（同时过滤后续目录中同 ID 项）
                if loc.category == .containers,
                   let ownerBundlePath = Self.readContainerApplicationBundlePath(atPath: fullPath),
                   Self.isValidInstalledApplicationURL(URL(fileURLWithPath: ownerBundlePath)) {
                    knownBundleIDs.insert(lowerID)
                    for enclosingID in Self.collectEnclosingBundleIDs(forPath: ownerBundlePath) {
                        knownBundleIDs.insert(enclosingID)
                    }
                    continue
                }

                let sizeBytes = isDir ? Self.calculateAllocatedSize(atPath: fullPath) : (UInt64(max(0, st.st_blocks)) &* 512)

                let item = AppRemnantItem(
                    name: entry,
                    path: fullPath,
                    category: loc.category,
                    sizeBytes: sizeBytes,
                    isDirectory: isDir,
                    isSystemScope: false,
                    isSelected: true
                )
                grouped[lowerID, default: []].append(item)
                preferredBundleIDByLowerID[lowerID] = Self.preferBetterCasedBundleID(
                    existing: preferredBundleIDByLowerID[lowerID],
                    candidate: candidateID
                )
            }
        }

        // 仅在发现孤儿残留时再加载离线元数据源，避免无残留时的额外 I/O
        let trashedAppNames: [String: String]
        let installHistoryIndex: InstallHistoryNameIndex
        if grouped.isEmpty {
            trashedAppNames = [:]
            installHistoryIndex = .empty
        } else {
            trashedAppNames = Self.collectTrashedAppNames(homeDirectory: homeDirectory)
            let effectiveInstallHistoryPath = installHistoryPath ?? (
                includeSystemAppsInWhitelist ? "/Library/Receipts/InstallHistory.plist" : nil
            )
            installHistoryIndex = effectiveInstallHistoryPath.map { Self.loadInstallHistoryAppNames(fromPath: $0) } ?? .empty
        }

        return grouped
            .map { lowerID, items in
                let sortedItems = items.sorted { $0.sizeBytes > $1.sizeBytes }
                let preferredBundleID = preferredBundleIDByLowerID[lowerID] ?? lowerID
                let display = Self.resolveOrphanDisplayName(
                    bundleIdentifier: preferredBundleID,
                    lowerBundleID: lowerID,
                    items: sortedItems,
                    trashedAppNames: trashedAppNames,
                    installHistory: installHistoryIndex,
                    launchServicesURLHint: launchServicesURLHints[lowerID],
                    staleStartupAppNames: staleStartupAppNames
                )
                return OrphanRemnantGroup(
                    bundleIdentifier: preferredBundleID,
                    displayName: display,
                    items: sortedItems
                )
            }
            .filter { $0.totalBytes > 0 }
            .sorted { a, b in
                if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
                return a.bundleIdentifier.localizedCaseInsensitiveCompare(b.bundleIdentifier) == .orderedAscending
            }
    }

    /// 根据逐项移至废纸篓结果就地更新孤儿分组列表，保留失败项与明确错误原因，避免触发全量重扫覆盖报错
    static func applyOrphanTrashOutcomes(
        groupID: String,
        in groups: [OrphanRemnantGroup],
        outcomes: [String: StorageActionOutcome]
    ) -> (updatedGroups: [OrphanRemnantGroup], report: OrphanTrashReport?) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else {
            return (groups, nil)
        }

        let group = groups[index]
        var removedCount = 0
        var freedBytes: UInt64 = 0
        var remainingItems: [AppRemnantItem] = []
        var failedItems: [OrphanTrashFailureItem] = []

        for item in group.items {
            guard let outcome = outcomes[item.path] else {
                remainingItems.append(item)
                continue
            }
            switch outcome {
            case .succeeded:
                removedCount += 1
                freedBytes &+= item.sizeBytes
            case .notFound:
                // 目标已在磁盘消失，直接从列表移除，不再滞留为幽灵项
                removedCount += 1
            case .permissionDenied(_, let message):
                remainingItems.append(item)
                failedItems.append(OrphanTrashFailureItem(
                    path: item.path,
                    name: item.name,
                    category: item.category,
                    kind: .permissionDenied,
                    detail: message
                ))
            case .busyOrLocked(_, let message):
                remainingItems.append(item)
                failedItems.append(OrphanTrashFailureItem(
                    path: item.path,
                    name: item.name,
                    category: item.category,
                    kind: .busyOrLocked,
                    detail: message
                ))
            case .protectedPath(let reasonZh, let reasonEn):
                remainingItems.append(item)
                failedItems.append(OrphanTrashFailureItem(
                    path: item.path,
                    name: item.name,
                    category: item.category,
                    kind: .protectedPath,
                    detail: reasonEn,
                    detailZh: reasonZh
                ))
            case .failed(let message):
                remainingItems.append(item)
                failedItems.append(OrphanTrashFailureItem(
                    path: item.path,
                    name: item.name,
                    category: item.category,
                    kind: .other,
                    detail: message
                ))
            }
        }

        var updated = groups
        if remainingItems.isEmpty {
            updated.remove(at: index)
        } else {
            var updatedGroup = group
            updatedGroup.items = remainingItems
            updated[index] = updatedGroup
        }

        let report = OrphanTrashReport(
            groupID: group.id,
            groupDisplayName: group.displayName,
            bundleIdentifier: group.bundleIdentifier,
            removedCount: removedCount,
            freedBytes: freedBytes,
            failedItems: failedItems
        )
        return (updated, report)
    }

    /// 根据逐项移至废纸篓结果就地更新已安装应用列表与当前卸载计划，
    /// 避免卸载单个应用后触发全量重扫与体积重算导致列表跳动、重置或覆盖失败报告。
    static func applyUninstallOutcomes(
        plan: AppUninstallPlan,
        in apps: [InstalledAppInfo],
        outcomes: [String: StorageActionOutcome],
        stoppedStartupPaths: Set<String> = [],
        orderedVisiblePaths: [String]? = nil
    ) -> UninstallApplyResult {
        var removedCount = 0
        var freedBytes: UInt64 = 0
        var lockedPaths: [String] = []
        var failedItems: [(path: String, reason: String)] = []
        var remainingRemnants: [AppRemnantItem] = []
        var removedPaths = Set<String>()

        for item in plan.remnants {
            guard let outcome = outcomes[item.path] else {
                remainingRemnants.append(item)
                continue
            }
            switch outcome {
            case .succeeded:
                removedCount += 1
                freedBytes &+= item.sizeBytes
                removedPaths.insert(StorageActionService.normalizedPath(item.path))
            case .notFound:
                // 目标已在磁盘消失（例如应用退出时自行清理状态/缓存），不再滞留为幽灵项
                removedCount += 1
                removedPaths.insert(StorageActionService.normalizedPath(item.path))
            case .busyOrLocked(let p, let msg):
                remainingRemnants.append(item)
                lockedPaths.append(p)
                failedItems.append((p, msg))
            case .protectedPath(_, let en):
                remainingRemnants.append(item)
                failedItems.append((item.path, en))
            case .permissionDenied(let p, let msg):
                remainingRemnants.append(item)
                failedItems.append((p, msg))
            case .failed(let msg):
                remainingRemnants.append(item)
                failedItems.append((item.path, msg))
            }
        }

        let normalizedBundlePath = StorageActionService.normalizedPath(plan.app.bundlePath)
        let appBundleRemoved: Bool = {
            if removedPaths.contains(normalizedBundlePath) {
                return true
            }
            if let bundleOutcome = outcomes[plan.app.bundlePath] {
                switch bundleOutcome {
                case .succeeded, .notFound:
                    return true
                default:
                    return false
                }
            }
            return false
        }()

        let report = UninstallExecutionReport(
            removedCount: removedCount,
            freedBytes: freedBytes,
            lockedPaths: lockedPaths,
            failedItems: failedItems,
            appName: plan.app.name
        )

        if !appBundleRemoved {
            var updatedPlan = plan
            updatedPlan.remnants = remainingRemnants
            updatedPlan.runningProcesses = []
            updatedPlan.relatedStartupItems = plan.relatedStartupItems.compactMap { startup in
                let normPlist = StorageActionService.normalizedPath(startup.plistPath)
                if removedPaths.contains(normPlist) {
                    return nil
                }
                if stoppedStartupPaths.contains(normPlist) {
                    var stopped = startup
                    stopped.isEnabled = false
                    stopped.isRunning = false
                    stopped.pid = nil
                    return stopped
                }
                return startup
            }
            return UninstallApplyResult(
                updatedApps: apps,
                updatedPlan: updatedPlan,
                nextSelectedAppPath: plan.app.bundlePath,
                appBundleRemoved: false,
                report: report
            )
        }

        let updatedApps = apps.filter {
            StorageActionService.normalizedPath($0.bundlePath) != normalizedBundlePath
        }
        let remainingByNormalizedPath = Dictionary(
            updatedApps.map { (StorageActionService.normalizedPath($0.bundlePath), $0.bundlePath) },
            uniquingKeysWith: { first, _ in first }
        )

        let nextSelectedAppPath: String? = {
            let sourceOrder = orderedVisiblePaths ?? apps.map(\.bundlePath)
            if let removedIndex = sourceOrder.firstIndex(where: {
                StorageActionService.normalizedPath($0) == normalizedBundlePath
            }) {
                if removedIndex + 1 < sourceOrder.count {
                    for candidate in sourceOrder[(removedIndex + 1)...] {
                        if let resolved = remainingByNormalizedPath[StorageActionService.normalizedPath(candidate)] {
                            return resolved
                        }
                    }
                }
                if removedIndex > 0 {
                    for candidate in sourceOrder[..<removedIndex].reversed() {
                        if let resolved = remainingByNormalizedPath[StorageActionService.normalizedPath(candidate)] {
                            return resolved
                        }
                    }
                }
                return nil
            }
            for candidate in sourceOrder {
                if let resolved = remainingByNormalizedPath[StorageActionService.normalizedPath(candidate)] {
                    return resolved
                }
            }
            return nil
        }()

        return UninstallApplyResult(
            updatedApps: updatedApps,
            updatedPlan: nil,
            nextSelectedAppPath: nextSelectedAppPath,
            appBundleRemoved: true,
            report: report
        )
    }

    static func runningProcesses(for app: InstalledAppInfo, in processes: [ProcessItem]) -> [ProcessCollector.ProcessIdentity] {
        processes.compactMap { process in
            guard process.pid > 1, process.executablePath.hasPrefix(app.bundlePath + "/") ||
                  process.bundlePath == app.bundlePath else { return nil }
            return ProcessCollector.ProcessIdentity(pid: process.pid, startTimeKey: process.startTimeKey)
        }
    }

    /// 新启动的进程不在确认范围内。旧 PID 被复用时也不能向新进程发信号。
    static func canQuit(_ live: [ProcessCollector.ProcessIdentity], confirmed: [ProcessCollector.ProcessIdentity]) -> Bool {
        live.allSatisfy { $0.startTimeKey != 0 && confirmed.contains($0) }
    }

    // MARK: - Precise Matching Rules (Pure & Testable)

    static func matchesApp(entryName: String, app: InstalledAppInfo, category: AppRemnantCategory) -> Bool {
        let entryLower = entryName.lowercased()
        let strippedEntry = stripKnownRemnantSuffix(entryLower)

        // 1. 优先精确匹配 Bundle ID（支持 .plist / .savedState / TeamID.bundleID / bundleID.helper）
        if let bid = app.bundleIdentifier?.lowercased(), !bid.isEmpty {
            if strippedEntry == bid { return true }
            if strippedEntry.hasPrefix(bid + ".") { return true }
            if strippedEntry.hasSuffix("." + bid) { return true }
            if entryLower == "group.\(bid)" || entryLower.hasPrefix("group.\(bid).") { return true }
        }

        // 对于 com.apple.* 应用，严禁使用名称模糊匹配
        if let bid = app.bundleIdentifier?.lowercased(), bid.hasPrefix("com.apple.") {
            return false
        }

        // LaunchAgents / Preferences / Containers 必须由 Bundle ID 匹配，避免按应用短名误伤
        if category == .preferences || category == .containers || category == .launchAgents {
            return false
        }

        // 2. Application Support / Caches / Logs 允许严格安全应用名全匹配
        let candidates = [app.name, app.bundleName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count >= 4 && !genericNameStopList.contains($0) }

        for candidate in candidates {
            if strippedEntry == candidate { return true }
            let compactCandidate = candidate.replacingOccurrences(of: " ", with: "")
            if compactCandidate.count >= 5 && strippedEntry == compactCandidate {
                return true
            }
        }
        return false
    }

    static func extractCandidateBundleID(from entryName: String, category: AppRemnantCategory) -> String? {
        var base = entryName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }

        if category == .preferences {
            guard base.hasSuffix(".plist") else { return nil }
            base = String(base.dropLast(6))
        } else if base.hasSuffix(".savedState") {
            base = String(base.dropLast(11))
        } else if base.hasSuffix(".plist") {
            base = String(base.dropLast(6))
        } else if base.hasSuffix(".binarycookies") {
            base = String(base.dropLast(14))
        }

        // 必须是标准反域名 3+ 段（如 com.vendor.app），防止把普通目录误当成孤儿残留
        let parts = base.split(separator: ".").map(String.init)
        guard parts.count >= 3 else { return nil }
        guard reverseDomainPrefixes.contains(parts[0].lowercased()) else { return nil }
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ch in ch.isLetter || ch.isNumber || ch == "-" || ch == "_" } }) else {
            return nil
        }
        return base
    }

    static func isKnownInstalledBundleID(_ candidateLower: String, knownBundleIDs: Set<String>) -> Bool {
        if knownBundleIDs.contains(candidateLower) { return true }
        for known in knownBundleIDs {
            if candidateLower.hasPrefix(known + ".") || known.hasPrefix(candidateLower + ".") {
                return true
            }
        }
        return false
    }

    private static func stripKnownRemnantSuffix(_ lowerName: String) -> String {
        let suffixes = [".savedstate", ".plist", ".binarycookies", ".lockfile", ".cache"]
        for suffix in suffixes where lowerName.hasSuffix(suffix) {
            return String(lowerName.dropLast(suffix.count))
        }
        return lowerName
    }

    // MARK: - Mach-O Binary Architecture Detection & Size Calculator

    /// 读取二进制前 256 字节 Mach-O 头判断 Apple Silicon / Universal / Intel 架构（零子进程开销）
    static func detectMachOArchitecture(atPath path: String) -> AppBinaryArchitecture {
        guard let handle = FileHandle(forReadingAtPath: path) else { return .unknown }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256), data.count >= 12 else { return .unknown }

        let magic = data.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        switch magic {
        case 0xFEEDFACF: // MH_MAGIC_64 (little endian)
            let cputype = data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: Int32.self) }
            if cputype == CPU_TYPE_ARM64 { return .appleSilicon }
            if cputype == CPU_TYPE_X86_64 { return .intel }
            return .unknown
        case 0xBEBAFECA, 0xCAFEBABE: // FAT_CIGAM / FAT_MAGIC
            let isSwapped = (magic == 0xBEBAFECA)
            let rawCount = data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }
            let archCount = Int(isSwapped ? rawCount.byteSwapped : rawCount)
            var hasArm64 = false
            var hasX86 = false
            let maxInspect = min(archCount, (data.count - 8) / 20)
            for idx in 0..<maxInspect {
                let offset = 8 + idx * 20
                let rawCPU = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
                let cpu = Int32(bitPattern: isSwapped ? rawCPU.byteSwapped : rawCPU)
                if cpu == CPU_TYPE_ARM64 { hasArm64 = true }
                if cpu == CPU_TYPE_X86_64 { hasX86 = true }
            }
            if hasArm64 && hasX86 { return .universal }
            if hasArm64 { return .appleSilicon }
            if hasX86 { return .intel }
            return .unknown
        default:
            return .unknown
        }
    }

    /// 快速统计目录或单文件的实际磁盘占块字节数（不跟随符号链接）
    static func calculateAllocatedSize(atPath path: String) -> UInt64 {
        var rootStat = stat()
        guard lstat(path, &rootStat) == 0 else { return 0 }
        let fileType = rootStat.st_mode & S_IFMT
        if fileType != S_IFDIR {
            return UInt64(max(0, rootStat.st_blocks)) &* 512
        }

        var total: UInt64 = 0
        var stack: [String] = [path]
        while let current = stack.popLast() {
            if Task.isCancelled { return 0 }
            guard let dir = opendir(current) else { continue }
            let fd = dirfd(dir)
            while let entryPtr = readdir(dir) {
                let nameLen = Int(entryPtr.pointee.d_namlen)
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                        String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self)
                    }
                }
                if name == "." || name == ".." { continue }
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFDIR {
                    stack.append("\(current)/\(name)")
                } else {
                    total &+= UInt64(max(0, st.st_blocks)) &* 512
                }
            }
            closedir(dir)
        }
        return total
    }

    private func collectSystemInstalledBundleIDs(homeDirectory: String) -> Set<String> {
        let systemDirs = [
            "/System/Applications",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
            "/Library/Input Methods",
            "/Library/PreferencePanes",
            (homeDirectory as NSString).appendingPathComponent("Library/Input Methods"),
            (homeDirectory as NSString).appendingPathComponent("Library/PreferencePanes")
        ]
        let fm = FileManager.default
        var ids = Set<String>()
        for dir in systemDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries {
                let lower = entry.lowercased()
                guard lower.hasSuffix(".app") || lower.hasSuffix(".prefpane") else { continue }
                if let bid = Self.readBundleIdentifier(atBundlePath: "\(dir)/\(entry)") {
                    ids.insert(bid.lowercased())
                }
            }
        }
        return ids
    }

    static func readBundleIdentifier(atBundlePath bundlePath: String) -> String? {
        let fm = FileManager.default
        let ext = (bundlePath as NSString).pathExtension.lowercased()
        let plistCandidates: [String]
        if ext == "framework" {
            plistCandidates = [
                "\(bundlePath)/Versions/Current/Resources/Info.plist",
                "\(bundlePath)/Resources/Info.plist",
                "\(bundlePath)/Info.plist"
            ]
        } else {
            plistCandidates = [
                "\(bundlePath)/Contents/Info.plist",
                "\(bundlePath)/Info.plist",
                "\(bundlePath)/Resources/Info.plist"
            ]
        }
        for plistPath in plistCandidates {
            guard let data = fm.contents(atPath: plistPath),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let bid = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bid.isEmpty else {
                continue
            }
            return bid
        }
        return nil
    }

    /// 沿路径向上采集所有外层现存 Bundle（.app / .appex / .xpc / .prefPane）的 Bundle ID
    static func collectEnclosingBundleIDs(forPath path: String) -> Set<String> {
        var ids = Set<String>()
        var current = StorageActionService.normalizedPath(path)
        let fm = FileManager.default
        while current.count > 1 {
            let ext = (current as NSString).pathExtension.lowercased()
            if ext == "app" || ext == "appex" || ext == "xpc" || ext == "prefpane" {
                if fm.fileExists(atPath: current), let bid = readBundleIdentifier(atBundlePath: current) {
                    ids.insert(bid.lowercased())
                }
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return ids
    }

    /// 递归采集已安装 `.app` 内部嵌套子包（`.app` / `.appex` / `.xpc` / `.framework` / `.bundle` 等）的 Bundle ID。
    /// 使用 POSIX `opendir`/`readdir` 且不跟随符号链接，自动裁剪非包资源子树并限制遍历预算以保证性能。
    static func collectEmbeddedBundleIDs(
        inAppBundlePath appBundlePath: String,
        maxDepth: Int = 14,
        maxVisitedDirs: Int = 15_000
    ) -> Set<String> {
        let contentsPath = (StorageActionService.normalizedPath(appBundlePath) as NSString)
            .appendingPathComponent("Contents")
        var rootStat = stat()
        guard lstat(contentsPath, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return []
        }

        var ids = Set<String>()
        var visitedDirs = 0
        var stack: [(path: String, depth: Int, isTopContents: Bool)] = [(contentsPath, 0, true)]

        while let frame = stack.popLast() {
            if visitedDirs >= maxVisitedDirs { break }
            visitedDirs += 1

            guard let dir = opendir(frame.path) else { continue }
            let fd = dirfd(dir)
            while let entryPtr = readdir(dir) {
                let nameLen = Int(entryPtr.pointee.d_namlen)
                let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                        String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self)
                    }
                }
                if name == "." || name == ".." { continue }

                let dType = Int32(entryPtr.pointee.d_type)
                if dType == DT_LNK { continue }
                let isDir: Bool
                if dType == DT_DIR {
                    isDir = true
                } else if dType == DT_UNKNOWN {
                    var st = stat()
                    isDir = (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0) && ((st.st_mode & S_IFMT) == S_IFDIR)
                } else {
                    isDir = false
                }
                guard isDir else { continue }

                let lowerName = name.lowercased()
                if frame.isTopContents && topLevelContentsPrunedDirNames.contains(lowerName) {
                    continue
                }

                let childPath = "\(frame.path)/\(name)"
                let ext = (lowerName as NSString).pathExtension

                if !ext.isEmpty && embeddedBundleExtensions.contains(ext) {
                    if let bid = readBundleIdentifier(atBundlePath: childPath) {
                        ids.insert(bid.lowercased())
                    }
                    if frame.depth < maxDepth {
                        let nextSubdir = ext == "framework" ? "\(childPath)/Versions" : "\(childPath)/Contents"
                        var subStat = stat()
                        if lstat(nextSubdir, &subStat) == 0, (subStat.st_mode & S_IFMT) == S_IFDIR {
                            stack.append((nextSubdir, frame.depth + 1, ext != "framework"))
                        } else {
                            stack.append((childPath, frame.depth + 1, false))
                        }
                    }
                    continue
                }

                if ext == "lproj" || embeddedScanPrunedDirNames.contains(lowerName) {
                    continue
                }
                if frame.depth < maxDepth {
                    stack.append((childPath, frame.depth + 1, false))
                }
            }
            closedir(dir)
        }

        return ids
    }

    static func isValidInstalledApplicationURL(_ url: URL, fileManager: FileManager = .default) -> Bool {
        guard url.isFileURL else { return false }
        let path = StorageActionService.normalizedPath(url.path)
        if path.contains("/.Trash/") || path.contains("/.Trashes/") { return false }
        if path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/")
            || path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/") {
            return false
        }
        return fileManager.fileExists(atPath: path)
    }

    private static func isRegisteredInLaunchServices(
        candidateID: String,
        lowerID: String,
        resolver: (String) -> [URL],
        cache: inout [String: Bool],
        fallbackURLHints: inout [String: URL]
    ) -> Bool {
        if let cached = cache[lowerID] { return cached }

        var lookupKeys: [String] = [candidateID]
        if candidateID != lowerID {
            lookupKeys.append(lowerID)
        }
        var parts = candidateID.split(separator: ".").map(String.init)
        while parts.count > 3 {
            parts.removeLast()
            let parent = parts.joined(separator: ".")
            lookupKeys.append(parent)
            let parentLower = parent.lowercased()
            if parentLower != parent {
                lookupKeys.append(parentLower)
            }
        }

        var found = false
        var seenKeys = Set<String>()
        for key in lookupKeys {
            guard seenKeys.insert(key).inserted else { continue }
            let urls = resolver(key)
            if urls.contains(where: { isValidInstalledApplicationURL($0) }) {
                found = true
                break
            }
            if fallbackURLHints[lowerID] == nil,
               let hintURL = urls.first(where: { $0.isFileURL && extractAppName(fromBundlePath: $0.path) != nil }) {
                fallbackURLHints[lowerID] = hintURL
            }
        }
        cache[lowerID] = found
        return found
    }

    // MARK: - Offline Orphan App Name Resolution

    struct InstallHistoryNameIndex: Sendable {
        var singlePackageNames: [String: String]
        var multiPackageNames: [String: String]

        static let empty = InstallHistoryNameIndex(singlePackageNames: [:], multiPackageNames: [:])

        func resolve(lowerBundleID: String) -> (name: String, matchedParent: Bool)? {
            if let exact = singlePackageNames[lowerBundleID] {
                return (exact, false)
            }
            if let exact = multiPackageNames[lowerBundleID] {
                return (exact, false)
            }
            for parent in AppUninstallerService.parentBundleIDs(of: lowerBundleID) {
                if let name = singlePackageNames[parent] {
                    return (name, true)
                }
                if let name = multiPackageNames[parent] {
                    return (name, true)
                }
            }
            return nil
        }
    }

    /// 常见独立软件的离线名称兜底表（仅收录 Bundle ID 最后一段难以直观识别的应用，且仅在本地元数据未命中时启用）
    private static let wellKnownBundleDisplayNames: [String: String] = [
        "com.tencent.xinwechat": "WeChat",
        "com.tencent.qq": "QQ",
        "com.tencent.mqq": "QQ",
        "com.tencent.tenvideo": "Tencent Video",
        "com.tencent.meeting": "Tencent Meeting",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.microsoft.vscode": "Visual Studio Code",
        "com.microsoft.rdc.macos": "Microsoft Remote Desktop",
        "com.electron.lark": "Lark",
        "com.bytedance.feishu": "Feishu",
        "com.alibaba.dingtalkmac": "DingTalk",
        "com.netease.163music": "NetEase Music",
        "com.kingsoft.wpsoffice.mac": "WPS Office",
        "us.zoom.xos": "Zoom",
        "com.hnc.discord": "Discord",
        "com.googlecode.iterm2": "iTerm2",
        "com.sublimetext.4": "Sublime Text",
        "com.sublimetext.3": "Sublime Text",
        "com.abnerworks.typora": "Typora",
        "com.bohemiancoding.sketch3": "Sketch",
        "com.agilebits.onepassword7": "1Password",
        "com.1password.1password": "1Password",
        "ru.keepcoder.telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "com.docker.docker": "Docker Desktop",
        "com.google.chrome": "Google Chrome",
        "org.mozilla.firefox": "Firefox",
        "com.brave.browser": "Brave Browser",
        "com.operasoftware.opera": "Opera",
        "com.jetbrains.intellij": "IntelliJ IDEA",
        "com.jetbrains.pycharm": "PyCharm",
        "com.jetbrains.webstorm": "WebStorm",
        "com.jetbrains.goland": "GoLand",
        "com.jetbrains.clion": "CLion",
        "com.jetbrains.datagrip": "DataGrip",
        "com.bilibili.bilibili": "Bilibili"
    ]

    /// 平台 / 打包 / 发布形态后缀（回退解析时直接剥离，不附加到标题上）
    private static let platformNoiseSegments: Set<String> = [
        "mac", "macos", "macosx", "osx", "darwin", "desktop", "client",
        "app", "application", "gui", "main", "native", "universal",
        "arm64", "x86_64", "release", "prod", "production", "stable",
        "retail", "direct", "mas", "appstore", "setapp", "dmg", "pkg",
        "bin", "ui", "core"
    ]

    /// 常见组件 / 角色后缀（回退或父级命中时转为易读组件标签，避免标题只剩 Helper/Updater）
    private static let roleSuffixLabels: [String: String] = [
        "helper": "Helper",
        "agent": "Agent",
        "daemon": "Daemon",
        "updater": "Updater",
        "autoupdate": "Updater",
        "installer": "Installer",
        "launcher": "Launcher",
        "service": "Service",
        "xpc": "Service",
        "xpcservice": "Service",
        "extension": "Extension",
        "appex": "Extension",
        "plugin": "Plugin",
        "widget": "Widget",
        "share": "Share Extension",
        "quicklook": "QuickLook",
        "renderer": "Renderer",
        "gpu": "GPU Helper",
        "crashpad": "Crash Reporter",
        "crashreporter": "Crash Reporter",
        "loginitem": "Login Item",
        "loginhelper": "Login Helper",
        "background": "Background",
        "notification": "Notifications",
        "notifications": "Notifications",
        "sync": "Sync",
        "menubar": "Menu Bar",
        "statusitem": "Menu Bar"
    ]

    /// 常见短缩写词（全小写时转为全大写而非首字母大写）
    private static let knownAcronyms: Set<String> = [
        "qq", "ai", "ui", "tv", "im", "os", "vm", "ip", "id",
        "vpn", "ssh", "sql", "pdf", "ocr", "ftp", "rss", "wps", "ide"
    ]

    private static let genericInstallerDisplayNames: Set<String> = [
        "install", "installer", "uninstall", "uninstaller",
        "package", "update", "updater", "software update",
        "command line tools", "macos"
    ]

    /// 多级纯离线名称解析：
    /// 1) 沙盒容器元数据 -> 2) 废纸篓 .app Info.plist -> 3) InstallHistory.plist
    /// -> 4) LaunchServices 残余 URL / 失效启动项路径 -> 5) 离线知名表 + 保留大小写与智能去后缀
    static func resolveOrphanDisplayName(
        bundleIdentifier: String,
        lowerBundleID: String,
        items: [AppRemnantItem],
        trashedAppNames: [String: String] = [:],
        installHistory: InstallHistoryNameIndex = .empty,
        launchServicesURLHint: URL? = nil,
        staleStartupAppNames: [String: String] = [:]
    ) -> String {
        let trailingRole = trailingRoleLabel(for: lowerBundleID)

        // 1. 沙盒容器元数据（~/Library/Containers/<bundleID>/.com.apple.containermanagerd.metadata.plist / Container.plist）
        for item in items where item.category == .containers {
            if let containerName = extractAppNameFromContainer(atPath: item.path) {
                return containerName
            }
        }

        // 2. 废纸篓中仍存在的 .app（精确命中或父 Bundle ID 命中）
        if let trashHit = lookupExactOrParent(lowerBundleID: lowerBundleID, in: trashedAppNames) {
            return appendRoleIfNeeded(baseName: trashHit.name, roleLabel: trashHit.matchedParent ? trailingRole : nil)
        }

        // 3. 系统安装历史（/Library/Receipts/InstallHistory.plist）
        if let historyHit = installHistory.resolve(lowerBundleID: lowerBundleID) {
            return appendRoleIfNeeded(baseName: historyHit.name, roleLabel: historyHit.matchedParent ? trailingRole : nil)
        }

        // 4a. LaunchServices 残余 URL 线索（例如指向 ~/.Trash/App.app 或已卸载卷）
        if let hintURL = launchServicesURLHint {
            if let bundleName = readBundleDisplayNameIfExists(atBundlePath: hintURL.path) {
                return bundleName
            }
            if let pathName = extractAppName(fromBundlePath: hintURL.path) {
                return pathName
            }
        }

        // 4b. 已失效启动项中残留的 .app 程序路径
        if let startupHit = lookupExactOrParent(lowerBundleID: lowerBundleID, in: staleStartupAppNames) {
            return appendRoleIfNeeded(baseName: startupHit.name, roleLabel: startupHit.matchedParent ? trailingRole : nil)
        }

        // 5a. 离线常见难识别 Bundle ID 映射表
        if let knownHit = lookupExactOrParent(lowerBundleID: lowerBundleID, in: wellKnownBundleDisplayNames) {
            return appendRoleIfNeeded(baseName: knownHit.name, roleLabel: knownHit.matchedParent ? trailingRole : nil)
        }

        // 5b. 保留大小写 + 剥离平台/版本/角色后缀的智能推断
        return inferDisplayName(fromBundleIdentifier: bundleIdentifier)
    }

    /// 读取沙盒容器元数据 plist 中记录的原始宿主包路径（支持现代 containermanagerd 与旧版 Container.plist）
    static func readContainerApplicationBundlePath(atPath containerPath: String) -> String? {
        let fm = FileManager.default
        let plistPaths = [
            "\(containerPath)/.com.apple.containermanagerd.metadata.plist",
            "\(containerPath)/Container.plist"
        ]
        for plistPath in plistPaths {
            guard let data = fm.contents(atPath: plistPath),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            if let bundlePath = extractApplicationBundlePath(fromContainerMetadata: dict) {
                return bundlePath
            }
        }
        return nil
    }

    /// 从沙盒容器元数据 plist 中提取原始应用名（支持现代 containermanagerd 与旧版 Container.plist）
    static func extractAppNameFromContainer(atPath containerPath: String) -> String? {
        guard let bundlePath = readContainerApplicationBundlePath(atPath: containerPath) else {
            return nil
        }
        if let existingName = readBundleDisplayNameIfExists(atBundlePath: bundlePath) {
            return existingName
        }
        return extractAppName(fromBundlePath: bundlePath)
    }

    private static func extractApplicationBundlePath(fromContainerMetadata dict: [String: Any]) -> String? {
        let candidates: [Any?] = [
            (((dict["MCMMetadataInfo"] as? [String: Any])?["SandboxProfileDataValidationInfo"] as? [String: Any])?["SandboxProfileDataValidationParametersKey"] as? [String: Any])?["application_bundle"],
            ((dict["SandboxProfileDataValidationInfo"] as? [String: Any])?["SandboxProfileDataValidationParametersKey"] as? [String: Any])?["application_bundle"],
            (dict["MCMMetadataInfo"] as? [String: Any])?["application_bundle"],
            dict["application_bundle"]
        ]
        for raw in candidates {
            if let path = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                return path
            }
        }
        return nil
    }

    /// 扫描废纸篓顶层 .app 包，构建 bundleID -> 应用名 映射
    static func collectTrashedAppNames(homeDirectory: String) -> [String: String] {
        let trashDir = (homeDirectory as NSString).appendingPathComponent(".Trash")
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: trashDir) else { return [:] }

        var names: [String: String] = [:]
        for entry in entries where entry.lowercased().hasSuffix(".app") {
            let fullPath = (trashDir as NSString).appendingPathComponent(entry)
            guard let bid = readBundleIdentifier(atBundlePath: fullPath)?.lowercased(), !bid.isEmpty else {
                continue
            }
            if let displayName = readBundleDisplayNameIfExists(atBundlePath: fullPath)
                ?? extractAppName(fromBundlePath: fullPath) {
                names[bid] = displayName
            }
        }
        return names
    }

    /// 解析 `/Library/Receipts/InstallHistory.plist`，按时间顺序提取包标识对应的最新可读软件名
    static func loadInstallHistoryAppNames(fromPath path: String) -> InstallHistoryNameIndex {
        guard let data = FileManager.default.contents(atPath: path),
              let entries = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            return .empty
        }

        var singlePackageNames: [String: String] = [:]
        var multiPackageNames: [String: String] = [:]

        for entry in entries {
            guard let rawName = entry["displayName"] as? String,
                  let cleanName = cleanInstallHistoryDisplayName(rawName),
                  let packageIDs = entry["packageIdentifiers"] as? [String],
                  !packageIDs.isEmpty else {
                continue
            }

            let thirdPartyIDs = packageIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && !$0.hasPrefix("com.apple.") }
            guard !thirdPartyIDs.isEmpty else { continue }

            let isSingle = thirdPartyIDs.count == 1
            for pkgID in thirdPartyIDs {
                if isSingle {
                    singlePackageNames[pkgID] = cleanName
                } else {
                    multiPackageNames[pkgID] = cleanName
                }

                for suffix in [".pkg", ".installer", ".app"] where pkgID.hasSuffix(suffix) {
                    let stripped = String(pkgID.dropLast(suffix.count))
                    if stripped.split(separator: ".").count >= 3 {
                        multiPackageNames[stripped] = cleanName
                    }
                }
            }
        }

        return InstallHistoryNameIndex(
            singlePackageNames: singlePackageNames,
            multiPackageNames: multiPackageNames
        )
    }

    private static func cleanInstallHistoryDisplayName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [".pkg", ".app"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard name.count >= 2 else { return nil }
        let lower = name.lowercased()
        if lower.hasPrefix("macos ") || lower.hasPrefix("os x ") || genericInstallerDisplayNames.contains(lower) {
            return nil
        }
        if extractCandidateBundleID(from: name, category: .caches) != nil {
            return nil
        }
        return name
    }

    /// 读取现存 `.app` 包的本地化或 `Info.plist` 显示名称
    static func readBundleDisplayNameIfExists(atBundlePath bundlePath: String) -> String? {
        let norm = StorageActionService.normalizedPath(bundlePath)
        var st = stat()
        guard lstat(norm, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }

        if let localized = Bundle(path: norm)?.localizedInfoDictionary {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let raw = (localized[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   isUsableAppDisplayName(raw) {
                    return raw
                }
            }
        }

        let plistCandidates = [
            "\(norm)/Contents/Info.plist",
            "\(norm)/Info.plist"
        ]
        let fm = FileManager.default
        for plistPath in plistCandidates {
            guard let data = fm.contents(atPath: plistPath),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let raw = (dict[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   isUsableAppDisplayName(raw) {
                    return raw
                }
            }
        }
        return nil
    }

    /// 从任意路径中提取最外层 `.app`（或次选 `.appex` / `.prefPane`）的可读应用名
    static func extractAppName(fromBundlePath path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isInTrash = trimmed.contains("/.Trash/") || trimmed.contains("/.Trashes/")
        let components = (trimmed as NSString).pathComponents

        for component in components {
            if component.lowercased().hasSuffix(".app") {
                var stem = String(component.dropLast(4))
                if isInTrash {
                    stem = stripTrashTimestampSuffix(stem)
                }
                stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableAppDisplayName(stem) {
                    return stem
                }
            }
        }

        for component in components.reversed() {
            let lower = component.lowercased()
            for ext in [".appex", ".prefpane"] where lower.hasSuffix(ext) {
                let stem = String(component.dropLast(ext.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableAppDisplayName(stem) {
                    return stem
                }
            }
        }
        return nil
    }

    private static func stripTrashTimestampSuffix(_ stem: String) -> String {
        // 清理 macOS 废纸篓同名冲突附加的时间戳，例如 "OldApp 14.32.10" 或 "OldApp 14-32-10"
        let chars = Array(stem)
        guard chars.count > 9 else { return stem }
        let tail = String(chars.suffix(9))
        let tailChars = Array(tail)
        let isSepMatch = (tailChars[0] == " ")
            && tailChars[1].isNumber && tailChars[2].isNumber
            && (tailChars[3] == "." || tailChars[3] == "-")
            && tailChars[4].isNumber && tailChars[5].isNumber
            && tailChars[6] == tailChars[3]
            && tailChars[7].isNumber && tailChars[8].isNumber
        return isSepMatch ? String(chars.dropLast(9)) : stem
    }

    private static func isUsableAppDisplayName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        let lower = trimmed.lowercased()
        if ["app", "application", "installer", "helper", "wrapper"].contains(lower) {
            return false
        }
        return true
    }

    /// 在无本地元数据时，保留原始大小写并剥离末尾平台/版本/角色后缀以推断最可读的产品名
    static func inferDisplayName(fromBundleIdentifier bundleIdentifier: String) -> String {
        let rawParts = bundleIdentifier.split(separator: ".").map(String.init)
        guard !rawParts.isEmpty else { return bundleIdentifier }
        var segments = rawParts.count >= 2 ? Array(rawParts.dropFirst()) : rawParts

        var strippedRole: String? = nil
        while segments.count > 1, let last = segments.last {
            let lower = last.lowercased()
            if isVersionSegment(lower) || platformNoiseSegments.contains(lower) {
                segments.removeLast()
                continue
            }
            if let role = roleSuffixLabels[lower] {
                if strippedRole == nil {
                    strippedRole = role
                }
                segments.removeLast()
                continue
            }
            break
        }

        let chosen = segments.last ?? rawParts.last ?? bundleIdentifier
        let baseName = formatBundleToken(chosen)
        return appendRoleIfNeeded(baseName: baseName, roleLabel: strippedRole)
    }

    private static func isVersionSegment(_ lower: String) -> Bool {
        guard !lower.isEmpty else { return false }
        let body = lower.hasPrefix("v") && lower.count > 1 ? String(lower.dropFirst()) : lower
        return body.allSatisfy { $0.isNumber }
    }

    private static func formatBundleToken(_ token: String) -> String {
        let words = token
            .split { $0 == "-" || $0 == "_" }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return token }

        return words.map { word in
            let lower = word.lowercased()
            if knownAcronyms.contains(lower) && word == lower {
                return word.uppercased()
            }
            let hasUppercase = word.contains { $0.isUppercase }
            if hasUppercase {
                // 保留 iTerm2 / macOS / ChatGPT / VSCode 等原始驼峰写法；仅将如 myApp 纠正为 MyApp
                let chars = Array(word)
                if chars.count >= 2 && chars[0].isLowercase && chars[1].isUppercase {
                    return word
                }
                if lower.hasPrefix("mac") && chars.count > 3 && chars[3].isUppercase {
                    return word
                }
                return word.prefix(1).uppercased() + word.dropFirst()
            }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    private static func trailingRoleLabel(for lowerBundleID: String) -> String? {
        let parts = lowerBundleID.split(separator: ".").map(String.init)
        guard parts.count >= 4 else { return nil }
        for seg in parts.dropFirst(3).reversed() {
            if isVersionSegment(seg) || platformNoiseSegments.contains(seg) { continue }
            if let role = roleSuffixLabels[seg] {
                return role
            }
            break
        }
        return nil
    }

    private static func appendRoleIfNeeded(baseName: String, roleLabel: String?) -> String {
        guard let roleLabel, !roleLabel.isEmpty else { return baseName }
        if baseName.lowercased().contains(roleLabel.lowercased()) {
            return baseName
        }
        return "\(baseName) (\(roleLabel))"
    }

    private static func parentBundleIDs(of lowerBundleID: String) -> [String] {
        var parts = lowerBundleID.split(separator: ".").map(String.init)
        var parents: [String] = []
        while parts.count > 3 {
            parts.removeLast()
            parents.append(parts.joined(separator: "."))
        }
        return parents
    }

    private static func lookupExactOrParent(
        lowerBundleID: String,
        in table: [String: String]
    ) -> (name: String, matchedParent: Bool)? {
        if let exact = table[lowerBundleID] {
            return (exact, false)
        }
        for parent in parentBundleIDs(of: lowerBundleID) {
            if let hit = table[parent] {
                return (hit, true)
            }
        }
        return nil
    }

    private static func preferBetterCasedBundleID(existing: String?, candidate: String) -> String {
        guard let existing else { return candidate }
        let existingUpperCount = existing.filter(\.isUppercase).count
        let candidateUpperCount = candidate.filter(\.isUppercase).count
        return candidateUpperCount > existingUpperCount ? candidate : existing
    }
}
