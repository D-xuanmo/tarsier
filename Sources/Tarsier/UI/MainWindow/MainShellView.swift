import SwiftUI

struct MainShellView: View {
    let monitor: SystemMonitor
    @ObservedObject var navigation: SystemMonitor.NavigationState
    @ObservedObject var settings: AppSettings

    init(monitor: SystemMonitor, settings: AppSettings) {
        self.monitor = monitor
        self.navigation = monitor.navigation
        self.settings = settings
    }

    var body: some View {
        HStack(spacing: 0) {
            MainSidebarRailView(
                monitor: monitor,
                navigation: monitor.navigation,
                connectionsState: monitor.connectionsState,
                storageState: monitor.storageState,
                toolManager: SystemToolManager.shared,
                settings: settings,
                updateManager: AppUpdateManager.shared
            )
            .frame(width: 208)

            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(width: 1)
                .ignoresSafeArea()

            detailWorkspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.locale, settings.locale)
    }

    // MARK: - Detail Workspace

    private var detailWorkspace: some View {
        ZStack(alignment: .bottomTrailing) {
            TarsierPalette.canvasBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // 统一顶栏（与左侧交通灯等高对齐，右侧承接全局活跃状态胶囊）
                HStack(spacing: 10) {
                    Text(navigation.activeNav.localizedTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer()

                    GlobalTopBarStatusCluster(
                        storageState: monitor.storageState,
                        toolManager: SystemToolManager.shared,
                        activeNav: navigation.activeNav,
                        onOpenStorage: { monitor.selectNav(.storage) },
                        onOpenToolbox: { monitor.selectNav(.toolbox) }
                    )
                }
                .padding(.horizontal, 16)
                .frame(height: 40)

                Rectangle()
                    .fill(TarsierPalette.hairline)
                    .frame(height: 1)

                Group {
                    switch navigation.activeNav {
                    case .processes:
                        ProcessesView(monitor: monitor)
                    case .performance:
                        PerformanceView(monitor: monitor)
                    case .connections:
                        ConnectionsView(monitor: monitor)
                    case .fileLocks:
                        FileLocksView(monitor: monitor)
                    case .storage:
                        StorageView(monitor: monitor)
                    case .uninstaller:
                        AppUninstallerView(monitor: monitor)
                    case .history:
                        HistoryView(monitor: monitor)
                    case .startup:
                        StartupView(monitor: monitor)
                    case .rules:
                        RulesView(monitor: monitor, settings: settings)
                    case .toolbox:
                        ToolboxView(monitor: monitor, toolManager: SystemToolManager.shared)
                    case .settings:
                        SettingsView(monitor: monitor, settings: settings)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let toast = navigation.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(TarsierPalette.cpu)
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .tarsierToastSurface(cornerRadius: 10)
                .padding(16)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: navigation.toastMessage)
    }
}

/// 独立侧边栏视图：仅侧边栏订阅高频实时徽标（进程数 / CPU 温度），
/// 防止每秒采样触发右侧非实时详情页（设置 / 历史 / 启动项 / 规则 / 文件锁）的视图树重算。
private struct MainSidebarRailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var navigation: SystemMonitor.NavigationState
    @ObservedObject var connectionsState: SystemMonitor.ConnectionsState
    @ObservedObject var storageState: SystemMonitor.StorageState
    @ObservedObject var toolManager: SystemToolManager
    @ObservedObject var settings: AppSettings
    @ObservedObject var updateManager: AppUpdateManager

    @State private var hoveredNav: MainNavTab? = nil

    private struct NavSection: Identifiable {
        let id: String
        let title: String
        let tabs: [MainNavTab]
    }

    private var navSections: [NavSection] {
        [
            NavSection(id: "monitor", title: L10n.t("核心监控", "MONITOR"), tabs: [.processes, .performance, .history]),
            NavSection(id: "inspect", title: L10n.t("系统排查", "DIAGNOSTICS"), tabs: [.connections, .fileLocks]),
            NavSection(id: "manage", title: L10n.t("治理与工具", "MANAGE & TOOLS"), tabs: [.storage, .uninstaller, .startup, .rules, .toolbox])
        ]
    }

    var body: some View {
        ZStack {
            SidebarVisualEffectBackdrop()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // 品牌头部（位于红黄绿交通灯下方，自然留白）
                HStack(spacing: 10) {
                    TarsierAppLogoMark(size: 32)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Tarsier")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.primary)
                        Text(chipBrief)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 38)
                .padding(.horizontal, 14)
                .padding(.bottom, 16)

                // 分组导航列表
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(navSections) { section in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(section.title)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 3)

                                ForEach(section.tabs) { tab in
                                    sidebarRow(for: tab)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: .infinity)

                sidebarFooter
            }
        }
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            // 固定底部「设置」入口（省去独立偏好分组，保持侧边栏清爽均衡）
            sidebarRow(for: .settings)
                .padding(.top, 8)
                .padding(.bottom, 6)

            Rectangle()
                .fill(TarsierPalette.hairline.opacity(0.65))
                .frame(height: 1)
                .padding(.horizontal, 14)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Text(L10n.t("已开机", "Uptime"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(verbatim: uptimeText)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.78))
                        .lineLimit(1)
                }
                .help(L10n.t("自上次开机以来的累计运行时间", "Elapsed time since last system boot"))

                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Text(L10n.t("版本", "Version"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        if updateManager.shouldShowUpdateDot {
                            Circle()
                                .fill(TarsierPalette.update)
                                .frame(width: 5, height: 5)
                        }
                        Text(verbatim: "v\(updateManager.currentVersion)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    monitor.selectNav(.settings)
                }
                .help(L10n.t("当前软件版本，点击前往设置检查更新", "Current app version — click to open Settings"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func sidebarRow(for tab: MainNavTab) -> some View {
        let isSelected = navigation.activeNav == tab
        let isHovered = hoveredNav == tab
        let accent = navAccent(for: tab)

        let selectedFill: Color = colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.white
        let selectedBorder: Color = colorScheme == .dark
            ? Color.white.opacity(0.12)
            : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.065)

        return Button {
            monitor.selectNav(tab)
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? accent : accent.opacity(0.13))
                        .frame(width: 22, height: 22)
                    Image(systemName: tab.symbolName)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(
                            isSelected
                                ? (colorScheme == .dark ? Color(red: 0.08, green: 0.09, blue: 0.12) : Color.white)
                                : accent
                        )
                }

                Text(tab.localizedTitle)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let badge = sidebarBadge(for: tab) {
                    let isUpdateBadge = tab == .settings && updateManager.hasUpdateAvailable
                    HStack(spacing: 4) {
                        if isUpdateBadge {
                            Circle()
                                .fill(TarsierPalette.update)
                                .frame(width: 5.5, height: 5.5)
                        }
                        Text(badge)
                            .font(.system(size: 10, weight: isUpdateBadge ? .semibold : .medium).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(
                        isUpdateBadge
                            ? TarsierPalette.updateText
                            : (isSelected ? Color.primary.opacity(0.75) : Color.secondary)
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        isUpdateBadge
                            ? TarsierPalette.update.opacity(0.16)
                            : Color.primary.opacity(isSelected ? 0.08 : 0.055),
                        in: Capsule()
                    )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? selectedFill : (isHovered ? TarsierPalette.hoverSurface : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? selectedBorder : Color.clear, lineWidth: 0.75)
            )
            .shadow(
                color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.20 : 0.045) : .clear,
                radius: 2.5,
                y: 1
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .onHover { hovering in
            hoveredNav = hovering ? tab : (hoveredNav == tab ? nil : hoveredNav)
        }
    }

    // MARK: - Helpers

    private var uptimeText: String {
        let seconds = monitor.cpu.uptimeSeconds > 0
            ? monitor.cpu.uptimeSeconds
            : ProcessInfo.processInfo.systemUptime
        return UptimeFormat.formatted(seconds)
    }

    private var chipBrief: String {
        let cores = monitor.cpu.resolvedTotalCoreCount
        if cores > 0 {
            return L10n.t("\(monitor.cpu.brandName) · \(cores)核", "\(monitor.cpu.brandName) · \(cores)-Core")
        }
        return monitor.cpu.brandName
    }

    private func navAccent(for tab: MainNavTab) -> Color {
        switch tab {
        case .processes: return TarsierPalette.cpu
        case .performance: return TarsierPalette.memory
        case .connections: return TarsierPalette.connections
        case .fileLocks: return TarsierPalette.disk
        case .storage: return TarsierPalette.disk
        case .uninstaller: return TarsierPalette.danger
        case .history: return TarsierPalette.network
        case .startup: return TarsierPalette.battery
        case .rules: return TarsierPalette.gpu
        case .toolbox: return TarsierPalette.thermal
        case .settings: return Color.secondary
        }
    }

    private func sidebarBadge(for tab: MainNavTab) -> String? {
        switch tab {
        case .processes:
            return monitor.processes.isEmpty ? nil : "\(monitor.processes.count)"
        case .performance:
            return monitor.cpu.temperatureC.map { String(format: "%.0f°C", $0) }
        case .connections:
            return connectionsState.listenPortCount > 0 ? "\(connectionsState.listenPortCount)" : nil
        case .storage:
            if storageState.isScanning {
                return L10n.t("扫描中", "Scanning")
            }
            if let root = storageState.volumes.first(where: \.isRootVolume), root.usedPercentage >= 85 {
                return String(format: "%.0f%%", root.usedPercentage)
            }
            return nil
        case .rules:
            let active = settings.automationRules.filter(\.isEnabled).count
            return active > 0 ? "\(active)" : nil
        case .toolbox:
            let active = toolManager.activeStatefulCount
            return active > 0 ? L10n.t("\(active) 运行中", "\(active) Active") : nil
        case .settings:
            switch updateManager.status {
            case .downloading:
                return L10n.t("下载中", "Downloading")
            case .preparing, .installing:
                return L10n.t("准备中", "Updating")
            case .readyToInstall:
                return L10n.t("待重启", "Restart")
            case .downloaded:
                return L10n.t("已下载", "Downloaded")
            case .updateAvailable, .installFailed:
                return L10n.t("有更新", "Update")
            default:
                return nil
            }
        default:
            return nil
        }
    }
}

/// 顶栏全局活跃状态胶囊集群（独立订阅低频任务态：存储扫描、清洁键盘锁、防休眠、演示模式）
private struct GlobalTopBarStatusCluster: View {
    @ObservedObject var storageState: SystemMonitor.StorageState
    @ObservedObject var toolManager: SystemToolManager
    let activeNav: MainNavTab
    let onOpenStorage: () -> Void
    let onOpenToolbox: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if toolManager.isKeyboardLocked || toolManager.isScreenCleaningBlackoutActive {
                HStack(spacing: 5) {
                    if toolManager.isKeyboardLocked && !toolManager.isScreenCleaningBlackoutActive {
                        Button {
                            toolManager.toggleScreenCleaningBlackout()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "keyboard.badge.ellipsis")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(keyboardPillTitle)
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                Text("·")
                                    .font(.system(size: 10, weight: .bold))
                                    .opacity(0.55)
                                Image(systemName: "display")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(L10n.t("黑屏", "Black"))
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("进入全屏纯黑擦屏模式（保持键盘锁定）", "Enter pure-black screen cleaning mode (keeps keyboard locked)"))
                    } else {
                        Button {
                            toolManager.unlockAllCleaningModes()
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: "display")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(keyboardPillTitle)
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("点击退出黑屏擦屏", "Click to exit black screen cleaning"))
                    }

                    Button {
                        toolManager.unlockAllCleaningModes()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .opacity(0.8)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("点击立即解除清洁锁定", "Click to exit cleaning mode"))
                }
                .foregroundStyle(TarsierPalette.disk)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(TarsierPalette.disk.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(TarsierPalette.disk.opacity(0.35), lineWidth: 0.75)
                )
            }

            if toolManager.isKeepAwakeActive {
                HStack(spacing: 5) {
                    Button(action: onOpenToolbox) {
                        HStack(spacing: 5) {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(keepAwakePillTitle)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        toolManager.stopKeepAwake()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .opacity(0.75)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("停止防休眠", "Stop Keep Awake"))
                }
                .foregroundStyle(TarsierPalette.battery)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(TarsierPalette.battery.opacity(0.13), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(TarsierPalette.battery.opacity(0.32), lineWidth: 0.75)
                )
            }

            if toolManager.isDesktopIconsHidden {
                Button {
                    toolManager.toggleDesktopIconsHidden()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("桌面已隐藏 · 恢复", "Desktop Hidden · Restore"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(TarsierPalette.thermal)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.thermal.opacity(0.13), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(TarsierPalette.thermal.opacity(0.30), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击恢复显示桌面图标", "Click to restore desktop icons"))
            }

            if storageState.isScanning && activeNav != .storage {
                Button(action: onOpenStorage) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                        if let progress = storageState.progress {
                            Text(L10n.t(
                                "存储扫描中 · \(ByteFormat.memory(progress.scannedBytes))",
                                "Scanning · \(ByteFormat.memory(progress.scannedBytes))"
                            ))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.disk)
                        } else {
                            Text(L10n.t("存储扫描中", "Scanning Storage"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(TarsierPalette.disk)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.disk.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(TarsierPalette.disk.opacity(0.28), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击查看存储空间扫描进度", "Click to view Storage scan progress"))
            }
        }
    }

    private var keyboardPillTitle: String {
        if toolManager.isScreenCleaningBlackoutActive && toolManager.isKeyboardLocked {
            if let rem = toolManager.keyboardRemainingSeconds {
                return L10n.t("黑屏锁定 \(formatShortTimer(rem))", "Blackout \(formatShortTimer(rem))")
            }
            return L10n.t("黑屏锁定", "Blackout")
        }
        if toolManager.isScreenCleaningBlackoutActive {
            return L10n.t("黑屏擦屏中", "Black Screen")
        }
        if let rem = toolManager.keyboardRemainingSeconds {
            return L10n.t("键盘已锁 \(formatShortTimer(rem))", "Keys Locked \(formatShortTimer(rem))")
        }
        return L10n.t("键盘已锁", "Keys Locked")
    }

    private var keepAwakePillTitle: String {
        if let rem = toolManager.keepAwakeRemainingSeconds {
            return L10n.t("防休眠 \(formatShortTimer(rem))", "Awake \(formatShortTimer(rem))")
        }
        return L10n.t("防休眠", "Keep Awake")
    }

    private func formatShortTimer(_ totalSeconds: Int) -> String {
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let s = totalSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
