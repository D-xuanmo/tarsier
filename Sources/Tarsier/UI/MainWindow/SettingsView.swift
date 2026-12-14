import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updateManager = AppUpdateManager.shared
    @ObservedObject private var fanHelper = FanHelperManager.shared

    @State private var dbSizeBytes: UInt64 = 0
    @State private var isRepoLinkHovered: Bool = false
    @State private var isReleaseNotesExpanded: Bool = false

    private var refreshOptions: [(label: String, value: Double)] {
        [
            (L10n.t("0.5s 高敏", "0.5s Fast"), 0.5),
            (L10n.t("1.0s 推荐", "1.0s Rec."), 1.0),
            (L10n.t("2.0s 省电", "2.0s Eco"), 2.0),
            (L10n.t("5.0s 极简", "5.0s Min"), 5.0)
        ]
    }

    private var retentionOptions: [(label: String, days: Int)] {
        [
            (L10n.t("3 天", "3 Days"), 3),
            (L10n.t("7 天", "7 Days"), 7),
            (L10n.t("14 天", "14 Days"), 14),
            (L10n.t("30 天", "30 Days"), 30)
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // MARK: - 1. 顶部菜单栏实时显示项（带实时状态栏预览）
                settingsSection(
                    title: L10n.t("顶部菜单栏", "Menu Bar"),
                    subtitle: L10n.t("自定义 macOS 状态栏展示的实时指标，修改后即时生效", "Customize live metrics shown in the macOS menu bar with instant updates"),
                    icon: "menubar.rectangle",
                    accent: TarsierPalette.cpu
                ) {
                    // 实时菜单栏预览条（独立子视图订阅高频指标，避免整页设置表单每秒重绘）
                    SettingsMenuBarLivePreview(monitor: monitor, settings: settings)

                    // 2x5 开关卡片网格
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                        spacing: 10
                    ) {
                        menuBarToggleTile(
                            accent: TarsierPalette.cpuSystem,
                            title: L10n.t("眼睛图标", "Eye Icon"),
                            subtitle: L10n.t("显示或隐藏菜单栏品牌大眼", "Show or hide menu bar eye icon"),
                            isOn: guardedMenuBarBinding(\.showMenuBarIcon)
                        ) { active in
                            TarsierMenuBarIcon(
                                color: active ? TarsierPalette.cpuSystem : .secondary,
                                size: CGSize(width: 15, height: 12)
                            )
                        }
                        menuBarToggleTile(
                            icon: "sparkles",
                            accent: TarsierPalette.memory,
                            title: L10n.t("图标灵动交互", "Eye Animations"),
                            subtitle: L10n.t("悬停追踪、自然眨眼与负载瞳孔", "Hover gaze, blinking & load dilation"),
                            isOn: $settings.animateMenuBarIcon,
                            isDisabled: !settings.showMenuBarIcon
                        )
                        menuBarToggleTile(
                            icon: "waveform.path.ecg",
                            accent: TarsierPalette.cpu,
                            title: L10n.t("CPU 迷你波形", "CPU Sparkline"),
                            subtitle: L10n.t("最近 18 次采样", "Last 18 readings"),
                            isOn: guardedMenuBarBinding(\.showMenuBarSparkline)
                        )
                        menuBarToggleTile(
                            icon: "cpu",
                            accent: TarsierPalette.cpu,
                            title: L10n.t("CPU 利用率", "CPU Usage"),
                            subtitle: L10n.t("实时总百分比读数", "Live total utilization percentage"),
                            isOn: guardedMenuBarBinding(\.showMenuBarCPU)
                        )
                        menuBarToggleTile(
                            icon: "thermometer.medium",
                            accent: TarsierPalette.cpuSystem,
                            title: L10n.t("CPU 温度", "CPU Temperature"),
                            subtitle: L10n.t("处理器实时温度", "Live processor temperature"),
                            isOn: guardedMenuBarBinding(\.showMenuBarTemp)
                        )
                        menuBarToggleTile(
                            icon: "memorychip",
                            accent: TarsierPalette.memory,
                            title: L10n.t("内存已用", "Memory Used"),
                            subtitle: L10n.t("物理内存占用 (GB)", "Physical memory footprint (GB)"),
                            isOn: guardedMenuBarBinding(\.showMenuBarMemory)
                        )
                        menuBarToggleTile(
                            icon: "arrow.down.circle",
                            accent: TarsierPalette.network,
                            title: L10n.t("实时下载网速", "Download Speed"),
                            subtitle: L10n.t("实时网络下载速度", "Live network download throughput"),
                            isOn: guardedMenuBarBinding(\.showMenuBarNetwork)
                        )
                        menuBarToggleTile(
                            icon: TarsierSymbols.batteryLevel,
                            accent: TarsierPalette.battery,
                            title: L10n.t("电池电量", "Battery Level"),
                            subtitle: L10n.t("剩余电量百分比", "Remaining battery percentage"),
                            isOn: guardedMenuBarBinding(\.showMenuBarBattery)
                        )
                        menuBarToggleTile(
                            icon: "bolt.fill",
                            accent: TarsierPalette.battery,
                            title: L10n.t("整机功耗", "System Power"),
                            subtitle: L10n.t("整机实时功耗 (W)", "Whole-machine live power (W)"),
                            isOn: guardedMenuBarBinding(\.showMenuBarPower)
                        )
                        menuBarToggleTile(
                            icon: "fanblades",
                            accent: TarsierPalette.thermal,
                            title: L10n.t("风扇转速", "Fan Speed"),
                            subtitle: L10n.t("双行上下显示实时 RPM", "Stacked dual-line live RPM"),
                            isOn: guardedMenuBarBinding(\.showMenuBarFan)
                        )
                    }
                    .onChangeCompat(of: settings.showMenuBarIcon) { _ in monitor.onMenuBarLayoutChange?() }
                    .onChangeCompat(of: settings.animateMenuBarIcon) { _ in monitor.onMenuBarLayoutChange?() }
                    .onChangeCompat(of: settings.showMenuBarSparkline) { _ in monitor.onMenuBarLayoutChange?() }
                    .onChangeCompat(of: settings.showMenuBarCPU) { _ in monitor.onMenuBarLayoutChange?() }
                    .onChangeCompat(of: settings.showMenuBarTemp) { enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChangeCompat(of: settings.showMenuBarMemory) { _ in monitor.onMenuBarLayoutChange?() }
                    .onChangeCompat(of: settings.showMenuBarNetwork) { enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChangeCompat(of: settings.showMenuBarBattery) { enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChangeCompat(of: settings.showMenuBarPower) { enabled in
                        if enabled { monitor.refreshThermalNow() }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChangeCompat(of: settings.showMenuBarFan) { enabled in
                        if enabled { monitor.refreshThermalNow() }
                        monitor.onMenuBarLayoutChange?()
                    }
                }

                // MARK: - 2. 外观与系统行为
                settingsSection(
                    title: L10n.t("外观与窗口行为", "Appearance & Behavior"),
                    subtitle: L10n.t("调整界面语言、主题外观、Dock 显示策略与开机自启", "Configure language, theme, Dock behavior, and launch at login"),
                    icon: "paintbrush",
                    accent: TarsierPalette.memory
                ) {
                    settingRow(
                        title: L10n.t("界面语言", "Language"),
                        subtitle: L10n.t("切换应用显示语言，修改后立即生效", "Switch app display language with immediate effect")
                    ) {
                        TarsierSegmentedControl(
                            items: AppLanguage.allCases.map { ($0.optionLabel, $0) },
                            selection: settings.language,
                            size: .compact
                        ) { selected in
                            settings.language = selected
                        }
                    }

                    rowDivider

                    settingRow(
                        title: L10n.t("界面外观", "Appearance"),
                        subtitle: L10n.t("切换浅色、深色或自动跟随 macOS 系统外观", "Choose Light, Dark, or match macOS system appearance")
                    ) {
                        TarsierSegmentedControl(
                            items: AppAppearanceMode.allCases.map { ($0.localizedTitle, $0) },
                            selection: settings.appearanceMode,
                            size: .compact
                        ) { selected in
                            settings.appearanceMode = selected
                        }
                    }

                    rowDivider

                    settingRow(
                        title: L10n.t("关闭主窗口后自动隐藏 Dock 图标", "Hide Dock icon when main window closes"),
                        subtitle: L10n.t("保持仅菜单栏常驻，减少视觉干扰与后台内存占用", "Stay in the menu bar only to reduce clutter and memory usage")
                    ) {
                        Toggle("", isOn: $settings.hideDockWhenMainWindowClosed)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    rowDivider

                    settingRow(
                        title: L10n.t("登录 macOS 时自动启动", "Launch at login"),
                        subtitle: L10n.t("开机登录系统后自动启动", "Automatically open Tarsier when you log in to macOS")
                    ) {
                        Toggle("", isOn: $settings.launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                // MARK: - 3. 风扇调速权限（一次授权、永久免密）
                settingsSection(
                    title: L10n.t("风扇调速权限", "Fan Control Privileges"),
                    subtitle: L10n.t("安装独立按需调速助手后，调节转速与退出恢复自动温控均无需再次输入密码", "Install the on-demand helper once so fan adjustments and restoring auto mode never prompt again"),
                    icon: "fanblades",
                    accent: TarsierPalette.thermal
                ) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text(L10n.t("免密风扇调速助手", "Passwordless Fan Helper"))
                                    .font(.system(size: 12.5, weight: .medium))
                                fanHelperStatusBadge
                            }
                            Text(fanHelperStatusSubtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 12)

                        fanHelperActionControls
                    }
                }

                // MARK: - 4. 刷新频率与历史数据
                settingsSection(
                    title: L10n.t("刷新与历史数据", "Refresh & History"),
                    subtitle: L10n.t("调整数据刷新频率与本地历史记录的保留时长", "Configure sampling interval and local history retention"),
                    icon: TarsierSymbols.performanceGauge,
                    accent: TarsierPalette.disk
                ) {
                    settingRow(
                        title: L10n.t("刷新频率", "Refresh Interval"),
                        subtitle: L10n.t("使用电池且仅显示菜单栏时，刷新间隔至少为 2 秒", "On battery, menu bar only mode refreshes at most once every 2 seconds")
                    ) {
                        TarsierSegmentedControl(
                            items: refreshOptions.map { ($0.label, $0.value) },
                            selection: settings.refreshInterval,
                            size: .compact
                        ) { val in
                            settings.refreshInterval = val
                            monitor.restartTimer()
                        }
                    }

                    rowDivider

                    settingRow(
                        title: L10n.t("历史记录保留时长", "History Retention"),
                        subtitle: L10n.t("自动定期记录系统状态，超出周期后自动清理", "Automatically records snapshots locally and prunes older data")
                    ) {
                        TarsierSegmentedControl(
                            items: retentionOptions.map { ($0.label, $0.days) },
                            selection: settings.historyRetentionDays,
                            size: .compact
                        ) { days in
                            settings.historyRetentionDays = days
                        }
                    }

                    rowDivider

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(L10n.t("本地历史数据", "Local History Database"))
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(ByteFormat.memory(dbSizeBytes))
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(TarsierPalette.subtleSurface, in: Capsule())
                            }
                            Text(L10n.t("仅保存在本地设备，可随时定位查看或清空", "Stored locally on this Mac only; reveal or clear anytime"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([monitor.historyStore.dbURL])
                        } label: {
                            Label(L10n.t("定位文件", "Reveal"), systemImage: "folder")
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task {
                                do {
                                    try await monitor.clearHistory()
                                    dbSizeBytes = monitor.historyStore.databaseFileSizeBytes
                                    monitor.showToast(L10n.t("已清空本地历史记录", "Cleared local history database"))
                                } catch {
                                    monitor.showToast(L10n.t("清空历史失败", "Could not clear history") + " · " + error.localizedDescription)
                                }
                            }
                        } label: {
                            Label(L10n.t("清空历史", "Clear History"), systemImage: "trash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(TarsierPalette.danger)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // MARK: - 4. 关于 Tarsier、仓库与版本更新
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        TarsierAppLogoMark(size: 46)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text("Tarsier")
                                    .font(.system(size: 15, weight: .bold))
                                Text(verbatim: "v\(updateManager.currentVersion)")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(TarsierPalette.cpu)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(TarsierPalette.cpu.opacity(0.12), in: Capsule())
                                Text("AGPL-3.0")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(TarsierPalette.subtleSurface, in: Capsule())
                                Text(L10n.t("macOS 原生系统监控", "Native macOS Monitor"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(TarsierPalette.subtleSurface, in: Capsule())
                            }
                            Text(L10n.t(
                                "轻量原生的 macOS 系统监控工具。监控数据仅在本地处理与保存，无广告、无遥测。",
                                "Lightweight native macOS system monitor. All telemetry stays strictly local — no ads, no tracking."
                            ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()
                    }

                    rowDivider

                    // 版本检测更新
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text(L10n.t("版本更新", "Software Updates"))
                                        .font(.system(size: 12.5, weight: .medium))
                                    updateStatusBadge
                                }
                                Text(updateStatusSubtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(updateStatusSubtitleColor)
                                    .lineLimit(2)
                            }

                            Spacer(minLength: 12)

                            updateActionControls
                        }

                        if case .downloading(_, let progress, let received, let total) = updateManager.status {
                            VStack(alignment: .leading, spacing: 5) {
                                if let progress {
                                    ProgressView(value: progress, total: 1.0)
                                        .progressViewStyle(.linear)
                                        .tint(TarsierPalette.update)
                                } else {
                                    ProgressView()
                                        .progressViewStyle(.linear)
                                        .tint(TarsierPalette.update)
                                }
                                HStack {
                                    Text(formatDownloadProgress(received: received, total: total, progress: progress))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                            }
                        }

                        if let release = updateManager.availableRelease {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(release.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                    if let publishedAt = release.publishedAt {
                                        Text("· \(publishedAt.formatted(.dateTime.year().month().day().locale(settings.locale)))")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        updateManager.openReleasePage(for: release)
                                    } label: {
                                        Text(L10n.t("查看发布说明 →", "Release Notes →"))
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(TarsierPalette.cpu)
                                    }
                                    .buttonStyle(.plain)
                                }

                                let cleanedNotes = ReleaseNotesFormatter.cleanedMarkdown(from: release.notes)
                                if !cleanedNotes.isEmpty {
                                    let totalBlocks = ReleaseNotesFormatter.parseBlocks(from: cleanedNotes).count
                                    let previewLimit = 4

                                    ReleaseNotesMarkdownView(
                                        markdown: cleanedNotes,
                                        compact: true,
                                        maxBlocks: isReleaseNotesExpanded ? nil : previewLimit
                                    )
                                    .padding(.top, 2)

                                    if totalBlocks > previewLimit {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.18)) {
                                                isReleaseNotesExpanded.toggle()
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(isReleaseNotesExpanded
                                                    ? L10n.t("收起更新内容", "Show Less")
                                                    : L10n.t("展开全部更新内容（共 \(totalBlocks) 项）", "Show All (\(totalBlocks) items)")
                                                )
                                                Image(systemName: isReleaseNotesExpanded ? "chevron.up" : "chevron.down")
                                                    .font(.system(size: 9, weight: .semibold))
                                            }
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(TarsierPalette.accent)
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.top, 2)
                                    }
                                }
                            }
                            .padding(10)
                            .background(
                                TarsierPalette.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(TarsierPalette.update.opacity(0.32), lineWidth: 0.75)
                            )
                        }
                    }

                    rowDivider

                    settingRow(
                        title: L10n.t("启动时自动检查更新", "Check for updates automatically"),
                        subtitle: L10n.t("仅请求 GitHub Releases 公开接口比对版本号，不上传任何本地数据", "Queries GitHub Releases API to compare versions; no local data is ever sent")
                    ) {
                        Toggle("", isOn: $settings.autoCheckUpdates)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    rowDivider

                    // GitHub 开源仓库地址
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                GitHubMarkIcon(size: 13)
                                    .foregroundStyle(.primary)
                                Text(L10n.t("开源仓库", "Source Repository"))
                                    .font(.system(size: 12.5, weight: .medium))
                            }
                            Button {
                                TarsierLinks.openRepository()
                            } label: {
                                Text(TarsierLinks.repositoryURLString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(TarsierPalette.cpu)
                                    .underline(isRepoLinkHovered)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                isRepoLinkHovered = hovering
                            }
                        }

                        Spacer(minLength: 12)

                        copyButton(
                            L10n.t("复制地址", "Copy URL"),
                            text: TarsierLinks.repositoryURLString,
                            confirmation: L10n.t("已复制 GitHub 仓库地址", "Copied GitHub repository URL")
                        )

                        TarsierActionButton(L10n.t("打开仓库", "Open GitHub"), systemImage: "arrow.up.right.square", variant: .secondary, size: .compact) {
                            TarsierLinks.openRepository()
                        }
                    }

                    rowDivider

                    let qqGroupNumber = "1139958176"
                    settingRow(title: L10n.t("QQ 群", "QQ Group"), subtitle: qqGroupNumber) {
                        copyButton(
                            L10n.t("复制群号", "Copy Group ID"),
                            text: qqGroupNumber,
                            confirmation: L10n.t("已复制群号", "Group ID copied")
                        )
                    }
                }
                .padding(16)
                .tarsierGlassCard(cornerRadius: 12)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear {
            dbSizeBytes = monitor.historyStore.databaseFileSizeBytes
            fanHelper.refreshStatus()
        }
    }

    // MARK: - Fan Helper Status Views

    @ViewBuilder
    private var fanHelperStatusBadge: some View {
        switch fanHelper.status {
        case .installed:
            HStack(spacing: 4) {
                Circle()
                    .fill(TarsierPalette.battery)
                    .frame(width: 6, height: 6)
                Text(L10n.t("已授权免密", "Authorized"))
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(TarsierPalette.battery)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(TarsierPalette.battery.opacity(0.13), in: Capsule())

        case .notInstalled:
            Text(L10n.t("未授权", "Not Installed"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.subtleSurface, in: Capsule())

        case .needsUpdate:
            Text(L10n.t("可更新", "Update Needed"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.warningPillFill, in: Capsule())

        case .needsRepair:
            Text(L10n.t("需重新授权", "Needs Repair"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.warningPillFill, in: Capsule())
        }
    }

    private var fanHelperStatusSubtitle: String {
        switch fanHelper.status {
        case .installed:
            return L10n.t(
                "已就绪（按需唤醒，空闲自动退出，无后台常驻开销）；仅允许在硬件安全转速区间内写入 AppleSMC。",
                "Active (on-demand launchd helper, exits when idle with zero background usage). Strictly limited to hardware-safe AppleSMC fan writes."
            )
        case .notInstalled:
            return L10n.t(
                "尚未安装，首次调节风扇时会自动提示授权一次，也可直接点击右侧预先授权。",
                "Not installed yet. You will be prompted once on your first fan adjustment, or you can authorize now."
            )
        case .needsUpdate:
            return L10n.t(
                "检测到新版调速助手，建议更新以获得完整兼容支持。",
                "A newer fan control helper is bundled. Update to stay compatible."
            )
        case .needsRepair:
            return L10n.t(
                "后台调速服务当前未响应（可能被系统登录项禁用或未加载），请重新授权修复或移除。",
                "The background helper is not responding (it may be disabled in System Settings → Login Items). Repair or remove it."
            )
        }
    }

    @ViewBuilder
    private var fanHelperActionControls: some View {
        if fanHelper.isBusy {
            statusProgressPill(L10n.t("处理中...", "Working..."))
        } else {
            switch fanHelper.status {
            case .notInstalled:
                TarsierActionButton(
                    L10n.t("授权免密调速", "Enable Passwordless"),
                    systemImage: "checkmark.shield",
                    variant: .primary(accent: TarsierPalette.accentSolid),
                    size: .compact
                ) {
                    fanHelper.installOrRepair { msg in monitor.showToast(msg) }
                }

            case .installed:
                revokeFanHelperButton

            case .needsUpdate:
                HStack(spacing: 6) {
                    revokeFanHelperButton
                    TarsierActionButton(
                        L10n.t("更新助手", "Update"),
                        systemImage: "arrow.clockwise",
                        variant: .primary(accent: TarsierPalette.accentSolid),
                        size: .compact
                    ) {
                        fanHelper.installOrRepair { msg in monitor.showToast(msg) }
                    }
                }

            case .needsRepair:
                HStack(spacing: 6) {
                    revokeFanHelperButton
                    TarsierActionButton(
                        L10n.t("重新授权", "Repair"),
                        systemImage: "wrench.and.screwdriver",
                        variant: .primary(accent: TarsierPalette.accentSolid),
                        size: .compact
                    ) {
                        fanHelper.installOrRepair { msg in monitor.showToast(msg) }
                    }
                }
            }
        }
    }

    private var revokeFanHelperButton: some View {
        Button {
            fanHelper.uninstall { msg in monitor.showToast(msg) }
        } label: {
            Label(L10n.t("撤销并移除", "Revoke & Remove"), systemImage: "trash")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(TarsierPalette.danger)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Update Status Views

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updateManager.status {
        case .updateAvailable(let release, _):
            HStack(spacing: 4) {
                Circle()
                    .fill(TarsierPalette.update)
                    .frame(width: 6, height: 6)
                Text(verbatim: L10n.t("发现新版本 v\(release.version)", "New v\(release.version)"))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(TarsierPalette.updateText)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(TarsierPalette.update.opacity(0.16), in: Capsule())

        case .downloading(let release, let progress, _, _):
            let pctText = progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
            Text(verbatim: L10n.t("下载 v\(release.version)\(pctText)", "Downloading v\(release.version)\(pctText)"))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(TarsierPalette.updateText)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.update.opacity(0.16), in: Capsule())

        case .preparing:
            Text(L10n.t("正在校验解压", "Preparing"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.updateText)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.update.opacity(0.16), in: Capsule())

        case .readyToInstall(let staged):
            HStack(spacing: 4) {
                Circle()
                    .fill(TarsierPalette.update)
                    .frame(width: 6, height: 6)
                Text(verbatim: L10n.t("v\(staged.release.version) 已就绪", "v\(staged.release.version) Ready"))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(TarsierPalette.updateText)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(TarsierPalette.update.opacity(0.18), in: Capsule())

        case .installing:
            Text(L10n.t("正在重启更新", "Restarting"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.updateText)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.update.opacity(0.16), in: Capsule())

        case .upToDate:
            Text(L10n.t("已是最新", "Up to Date"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.network)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.network.opacity(0.12), in: Capsule())

        case .failed:
            Text(L10n.t("检测失败", "Check Failed"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.warningPillFill, in: Capsule())

        case .installFailed:
            Text(L10n.t("更新失败", "Update Failed"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.warningPillFill, in: Capsule())

        case .idle, .checking:
            EmptyView()
        }
    }

    private var updateStatusSubtitle: String {
        switch updateManager.status {
        case .idle:
            if let last = updateManager.lastCheckedAt {
                let lastStr = last.formatted(.dateTime.year().month().day().hour().minute().locale(settings.locale))
                return L10n.t(
                    "当前版本 v\(updateManager.currentVersion) · 上次检测 \(lastStr)",
                    "Current v\(updateManager.currentVersion) · Last checked \(lastStr)"
                )
            }
            return L10n.t(
                "当前版本 v\(updateManager.currentVersion) · 点击右侧按钮从 GitHub 检测新版本",
                "Current v\(updateManager.currentVersion) · Check GitHub for new releases"
            )
        case .checking:
            return L10n.t("正在连接 GitHub 检测最新版本...", "Connecting to GitHub to check for updates...")
        case .upToDate(let latest, let checkedAt, let note):
            let timeStr = checkedAt.formatted(.dateTime.hour().minute().locale(settings.locale))
            if let note {
                return L10n.t(
                    "当前 v\(updateManager.currentVersion)（\(note.localizedText)）· 检测于 \(timeStr)",
                    "Current v\(updateManager.currentVersion) (\(note.localizedText)) · Checked at \(timeStr)"
                )
            }
            return L10n.t(
                "当前 v\(updateManager.currentVersion) 已是最新版本（最新 v\(latest)）· 检测于 \(timeStr)",
                "Current v\(updateManager.currentVersion) is up to date (latest v\(latest)) · Checked at \(timeStr)"
            )
        case .updateAvailable(let release, let checkedAt):
            let timeStr = checkedAt.formatted(.dateTime.hour().minute().locale(settings.locale))
            return L10n.t(
                "当前 v\(updateManager.currentVersion) → 最新 v\(release.version) · 检测于 \(timeStr)",
                "Current v\(updateManager.currentVersion) → Latest v\(release.version) · Checked at \(timeStr)"
            )
        case .downloading(let release, _, _, _):
            return L10n.t(
                "正在自动下载 v\(release.version) 更新包，完成后将弹出确认重启框",
                "Downloading v\(release.version) automatically — a restart confirmation will appear when ready"
            )
        case .preparing(let release):
            return L10n.t(
                "正在校验 SHA256 并解压 v\(release.version) 应用包...",
                "Verifying SHA256 and extracting v\(release.version)..."
            )
        case .readyToInstall(let staged):
            return L10n.t(
                "新版本 v\(staged.release.version) 已下载完成，点击右侧按钮确认并重启应用",
                "v\(staged.release.version) is downloaded and verified — click to restart and apply"
            )
        case .installing(let release):
            return L10n.t(
                "正在替换应用并重启至 v\(release.version)...",
                "Replacing app and restarting into v\(release.version)..."
            )
        case .failed(let error, _), .installFailed(_, let error):
            return error.localizedMessage
        }
    }

    private var updateStatusSubtitleColor: Color {
        switch updateManager.status {
        case .failed, .installFailed: return TarsierPalette.warning
        default: return .secondary
        }
    }

    private func formatDownloadProgress(received: Int64, total: Int64?, progress: Double?) -> String {
        let receivedStr = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if let total, total > 0 {
            let totalStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            if let progress {
                let pct = Int((progress * 100).rounded())
                return "\(receivedStr) / \(totalStr) · \(pct)%"
            }
            return "\(receivedStr) / \(totalStr)"
        }
        return L10n.t("已下载 \(receivedStr)", "Downloaded \(receivedStr)")
    }

    @ViewBuilder
    private var updateActionControls: some View {
        switch updateManager.status {
        case .checking:
            statusProgressPill(L10n.t("检测中...", "Checking..."))

        case .downloading:
            TarsierActionButton(
                L10n.t("取消下载", "Cancel"),
                systemImage: "xmark",
                variant: .secondary,
                size: .compact
            ) {
                updateManager.cancelDownload()
            }

        case .preparing:
            statusProgressPill(L10n.t("准备中...", "Preparing..."))

        case .installing:
            statusProgressPill(L10n.t("重启中...", "Restarting..."))

        case .readyToInstall:
            TarsierActionButton(
                L10n.t("立即重启更新", "Restart & Update"),
                systemImage: "arrow.clockwise.circle.fill",
                variant: .primary(accent: TarsierPalette.accentSolid),
                size: .compact
            ) {
                updateManager.presentRestartConfirmation()
            }

        case .updateAvailable(let release, _):
            HStack(spacing: 6) {
                TarsierIconButton(systemImage: "arrow.clockwise", size: 26) {
                    updateManager.checkForUpdates(userInitiated: true)
                }
                .help(L10n.t("重新检查更新", "Check Again"))

                if release.supportsInAppUpdate {
                    TarsierActionButton(
                        L10n.t("立即更新", "Update Now"),
                        systemImage: "arrow.down.circle.fill",
                        variant: .primary(accent: TarsierPalette.accentSolid),
                        size: .compact
                    ) {
                        updateManager.startUpdate(for: release)
                    }
                } else {
                    TarsierActionButton(
                        L10n.t("查看发布页", "View Release"),
                        systemImage: "arrow.up.right.square",
                        variant: .secondary,
                        size: .compact
                    ) {
                        updateManager.openReleasePage(for: release)
                    }
                }
            }

        case .installFailed(let release, _):
            HStack(spacing: 6) {
                TarsierActionButton(
                    L10n.t("手动下载", "Manual"),
                    systemImage: "arrow.up.right.square",
                    variant: .secondary,
                    size: .compact
                ) {
                    updateManager.openDownload(for: release)
                }

                if release.supportsInAppUpdate {
                    TarsierActionButton(
                        L10n.t("重试更新", "Retry"),
                        systemImage: "arrow.clockwise",
                        variant: .primary(accent: TarsierPalette.accentSolid),
                        size: .compact
                    ) {
                        updateManager.startUpdate(for: release)
                    }
                }
            }

        default:
            TarsierActionButton(
                L10n.t("检查更新", "Check for Updates"),
                systemImage: "arrow.triangle.2.circlepath",
                variant: .secondary,
                size: .compact
            ) {
                updateManager.checkForUpdates(userInitiated: true)
            }
        }
    }

    private func statusProgressPill(_ title: String) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
        )
    }

    // MARK: - Reusable Setting Components

    private func settingsSection<Content: View>(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(accent.opacity(0.13))
                        .frame(width: 26, height: 26)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            content()
        }
        .padding(16)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func guardedMenuBarBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                if !newValue && settings[keyPath: keyPath] {
                    let hasTemp = monitor.cpu.temperatureC != nil
                    let hasBattery = monitor.battery.isPresent
                    let hasPower = monitor.thermal.effectiveSystemPowerWatts != nil
                    let hasFans = monitor.thermal.hasFans
                    let icon = (keyPath == \.showMenuBarIcon) ? false : settings.showMenuBarIcon
                    let spark = (keyPath == \.showMenuBarSparkline) ? false : settings.showMenuBarSparkline
                    let cpu = (keyPath == \.showMenuBarCPU) ? false : settings.showMenuBarCPU
                    let temp = ((keyPath == \.showMenuBarTemp) ? false : settings.showMenuBarTemp) && hasTemp
                    let mem = (keyPath == \.showMenuBarMemory) ? false : settings.showMenuBarMemory
                    let net = (keyPath == \.showMenuBarNetwork) ? false : settings.showMenuBarNetwork
                    let bat = ((keyPath == \.showMenuBarBattery) ? false : settings.showMenuBarBattery) && hasBattery
                    let power = ((keyPath == \.showMenuBarPower) ? false : settings.showMenuBarPower) && hasPower
                    let fan = ((keyPath == \.showMenuBarFan) ? false : settings.showMenuBarFan) && hasFans
                    if !(icon || spark || cpu || temp || mem || net || bat || power || fan) {
                        monitor.showToast(L10n.t("菜单栏至少需保留一项可见内容", "Keep at least one visible item in the menu bar"))
                        return
                    }
                }
                settings[keyPath: keyPath] = newValue
            }
        )
    }

    private func menuBarToggleTile(
        icon: String,
        accent: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false
    ) -> some View {
        menuBarToggleTile(
            accent: accent,
            title: title,
            subtitle: subtitle,
            isOn: isOn,
            isDisabled: isDisabled
        ) { active in
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? accent : .secondary)
        }
    }

    private func menuBarToggleTile<IconContent: View>(
        accent: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false,
        @ViewBuilder iconView: (Bool) -> IconContent
    ) -> some View {
        let active = isOn.wrappedValue && !isDisabled
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? accent.opacity(0.14) : TarsierPalette.controlSurface)
                    .frame(width: 28, height: 28)
                iconView(active)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            active ? accent.opacity(colorScheme == .dark ? 0.08 : 0.045) : TarsierPalette.subtleSurface,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(active ? accent.opacity(0.24) : Color.clear, lineWidth: 0.75)
        )
        .opacity(isDisabled ? 0.52 : 1.0)
        .disabled(isDisabled)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isDisabled else { return }
            isOn.wrappedValue.toggle()
        }
    }

    private func copyButton(_ title: String, text: String, confirmation: String) -> some View {
        TarsierActionButton(title, systemImage: "doc.on.doc", size: .compact) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let copied = pasteboard.setString(text, forType: .string)
            monitor.showToast(copied ? confirmation : L10n.t("复制失败", "Copy failed"))
        }
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            control()
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(TarsierPalette.hairline)
            .frame(height: 1)
    }
}

