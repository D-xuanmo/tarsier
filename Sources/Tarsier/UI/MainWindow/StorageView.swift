import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 「存储空间」主窗口大面板工作台：
/// 极简顶部控制栏 + 原生表格式目录穿透（悬停显隐行内操作）+ 大文件 Top 100 + 透明可逆空间清理。
struct StorageView: View {
    private enum StorageTab: String, CaseIterable {
        case drillDown
        case largeFiles
        case spaceCleanup

        @MainActor
        var localizedTitle: String {
            switch self {
            case .drillDown: return L10n.t("目录穿透", "Drill-Down")
            case .largeFiles: return L10n.t("大文件", "Large Files")
            case .spaceCleanup: return L10n.t("空间清理", "Cleanup")
            }
        }
    }

    private enum SortField: String, CaseIterable {
        case size
        case name
        case modified
        case items

        @MainActor
        var localizedTitle: String {
            switch self {
            case .size: return L10n.t("大小", "Size")
            case .name: return L10n.t("名称", "Name")
            case .modified: return L10n.t("修改时间", "Modified")
            case .items: return L10n.t("项数", "Items")
            }
        }
    }

    private enum LargeFileSort: String, CaseIterable {
        case size
        case oldest

        @MainActor
        var localizedTitle: String {
            switch self {
            case .size: return L10n.t("按大小", "Largest")
            case .oldest: return L10n.t("最久未改", "Oldest")
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    @ObservedObject var storageState: SystemMonitor.StorageState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permissions = SystemPermissionCenter.shared

    @AppStorage("tarsier.storage.chartMode") private var chartModeRaw: String = DiskChartMode.bubbles.rawValue
    @State private var activeTab: StorageTab = .drillDown
    @State private var searchText: String = ""
    @State private var sortField: SortField = .size
    @State private var showHiddenFiles: Bool = true
    private struct LargeFileQuery: Equatable {
        let revision: Int
        let scope: String?
    }
    @State private var largeFileQuery: LargeFileQuery?
    @State private var largeFiles: [DiskLargeFileItem] = []
    @State private var largeFileSort: LargeFileSort = .size
    @State private var largeFileScopeCurrentDir: Bool = false
    @StateObject private var drillDownHover = DiskDrillDownHoverModel()
    @StateObject private var drillDownCache = DrillDownSnapshotCache()
    @State private var hoveredRowPath: String? = nil
    @State private var isDropTargeted: Bool = false
    @State private var isHoveringScanButton: Bool = false
    @State private var scanHaloExpanded: Bool = false
    @State private var pendingTrashTarget: (name: String, path: String, sizeBytes: UInt64)? = nil
    @State private var showCleanupConfirm: Bool = false
    @State private var showSkippedDirsPopover: Bool = false

    private var chartModeBinding: Binding<DiskChartMode> {
        Binding(
            get: { DiskChartMode(rawValue: chartModeRaw) ?? .bubbles },
            set: { chartModeRaw = $0.rawValue }
        )
    }

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .none
        return df
    }()

    private static let decimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.storageState = monitor.storageState
    }

    private var volumeMountPaths: [String] {
        storageState.volumes.map(\.mountPath)
    }

    private var activeRootPath: String {
        storageState.result?.rootPath ?? storageState.scanTargetPath
    }

    private var activeCurrentPath: String {
        let cur = storageState.currentPath
        return cur.isEmpty ? activeRootPath : cur
    }

    private var activeVolumes: [DiskVolumeInfo] {
        storageState.volumes.isEmpty ? monitor.disk.volumes : storageState.volumes
    }

    private var selectedTargetPath: String {
        storageState.scanTargetPath.isEmpty ? monitor.defaultStorageScanTarget().path : storageState.scanTargetPath
    }

    private var selectedVolume: DiskVolumeInfo? {
        activeVolumes.first(where: { $0.mountPath == selectedTargetPath })
    }

    private var selectedTargetDisplayName: String {
        if let vol = selectedVolume {
            return vol.name
        }
        let home = NSHomeDirectory()
        if selectedTargetPath == home {
            return L10n.t("个人主目录 (~)", "Home (~)")
        }
        if selectedTargetPath == (home as NSString).appendingPathComponent("Library") {
            return "~/Library"
        }
        if selectedTargetPath == "/Applications" {
            return L10n.t("应用程序", "Applications")
        }
        if selectedTargetPath == (home as NSString).appendingPathComponent("Downloads") {
            return L10n.t("下载 (~/Downloads)", "Downloads")
        }
        let last = (selectedTargetPath as NSString).lastPathComponent
        if last.isEmpty || last == "/" {
            return monitor.disk.volumeName.isEmpty ? "Macintosh HD" : monitor.disk.volumeName
        }
        return last
    }

