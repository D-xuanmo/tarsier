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
                // 统一顶栏（与左侧交通灯等高对齐）
                HStack(spacing: 10) {
                    Text(navigation.activeNav.localizedTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer()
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
                    case .history:
                        HistoryView(monitor: monitor)
                    case .startup:
                        StartupView(monitor: monitor)
                    case .rules:
                        RulesView(monitor: monitor, settings: settings)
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
            NavSection(id: "inspect", title: L10n.t("系统排查", "DIAGNOSTICS"), tabs: [.connections, .fileLocks, .startup, .rules]),
            NavSection(id: "prefs", title: L10n.t("偏好", "PREFERENCES"), tabs: [.settings])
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
        case .history: return TarsierPalette.network
        case .startup: return TarsierPalette.battery
        case .rules: return TarsierPalette.gpu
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
        case .rules:
            let active = settings.automationRules.filter(\.isEnabled).count
            return active > 0 ? "\(active)" : nil
        case .settings:
            switch updateManager.status {
            case .downloading:
                return L10n.t("下载中", "Downloading")
            case .preparing, .installing:
                return L10n.t("准备中", "Updating")
            case .readyToInstall:
                return L10n.t("待重启", "Restart")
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
