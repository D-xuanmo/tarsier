import SwiftUI
import AppKit

/// 「应用卸载」大面板工作台：
/// 提供左右分栏的已安装应用彻底卸载（应用本体 + 精准关联残留 + 进程/启动项联动）以及已卸载应用的孤儿残留清理。
struct AppUninstallerView: View {
    private enum WorkspaceMode: String, CaseIterable {
        case installedApps
        case orphanLeftovers

        @MainActor
        var localizedTitle: String {
            switch self {
            case .installedApps: return L10n.t("已安装应用", "Installed Apps")
            case .orphanLeftovers: return L10n.t("孤儿残留", "Orphan Leftovers")
            }
        }
    }

    private enum AppSortField: String, CaseIterable {
        case size
        case name
        case modified

        @MainActor
        var localizedTitle: String {
            switch self {
            case .size: return L10n.t("按大小", "Size")
            case .name: return L10n.t("按名称", "Name")
            case .modified: return L10n.t("按更新", "Updated")
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    @ObservedObject var state: SystemMonitor.UninstallerState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permissions = SystemPermissionCenter.shared

    @State private var mode: WorkspaceMode = .installedApps
    @State private var searchText: String = ""
    @State private var sortField: AppSortField = .size
    @State private var showUninstallConfirm: Bool = false
    @State private var pendingOrphanGroup: OrphanRemnantGroup? = nil
    @State private var expandedOrphanIDs: Set<String> = []

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.state = monitor.uninstallerState
    }

    private var filteredApps: [InstalledAppInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = state.apps.filter { app in
            if query.isEmpty { return true }
            return app.name.lowercased().contains(query)
                || app.bundleName.lowercased().contains(query)
                || (app.bundleIdentifier?.lowercased().contains(query) ?? false)
        }
        // 后台补齐体积时保持行位置稳定，避免鼠标下的卸载目标频繁移动。
        if sortField == .size && matched.contains(where: { !$0.hasMeasuredSize }) { return matched }
        return matched.sorted { a, b in
            switch sortField {
            case .size:
                if a.bundleSizeBytes != b.bundleSizeBytes { return a.bundleSizeBytes > b.bundleSizeBytes }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .name:
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .modified:
                let ta = a.lastModifiedDate?.timeIntervalSince1970 ?? 0
                let tb = b.lastModifiedDate?.timeIntervalSince1970 ?? 0
                if ta != tb { return ta > tb }
                return a.bundleSizeBytes > b.bundleSizeBytes
            }
        }
    }

    private var filteredOrphans: [OrphanRemnantGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return state.orphanGroups }
        return state.orphanGroups.filter { group in
            group.bundleIdentifier.lowercased().contains(query)
                || group.displayName.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            switch mode {
            case .installedApps:
                installedAppsSplitView
            case .orphanLeftovers:
                orphanLeftoversView
            }
        }
        .onAppear {
            if state.apps.isEmpty && !state.isLoadingApps {
                monitor.refreshInstalledApps()
            }
        }
        .onChange(of: state.lastOrphanReport) { report in
            if let report, !report.failedItems.isEmpty {
                expandedOrphanIDs.insert(report.groupID)
            }
        }
        .alert(
            L10n.t("确认移至废纸篓？", "Move App & Leftovers to Trash?"),
            isPresented: $showUninstallConfirm
        ) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("移至废纸篓", "Move to Trash"), role: .destructive) {
                monitor.executeUninstallCurrentPlan(
                    quitRunningProcesses: true,
                    orderedVisiblePaths: filteredApps.map(\.bundlePath)
                )
            }
        } message: {
            if let plan = state.currentPlan {
                let runningHint = plan.runningProcessPIDs.isEmpty
                    ? ""
                    : L10n.t("将先退出 \(plan.runningProcessPIDs.count) 个运行中的关联进程，再", "Will quit \(plan.runningProcessPIDs.count) running process(es) first, then ")
                Text(L10n.t(
                    "\(runningHint)把「\(plan.app.name)」及已勾选的 \(plan.selectedCount) 项（共 \(ByteFormat.memory(plan.selectedBytes))）安全移至废纸篓，可随时在废纸篓中还原。",
                    "\(runningHint)move \"\(plan.app.name)\" and \(plan.selectedCount) selected items (\(ByteFormat.memory(plan.selectedBytes))) to the Trash. You can restore them anytime."
                ))
            }
        }
        .alert(
            L10n.t("清理孤儿残留？", "Move Orphan Leftovers to Trash?"),
            isPresented: Binding(
                get: { pendingOrphanGroup != nil },
                set: { if !$0 { pendingOrphanGroup = nil } }
            )
        ) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {
                pendingOrphanGroup = nil
            }
            Button(L10n.t("移至废纸篓", "Move to Trash"), role: .destructive) {
                if let group = pendingOrphanGroup {
                    pendingOrphanGroup = nil
                    monitor.trashOrphanGroup(group)
                }
            }
        } message: {
            if let group = pendingOrphanGroup {
                let targetLabel = group.displayName.caseInsensitiveCompare(group.bundleIdentifier) == .orderedSame
                    ? group.bundleIdentifier
                    : "\(group.displayName) (\(group.bundleIdentifier))"
                Text(L10n.t(
                    "将把「\(targetLabel)」对应的 \(group.items.count) 项残留（共 \(ByteFormat.memory(group.totalBytes))）移至废纸篓。",
                    "Move \(group.items.count) leftover items (\(ByteFormat.memory(group.totalBytes))) for \"\(targetLabel)\" to the Trash."
                ))
            }
        }
    }

    // MARK: - Top Toolbar

    private var topToolbar: some View {
        HStack(spacing: 10) {
            TarsierSegmentedControl(
                options: WorkspaceMode.allCases,
                selection: $mode,
                title: \.localizedTitle,
                size: .compact
            )

            Spacer(minLength: 8)

            TarsierSearchField(
                placeholder: mode == .installedApps
                    ? L10n.t("搜索应用名或 Bundle ID...", "Search apps or Bundle ID...")
                    : L10n.t("搜索孤儿应用名或 Bundle ID...", "Search orphan app or Bundle ID..."),
                text: $searchText
            )

            if mode == .installedApps {
                TarsierSegmentedControl(
                    options: AppSortField.allCases,
                    selection: $sortField,
                    title: \.localizedTitle,
                    size: .compact
                )

                TarsierIconButton(systemImage: "arrow.clockwise", size: 28) {
                    monitor.refreshInstalledApps()
                }
                .disabled(state.isLoadingApps)
                .help(L10n.t("重新扫描已安装应用", "Rescan installed apps"))
            } else {
                TarsierActionButton(
                    state.isScanningOrphans ? L10n.t("扫描中...", "Scanning...") : L10n.t("扫描孤儿残留", "Scan Leftovers"),
                    systemImage: "magnifyingglass",
                    variant: .primary(accent: TarsierPalette.accentSolid),
                    size: .compact
                ) {
                    monitor.scanOrphanAppRemnants()
                }
                .disabled(state.isScanningOrphans)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    // MARK: - 1. Installed Apps Split Workspace

    private var installedAppsSplitView: some View {
        HStack(spacing: 0) {
            // 左侧应用列表
            VStack(spacing: 0) {
                HStack {
                    let totalBytes = filteredApps.reduce(UInt64(0)) { $0 &+ $1.bundleSizeBytes }
                    Text(filteredApps.contains(where: { !$0.hasMeasuredSize }) ? L10n.t(
                        "\(filteredApps.count) 个应用 · 正在统计大小", "\(filteredApps.count) apps · Calculating sizes"
                    ) : L10n.t(
                        "\(filteredApps.count) 个应用 · \(ByteFormat.memory(totalBytes))",
                        "\(filteredApps.count) apps · \(ByteFormat.memory(totalBytes))"
                    ))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

                if state.isLoadingApps && state.apps.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(L10n.t("正在扫描 /Applications 与个人应用目录...", "Scanning Applications folders..."))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredApps.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "app.badge")
                            .font(.system(size: 24))
                            .foregroundStyle(.tertiary)
                        Text(L10n.t("未找到匹配应用", "No matching applications"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredApps) { app in
                                appListRow(app)
                            }
                        }
                        .padding(10)
                    }
                }
            }
            .frame(width: 320)

            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(width: 1)

            // 右侧卸载详情与残留清单
            uninstallInspectorPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func appListRow(_ app: InstalledAppInfo) -> some View {
        let isSelected = state.selectedAppPath == app.bundlePath
        let archTint: Color = app.architecture == .intel ? TarsierPalette.warning : TarsierPalette.accent

        return Button {
            monitor.selectAppForUninstall(app)
        } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                    .resizable()
                    .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 12.5, weight: isSelected ? .bold : .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if app.isSelfApp {
                            miniPill(L10n.t("当前应用", "This App"), color: TarsierPalette.accent)
                        }
                    }

                    HStack(spacing: 6) {
                        if !app.version.isEmpty {
                            Text(verbatim: "v\(app.version)")
                                .foregroundStyle(.tertiary)
                        }
                        if app.architecture != .unknown {
                            Text(app.architecture.localizedTitle)
                                .foregroundStyle(archTint.opacity(0.9))
                        }
                    }
                    .font(.system(size: 10.5).monospacedDigit())
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(app.hasMeasuredSize ? ByteFormat.memory(app.bundleSizeBytes) : "…")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(app.bundleSizeBytes >= 1_073_741_824 ? TarsierPalette.disk : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? (colorScheme == .dark ? Color.white.opacity(0.11) : TarsierPalette.cardBackground)
                            : Color.clear
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? TarsierPalette.danger.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var uninstallInspectorPane: some View {
        if state.isLoadingPlan {
            VStack(spacing: 10) {
                ProgressView()
                Text(L10n.t("正在检索应用本体及关联配置、缓存、容器与启动项...", "Inspecting app bundle, caches, containers, and launch agents..."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let plan = state.currentPlan {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        selectedAppHeaderCard(plan)
                        linkedContextBanners(plan)
                        remnantListCard(plan)
                    }
                    .padding(18)
                }

                Rectangle().fill(TarsierPalette.hairline).frame(height: 1)
                uninstallActionFooter(plan)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "app.badge")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text(L10n.t("从左侧选择一款应用查看关联残留与卸载清单", "Select an application on the left to inspect its leftovers"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func selectedAppHeaderCard(_ plan: AppUninstallPlan) -> some View {
        let app = plan.app
        return HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                .resizable()
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.name)
                        .font(.system(size: 17, weight: .bold))
                    if !app.version.isEmpty {
                        miniPill("v\(app.version)", color: .secondary)
                    }
                    if app.architecture != .unknown {
                        miniPill(app.architecture.localizedTitle, color: app.architecture == .intel ? TarsierPalette.warning : TarsierPalette.accent)
                    }
                }

                HStack(spacing: 10) {
                    if let bid = app.bundleIdentifier {
                        Text(bid)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Text(app.bundlePath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                Text(ByteFormat.memory(plan.totalBytes))
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)
                HStack(spacing: 6) {
                    TarsierActionButton(L10n.t("访达定位", "Reveal"), systemImage: "folder", variant: .secondary, size: .compact) {
                        StorageActionService.revealInFinder(path: app.bundlePath)
                    }
                    TarsierActionButton(L10n.t("包内穿透", "Drill Down"), systemImage: "internaldrive", variant: .secondary, size: .compact) {
                        monitor.openStorageAnalysis(for: app.bundlePath, displayName: app.name, autoStartScan: true)
                    }
                }
            }
        }
        .padding(14)
        .tarsierGlassCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func linkedContextBanners(_ plan: AppUninstallPlan) -> some View {
        if !plan.app.canUninstall {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(TarsierPalette.accent)
                Text(
                    plan.app.isSelfApp
                        ? L10n.t("Tarsier 当前正在运行，不支持通过自身卸载；可在访达中拖入废纸篓。", "Tarsier cannot uninstall itself while running.")
                        : L10n.t("该应用位于系统保护路径，仅供查看关联文件，禁止卸载。", "This app is protected by macOS and cannot be uninstalled.")
                )
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(11)
            .background(TarsierPalette.accentPillFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }

        if !plan.runningProcessPIDs.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(TarsierPalette.warning)
                Text(L10n.t(
                    "检测到 \(plan.runningProcessPIDs.count) 个关联进程正在运行，移至废纸篓前将先自动请求优雅退出",
                    "\(plan.runningProcessPIDs.count) related process(es) are running and will be quit gracefully before moving to Trash"
                ))
                .font(.system(size: 11.5, weight: .medium))
                Spacer()
                if let firstPID = plan.runningProcessPIDs.first {
                    TarsierActionButton(L10n.t("查看进程", "View Process"), variant: .secondary, size: .compact) {
                        monitor.selectedPid = firstPID
                        monitor.selectNav(.processes)
                    }
                }
            }
            .padding(11)
            .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.75)
            )
        }

        if !plan.relatedStartupItems.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "power")
                    .foregroundStyle(TarsierPalette.memory)
                Text(L10n.t(
                    "关联了 \(plan.relatedStartupItems.count) 个后台启动项，卸载时将同步停用已勾选的用户级 LaunchAgent",
                    "Linked to \(plan.relatedStartupItems.count) startup item(s); selected user LaunchAgents will be unloaded automatically"
                ))
                .font(.system(size: 11.5, weight: .medium))
                Spacer()
                TarsierActionButton(L10n.t("启动项管理", "Startup Items"), variant: .secondary, size: .compact) {
                    monitor.selectNav(.startup)
                }
            }
            .padding(11)
            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }

        if let report = state.lastReport, !report.lockedPaths.isEmpty, let firstLocked = report.lockedPaths.first {
            let subjectZh = (report.appName != nil && report.appName != plan.app.name) ? "「\(report.appName!)」" : ""
            let subjectEn = (report.appName != nil && report.appName != plan.app.name) ? "\"\(report.appName!)\": " : ""
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(TarsierPalette.danger)
                Text(L10n.t(
                    "\(subjectZh)部分文件正被进程占用未能移除（\(report.lockedPaths.count) 项），可前往「文件占用」排查解锁",
                    "\(subjectEn)\(report.lockedPaths.count) item(s) could not be removed because they are in use"
                ))
                .font(.system(size: 11.5, weight: .medium))
                Spacer()
                TarsierActionButton(L10n.t("排查文件占用", "Inspect Locks"), systemImage: "lock.doc", variant: .destructive, size: .compact) {
                    monitor.openFileLocksForPath(firstLocked)
                }
                Button {
                    state.lastReport = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(L10n.t("关闭提示", "Dismiss"))
            }
            .padding(11)
            .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
            )
        }
    }

    private func remnantListCard(_ plan: AppUninstallPlan) -> some View {
        let categoriesPresent = AppRemnantCategory.allCases.filter { cat in
            plan.remnants.contains(where: { $0.category == cat })
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(L10n.t("关联文件与残留清单", "Bundle & Associated Files"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.t(
                    "已选 \(plan.selectedCount)/\(plan.remnants.count) 项 · \(ByteFormat.memory(plan.selectedBytes))",
                    "Selected \(plan.selectedCount)/\(plan.remnants.count) · \(ByteFormat.memory(plan.selectedBytes))"
                ))
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(TarsierPalette.disk)

                Button(L10n.t("选择明确归属项", "Select identified items")) {
                    monitor.setAllUninstallRemnantsSelected(true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(TarsierPalette.accent)

                Button(L10n.t("清空", "None")) {
                    monitor.setAllUninstallRemnantsSelected(false)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }

            ForEach(categoriesPresent) { category in
                let items = plan.remnants.filter { $0.category == category }
                let catBytes = items.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: category.symbolName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(category.localizedTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("\(items.count)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(ByteFormat.memory(catBytes))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ForEach(items) { item in
                        remnantItemRow(item, canToggle: plan.app.canUninstall)
                    }
                }
            }
        }
        .padding(14)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func remnantItemRow(_ item: AppRemnantItem, canToggle: Bool) -> some View {
        HStack(spacing: 9) {
            Button {
                monitor.toggleUninstallRemnantSelection(path: item.path)
            } label: {
                Image(systemName: item.isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5))
                    .foregroundStyle(item.isSelected ? TarsierPalette.accent : Color.secondary.opacity(0.6))
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.isSystemScope {
                        miniPill(L10n.t("系统级 /Library", "System /Library"), color: TarsierPalette.warning)
                    } else if item.needsReview {
                        miniPill(L10n.t("核对归属", "Review ownership"), color: TarsierPalette.warning)
                    }
                }
                Text(item.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.category == .appBundle && state.currentPlan?.app.hasMeasuredSize == false ? "…" : ByteFormat.memory(item.sizeBytes))
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .trailing)

            TarsierIconButton(systemImage: "folder", size: 24) {
                StorageActionService.revealInFinder(path: item.path)
            }
            .help(L10n.t("在访达中显示", "Reveal in Finder"))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func uninstallActionFooter(_ plan: AppUninstallPlan) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 12))
                    .foregroundStyle(TarsierPalette.success)
                Text(L10n.t("安全可逆：仅移至废纸篓，不会永久硬删", "Safe & reversible: moves selected items to Trash only"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !plan.app.hasMeasuredSize {
                Text(L10n.t("正在统计应用大小…", "Calculating app size…"))
            } else if state.isExecutingUninstall {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在移至废纸篓...", "Moving to Trash..."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } else {
                TarsierActionButton(
                    L10n.t(
                        "彻底卸载并移至废纸篓（\(ByteFormat.memory(plan.selectedBytes))）",
                        "Move to Trash (\(ByteFormat.memory(plan.selectedBytes)))"
                    ),
                    systemImage: "trash.fill",
                    variant: .destructiveProminent
                ) {
                    showUninstallConfirm = true
                }
                .disabled(!plan.app.canUninstall || plan.selectedCount == 0 || state.isLoadingApps)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(TarsierPalette.cardBackground)
    }

    // MARK: - 2. Orphan Leftovers View

    private var orphanLeftoversView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 18))
                        .foregroundStyle(TarsierPalette.memory)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("已卸载应用孤儿残留扫描", "Orphaned Leftovers Scanner"))
                            .font(.system(size: 13.5, weight: .bold))
                        Text(L10n.t(
                            "仅检索用户 Library 中具备明确反域名 Bundle ID 且本机已不存在对应应用的容器、缓存与偏好设置（自动排除全部 Apple 系统组件与已装应用）",
                            "Finds Containers, Caches, and Preferences with reverse-domain Bundle IDs whose parent apps are no longer installed (excludes all Apple and installed apps)"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .tarsierGlassCard(cornerRadius: 12)

                if let report = state.lastOrphanReport, !report.failedItems.isEmpty {
                    orphanFailureBanner(report)
                }

                if state.isScanningOrphans {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在比对本机全部已装应用并扫描用户 Library 残留...", "Comparing installed apps against ~/Library folders..."))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 36)
                } else if filteredOrphans.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(TarsierPalette.success)
                        Text(
                            state.orphanGroups.isEmpty
                                ? L10n.t("点击上方「扫描孤儿残留」开始检测已卸载应用的遗留数据", "Click \"Scan Leftovers\" above to detect orphaned app data")
                                : L10n.t("没有匹配筛选条件的孤儿残留", "No orphaned leftovers match your filter")
                        )
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                        if state.orphanGroups.isEmpty {
                            TarsierActionButton(
                                L10n.t("开始扫描孤儿残留", "Scan Orphaned Leftovers"),
                                systemImage: "magnifyingglass",
                                variant: .primary(accent: TarsierPalette.accentSolid)
                            ) {
                                monitor.scanOrphanAppRemnants()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 42)
                    .tarsierGlassCard(cornerRadius: 12)
                } else {
                    let totalOrphanBytes = filteredOrphans.reduce(UInt64(0)) { $0 &+ $1.totalBytes }
                    HStack {
                        Text(L10n.t(
                            "发现 \(filteredOrphans.count) 组疑似已卸载应用残留 · 合计 \(ByteFormat.memory(totalOrphanBytes))",
                            "Found \(filteredOrphans.count) leftover groups · \(ByteFormat.memory(totalOrphanBytes)) total"
                        ))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        Spacer()
                    }

                    LazyVStack(spacing: 10) {
                        ForEach(filteredOrphans) { group in
                            orphanGroupCard(group)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func orphanFailureBanner(_ report: OrphanTrashReport) -> some View {
        let hasFDA = permissions.fullDiskAccessStatus == .granted
        let needsFDAAction = report.hasPermissionFailure && !hasFDA
        let firstLocked = report.lockedPaths.first
        let firstFailedPath = report.failedItems.first?.path

        let headline: String = {
            if report.hasContainerPermissionFailure && !hasFDA {
                return L10n.t(
                    "「\(report.groupDisplayName)」沙盒容器受系统保护，未能移至废纸篓",
                    "\"\(report.groupDisplayName)\" container is protected by macOS and could not be moved to Trash"
                )
            } else if !report.lockedPaths.isEmpty {
                return L10n.t(
                    "「\(report.groupDisplayName)」有 \(report.lockedPaths.count) 项正被进程占用，未能移至废纸篓",
                    "\"\(report.groupDisplayName)\" has \(report.lockedPaths.count) item(s) currently in use"
                )
            } else if report.removedCount > 0 {
                return L10n.t(
                    "「\(report.groupDisplayName)」已移除 \(report.removedCount) 项，另有 \(report.failedItems.count) 项未能移至废纸篓",
                    "Removed \(report.removedCount) item(s) for \"\(report.groupDisplayName)\"; \(report.failedItems.count) failed"
                )
            } else {
                return L10n.t(
                    "「\(report.groupDisplayName)」有 \(report.failedItems.count) 项未能移至废纸篓",
                    "\(report.failedItems.count) item(s) for \"\(report.groupDisplayName)\" could not be moved to Trash"
                )
            }
        }()

        let explanation: String = {
            if report.hasContainerPermissionFailure && !hasFDA {
                return L10n.t(
                    "~/Library/Containers 下的沙盒容器受 macOS App 数据保护限制。请先授予 Tarsier「完全磁盘访问权限」并重启，或点击「访达定位」手动拖入废纸篓。",
                    "Containers under ~/Library/Containers are protected by macOS App Data privacy controls. Grant Full Disk Access and relaunch Tarsier, or reveal in Finder to move to Trash manually."
                )
            } else if report.hasContainerPermissionFailure {
                let raw = report.failedItems.first?.localizedDetail ?? ""
                return L10n.t(
                    "该沙盒容器仍受系统权限/锁定限制（可能属主为 root、带系统锁或正被 containermanagerd 管控）\(raw.isEmpty ? "" : "：\(raw)")。可前往访达手动移除。",
                    "This sandbox container is restricted by macOS (possibly root-owned, locked, or managed by containermanagerd)\(raw.isEmpty ? "" : ": \(raw)"). Try removing it in Finder."
                )
            } else if !report.lockedPaths.isEmpty {
                return L10n.t(
                    "目标文件或目录正被系统/后台进程占用，可前往「文件占用」定位并结束对应进程后再试。",
                    "Target files are held open by a running process. Inspect File Locks to release them and retry."
                )
            } else {
                let raw = report.failedItems.first?.localizedDetail ?? ""
                return raw.isEmpty
                    ? L10n.t("请检查文件权限或在访达中手动处理。", "Check file permissions or handle it manually in Finder.")
                    : raw
            }
        }()

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: needsFDAAction ? "exclamationmark.shield.fill" : "lock.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(needsFDAAction ? TarsierPalette.warning : TarsierPalette.danger)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(headline)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(explanation)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                Button {
                    state.lastOrphanReport = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(L10n.t("关闭提示", "Dismiss"))
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(report.failedItems.prefix(3)) { item in
                    HStack(spacing: 8) {
                        Text(item.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        TarsierIconButton(systemImage: "folder", size: 20) {
                            StorageActionService.revealInFinder(path: item.path)
                        }
                        .help(L10n.t("在访达中显示", "Reveal in Finder"))
                    }
                }
            }

            HStack(spacing: 8) {
                if needsFDAAction {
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
        .padding(12)
        .background(
            (needsFDAAction ? TarsierPalette.warningPillFill : TarsierPalette.dangerPillFill),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(needsFDAAction ? TarsierPalette.warningPillBorder : TarsierPalette.dangerPillBorder, lineWidth: 0.75)
        )
    }

    private func orphanGroupCard(_ group: OrphanRemnantGroup) -> some View {
        let isExpanded = expandedOrphanIDs.contains(group.id)
        let isTrashing = state.trashingOrphanGroupIDs.contains(group.id)
        let hasRecentFailure = state.lastOrphanReport?.groupID == group.id && !(state.lastOrphanReport?.failedItems.isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    if isExpanded {
                        expandedOrphanIDs.remove(group.id)
                    } else {
                        expandedOrphanIDs.insert(group.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(group.displayName)
                            .font(.system(size: 13, weight: .bold))
                        miniPill(L10n.t("\(group.items.count) 项", "\(group.items.count) items"), color: TarsierPalette.memory)
                        if hasRecentFailure {
                            miniPill(L10n.t("未能移除", "Failed"), color: TarsierPalette.danger)
                        }
                    }
                    Text(group.bundleIdentifier)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(ByteFormat.memory(group.totalBytes))
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)

                if isTrashing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("移除中...", "Moving..."))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                } else {
                    TarsierActionButton(
                        L10n.t("移至废纸篓", "Move to Trash"),
                        systemImage: "trash",
                        variant: .destructive,
                        size: .compact
                    ) {
                        pendingOrphanGroup = group
                    }
                }
            }

            if isExpanded {
                VStack(spacing: 4) {
                    ForEach(group.items) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.category.symbolName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Text(item.path)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Text(ByteFormat.memory(item.sizeBytes))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                            TarsierIconButton(systemImage: "folder", size: 22) {
                                StorageActionService.revealInFinder(path: item.path)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .tarsierGlassCard(cornerRadius: 11)
    }

    private func miniPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.13), in: Capsule())
    }
}
