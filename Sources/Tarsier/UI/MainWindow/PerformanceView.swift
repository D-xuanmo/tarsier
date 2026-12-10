import SwiftUI

private enum CPUChartDisplayMode: String, CaseIterable {
    case combined = "综合视图"
    case logicalCores = "逻辑处理器"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .combined: return L10n.t("综合视图", "Overall")
        case .logicalCores: return L10n.t("逻辑处理器", "Logical Cores")
        }
    }
}

struct PerformanceView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var navigation: SystemMonitor.NavigationState
    @ObservedObject private var settings = AppSettings.shared
    @State private var hoveredTab: PerformanceSubTab? = nil
    @State private var cpuChartMode: CPUChartDisplayMode = .combined
    @State private var appEnergyScope: AppEnergyScope = .live
    @State private var showAllEnergyApps: Bool = false
    @State private var hoveredEnergyGroupKey: String? = nil

    private static let energySinceFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.navigation = monitor.navigation
    }

    private var timeWindowLabel: String {
        let secs = Int(round(Double(monitor.ringCapacity) * max(0.5, settings.refreshInterval)))
        return L10n.t("\(secs) 秒", "\(secs)s")
    }

    var body: some View {
        HStack(spacing: 0) {
            // 左侧硬件子项列表（带迷你实时折线图）
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(PerformanceSubTab.allCases) { tab in
                        sidebarMetricCard(for: tab)
                    }
                }
                .padding(12)
            }
            .frame(width: 244)

            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(width: 1)

            // 右侧硬件详情面板
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch navigation.activePerfTab {
                    case .cpu: cpuDetail
                    case .memory: memoryDetail
                    case .disk: diskDetail
                    case .network: networkDetail
                    case .gpu: gpuDetail
                    case .battery: batteryDetail
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Left Sidebar Subsystem Cards (Argus Style with Sparklines)

    private func sidebarMetricCard(for tab: PerformanceSubTab) -> some View {
        let isSelected = navigation.activePerfTab == tab
        let isHovered = hoveredTab == tab
        let accent = tabAccent(for: tab)

        return Button {
            navigation.activePerfTab = tab
        } label: {
            HStack(spacing: 10) {
                sidebarMiniChart(for: tab, accent: accent)
                    .frame(width: 50, height: 34)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(tab.localizedTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Text(summaryValue(for: tab))
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(isSelected ? accent : .primary)
                            .lineLimit(1)
                    }
                    Text(summarySubtitle(for: tab))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tarsierGlassCard(cornerRadius: 10, interactive: isSelected)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.6) : (isHovered ? accent.opacity(0.28) : Color.clear),
                        lineWidth: isSelected ? 1.25 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
        }
    }

    @ViewBuilder
    private func sidebarMiniChart(for tab: PerformanceSubTab, accent: Color) -> some View {
        switch tab {
        case .cpu:
            SmoothWaveChart(
                primary: monitor.cpuHistory,
                secondary: monitor.cpuSysHistory,
                primaryColor: accent,
                secondaryColor: TarsierPalette.cpuSystem,
                maxValue: 100,
                showBorder: true,
                secondaryDashed: true,
                lineWidth: 1.25
            )
        case .memory:
            SmoothWaveChart(
                primary: monitor.memHistory,
                primaryColor: accent,
                maxValue: 100,
                showBorder: true,
                lineWidth: 1.25
            )
        case .disk:
            SmoothWaveChart(
                primary: monitor.diskReadHistory,
                secondary: monitor.diskWriteHistory,
                primaryColor: accent,
                secondaryColor: TarsierPalette.memory,
                maxValue: 0,
                showBorder: true,
                secondaryDashed: true,
                lineWidth: 1.25
            )
        case .network:
            SmoothWaveChart(
                primary: monitor.netDownHistory,
                secondary: monitor.netUpHistory,
                primaryColor: accent,
                secondaryColor: TarsierPalette.cpu,
                maxValue: 0,
                showBorder: true,
                secondaryDashed: true,
                lineWidth: 1.25
            )
        case .gpu:
            SmoothWaveChart(
                primary: monitor.gpuHistory,
                primaryColor: accent,
                maxValue: 100,
                showBorder: true,
                lineWidth: 1.25
            )
        case .battery:
            SmoothWaveChart(
                primary: monitor.batteryPowerHistory,
                primaryColor: accent,
                maxValue: 0,
                showBorder: true,
                lineWidth: 1.25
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
        }
    }

    // MARK: - 1. CPU Detail (Argus-Inspired Per-Core Line Graphs & Full Specs)

    private struct CoreChartTile: Identifiable {
        let id: String
        let label: String
        let badge: String?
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
            // 顶部标题与模式切换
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

                // 视图模式切换：综合视图 / 逻辑处理器每核折线网格
                TarsierSegmentedControl(
                    options: CPUChartDisplayMode.allCases,
                    selection: $cpuChartMode,
                    title: \.localizedTitle,
                    size: .compact
                )

                Text(String(format: "%.1f%%", cpu.totalUsage))
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.cpu)
                    .frame(minWidth: 78, alignment: .trailing)
            }

            if cpuChartMode == .combined {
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
                        primary: monitor.cpuHistory,
                        secondary: monitor.cpuSysHistory,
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
                        timeWindowLabel: timeWindowLabel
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
                                history: monitor.clusterHistory(for: cluster.id),
                                color: clusterAccentColor(for: cluster.kind)
                            )
                        }
                    }
                }

                // 每核心实时折线小图网格（紧凑展示全核折线）
                if !cpu.coreUsages.isEmpty {
                    perCoreLineChartsSection(cpu: cpu, largeMode: false)
                }
            } else {
                // 逻辑处理器模式：全屏大号每核折线网格（Argus / 任务管理器风格）
                if !cpu.coreUsages.isEmpty {
                    perCoreLineChartsSection(cpu: cpu, largeMode: true)
                }
            }

            // 下方左右分栏：左侧实时指标 KPI + 右侧硬件规格键值表
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("实时运行指标", "Live Metrics"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(L10n.t("利用率", "Utilization"), String(format: "%.1f%%", cpu.totalUsage), TarsierPalette.cpu)
                        statTile(L10n.t("CPU 温度", "CPU Temp"), cpu.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--", tempTint(cpu.temperatureC))
                        statTile(L10n.t("进程数", "Processes"), monitor.processes.isEmpty ? "--" : formatCount(monitor.processes.count), .primary)
                        statTile(L10n.t("线程总数", "Threads"), totalThreads > 0 ? formatCount(totalThreads) : "--", .primary)
                        statTile(L10n.t("句柄总数", "Handles"), totalHandles > 0 ? formatCount(totalHandles) : "--", .primary)
                        statTile(L10n.t("正常运行时间", "Uptime"), formatUptime(cpu.uptimeSeconds), .primary)
                        statTile(L10n.t("负载均值 (1/5/15m)", "Load Avg (1/5/15m)"), String(format: "%.2f / %.2f / %.2f", cpu.loadAverage.0, cpu.loadAverage.1, cpu.loadAverage.2), .secondary)
                        statTile(L10n.t("用户态 / 内核态", "User / System"), String(format: "%.1f%% / %.1f%%", cpu.userUsage, cpu.systemUsage), TarsierPalette.cpuSystem)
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

    private func clusterCurveCard(title: String, valueText: String, history: [Double], color: Color) -> some View {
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
                primary: history,
                primaryColor: color,
                maxValue: 100,
                showGrid: true,
                showVerticalGrid: true,
                showBorder: true,
                showEndpointDot: true,
                lineWidth: 1.5
            )
            .frame(height: 68)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .tarsierGlassCard(cornerRadius: 11)
    }

    private func perCoreLineChartsSection(cpu: CPUMetrics, largeMode: Bool) -> some View {
        let total = cpu.coreUsages.count
        let hasHybrid = cpu.isHybridTopology
        let colsCount = largeMode ? (total <= 8 ? 2 : (total <= 12 ? 3 : 4)) : (total <= 8 ? 4 : 5)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: colsCount)
        let chartHeight: CGFloat = largeMode ? 88 : 52

        // 统一组装带唯一标识的卡片数组，避免同一 LazyVGrid 内多个 ForEach 使用重复 id: \.self 导致卡片丢失
        let tiles: [CoreChartTile]
        if hasHybrid {
            var built: [CoreChartTile] = []
            built.reserveCapacity(total)
            for cluster in cpu.clusters {
                let code = cluster.displayShortCode
                let badge = cluster.kind.localizedShortBadge
                let accent = clusterAccentColor(for: cluster.kind)
                for offset in 0..<cluster.coreCount {
                    built.append(CoreChartTile(
                        id: "\(cluster.id)-core-\(offset)",
                        label: "\(code)\(offset + 1)",
                        badge: badge,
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
                    badge: nil,
                    usageIndex: idx,
                    color: TarsierPalette.cpu
                )
            }
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(largeMode
                     ? L10n.t("所有逻辑处理器实时折线 (\(total) 核)", "All Logical Processors (\(total) Cores)")
                     : L10n.t("各核心实时折线", "Per-Core Activity"))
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
                        badge: tile.badge,
                        usage: idx < cpu.coreUsages.count ? cpu.coreUsages[idx] : 0,
                        history: idx < monitor.coreHistories.count ? monitor.coreHistories[idx] : [],
                        color: tile.color,
                        chartHeight: chartHeight,
                        showBadge: largeMode && tile.badge != nil
                    )
                }
            }
        }
        .padding(14)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func coreLineChartTile(
        label: String,
        badge: String?,
        usage: Double,
        history: [Double],
        color: Color,
        chartHeight: CGFloat,
        showBadge: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                if showBadge, let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(color)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(color.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 2)
                Text(String(format: "%.0f%%", usage))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(usage >= 80 ? TarsierPalette.warning : color)
            }

            SmoothWaveChart(
                primary: history,
                primaryColor: usage >= 85 ? TarsierPalette.disk : color,
                maxValue: 100,
                showGrid: true,
                showVerticalGrid: showBadge,
                showBorder: true,
                showEndpointDot: showBadge,
                lineWidth: showBadge ? 1.55 : 1.3
            )
            .frame(height: chartHeight)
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
                    primary: monitor.memHistory,
                    primaryColor: TarsierPalette.memory,
                    maxValue: 100,
                    showGrid: true,
                    showVerticalGrid: true,
                    showBorder: true,
                    showScaleLabels: true,
                    showEndpointDot: true,
                    lineWidth: 1.8,
                    unitLabel: "%",
                    timeWindowLabel: timeWindowLabel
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

            // 下方左右分栏：详细统计 + 虚拟内存/Swap 规格
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("内存明细", "Memory Breakdown"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(L10n.t("使用中", "Used"), ByteFormat.memory(mem.usedBytes), TarsierPalette.memory)
                        statTile(L10n.t("可用内存", "Available"), ByteFormat.memory(mem.availableBytes), TarsierPalette.battery)
                        statTile(L10n.t("App 内存", "App Memory"), ByteFormat.memory(mem.appBytes), TarsierPalette.cpu)
                        statTile(L10n.t("联动内存", "Wired"), ByteFormat.memory(mem.wiredBytes), TarsierPalette.memory)
                        statTile(L10n.t("已压缩", "Compressed"), ByteFormat.memory(mem.compressedBytes), TarsierPalette.disk)
                        statTile(L10n.t("文件缓存", "Cached Files"), ByteFormat.memory(mem.cachedBytes), TarsierPalette.battery)
                        statTile(L10n.t("可清除", "Purgeable"), ByteFormat.memory(mem.purgeableBytes), .secondary)
                        statTile(L10n.t("Swap 已用", "Swap Used"), ByteFormat.memory(mem.swapUsedBytes), mem.swapUsedBytes > 0 ? TarsierPalette.warning : .secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("虚拟内存与分页统计", "Virtual Memory & Paging"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    specRow(L10n.t("总物理内存", "Total Physical"), ByteFormat.memory(mem.totalBytes))
                    specRow(L10n.t("内核页大小", "Kernel Page Size"), formatCache(mem.pageSizeBytes))
                    specRow(L10n.t("活跃内存", "Active"), ByteFormat.memory(mem.activeBytes))
                    specRow(L10n.t("非活跃内存", "Inactive"), ByteFormat.memory(mem.inactiveBytes))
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
                .padding(14)
                .frame(width: 310, alignment: .leading)
                .tarsierGlassCard(cornerRadius: 12)
            }

            if !topMemProcs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("内存占用 Top 5 进程", "Top 5 Processes by Memory"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(topMemProcs) { proc in
                        HStack(spacing: 8) {
                            Image(nsImage: monitor.icon(for: proc.bundlePath, executablePath: proc.executablePath))
                                .resizable()
                                .frame(width: 15, height: 15)
                            Text(proc.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(verbatim: "PID \(proc.pid)")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text(ByteFormat.memory(proc.memoryBytes))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(TarsierPalette.memory)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            monitor.selectedPid = proc.pid
                            monitor.selectNav(.processes)
                        }
                    }
                }
                .padding(14)
                .tarsierGlassCard(cornerRadius: 12)
            }
        }
    }

    // MARK: - 3. Disk Detail

    private var diskDetail: some View {
        let disk = monitor.disk
        let totalIOPS = disk.readIOPS + disk.writeIOPS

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
                    HStack(spacing: 8) {
                        infoChip(L10n.format("已用 %.1f%%", "Used %.1f%%", disk.spaceUsedPercentage), accent: disk.spaceUsedPercentage > 85 ? TarsierPalette.warning : TarsierPalette.disk)
                        if let temp = disk.smartTemperatureC {
                            infoChip(String(format: "SSD %.0f°C", temp), accent: tempTint(temp))
                        }
                        if let pct = disk.smartPercentageUsed {
                            infoChip(L10n.t("SMART 磨损 \(pct)%", "SMART Wear \(pct)%"), accent: pct > 80 ? TarsierPalette.danger : TarsierPalette.battery)
                        }
                    }
                }
                Spacer()
                Text(L10n.t(
                    "读 \(ByteFormat.speedCompact(disk.readBytesPerSec)) · 写 \(ByteFormat.speedCompact(disk.writeBytesPerSec))",
                    "R \(ByteFormat.speedCompact(disk.readBytesPerSec)) · W \(ByteFormat.speedCompact(disk.writeBytesPerSec))"
                ))
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(TarsierPalette.disk)
            }

            // 磁盘吞吐量折线图
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("磁盘传输速率 (MB/s)", "Disk Transfer Rate (MB/s)"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 14) {
                        legendItem(color: TarsierPalette.disk, label: L10n.t("读取 \(ByteFormat.speed(disk.readBytesPerSec))", "Read \(ByteFormat.speed(disk.readBytesPerSec))"))
                        legendItem(color: TarsierPalette.memory, label: L10n.t("写入 \(ByteFormat.speed(disk.writeBytesPerSec))", "Write \(ByteFormat.speed(disk.writeBytesPerSec))"), dashed: true)
                    }
                    .font(.system(size: 11).monospacedDigit())
                }

                SmoothWaveChart(
                    primary: monitor.diskReadHistory,
                    secondary: monitor.diskWriteHistory,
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
                    timeWindowLabel: timeWindowLabel
                )
                .frame(height: 165)
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            // 下方左右两栏独立纵向排列：避免上下两行卡片高度不同产生大块空白间隙
            HStack(alignment: .top, spacing: 12) {
                // 左栏：IOPS 折线图 + 实时 I/O 指标
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.t("I/O 吞吐操作 (IOPS)", "I/O Operations (IOPS)"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(L10n.format("%.0f ops/s · 延迟 %.2f ms", "%.0f ops/s · Latency %.2f ms", totalIOPS, disk.avgLatencyMs))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        SmoothWaveChart(
                            primary: monitor.diskIOPSHistory,
                            primaryColor: TarsierPalette.cpu,
                            maxValue: 0,
                            showGrid: true,
                            showVerticalGrid: true,
                            showBorder: true,
                            showScaleLabels: true,
                            showEndpointDot: true,
                            lineWidth: 1.5,
                            unitLabel: "IOPS",
                            timeWindowLabel: timeWindowLabel
                        )
                        .frame(height: 124)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("实时 I/O 指标", "Live I/O Metrics"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            statTile(L10n.t("读取速率", "Read Speed"), ByteFormat.speed(disk.readBytesPerSec), TarsierPalette.disk)
                            statTile(L10n.t("写入速率", "Write Speed"), ByteFormat.speed(disk.writeBytesPerSec), TarsierPalette.memory)
                            statTile(L10n.t("读取 / 写入 IOPS", "Read / Write IOPS"), String(format: "%.0f / %.0f", disk.readIOPS, disk.writeIOPS), TarsierPalette.cpu)
                            statTile(L10n.t("平均响应延迟", "Avg Latency"), String(format: "%.2f ms", disk.avgLatencyMs), disk.avgLatencyMs > 10 ? TarsierPalette.warning : TarsierPalette.battery)
                            statTile(L10n.t("本次开机累计读", "Total Read (Boot)"), ByteFormat.memory(disk.totalReadBytes), .primary)
                            statTile(L10n.t("本次开机累计写", "Total Write (Boot)"), ByteFormat.memory(disk.totalWriteBytes), .primary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)
                }
                .frame(maxWidth: .infinity)

                // 右栏：卷空间使用 + 驱动器与 SMART 信息
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(L10n.t("卷空间使用", "Volume Capacity"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1f%%", disk.spaceUsedPercentage))
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(TarsierPalette.disk)
                        }
                        segmentedCompositionBar(segments: [
                            (Double(disk.usedSpaceBytes), TarsierPalette.disk),
                            (Double(disk.availableSpaceBytes), Color.primary.opacity(0.08))
                        ])
                        .frame(height: 12)

                        specRow(L10n.t("卷名称", "Volume"), disk.volumeName)
                        specRow(L10n.t("已用空间", "Used"), ByteFormat.memory(disk.usedSpaceBytes))
                        specRow(L10n.t("可用空间", "Available"), ByteFormat.memory(disk.availableSpaceBytes))
                        specRow(L10n.t("总容量", "Total"), ByteFormat.memory(disk.totalSpaceBytes))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("驱动器与 SMART 信息", "Drive & SMART Info"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        specRow(L10n.t("控制器 / 型号", "Controller / Model"), disk.localizedSmartStatus)
                        specRow(L10n.t("文件系统", "File System"), "APFS (NVMe)")
                        specRow(L10n.t("SSD 温度", "SSD Temp"), disk.smartTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--")
                        specRow(L10n.t("SMART 寿命已用", "SMART Wear"), disk.smartPercentageUsed.map { "\($0)%" } ?? L10n.t("良好", "Healthy"))
                        specRow(L10n.t("累计通电时长", "Power-On Hours"), disk.smartPowerOnHours.map { L10n.t("\($0) 小时", "\($0) hrs") } ?? "--")
                        specRow(L10n.t("开机读 / 写操作数", "Read / Write Ops"), "\(formatCompactInt(disk.totalReadOps)) / \(formatCompactInt(disk.totalWriteOps))")
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)
                }
                .frame(width: 310)
            }
        }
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
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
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
                    timeWindowLabel: timeWindowLabel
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
                statTile(L10n.t("实时下载", "Download"), ByteFormat.speed(net.downBytesPerSec), TarsierPalette.network)
                statTile(L10n.t("实时上传", "Upload"), ByteFormat.speed(net.upBytesPerSec), TarsierPalette.cpu)
                statTile(L10n.t("收 / 发包速率", "Packets In / Out"), String(format: "%.0f / %.0f pkt/s", net.packetsInPerSec, net.packetsOutPerSec), .primary)
                statTile(L10n.t("本次开机累计下载", "Total Down (Boot)"), ByteFormat.memory(net.totalDownBytes), .primary)
                statTile(L10n.t("本次开机累计上传", "Total Up (Boot)"), ByteFormat.memory(net.totalUpBytes), .primary)
                statTile(L10n.t("活跃网络接口", "Active Interfaces"), L10n.t("\(net.interfaces.count) 个", "\(net.interfaces.count)"), .secondary)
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

    // MARK: - 5. GPU Detail (Argus 2x2 Multi-Engine View)

    private var gpuDetail: some View {
        let gpu = monitor.gpu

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
                        infoChip(L10n.t("Metal / 统一内存", "Metal / Unified Memory"), accent: .secondary)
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

            // 2x2 图形引擎多图网格（对标 Argus GPU 监控页）
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                gpuEngineCard(
                    title: L10n.t("设备总利用率", "Device Utilization"),
                    valueText: String(format: "%.0f%%", gpu.utilizationPercent),
                    history: monitor.gpuHistory,
                    color: TarsierPalette.gpu,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("渲染引擎", "Renderer Engine"),
                    valueText: String(format: "%.0f%%", gpu.rendererPercent),
                    history: monitor.gpuRendererHistory,
                    color: TarsierPalette.memory,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("几何处理引擎", "Tiler Engine"),
                    valueText: String(format: "%.0f%%", gpu.tilerPercent),
                    history: monitor.gpuTilerHistory,
                    color: TarsierPalette.disk,
                    maxValue: 100,
                    unitLabel: "%"
                )
                gpuEngineCard(
                    title: L10n.t("显存已用", "VRAM In Use"),
                    valueText: ByteFormat.memory(gpu.inUseMemoryBytes),
                    history: monitor.gpuMemoryGBHistory,
                    color: TarsierPalette.cpu,
                    maxValue: 0,
                    unitLabel: "GB"
                )
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.t("实时图形指标", "Live Graphics Metrics"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        statTile(L10n.t("设备总负载", "Total Load"), String(format: "%.0f%%", gpu.utilizationPercent), TarsierPalette.gpu)
                        statTile(L10n.t("渲染 / 几何引擎", "Renderer / Tiler"), String(format: "%.0f%% / %.0f%%", gpu.rendererPercent, gpu.tilerPercent), TarsierPalette.memory)
                        statTile(L10n.t("显存已用", "VRAM In Use"), ByteFormat.memory(gpu.inUseMemoryBytes), TarsierPalette.cpu)
                        statTile(L10n.t("显存已分配", "VRAM Allocated"), ByteFormat.memory(gpu.allocMemoryBytes), .secondary)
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
                    specRow(L10n.t("GPU 温度", "GPU Temp"), gpu.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--")
                    specRow(L10n.t("显存架构", "Memory Architecture"), L10n.t("Apple 统一内存共享", "Apple Unified Memory"))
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
        history: [Double],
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
                timeWindowLabel: timeWindowLabel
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

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.t("电池功率 (W)", "Battery Power (W)"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(bat.isPresent ? bat.detailedPowerBadgeText : L10n.t("交流电", "AC Power"))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.battery)
                        .help(bat.isPresent ? bat.powerTooltipText : "")
                }
                SmoothWaveChart(
                    primary: monitor.batteryPowerHistory,
                    primaryColor: TarsierPalette.battery,
                    maxValue: 0,
                    showGrid: true,
                    showVerticalGrid: true,
                    showBorder: true,
                    showScaleLabels: true,
                    showEndpointDot: true,
                    lineWidth: 1.75,
                    unitLabel: "W",
                    timeWindowLabel: timeWindowLabel
                )
                .frame(height: 155)

                if bat.isPresent && bat.isPassthrough {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.shield")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TarsierPalette.battery)
                        Text(L10n.t(
                            "电源直通中：适配器直接供电，电池不充不放（0W）",
                            "AC Direct: Powered by adapter, battery idle (0W)"
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TarsierPalette.battery.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(14)
            .tarsierGlassCard(cornerRadius: 12)

            if bat.isPresent {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("实时电源状态", "Live Power Status"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            statTile(L10n.t("电池功率", "Battery Power"), bat.powerTileValueText, TarsierPalette.battery)
                                .help(bat.powerTooltipText)
                            statTile(L10n.t("电池电压", "Voltage"), voltageV > 0 ? String(format: "%.2f V", voltageV) : "--", TarsierPalette.cpu)
                            statTile(L10n.t("电池电流", "Current"), formatBatteryCurrent(bat), TarsierPalette.memory)
                            statTile(L10n.t("电池温度", "Temperature"), bat.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--", tempTint(bat.temperatureC))
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(L10n.t("电池最大容量健康度", "Maximum Capacity Health"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(bat.healthPercentage)%")
                                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(bat.healthPercentage < 80 ? TarsierPalette.warning : TarsierPalette.battery)
                            }
                            segmentedCompositionBar(segments: [
                                (healthRatio, bat.healthPercentage < 80 ? TarsierPalette.warning : TarsierPalette.battery),
                                (max(0, 1.0 - healthRatio), Color.primary.opacity(0.08))
                            ])
                            .frame(height: 9)
                        }
                        .padding(.top, 2)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("电池规格与健康", "Battery Specs & Health"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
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
                    .padding(14)
                    .frame(width: 310, alignment: .leading)
                    .tarsierGlassCard(cornerRadius: 12)
                }
            }

            appEnergyRankingCard
        }
        .onAppear {
            monitor.refreshBatteryEnergyNow()
        }
    }

    private var appEnergyRankingCard: some View {
        let hasHW = monitor.hasHardwareAppEnergy
        let effectiveScope: AppEnergyScope = hasHW ? appEnergyScope : .live

        let sortedItems: [AppEnergyItem] = {
            switch effectiveScope {
            case .live:
                return monitor.appEnergyItems
                    .filter { $0.processCount > 0 }
                    .sorted { a, b in
                        if hasHW {
                            if a.livePowerWatts != b.livePowerWatts { return a.livePowerWatts > b.livePowerWatts }
                        } else {
                            if a.liveEnergyImpact != b.liveEnergyImpact { return a.liveEnergyImpact > b.liveEnergyImpact }
                        }
                        if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                        return a.totalEnergyWh > b.totalEnergyWh
                    }
            case .cumulative:
                return monitor.appEnergyItems
                    .filter { $0.totalEnergyWh >= 0.0005 || $0.livePowerWatts >= 0.0005 }
                    .sorted { a, b in
                        if a.totalEnergyWh != b.totalEnergyWh { return a.totalEnergyWh > b.totalEnergyWh }
                        return a.livePowerWatts > b.livePowerWatts
                    }
            }
        }()

        let visibleItems = showAllEnergyApps ? sortedItems : Array(sortedItems.prefix(10))
        let maxLivePower = max(0.05, sortedItems.first?.livePowerWatts ?? 0.05)
        let maxTotalWh = max(0.01, sortedItems.first?.totalEnergyWh ?? 0.01)
        let maxImpact = max(10.0, sortedItems.first?.liveEnergyImpact ?? 10.0)

        return VStack(alignment: .leading, spacing: 10) {
            // 卡片顶栏
            HStack(spacing: 8) {
                Text(L10n.t("应用耗电排行", "App Energy Usage"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if hasHW {
                    let summaryText = effectiveScope == .live
                        ? L10n.t("合计 \(EnergyFormat.watts(monitor.totalObservedAppPowerWatts))", "Total \(EnergyFormat.watts(monitor.totalObservedAppPowerWatts))")
                        : L10n.t("累计 \(EnergyFormat.wattHours(monitor.totalObservedAppEnergyWh))", "Total \(EnergyFormat.wattHours(monitor.totalObservedAppEnergyWh))")
                    infoChip(summaryText, accent: TarsierPalette.battery)

                    if effectiveScope == .cumulative, let since = monitor.appEnergySinceDate {
                        let timeStr = Self.energySinceFormatter.string(from: since)
                        infoChip(L10n.t("统计自 \(timeStr)", "Since \(timeStr)"), accent: .secondary)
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

            if visibleItems.isEmpty {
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
                VStack(spacing: 2) {
                    ForEach(visibleItems) { item in
                        appEnergyRow(
                            item: item,
                            hasHW: hasHW,
                            effectiveScope: effectiveScope,
                            maxLivePower: maxLivePower,
                            maxTotalWh: maxTotalWh,
                            maxImpact: maxImpact
                        )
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

    private func appEnergyRow(
        item: AppEnergyItem,
        hasHW: Bool,
        effectiveScope: AppEnergyScope,
        maxLivePower: Double,
        maxTotalWh: Double,
        maxImpact: Double
    ) -> some View {
        let isHovered = hoveredEnergyGroupKey == item.groupKey
        let share = effectiveScope == .live ? item.liveShare : item.totalShare
        let sharePercent = Int(round(share * 100.0))
        let isHighPower = hasHW ? item.livePowerWatts >= 1.0 : item.liveEnergyImpact >= 60.0
        let barTint: Color = (effectiveScope == .live && isHighPower) ? TarsierPalette.warning : TarsierPalette.battery
        let canInspect = item.processCount > 0

        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(nsImage: monitor.icon(for: item.bundlePath, executablePath: item.executablePath))
                    .resizable()
                    .frame(width: 17, height: 17)
                    .opacity(canInspect ? 1.0 : 0.6)

                Text(item.appName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(canInspect ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if item.processCount > 1 {
                    Text("\(item.processCount)")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.secondary)
                } else if !canInspect {
                    Text(L10n.t("已退出", "Exited"))
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.tertiary)
                }

                if item.isRosetta {
                    Text("Rosetta")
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
                segmentedCompositionBar(segments: [
                    (max(0, share), barTint),
                    (max(0, 1.0 - share), Color.primary.opacity(0.08))
                ])
                .frame(height: 6)

                Text(share > 0 && sharePercent == 0 ? "<1%" : "\(sharePercent)%")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
            }
            .frame(width: 108, alignment: .leading)

            if hasHW {
                if effectiveScope == .live {
                    HeatMetricCell(
                        text: EnergyFormat.watts(item.livePowerWatts),
                        ratio: item.livePowerWatts / maxLivePower,
                        tint: isHighPower ? TarsierPalette.warning : TarsierPalette.battery,
                        highlightText: isHighPower
                    )
                    .frame(width: 78)

                    Text(EnergyFormat.wattHours(item.totalEnergyWh))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)
                } else {
                    Text(canInspect ? EnergyFormat.watts(item.livePowerWatts) : "—")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isHighPower ? TarsierPalette.warning : .secondary)
                        .lineLimit(1)
                        .frame(width: 78, alignment: .trailing)

                    HeatMetricCell(
                        text: EnergyFormat.wattHours(item.totalEnergyWh),
                        ratio: item.totalEnergyWh / maxTotalWh,
                        tint: TarsierPalette.battery,
                        highlightText: item.totalShare >= 0.25
                    )
                    .frame(width: 78)
                }
            } else {
                HeatMetricCell(
                    text: String(format: "%.1f", item.liveEnergyImpact),
                    ratio: item.liveEnergyImpact / maxImpact,
                    tint: isHighPower ? TarsierPalette.warning : TarsierPalette.battery,
                    highlightText: isHighPower
                )
                .frame(width: 78)
            }

            Text(canInspect ? EnergyFormat.wakeups(item.wakeupsPerSec) : "—")
                .font(.system(size: 11, weight: item.wakeupsPerSec >= 150 ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(item.wakeupsPerSec >= 150 ? TarsierPalette.warning : .secondary)
                .lineLimit(1)
                .frame(width: 66, alignment: .trailing)

            Text(canInspect ? String(format: "%.1f%%", item.cpuPercent) : "—")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(item.cpuPercent >= 25 ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered && canInspect ? TarsierPalette.subtleSurface : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredEnergyGroupKey = hovering ? item.groupKey : (hoveredEnergyGroupKey == item.groupKey ? nil : hoveredEnergyGroupKey)
        }
        .onTapGesture {
            guard canInspect else { return }
            monitor.selectedPid = item.primaryPid
            monitor.selectNav(.processes)
        }
        .help(canInspect ? L10n.t("点击在进程列表中查看 \(item.appName)", "Click to inspect \(item.appName) in Processes") : "")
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

    private func statTile(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.system(size: 14, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func specRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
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
        }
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
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if days > 0 {
            return L10n.format("%d天 %02d:%02d:%02d", "%dd %02d:%02d:%02d", days, hours, mins, secs)
        }
        return String(format: "%02d:%02d:%02d", hours, mins, secs)
    }
}