private struct SettingsMenuBarLivePreview: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings: AppSettings
    @StateObject private var eyeAnimator = TarsierEyeAnimator(isInteractivePreview: true)
    @State private var previewPeekTask: Task<Void, Never>?

    private var shouldShowPreviewIcon: Bool {
        settings.effectiveShowMenuBarIcon(hasTemperature: true, hasBattery: true, hasFans: true, hasPower: true)
    }

    private var isAlertState: Bool {
        MenuBarStatus.isAlert(monitor.cpu)
    }

    private var previewReadings: MenuBarReadings {
        let previewFans: [FanSensorMetrics] = monitor.thermal.hasFans
            ? monitor.thermal.fans
            : [
                FanSensorMetrics(index: 0, currentRPM: 1850),
                FanSensorMetrics(index: 1, currentRPM: 1920)
            ]
        return MenuBarReadings(
            showIcon: shouldShowPreviewIcon,
            sparkline: settings.showMenuBarSparkline ? Array(monitor.cpuHistory.suffix(18)) : nil,
            cpu: settings.showMenuBarCPU ? MenuBarMetricFormat.cpu(monitor.cpu.totalUsage) : nil,
            temperature: settings.showMenuBarTemp ? MenuBarTemperatureView(celsius: monitor.cpu.temperatureC ?? 46) : nil,
            memory: settings.showMenuBarMemory ? MenuBarMetricFormat.memory(monitor.memory.usedBytes) : nil,
            network: settings.showMenuBarNetwork ? MenuBarMetricFormat.network(monitor.network.downBytesPerSec) : nil,
            battery: settings.showMenuBarBattery ? MenuBarMetricFormat.battery(monitor.battery.isPresent ? monitor.battery.percentage : 100) : nil,
            batterySymbol: settings.showMenuBarBattery
                ? TarsierSymbols.batterySymbol(
                    percentage: monitor.battery.isPresent ? monitor.battery.percentage : 100,
                    isCharging: monitor.battery.isPresent ? monitor.battery.isCharging : false
                )
                : nil,
            power: settings.showMenuBarPower ? MenuBarMetricFormat.power(monitor.thermal.effectiveSystemPowerWatts ?? 12.4) : nil,
            fans: settings.showMenuBarFan ? previewFans : []
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("实时预览", "Live Preview"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(
                    shouldShowPreviewIcon && settings.animateMenuBarIcon
                        ? L10n.t("悬停或点击预览体验眼睛交互 · 左键状态栏展开浮窗", "Hover or click preview to test eyes · Left-click status bar for popover")
                        : L10n.t("点击状态栏图标展开浮窗 · 右键打开快捷菜单", "Left-click for popover · Right-click for quick menu")
                )
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            HStack {
                Spacer()
                HStack(spacing: MenuBarLayout.iconToLabelSpacing) {
                    if shouldShowPreviewIcon {
                        TarsierMenuBarIcon(pose: eyeAnimator.pose)
                    }

                    if previewReadings.hasMetrics {
                        MenuBarStatusLabelView(readings: previewReadings)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    TarsierPalette.cardBackground,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 3, y: 1)
                .onContinuousHover(coordinateSpace: .local) { phase in
                    guard shouldShowPreviewIcon, settings.animateMenuBarIcon else { return }
                    switch phase {
                    case .active(let location):
                        // 眼睛位于胶囊左侧内边距 10pt 起，中心 X = 10 + iconWidth / 2
                        let eyeCenterX = 10.0 + MenuBarLayout.iconSize.width * 0.5
                        let nx = (location.x - eyeCenterX) / 28.0
                        let ny = (location.y - 12.5) / 13.0
                        eyeAnimator.updateHover(normalizedX: nx, normalizedY: ny)
                    case .ended:
                        eyeAnimator.endHover()
                    }
                }
                .onTapGesture {
                    guard shouldShowPreviewIcon, settings.animateMenuBarIcon else { return }
                    previewPeekTask?.cancel()
                    eyeAnimator.endHover()
                    eyeAnimator.setPopoverOpen(true)
                    previewPeekTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        guard !Task.isCancelled else { return }
                        eyeAnimator.setPopoverOpen(false)
                    }
                }
                Spacer()
            }
            .padding(.vertical, 10)
            .background(
                TarsierPalette.subtleSurface,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
        .onAppear {
            syncPreviewEye()
        }
        .onDisappear {
            previewPeekTask?.cancel()
            previewPeekTask = nil
            eyeAnimator.stop()
        }
        .onChangeCompat(of: settings.showMenuBarIcon) { _ in syncPreviewEye() }
        .onChangeCompat(of: settings.animateMenuBarIcon) { _ in syncPreviewEye() }
        .onChangeCompat(of: monitor.cpu.totalUsage) { _ in syncPreviewEye() }
        .onChangeCompat(of: isAlertState) { _ in syncPreviewEye() }
    }

    private func syncPreviewEye() {
        eyeAnimator.setActive(
            visible: shouldShowPreviewIcon,
            animationsEnabled: settings.animateMenuBarIcon
        )
        eyeAnimator.updateMetrics(cpuUsage: monitor.cpu.totalUsage, isAlert: isAlertState)
    }
}
