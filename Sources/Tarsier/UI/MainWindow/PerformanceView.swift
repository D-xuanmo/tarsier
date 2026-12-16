import SwiftUI

struct PerformanceView: View {
    @ObservedObject var monitor: SystemMonitor
    @AppStorage("performance_range_minutes") private var range: PerformanceRange = .fiveMinutes

    var body: some View {
        let charts = monitor.performanceHistory.chart(for: range)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L10n.t("最近", "Last"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TarsierSegmentedControl(
                    options: PerformanceRange.allCases,
                    selection: $range,
                    title: \.localizedTitle,
                    size: .compact
                )
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            PerformanceContent(monitor: monitor, navigation: monitor.navigation, charts: charts)
        }
        .task { await monitor.loadPerformanceHistory() }
    }
}

private struct PerformanceContent: View {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    @ObservedObject var navigation: SystemMonitor.NavigationState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var fanHelper = FanHelperManager.shared
    let charts: PerformanceChartData
    private enum DiskProcessIOScope: String, CaseIterable {
        case live
        case cumulative

        @MainActor
        var localizedTitle: String {
            switch self {
            case .live: return L10n.t("实时速率", "Live I/O")
            case .cumulative: return L10n.t("累计读写", "Total I/O")
            }
        }
    }

    @State private var hoveredTab: PerformanceSubTab? = nil
    @State private var customFanPercent: Double = 50
    @State private var diskProcessScope: DiskProcessIOScope = .live
    @State private var busyEjectVolumePath: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            // 顶部横向硬件子项切换条（吸顶固定，带迷你实时折线图）
            HStack(spacing: 8) {
                ForEach(PerformanceSubTab.allCases) { tab in
                    subsystemTabCard(for: tab)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            // 下方全宽硬件详情面板
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch navigation.activePerfTab {
                    case .cpu: cpuDetail
                    case .memory: memoryDetail
                    case .disk: diskDetail
                    case .network: networkDetail
                    case .gpu: gpuDetail
                    case .battery: batteryDetail
                    case .thermal: thermalDetail
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Top Horizontal Subsystem Switcher (with Live Sparklines)

    private func subsystemTabCard(for tab: PerformanceSubTab) -> some View {
        let isSelected = navigation.activePerfTab == tab
        let isHovered = hoveredTab == tab
        let accent = tabAccent(for: tab)
        let valueText = summaryValue(for: tab)
        let subtitleText = summarySubtitle(for: tab)

        return Button {
            navigation.activePerfTab = tab
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(accent.opacity(isSelected ? 1.0 : 0.65))
                        .frame(width: 6, height: 6)

                    Text(tab.localizedTitle)
                        .font(.system(size: 11.5, weight: isSelected ? .bold : .semibold))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    Spacer(minLength: 3)

                    Text(valueText)
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(isSelected ? accent : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(1)
                }

                subsystemMiniChart(for: tab, accent: accent)
                    .frame(height: 24)

                Text(subtitleText)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tarsierGlassCard(cornerRadius: 10, interactive: isSelected)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? accent.opacity(colorScheme == .dark ? 0.08 : 0.055) : Color.clear)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.65) : (isHovered ? accent.opacity(0.32) : Color.clear),
                        lineWidth: isSelected ? 1.25 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
        }
        .help("\(tab.localizedTitle) · \(valueText) · \(subtitleText)")
    }

    @ViewBuilder
    private func subsystemMiniChart(for tab: PerformanceSubTab, accent: Color) -> some View {
        switch tab {
        case .cpu:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.cpu },
                secondary: charts.values { $0.details?.cpuSystem },
                primaryColor: accent,
                secondaryColor: TarsierPalette.cpuSystem,
                maxValue: 100,
                secondaryDashed: true,
                lineWidth: 1.3
            )
        case .memory:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.memory },
                primaryColor: accent,
                maxValue: 100,
                lineWidth: 1.3
            )
        case .disk:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.hasLegacySamples ? charts.values { $0.diskTotal } : charts.values { $0.details?.diskRead },
                secondary: charts.hasLegacySamples ? nil : charts.values { $0.details?.diskWrite },
                primaryColor: accent,
                secondaryColor: TarsierPalette.memory,
                maxValue: 0,
                secondaryDashed: true,
                lineWidth: 1.3
            )
        case .network:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.netDown },
                secondary: charts.values { $0.details?.netUp },
                primaryColor: accent,
                secondaryColor: TarsierPalette.cpu,
                maxValue: 0,
                secondaryDashed: true,
                lineWidth: 1.3
            )
        case .gpu:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.gpu },
                primaryColor: accent,
                maxValue: 100,
                lineWidth: 1.3
            )
        case .battery:
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.batteryPower },
                primaryColor: accent,
                maxValue: 0,
                lineWidth: 1.3
            )
        case .thermal:
            let hasFans = monitor.thermal.hasFans
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { hasFans ? $0.details?.fanRPM.max() : $0.details?.cpuTemp },
                primaryColor: accent,
                maxValue: hasFans ? 0 : 100,
                lineWidth: 1.3
            )
        }
    }

    private func tabAccent(for tab: PerformanceSubTab) -> Color {
        switch tab {
        case .cpu: return TarsierPalette.cpu
        case .memory: return TarsierPalette.memory
        case .disk: return TarsierPalette.disk
        case .network: return TarsierPalette.network
        case .gpu: return TarsierPalette.gpu
        case .battery: return TarsierPalette.battery
        case .thermal: return TarsierPalette.thermal
        }
    }

    // MARK: - 1. CPU Detail (Argus-Inspired Per-Core Line Graphs & Full Specs)

    private struct CoreChartTile: Identifiable {
        let id: String
        let label: String
        let usageIndex: Int
        let color: Color
    }

    private func clusterAccentColor(for kind: CPUClusterKind) -> Color {
        switch kind {
        case .superCore: return TarsierPalette.memory
        case .performance: return TarsierPalette.cpu
        case .efficiency: return TarsierPalette.battery
        case .standard: return TarsierPalette.cpu
        }
    }

    private var cpuDetail: some View {
        let cpu = monitor.cpu
        let hasHybrid = cpu.isHybridTopology
        let totalThreads = monitor.processes.reduce(0) { $0 + Int($1.threadCount) }
        let totalHandles = monitor.processes.reduce(0) { $0 + Int($1.handleCount) }

        return VStack(alignment: .leading, spacing: 14) {
            // 顶部标题与总利用率
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("CPU")
                            .font(.system(size: 20, weight: .bold))
                        Text(cpu.brandName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        infoChip(cpu.detailedTopologyChipText, accent: TarsierPalette.cpu)
                        if let temp = cpu.temperatureC {
                            infoChip(String(format: "%.1f°C", temp), accent: tempTint(temp))
                        }
                        infoChip(cpu.architecture, accent: .secondary)
                    }
                }

                Spacer()

                Text(String(format: "%.1f%%", cpu.totalUsage))
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.cpu)
                    .frame(minWidth: 78, alignment: .trailing)
            }

            // 主总体利用率折线图（带网格、刻度、虚线内核态、末端点）
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("总利用率", "Total Utilization"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 14) {
                        legendItem(color: TarsierPalette.cpu, label: L10n.format("总计 %.1f%%", "Total %.1f%%", cpu.totalUsage))
                        legendItem(color: TarsierPalette.cpuSystem, label: L10n.format("系统内核 %.1f%%", "System %.1f%%", cpu.systemUsage), dashed: true)
                    }
                    .font(.system(size: 11).monospacedDigit())
                }

                SmoothWaveChart(
                    axis: charts.axis,
                    primary: charts.values { $0.cpu },
                    secondary: charts.values { $0.details?.cpuSystem },
                    primaryColor: TarsierPalette.cpu,
                    secondaryColor: TarsierPalette.cpuSystem,
                    maxValue: 100,
                    showGrid: true,
                    showVerticalGrid: true,
                    showBorder: true,
                    showScaleLabels: true,
                    secondaryDashed: true,
                    showEndpointDot: true,
                    lineWidth: 1.8,
                    unitLabel: "%",
                    enableHoverTooltip: true,
                    primaryLabel: L10n.t("总计", "Total"),
                    secondaryLabel: L10n.t("内核态", "System")
                )
                .frame(height: 185)
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            // 各性能档位集群实时对比曲线（自动适配 2 档 P/E 与 3 档 S/P/E 等混合架构芯片）
            if hasHybrid {
                HStack(spacing: 12) {
                    ForEach(cpu.clusters) { cluster in
                        clusterCurveCard(
                            title: cluster.kind.localizedClusterTitle(coreCount: cluster.coreCount),
                            valueText: String(format: "%.1f%%", cluster.averageUsage),
                            history: charts.values { $0.details?.clusters[cluster.id] },
                            color: clusterAccentColor(for: cluster.kind)
                        )
                    }
                }
            }

            // 每核心实时折线小图网格（紧凑展示全核折线）
            if !cpu.coreUsages.isEmpty {
                perCoreLineChartsSection(cpu: cpu)
            }

            // 下方左右分栏：左侧实时指标 KPI + 右侧硬件规格键值表
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("实时运行指标", "Live Metrics"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(
                            L10n.t("利用率", "Utilization"),
                            String(format: "%.1f%%", cpu.totalUsage),
                            TarsierPalette.cpu,
                            help: L10n.t("全部逻辑核心的综合实时占用率（用户态 + 内核态）", "Combined real-time utilization across all logical cores (user + system)")
                        )
                        statTile(
                            L10n.t("CPU 温度", "CPU Temp"),
                            cpu.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                            tempTint(cpu.temperatureC),
                            help: L10n.t("通过 AppleSMC / IOHID 读取的处理器核心平均温度", "Average processor core temperature via AppleSMC / IOHID")
                        )
                        statTile(
                            L10n.t("进程数", "Processes"),
                            monitor.processes.isEmpty ? "--" : formatCount(monitor.processes.count),
                            .primary,
                            help: L10n.t("当前系统活跃的进程总数", "Total active processes currently running on macOS")
                        )
                        statTile(
                            L10n.t("线程总数", "Threads"),
                            totalThreads > 0 ? formatCount(totalThreads) : "--",
                            .primary,
                            help: L10n.t("所有可见进程创建的执行线程合计", "Total execution threads across visible processes")
                        )
                        statTile(
                            L10n.t("句柄总数", "Handles"),
                            totalHandles > 0 ? formatCount(totalHandles) : "--",
                            .primary,
                            help: L10n.t("所有进程当前打开的文件描述符与 Socket 句柄总数", "Total open file descriptors and socket handles across processes")
                        )
                        statTile(
                            L10n.t("正常运行时间", "Uptime"),
                            formatUptime(cpu.uptimeSeconds),
                            .primary,
                            help: L10n.t("自上次开机以来的累计运行时间", "Elapsed time since last system boot")
                        )
                        statTile(
                            L10n.t("负载均值 (1/5/15m)", "Load Avg (1/5/15m)"),
                            String(format: "%.2f / %.2f / %.2f", cpu.loadAverage.0, cpu.loadAverage.1, cpu.loadAverage.2),
                            .secondary,
                            help: L10n.t("过去 1 / 5 / 15 分钟内处于运行或可运行队列的平均任务数（超过总核心数通常代表 CPU 饱和）", "Average runnable tasks over the last 1 / 5 / 15 minutes (values above core count indicate saturation)")
                        )
                        statTile(
                            L10n.t("用户态 / 内核态", "User / System"),
                            String(format: "%.1f%% / %.1f%%", cpu.userUsage, cpu.systemUsage),
                            TarsierPalette.cpuSystem,
                            help: L10n.t("应用程序代码（用户态）与 macOS 系统内核调度/I/O（内核态）分别占用的 CPU 比例", "CPU time spent in application code (User) vs macOS kernel/driver work (System)")
                        )
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("处理器硬件规格", "Processor Specs"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    specRow(L10n.t("型号", "Model"), cpu.brandName)
                    specRow(L10n.t("指令架构", "Architecture"), cpu.architecture)
                    specRow(L10n.t("核心拓扑", "Core Topology"), cpu.specTopologyText)
                    if hasHybrid {
                        ForEach(cpu.clusters) { cluster in
                            let prefix = cluster.kind.cachePrefix.isEmpty ? cluster.displayShortCode : cluster.kind.cachePrefix
                            if cluster.l1ICacheBytes > 0 || cluster.l1DCacheBytes > 0 {
                                specRow(
                                    L10n.t("\(prefix) L1 缓存", "\(prefix) L1 Cache"),
                                    L10n.t(
                                        "指令 \(formatCache(cluster.l1ICacheBytes)) / 数据 \(formatCache(cluster.l1DCacheBytes))",
                                        "I \(formatCache(cluster.l1ICacheBytes)) / D \(formatCache(cluster.l1DCacheBytes))"
                                    )
                                )
                            }
                            if cluster.l2CacheBytes > 0 {
                                specRow(L10n.t("\(prefix) L2 缓存", "\(prefix) L2 Cache"), formatCache(cluster.l2CacheBytes))
                            }
                        }
                    } else {
                        if cpu.pCoreL1ICacheBytes > 0 || cpu.pCoreL1DCacheBytes > 0 {
                            specRow(
                                L10n.t("L1 缓存", "L1 Cache"),
                                L10n.t(
                                    "指令 \(formatCache(cpu.pCoreL1ICacheBytes)) / 数据 \(formatCache(cpu.pCoreL1DCacheBytes))",
                                    "I \(formatCache(cpu.pCoreL1ICacheBytes)) / D \(formatCache(cpu.pCoreL1DCacheBytes))"
                                )
                            )
                        }
                        if cpu.pCoreL2CacheBytes > 0 {
                            specRow(L10n.t("L2 缓存", "L2 Cache"), formatCache(cpu.pCoreL2CacheBytes))
                        }
                    }
                    specRow(L10n.t("内核页大小", "Kernel Page Size"), formatCache(monitor.memory.pageSizeBytes))
                }
                .padding(14)
                .frame(width: 310, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)
            }
        }
    }

    private func clusterCurveCard(title: String, valueText: String, history: [Double?], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(valueText)
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
            }
            SmoothWaveChart(
                axis: charts.axis,
                primary: history,
                primaryColor: color,
                maxValue: 100,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showEndpointDot: true,
                lineWidth: 1.5,
                unitLabel: "%",
                enableHoverTooltip: true,
                primaryLabel: title
            )
            .frame(height: 68)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .tarsierGlassCard(cornerRadius: 11)
    }

    private func perCoreLineChartsSection(cpu: CPUMetrics) -> some View {
        let total = cpu.coreUsages.count
        let hasHybrid = cpu.isHybridTopology
        let colsCount = total <= 8 ? 4 : 5
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colsCount)

        // 统一组装带唯一标识的卡片数组，避免同一 LazyVGrid 内多个 ForEach 使用重复 id: \.self 导致卡片丢失
        let tiles: [CoreChartTile]
        if hasHybrid {
            var built: [CoreChartTile] = []
            built.reserveCapacity(total)
            for cluster in cpu.clusters {
                let code = cluster.displayShortCode
                let accent = clusterAccentColor(for: cluster.kind)
                for offset in 0..<cluster.coreCount {
                    built.append(CoreChartTile(
                        id: "\(cluster.id)-core-\(offset)",
                        label: "\(code)\(offset + 1)",
                        usageIndex: cluster.coreRangeStart + offset,
                        color: accent
                    ))
                }
            }
            tiles = built
        } else {
            tiles = (0..<total).map { idx in
                CoreChartTile(
                    id: "cpu-\(idx)",
                    label: "CPU \(idx)",
                    usageIndex: idx,
                    color: TarsierPalette.cpu
                )
            }
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("各核心实时折线", "Per-Core Activity"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasHybrid {
                    HStack(spacing: 12) {
                        ForEach(cpu.clusters) { cluster in
                            legendItem(
                                color: clusterAccentColor(for: cluster.kind),
                                label: cluster.kind.localizedLegendLabel
                            )
                        }
                    }
                    .font(.system(size: 10.5))
                }
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tiles) { tile in
                    let idx = tile.usageIndex
                    coreLineChartTile(
                        label: tile.label,
                        usage: idx < cpu.coreUsages.count ? cpu.coreUsages[idx] : 0,
                        history: charts.values { sample in
                            guard let cores = sample.details?.cores, cores.indices.contains(idx) else { return nil }
                            return cores[idx]
                        },
                        color: tile.color
                    )
                }
            }
        }
        .padding(14)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func coreLineChartTile(
        label: String,
        usage: Double,
        history: [Double?],
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                Spacer(minLength: 2)
                Text(String(format: "%.0f%%", usage))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(usage >= 80 ? TarsierPalette.warning : color)
            }

            SmoothWaveChart(
                axis: charts.axis,
                primary: history,
                primaryColor: usage >= 85 ? TarsierPalette.disk : color,
                maxValue: 100,
                showGrid: true,
                showVerticalGrid: false,
                showBorder: true,
                showEndpointDot: false,
                lineWidth: 1.3,
                unitLabel: "%",
                enableHoverTooltip: true,
                primaryLabel: label
            )
            .frame(height: 52)
        }
        .padding(8)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - 2. Memory Detail

    private var memoryDetail: some View {
        let mem = monitor.memory
        let topMemProcs = Array(monitor.processes.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(5))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.t("内存", "Memory"))
                            .font(.system(size: 20, weight: .bold))
                        Text(L10n.t("统一内存 \(ByteFormat.memory(mem.totalBytes))", "Unified Memory \(ByteFormat.memory(mem.totalBytes))"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        infoChip(L10n.t("内存压力 \(mem.pressure.localizedTitle)", "Pressure: \(mem.pressure.localizedTitle)"), accent: pressureTint(mem.pressure))
                        infoChip("Swap \(ByteFormat.memory(mem.swapUsedBytes)) / \(ByteFormat.memory(mem.swapTotalBytes))", accent: mem.swapUsedBytes > 0 ? TarsierPalette.warning : .secondary)
                    }
                }
                Spacer()
                Text(String(format: "%.1f%%", mem.usedPercentage))
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.memory)
            }

            // 内存使用趋势折线图 + 内存构成条
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.t("内存使用率趋势", "Memory Usage Trend"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(L10n.t(
                        "已用 \(ByteFormat.memory(mem.usedBytes)) · 可用 \(ByteFormat.memory(mem.availableBytes))",
                        "Used \(ByteFormat.memory(mem.usedBytes)) · Available \(ByteFormat.memory(mem.availableBytes))"
                    ))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                SmoothWaveChart(
                    axis: charts.axis,
                    primary: charts.values { $0.memory },
                    primaryColor: TarsierPalette.memory,
                    maxValue: 100,
                    showGrid: true,
                    showVerticalGrid: true,
                    showBorder: true,
                    showScaleLabels: true,
                    showEndpointDot: true,
                    lineWidth: 1.8,
                    unitLabel: "%",
                    enableHoverTooltip: true,
                    primaryLabel: L10n.t("使用率", "Usage")
                )
                .frame(height: 170)

                // 多段内存构成条（零 GeometryReader）
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("物理内存构成", "Physical Memory Composition"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    segmentedCompositionBar(segments: [
                        (Double(mem.appBytes), TarsierPalette.cpu),
                        (Double(mem.wiredBytes), TarsierPalette.memory),
                        (Double(mem.compressedBytes), TarsierPalette.disk),
                        (Double(mem.cachedBytes), TarsierPalette.battery),
                        (Double(mem.freeBytes), Color.primary.opacity(0.08))
                    ])
                    .frame(height: 12)
                    .help(L10n.t(
                        "App \(ByteFormat.memory(mem.appBytes)) · 联动 \(ByteFormat.memory(mem.wiredBytes)) · 压缩 \(ByteFormat.memory(mem.compressedBytes)) · 缓存 \(ByteFormat.memory(mem.cachedBytes)) · 空闲 \(ByteFormat.memory(mem.freeBytes))",
                        "App \(ByteFormat.memory(mem.appBytes)) · Wired \(ByteFormat.memory(mem.wiredBytes)) · Compressed \(ByteFormat.memory(mem.compressedBytes)) · Cached \(ByteFormat.memory(mem.cachedBytes)) · Free \(ByteFormat.memory(mem.freeBytes))"
                    ))

                    HStack(spacing: 14) {
                        legendItem(color: TarsierPalette.cpu, label: "App \(ByteFormat.memory(mem.appBytes))")
                        legendItem(color: TarsierPalette.memory, label: L10n.t("联动 \(ByteFormat.memory(mem.wiredBytes))", "Wired \(ByteFormat.memory(mem.wiredBytes))"))
                        legendItem(color: TarsierPalette.disk, label: L10n.t("压缩 \(ByteFormat.memory(mem.compressedBytes))", "Compressed \(ByteFormat.memory(mem.compressedBytes))"))
                        legendItem(color: TarsierPalette.battery, label: L10n.t("缓存 \(ByteFormat.memory(mem.cachedBytes))", "Cached \(ByteFormat.memory(mem.cachedBytes))"))
                        legendItem(color: .secondary.opacity(0.45), label: L10n.t("空闲 \(ByteFormat.memory(mem.freeBytes))", "Free \(ByteFormat.memory(mem.freeBytes))"))
                        Spacer()
                    }
                    .font(.system(size: 10.5).monospacedDigit())
                }
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            // 下方三张卡片动态自适应排布：宽屏 3 列等高并排（内存明细 | Top 5 进程 | 虚拟内存与分页），窄屏自动折行且尾行铺满
            AdaptiveCardGridLayout(minCardWidth: 300, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("内存明细", "Memory Breakdown"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 7),
                        GridItem(.flexible(), spacing: 7),
                        GridItem(.flexible(), spacing: 7)
                    ], spacing: 8) {
                        statTile(L10n.t("使用中", "Used"), ByteFormat.memory(mem.usedBytes), TarsierPalette.memory, help: L10n.t("App 内存 + 联动内存 + 已压缩内存总和", "Sum of App, Wired, and Compressed memory"))
                        statTile(L10n.t("可用内存", "Available"), ByteFormat.memory(mem.availableBytes), TarsierPalette.battery, help: L10n.t("系统可立即分配或从缓存回收的物理内存", "Physical memory immediately available or reclaimable from file cache"))
                        statTile(L10n.t("空闲内存", "Free"), ByteFormat.memory(mem.freeBytes), .secondary, help: L10n.t("当前完全未分配的空闲物理内存", "Completely unallocated physical memory pages"))
                        statTile(L10n.t("App 内存", "App Memory"), ByteFormat.memory(mem.appBytes), TarsierPalette.cpu, help: L10n.t("各应用程序及其框架直接占用的匿名物理内存", "Anonymous physical memory used by applications and frameworks"))
                        statTile(L10n.t("联动内存", "Wired"), ByteFormat.memory(mem.wiredBytes), TarsierPalette.memory, help: L10n.t("内核与驱动程序锁定在 RAM 中的内存，无法被压缩或换出到磁盘", "Memory locked in RAM by kernel/drivers; cannot be compressed or paged out"))
                        statTile(L10n.t("已压缩", "Compressed"), ByteFormat.memory(mem.compressedBytes), TarsierPalette.disk, help: L10n.t("macOS 内存压缩器在 RAM 内压缩暂不活跃页面所占用的空间", "RAM occupied by inactive pages compressed in memory by macOS"))
                        statTile(L10n.t("文件缓存", "Cached Files"), ByteFormat.memory(mem.cachedBytes), TarsierPalette.battery, help: L10n.t("系统缓存的近期磁盘文件数据，内存紧张时会自动释放", "Recently read files cached in RAM; automatically reclaimed when apps need memory"))
                        statTile(L10n.t("可清除", "Purgeable"), ByteFormat.memory(mem.purgeableBytes), .secondary, help: L10n.t("应用标记为可随时丢弃重建的缓存页", "Volatile memory pages apps allow macOS to discard under pressure"))
                        statTile(L10n.t("Swap 已用", "Swap Used"), ByteFormat.memory(mem.swapUsedBytes), mem.swapUsedBytes > 0 ? TarsierPalette.warning : .secondary, help: L10n.t("物理内存不足时换出到 SSD 交换空间的数据量", "Memory swapped out to SSD when physical RAM is under pressure"))
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)

                if !topMemProcs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("内存占用 Top 5 进程", "Top 5 Processes by Memory"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(topMemProcs) { proc in
                            HStack(spacing: 6) {
                                Image(nsImage: monitor.icon(for: proc.bundlePath, executablePath: proc.executablePath))
                                    .resizable()
                                    .frame(width: 15, height: 15)
                                Text(proc.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(verbatim: "PID \(proc.pid)")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 4)
                                Text(ByteFormat.memory(proc.memoryBytes))
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(TarsierPalette.memory)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .help("\(proc.name) · PID \(proc.pid)")
                            .contentShape(Rectangle())
                            .onTapGesture {
                                monitor.selectedPid = proc.pid
                                monitor.selectNav(.processes)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .tarsierGlassCard(cornerRadius: 12)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("虚拟内存与分页统计", "Virtual Memory & Paging"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 260), spacing: 18)],
                        spacing: 10
                    ) {
                        specRow(
                            L10n.t("物理内存 / 页大小", "Physical / Page Size"),
                            "\(ByteFormat.memory(mem.totalBytes)) · \(formatCache(mem.pageSizeBytes))",
                            help: L10n.t(
                                "总物理内存 \(ByteFormat.memory(mem.totalBytes))，内核内存页大小 \(formatCache(mem.pageSizeBytes))",
                                "Total physical memory \(ByteFormat.memory(mem.totalBytes)), kernel page size \(formatCache(mem.pageSizeBytes))"
                            )
                        )
                        specRow(
                            L10n.t("活跃 / 非活跃", "Active / Inactive"),
                            "\(ByteFormat.memory(mem.activeBytes)) / \(ByteFormat.memory(mem.inactiveBytes))",
                            help: L10n.t(
                                "活跃内存 \(ByteFormat.memory(mem.activeBytes)) / 非活跃内存 \(ByteFormat.memory(mem.inactiveBytes))",
                                "Active \(ByteFormat.memory(mem.activeBytes)) / Inactive \(ByteFormat.memory(mem.inactiveBytes))"
                            )
                        )
                        specRow(L10n.t("Swap 总容量", "Swap Capacity"), ByteFormat.memory(mem.swapTotalBytes))
                        specRow(L10n.t("开机读入页", "Page Ins (Boot)"), formatPagingStat(pages: mem.pageIns, pageSize: mem.pageSizeBytes))
                            .help(L10n.t(
                                "开机以来从磁盘按页读入内存的累计量（包含正常打开应用与文件读取），共 \(formatCount(mem.pageIns)) 页",
                                "Cumulative pages read from disk into RAM since boot (includes normal app launches and file reads): \(formatCount(mem.pageIns)) pages"
                            ))
                        specRow(L10n.t("开机换出页", "Page Outs (Boot)"), formatPagingStat(pages: mem.pageOuts, pageSize: mem.pageSizeBytes))
                            .help(L10n.t(
                                "开机以来内存紧张时将页面写回磁盘的累计量（短时间持续上涨表示内存吃紧），共 \(formatCount(mem.pageOuts)) 页",
                                "Cumulative pages written out to disk under memory pressure since boot (rapid growth indicates pressure): \(formatCount(mem.pageOuts)) pages"
                            ))
                        specRow(L10n.t("开机压缩 / 解压", "Compress / Decomp"), formatPagePair(mem.compressions, mem.decompressions))
                            .help(L10n.t(
                                "开机以来系统在内存中压缩与解压页面的累计次数（压缩 \(formatCount(mem.compressions)) 页 / 解压 \(formatCount(mem.decompressions)) 页）",
                                "Cumulative in-RAM page compressions and decompressions since boot (\(formatCount(mem.compressions)) / \(formatCount(mem.decompressions)) pages)"
                            ))
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)
            }
        }
    }

    // MARK: - 3. Disk Detail

    private var diskDetail: some View {
        let disk = monitor.disk
        let totalIOPS = disk.readIOPS + disk.writeIOPS
        let volumes: [DiskVolumeInfo] = disk.volumes.isEmpty
            ? [
                DiskVolumeInfo(
                    name: disk.volumeName,
                    mountPath: "/",
                    deviceID: 0,
                    fileSystemType: disk.fileSystemType,
                    totalBytes: disk.totalSpaceBytes,
                    availableBytes: disk.availableSpaceBytes,
                    importantAvailableBytes: disk.availableSpaceBytes &+ disk.purgeableSpaceBytes,
                    isRootVolume: true,
                    isInternal: true,
                    isRemovable: false,
                    isEjectable: false,
                    isReadOnly: false,
                    isNetworkVolume: false
                )
            ]
            : disk.volumes

        let topDiskProcs: [ProcessItem] = {
            switch diskProcessScope {
            case .live:
                return Array(
                    monitor.processes
                        .filter { !$0.isSystemRestricted && ($0.diskReadBytesPerSec + $0.diskWriteBytesPerSec) > 0 }
                        .sorted { ($0.diskReadBytesPerSec + $0.diskWriteBytesPerSec) > ($1.diskReadBytesPerSec + $1.diskWriteBytesPerSec) }
                        .prefix(5)
                )
            case .cumulative:
                return Array(
                    monitor.processes
                        .filter { !$0.isSystemRestricted && ($0.totalDiskReadBytes &+ $0.totalDiskWriteBytes) > 0 }
                        .sorted { ($0.totalDiskReadBytes &+ $0.totalDiskWriteBytes) > ($1.totalDiskReadBytes &+ $1.totalDiskWriteBytes) }
                        .prefix(5)
                )
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.t("磁盘", "Disk"))
                            .font(.system(size: 20, weight: .bold))
                        Text("\(disk.volumeName) · \(disk.localizedSmartStatus)")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 7) {
                        infoChip(L10n.format("已用 %.1f%%", "Used %.1f%%", disk.spaceUsedPercentage), accent: disk.spaceUsedPercentage > 85 ? TarsierPalette.warning : TarsierPalette.disk)
                        infoChip(disk.fileSystemType, accent: .secondary)
                        if let temp = disk.smartTemperatureC {
                            infoChip(String(format: "SSD %.0f°C", temp), accent: tempTint(temp))
                        }
                        if let health = disk.smart?.remainingHealthPercent {
                            infoChip(
                                L10n.t("健康度 \(health)%", "Health \(health)%"),
                                accent: health < 25 ? TarsierPalette.danger : (health < 75 ? TarsierPalette.warning : TarsierPalette.battery)
                            )
                        } else if let pct = disk.smartPercentageUsed {
                            infoChip(L10n.t("SMART 磨损 \(pct)%", "SMART Wear \(pct)%"), accent: pct > 80 ? TarsierPalette.danger : TarsierPalette.battery)
                        }
                    }
                }
                Spacer()
                HStack(spacing: 12) {
                    Text(L10n.t(
                        "读 \(ByteFormat.speedCompact(disk.readBytesPerSec)) · 写 \(ByteFormat.speedCompact(disk.writeBytesPerSec))",
                        "R \(ByteFormat.speedCompact(disk.readBytesPerSec)) · W \(ByteFormat.speedCompact(disk.writeBytesPerSec))"
                    ))
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)

                    TarsierActionButton(
                        L10n.t("存储空间", "Storage"),
                        systemImage: "internaldrive",
                        variant: .secondary,
                        size: .compact
                    ) {
                        monitor.selectNav(.storage)
                    }
                }
            }

            if charts.hasLegacySamples {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("磁盘读写合计", "Total Disk I/O"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    SmoothWaveChart(
                        axis: charts.axis,
                        primary: charts.values { $0.diskTotal },
                        primaryColor: TarsierPalette.disk,
                        maxValue: 0, showGrid: true, showVerticalGrid: true, showBorder: true,
                        showScaleLabels: true, showEndpointDot: true, unitLabel: "MB/s",
                        enableHoverTooltip: true, primaryLabel: L10n.t("合计", "Total")
                    )
                    .frame(height: 124)
                }
                .padding(14)
                .tarsierGlassCard(cornerRadius: 12)
            }

            // 第一排：磁盘传输速率 + IOPS 折线图并排对照（宽屏 2 列等高，窄屏自动堆叠）
            AdaptiveCardGridLayout(minCardWidth: 380, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.t("磁盘传输速率 (MB/s)", "Disk Transfer Rate (MB/s)"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 12) {
                            legendItem(color: TarsierPalette.disk, label: L10n.t("读 \(ByteFormat.speed(disk.readBytesPerSec))", "R \(ByteFormat.speed(disk.readBytesPerSec))"))
                            legendItem(color: TarsierPalette.memory, label: L10n.t("写 \(ByteFormat.speed(disk.writeBytesPerSec))", "W \(ByteFormat.speed(disk.writeBytesPerSec))"), dashed: true)
                        }
                        .font(.system(size: 11).monospacedDigit())
                    }

                    SmoothWaveChart(
                        axis: charts.axis,
                        primary: charts.values { $0.details?.diskRead },
                        secondary: charts.values { $0.details?.diskWrite },
                        primaryColor: TarsierPalette.disk,
                        secondaryColor: TarsierPalette.memory,
                        maxValue: 0,
                        showGrid: true,
                        showVerticalGrid: true,
                        showBorder: true,
                        showScaleLabels: true,
                        secondaryDashed: true,
                        showEndpointDot: true,
                        lineWidth: 1.75,
                        unitLabel: "MB/s",
                        enableHoverTooltip: true,
                        primaryLabel: L10n.t("读取", "Read"),
                        secondaryLabel: L10n.t("写入", "Write")
                    )
                    .frame(height: 150)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.t("I/O 吞吐操作 (IOPS)", "I/O Operations (IOPS)"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(L10n.format("%.0f ops/s · 延迟 %.2f ms", "%.0f ops/s · %.2f ms", totalIOPS, disk.avgLatencyMs))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    SmoothWaveChart(
                        axis: charts.axis,
                        primary: charts.values { $0.details?.diskIOPS },
                        primaryColor: TarsierPalette.cpu,
                        maxValue: 0,
                        showGrid: true,
                        showVerticalGrid: true,
                        showBorder: true,
                        showScaleLabels: true,
                        showEndpointDot: true,
                        lineWidth: 1.5,
                        unitLabel: "IOPS",
                        enableHoverTooltip: true,
                        primaryLabel: "IOPS"
                    )
                    .frame(height: 150)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)
            }

            // 第二排：实时 I/O 指标 | 磁盘读写 Top 5 进程（对称 2 列等高，消除 3 列挤压与 2+1 折行）
            AdaptiveCardGridLayout(minCardWidth: 340, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text(L10n.t("实时 I/O 指标", "Live I/O Metrics"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(L10n.t(
                            "开机操作 \(formatCompactInt(disk.totalReadOps)) / \(formatCompactInt(disk.totalWriteOps))",
                            "Boot Ops \(formatCompactInt(disk.totalReadOps)) / \(formatCompactInt(disk.totalWriteOps))"
                        ))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .help(L10n.t("自本次系统启动以来累计完成的磁盘读 / 写操作次数", "Cumulative disk read / write I/O operations since boot"))
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(L10n.t("读取速率", "Read Speed"), ByteFormat.speed(disk.readBytesPerSec), TarsierPalette.disk, help: L10n.t("当前块设备每秒从磁盘读取的数据吞吐量", "Current block-device read throughput per second"))
                        statTile(L10n.t("写入速率", "Write Speed"), ByteFormat.speed(disk.writeBytesPerSec), TarsierPalette.memory, help: L10n.t("当前块设备每秒写入磁盘的数据吞吐量", "Current block-device write throughput per second"))
                        statTile(L10n.t("读 / 写 IOPS", "R / W IOPS"), String(format: "%.0f / %.0f", disk.readIOPS, disk.writeIOPS), TarsierPalette.cpu, help: L10n.t("每秒完成的磁盘读/写 I/O 请求次数", "Disk read/write I/O operations completed per second"))
                        statTile(L10n.t("平均延迟", "Avg Latency"), String(format: "%.2f ms", disk.avgLatencyMs), disk.avgLatencyMs > 10 ? TarsierPalette.warning : TarsierPalette.battery, help: L10n.t("单次磁盘 I/O 请求的平均完成耗时（越低越流畅）", "Average time to complete a single disk I/O operation (lower is better)"))
                        statTile(L10n.t("开机累计读", "Total Read"), ByteFormat.memory(disk.totalReadBytes), .primary, help: L10n.t("自本次系统启动以来累计磁盘读取字节数", "Cumulative bytes read from disk since boot"))
                        statTile(L10n.t("开机累计写", "Total Write"), ByteFormat.memory(disk.totalWriteBytes), .primary, help: L10n.t("自本次系统启动以来累计磁盘写入字节数", "Cumulative bytes written to disk since boot"))
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)

                // 磁盘读写 Top 5 进程（支持实时速率 / 累计读写切换）
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Text(L10n.t("磁盘读写 Top 5", "Top 5 Disk I/O"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        TarsierSegmentedControl(
                            options: DiskProcessIOScope.allCases,
                            selection: $diskProcessScope,
                            title: \.localizedTitle,
                            size: .compact
                        )
                    }

                    if topDiskProcs.isEmpty {
                        Text(
                            diskProcessScope == .live
                                ? L10n.t("当前无显著实时读写，可切换「累计读写」查看历史大户", "No active disk I/O right now — switch to Total I/O to view cumulative leaders")
                                : L10n.t("暂无可读的进程累计磁盘读写数据", "No cumulative process disk I/O data available")
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                    } else {
                        ForEach(topDiskProcs) { proc in
                            HStack(spacing: 6) {
                                Image(nsImage: monitor.icon(for: proc.bundlePath, executablePath: proc.executablePath))
                                    .resizable()
                                    .frame(width: 15, height: 15)
                                Text(proc.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                if diskProcessScope == .live {
                                    HStack(spacing: 6) {
                                        Text(L10n.t("读 \(ByteFormat.speedCompact(proc.diskReadBytesPerSec))", "R \(ByteFormat.speedCompact(proc.diskReadBytesPerSec))"))
                                            .foregroundStyle(proc.diskReadBytesPerSec > 1024 ? TarsierPalette.disk : .secondary)
                                        Text(L10n.t("写 \(ByteFormat.speedCompact(proc.diskWriteBytesPerSec))", "W \(ByteFormat.speedCompact(proc.diskWriteBytesPerSec))"))
                                            .foregroundStyle(proc.diskWriteBytesPerSec > 1024 ? TarsierPalette.memory : .secondary)
                                    }
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                } else {
                                    HStack(spacing: 6) {
                                        Text(L10n.t("读 \(ByteFormat.memoryCompact(proc.totalDiskReadBytes))", "R \(ByteFormat.memoryCompact(proc.totalDiskReadBytes))"))
                                            .foregroundStyle(TarsierPalette.disk)
                                        Text(L10n.t("写 \(ByteFormat.memoryCompact(proc.totalDiskWriteBytes))", "W \(ByteFormat.memoryCompact(proc.totalDiskWriteBytes))"))
                                            .foregroundStyle(TarsierPalette.memory)
                                    }
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .help("\(proc.name) · PID \(proc.pid) · R \(ByteFormat.memory(proc.totalDiskReadBytes)) / W \(ByteFormat.memory(proc.totalDiskWriteBytes))")
                            .contentShape(Rectangle())
                            .onTapGesture {
                                monitor.selectedPid = proc.pid
                                monitor.selectNav(.processes)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tarsierGlassCard(cornerRadius: 12)
            }

            // 第三排：SSD 硬件健康与 SMART（全宽双层结构：核心健康 KPI + 紧凑硬件状态带）
            diskSMARTHealthCard(disk: disk)

            // 第四排：挂载卷速览（紧凑单行条：容量概览 + 外接卷推出 + 一键跳转存储空间分析）
            mountedVolumesStripCard(volumes: volumes)
        }
    }

    @ViewBuilder
    private func diskSMARTHealthCard(disk: DiskMetrics) -> some View {
        let smart = disk.smart
        let modelDisplay: String = {
            if let smart, !smart.modelName.isEmpty {
                return smart.modelName
            }
            return disk.localizedSmartStatus
        }()

        let healthAccent: Color = {
            guard let smart else { return TarsierPalette.battery }
            switch smart.overallHealthLevel {
            case .healthy: return TarsierPalette.battery
            case .caution: return TarsierPalette.warning
            case .critical: return TarsierPalette.danger
            }
        }()

        let healthPillText: String = {
            guard let smart else {
                return disk.smartStatus.isEmpty ? disk.fileSystemType : "\(disk.fileSystemType) · NVMe"
            }
            if !smart.isSelfTestPassed {
                return L10n.t("SMART 异常", "SMART Warning")
            }
            switch smart.overallHealthLevel {
            case .healthy: return L10n.t("PASSED · 正常", "PASSED · Healthy")
            case .caution: return L10n.t("PASSED · 留意", "PASSED · Caution")
            case .critical: return L10n.t("健康告警", "Health Alert")
            }
        }()

        let usedPct = smart?.percentageUsed ?? disk.smartPercentageUsed
        let remainingHealth = smart?.remainingHealthPercent ?? usedPct.map { max(0, min(100, 100 - $0)) }
        let healthBarColor: Color = {
            guard let remainingHealth else { return TarsierPalette.battery }
            if remainingHealth < 25 { return TarsierPalette.danger }
            if remainingHealth < 75 { return TarsierPalette.warning }
            return TarsierPalette.battery
        }()
        let powerOnHours = smart?.powerOnHours ?? disk.smartPowerOnHours.map { UInt64(max(0, $0)) }
        let spareText = smart?.availableSparePercent.map { L10n.t("备用块 \($0)%", "Spare \($0)%") }
        let spareHealthy = smart?.isSpareHealthy ?? true

        VStack(alignment: .leading, spacing: 11) {
            // 顶栏：标题 + 硬盘型号/固件 + 综合状态徽标
            HStack(spacing: 8) {
                Text(L10n.t("SSD 健康与 SMART", "SSD Health & SMART"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !modelDisplay.isEmpty {
                    Text(verbatim: modelDisplay)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if let fw = smart?.firmwareRevision, !fw.isEmpty {
                    Text(L10n.t("固件 \(fw)", "FW \(fw)"))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Circle()
                        .fill(healthAccent)
                        .frame(width: 6.5, height: 6.5)
                    Text(verbatim: healthPillText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(healthAccent)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(healthAccent.opacity(0.12), in: Capsule())
            }

            // 上层：4 个核心焦点 KPI 卡
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 158), spacing: 8)],
                spacing: 8
            ) {
                // 1. 剩余健康度（带进度条与磨损副标）
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L10n.t("剩余健康度", "Health Remaining"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if let usedPct {
                            Text(L10n.t("已用 \(usedPct)%", "Wear \(usedPct)%"))
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(usedPct >= 90 ? TarsierPalette.danger : (usedPct >= 75 ? TarsierPalette.warning : .secondary))
                        }
                    }
                    Text(verbatim: remainingHealth.map { "\($0)%" } ?? "--")
                        .font(.system(size: 16, weight: .bold).monospacedDigit())
                        .foregroundStyle(remainingHealth != nil ? healthBarColor : .secondary)
                    GeometryReader { geo in
                        let fraction = CGFloat(remainingHealth ?? 0) / 100.0
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            if remainingHealth != nil {
                                Capsule()
                                    .fill(healthBarColor)
                                    .frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
                            }
                        }
                    }
                    .frame(height: 4.5)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .help(L10n.t("基于 NVMe Percentage Used 估算的 SSD 剩余耐久度（100% − 寿命已消耗）", "Estimated SSD endurance remaining derived from NVMe Percentage Used (100% − Wear)"))

                // 2. 生涯累计写入 (TBW)
                smartHighlightTile(
                    title: L10n.t("生涯累计写入", "Lifetime Written"),
                    value: smart?.dataUnitsWrittenBytes.map { ByteFormat.storageDecimal($0) } ?? "--",
                    subtitle: L10n.t("出厂至今 TBW", "Total Bytes Written"),
                    tint: smart?.dataUnitsWrittenBytes != nil ? TarsierPalette.memory : .secondary,
                    help: L10n.t("硬盘出厂至今累计写入总数据量（NVMe Data Units Written × 512 KB）", "Total bytes written over the lifetime of the SSD (NVMe Data Units Written × 512 KB)")
                )

                // 3. 生涯累计读取 (TBR)
                smartHighlightTile(
                    title: L10n.t("生涯累计读取", "Lifetime Read"),
                    value: smart?.dataUnitsReadBytes.map { ByteFormat.storageDecimal($0) } ?? "--",
                    subtitle: L10n.t("出厂至今 TBR", "Total Bytes Read"),
                    tint: smart?.dataUnitsReadBytes != nil ? TarsierPalette.disk : .secondary,
                    help: L10n.t("硬盘出厂至今累计读取总数据量（NVMe Data Units Read × 512 KB）", "Total bytes read over the lifetime of the SSD (NVMe Data Units Read × 512 KB)")
                )

                // 4. SSD 温度 + 可用备用块
                smartHighlightTile(
                    title: L10n.t("SSD 温度", "SSD Temp"),
                    value: disk.smartTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--",
                    subtitle: spareText ?? L10n.t("可用备用块 --", "Spare --"),
                    tint: tempTint(disk.smartTemperatureC),
                    subtitleTint: spareHealthy ? .secondary : TarsierPalette.danger,
                    help: smart?.availableSpareThresholdPercent.map {
                        L10n.t("NVMe 综合温度传感器与可用备用块比例（备用块告警阈值 \($0)%）", "NVMe composite temperature and available spare capacity (spare threshold \($0)%)")
                    } ?? L10n.t("NVMe 综合温度传感器（缺失时回退至 SMC NAND 温度）", "NVMe composite temperature (falls back to SMC NAND sensor when unavailable)")
                )
            }

            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            // 下层：紧凑硬件计数与状态带（与上层 4 列自然对齐，零重复）
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 158), spacing: 8)],
                spacing: 6
            ) {
                smartDetailChip(
                    label: L10n.t("SMART 自检", "Self-Test"),
                    value: smart.map {
                        $0.isSelfTestPassed
                            ? L10n.t("PASSED · 正常", "PASSED")
                            : String(format: L10n.t("异常 (0x%02X)", "WARN (0x%02X)"), $0.criticalWarning)
                    } ?? L10n.t("良好", "Healthy"),
                    tint: smart.map { $0.isSelfTestPassed ? TarsierPalette.battery : TarsierPalette.danger } ?? TarsierPalette.battery,
                    help: L10n.t("NVMe Critical Warning 与介质错误综合自检状态", "NVMe Critical Warning and media integrity self-assessment")
                )

                smartDetailChip(
                    label: L10n.t("累计通电", "Power-On"),
                    value: powerOnHours.map { L10n.t("\($0.formatted(.number)) 小时", "\($0.formatted(.number)) hrs") } ?? "--",
                    tint: .primary,
                    help: L10n.t("硬盘出厂至今累计通电运行小时数", "Total cumulative power-on hours over the drive's lifetime")
                )

                smartDetailChip(
                    label: L10n.t("通电次数", "Power Cycles"),
                    value: smart?.powerCycles.map { L10n.t("\($0.formatted(.number)) 次", "\($0.formatted(.number))") } ?? "--",
                    tint: .primary,
                    help: L10n.t("硬盘出厂至今经历的通电启动周期次数", "Total number of power cycles over the drive's lifetime")
                )

                let unsafeCount = smart?.unsafeShutdowns
                smartDetailChip(
                    label: L10n.t("异常断电", "Unsafe Off"),
                    value: unsafeCount.map {
                        $0 >= 10
                            ? L10n.t("\($0.formatted(.number)) 次 · 留意", "\($0.formatted(.number)) · Caution")
                            : L10n.t("\($0.formatted(.number)) 次", "\($0.formatted(.number))")
                    } ?? "--",
                    tint: unsafeCount.map { $0 >= 10 ? TarsierPalette.warning : ($0 == 0 ? TarsierPalette.battery : .primary) } ?? .secondary,
                    help: L10n.t("未收到正常关机通知即断电的次数（强制长按电源键、内核崩溃或突然断电）", "Shutdowns without prior power-off notification (hard resets, kernel panics, or sudden power loss)")
                )

                if let mediaErrors = smart?.mediaErrors, mediaErrors > 0 {
                    smartDetailChip(
                        label: L10n.t("介质错误", "Media Errors"),
                        value: mediaErrors.formatted(.number),
                        tint: TarsierPalette.danger,
                        help: L10n.t("检测到不可恢复的介质或数据完整性错误，建议立即备份重要数据", "Unrecovered media or data integrity errors detected — back up important data immediately")
                    )
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func smartHighlightTile(
        title: String,
        value: String,
        subtitle: String,
        tint: Color,
        subtitleTint: Color = .secondary,
        help: String? = nil
    ) -> some View {
        let card = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(subtitleTint)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        if let help, !help.isEmpty {
            card.help(help)
        } else {
            card
        }
    }

    @ViewBuilder
    private func smartDetailChip(label: String, value: String, tint: Color, help: String? = nil) -> some View {
        let row = HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

        if let help, !help.isEmpty {
            row.help(help)
        } else {
            row
        }
    }

    @ViewBuilder
    private func mountedVolumesStripCard(volumes: [DiskVolumeInfo]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("挂载卷", "Mounted Volumes"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L10n.t("\(volumes.count) 个卷", "\(volumes.count) \(volumes.count == 1 ? "Volume" : "Volumes")"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: 6) {
                ForEach(volumes) { vol in
                    compactVolumeStripRow(vol)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func compactVolumeStripRow(_ volume: DiskVolumeInfo) -> some View {
        let isHigh = volume.usedPercentage >= 85
        let isBusyEject = busyEjectVolumePath == volume.mountPath

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: volume.isRootVolume ? "internaldrive.fill" : (volume.isNetworkVolume ? "externaldrive.connected.to.line.below" : "externaldrive.fill"))
                    .font(.system(size: 12))
                    .foregroundStyle(isHigh ? TarsierPalette.warning : TarsierPalette.disk)
                Text(volume.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(volume.fileSystemType)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .frame(minWidth: 130, alignment: .leading)

            segmentedCompositionBar(segments: [
                (Double(volume.usedBytes), isHigh ? TarsierPalette.warning : TarsierPalette.disk),
                (Double(volume.purgeableBytes), TarsierPalette.thermal.opacity(0.75)),
                (Double(volume.availableBytes), Color.primary.opacity(0.08))
            ])
            .frame(height: 7)
            .frame(maxWidth: .infinity)
            .help(L10n.t(
                "已用 \(ByteFormat.storageDecimal(volume.usedBytes)) · 可用 \(ByteFormat.storageDecimal(volume.displayAvailableBytes))（立即可用 \(ByteFormat.storageDecimal(volume.availableBytes)) · 可清除 \(ByteFormat.storageDecimal(volume.purgeableBytes))）",
                "Used \(ByteFormat.storageDecimal(volume.usedBytes)) · Available \(ByteFormat.storageDecimal(volume.displayAvailableBytes)) (Free \(ByteFormat.storageDecimal(volume.availableBytes)) · Purgeable \(ByteFormat.storageDecimal(volume.purgeableBytes)))"
            ))

            HStack(spacing: 6) {
                Text(String(format: "%.1f%%", volume.usedPercentage))
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(isHigh ? TarsierPalette.warning : TarsierPalette.disk)
                Text("\(ByteFormat.storageDecimal(volume.usedBytes)) / \(ByteFormat.storageDecimal(volume.totalBytes))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 6) {
                if volume.canEject {
                    TarsierActionButton(
                        L10n.t("推出", "Eject"),
                        systemImage: "eject",
                        variant: .secondary,
                        size: .compact
                    ) {
                        let outcome = monitor.ejectDiskVolume(volume)
                        if case .busyOrLocked = outcome {
                            busyEjectVolumePath = volume.mountPath
                        } else {
                            busyEjectVolumePath = nil
                        }
                    }
                }

                if isBusyEject {
                    TarsierActionButton(
                        L10n.t("查占用", "Check Locks"),
                        systemImage: "lock.doc",
                        variant: .destructive,
                        size: .compact
                    ) {
                        busyEjectVolumePath = nil
                        monitor.openFileLocksForPath(volume.mountPath)
                    }
                }

                TarsierActionButton(
                    L10n.t("分析", "Analyze"),
                    systemImage: "folder.badge.gearshape",
                    variant: .secondary,
                    size: .compact
                ) {
                    monitor.openStorageAnalysis(for: volume.mountPath, displayName: volume.name, autoStartScan: true)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 4. Network Detail

    private var networkDetail: some View {
        let net = monitor.network

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.t("网络", "Network"))
                            .font(.system(size: 20, weight: .bold))
                        Text(net.localizedPrimaryInterface)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        infoChip("IPv4 \(net.primaryIPv4)", accent: TarsierPalette.network)
                        if net.primaryIPv6 != "--" {
                            infoChip("IPv6 \(net.primaryIPv6)", accent: .secondary)
                        }
                    }
                }
                Spacer()
                Text("↓ \(ByteFormat.speed(net.downBytesPerSec))")
                    .font(.system(size: 22, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.network)
            }

            // 下载 / 上传双折线图
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("实时吞吐量 (MB/s)", "Live Throughput (MB/s)"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 14) {
                        legendItem(color: TarsierPalette.network, label: L10n.t("接收 ↓ \(ByteFormat.speed(net.downBytesPerSec))", "Recv ↓ \(ByteFormat.speed(net.downBytesPerSec))"))
                        legendItem(color: TarsierPalette.cpu, label: L10n.t("发送 ↑ \(ByteFormat.speed(net.upBytesPerSec))", "Send ↑ \(ByteFormat.speed(net.upBytesPerSec))"), dashed: true)
                    }
                    .font(.system(size: 11).monospacedDigit())
                }

                SmoothWaveChart(
                    axis: charts.axis,
                    primary: charts.values { $0.netDown },
                    secondary: charts.values { $0.details?.netUp },
                    primaryColor: TarsierPalette.network,
                    secondaryColor: TarsierPalette.cpu,
                    maxValue: 0,
                    showGrid: true,
                    showVerticalGrid: true,
                    showBorder: true,
                    showScaleLabels: true,
                    secondaryDashed: true,
                    showEndpointDot: true,
                    lineWidth: 1.75,
                    unitLabel: "MB/s",
                    enableHoverTooltip: true,
                    primaryLabel: L10n.t("下载", "Recv"),
                    secondaryLabel: L10n.t("上传", "Send")
                )
                .frame(height: 175)
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            // 关键吞吐指标
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8)
            ], spacing: 8) {
                statTile(L10n.t("实时下载", "Download"), ByteFormat.speed(net.downBytesPerSec), TarsierPalette.network, help: L10n.t("全部活跃网卡汇总的实时下行速率", "Combined real-time download rate across active network interfaces"))
                statTile(L10n.t("实时上传", "Upload"), ByteFormat.speed(net.upBytesPerSec), TarsierPalette.cpu, help: L10n.t("全部活跃网卡汇总的实时上行速率", "Combined real-time upload rate across active network interfaces"))
                statTile(L10n.t("收 / 发包速率", "Packets In / Out"), String(format: "%.0f / %.0f pkt/s", net.packetsInPerSec, net.packetsOutPerSec), .primary, help: L10n.t("每秒接收与发送的网络数据包数量", "Incoming and outgoing network packets per second"))
                statTile(L10n.t("本次开机累计下载", "Total Down (Boot)"), ByteFormat.memory(net.totalDownBytes), .primary, help: L10n.t("自本次系统启动以来累计下行流量", "Total downloaded bytes since boot"))
                statTile(L10n.t("本次开机累计上传", "Total Up (Boot)"), ByteFormat.memory(net.totalUpBytes), .primary, help: L10n.t("自本次系统启动以来累计上行流量", "Total uploaded bytes since boot"))
                statTile(L10n.t("活跃网络接口", "Active Interfaces"), L10n.t("\(net.interfaces.count) 个", "\(net.interfaces.count)"), .secondary, help: L10n.t("当前处于 UP 状态且具备流量的物理/虚拟网络接口数", "Number of active UP network interfaces"))
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            // 活跃接口明细
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("活跃网络适配器", "Active Network Adapters"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(net.interfaces) { iface in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(iface.localizedDisplayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                if iface.mtu > 0 {
                                    Text(verbatim: "MTU \(iface.mtu)")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                if iface.linkSpeedMbps > 0 {
                                    Text(verbatim: "\(iface.linkSpeedMbps) Mbps")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(TarsierPalette.network)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(TarsierPalette.network.opacity(0.12), in: Capsule())
                                }
                            }
                            HStack(spacing: 10) {
                                Text(verbatim: "IPv4 \(iface.ipv4)")
                                if iface.ipv6 != "--" {
                                    Text(verbatim: "IPv6 \(iface.ipv6)")
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("↓ \(ByteFormat.speed(iface.downBytesPerSec)) · ↑ \(ByteFormat.speed(iface.upBytesPerSec))")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            Text(L10n.t(
                                "累计 ↓ \(ByteFormat.memoryCompact(iface.totalDownBytes)) · ↑ \(ByteFormat.memoryCompact(iface.totalUpBytes)) · \(String(format: "%.0f", iface.packetsInPerSec + iface.packetsOutPerSec)) pkt/s",
                                "Total ↓ \(ByteFormat.memoryCompact(iface.totalDownBytes)) · ↑ \(ByteFormat.memoryCompact(iface.totalUpBytes)) · \(String(format: "%.0f", iface.packetsInPerSec + iface.packetsOutPerSec)) pkt/s"
                            ))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(10)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)
        }
    }

    // MARK: - 5. GPU Detail (Multi-Engine, Power, Clock & Thermal Zones)

    private var gpuDetail: some View {
        let gpu = monitor.gpu
        let hasPowerOrFreq = gpu.powerWatts != nil || gpu.frequencyMHz != nil || gpu.maxFrequencyMHz != nil
        let freqDisplayText: String = {
            guard let f = gpu.frequencyMHz else { return "--" }
            let rounded = Int(round(max(0, f)))
            return rounded == 0 ? L10n.t("待机 (0 MHz)", "Idle (0 MHz)") : "\(rounded) MHz"
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("GPU")
                            .font(.system(size: 20, weight: .bold))
                        Text(gpu.modelName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        if let cores = gpu.coreCount {
                            infoChip(L10n.t("\(cores) 核 GPU", "\(cores)-Core GPU"), accent: TarsierPalette.gpu)
                        }
                        if let freq = gpu.frequencyMHz {
                            let rounded = Int(round(max(0, freq)))
                            infoChip(
                                rounded == 0 ? L10n.t("待机 0 MHz", "Idle 0 MHz") : "\(rounded) MHz",
                                accent: rounded > 0 ? TarsierPalette.thermal : .secondary
                            )
                            .help(
                                gpu.maxFrequencyMHz.map {
                                    L10n.t("GPU 当前活跃频率，硬件峰值 \(Int(round($0))) MHz", "Active GPU clock; hardware peak \(Int(round($0))) MHz")
                                } ?? L10n.t("GPU 当前活跃频率", "Active GPU clock frequency")
                            )
                        }
                        if let power = gpu.powerWatts {
                            infoChip(EnergyFormat.watts(power), accent: TarsierPalette.battery)
                                .help(L10n.t("GPU 实时动态功耗", "Real-time GPU power draw"))
                        }
                        if let temp = gpu.temperatureC {
                            infoChip(String(format: "%.1f°C", temp), accent: tempTint(temp))
                        }
                    }
                }
                Spacer()
                Text(String(format: "%.0f%%", gpu.utilizationPercent))
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.gpu)
            }

            // 图形引擎 + 功耗/频率多图网格
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                gpuEngineCard(
                    title: L10n.t("设备总利用率", "Device Utilization"),
                    valueText: String(format: "%.0f%%", gpu.utilizationPercent),
                    history: charts.values { $0.gpu },
                    color: TarsierPalette.gpu,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("渲染引擎", "Renderer Engine"),
                    valueText: String(format: "%.0f%%", gpu.rendererPercent),
                    history: charts.values { $0.details?.gpuRenderer },
                    color: TarsierPalette.memory,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("几何处理引擎", "Tiler Engine"),
                    valueText: String(format: "%.0f%%", gpu.tilerPercent),
                    history: charts.values { $0.details?.gpuTiler },
                    color: TarsierPalette.disk,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("显存已用", "VRAM In Use"),
                    valueText: ByteFormat.memory(gpu.inUseMemoryBytes),
                    history: charts.values { $0.details?.gpuMemoryGB },
                    color: TarsierPalette.cpu,
                    maxValue: 0,
                    unitLabel: "GB"
                )
                if hasPowerOrFreq {
                    gpuEngineCard(
                        title: L10n.t("GPU 实时功耗", "GPU Power"),
                        valueText: gpu.powerWatts.map { EnergyFormat.watts($0) } ?? "--",
                        history: charts.values { $0.details?.gpuPower },
                        color: TarsierPalette.battery,
                        maxValue: 0,
                        unitLabel: "W"
                    )
                    gpuEngineCard(
                        title: L10n.t("GPU 实时主频", "GPU Frequency"),
                        valueText: freqDisplayText,
                        history: charts.values { $0.details?.gpuFrequency },
                        color: TarsierPalette.thermal,
                        maxValue: gpu.maxFrequencyMHz ?? 0,
                        unitLabel: "MHz"
                    )
                }
            }

            // GPU 多点分区温度分布（仅检测到多路 GPU 温区传感器时展示）
            if gpu.zoneTemperatures.count >= 2 {
                let minZone = gpu.zoneTemperatures.map(\.temperatureC).min() ?? 0
                let maxZone = gpu.zoneTemperatures.map(\.temperatureC).max() ?? 0
                let avgZone = gpu.zoneTemperatures.reduce(0.0) { $0 + $1.temperatureC } / Double(gpu.zoneTemperatures.count)
                let colsCount = gpu.zoneTemperatures.count <= 4 ? gpu.zoneTemperatures.count : 4
                let zoneColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colsCount)

                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(L10n.t("GPU 分区温度（\(gpu.zoneTemperatures.count) 路传感）", "GPU Thermal Zones (\(gpu.zoneTemperatures.count) Sensors)"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(verbatim: L10n.t(
                            "最低 \(String(format: "%.1f°C", minZone)) · 平均 \(String(format: "%.1f°C", avgZone)) · 最高 \(String(format: "%.1f°C", maxZone))",
                            "Min \(String(format: "%.1f°C", minZone)) · Avg \(String(format: "%.1f°C", avgZone)) · Peak \(String(format: "%.1f°C", maxZone))"
                        ))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: zoneColumns, spacing: 8) {
                        ForEach(gpu.zoneTemperatures) { zone in
                            let tint = tempTint(zone.temperatureC)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 4) {
                                    Text(L10n.t("温区 \(zone.index)", "Zone \(zone.index)"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 2)
                                    Text(verbatim: String(format: "%.1f°C", zone.temperatureC))
                                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                                        .foregroundStyle(tint)
                                }
                                segmentedCompositionBar(segments: [
                                    (min(100, max(0, zone.temperatureC)), tint),
                                    (max(0, 100 - min(100, max(0, zone.temperatureC))), Color.primary.opacity(0.08))
                                ])
                                .frame(height: 4.5)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .help(L10n.t(
                                "GPU 温区 \(zone.index)（传感器 \(zone.id)）：\(String(format: "%.1f°C", zone.temperatureC))",
                                "GPU Thermal Zone \(zone.index) (Sensor \(zone.id)): \(String(format: "%.1f°C", zone.temperatureC))"
                            ))
                        }
                    }
                }
                .padding(14)
                .tarsierGlassCard(cornerRadius: 12)
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("实时图形指标", "Live Graphics Metrics"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(L10n.t("设备总负载", "Total Load"), String(format: "%.0f%%", gpu.utilizationPercent), TarsierPalette.gpu, help: L10n.t("GPU 整体活跃占比（IOAccelerator Device Utilization）", "Overall GPU device utilization from IOAccelerator"))
                        statTile(L10n.t("渲染 / 几何引擎", "Renderer / Tiler"), String(format: "%.0f%% / %.0f%%", gpu.rendererPercent, gpu.tilerPercent), TarsierPalette.memory, help: L10n.t("像素着色渲染管线（Renderer）与几何分块管线（Tiler）的实时负载", "Real-time load of fragment/shader Renderer and geometry Tiler pipelines"))
                        statTile(L10n.t("显存已用", "VRAM In Use"), ByteFormat.memory(gpu.inUseMemoryBytes), TarsierPalette.cpu, help: L10n.t("当前 GPU 实际驻留使用的统一内存/显存容量", "GPU / unified memory currently actively in use"))
                        statTile(L10n.t("显存已分配", "VRAM Allocated"), ByteFormat.memory(gpu.allocMemoryBytes), .secondary, help: L10n.t("图形驱动为 GPU 预分配的总缓冲内存容量", "Total graphics memory allocated by GPU driver"))
                        if let power = gpu.powerWatts {
                            statTile(L10n.t("GPU 功耗", "GPU Power"), EnergyFormat.watts(power), TarsierPalette.battery, help: L10n.t("通过 IOReport 采样的 GPU 实时动态功耗", "Real-time GPU dynamic power via IOReport"))
                        }
                        if gpu.frequencyMHz != nil {
                            statTile(L10n.t("当前主频", "Current Clock"), freqDisplayText, TarsierPalette.thermal, help: L10n.t("根据 GPU P-State 驻留时间加权计算的活跃频率（全空闲时为 0 MHz）", "Active GPU clock weighted by P-State residency (0 MHz when clock-gated idle)"))
                        }
                        if gpu.allocatedPBBytes > 0 {
                            statTile(L10n.t("参数缓冲区", "Parameter Buffer"), ByteFormat.memory(gpu.allocatedPBBytes), .secondary, help: L10n.t("Apple TBDR 分块渲染器当前分配的几何参数缓冲区大小（Allocated PB Size）", "Geometry parameter buffer allocated by Apple TBDR tiler (Allocated PB Size)"))
                        }
                        statTile(
                            L10n.t("GPU 异常重启", "GPU Recoveries"),
                            L10n.t("\(gpu.recoveryCount) 次", "\(gpu.recoveryCount)"),
                            gpu.recoveryCount > 0 ? TarsierPalette.warning : .secondary,
                            help: L10n.t("开机以来 GPU 驱动超时复位次数（正常应为 0）", "GPU driver timeout recovery count since boot (0 is healthy)")
                        )
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("图形处理器规格", "GPU Specs"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    specRow(L10n.t("图形型号", "Model"), gpu.modelName)
                    if let cores = gpu.coreCount {
                        specRow(L10n.t("GPU 核心数", "GPU Cores"), L10n.t("\(cores) 核", "\(cores) Cores"))
                    }
                    if let maxFreq = gpu.maxFrequencyMHz {
                        specRow(
                            L10n.t("硬件峰值频率", "Peak Clock"),
                            "\(Int(round(maxFreq))) MHz",
                            help: L10n.t("从设备树 pmgr DVFS 频率表读取的最高 GPU 频率", "Maximum GPU clock from pmgr DVFS frequency table")
                        )
                    }
                    specRow(L10n.t("GPU 平均温度", "GPU Avg Temp"), gpu.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--")
                    specRow(L10n.t("显存架构", "Memory Architecture"), L10n.t("Apple 统一内存共享", "Apple Unified Memory"))
                    if gpu.splitSceneCount > 0 {
                        specRow(
                            L10n.t("分块拆分次数", "Split Scenes"),
                            "\(gpu.splitSceneCount)",
                            help: L10n.t("当单帧几何数据超出参数缓冲时触发的场景拆分计数", "Scenes split when geometry exceeded parameter buffer capacity")
                        )
                    }
                }
                .padding(14)
                .frame(width: 310, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)
            }
        }
    }

    private func gpuEngineCard(
        title: String,
        valueText: String,
        history: [Double?],
        color: Color,
        maxValue: Double,
        unitLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
            }
            SmoothWaveChart(
                axis: charts.axis,
                primary: history,
                primaryColor: color,
                maxValue: maxValue,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showScaleLabels: true,
                showEndpointDot: true,
                lineWidth: 1.6,
                unitLabel: unitLabel,
                enableHoverTooltip: true,
                primaryLabel: title
            )
            .frame(height: 118)
        }
        .padding(12)
        .tarsierGlassCard(cornerRadius: 12)
    }

    // MARK: - 6. Battery Detail

    private var batteryDetail: some View {
        let bat = monitor.battery
        let voltageV = Double(bat.voltageMV) / 1000.0
        let healthRatio = (bat.designCapacityMAh > 0 && bat.maxCapacityMAh > 0)
            ? min(1.0, Double(bat.maxCapacityMAh) / Double(bat.designCapacityMAh))
            : Double(bat.healthPercentage) / 100.0

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(L10n.t("电池与电源", "Battery & Power"))
                            .font(.system(size: 20, weight: .bold))
                        Text(bat.isPresent ? batteryDetailSubtitle : L10n.t("桌面 Mac（无内置电池）", "Desktop Mac (No Internal Battery)"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    if bat.isPresent {
                        HStack(spacing: 8) {
                            infoChip(
                                bat.isCharging
                                    ? L10n.t("充电中", "Charging")
                                    : (bat.isPassthrough
                                        ? L10n.t("电源直通", "AC Direct")
                                        : (bat.isPluggedIn ? L10n.t("外接电源", "Power Adapter") : L10n.t("电池供电", "On Battery"))),
                                accent: (bat.isCharging || bat.isPassthrough) ? TarsierPalette.battery : .secondary
                            )
                            infoChip(
                                L10n.t("健康 \(bat.healthPercentage)% · \(bat.condition.localizedTitle)", "Health \(bat.healthPercentage)% · \(bat.condition.localizedTitle)"),
                                accent: bat.healthPercentage < 80 ? TarsierPalette.warning : TarsierPalette.cpu
                            )
                            if let adapterW = bat.adapterWatts {
                                infoChip(L10n.t("\(adapterW)W 适配器", "\(adapterW)W Adapter"), accent: .secondary)
                            }
                            if let rem = bat.timeRemainingMinutes, rem > 0 {
                                infoChip(L10n.t("预计剩余 \(rem / 60)h \(rem % 60)m", "\(rem / 60)h \(rem % 60)m remaining"), accent: .secondary)
                            }
                        }
                    }
                }
                Spacer()
                Text(bat.isPresent ? "\(bat.percentage)%" : "--")
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(bat.percentage <= 20 ? TarsierPalette.danger : TarsierPalette.battery)
            }

            if bat.isPresent {
                // 顶部三张核心展示卡动态自适应排布：宽屏 3 列等高并排，窄屏自动折行且尾行铺满，让下方应用耗电排行更早露出
                AdaptiveCardGridLayout(minCardWidth: 320, spacing: 12) {
                    batteryPowerCard(bat: bat)
                    batteryLiveStatusCard(bat: bat, voltageV: voltageV, healthRatio: healthRatio)
                    batterySpecsCard(bat: bat)
                }
            } else {
                batteryPowerCard(bat: bat)
            }

            AppEnergyRankingCard(monitor: monitor, energyState: monitor.appEnergyState)
        }
        .onAppear {
            monitor.refreshBatteryEnergyNow()
        }
    }

    private func batteryPowerCard(bat: BatteryMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.t("电池功率", "Battery Power"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(bat.isPresent ? bat.detailedPowerBadgeText : L10n.t("交流电", "AC Power"))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.battery)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help(bat.isPresent ? bat.powerTooltipText : "")
            }

            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.batteryPower },
                primaryColor: TarsierPalette.battery,
                maxValue: 0,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showScaleLabels: true,
                showEndpointDot: true,
                lineWidth: 1.75,
                unitLabel: "W",
                enableHoverTooltip: true,
                primaryLabel: L10n.t("电池功率", "Battery Power")
            )
            .frame(minHeight: bat.isPresent ? 132 : 120, idealHeight: bat.isPresent ? 142 : 128, maxHeight: .infinity)

            if bat.isPresent && bat.isPassthrough {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TarsierPalette.battery)
                    Text(L10n.t(
                        "电源直通中：适配器直接供电，电池不充不放（0W）",
                        "AC Direct: Powered by adapter, battery idle (0W)"
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TarsierPalette.battery.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func batteryLiveStatusCard(bat: BatteryMetrics, voltageV: Double, healthRatio: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("实时电源状态", "Live Power Status"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 125, maximum: 260), spacing: 8)],
                spacing: 8
            ) {
                statTile(L10n.t("电池功率", "Battery Power"), bat.powerTileValueText, TarsierPalette.battery)
                    .help(bat.powerTooltipText)
                statTile(L10n.t("电池电压", "Voltage"), voltageV > 0 ? String(format: "%.2f V", voltageV) : "--", TarsierPalette.cpu)
                statTile(L10n.t("电池电流", "Current"), formatBatteryCurrent(bat), TarsierPalette.memory)
                statTile(L10n.t("电池温度", "Temperature"), bat.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--", tempTint(bat.temperatureC))
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(L10n.t("电池最大容量健康度", "Maximum Capacity Health"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(bat.healthPercentage)%")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(bat.healthPercentage < 80 ? TarsierPalette.warning : TarsierPalette.battery)
                }
                segmentedCompositionBar(segments: [
                    (healthRatio, bat.healthPercentage < 80 ? TarsierPalette.warning : TarsierPalette.battery),
                    (max(0, 1.0 - healthRatio), Color.primary.opacity(0.08))
                ])
                .frame(height: 8.5)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func batterySpecsCard(bat: BatteryMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("电池规格与健康", "Battery Specs & Health"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 18)],
                spacing: 6
            ) {
                specRow(L10n.t("官方健康度", "Official Health"), L10n.t("\(bat.healthPercentage)%（\(bat.condition.localizedTitle)）", "\(bat.healthPercentage)% (\(bat.condition.localizedTitle))"))
                specRow(L10n.t("充电循环次数", "Cycle Count"), L10n.t("\(bat.cycleCount) 次", "\(bat.cycleCount)"))
                if bat.maxCapacityMAh > 0 {
                    specRow(L10n.t("当前满充容量", "Full Charge Capacity"), "\(bat.maxCapacityMAh) mAh")
                }
                if bat.nominalCapacityMAh > 0 {
                    specRow(L10n.t("标称充电容量", "Nominal Capacity"), "\(bat.nominalCapacityMAh) mAh")
                }
                if bat.designCapacityMAh > 0 {
                    specRow(L10n.t("出厂设计容量", "Design Capacity"), "\(bat.designCapacityMAh) mAh")
                }
                specRow(L10n.t("电源适配器", "Power Adapter"), bat.adapterWatts.map { "\($0) W" } ?? (bat.isPluggedIn ? L10n.t("已连接", "Connected") : L10n.t("未连接", "Disconnected")))
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    // MARK: - 7. Thermal & Sensors Detail

    private var thermalDetail: some View {
        let thermal = monitor.thermal
        let fans = thermal.fans
        let hasFans = !fans.isEmpty
        let allFansIdle = hasFans && fans.allSatisfy { $0.currentRPM < 50 }
        let hasGPUHistory = thermal.gpuTemperatureC != nil || charts.samples.contains { $0.details?.gpuTemp != nil }
        let hasSysPower = thermal.systemPowerWatts != nil || thermal.dcInPowerWatts != nil || charts.samples.contains { $0.details?.systemPower != nil }
        let heroText: String = {
            if hasFans {
                return formatRPM(thermal.maxFanRPM)
            }
            if let temp = thermal.cpuTemperatureC ?? thermal.highestTemperatureC {
                return String(format: "%.1f°C", temp)
            }
            return "--"
        }()

        return VStack(alignment: .leading, spacing: 14) {
            // 顶部标题与概要胶囊
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("散热与传感器", "Thermal & Sensors"))
                        .font(.system(size: 20, weight: .bold))
                    HStack(spacing: 8) {
                        infoChip(
                            L10n.t("热状态：\(thermal.thermalPressure.localizedTitle)", "Thermal: \(thermal.thermalPressure.localizedTitle)"),
                            accent: thermalPressureTint(thermal.thermalPressure)
                        )
                        .help(thermal.thermalPressure.localizedDescription)

                        if !hasFans {
                            infoChip(L10n.t("被动散热", "Fanless"), accent: .secondary)
                        }

                        if let sysW = thermal.systemPowerWatts {
                            infoChip(String(format: L10n.t("整机 %.1f W", "System %.1f W"), sysW), accent: TarsierPalette.battery)
                                .help(L10n.t("整机实时总功耗（含 CPU / GPU / 屏幕与外设）", "Total real-time system power (CPU, GPU, display & peripherals)"))
                        }
                    }
                }
                Spacer()
                Text(verbatim: heroText)
                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                    .foregroundStyle(hasFans ? TarsierPalette.thermal : tempTint(thermal.cpuTemperatureC))
                    .help(
                        hasFans
                            ? (fans.count > 1
                                ? L10n.t("当前全部风扇中的最高实时转速", "Highest real-time speed across all fans")
                                : L10n.t("当前风扇实时转速", "Current real-time fan speed"))
                            : L10n.t("当前核心温度", "Current core temperature")
                    )
            }

            // 首行左右自适应并排：左侧风扇温控（无风扇时为被动散热+核心温度），右侧机身热力分布，自动等高对齐
            EqualHeightSplitRow(trailingWidth: 310, spacing: 12) {
                if hasFans {
                    thermalFanControlCard(thermal: thermal, fans: fans, allFansIdle: allFansIdle)
                } else {
                    VStack(spacing: 12) {
                        thermalPassiveCoolingCard
                        thermalCoreTempCard(thermal: thermal, hasGPUHistory: hasGPUHistory)
                    }
                }

                thermalChassisSensorsCard(thermal: thermal)
            }

            // 下方纯展示卡片采用动态响应式网格：宽屏自动多列并排、窄屏自动折行且尾行铺满，同行等高对齐
            AdaptiveCardGridLayout(minCardWidth: 330, spacing: 12) {
                if hasFans {
                    thermalCoreTempCard(thermal: thermal, hasGPUHistory: hasGPUHistory)
                }

                if hasSysPower {
                    thermalSystemPowerCard(thermal: thermal)
                }

                thermalLiveMetricsCard(thermal: thermal)
            }
        }
    }

    private func thermalFanControlCard(thermal: ThermalMetrics, fans: [FanSensorMetrics], allFansIdle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L10n.t("风扇转速 (RPM)", "Fan Speed (RPM)"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                let modeTint = thermal.allFansAutomatic ? TarsierPalette.battery : TarsierPalette.warning
                Text(thermal.hasManualFanMode ? L10n.t("手动调速", "Manual")
                     : thermal.allFansAutomatic ? L10n.t("系统自动", "Auto") : L10n.t("模式未知", "Unknown"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(modeTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        modeTint.opacity(0.13),
                        in: Capsule()
                    )

                Spacer(minLength: 4)

                HStack(spacing: 12) {
                    if fans.indices.contains(0) {
                        legendItem(
                            color: TarsierPalette.thermal,
                            label: "\(fans[0].localizedName) \(formatRPM(fans[0].currentRPM))"
                        )
                    }
                    if fans.indices.contains(1) {
                        legendItem(
                            color: TarsierPalette.cpu,
                            label: "\(fans[1].localizedName) \(formatRPM(fans[1].currentRPM))",
                            dashed: true
                        )
                    }
                }
                .font(.system(size: 11).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            if monitor.isHighTempManualFanWarning {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(TarsierPalette.danger)
                    Text(L10n.t(
                        "核心温度已超过 88°C，当前处于手动低速模式，建议立即交还系统自动温控。",
                        "Core temperature exceeded 88°C while in manual low-speed mode. Restoring automatic control is recommended."
                    ))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TarsierPalette.danger)
                    Spacer(minLength: 6)
                    Button {
                        monitor.applyFanPreset(.auto)
                    } label: {
                        Text(L10n.t("立即恢复自动", "Restore Auto"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(TarsierPalette.dangerSolid, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(monitor.isUpdatingFanControl)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                )
            }

            let primaryFanHist = charts.values { $0.details?.fanRPM.first }
            let secondaryFanHist = fans.count >= 2 ? charts.values { $0.details?.fanRPM.dropFirst().first } : nil
            let maxRatedRPM = fans.compactMap(\.maxRPM).max() ?? 0

            SmoothWaveChart(
                axis: charts.axis,
                primary: primaryFanHist,
                secondary: secondaryFanHist,
                primaryColor: TarsierPalette.thermal,
                secondaryColor: TarsierPalette.cpu,
                maxValue: maxRatedRPM > 0 ? maxRatedRPM : 0,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showScaleLabels: true,
                secondaryDashed: true,
                showEndpointDot: true,
                lineWidth: 1.75,
                unitLabel: "RPM",
                enableHoverTooltip: true,
                primaryLabel: fans.first?.localizedName ?? L10n.t("风扇 1", "Fan 1"),
                secondaryLabel: fans.count >= 2 ? fans[1].localizedName : nil
            )
            .frame(minHeight: 126, idealHeight: 136, maxHeight: .infinity)

            let fanColumns = fans.count == 1
                ? [GridItem(.flexible())]
                : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            LazyVGrid(columns: fanColumns, spacing: 10) {
                ForEach(fans) { fan in
                    fanCard(fan)
                }
            }

            Divider().opacity(0.45)

            fanControlBar(thermal: thermal, allFansIdle: allFansIdle)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private var thermalPassiveCoolingCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "wind")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(TarsierPalette.thermal)
                .frame(width: 28, height: 28)
                .background(TarsierPalette.thermal.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("当前机型未配备物理风扇（被动散热）", "This Mac has no physical fans (Passive Cooling)"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L10n.t(
                    "温度、整机功耗与热状态仍会实时监控展示。",
                    "Temperatures, system power, and thermal state are still monitored in real time."
                ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func thermalCoreTempCard(thermal: ThermalMetrics, hasGPUHistory: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.t("核心温度趋势", "Core Temperature"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    legendItem(
                        color: TarsierPalette.disk,
                        label: "CPU \(thermal.cpuTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--")"
                    )
                    if hasGPUHistory {
                        legendItem(
                            color: TarsierPalette.gpu,
                            label: "GPU \(thermal.gpuTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--")",
                            dashed: true
                        )
                    }
                }
                .font(.system(size: 11).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.details?.cpuTemp },
                secondary: hasGPUHistory ? charts.values { $0.details?.gpuTemp } : nil,
                primaryColor: TarsierPalette.disk,
                secondaryColor: TarsierPalette.gpu,
                maxValue: 100,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showScaleLabels: true,
                secondaryDashed: true,
                showEndpointDot: true,
                lineWidth: 1.75,
                unitLabel: "°C",
                enableHoverTooltip: true,
                primaryLabel: "CPU",
                secondaryLabel: hasGPUHistory ? "GPU" : nil
            )
            .frame(minHeight: 150, idealHeight: 156, maxHeight: .infinity)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func thermalSystemPowerCard(thermal: ThermalMetrics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.t("整机实时功耗", "System Power"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .help(L10n.t(
                        "反映整机当前总功耗，即使在外接电源直通状态下也能实时显示。",
                        "Reflects total whole-machine power draw, even when powered directly by AC adapter."
                    ))
                Spacer(minLength: 4)
                Text(
                    (thermal.systemPowerWatts ?? thermal.dcInPowerWatts)
                        .map { String(format: "%.1f W", $0) } ?? "--"
                )
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.battery)
                    .lineLimit(1)
            }
            SmoothWaveChart(
                axis: charts.axis,
                primary: charts.values { $0.details?.systemPower },
                primaryColor: TarsierPalette.battery,
                maxValue: 0,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showScaleLabels: true,
                showEndpointDot: true,
                lineWidth: 1.55,
                unitLabel: "W",
                enableHoverTooltip: true,
                primaryLabel: L10n.t("整机功耗", "System Power")
            )
            .frame(minHeight: 150, idealHeight: 156, maxHeight: .infinity)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func thermalLiveMetricsCard(thermal: ThermalMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("实时热控与供电指标", "Live Thermal & Power Metrics"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 104, maximum: 220), spacing: 8)],
                spacing: 8
            ) {
                statTile(
                    L10n.t("系统热状态", "Thermal State"),
                    thermal.thermalPressure.localizedTitle,
                    thermalPressureTint(thermal.thermalPressure),
                    help: thermal.thermalPressure.localizedDescription
                )
                statTile(
                    L10n.t("最高传感温度", "Peak Sensor Temp"),
                    thermal.highestTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                    tempTint(thermal.highestTemperatureC),
                    help: L10n.t("当前所有已探测温度传感器中的最高实时读数", "Highest real-time reading across all detected temperature sensors")
                )
                statTile(
                    L10n.t("CPU 温度", "CPU Temp"),
                    thermal.cpuTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                    tempTint(thermal.cpuTemperatureC),
                    help: L10n.t("处理器核心平均温度", "Average CPU core temperature")
                )
                statTile(
                    L10n.t("GPU 温度", "GPU Temp"),
                    thermal.gpuTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                    tempTint(thermal.gpuTemperatureC),
                    help: L10n.t("图形处理器核心平均温度", "Average GPU core temperature")
                )
                statTile(
                    L10n.t("SSD / NAND 温度", "SSD / NAND Temp"),
                    thermal.nandTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                    tempTint(thermal.nandTemperatureC),
                    help: L10n.t("内置固态硬盘闪存颗粒或控制器温度", "Internal SSD NAND flash / controller temperature")
                )
                statTile(
                    L10n.t("电池温度", "Battery Temp"),
                    thermal.batteryTemperatureC.map { String(format: "%.1f°C", $0) } ?? "--",
                    tempTint(thermal.batteryTemperatureC),
                    help: L10n.t("电池模组实时温度", "Battery pack temperature")
                )
                if let sysW = thermal.systemPowerWatts {
                    statTile(
                        L10n.t("整机功耗", "System Power"),
                        String(format: "%.1f W", sysW),
                        TarsierPalette.battery,
                        help: L10n.t("整机实时总功耗", "Whole-machine real-time power draw")
                    )
                }
                if let dcW = thermal.dcInPowerWatts {
                    statTile(
                        L10n.t("直流输入功率", "DC-In Power"),
                        String(format: "%.1f W", dcW),
                        TarsierPalette.cpu,
                        help: L10n.t("电源适配器当前向主板提供的直流输入功率", "Live DC power delivered from power adapter to logic board")
                    )
                }
                if let dcV = thermal.dcInVoltageV, let dcA = thermal.dcInCurrentA {
                    statTile(
                        L10n.t("输入电压 / 电流", "DC-In V / A"),
                        String(format: "%.1f V · %.2f A", dcV, dcA),
                        .secondary,
                        help: L10n.t("电源适配器输入端实时电压与电流", "Live adapter DC-in voltage and current")
                    )
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func thermalChassisSensorsCard(thermal: ThermalMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("机身温度分布", "Chassis Thermals"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if thermal.temperatureSensors.isEmpty {
                Text(L10n.t("正在探测本机硬件温度传感器…", "Probing hardware temperature sensors…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                MacThermalChassisView(
                    thermal: thermal,
                    isLaptop: monitor.battery.isPresent
                )
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func fanControlBar(thermal: ThermalMetrics, allFansIdle: Bool) -> some View {
        let fans = thermal.fans
        let automatic = thermal.allFansAutomatic
        let previewRPMText: String = {
            let ratio = min(1.0, max(0.0, customFanPercent / 100.0))
            let estimated = fans.map { fan -> Int in
                let mn = max(500.0, fan.minRPM ?? 1200.0)
                let mx = max(mn, fan.maxRPM ?? 6000.0)
                return Int(round(mn + (mx - mn) * ratio))
            }
            if let first = estimated.first {
                if estimated.count > 1, let last = estimated.last, first != last {
                    return "\(Int(round(customFanPercent)))% · \(first) / \(last) RPM"
                }
                return "\(Int(round(customFanPercent)))% · \(first) RPM"
            }
            return "\(Int(round(customFanPercent)))%"
        }()

        let activePreset: FanControlPreset? = {
            if automatic { return .auto }
            // 根据当前第一个手动风扇的目标转速估算最接近的档位高亮
            guard let manualFan = fans.first(where: \.isManualMode),
                  let target = manualFan.targetRPM else {
                return nil
            }
            let mn = max(500.0, manualFan.minRPM ?? 1200.0)
            let mx = max(mn + 1.0, manualFan.maxRPM ?? 6000.0)
            let pct = ((target - mn) / (mx - mn)) * 100.0
            for preset in FanControlPreset.allCases {
                if let p = preset.speedPercent, abs(pct - p) <= 4.5 {
                    return preset
                }
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.t("转速调节", "Fan Control"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 5) {
                    ForEach(FanControlPreset.allCases) { preset in
                        let isSelected = activePreset == preset
                        let accent: Color = (preset == .auto) ? TarsierPalette.battery : TarsierPalette.thermal
                        Button {
                            if preset == .auto && automatic { return }
                            if let pct = preset.speedPercent {
                                customFanPercent = pct
                            }
                            monitor.applyFanPreset(preset)
                        } label: {
                            Text(preset.localizedTitle)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    isSelected ? accent : TarsierPalette.controlSurface,
                                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .strokeBorder(isSelected ? Color.clear : TarsierPalette.hairline, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isUpdatingFanControl)
                    }
                }

                if monitor.isUpdatingFanControl {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer()
            }

            HStack(spacing: 10) {
                Text(L10n.t("自定义", "Custom"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Slider(value: $customFanPercent, in: 0...100, step: 5)
                    .controlSize(.small)
                    .tint(TarsierPalette.thermal)
                    .disabled(monitor.isUpdatingFanControl)

                Text(verbatim: previewRPMText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 118, alignment: .trailing)

                Button {
                    monitor.applyAllFanPercent(customFanPercent)
                } label: {
                    Text(L10n.t("应用", "Apply"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(TarsierPalette.accentSolid, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(monitor.isUpdatingFanControl)
                .help(fanHelper.status.adjustmentHint)
            }

            HStack(spacing: 5) {
                Image(systemName: !automatic ? "exclamationmark.circle" : (fanHelper.status.isReady ? "checkmark.shield" : "lock.shield"))
                    .font(.system(size: 10))
                    .foregroundStyle(!automatic ? TarsierPalette.warning : (fanHelper.status.isReady ? TarsierPalette.battery : .secondary))
                let mode: String = {
                    if thermal.hasManualFanMode {
                        return L10n.t("手动调速中，退出时可恢复系统自动温控。", "Manual fan speed is active. You can restore automatic control when quitting.")
                    }
                    guard automatic else { return L10n.t("无法确认风扇控制模式。", "Unable to verify fan control mode.") }
                    return allFansIdle
                        ? L10n.t("风扇当前停转，系统会按需启动。", "Fans are stopped and will start as needed.")
                        : L10n.t("当前由 macOS 自动温控。", "macOS controls the fans automatically.")
                }()
                Text(mode + " " + fanHelper.status.adjustmentHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(!automatic ? TarsierPalette.warning : .secondary)
            }
        }
        .onAppear {
            fanHelper.refreshStatus()
        }
    }

    private func fanCard(_ fan: FanSensorMetrics) -> some View {
        let isRunning = fan.currentRPM >= 50
        let statusTint: Color = {
            if fan.isManualMode { return TarsierPalette.warning }
            if !isRunning { return .secondary }
            if fan.speedRatio >= 0.75 { return TarsierPalette.warning }
            return TarsierPalette.thermal
        }()
        let statusLabel: String = {
            if fan.controlMode != .automatic { return fan.controlMode.label }
            if !isRunning { return L10n.t("静音停转", "Idle") }
            if fan.speedRatio >= 0.75 { return L10n.t("高速散热", "High") }
            return fan.controlMode.label
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "fanblades.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(statusTint)
                Text(fan.localizedName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(statusLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(statusTint.opacity(0.12), in: Capsule())
                Spacer()
                Text(formatRPM(fan.currentRPM))
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(isRunning ? TarsierPalette.thermal : .secondary)
            }

            segmentedCompositionBar(segments: [
                (fan.speedRatio, statusTint),
                (max(0, 1.0 - fan.speedRatio), Color.primary.opacity(0.08))
            ])
            .frame(height: 5.5)

            HStack(spacing: 8) {
                if let target = fan.targetRPM {
                    Text(L10n.t("目标 \(formatRPM(target))", "Target \(formatRPM(target))"))
                }
                if let minR = fan.minRPM, let maxR = fan.maxRPM {
                    Text(L10n.t("区间 \(Int(round(minR)))–\(Int(round(maxR)))", "Range \(Int(round(minR)))–\(Int(round(maxR)))"))
                }
                Spacer(minLength: 4)
                if fan.maxRPM != nil {
                    Text("\(fan.speedPercentage)%")
                        .fontWeight(.semibold)
                        .foregroundStyle(statusTint)
                }
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .padding(10)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(
            fan.controlMode == .unknown || fan.controlMode == .unavailable ? fan.controlMode.label :
            fan.isManualMode
                ? L10n.t(
                    "\(fan.localizedName)当前处于手动模式，目标 \(formatRPM(fan.targetRPM ?? fan.currentRPM))",
                    "\(fan.localizedName) is in manual mode, target \(formatRPM(fan.targetRPM ?? fan.currentRPM))"
                )
                : L10n.t(
                    "\(fan.localizedName)当前转速 \(formatRPM(fan.currentRPM))，由 macOS 自动温控调度",
                    "\(fan.localizedName) running at \(formatRPM(fan.currentRPM)), managed automatically by macOS"
                )
        )
    }

    // MARK: - Shared Reusable UI Building Blocks

    private func segmentedCompositionBar(segments: [(Double, Color)]) -> some View {
        Canvas { ctx, size in
            let total = segments.reduce(0.0) { $0 + max(0, $1.0) }
            guard total > 0, size.width > 0, size.height > 0 else { return }
            let clipPath = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            ctx.clip(to: clipPath)
            var x: CGFloat = 0
            for (val, color) in segments {
                let w = size.width * CGFloat(max(0, val) / total)
                if w > 0.2 {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(color))
                    x += w
                }
            }
        }
    }

    private func infoChip(_ text: String, accent: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(accent.opacity(0.11), in: Capsule())
    }

    private func legendItem(color: Color, label: String, dashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            if dashed {
                HStack(spacing: 2) {
                    Capsule().fill(color).frame(width: 5, height: 2)
                    Capsule().fill(color).frame(width: 5, height: 2)
                }
            } else {
                Capsule().fill(color).frame(width: 11, height: 2.5)
            }
            Text(verbatim: label)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func statTile(_ title: String, _ value: String, _ tint: Color, help: String? = nil) -> some View {
        let tile = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(verbatim: value)
                .font(.system(size: 14, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        if let help, !help.isEmpty {
            tile.help(help)
        } else {
            tile
        }
    }

    @ViewBuilder
    private func specRow(_ label: String, _ value: String, help: String? = nil) -> some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)

        if let help, !help.isEmpty {
            row.help(help)
        } else {
            row
        }
    }

    // MARK: - Formatting & Summary Helpers

    private var batteryDetailSubtitle: String {
        let state: String
        if monitor.battery.isCharging {
            state = L10n.t("正在充电", "Charging")
        } else if monitor.battery.isPassthrough {
            state = L10n.t("电源直通", "AC Direct")
        } else if monitor.battery.isPluggedIn {
            state = L10n.t("外接电源", "Power Adapter")
        } else {
            state = L10n.t("电池供电", "On Battery")
        }
        if monitor.battery.designCapacityMAh > 0 && monitor.battery.maxCapacityMAh > 0 {
            return L10n.t(
                "\(state) · 满充 \(monitor.battery.maxCapacityMAh) / 设计 \(monitor.battery.designCapacityMAh) mAh",
                "\(state) · Full \(monitor.battery.maxCapacityMAh) / Design \(monitor.battery.designCapacityMAh) mAh"
            )
        }
        return state
    }

    private func formatBatteryCurrent(_ bat: BatteryMetrics) -> String {
        if bat.amperageMA > 0 {
            return "+\(bat.amperageMA) mA"
        }
        if bat.amperageMA < 0 {
            return "\(bat.amperageMA) mA"
        }
        return bat.voltageMV > 0 ? "0 mA" : "--"
    }

    private func summaryValue(for tab: PerformanceSubTab) -> String {
        switch tab {
        case .cpu: return String(format: "%.1f%%", monitor.cpu.totalUsage)
        case .memory: return String(format: "%.0f%%", monitor.memory.usedPercentage)
        case .disk: return ByteFormat.speedCompact(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec)
        case .network: return "↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))"
        case .gpu: return String(format: "%.0f%%", monitor.gpu.utilizationPercent)
        case .battery: return monitor.battery.isPresent ? "\(monitor.battery.percentage)%" : "AC"
        case .thermal:
            if monitor.thermal.hasFans {
                return "\(Int(round(monitor.thermal.maxFanRPM))) RPM"
            }
            if let temp = monitor.thermal.cpuTemperatureC ?? monitor.thermal.highestTemperatureC {
                return String(format: "%.0f°C", temp)
            }
            return monitor.thermal.thermalPressure.localizedTitle
        }
    }

    private func summarySubtitle(for tab: PerformanceSubTab) -> String {
        switch tab {
        case .cpu:
            let cores = monitor.cpu.compactSidebarSubtitle
            if let temp = monitor.cpu.temperatureC {
                return "\(cores) · \(String(format: "%.0f°C", temp))"
            }
            return cores
        case .memory:
            return "\(ByteFormat.memoryCompact(monitor.memory.usedBytes))/\(ByteFormat.memoryCompact(monitor.memory.totalBytes)) · \(monitor.memory.pressure.localizedTitle)"
        case .disk:
            return "R \(ByteFormat.speedCompact(monitor.disk.readBytesPerSec)) · W \(ByteFormat.speedCompact(monitor.disk.writeBytesPerSec))"
        case .network:
            return "↑\(ByteFormat.speedCompact(monitor.network.upBytesPerSec)) · \(monitor.network.primaryIPv4)"
        case .gpu:
            if let temp = monitor.gpu.temperatureC {
                return "\(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes)) · \(String(format: "%.0f°C", temp))"
            }
            return L10n.t("显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))", "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))")
        case .battery:
            return monitor.battery.isPresent
                ? L10n.t(
                    "\(monitor.battery.compactPowerText) · 健康 \(monitor.battery.healthPercentage)%",
                    "\(monitor.battery.compactPowerText) · Health \(monitor.battery.healthPercentage)%"
                )
                : L10n.t("交流电", "AC Power")
        case .thermal:
            if monitor.thermal.hasFans {
                if let temp = monitor.thermal.cpuTemperatureC {
                    return L10n.t(
                        "CPU \(String(format: "%.0f°C", temp)) · \(monitor.thermal.thermalPressure.localizedTitle)",
                        "CPU \(String(format: "%.0f°C", temp)) · \(monitor.thermal.thermalPressure.localizedTitle)"
                    )
                }
                return L10n.t(
                    "\(monitor.thermal.fans.count) 风扇 · \(monitor.thermal.thermalPressure.localizedTitle)",
                    "\(monitor.thermal.fans.count) \(monitor.thermal.fans.count == 1 ? "Fan" : "Fans") · \(monitor.thermal.thermalPressure.localizedTitle)"
                )
            }
            if let sysW = monitor.thermal.systemPowerWatts {
                return L10n.t(
                    "无风扇 · \(String(format: "%.1fW", sysW))",
                    "Fanless · \(String(format: "%.1fW", sysW))"
                )
            }
            return L10n.t(
                "无风扇 · \(monitor.thermal.thermalPressure.localizedTitle)",
                "Fanless · \(monitor.thermal.thermalPressure.localizedTitle)"
            )
        }
    }

    private func thermalPressureTint(_ pressure: SystemThermalPressure) -> Color {
        switch pressure {
        case .nominal: return TarsierPalette.battery
        case .fair: return TarsierPalette.cpu
        case .serious: return TarsierPalette.warning
        case .critical: return TarsierPalette.danger
        }
    }

    private func formatRPM(_ rpm: Double) -> String {
        "\(Int(round(max(0, rpm)))) RPM"
    }

    private func tempTint(_ tempC: Double?) -> Color {
        guard let tempC else { return .secondary }
        if tempC >= 82 { return TarsierPalette.danger }
        if tempC >= 68 { return TarsierPalette.warning }
        return TarsierPalette.cpu
    }

    private func pressureTint(_ p: MemoryPressureLevel) -> Color {
        switch p {
        case .normal: return TarsierPalette.battery
        case .warning: return TarsierPalette.warning
        case .critical: return TarsierPalette.danger
        }
    }

    private func formatCount(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    private func formatCount(_ value: UInt64) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    private func formatLocalizedCount(_ value: UInt64) -> String {
        if settings.resolvedLanguage == .zhHans {
            if value >= 100_000_000 {
                return String(format: "%.1f亿", Double(value) / 100_000_000.0)
            } else if value >= 10_000 {
                return String(format: "%.1f万", Double(value) / 10_000.0)
            }
            return "\(value)"
        }
        return formatCompactInt(value)
    }

    private func formatPagingStat(pages: UInt64, pageSize: UInt64) -> String {
        let effectivePageSize = pageSize > 0 ? pageSize : 16384
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: effectivePageSize)
        let sizeText = ByteFormat.memory(overflow ? UInt64.max : bytes)
        let countText = formatLocalizedCount(pages)
        return L10n.t("\(sizeText) · \(countText)页", "\(sizeText) · \(countText) pg")
    }

    private func formatPagePair(_ first: UInt64, _ second: UInt64) -> String {
        let a = formatLocalizedCount(first)
        let b = formatLocalizedCount(second)
        return L10n.t("\(a) / \(b)页", "\(a) / \(b) pg")
    }

    private func formatCompactInt(_ value: UInt64) -> String {
        if value >= 1_000_000_000 {
            return String(format: "%.1fB", Double(value) / 1_000_000_000.0)
        } else if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        } else if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }

    private func formatCache(_ bytes: UInt64) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.0f MB", Double(bytes) / 1_048_576.0)
        } else if bytes >= 1024 {
            return String(format: "%.0f KB", Double(bytes) / 1024.0)
        }
        return "\(bytes) B"
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        UptimeFormat.formatted(seconds)
    }
}

// MARK: - Battery App Energy Ranking (Isolated Low-Frequency + Virtualized)

/// 独立的应用耗电排行卡片：
/// 1. 仅订阅低频 `AppEnergyState`（2 秒更新），不被主 `SystemMonitor` 高频采样唤醒；
/// 2. 直接读取后台预过滤与稳定排序好的列表，主线程零 `filter`/`sorted`；
/// 3. 列表采用 `LazyVStack` + 固定行高 + `Equatable` 行视图 + 异步图标 + 轻量进度条，展开百余应用依然丝滑。
private struct AppEnergyRankingCard: View {
    let monitor: SystemMonitor
    @ObservedObject var energyState: SystemMonitor.AppEnergyState
    @ObservedObject private var settings = AppSettings.shared

    @State private var appEnergyScope: AppEnergyScope = .live
    @State private var showAllEnergyApps: Bool = false

    private static let energySinceFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        let hasHW = energyState.hasHardware
        let effectiveScope: AppEnergyScope = hasHW ? appEnergyScope : .live
        let sortedItems = effectiveScope == .live ? energyState.liveItems : energyState.cumulativeItems
        let maxLivePower = max(0.05, sortedItems.first?.livePowerWatts ?? 0.05)
        let maxTotalWh = max(0.01, sortedItems.first?.totalEnergyWh ?? 0.01)
        let maxImpact = max(10.0, sortedItems.first?.liveEnergyImpact ?? 10.0)
        let exitedText = L10n.t("已退出", "Exited")

        return VStack(alignment: .leading, spacing: 10) {
            // 卡片顶栏
            HStack(spacing: 8) {
                Text(L10n.t("应用耗电排行", "App Energy Usage"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if hasHW {
                    let summaryText = effectiveScope == .live
                        ? L10n.t("合计 \(EnergyFormat.watts(energyState.totalLiveWatts))", "Total \(EnergyFormat.watts(energyState.totalLiveWatts))")
                        : L10n.t("累计 \(EnergyFormat.wattHours(energyState.totalCumulativeWh))", "Total \(EnergyFormat.wattHours(energyState.totalCumulativeWh))")
                    energyInfoChip(summaryText, accent: TarsierPalette.battery)

                    if effectiveScope == .cumulative, let since = energyState.sinceDate {
                        let timeStr = Self.energySinceFormatter.string(from: since)
                        energyInfoChip(L10n.t("统计自 \(timeStr)", "Since \(timeStr)"), accent: .secondary)
                    }
                }

                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .help(
                        hasHW
                            ? L10n.t(
                                "基于 Apple Silicon 硬件能耗计数（CPU + 系统代工能耗），不含屏幕背光与逐进程 GPU 功耗，仅统计当前用户应用。",
                                "Based on Apple Silicon hardware energy counters (CPU + billed system work). Excludes display backlight, per-process GPU power, and root daemons."
                            )
                            : L10n.t(
                                "当前芯片不支持逐进程硬件能耗计数，按 CPU 占用、空闲唤醒与磁盘 I/O 综合评估能耗影响。",
                                "Hardware per-process energy counters unavailable on this chip; estimated from CPU, idle wakeups, and disk I/O."
                            )
                    )

                Spacer()

                if showAllEnergyApps && sortedItems.count > 10 {
                    Button {
                        showAllEnergyApps = false
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.t("收起列表", "Show Less"))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if hasHW && effectiveScope == .cumulative {
                    Button {
                        monitor.resetAppEnergyStats()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text(L10n.t("重置", "Reset"))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("将累计耗电清零并从当前时刻重新统计", "Reset cumulative app energy counters from now"))
                }

                if hasHW {
                    TarsierSegmentedControl(
                        options: AppEnergyScope.allCases,
                        selection: $appEnergyScope,
                        title: \.localizedTitle
                    )
                }
            }

            // 表头
            HStack(spacing: 8) {
                Text(L10n.t("应用", "App"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("占比", "Share"))
                    .frame(width: 108, alignment: .leading)
                if hasHW {
                    Text(L10n.t("实时功耗", "Live"))
                        .foregroundStyle(effectiveScope == .live ? .primary : .secondary)
                        .frame(width: 78, alignment: .trailing)
                    Text(L10n.t("累计耗电", "Total"))
                        .foregroundStyle(effectiveScope == .cumulative ? .primary : .secondary)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text(L10n.t("能耗影响", "Impact"))
                        .foregroundStyle(.primary)
                        .frame(width: 78, alignment: .trailing)
                }
                Text(L10n.t("空闲唤醒", "Wakeups"))
                    .frame(width: 66, alignment: .trailing)
                Text("CPU")
                    .frame(width: 58, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(TarsierPalette.subtleSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            if sortedItems.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.slash")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("正在采集应用能耗数据，请稍候…", "Collecting app energy metrics…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            } else {
                LazyVStack(spacing: 2) {
                    if showAllEnergyApps {
                        ForEach(sortedItems) { item in
                            AppEnergyRowView(
                                item: item,
                                hasHW: hasHW,
                                effectiveScope: effectiveScope,
                                maxLivePower: maxLivePower,
                                maxTotalWh: maxTotalWh,
                                maxImpact: maxImpact,
                                exitedText: exitedText,
                                monitor: monitor
                            )
                            .equatable()
                        }
                    } else {
                        ForEach(sortedItems.prefix(10)) { item in
                            AppEnergyRowView(
                                item: item,
                                hasHW: hasHW,
                                effectiveScope: effectiveScope,
                                maxLivePower: maxLivePower,
                                maxTotalWh: maxTotalWh,
                                maxImpact: maxImpact,
                                exitedText: exitedText,
                                monitor: monitor
                            )
                            .equatable()
                        }
                    }
                }

                if sortedItems.count > 10 {
                    HStack {
                        Spacer()
                        Button {
                            showAllEnergyApps.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(showAllEnergyApps
                                     ? L10n.t("收起列表", "Show Less")
                                     : L10n.t("展开全部（共 \(sortedItems.count) 个应用）", "Show All (\(sortedItems.count) apps)"))
                                    .font(.system(size: 11, weight: .medium))
                                Image(systemName: showAllEnergyApps ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(TarsierPalette.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }

            Text(
                hasHW
                    ? L10n.t(
                        "仅统计当前用户应用的 CPU 与系统代工硬件能耗（不含屏幕背光与逐进程 GPU 功耗），点击活跃应用可跳转查看进程详情",
                        "Measures current user apps' CPU & billed system hardware energy (excludes display & per-process GPU). Click an active app to inspect its processes."
                    )
                    : L10n.t(
                        "当前芯片未提供逐进程硬件能耗计数，能耗影响由 CPU 负载、空闲唤醒与磁盘 I/O 综合估算",
                        "Hardware per-process energy counters unavailable on this chip; impact is estimated from CPU, idle wakeups, and disk I/O."
                    )
            )
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
        }
        .padding(14)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func energyInfoChip(_ text: String, accent: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(accent.opacity(0.11), in: Capsule())
    }
}

/// 轻量级单行能耗视图：
/// - 悬停状态完全局部化（仅重绘进出两行，不触发整页/排序/其他行刷新）；
/// - 遵循 `Equatable` 且按最终显示精度比较，数值未变动的静默行在 2 秒刷新时直接跳过 `body`；
/// - 固定行高 32pt，配合 `LazyVStack` 实现零抖动虚拟化滚动；
/// - 去掉逐行 `Canvas`，改用纯 GPU 变换的 `EnergyShareBar`。
private struct AppEnergyRowView: View, Equatable {
    let groupKey: String
    let appName: String
    let bundlePath: String?
    let executablePath: String
    let primaryPid: Int32
    let processCount: Int
    let isRosetta: Bool
    let hasHW: Bool
    let effectiveScope: AppEnergyScope
    let exitedText: String

    // 预计算且量化后的展示字段（驱动 Equatable 跳过无视觉变化的行）
    let shareRatio: Double
    let shareStep: Int
    let shareText: String
    let heatRatio: Double
    let heatRatioStep: Int
    let livePowerText: String
    let totalWhText: String
    let impactText: String
    let wakeupsText: String
    let cpuText: String
    let isHighPower: Bool
    let highlightTotal: Bool
    let highWakeups: Bool
    let highCPU: Bool

    let monitor: SystemMonitor

    @State private var isHovered: Bool = false

    init(
        item: AppEnergyItem,
        hasHW: Bool,
        effectiveScope: AppEnergyScope,
        maxLivePower: Double,
        maxTotalWh: Double,
        maxImpact: Double,
        exitedText: String,
        monitor: SystemMonitor
    ) {
        self.groupKey = item.groupKey
        self.appName = item.appName
        self.bundlePath = item.bundlePath
        self.executablePath = item.executablePath
        self.primaryPid = item.primaryPid
        self.processCount = item.processCount
        self.isRosetta = item.isRosetta
        self.hasHW = hasHW
        self.effectiveScope = effectiveScope
        self.exitedText = exitedText
        self.monitor = monitor

        let canInspect = item.processCount > 0
        let share = min(1.0, max(0.0, effectiveScope == .live ? item.liveShare : item.totalShare))
        let sharePercent = Int(round(share * 100.0))
        self.shareRatio = share
        self.shareStep = Int(round(share * 200.0))
        self.shareText = (share > 0 && sharePercent == 0) ? "<1%" : "\(sharePercent)%"

        let rawHeat: Double
        if hasHW {
            rawHeat = effectiveScope == .live
                ? (item.livePowerWatts / maxLivePower)
                : (item.totalEnergyWh / maxTotalWh)
        } else {
            rawHeat = item.liveEnergyImpact / maxImpact
        }
        let clampedHeat = min(1.0, max(0.0, rawHeat))
        self.heatRatio = clampedHeat
        self.heatRatioStep = clampedHeat <= 0.015 ? 0 : Int(round(clampedHeat * 100.0))

        self.livePowerText = canInspect ? EnergyFormat.watts(item.livePowerWatts) : "—"
        self.totalWhText = EnergyFormat.wattHours(item.totalEnergyWh)
        self.impactText = String(format: "%.1f", item.liveEnergyImpact)
        self.wakeupsText = canInspect ? EnergyFormat.wakeups(item.wakeupsPerSec) : "—"
        self.cpuText = canInspect ? String(format: "%.1f%%", item.cpuPercent) : "—"
        self.isHighPower = hasHW ? item.livePowerWatts >= 1.0 : item.liveEnergyImpact >= 60.0
        self.highlightTotal = item.totalShare >= 0.25
        self.highWakeups = item.wakeupsPerSec >= 150
        self.highCPU = item.cpuPercent >= 25
    }

    static func == (lhs: AppEnergyRowView, rhs: AppEnergyRowView) -> Bool {
        lhs.groupKey == rhs.groupKey
            && lhs.appName == rhs.appName
            && lhs.bundlePath == rhs.bundlePath
            && lhs.executablePath == rhs.executablePath
            && lhs.primaryPid == rhs.primaryPid
            && lhs.processCount == rhs.processCount
            && lhs.isRosetta == rhs.isRosetta
            && lhs.hasHW == rhs.hasHW
            && lhs.effectiveScope == rhs.effectiveScope
            && lhs.exitedText == rhs.exitedText
            && lhs.shareStep == rhs.shareStep
            && lhs.shareText == rhs.shareText
            && lhs.heatRatioStep == rhs.heatRatioStep
            && lhs.livePowerText == rhs.livePowerText
            && lhs.totalWhText == rhs.totalWhText
            && lhs.impactText == rhs.impactText
            && lhs.wakeupsText == rhs.wakeupsText
            && lhs.cpuText == rhs.cpuText
            && lhs.isHighPower == rhs.isHighPower
            && lhs.highlightTotal == rhs.highlightTotal
            && lhs.highWakeups == rhs.highWakeups
            && lhs.highCPU == rhs.highCPU
            && lhs.monitor === rhs.monitor
    }

    var body: some View {
        let canInspect = processCount > 0
        let barTint: Color = (effectiveScope == .live && isHighPower) ? TarsierPalette.warning : TarsierPalette.battery

        HStack(spacing: 8) {
            HStack(spacing: 7) {
                AsyncAppIconView(
                    monitor: monitor,
                    bundlePath: bundlePath,
                    executablePath: executablePath,
                    size: 17
                )
                .opacity(canInspect ? 1.0 : 0.6)

                Text(verbatim: appName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(canInspect ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if processCount > 1 {
                    Text(verbatim: "\(processCount)")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.secondary)
                } else if !canInspect {
                    Text(verbatim: exitedText)
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.tertiary)
                }

                if isRosetta {
                    Text(verbatim: "Rosetta")
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(TarsierPalette.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            HStack(spacing: 6) {
                EnergyShareBar(share: shareRatio, tint: barTint)

                Text(verbatim: shareText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
            }
            .frame(width: 108, alignment: .leading)

            if hasHW {
                if effectiveScope == .live {
                    HeatMetricCell(
                        text: livePowerText,
                        ratio: heatRatio,
                        tint: isHighPower ? TarsierPalette.warning : TarsierPalette.battery,
                        highlightText: isHighPower
                    )
                    .frame(width: 78)

                    Text(verbatim: totalWhText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text(verbatim: livePowerText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isHighPower ? TarsierPalette.warning : .secondary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)

                    HeatMetricCell(
                        text: totalWhText,
                        ratio: heatRatio,
                        tint: TarsierPalette.battery,
                        highlightText: highlightTotal
                    )
                    .frame(width: 78)
                }
            } else {
                HeatMetricCell(
                    text: impactText,
                    ratio: heatRatio,
                    tint: isHighPower ? TarsierPalette.warning : TarsierPalette.battery,
                    highlightText: isHighPower
                )
                .frame(width: 78)
            }

            Text(verbatim: wakeupsText)
                .font(.system(size: 11, weight: highWakeups ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(highWakeups ? TarsierPalette.warning : .secondary)
                .lineLimit(1)
                .frame(width: 66, alignment: .trailing)

            Text(verbatim: cpuText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(highCPU ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered && canInspect ? TarsierPalette.subtleSurface : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
        .onTapGesture {
            guard canInspect else { return }
            monitor.selectedPid = primaryPid
            monitor.selectNav(.processes)
        }
    }
}

/// 零 Canvas 的轻量级占比进度条（纯 GPU scaleEffect，适合百行级虚拟化列表）
private struct EnergyShareBar: View, Equatable {
    let share: Double
    let tint: Color

    var body: some View {
        let clamped = min(1.0, max(0.0, share))
        Capsule()
            .fill(Color.primary.opacity(0.08))
            .overlay(alignment: .leading) {
                if clamped > 0.004 {
                    Rectangle()
                        .fill(tint)
                        .scaleEffect(x: max(0.02, clamped), y: 1.0, anchor: .leading)
                }
            }
            .clipShape(Capsule())
            .frame(height: 6)
    }
}

/// 缓存优先 + 后台异步光栅化的应用图标视图，避免展开全部或快速滚动时阻塞主线程
private struct AsyncAppIconView: View {
    let monitor: SystemMonitor
    let bundlePath: String?
    let executablePath: String
    let size: CGFloat

    @State private var loadedKey: String = ""
    @State private var asyncImage: NSImage? = nil

    private var cacheKey: String {
        bundlePath ?? executablePath
    }

    var body: some View {
        let key = cacheKey
        let resolved = monitor.cachedIcon(for: bundlePath, executablePath: executablePath)
            ?? (loadedKey == key ? asyncImage : nil)
            ?? monitor.placeholderExecutableIcon

        Image(nsImage: resolved)
            .resizable()
            .frame(width: size, height: size)
            .task(id: key) {
                if monitor.cachedIcon(for: bundlePath, executablePath: executablePath) != nil {
                    asyncImage = nil
                    loadedKey = key
                    return
                }
                let expectedKey = key
                monitor.loadIconAsync(for: bundlePath, executablePath: executablePath) { img in
                    guard expectedKey == cacheKey else { return }
                    loadedKey = expectedKey
                    asyncImage = img
                }
            }
    }
}

/// 两侧分栏等高布局：右侧定宽、左侧弹性铺满，自动对齐两者高度；空间过窄时自动切换为纵向堆叠
struct EqualHeightSplitRow: Layout {
    var trailingWidth: CGFloat
    var spacing: CGFloat = 12
    var minLeadingWidth: CGFloat = 340

    private func resolvedWidth(_ width: CGFloat?) -> CGFloat {
        guard let width, width.isFinite else { return minLeadingWidth + spacing + trailingWidth }
        return max(0, width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let totalWidth = resolvedWidth(proposal.width)

        guard subviews.count == 2 else {
            var y: CGFloat = 0
            for (idx, subview) in subviews.enumerated() {
                if idx > 0 { y += spacing }
                y += subview.sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
            }
            return CGSize(width: totalWidth, height: y)
        }

        let leadingWidth = totalWidth - trailingWidth - spacing
        if leadingWidth < minLeadingWidth {
            let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
            let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
            return CGSize(width: totalWidth, height: h0 + spacing + h1)
        }

        let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil)).height
        let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil)).height
        return CGSize(width: totalWidth, height: max(h0, h1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let totalWidth = resolvedWidth(bounds.width)

        guard subviews.count == 2 else {
            var y = bounds.minY
            for (idx, subview) in subviews.enumerated() {
                if idx > 0 { y += spacing }
                let h = subview.sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
                subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: totalWidth, height: h))
                y += h
            }
            return
        }

        let leadingWidth = totalWidth - trailingWidth - spacing
        if leadingWidth < minLeadingWidth {
            let h0 = subviews[0].sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
            let h1 = subviews[1].sizeThatFits(ProposedViewSize(width: totalWidth, height: nil)).height
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: totalWidth, height: h0))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + h0 + spacing), anchor: .topLeading, proposal: ProposedViewSize(width: totalWidth, height: h1))
            return
        }

        let rowHeight = bounds.height
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leadingWidth, height: rowHeight)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + leadingWidth + spacing, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: trailingWidth, height: rowHeight)
        )
    }
}

/// 动态卡片网格布局：根据容器宽度自动计算列数（最多不超过卡片数），同行等高对齐，尾行不足自动平铺拉满不留白
struct AdaptiveCardGridLayout: Layout {
    var minCardWidth: CGFloat = 330
    var spacing: CGFloat = 12

    private func resolvedWidth(_ width: CGFloat?, count: Int) -> CGFloat {
        guard let width else { return minCardWidth }
        // SwiftUI 用无穷大探测最大尺寸，按所有卡片恰好排成一行的宽度测量。
        guard width.isFinite else {
            return CGFloat(count) * minCardWidth + CGFloat(count - 1) * spacing
        }
        return max(0, width)
    }

    private func computeRows(count: Int, totalWidth: CGFloat) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let capacity = (totalWidth + spacing) / (minCardWidth + spacing)
        let cols = Int(min(CGFloat(count), max(1, capacity)))
        var rows: [Range<Int>] = []
        var start = 0
        while start < count {
            let end = min(count, start + cols)
            rows.append(start..<end)
            start = end
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let totalWidth = resolvedWidth(proposal.width, count: subviews.count)
        let rows = computeRows(count: subviews.count, totalWidth: totalWidth)

        var totalHeight: CGFloat = 0
        for (rowIdx, range) in rows.enumerated() {
            if rowIdx > 0 { totalHeight += spacing }
            let rowCount = range.count
            let cellWidth = (totalWidth - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount)
            var rowHeight: CGFloat = 0
            for i in range {
                let h = subviews[i].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
                rowHeight = max(rowHeight, h)
            }
            totalHeight += rowHeight
        }
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let totalWidth = resolvedWidth(bounds.width, count: subviews.count)
        let rows = computeRows(count: subviews.count, totalWidth: totalWidth)

        var y = bounds.minY
        for (rowIdx, range) in rows.enumerated() {
            if rowIdx > 0 { y += spacing }
            let rowCount = range.count
            let cellWidth = (totalWidth - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount)
            var rowHeight: CGFloat = 0
            for i in range {
                let h = subviews[i].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
                rowHeight = max(rowHeight, h)
            }

            var x = bounds.minX
            for i in range {
                subviews[i].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: cellWidth, height: rowHeight)
                )
                x += cellWidth + spacing
            }
            y += rowHeight
        }
    }
}