    private var currentTargetMenuTitle: String {
        if let result = storageState.result,
           let rootSummary = result.index.summary(atPath: result.rootPath) {
            return rootSummary.name
        }
        return selectedTargetDisplayName
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            Group {
                if activeTab == .drillDown, !storageState.isScanning, let result = storageState.result {
                    VStack(alignment: .leading, spacing: 12) {
                        if let lockedPath = storageState.lastLockedErrorPath {
                            lockedErrorBanner(path: lockedPath)
                        }
                        drillDownWorkspace(result: result)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if activeTab != .spaceCleanup && !storageState.isScanning && storageState.result == nil {
                    GeometryReader { geo in
                        ScrollView {
                            VStack(spacing: 12) {
                                if let lockedPath = storageState.lastLockedErrorPath {
                                    lockedErrorBanner(path: lockedPath)
                                }
                                emptyLandingWorkspace
                                    .frame(maxWidth: .infinity, minHeight: max(360, geo.size.height - (storageState.lastLockedErrorPath == nil ? 36 : 96)))
                            }
                            .padding(18)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let lockedPath = storageState.lastLockedErrorPath {
                                lockedErrorBanner(path: lockedPath)
                            }

                            if activeTab == .spaceCleanup {
                                spaceCleanupWorkspace
                            } else if storageState.isScanning {
                                scanningProgressCard
                            } else if let result = storageState.result {
                                largeFilesWorkspace(result: result)
                            }
                        }
                        .padding(18)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? TarsierPalette.disk : Color.clear,
                        style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }
        }
        .onAppear {
            monitor.refreshStorageVolumes()
            monitor.ensureDefaultStorageTargetSelected()
        }
        .onChangeCompat(of: activeTab) { newTab in
            drillDownHover.reset()
            hoveredRowPath = nil
            if newTab == .spaceCleanup {
                if storageState.cleanupResult == nil && !storageState.isScanningCleanup {
                    monitor.scanStorageCleanup()
                }
            } else {
                monitor.ensureDefaultStorageTargetSelected()
            }
        }
        .onChangeCompat(of: storageState.currentPath) { _ in
            drillDownHover.reset()
        }
        .alert(
            L10n.t("确认执行空间清理？", "Confirm Space Cleanup?"),
            isPresented: $showCleanupConfirm
        ) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(
                storageState.cleanupResult?.hasPermanentTrashSelected == true
                    ? L10n.t("清空废纸篓", "Empty Trash")
                    : L10n.t("移至废纸篓", "Move to Trash"),
                role: .destructive
            ) {
                monitor.executeStorageCleanup()
            }
        } message: {
            if let cleanup = storageState.cleanupResult {
                let count = cleanup.targets.first(where: { $0.isSelected && $0.isPermanentTrashEmpty })?.itemCount ?? cleanup.selectedCount
                let trashWarning = cleanup.hasPermanentTrashSelected
                    ? L10n.t("\n\n废纸篓内的文件将永久删除且无法还原。本次不处理其他清理项。", "\n\nTrash will be permanently emptied. No other items will be moved.")
                    : L10n.t("\n\n所有已选缓存与旧文件仅会安全移至废纸篓，随时可还原。", "\n\nSelected caches and old installers will be moved safely to Trash.")
                Text(L10n.t(
                    "已勾选 \(count) 项，预计处理 \(ByteFormat.storageDecimal(cleanup.selectedBytes))。\(trashWarning)",
                    "Selected \(count) items totaling \(ByteFormat.storageDecimal(cleanup.selectedBytes)).\(trashWarning)"
                ))
            }
        }
        .alert(
            L10n.t("移至废纸篓？", "Move to Trash?"),
            isPresented: Binding(
                get: { pendingTrashTarget != nil },
                set: { if !$0 { pendingTrashTarget = nil } }
            )
        ) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {
                pendingTrashTarget = nil
            }
            Button(L10n.t("移至废纸篓", "Move to Trash"), role: .destructive) {
                if let target = pendingTrashTarget {
                    pendingTrashTarget = nil
                    monitor.trashStorageItem(at: target.path)
                }
            }
        } message: {
            if let target = pendingTrashTarget {
                Text(L10n.t(
                    "将把「\(target.name)」（\(ByteFormat.storageDecimal(target.sizeBytes))）移至废纸篓，可随时在废纸篓中还原。\n\n路径：\(target.path)",
                    "\"\(target.name)\" (\(ByteFormat.storageDecimal(target.sizeBytes))) will be moved to the Trash.\n\nPath: \(target.path)"
                ))
            }
        }
    }

    // MARK: - Unified Single-Row Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 10) {
            TarsierSegmentedControl(
                options: StorageTab.allCases,
                selection: $activeTab,
                title: \.localizedTitle,
                size: .compact
            )

            Spacer(minLength: 8)

            // 权限受限精简胶囊：点击直达系统设置并弹出底部拖拽授权引导浮层（重启生效与 TCC 重置统一收口在浮层内）
            if permissions.fullDiskAccessStatus == .notGranted {
                let waitingRelaunch = permissions.pendingRelaunchKinds.contains(.fullDiskAccess)
                Button {
                    permissions.openSystemSettings(for: .fullDiskAccess, showDragGuide: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: waitingRelaunch ? "arrow.clockwise.circle.fill" : "exclamationmark.shield.fill")
                            .font(.system(size: 10.5))
                        Text(waitingRelaunch ? L10n.t("重启生效 / 全盘权限", "Relaunch / Disk Access") : L10n.t("授予全盘权限", "Grant Disk Access"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(TarsierPalette.warning)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(TarsierPalette.warningPillFill, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击打开系统设置并弹出拖拽引导浮层，可将 Tarsier 直接拖入列表授权或一键重启生效", "Click to open Full Disk Access settings with the drag-to-grant guide overlay"))
            }

            if activeTab == .spaceCleanup {
                TarsierActionButton(
                    storageState.isScanningCleanup ? L10n.t("扫描中...", "Scanning...") : L10n.t("重新扫描", "Rescan"),
                    systemImage: "arrow.clockwise",
                    variant: .secondary,
                    size: .compact
                ) {
                    monitor.scanStorageCleanup()
                }
                .disabled(storageState.isScanningCleanup || storageState.isExecutingCleanup)
            } else if storageState.isScanningAsAdmin {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.t("管理员补扫中...", "Admin scanning..."))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(TarsierPalette.subtleSurface, in: Capsule())
            } else if storageState.isScanning || storageState.isRescanningSubtree {
                TarsierActionButton(
                    L10n.t("取消扫描", "Cancel"),
                    systemImage: "stop.fill",
                    variant: .destructive,
                    size: .compact
                ) {
                    monitor.cancelStorageScan()
                }
            } else {
                targetPickerMenu

                if storageState.result != nil {
                    TarsierIconButton(systemImage: "arrow.clockwise", size: 28) {
                        monitor.rescanCurrentStorageDirectory()
                    }
                    .help(L10n.t("局部刷新当前目录", "Refresh current folder"))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    /// 将原来的整行快捷目录条收拢进一个清爽的原生下拉菜单
    private var targetPickerMenu: some View {
        let home = NSHomeDirectory()
        let shouldScanImmediately = storageState.result != nil
        return Menu {
            Section(L10n.t("已挂载卷", "Volumes")) {
                ForEach(activeVolumes) { vol in
                    Button {
                        if shouldScanImmediately {
                            monitor.startStorageScan(path: vol.mountPath, displayName: vol.name)
                        } else {
                            monitor.selectStorageScanTarget(path: vol.mountPath)
                        }
                    } label: {
                        Label(
                            "\(vol.name) (\(ByteFormat.storageDecimal(vol.usedBytes)))",
                            systemImage: selectedTargetPath == vol.mountPath ? "checkmark" : (vol.isRootVolume ? "internaldrive" : "externaldrive")
                        )
                    }
                }
            }

            Section(L10n.t("常用目录", "Quick Folders")) {
                let quickFolders: [(path: String, title: String, icon: String)] = [
                    (home, L10n.t("个人主目录 (~)", "Home (~)"), "house"),
                    ((home as NSString).appendingPathComponent("Library"), "~/Library", "books.vertical"),
                    ("/Applications", L10n.t("应用程序 (/Applications)", "Applications"), "app.badge"),
                    ((home as NSString).appendingPathComponent("Downloads"), L10n.t("下载 (~/Downloads)", "Downloads"), "arrow.down.circle")
                ]
                ForEach(quickFolders, id: \.path) { folder in
                    Button {
                        if shouldScanImmediately {
                            monitor.startStorageScan(path: folder.path, displayName: folder.title)
                        } else {
                            monitor.selectStorageScanTarget(path: folder.path)
                        }
                    } label: {
                        Label(
                            folder.title,
                            systemImage: selectedTargetPath == folder.path ? "checkmark" : folder.icon
                        )
                    }
                }
            }

            Divider()

            Button {
                chooseFolderToScan()
            } label: {
                Label(L10n.t("选择任意文件夹...", "Choose Folder..."), systemImage: "folder.badge.plus")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TarsierPalette.disk)
                Text(currentTargetMenuTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(TarsierPalette.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func lockedErrorBanner(path: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 12))
                .foregroundStyle(TarsierPalette.danger)
            Text(L10n.t("无法移除：目标正被进程占用（\((path as NSString).lastPathComponent)）", "Target is currently locked by another process"))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer()
            TarsierActionButton(
                L10n.t("排查占用", "Inspect Locks"),
                systemImage: "lock.doc",
                variant: .destructive,
                size: .compact
            ) {
                monitor.openFileLocksForPath(path)
            }
            TarsierIconButton(systemImage: "xmark", size: 22) {
                storageState.lastLockedErrorPath = nil
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Scanning Progress Card

    private var scanningProgressCard: some View {
        let p = storageState.progress
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("正在扫描目录空间...", "Scanning disk usage..."))
                        .font(.system(size: 14, weight: .bold))
                    Text(p?.currentPath ?? storageState.scanTargetPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let p {
                    Text(ByteFormat.storageDecimal(p.scannedBytes))
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.disk)
                }
            }

            if let p {
                HStack(spacing: 16) {
                    Text(L10n.t("\(formatCount(p.scannedFiles)) 个文件", "\(formatCount(p.scannedFiles)) files"))
                    Text(L10n.t("\(formatCount(p.scannedDirectories)) 个目录", "\(formatCount(p.scannedDirectories)) folders"))
                    if p.skippedProtectedDirs > 0 {
                        let hasFDA = permissions.fullDiskAccessStatus == .granted
                        Text(
                            hasFDA
                                ? L10n.t("跳过 \(p.skippedProtectedDirs) 个系统受限目录", "\(p.skippedProtectedDirs) system-restricted skipped")
                                : L10n.t("跳过 \(p.skippedProtectedDirs) 个受保护目录", "\(p.skippedProtectedDirs) protected skipped")
                        )
                        .foregroundStyle(hasFDA ? Color.secondary : TarsierPalette.warning)
                    }
                    Spacer()
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .tarsierGlassCard(cornerRadius: 12)
    }

    // MARK: - Centered Circular Scan Landing Stage

    private var emptyLandingWorkspace: some View {
        let home = NSHomeDirectory()
        let isLight = colorScheme == .light

        return ZStack {
            // 极轻空间透镜环境柔光，与扫描后的气泡星图风格统一
            RadialGradient(
                gradient: Gradient(colors: [
                    TarsierPalette.disk.opacity(isLight ? 0.055 : 0.09),
                    Color.clear
                ]),
                center: .center,
                startRadius: 24,
                endRadius: 280
            )
            .allowsHitTesting(false)

            VStack(spacing: 24) {
                // 1. 已预选目标摘要（默认系统盘，免去首次挑选）
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: selectedVolume.map { $0.isRootVolume ? "internaldrive.fill" : "externaldrive.fill" } ?? "folder.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(TarsierPalette.disk)
                        Text(selectedTargetDisplayName)
                            .font(.system(size: 17, weight: .bold))
                            .lineLimit(1)
                        if let vol = selectedVolume {
                            Text(vol.fileSystemType)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(TarsierPalette.subtleSurface, in: Capsule())
                        }
                    }

                    if let vol = selectedVolume {
                        let isHigh = vol.usedPercentage >= 85
                        VStack(spacing: 7) {
                            HStack(spacing: 6) {
                                Text(L10n.t(
                                    "已用 \(ByteFormat.storageDecimal(vol.usedBytes)) / \(ByteFormat.storageDecimal(vol.totalBytes))",
                                    "Used \(ByteFormat.storageDecimal(vol.usedBytes)) / \(ByteFormat.storageDecimal(vol.totalBytes))"
                                ))
                                .foregroundStyle(isHigh ? TarsierPalette.warning : .secondary)
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(L10n.t("可用 \(ByteFormat.storageDecimal(vol.displayAvailableBytes))", "Available \(ByteFormat.storageDecimal(vol.displayAvailableBytes))"))
                                    .foregroundStyle(.secondary)
                                if vol.purgeableBytes > 10_000_000 {
                                    Text("·")
                                        .foregroundStyle(.tertiary)
                                    Text(L10n.t("含可清除 \(ByteFormat.storageDecimal(vol.purgeableBytes))", "Incl. \(ByteFormat.storageDecimal(vol.purgeableBytes)) purgeable"))
                                        .foregroundStyle(TarsierPalette.thermal)
                                }
                                if vol.canEject {
                                    Button(L10n.t("推出", "Eject")) {
                                        let outcome = monitor.ejectDiskVolume(vol)
                                        if case .busyOrLocked = outcome {
                                            storageState.lastLockedErrorPath = vol.mountPath
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(TarsierPalette.accent)
                                    .padding(.leading, 4)
                                }
                            }
                            .font(.system(size: 11.5).monospacedDigit())

                            volumeSegmentedBar(vol)
                                .frame(width: 280, height: 6)
                                .help(L10n.t(
                                    "已用 \(ByteFormat.storageDecimal(vol.usedBytes)) · 可用 \(ByteFormat.storageDecimal(vol.displayAvailableBytes))（立即可用 \(ByteFormat.storageDecimal(vol.availableBytes)) · APFS 可清除 \(ByteFormat.storageDecimal(vol.purgeableBytes))）",
                                    "Used \(ByteFormat.storageDecimal(vol.usedBytes)) · Available \(ByteFormat.storageDecimal(vol.displayAvailableBytes)) (Free \(ByteFormat.storageDecimal(vol.availableBytes)) · Purgeable \(ByteFormat.storageDecimal(vol.purgeableBytes)))"
                                ))
                        }
                    } else {
                        Text(selectedTargetPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(TarsierPalette.subtleSurface, in: Capsule())
                    }
                }

                // 2. 中央精致液态玻璃圆形「开始扫描」主按钮
                circularStartScanButton

                // 3. 轻量目标切换胶囊条（默认已选中系统盘，点击切换目标，拖入文件夹可直接开扫）
                VStack(spacing: 10) {
                    let targetPillsRow = HStack(spacing: 7) {
                        ForEach(activeVolumes) { vol in
                            landingTargetPill(
                                title: vol.name,
                                systemImage: vol.isRootVolume ? "internaldrive" : "externaldrive",
                                isSelected: selectedTargetPath == vol.mountPath
                            ) {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    monitor.selectStorageScanTarget(path: vol.mountPath)
                                }
                            }
                        }

                        landingTargetPill(
                            title: L10n.t("个人主目录", "Home"),
                            systemImage: "house",
                            isSelected: selectedTargetPath == home
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                monitor.selectStorageScanTarget(path: home)
                            }
                        }

                        let libPath = (home as NSString).appendingPathComponent("Library")
                        landingTargetPill(
                            title: "~/Library",
                            systemImage: "books.vertical",
                            isSelected: selectedTargetPath == libPath
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                monitor.selectStorageScanTarget(path: libPath)
                            }
                        }

                        landingTargetPill(
                            title: L10n.t("应用程序", "Apps"),
                            systemImage: "app.badge",
                            isSelected: selectedTargetPath == "/Applications"
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                monitor.selectStorageScanTarget(path: "/Applications")
                            }
                        }

                        landingTargetPill(
                            title: L10n.t("其他目录...", "Browse..."),
                            systemImage: "folder.badge.plus",
                            isSelected: false
                        ) {
                            chooseFolderToScan()
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        targetPillsRow
                        ScrollView(.horizontal, showsIndicators: false) {
                            targetPillsRow
                                .padding(.horizontal, 8)
                        }
                    }

                    Text(L10n.t(
                        "点击圆钮扫描当前目标，或直接将任意文件夹拖入窗口 · 按 APFS 实际占块统计",
                        "Click to scan the selected target, or drop any folder here · Counts real APFS allocated blocks"
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                scanHaloExpanded = true
            }
        }
    }

    private var circularStartScanButton: some View {
        let isLight = colorScheme == .light
        let primaryOrbTop = Color(red: 0.25, green: 0.60, blue: 0.99)
        let primaryOrbBottom = Color(red: 0.16, green: 0.42, blue: 0.92)

        return Button {
            monitor.startStorageScan(path: selectedTargetPath, displayName: selectedTargetDisplayName)
        } label: {
            ZStack {
                // 外层呼吸柔光环
                Circle()
                    .fill(TarsierPalette.disk.opacity(isLight ? 0.07 : 0.12))
                    .frame(width: 158, height: 158)
                    .scaleEffect(isHoveringScanButton ? 1.08 : (scanHaloExpanded ? 1.04 : 0.97))

                // 中层精致玻璃光圈
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                TarsierPalette.disk.opacity(isHoveringScanButton ? 0.45 : 0.26),
                                TarsierPalette.disk.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
                    .frame(width: 140, height: 140)
                    .scaleEffect(isHoveringScanButton ? 1.04 : 1.0)

                // 核心液态球形按钮
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [primaryOrbTop, primaryOrbBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 122, height: 122)
                    .overlay(
                        // 柔和球面左上高光
                        Circle()
                            .fill(
                                RadialGradient(
                                    gradient: Gradient(stops: [
                                        .init(color: Color.white.opacity(0.42), location: 0.0),
                                        .init(color: Color.white.opacity(0.10), location: 0.45),
                                        .init(color: Color.clear, location: 0.85)
                                    ]),
                                    center: UnitPoint(x: 0.30, y: 0.22),
                                    startRadius: 0,
                                    endRadius: 80
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.65), Color.white.opacity(0.14)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(
                        color: primaryOrbBottom.opacity(isHoveringScanButton ? (isLight ? 0.42 : 0.56) : (isLight ? 0.28 : 0.38)),
                        radius: isHoveringScanButton ? 22 : 14,
                        x: 0,
                        y: isHoveringScanButton ? 9 : 6
                    )

                VStack(spacing: 5) {
                    Image(systemName: "circle.hexagongrid.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.96))
                    Text(L10n.t("开始扫描", "Scan"))
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(.white)
                    Text(L10n.t("分析空间", "Analyze"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                }
            }
            .frame(width: 164, height: 164)
            .contentShape(Circle())
            .scaleEffect(isHoveringScanButton ? 1.04 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.76), value: isHoveringScanButton)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHoveringScanButton = hovering
        }
        .help(L10n.t("开始扫描「\(selectedTargetDisplayName)」", "Start scanning \"\(selectedTargetDisplayName)\""))
    }

    private func landingTargetPill(
        title: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? TarsierPalette.disk : .secondary)
            .padding(.horizontal, 10.5)
            .padding(.vertical, 5.5)
            .background(
                (isSelected ? TarsierPalette.disk.opacity(colorScheme == .dark ? 0.18 : 0.11) : TarsierPalette.cardBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? TarsierPalette.disk.opacity(0.48) : TarsierPalette.hairline,
                    lineWidth: isSelected ? 1.0 : 0.75
                )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 1. Unified Split Drill-Down Workspace (Left List + Right Interactive Space Lens / Sunburst / Treemap)

    private func navigateDrillDown(to path: String) {
        drillDownHover.reset()
        hoveredRowPath = nil
        storageState.currentPath = path
    }

    private func drillDownWorkspace(result: DiskScanResult) -> some View {
        let snapshot = drillDownCache.snapshot(
            result: result,
            requestedPath: activeCurrentPath,
            treeRevision: storageState.treeRevision,
            volumeMountPaths: volumeMountPaths
        )
        let rows = drillDownCache.rows(
            snapshot: snapshot,
            searchText: searchText,
            sortField: sortField,
            showHiddenFiles: showHiddenFiles,
            language: settings.resolvedLanguage
        )
        let breadcrumbs = snapshot.breadcrumbs
        let canGoUp = breadcrumbs.count > 1

        return VStack(spacing: 0) {
            // 通栏次顶栏：← 返回 + 面包屑 + 权限提示 + 项数 + 总占用 + 访达定位
            HStack(spacing: 8) {
                TarsierIconButton(systemImage: "chevron.left", size: 24) {
                    if breadcrumbs.count >= 2 {
                        navigateDrillDown(to: breadcrumbs[breadcrumbs.count - 2].path)
                    }
                }
                .disabled(!canGoUp)
                .help(L10n.t("返回上一级", "Parent folder"))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.element.path) { idx, crumb in
                            let isLast = idx == breadcrumbs.count - 1
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                navigateDrillDown(to: crumb.path)
                            } label: {
                                Text(crumb.name)
                                    .font(.system(size: 12.5, weight: isLast ? .bold : .medium))
                                    .foregroundStyle(isLast ? .primary : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(isLast ? TarsierPalette.subtleSurface : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer(minLength: 8)

                if storageState.isRescanningSubtree || storageState.isScanningAsAdmin {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        if storageState.isScanningAsAdmin {
                            Text(L10n.t("管理员补扫中...", "Admin scanning..."))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if result.skippedProtectedDirs > 0 && !storageState.isScanningAsAdmin {
                    let hasFDA = permissions.fullDiskAccessStatus == .granted
                    Button {
                        showSkippedDirsPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: hasFDA ? "lock.shield" : "exclamationmark.shield.fill")
                                .font(.system(size: 10))
                            Text(
                                hasFDA
                                    ? L10n.t("跳过 \(result.skippedProtectedDirs) 个系统受限目录", "\(result.skippedProtectedDirs) system-restricted")
                                    : L10n.t("跳过 \(result.skippedProtectedDirs) 个受保护目录", "\(result.skippedProtectedDirs) protected")
                            )
                            .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(hasFDA ? Color.secondary : TarsierPalette.warning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(
                                hasFDA
                                    ? Color.primary.opacity(0.05)
                                    : TarsierPalette.warning.opacity(0.10)
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(
                        hasFDA
                            ? L10n.t("完全磁盘访问权限已生效；这些目录受 macOS root 权限或 SIP/DataVault 保护，点击查看详情", "Full Disk Access is active; these folders are restricted by root permissions or SIP/DataVault. Click for details.")
                            : L10n.t("部分目录因未授予完全磁盘访问权限被跳过，点击查看详情或前往授权", "Some directories were skipped without Full Disk Access. Click for details or to grant access.")
                    )
                    .popover(isPresented: $showSkippedDirsPopover, arrowEdge: .bottom) {
                        skippedDirectoriesPopover(result: result, hasFullDiskAccess: hasFDA)
                    }
                }

                if let cur = snapshot.currentSummary {
                    Text(L10n.t("\(formatCount(cur.totalItemCount)) 项", "\(formatCount(cur.totalItemCount)) items"))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(ByteFormat.storageDecimal(snapshot.currentBytes))
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)

                TarsierIconButton(systemImage: "folder", size: 24) {
                    StorageActionService.revealInFinder(path: snapshot.resolvedPath)
                }
                .help(L10n.t("在访达中显示", "Reveal in Finder"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // 主体自适应分栏：宽窗为「左 42% 目录列表 + 右 58% 空间可视化画布」，窄窗自动切换为「上图下表」
            GeometryReader { geo in
                let isWide = geo.size.width >= 720
                let leftWidth = min(max(geo.size.width * 0.42, 310), 430)

                if isWide {
                    HStack(spacing: 0) {
                        drillDownListPane(
                            rows: rows,
                            snapshot: snapshot,
                            embedOwnScroll: true
                        )
                        .frame(width: leftWidth)

                        Rectangle().fill(TarsierPalette.hairline).frame(width: 1)

                        drillDownVisualPane(snapshot: snapshot, canGoUp: canGoUp)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            drillDownVisualPane(snapshot: snapshot, canGoUp: canGoUp)
                                .frame(height: 340)

                            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

                            drillDownListPane(
                                rows: rows,
                                snapshot: snapshot,
                                embedOwnScroll: false
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func drillDownVisualPane(
        snapshot: DrillDownDirectorySnapshot,
        canGoUp: Bool
    ) -> some View {
        DiskSpaceVisualizationPanel(
            dataSignature: snapshot.dataSignature,
            currentFolderName: snapshot.resolvedName,
            currentFolderPath: snapshot.resolvedPath,
            currentBytes: snapshot.currentBytes,
            canGoUp: canGoUp,
            children: snapshot.rawChildren,
            childrenByPath: snapshot.childrenByPath,
            rankIndexByPath: snapshot.rankIndexByPath,
            hierarchy: snapshot.hierarchy,
            hierarchyByPath: snapshot.hierarchyByPath,
            chartMode: chartModeBinding,
            hoverModel: drillDownHover,
            onNavigate: { path in
                navigateDrillDown(to: path)
            },
            onGoUp: {
                if snapshot.breadcrumbs.count >= 2 {
                    navigateDrillDown(to: snapshot.breadcrumbs[snapshot.breadcrumbs.count - 2].path)
                }
            },
            onRevealInFinder: { path in
                StorageActionService.revealInFinder(path: path)
            },
            onRequestTrash: { name, path, sizeBytes in
                pendingTrashTarget = (name, path, sizeBytes)
            },
            canTrashPath: { path in
                StorageActionService.evaluateTrashSafety(path: path, volumeMountPaths: snapshot.volumeMountPaths).isAllowed
            }
        )
    }

    private func drillDownListPane(
        rows: [DrillDownRowModel],
        snapshot: DrillDownDirectorySnapshot,
        embedOwnScroll: Bool
    ) -> some View {
        VStack(spacing: 0) {
            // 紧凑左栏工具条：自适应搜索框 + 隐藏项切换 + 排序菜单
            HStack(spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("过滤当前目录...", "Filter items..."), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                )
                .frame(maxWidth: .infinity)

                Button {
                    showHiddenFiles.toggle()
                } label: {
                    Image(systemName: showHiddenFiles ? "eye" : "eye.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(showHiddenFiles ? .primary : .tertiary)
                        .frame(width: 26, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(showHiddenFiles ? TarsierPalette.controlSurface : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help(showHiddenFiles ? L10n.t("正在显示隐藏项（点击隐藏）", "Showing hidden items") : L10n.t("已隐藏隐藏项（点击显示）", "Hidden items concealed"))

                Menu {
                    ForEach(SortField.allCases, id: \.self) { field in
                        Button {
                            sortField = field
                        } label: {
                            if sortField == field {
                                Label(field.localizedTitle, systemImage: "checkmark")
                            } else {
                                Text(field.localizedTitle)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(sortField.localizedTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.t("排序方式", "Sort order"))
            }
            .padding(.horizontal, 12)
            .frame(height: DiskDrillDownLayout.paneToolbarHeight)

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // 精简表头
            HStack(spacing: 8) {
                Text(L10n.t("名称", "Name"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("占比", "Share"))
                    .frame(width: 44, alignment: .trailing)
                Text(L10n.t("大小", "Size"))
                    .frame(width: 72, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background(TarsierPalette.subtleSurface.opacity(0.5))

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            if rows.isEmpty {
                VStack(spacing: 6) {
                    Text(
                        snapshot.rawChildren.isEmpty
                            ? L10n.t("此目录为空或无读取权限", "This folder is empty or unreadable")
                            : L10n.t("没有匹配筛选条件的项目", "No items match your filter")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(.vertical, 32)
            } else if embedOwnScroll {
                ScrollView {
                    drillDownRowsStack(rows: rows, volumeMountPaths: snapshot.volumeMountPaths)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                drillDownRowsStack(rows: rows, volumeMountPaths: snapshot.volumeMountPaths)
            }

            if let cur = snapshot.currentSummary, cur.omittedSmallFileCount > 0 {
                Rectangle().fill(TarsierPalette.hairline).frame(height: 1)
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t(
                        "折叠 \(formatCount(cur.omittedSmallFileCount)) 个极小文件（\(ByteFormat.storageDecimal(cur.omittedSmallFileBytes))）",
                        "\(formatCount(cur.omittedSmallFileCount)) tiny files (\(ByteFormat.storageDecimal(cur.omittedSmallFileBytes))) collapsed"
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button(L10n.t("访达", "Finder")) {
                        StorageActionService.revealInFinder(path: snapshot.resolvedPath)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TarsierPalette.accent)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .background(TarsierPalette.subtleSurface.opacity(0.45))
            }
        }
    }

    private func drillDownRowsStack(
        rows: [DrillDownRowModel],
        volumeMountPaths: [String]
    ) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { row in
                DrillDownRowView(
                    row: row,
                    volumeMountPaths: volumeMountPaths,
                    isFullDiskAccessGranted: permissions.fullDiskAccessStatus == .granted,
                    hoverModel: drillDownHover,
                    onNavigate: { path in
                        navigateDrillDown(to: path)
                    },
                    onUninstallApp: { path in
                        monitor.openAppUninstaller(forBundlePath: path)
                    },
                    onRevealInFinder: { path in
                        StorageActionService.revealInFinder(path: path)
                    },
                    onCopyPath: { path in
                        StorageActionService.copyPath(path)
                        monitor.showToast(L10n.t("已复制路径", "Path copied"))
                    },
                    onInspectLocks: { path in
                        monitor.openFileLocksForPath(path)
                    },
                    onRequestTrash: { name, path, sizeBytes in
                        pendingTrashTarget = (name, path, sizeBytes)
                    }
                )
            }
        }
    }

    // MARK: - Skipped Directories Detail Popover

    private func skippedDirectoriesPopover(result: DiskScanResult, hasFullDiskAccess: Bool) -> some View {
        let samples = result.skippedProtectedSamples
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: hasFullDiskAccess ? "lock.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(hasFullDiskAccess ? Color.secondary : TarsierPalette.warning)

                Text(
                    hasFullDiskAccess
                        ? L10n.t("已跳过 \(result.skippedProtectedDirs) 个系统受限目录", "\(result.skippedProtectedDirs) System-Restricted Folders Skipped")
                        : L10n.t("已跳过 \(result.skippedProtectedDirs) 个受保护目录", "\(result.skippedProtectedDirs) Protected Folders Skipped")
                )
                .font(.system(size: 12.5, weight: .semibold))

                Spacer(minLength: 4)

                Text(
                    hasFullDiskAccess
                        ? L10n.t("全盘权限已生效", "FDA Active")
                        : L10n.t("未授全盘权限", "No FDA")
                )
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hasFullDiskAccess ? TarsierPalette.success : TarsierPalette.warning)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (hasFullDiskAccess ? TarsierPalette.success : TarsierPalette.warning).opacity(0.12),
                    in: Capsule()
                )
            }

            Text(
                hasFullDiskAccess
                    ? (
                        result.didRunPrivilegedSupplementScan && result.skippedPermissionDeniedDirs == 0
                            ? L10n.t(
                                "已完成管理员（root）补扫。剩余跳过项受 macOS SIP / DataVault 内核级保护，即使 root 权限也无法读取，通常仅包含系统元数据。",
                                "Administrator (root) scan has completed. The remaining folders are locked by macOS SIP / DataVault at the kernel level and cannot be read even as root."
                            )
                            : L10n.t(
                                "完全磁盘访问权限已正常生效，个人隐私目录已纳入扫描。其余跳过项为 macOS root 专属权限目录（POSIX / EACCES）或受 SIP / DataVault 保护的系统目录（EPERM）。可通过下方「以管理员补扫」只读扫描 root 目录。",
                                "Full Disk Access is active and personal protected folders were scanned. The remaining folders are owned by root (POSIX / EACCES) or locked by SIP / DataVault (EPERM). Use Scan as Admin below to read root-owned folders."
                            )
                    )
                    : L10n.t(
                        "当前尚未获得完全磁盘访问权限，部分隐私目录与系统目录被拦截。授予权限并重启 Tarsier 后可扫描 Mail、Safari、文稿等个人目录。",
                        "Full Disk Access is not yet granted. Grant access and relaunch Tarsier to scan protected user folders such as Mail, Safari, and Documents."
                    )
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)

            if result.skippedPermissionDeniedDirs > 0 || result.skippedOperationNotPermittedDirs > 0 {
                HStack(spacing: 10) {
                    if result.skippedPermissionDeniedDirs > 0 {
                        Label(
                            L10n.t("root / POSIX 权限：\(result.skippedPermissionDeniedDirs)", "root / POSIX: \(result.skippedPermissionDeniedDirs)"),
                            systemImage: "key.fill"
                        )
                    }
                    if result.skippedOperationNotPermittedDirs > 0 {
                        Label(
                            hasFullDiskAccess
                                ? L10n.t("SIP / 系统保护：\(result.skippedOperationNotPermittedDirs)", "SIP / System: \(result.skippedOperationNotPermittedDirs)")
                                : L10n.t("TCC / 系统保护：\(result.skippedOperationNotPermittedDirs)", "TCC / System: \(result.skippedOperationNotPermittedDirs)"),
                            systemImage: "shield.lefthalf.filled"
                        )
                    }
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            if !samples.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(samples) { entry in
                                HStack(spacing: 6) {
                                    Text(entry.path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(
                                        entry.reason == .permissionDenied
                                            ? "POSIX"
                                            : (hasFullDiskAccess ? "SIP" : "TCC/SIP")
                                    )
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.06), in: Capsule())

                                    Button {
                                        StorageActionService.copyPath(entry.path)
                                        monitor.showToast(L10n.t("已复制路径", "Path copied"))
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.t("复制路径", "Copy path"))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(TarsierPalette.subtleSurface.opacity(0.45), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                        }
                        .padding(4)
                    }
                    .frame(maxHeight: 170)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(TarsierPalette.hairline, lineWidth: 1)
                    )

                    if result.skippedProtectedDirs > samples.count {
                        Text(L10n.t("仅展示前 \(samples.count) 个目录（共 \(result.skippedProtectedDirs) 个）", "Showing first \(samples.count) of \(result.skippedProtectedDirs) folders"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            HStack(spacing: 8) {
                if !samples.isEmpty {
                    TarsierActionButton(
                        L10n.t("复制路径列表", "Copy Paths"),
                        systemImage: "doc.on.doc",
                        variant: .secondary,
                        size: .compact
                    ) {
                        let text = samples.map(\.path).joined(separator: "\n")
                        StorageActionService.copyPath(text)
                        monitor.showToast(L10n.t("已复制 \(samples.count) 条受限路径", "Copied \(samples.count) paths"))
                    }
                }

                Spacer(minLength: 4)

                let canScanAsAdmin = result.skippedPermissionDeniedDirs > 0
                    || (hasFullDiskAccess && !result.didRunPrivilegedSupplementScan)

                if canScanAsAdmin {
                    TarsierActionButton(
                        storageState.isScanningAsAdmin
                            ? L10n.t("补扫中...", "Scanning...")
                            : (
                                result.skippedPermissionDeniedDirs > 0
                                    ? L10n.t("以管理员补扫 (\(result.skippedPermissionDeniedDirs))", "Scan as Admin (\(result.skippedPermissionDeniedDirs))")
                                    : L10n.t("以管理员补扫", "Scan as Admin")
                            ),
                        systemImage: "key.fill",
                        variant: hasFullDiskAccess ? .primary() : .secondary,
                        size: .compact
                    ) {
                        showSkippedDirsPopover = false
                        monitor.scanRestrictedDirectoriesAsAdmin()
                    }
                    .disabled(storageState.isScanning || storageState.isRescanningSubtree || storageState.isScanningAsAdmin)
                }

                if !hasFullDiskAccess {
                    TarsierActionButton(
                        L10n.t("前往授予全盘权限", "Grant Full Disk Access"),
                        systemImage: "lock.open.fill",
                        variant: .primary(),
                        size: .compact
                    ) {
                        showSkippedDirsPopover = false
                        permissions.openSystemSettings(for: .fullDiskAccess, showDragGuide: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    // MARK: - 2. Clean Table-Style Large Files Workspace

    private func largeFilesWorkspace(result: DiskScanResult) -> some View {
        let request = LargeFileQuery(revision: storageState.treeRevision, scope: largeFileScopeCurrentDir ? activeCurrentPath : nil)
        let rawFiles = largeFileQuery == request ? largeFiles : []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = rawFiles.filter { item in
            if query.isEmpty { return true }
            return item.name.lowercased().contains(query) || item.parentPath.lowercased().contains(query)
        }
        let sorted: [DiskLargeFileItem] = {
            switch largeFileSort {
            case .size:
                return filtered.sorted { $0.allocatedBytes > $1.allocatedBytes }
            case .oldest:
                return filtered.sorted { a, b in
                    if a.modifiedAt != b.modifiedAt { return a.modifiedAt < b.modifiedAt }
                    return a.allocatedBytes > b.allocatedBytes
                }
            }
        }()

        let totalLargeBytes = sorted.reduce(UInt64(0)) { $0 &+ $1.allocatedBytes }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TarsierSearchField(
                    placeholder: L10n.t("搜索大文件名或路径...", "Filter large files..."),
                    text: $searchText
                )

                TarsierSegmentedControl(
                    options: LargeFileSort.allCases,
                    selection: $largeFileSort,
                    title: \.localizedTitle,
                    size: .compact
                )

                if activeCurrentPath != result.rootPath {
                    Toggle(isOn: $largeFileScopeCurrentDir) {
                        Text(L10n.t("仅当前子目录", "Current Folder"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }

                Spacer()

                Text(L10n.t(
                    "\(sorted.count) 个文件 · 共 \(ByteFormat.storageDecimal(totalLargeBytes))",
                    "\(sorted.count) files · \(ByteFormat.storageDecimal(totalLargeBytes))"
                ))
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(TarsierPalette.disk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            HStack(spacing: 10) {
                Text("#")
                    .frame(width: 26, alignment: .trailing)
                Text(L10n.t("文件与位置", "File & Location"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("修改日期", "Modified"))
                    .frame(width: 82, alignment: .trailing)
                Text(L10n.t("实际占用", "Size"))
                    .frame(width: 82, alignment: .trailing)
                Spacer().frame(width: 74)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(TarsierPalette.subtleSurface.opacity(0.5))

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            if largeFileQuery != request {
                ProgressView().controlSize(.small).padding(.vertical, 32)
            } else if sorted.isEmpty {
                Text(L10n.t("未发现大于 1 MB 的单文件", "No single files larger than 1 MB found"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 32)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { idx, file in
                        if idx > 0 {
                            Rectangle()
                                .fill(TarsierPalette.hairline.opacity(0.55))
                                .frame(height: 1)
                                .padding(.leading, 50)
                        }
                        largeFileTableRow(rank: idx + 1, file: file)
                    }
                }
            }
        }
        .tarsierGlassCard(cornerRadius: 12)
        .task(id: request) {
            guard largeFileQuery != request else { return }
            let index = result.index
            let items = await Task.detached(priority: .userInitiated) {
                index.largestFiles(underPath: request.scope)
            }.value
            guard !Task.isCancelled else { return }
            largeFiles = items
            largeFileQuery = request
        }
    }

    private func largeFileTableRow(rank: Int, file: DiskLargeFileItem) -> some View {
        let isHovered = hoveredRowPath == file.path
        let sizeColor: Color = file.allocatedBytes >= 1_073_741_824 ? TarsierPalette.disk : Color.primary

        return HStack(spacing: 10) {
            Text(verbatim: "\(rank)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 26, alignment: .trailing)

            StorageItemIconView(
                name: file.name,
                path: file.path,
                isDirectory: false,
                isPackage: false,
                size: 18
            )

            VStack(alignment: .leading, spacing: 1.5) {
                Text(file.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Button {
                    storageState.currentPath = file.parentPath
                    activeTab = .drillDown
                } label: {
                    Text(file.parentPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击跳转到所在目录", "Jump to containing folder"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(file.modifiedAt > 0 ? Self.shortDateFormatter.string(from: Date(timeIntervalSince1970: file.modifiedAt)) : "--")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .trailing)

            Text(ByteFormat.storageDecimal(file.allocatedBytes))
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(sizeColor)
                .frame(width: 82, alignment: .trailing)

            HStack(spacing: 4) {
                if isHovered {
                    let trashVerdict = StorageActionService.evaluateTrashSafety(path: file.path, volumeMountPaths: volumeMountPaths)
                    TarsierIconButton(systemImage: "folder", size: 22) {
                        StorageActionService.revealInFinder(path: file.path)
                    }
                    .help(L10n.t("在访达中显示", "Reveal in Finder"))

                    TarsierIconButton(systemImage: "lock.doc", size: 22) {
                        monitor.openFileLocksForPath(file.path)
                    }
                    .help(L10n.t("检查文件占用", "Inspect locks"))

                    TarsierIconButton(systemImage: "trash", destructive: true, size: 22) {
                        pendingTrashTarget = (file.name, file.path, file.allocatedBytes)
                    }
                    .disabled(!trashVerdict.isAllowed)
                    .help(trashVerdict.localizedReason ?? L10n.t("移至废纸篓", "Move to Trash"))
                }
            }
            .frame(width: 74, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isHovered ? TarsierPalette.hoverSurface.opacity(0.75) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredRowPath = hovering ? file.path : (hoveredRowPath == file.path ? nil : hoveredRowPath)
        }
    }

    // MARK: - 3. Clean Grouped Space Cleanup Workspace

    @ViewBuilder
    private var spaceCleanupWorkspace: some View {
        if storageState.isScanningCleanup {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("正在扫描可清理缓存、开发产物与旧安装包...", "Scanning developer caches, browser caches, logs, and old installers..."))
                        .font(.system(size: 13, weight: .semibold))
                    Text(L10n.t("按实际磁盘占块统计，透明列出每项路径与影响", "Measuring real allocated blocks with transparent impact notes"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(18)
            .tarsierGlassCard(cornerRadius: 12)
        } else if let cleanup = storageState.cleanupResult {
            VStack(alignment: .leading, spacing: 14) {
                cleanupSummaryHeaderCard(cleanup)

                if let report = storageState.lastCleanupReport {
                    cleanupLastReportBanner(report)
                }

                if cleanup.targets.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(TarsierPalette.success)
                        Text(L10n.t("当前系统很干净，未发现显著可清理缓存或旧安装包", "Your Mac is clean — no notable caches or old installers found"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .tarsierGlassCard(cornerRadius: 12)
                } else {
                    ForEach(StorageCleanupCategory.allCases) { category in
                        let items = cleanup.targets.filter { $0.category == category }
                        if !items.isEmpty {
                            cleanupCategoryCard(category: category, items: items)
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 26))
                    .foregroundStyle(TarsierPalette.disk)
                Text(L10n.t("透明、可逆的 macOS 空间清理", "Transparent, Reversible Space Cleanup"))
                    .font(.system(size: 14, weight: .bold))
                Text(L10n.t("扫描 Xcode / Homebrew / npm / pip / Cargo / 浏览器 / 应用缓存、日志与旧安装包，默认仅移至废纸篓", "Scans developer, browser, and app caches, logs, and old installers — moves to Trash by default"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TarsierActionButton(
                    L10n.t("开始扫描", "Scan Now"),
                    systemImage: "magnifyingglass",
                    variant: .primary(accent: TarsierPalette.disk),
                    size: .compact
                ) {
                    monitor.scanStorageCleanup()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .tarsierGlassCard(cornerRadius: 12)
        }
    }

    private func cleanupSummaryHeaderCard(_ cleanup: StorageCleanupScanResult) -> some View {
        let actionTitle: String = cleanup.hasPermanentTrashSelected
            ? L10n.t("清空废纸篓（\(ByteFormat.storageDecimal(cleanup.selectedBytes))）", "Empty Trash (\(ByteFormat.storageDecimal(cleanup.selectedBytes)))")
            : L10n.t("移至废纸篓（\(ByteFormat.storageDecimal(cleanup.selectedBytes))）", "Move to Trash (\(ByteFormat.storageDecimal(cleanup.selectedBytes)))")

        return HStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ByteFormat.storageDecimal(cleanup.totalReclaimableBytes))
                    .font(.system(size: 22, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)
                Text(L10n.t(
                    "共 \(cleanup.targets.count) 项 · 其中安全可清 \(ByteFormat.storageDecimal(cleanup.safeReclaimableBytes))",
                    "\(cleanup.targets.count) items · \(ByteFormat.storageDecimal(cleanup.safeReclaimableBytes)) safe"
                ))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button(L10n.t("仅选安全项", "Safe Only")) {
                    monitor.selectSafeCleanupTargetsOnly()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.accent)
                .disabled(storageState.isExecutingCleanup)

                Button(L10n.t("清空", "Clear")) {
                    monitor.clearCleanupTargetSelection()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .disabled(storageState.isExecutingCleanup)

                if storageState.isExecutingCleanup {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("清理中...", "Cleaning..."))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TarsierActionButton(
                        actionTitle,
                        systemImage: "trash.fill",
                        variant: cleanup.hasPermanentTrashSelected ? .destructiveProminent : .primary(accent: TarsierPalette.disk),
                        size: .compact
                    ) {
                        showCleanupConfirm = true
                    }
                    .disabled(cleanup.selectedCount == 0)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func cleanupLastReportBanner(_ report: StorageCleanupExecutionReport) -> some View {
        let hasFailures = !report.failedTargets.isEmpty
        let firstLocked = report.lockedPaths.first
        let firstFailedPath = report.failedTargets.first?.path
        let hasFDA = permissions.fullDiskAccessStatus == .granted

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: hasFailures ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(hasFailures ? TarsierPalette.warning : TarsierPalette.success)

                Text(hasFailures ? L10n.t(
                    "完成 \(report.cleanedTargetCount) 项，\(report.failedTargets.count) 项未能清理",
                    "\(report.cleanedTargetCount) completed, \(report.failedTargets.count) failed"
                ) : L10n.t(
                    "清理完成：处理 \(report.cleanedTargetCount) 项 · 移至废纸篓 \(ByteFormat.storageDecimal(report.movedToTrashBytes)) · 永久释放 \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))",
                    "Cleanup done: \(report.cleanedTargetCount) items · Trashed \(ByteFormat.storageDecimal(report.movedToTrashBytes)) · Freed \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))"
                ))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                Spacer()
                TarsierIconButton(systemImage: "xmark", size: 22) {
                    storageState.lastCleanupReport = nil
                }
            }

            if hasFailures {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(report.failedTargets.prefix(3).enumerated()), id: \.offset) { _, failed in
                        HStack(spacing: 8) {
                            Text("\(failed.name) — \(failed.reason)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            TarsierIconButton(systemImage: "folder", size: 20) {
                                StorageActionService.revealInFinder(path: failed.path)
                            }
                            .help(L10n.t("在访达中显示", "Reveal in Finder"))
                        }
                    }
                    if report.failedTargets.count > 3 {
                        Text(L10n.t(
                            "其余 \(report.failedTargets.count - 3) 项同样失败，已刷新列表",
                            "\(report.failedTargets.count - 3) more item(s) failed; list refreshed"
                        ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 8) {
                    if !hasFDA {
                        TarsierActionButton(
                            L10n.t("授予全盘权限", "Grant Disk Access"),
                            systemImage: "lock.open.fill",
                            variant: .primary(),
                            size: .compact
                        ) {
                            permissions.openSystemSettings(for: .fullDiskAccess, showDragGuide: true)
                        }
                    }
                    if let firstLocked {
                        TarsierActionButton(
                            L10n.t("排查文件占用", "Inspect Locks"),
                            systemImage: "lock.doc",
                            variant: .destructive,
                            size: .compact
                        ) {
                            monitor.openFileLocksForPath(firstLocked)
                        }
                    }
                    if let firstFailedPath {
                        TarsierActionButton(
                            L10n.t("访达定位", "Reveal in Finder"),
                            systemImage: "folder",
                            variant: .secondary,
                            size: .compact
                        ) {
                            StorageActionService.revealInFinder(path: firstFailedPath)
                        }
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            (hasFailures ? TarsierPalette.warningPillFill : TarsierPalette.success.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(hasFailures ? TarsierPalette.warningPillBorder : Color.clear, lineWidth: 0.75)
        )
    }

    private func cleanupCategoryCard(category: StorageCleanupCategory, items: [StorageCleanupTarget]) -> some View {
        let catBytes = items.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
        let selectedInCat = items.filter(\.isSelected).count

        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(cleanupCategoryAccent(category))
                Text(category.localizedTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Text("\(selectedInCat)/\(items.count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(ByteFormat.storageDecimal(catBytes))
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 {
                        Rectangle()
                            .fill(TarsierPalette.hairline.opacity(0.55))
                            .frame(height: 1)
                            .padding(.leading, 40)
                    }
                    cleanupTargetTableRow(item)
                }
            }
        }
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func cleanupTargetTableRow(_ item: StorageCleanupTarget) -> some View {
        let isHovered = hoveredRowPath == item.path
        let riskColor: Color = item.isPermanentTrashEmpty
            ? TarsierPalette.danger
            : (item.riskLevel == .safe ? TarsierPalette.success : TarsierPalette.warning)
        let riskLabel: String = item.isPermanentTrashEmpty
            ? L10n.t("永久清空", "Permanent")
            : item.riskLevel.localizedTitle

        return HStack(spacing: 10) {
            Button {
                monitor.toggleCleanupTargetSelection(path: item.path)
            } label: {
                Image(systemName: item.isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(item.isSelected ? TarsierPalette.accent : Color.secondary.opacity(0.55))
            }
            .buttonStyle(.plain)
            .disabled(storageState.isExecutingCleanup)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.localizedName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    tagPill(riskLabel, color: riskColor)
                }
                Text(item.localizedImpact)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(ByteFormat.storageDecimal(item.sizeBytes))
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(item.sizeBytes >= 536_870_912 ? TarsierPalette.disk : .primary)
                .frame(width: 80, alignment: .trailing)

            HStack(spacing: 4) {
                if isHovered {
                    if !item.isPermanentTrashEmpty {
                        TarsierIconButton(systemImage: "arrow.down.right.circle", size: 22) {
                            activeTab = .drillDown
                            monitor.startStorageScan(path: item.path, displayName: item.localizedName)
                        }
                        .help(L10n.t("穿透查看详情", "Drill down"))
                    }

                    TarsierIconButton(systemImage: "folder", size: 22) {
                        StorageActionService.revealInFinder(path: item.path)
                    }
                    .help(L10n.t("在访达中显示", "Reveal in Finder"))

                    TarsierIconButton(systemImage: "lock.doc", size: 22) {
                        monitor.openFileLocksForPath(item.path)
                    }
                    .help(L10n.t("检查文件占用", "Inspect locks"))
                }
            }
            .frame(width: 76, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(isHovered ? TarsierPalette.hoverSurface.opacity(0.75) : Color.clear)
        .contentShape(Rectangle())
        .help(item.path)
        .onHover { hovering in
            hoveredRowPath = hovering ? item.path : (hoveredRowPath == item.path ? nil : hoveredRowPath)
        }
    }

    // MARK: - Volume Bar & Helpers

    private func volumeSegmentedBar(_ vol: DiskVolumeInfo) -> some View {
        let total = max(Double(vol.totalBytes), 1.0)
        let usedF = max(0, min(1, Double(vol.usedBytes) / total))
        let purgeF = max(0, min(1 - usedF, Double(vol.purgeableBytes) / total))
        let freeF = max(0, 1 - usedF - purgeF)
        let isHigh = vol.usedPercentage >= 85

        return GeometryReader { geo in
            HStack(spacing: 1.5) {
                if usedF > 0 {
                    Rectangle()
                        .fill(isHigh ? TarsierPalette.warning : TarsierPalette.disk)
                        .frame(width: max(2, geo.size.width * usedF))
                }
                if purgeF > 0 {
                    Rectangle()
                        .fill(TarsierPalette.thermal.opacity(0.75))
                        .frame(width: max(2, geo.size.width * purgeF))
                }
                if freeF > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: max(2, geo.size.width * freeF))
                }
            }
            .clipShape(Capsule())
        }
    }

    private func cleanupCategoryAccent(_ category: StorageCleanupCategory) -> Color {
        switch category {
        case .developer: return TarsierPalette.accent
        case .browserCaches: return TarsierPalette.network
        case .appCaches: return TarsierPalette.thermal
        case .logs: return TarsierPalette.memory
        case .trashAndInstallers: return TarsierPalette.disk
        }
    }

    private func tagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1)
            .background(color.opacity(0.13), in: Capsule())
    }

    private func chooseFolderToScan() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("开始扫描", "Scan")
        if panel.runModal() == .OK, let url = panel.url {
            monitor.startStorageScan(path: url.path)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
            let targetPath = isDir.boolValue ? url.path : url.deletingLastPathComponent().path
            Task { @MainActor in
                monitor.startStorageScan(path: targetPath)
            }
        }
        return true
    }

    private func formatCount(_ count: Int) -> String {
        Self.formatDecimalCount(count)
    }

    fileprivate static func formatDecimalCount(_ count: Int) -> String {
        decimalFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }
}

// MARK: - Drill-Down Snapshot & Row Memoization

private struct DrillDownRowModel: Identifiable, Equatable {
    var id: String { item.id }
    let item: DiskNodeSummary
    let accentColor: Color
    let barWidth: CGFloat
    let pctText: String
    let sizeText: String
    let itemCountText: String?
    let isLarge: Bool
    let isAppBundle: Bool
    let showTopDivider: Bool
}

private struct DrillDownDirectorySnapshot {
    let dataSignature: String
    let currentSummary: DiskNodeSummary?
    let resolvedPath: String
    let resolvedName: String
    let breadcrumbs: [(name: String, path: String)]
    let rawChildren: [DiskNodeSummary]
    let childrenByPath: [String: DiskNodeSummary]
    let rankIndexByPath: [String: Int]
    let rankColorMap: [String: Color]
    let currentBytes: UInt64
    let hierarchy: [DiskHierarchySlice]
    let hierarchyByPath: [String: [DiskHierarchySlice]]
    let volumeMountPaths: [String]
}

@MainActor
private final class DrillDownSnapshotCache: ObservableObject {
    private struct DirectoryKey: Equatable {
        let indexID: ObjectIdentifier
        let rootPath: String
        let requestedPath: String
        let treeRevision: Int
        let volumeMountPaths: [String]
    }

    private struct RowListKey: Equatable {
        let dataSignature: String
        let searchText: String
        let sortRaw: String
        let showHiddenFiles: Bool
        let language: ResolvedLanguage
    }

    private var cachedDirKey: DirectoryKey?
    private var cachedSnapshot: DrillDownDirectorySnapshot?
    private var cachedRowKey: RowListKey?
    private var cachedRows: [DrillDownRowModel] = []

    func snapshot(
        result: DiskScanResult,
        requestedPath: String,
        treeRevision: Int,
        volumeMountPaths: [String]
    ) -> DrillDownDirectorySnapshot {
        let key = DirectoryKey(
            indexID: ObjectIdentifier(result.index),
            rootPath: result.rootPath,
            requestedPath: requestedPath,
            treeRevision: treeRevision,
            volumeMountPaths: volumeMountPaths
        )
        if cachedDirKey == key, let cachedSnapshot {
            return cachedSnapshot
        }

        let currentSummary = result.index.summary(atPath: requestedPath)
            ?? result.index.summary(atPath: result.rootPath)
        let resolvedPath = currentSummary?.path ?? result.rootPath
        let lastComponent = (resolvedPath as NSString).lastPathComponent
        let resolvedName = currentSummary?.name ?? (lastComponent.isEmpty ? "Macintosh HD" : lastComponent)
        let breadcrumbs = result.index.breadcrumbs(toPath: resolvedPath)
        let rawChildren = result.index.children(atPath: resolvedPath)
        let currentBytes = currentSummary?.allocatedBytes ?? result.totalAllocatedBytes
        let hierarchy = result.index.hierarchy(atPath: resolvedPath, maxDepth: 3, maxChildrenPerLevel: 12)
        let hierarchyByPath = Dictionary(uniqueKeysWithValues: hierarchy.map { ($0.summary.path, $0.children) })

        var childrenByPath: [String: DiskNodeSummary] = [:]
        var rankIndexByPath: [String: Int] = [:]
        var rankColorMap: [String: Color] = [:]
        childrenByPath.reserveCapacity(rawChildren.count)
        rankIndexByPath.reserveCapacity(rawChildren.count)
        rankColorMap.reserveCapacity(rawChildren.count)
        for (idx, child) in rawChildren.enumerated() {
            childrenByPath[child.path] = child
            rankIndexByPath[child.path] = idx
            rankColorMap[child.path] = DiskVisualPalette.color(forRank: idx)
        }

        let dataSignature = "\(ObjectIdentifier(result.index).hashValue)|\(resolvedPath)|\(treeRevision)|\(currentBytes)"
        let built = DrillDownDirectorySnapshot(
            dataSignature: dataSignature,
            currentSummary: currentSummary,
            resolvedPath: resolvedPath,
            resolvedName: resolvedName,
            breadcrumbs: breadcrumbs,
            rawChildren: rawChildren,
            childrenByPath: childrenByPath,
            rankIndexByPath: rankIndexByPath,
            rankColorMap: rankColorMap,
            currentBytes: currentBytes,
            hierarchy: hierarchy,
            hierarchyByPath: hierarchyByPath,
            volumeMountPaths: volumeMountPaths
        )

        cachedDirKey = key
        cachedSnapshot = built
        return built
    }

    func rows<Sort: RawRepresentable>(
        snapshot: DrillDownDirectorySnapshot,
        searchText: String,
        sortField: Sort,
        showHiddenFiles: Bool,
        language: ResolvedLanguage
    ) -> [DrillDownRowModel] where Sort.RawValue == String {
        let key = RowListKey(
            dataSignature: snapshot.dataSignature,
            searchText: searchText,
            sortRaw: sortField.rawValue,
            showHiddenFiles: showHiddenFiles,
            language: language
        )
        if cachedRowKey == key {
            return cachedRows
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = snapshot.rawChildren.filter { item in
            if !showHiddenFiles && item.isHidden { return false }
            if query.isEmpty { return true }
            return item.name.lowercased().contains(query)
        }

        let sorted: [DiskNodeSummary]
        switch sortField.rawValue {
        case "size":
            sorted = filtered.sorted { a, b in
                if a.allocatedBytes != b.allocatedBytes { return a.allocatedBytes > b.allocatedBytes }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        case "name":
            sorted = filtered.sorted { a, b in
                a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        case "modified":
            sorted = filtered.sorted { a, b in
                if a.modifiedAt != b.modifiedAt { return a.modifiedAt > b.modifiedAt }
                return a.allocatedBytes > b.allocatedBytes
            }
        case "items":
            sorted = filtered.sorted { a, b in
                if a.totalItemCount != b.totalItemCount { return a.totalItemCount > b.totalItemCount }
                return a.allocatedBytes > b.allocatedBytes
            }
        default:
            sorted = filtered
        }

        let parentBytes = snapshot.currentBytes
        var builtRows: [DrillDownRowModel] = []
        builtRows.reserveCapacity(sorted.count)
        for (idx, item) in sorted.enumerated() {
            let ratio = parentBytes > 0 ? min(1.0, Double(item.allocatedBytes) / Double(parentBytes)) : 0
            let pct = ratio * 100.0
            let pctText = (pct >= 0.1 || pct == 0) ? String(format: "%.1f%%", pct) : "<0.1%"
            let barWidth = CGFloat(max(ratio > 0 ? 2.5 : 0.0, 48.0 * ratio))
            let itemCountText: String? = item.isDirectory
                ? L10n.t(
                    "\(StorageView.formatDecimalCount(item.totalItemCount)) 项",
                    "\(StorageView.formatDecimalCount(item.totalItemCount))"
                )
                : nil
            builtRows.append(DrillDownRowModel(
                item: item,
                accentColor: snapshot.rankColorMap[item.path] ?? DiskVisualPalette.tailColor,
                barWidth: barWidth,
                pctText: pctText,
                sizeText: ByteFormat.storageDecimal(item.allocatedBytes),
                itemCountText: itemCountText,
                isLarge: item.allocatedBytes >= 1_073_741_824,
                isAppBundle: item.name.lowercased().hasSuffix(".app"),
                showTopDivider: idx > 0
            ))
        }

        cachedRowKey = key
        cachedRows = builtRows
        return builtRows
    }
}

// MARK: - Isolated O(1) Hover Drill-Down Row View

private struct DrillDownRowView: View, Equatable {
    let row: DrillDownRowModel
    let volumeMountPaths: [String]
    let isFullDiskAccessGranted: Bool
    let hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onUninstallApp: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onCopyPath: (String) -> Void
    let onInspectLocks: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void

    @State private var isRowHovered: Bool = false
    @State private var showHoverActions: Bool = false
    @State private var isVisualHighlighted: Bool = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row
            && lhs.volumeMountPaths == rhs.volumeMountPaths
            && lhs.isFullDiskAccessGranted == rhs.isFullDiskAccessGranted
    }

    var body: some View {
        let item = row.item
        let sizeColor: Color = row.isLarge ? row.accentColor : Color.primary
        let rowBg: Color = isRowHovered || isVisualHighlighted
            ? (isVisualHighlighted && !isRowHovered ? row.accentColor.opacity(0.10) : TarsierPalette.hoverSurface.opacity(0.8))
            : Color.clear

        VStack(spacing: 0) {
            if row.showTopDivider {
                Rectangle()
                    .fill(TarsierPalette.hairline.opacity(0.55))
                    .frame(height: 1)
                    .padding(.leading, 38)
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(row.accentColor)
                    .frame(width: 7, height: 7)

                StorageItemIconView(
                    name: item.name,
                    path: item.path,
                    isDirectory: item.isDirectory,
                    isPackage: item.isPackage,
                    size: 16
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(item.name)
                            .font(.system(size: 12, weight: item.isDirectory ? .medium : .regular))
                            .foregroundStyle(item.isHidden ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if item.isAccessDenied {
                            Text(
                                isFullDiskAccessGranted
                                    ? L10n.t("系统受限", "Restricted")
                                    : L10n.t("无权限", "Protected")
                            )
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(isFullDiskAccessGranted ? Color.secondary : TarsierPalette.warning)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                (isFullDiskAccessGranted ? Color.primary.opacity(0.07) : TarsierPalette.warning.opacity(0.13)),
                                in: Capsule()
                            )
                        }
                    }

                    // 极简行内微占比条 + 项数提示（固定 48pt 宽，避免每行嵌套 GeometryReader）
                    HStack(spacing: 5) {
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.06))
                            if row.barWidth > 0 {
                                Capsule()
                                    .fill(row.accentColor.opacity(0.85))
                                    .frame(width: row.barWidth)
                            }
                        }
                        .frame(width: 48, height: 3.5)

                        if let countText = row.itemCountText {
                            Text(countText)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showHoverActions {
                    let trashVerdict = StorageActionService.evaluateTrashSafety(path: item.path, volumeMountPaths: volumeMountPaths)
                    HStack(spacing: 3) {
                        TarsierIconButton(systemImage: "folder", size: 22) {
                            onRevealInFinder(item.path)
                        }
                        .help(L10n.t("在访达中显示", "Reveal in Finder"))

                        TarsierIconButton(systemImage: "lock.doc", size: 22) {
                            onInspectLocks(item.path)
                        }
                        .help(L10n.t("检查文件占用", "Inspect locks"))

                        TarsierIconButton(systemImage: "trash", destructive: true, size: 22) {
                            onRequestTrash(item.name, item.path, item.allocatedBytes)
                        }
                        .disabled(!trashVerdict.isAllowed)
                        .help(trashVerdict.localizedReason ?? L10n.t("移至废纸篓", "Move to Trash"))
                    }
                } else {
                    Text(row.pctText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)

                    Text(row.sizeText)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(sizeColor)
                        .frame(width: 68, alignment: .trailing)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(item.isDirectory ? Color.secondary.opacity(0.6) : Color.clear)
                        .frame(width: 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(rowBg)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    isRowHovered = true
                    hoverModel.claimListRowHover(
                        path: item.path,
                        onClear: {
                            isRowHovered = false
                            showHoverActions = false
                        },
                        onSettle: {
                            showHoverActions = true
                        }
                    )
                } else {
                    isRowHovered = false
                    showHoverActions = false
                    hoverModel.releaseListRowHover(path: item.path)
                }
            }
            .onDisappear {
                if isRowHovered || showHoverActions {
                    isRowHovered = false
                    showHoverActions = false
                    hoverModel.releaseListRowHover(path: item.path)
                }
                if isVisualHighlighted {
                    isVisualHighlighted = false
                }
            }
            .onReceive(hoverModel.$canvasHoveredPath) { newPath in
                let shouldHighlight = (newPath == item.path)
                if isVisualHighlighted != shouldHighlight {
                    isVisualHighlighted = shouldHighlight
                }
            }
            .onTapGesture {
                if item.isDirectory {
                    onNavigate(item.path)
                }
            }
            .contextMenu {
                let trashVerdict = StorageActionService.evaluateTrashSafety(path: item.path, volumeMountPaths: volumeMountPaths)
                if item.isDirectory {
                    Button {
                        onNavigate(item.path)
                    } label: {
                        Label(L10n.t("穿透进入目录", "Open Folder"), systemImage: "arrow.down.right.circle")
                    }
                }
                if row.isAppBundle {
                    Button {
                        onUninstallApp(item.path)
                    } label: {
                        Label(L10n.t("彻底卸载应用...", "Uninstall App & Leftovers..."), systemImage: "app.badge")
                    }
                }
                Button {
                    onRevealInFinder(item.path)
                } label: {
                    Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
                }
                Button {
                    onCopyPath(item.path)
                } label: {
                    Label(L10n.t("复制路径", "Copy Path"), systemImage: "doc.on.doc")
                }
                Button {
                    onInspectLocks(item.path)
                } label: {
                    Label(L10n.t("检查文件占用", "Check File Locks"), systemImage: "lock.doc")
                }
                Divider()
                Button(role: .destructive) {
                    onRequestTrash(item.name, item.path, item.allocatedBytes)
                } label: {
                    Label(L10n.t("移至废纸篓...", "Move to Trash..."), systemImage: "trash")
                }
                .disabled(!trashVerdict.isAllowed)
            }
        }
    }
}

// MARK: - Cached & Async Rasterized Storage File Icons

@MainActor
private final class StorageFileIconCache {
    static let shared = StorageFileIconCache()

    private let folderIcon: NSImage
    private let genericDocumentIcon: NSImage
    private var extensionIcons: [String: NSImage] = [:]
    private var pathIcons: [String: NSImage] = [:]
    private var pathOrder: [String] = []
    private var pendingCallbacks: [String: [@MainActor (NSImage) -> Void]] = [:]
    private let maxExtensionEntries = 256
    private let maxPathEntries = 400
    private let loaderQueue = DispatchQueue(label: "com.tarsier.storage.icon-loader", qos: .userInitiated)

    private init() {
        folderIcon = Self.rasterizeMainThread(NSWorkspace.shared.icon(for: .folder), pointSize: 18, scale: 2)
        genericDocumentIcon = Self.rasterizeMainThread(NSWorkspace.shared.icon(for: .data), pointSize: 18, scale: 2)
    }

    func immediateIcon(name: String, path: String, isDirectory: Bool, isPackage: Bool) -> (image: NSImage, needsAsyncPathLoad: Bool) {
        if isDirectory && !isPackage {
            return (folderIcon, false)
        }
        if isPackage {
            if let cached = pathIcons[path] {
                return (cached, false)
            }
            return (iconForExtension(of: name), true)
        }
        return (iconForExtension(of: name), false)
    }

    func loadPathIconAsync(path: String, completion: @escaping @MainActor (NSImage) -> Void) {
        if let cached = pathIcons[path] {
            completion(cached)
            return
        }
        if pendingCallbacks[path] != nil {
            pendingCallbacks[path]?.append(completion)
            return
        }
        pendingCallbacks[path] = [completion]

        loaderQueue.async { [weak self] in
            let source = NSWorkspace.shared.icon(forFile: path)
            let offThread = Self.rasterizeFromCGImage(source, pointSize: 18, scale: 2)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let finalImage = offThread ?? Self.rasterizeMainThread(source, pointSize: 18, scale: 2)
                self.storePathIcon(finalImage, forPath: path)
                let callbacks = self.pendingCallbacks.removeValue(forKey: path) ?? []
                for cb in callbacks {
                    cb(finalImage)
                }
            }
        }
    }

    private func iconForExtension(of name: String) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return genericDocumentIcon }
        if let cached = extensionIcons[ext] {
            return cached
        }
        let icon: NSImage
        if let utType = UTType(filenameExtension: ext) {
            icon = Self.rasterizeMainThread(NSWorkspace.shared.icon(for: utType), pointSize: 18, scale: 2)
        } else {
            icon = genericDocumentIcon
        }
        if extensionIcons.count >= maxExtensionEntries {
            extensionIcons.removeAll(keepingCapacity: true)
        }
        extensionIcons[ext] = icon
        return icon
    }

    private func storePathIcon(_ image: NSImage, forPath path: String) {
        if pathIcons[path] == nil {
            pathOrder.append(path)
            if pathOrder.count > maxPathEntries {
                let evicted = pathOrder.removeFirst()
                pathIcons.removeValue(forKey: evicted)
            }
        }
        pathIcons[path] = image
    }

    nonisolated private static func rasterizeFromCGImage(_ source: NSImage, pointSize: CGFloat, scale: CGFloat) -> NSImage? {
        let pixelSize = Int(pointSize * scale)
        var proposed = NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
        guard let srcCG = source.cgImage(forProposedRect: &proposed, context: nil, hints: [
            .ctm: AffineTransform(scale: scale)
        ]) else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cgContext = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        cgContext.interpolationQuality = .high
        cgContext.draw(srcCG, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        guard let cgImage = cgContext.makeImage() else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }

    private static func rasterizeMainThread(_ source: NSImage, pointSize: CGFloat, scale: CGFloat) -> NSImage {
        if let fast = rasterizeFromCGImage(source, pointSize: pointSize, scale: scale) {
            return fast
        }
        let pixelSize = Int(pointSize * scale)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cgContext = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return source
        }
        cgContext.interpolationQuality = .high
        cgContext.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        let nsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
        nsContext.imageInterpolation = .high
        NSGraphicsContext.current = nsContext
        source.draw(
            in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = cgContext.makeImage() else {
            return source
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }
}

private struct StorageItemIconView: View, Equatable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isPackage: Bool
    let size: CGFloat

    @State private var loadedPathIcon: NSImage? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path == rhs.path && lhs.isDirectory == rhs.isDirectory && lhs.isPackage == rhs.isPackage && lhs.size == rhs.size
    }

    var body: some View {
        let resolved = StorageFileIconCache.shared.immediateIcon(
            name: name,
            path: path,
            isDirectory: isDirectory,
            isPackage: isPackage
        )
        Image(nsImage: loadedPathIcon ?? resolved.image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .onAppear {
                if resolved.needsAsyncPathLoad && loadedPathIcon == nil {
                    let targetPath = path
                    StorageFileIconCache.shared.loadPathIconAsync(path: targetPath) { img in
                        if path == targetPath {
                            loadedPathIcon = img
                        }
                    }
                }
            }
            .onChangeCompat(of: path) { newPath in
                loadedPathIcon = nil
                let next = StorageFileIconCache.shared.immediateIcon(
                    name: name,
                    path: newPath,
                    isDirectory: isDirectory,
                    isPackage: isPackage
                )
                if next.needsAsyncPathLoad {
                    StorageFileIconCache.shared.loadPathIconAsync(path: newPath) { img in
                        if path == newPath {
                            loadedPathIcon = img
                        }
                    }
                }
            }
    }
}
