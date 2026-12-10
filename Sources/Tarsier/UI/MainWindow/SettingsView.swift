import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var monitor: SystemMonitor
    @Bindable var settings: AppSettings
    private let updateManager = AppUpdateManager.shared

    @State private var dbSizeBytes: UInt64 = 0
    @State private var isRepoLinkHovered: Bool = false

    private let refreshOptions: [(label: String, value: Double)] = [
        ("0.5s 高敏", 0.5),
        ("1.0s 推荐", 1.0),
        ("2.0s 省电", 2.0),
        ("5.0s 极简", 5.0)
    ]

    private let retentionOptions: [(label: String, days: Int)] = [
        ("3 天", 3),
        ("7 天", 7),
        ("14 天", 14),
        ("30 天", 30)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // MARK: - 1. 顶部菜单栏实时显示项（带实时状态栏预览）
                settingsSection(
                    title: "顶部菜单栏",
                    subtitle: "自定义 macOS 状态栏展示的实时指标，修改后即时生效",
                    icon: "menubar.rectangle",
                    accent: TarsierPalette.cpu
                ) {
                    // 实时菜单栏预览条
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("实时预览")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("点击状态栏图标展开浮窗 · 右键打开快捷菜单")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }

                        HStack {
                            Spacer()
                            HStack(spacing: 7) {
                                TarsierMenuBarIcon(
                                    isAlert: monitor.cpu.totalUsage >= 85.0 || (monitor.cpu.temperatureC ?? 0) >= 82.0
                                )

                                if settings.showMenuBarSparkline {
                                    SmoothWaveChart(
                                        primary: Array(monitor.cpuHistory.suffix(18)),
                                        primaryColor: .primary,
                                        maxValue: 100,
                                        lineWidth: 1.25
                                    )
                                    .frame(width: 24, height: 12)
                                }

                                if settings.showMenuBarCPU {
                                    Text(String(format: "%.0f%%", monitor.cpu.totalUsage))
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                }

                                if settings.showMenuBarTemp {
                                    let temp = monitor.cpu.temperatureC ?? 46
                                    Text(String(format: "%.0f°C", temp))
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(temp >= 82 ? .red : (temp >= 68 ? .orange : .secondary))
                                }

                                if settings.showMenuBarMemory {
                                    Text(ByteFormat.memoryCompact(monitor.memory.usedBytes))
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                if settings.showMenuBarNetwork {
                                    Text("↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                }

                                if settings.showMenuBarBattery {
                                    Text("\(monitor.battery.isPresent ? monitor.battery.percentage : 100)%")
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                TarsierPalette.cardBackground,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                            )
                            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 3, y: 1)
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .background(
                            TarsierPalette.subtleSurface,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }

                    // 2x3 开关卡片网格
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                        spacing: 10
                    ) {
                        menuBarToggleTile(
                            icon: "waveform.path.ecg",
                            accent: TarsierPalette.cpu,
                            title: "CPU 迷你波形",
                            subtitle: "最近 18 秒趋势曲线",
                            isOn: $settings.showMenuBarSparkline
                        )
                        menuBarToggleTile(
                            icon: "cpu",
                            accent: TarsierPalette.cpu,
                            title: "CPU 利用率",
                            subtitle: "实时总百分比读数",
                            isOn: $settings.showMenuBarCPU
                        )
                        menuBarToggleTile(
                            icon: "thermometer.medium",
                            accent: TarsierPalette.cpuSystem,
                            title: "CPU 温度",
                            subtitle: "处理器实时温度",
                            isOn: $settings.showMenuBarTemp
                        )
                        menuBarToggleTile(
                            icon: "memorychip",
                            accent: TarsierPalette.memory,
                            title: "内存已用",
                            subtitle: "物理内存占用 (GB)",
                            isOn: $settings.showMenuBarMemory
                        )
                        menuBarToggleTile(
                            icon: "arrow.down.circle",
                            accent: TarsierPalette.network,
                            title: "实时下载网速",
                            subtitle: "实时网络下载速度",
                            isOn: $settings.showMenuBarNetwork
                        )
                        menuBarToggleTile(
                            icon: "battery.75percent",
                            accent: TarsierPalette.battery,
                            title: "电池电量",
                            subtitle: "剩余电量百分比",
                            isOn: $settings.showMenuBarBattery
                        )
                    }
                    .onChange(of: settings.showMenuBarSparkline) { _, _ in monitor.onMenuBarLayoutChange?() }
                    .onChange(of: settings.showMenuBarCPU) { _, _ in monitor.onMenuBarLayoutChange?() }
                    .onChange(of: settings.showMenuBarTemp) { _, enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChange(of: settings.showMenuBarMemory) { _, _ in monitor.onMenuBarLayoutChange?() }
                    .onChange(of: settings.showMenuBarNetwork) { _, enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                    .onChange(of: settings.showMenuBarBattery) { _, enabled in
                        if enabled { monitor.sampleNow(forceAll: true) }
                        monitor.onMenuBarLayoutChange?()
                    }
                }

                // MARK: - 2. 外观与系统行为
                settingsSection(
                    title: "外观与窗口行为",
                    subtitle: "调整界面主题、Dock 显示策略与开机自启",
                    icon: "paintbrush",
                    accent: TarsierPalette.memory
                ) {
                    settingRow(
                        title: "界面外观",
                        subtitle: "切换浅色、深色或自动跟随 macOS 系统外观"
                    ) {
                        TarsierSegmentedControl(
                            items: AppAppearanceMode.allCases.map { ($0.rawValue, $0) },
                            selection: settings.appearanceMode,
                            size: .compact
                        ) { selected in
                            settings.appearanceMode = selected
                        }
                    }

                    rowDivider

                    settingRow(
                        title: "关闭主窗口后自动隐藏 Dock 图标",
                        subtitle: "保持仅菜单栏常驻，减少视觉干扰与后台内存占用"
                    ) {
                        Toggle("", isOn: $settings.hideDockWhenMainWindowClosed)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    rowDivider

                    settingRow(
                        title: "登录 macOS 时自动启动",
                        subtitle: "开机登录系统后自动启动"
                    ) {
                        Toggle("", isOn: $settings.launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                // MARK: - 3. 刷新频率与历史数据
                settingsSection(
                    title: "刷新与历史数据",
                    subtitle: "调整数据刷新频率与本地历史记录的保留时长",
                    icon: "gauge.with.dots.needle.67percent",
                    accent: TarsierPalette.disk
                ) {
                    settingRow(
                        title: "刷新频率",
                        subtitle: "控制实时图表与菜单栏数据的更新间隔"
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
                        title: "历史记录保留时长",
                        subtitle: "自动定期记录系统状态，超出周期后自动清理"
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
                                Text("本地历史数据")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(ByteFormat.memory(dbSizeBytes))
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(TarsierPalette.subtleSurface, in: Capsule())
                            }
                            Text("仅保存在本地设备，可随时定位查看或清空")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([monitor.historyStore.dbURL])
                        } label: {
                            Label("定位文件", systemImage: "folder")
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
                            monitor.historyStore.clearAll()
                            monitor.historySamples = []
                            dbSizeBytes = 0
                            monitor.showToast("已清空本地历史记录")
                        } label: {
                            Label("清空历史", systemImage: "trash")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.red.opacity(0.22), lineWidth: 0.75)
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
                                Text("macOS 原生系统监控")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(TarsierPalette.subtleSurface, in: Capsule())
                            }
                            Text("轻量原生的 macOS 系统监控工具。监控数据仅在本地处理与保存，无广告、无遥测。")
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
                                    Text("版本更新")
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

                        if case .updateAvailable(let release, _) = updateManager.status {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(release.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                    if let publishedAt = release.publishedAt {
                                        Text("· \(publishedAt.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        updateManager.openReleasePage(for: release)
                                    } label: {
                                        Text("查看发布说明 →")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(TarsierPalette.cpu)
                                    }
                                    .buttonStyle(.plain)
                                }

                                if !release.notes.isEmpty {
                                    Text(release.notes)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(5)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(10)
                            .background(
                                TarsierPalette.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(TarsierPalette.network.opacity(0.25), lineWidth: 0.75)
                            )
                        }
                    }

                    rowDivider

                    settingRow(
                        title: "启动时自动检查更新",
                        subtitle: "仅请求 GitHub Releases 公开接口比对版本号，不上传任何本地数据"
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
                                Text("开源仓库")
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

                        TarsierActionButton("复制地址", systemImage: "doc.on.doc", variant: .secondary, size: .compact) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(TarsierLinks.repositoryURLString, forType: .string)
                            monitor.showToast("已复制 GitHub 仓库地址")
                        }

                        TarsierActionButton("打开仓库", systemImage: "arrow.up.right.square", variant: .secondary, size: .compact) {
                            TarsierLinks.openRepository()
                        }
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
        }
    }

    // MARK: - Update Status Views

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updateManager.status {
        case .updateAvailable(let release, _):
            Text(verbatim: "发现新版本 v\(release.version)")
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(TarsierPalette.network)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.network.opacity(0.14), in: Capsule())
        case .upToDate:
            Text("已是最新")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(TarsierPalette.network)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(TarsierPalette.network.opacity(0.12), in: Capsule())
        case .failed:
            Text("检测失败")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(Color.orange.opacity(0.14), in: Capsule())
        case .idle, .checking:
            EmptyView()
        }
    }

    private var updateStatusSubtitle: String {
        switch updateManager.status {
        case .idle:
            if let last = updateManager.lastCheckedAt {
                return "当前版本 v\(updateManager.currentVersion) · 上次检测 \(last.formatted(date: .abbreviated, time: .shortened))"
            }
            return "当前版本 v\(updateManager.currentVersion) · 点击右侧按钮从 GitHub 检测新版本"
        case .checking:
            return "正在连接 GitHub 检测最新版本..."
        case .upToDate(let latest, let checkedAt, let note):
            let timeStr = checkedAt.formatted(date: .omitted, time: .shortened)
            if let note, !note.isEmpty {
                return "当前 v\(updateManager.currentVersion)（\(note)）· 检测于 \(timeStr)"
            }
            return "当前 v\(updateManager.currentVersion) 已是最新版本（最新 v\(latest)）· 检测于 \(timeStr)"
        case .updateAvailable(let release, let checkedAt):
            let timeStr = checkedAt.formatted(date: .omitted, time: .shortened)
            return "当前 v\(updateManager.currentVersion) → 最新 v\(release.version) · 检测于 \(timeStr)"
        case .failed(let message, _):
            return message
        }
    }

    private var updateStatusSubtitleColor: Color {
        switch updateManager.status {
        case .failed: return .orange
        default: return .secondary
        }
    }

    @ViewBuilder
    private var updateActionControls: some View {
        switch updateManager.status {
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("检测中...")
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

        case .updateAvailable(let release, _):
            HStack(spacing: 6) {
                TarsierIconButton(systemImage: "arrow.clockwise", size: 26) {
                    updateManager.checkForUpdates(userInitiated: true)
                }
                .help("重新检查更新")

                TarsierActionButton(
                    "前往下载",
                    systemImage: "arrow.down.circle",
                    variant: .primary(accent: TarsierPalette.network),
                    size: .compact
                ) {
                    updateManager.openDownload(for: release)
                }
            }

        default:
            TarsierActionButton(
                "检查更新",
                systemImage: "arrow.triangle.2.circlepath",
                variant: .secondary,
                size: .compact
            ) {
                updateManager.checkForUpdates(userInitiated: true)
            }
        }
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

    private func menuBarToggleTile(
        icon: String,
        accent: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn.wrappedValue ? accent.opacity(0.14) : TarsierPalette.controlSurface)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? accent : .secondary)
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
            isOn.wrappedValue ? accent.opacity(colorScheme == .dark ? 0.08 : 0.045) : TarsierPalette.subtleSurface,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isOn.wrappedValue ? accent.opacity(0.24) : Color.clear, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            isOn.wrappedValue.toggle()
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
