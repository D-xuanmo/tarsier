import SwiftUI
import AppKit

/// 12 列网格精确宽度换算工具（保证 2+2+2+6、4+4+4、6+6、12 亚像素对齐）
enum PopoverBentoGridMath {
    static func itemWidth(
        span: Int,
        totalWidth: CGFloat,
        spacing: CGFloat = PopoverLayoutConfig.gridSpacing,
        columns: Int = PopoverLayoutConfig.gridColumnCount
    ) -> CGFloat {
        let clampedSpan = max(1, min(columns, span))
        let unit = (totalWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        return max(0, CGFloat(clampedSpan) * unit + CGFloat(clampedSpan - 1) * spacing)
    }

    static func approximateColumns(
        forWidth width: CGFloat,
        totalWidth: CGFloat,
        spacing: CGFloat = PopoverLayoutConfig.gridSpacing,
        columns: Int = PopoverLayoutConfig.gridColumnCount
    ) -> Double {
        let unit = (totalWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        let pitch = unit + spacing
        guard pitch > 0 else { return 1 }
        let cols = Double((max(0, width) + spacing) / pitch)
        return max(1, min(Double(columns), cols))
    }
}

/// 悬浮面板硬件与工具小组件统一渲染器（同时供真实浮窗与设置页 1:1 实时排版画布复用）
struct PopoverAtomicWidgetView: View {
    @Environment(\.colorScheme) private var colorScheme
    let kind: PopoverWidgetKind
    let span: Int
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var toolManager: SystemToolManager
    var isEditorPreview: Bool = false
    var onOpenMainWindow: ((MainNavTab, PerformanceSubTab?) -> Void)? = nil

    @State private var isHovered: Bool = false

    var body: some View {
        Group {
            if let toolID = kind.systemToolID {
                quickToolWidget(toolID: toolID)
            } else {
                switch kind {
                case .cpu:
                    cpuCard
                case .memory:
                    memoryCard
                case .network:
                    networkCard
                case .disk:
                    diskCard
                case .gpu:
                    gpuCard
                case .battery:
                    batteryCard
                case .thermal:
                    thermalCard
                default:
                    EmptyView()
                }
            }
        }
        .onHover { hovering in
            if !isEditorPreview {
                isHovered = hovering
            }
        }
    }

    // MARK: - Surface Styling

    private var cardFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.085 : 0.055)
            : Color.white.opacity(isHovered ? 0.85 : 0.62)
    }

    private var cardBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.16 : 0.09)
            : Color.black.opacity(isHovered ? 0.11 : 0.065)
    }

    private func clickableCard<Content: View>(
        tab: PerformanceSubTab,
        cornerRadius: CGFloat = 11,
        padding: CGFloat = 9,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            guard !isEditorPreview else { return }
            onOpenMainWindow?(.performance, tab)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                content()
            }
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(cardFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 1. Charts Category (6 / 12)

    private var cpuCard: some View {
        clickableCard(tab: .cpu) {
            if span >= 12 {
                HStack(spacing: 6) {
                    Label("CPU", systemImage: "cpu")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let cluster = monitor.cpu.popoverClusterUsageSummary {
                        Text(cluster)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let temp = monitor.cpu.temperatureC {
                        Text(String(format: "%.0f°C", temp))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(String(format: "%.1f%%", monitor.cpu.totalUsage))
                        .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                }
                SmoothWaveChart(
                    primary: monitor.cpuHistory,
                    secondary: monitor.cpuSysHistory,
                    primaryColor: TarsierPalette.cpu,
                    secondaryColor: TarsierPalette.cpuSystem,
                    maxValue: 100
                )
                .frame(height: 32)
                HStack {
                    Text(L10n.format(
                        "用户 %.1f%% · 系统 %.1f%% · 空闲 %.1f%%",
                        "User %.1f%% · Sys %.1f%% · Idle %.1f%%",
                        monitor.cpu.userUsage,
                        monitor.cpu.systemUsage,
                        max(0, 100 - monitor.cpu.totalUsage)
                    ))
                    Spacer()
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                HStack {
                    Label("CPU", systemImage: "cpu")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f%%", monitor.cpu.totalUsage))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                }
                SmoothWaveChart(
                    primary: monitor.cpuHistory,
                    secondary: monitor.cpuSysHistory,
                    primaryColor: TarsierPalette.cpu,
                    secondaryColor: TarsierPalette.cpuSystem,
                    maxValue: 100
                )
                .frame(height: 28)
                Text(cpuSubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var memoryCard: some View {
        clickableCard(tab: .memory) {
            if span >= 12 {
                HStack(spacing: 6) {
                    Label(L10n.t("内存", "Memory"), systemImage: "memorychip")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("压力\(monitor.memory.pressure.localizedTitle)", monitor.memory.pressure.localizedTitle))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(pressureColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(pressureColor.opacity(0.13), in: Capsule())
                    Spacer()
                    Text("\(ByteFormat.memoryCompact(monitor.memory.usedBytes)) / \(ByteFormat.memoryCompact(monitor.memory.totalBytes))")
                        .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                }
                memoryBar
                    .frame(height: 9)
                    .padding(.vertical, 8)
                HStack {
                    Text("App \(ByteFormat.memoryCompact(monitor.memory.appBytes))")
                    Spacer()
                    Text(L10n.t("联动", "Wired") + " \(ByteFormat.memoryCompact(monitor.memory.wiredBytes))")
                    Spacer()
                    Text(L10n.t("压缩", "Comp") + " \(ByteFormat.memoryCompact(monitor.memory.compressedBytes))")
                    Spacer()
                    Text("Swap \(ByteFormat.memoryCompact(monitor.memory.swapUsedBytes))")
                }
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                HStack {
                    Label(L10n.t("内存", "Memory"), systemImage: "memorychip")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(ByteFormat.memoryCompact(monitor.memory.usedBytes))/\(ByteFormat.memoryCompact(monitor.memory.totalBytes))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                memoryBar
                    .frame(height: 8)
                    .padding(.vertical, 10)
                HStack {
                    Text(L10n.t("压力\(monitor.memory.pressure.localizedTitle)", monitor.memory.pressure.localizedTitle))
                        .foregroundStyle(pressureColor)
                    Spacer()
                    Text("Swap \(ByteFormat.memoryCompact(monitor.memory.swapUsedBytes))")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11).monospacedDigit())
            }
        }
    }

    private var networkCard: some View {
        clickableCard(tab: .network) {
            if span >= 12 {
                HStack(spacing: 8) {
                    Label("\(L10n.t("网络", "Network")) · \(monitor.network.localizedPrimaryInterface)", systemImage: "wifi")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("↓ \(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.network)
                    Text("↑ \(ByteFormat.speedCompact(monitor.network.upBytesPerSec))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.cpu)
                }
                SmoothWaveChart(
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
                    primaryColor: TarsierPalette.network,
                    secondaryColor: TarsierPalette.cpu,
                    maxValue: 0
                )
                .frame(height: 32)
                HStack {
                    Text(L10n.t("下载 \(ByteFormat.speed(monitor.network.downBytesPerSec))", "Down \(ByteFormat.speed(monitor.network.downBytesPerSec))"))
                    Spacer()
                    Text(L10n.t("上传 \(ByteFormat.speed(monitor.network.upBytesPerSec))", "Up \(ByteFormat.speed(monitor.network.upBytesPerSec))"))
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                HStack {
                    Label(L10n.t("网络", "Network"), systemImage: "wifi")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("↓ \(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.network)
                }
                SmoothWaveChart(
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
                    primaryColor: TarsierPalette.network,
                    secondaryColor: TarsierPalette.cpu,
                    maxValue: 0
                )
                .frame(height: 28)
                Text("↑ \(ByteFormat.speed(monitor.network.upBytesPerSec)) · \(monitor.network.localizedPrimaryInterface)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var diskAvailableColor: Color {
        let total = monitor.disk.totalSpaceBytes
        let avail = monitor.disk.effectiveAvailableSpaceBytes
        guard total > 0 else { return .secondary }
        let ratio = Double(avail) / Double(total)
        if ratio < 0.08 || avail < 10_000_000_000 {
            return TarsierPalette.danger
        }
        if ratio < 0.15 || avail < 20_000_000_000 {
            return TarsierPalette.warning
        }
        return .secondary
    }

    private var diskSpaceTooltip: String {
        let total = monitor.disk.totalSpaceBytes
        let effectiveAvail = monitor.disk.effectiveAvailableSpaceBytes
        let immediateAvail = monitor.disk.availableSpaceBytes
        let purgeable = monitor.disk.purgeableSpaceBytes
        guard total > 0 else {
            return L10n.t("点击查看磁盘性能详情", "Click to open Disk performance details")
        }
        if purgeable >= 10_000_000 {
            return L10n.t(
                "可用 \(ByteFormat.storageDecimal(effectiveAvail))（立即可用 \(ByteFormat.storageDecimal(immediateAvail)) · 可清除 \(ByteFormat.storageDecimal(purgeable))）/ 共 \(ByteFormat.storageDecimal(total))",
                "Available \(ByteFormat.storageDecimal(effectiveAvail)) (Free \(ByteFormat.storageDecimal(immediateAvail)) · Purgeable \(ByteFormat.storageDecimal(purgeable))) / \(ByteFormat.storageDecimal(total))"
            )
        }
        return L10n.t(
            "可用 \(ByteFormat.storageDecimal(effectiveAvail)) / 共 \(ByteFormat.storageDecimal(total))",
            "Available \(ByteFormat.storageDecimal(effectiveAvail)) / \(ByteFormat.storageDecimal(total))"
        )
    }

    private var diskCard: some View {
        ZStack(alignment: .bottomTrailing) {
            clickableCard(tab: .disk) {
                if span >= 12 {
                    HStack(spacing: 8) {
                        Label(L10n.t("磁盘", "Disk"), systemImage: "internaldrive")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(L10n.t("读", "R") + " \(ByteFormat.speedCompact(monitor.disk.readBytesPerSec))")
                            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.memory)
                        Text(L10n.t("写", "W") + " \(ByteFormat.speedCompact(monitor.disk.writeBytesPerSec))")
                            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.disk)
                    }
                    SmoothWaveChart(
                        primary: monitor.diskReadHistory,
                        secondary: monitor.diskWriteHistory,
                        primaryColor: TarsierPalette.memory,
                        secondaryColor: TarsierPalette.disk,
                        maxValue: 0
                    )
                    .frame(height: 32)
                    HStack {
                        Text(L10n.t(
                            "可用 \(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes))",
                            "\(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes)) free"
                        ))
                        .foregroundStyle(diskAvailableColor)
                        Spacer()
                        Text(L10n.t(
                            "总计 \(ByteFormat.storageDecimalCompact(monitor.disk.totalSpaceBytes))",
                            "Total \(ByteFormat.storageDecimalCompact(monitor.disk.totalSpaceBytes))"
                        ))
                        .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .lineLimit(1)
                    .padding(.trailing, 24)
                } else {
                    HStack {
                        Label(L10n.t("磁盘", "Disk"), systemImage: "internaldrive")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(ByteFormat.speed(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec))
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                    }
                    SmoothWaveChart(
                        primary: monitor.diskReadHistory,
                        secondary: monitor.diskWriteHistory,
                        primaryColor: TarsierPalette.memory,
                        secondaryColor: TarsierPalette.disk,
                        maxValue: 0
                    )
                    .frame(height: 28)
                    Text(L10n.t(
                        "可用 \(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes))",
                        "\(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes)) free"
                    ))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(diskAvailableColor)
                    .lineLimit(1)
                    .padding(.trailing, 24)
                }
            }
            .help(diskSpaceTooltip)

            if !isEditorPreview {
                PopoverTrashQuickButton(monitor: monitor, storageState: monitor.storageState)
                    .padding(.trailing, 7)
                    .padding(.bottom, 6)
            }
        }
    }

    // MARK: - 2. Lightweight Status Category (4 / 6 / 12)

    private var gpuCard: some View {
        clickableCard(tab: .gpu, padding: span <= 4 ? 8 : 9) {
            if span <= 4 {
                HStack(spacing: 4) {
                    Image(systemName: "display")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TarsierPalette.gpu)
                    Text("GPU")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text(String(format: "%.0f%%", monitor.gpu.utilizationPercent))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                gpuBar.frame(height: 5).padding(.vertical, 3)
                Text(L10n.t(
                    "显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))",
                    "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"
                ))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else if span >= 12 {
                HStack(spacing: 6) {
                    Label("GPU · \(monitor.gpu.modelName)", systemImage: "display")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let temp = monitor.gpu.temperatureC {
                        Text(String(format: "%.0f°C", temp))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(String(format: "%.0f%%", monitor.gpu.utilizationPercent))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                }
                gpuBar.frame(height: 7).padding(.vertical, 4)
                HStack {
                    Text(L10n.t(
                        "显存已用 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))",
                        "VRAM In Use \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"
                    ))
                    Spacer()
                    if let temp = monitor.gpu.temperatureC {
                        Text(String(format: L10n.t("温度 %.0f°C", "Temp %.0f°C"), temp))
                    }
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                HStack {
                    Label("GPU", systemImage: "display")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.0f%%", monitor.gpu.utilizationPercent))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                }
                gpuBar.frame(height: 7).padding(.vertical, 6)
                Text(gpuSubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var gpuBar: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule()
                .fill(TarsierPalette.gpu)
                .scaleEffect(x: min(1, max(0, monitor.gpu.utilizationPercent / 100.0)), y: 1, anchor: .leading)
        }
    }

    private var batteryCard: some View {
        let lowBattery = monitor.battery.isPresent && monitor.battery.percentage <= 20
        let accent: Color = lowBattery ? TarsierPalette.danger : TarsierPalette.battery
        let iconName = monitor.battery.isCharging
            ? TarsierSymbols.batteryCharging
            : (monitor.battery.isPassthrough ? "powerplug" : TarsierSymbols.batteryLevel)

        return clickableCard(tab: .battery, padding: span <= 4 ? 8 : 9) {
            if span <= 4 {
                HStack(spacing: 4) {
                    Image(systemName: iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(L10n.t("电池", "Bat"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text(monitor.battery.isPresent ? "\(monitor.battery.percentage)%" : L10n.t("直通", "AC"))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(accent)
                }
                batteryBar(accent: accent).frame(height: 5).padding(.vertical, 3)
                Text(monitor.battery.isPresent ? monitor.battery.compactPowerText : L10n.t("交流电", "AC Power"))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                HStack(spacing: 4) {
                    Label(L10n.t("电池", "Battery"), systemImage: iconName)
                        .font(.system(size: 12, weight: span >= 12 ? .semibold : .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if monitor.battery.isPresent,
                       let capBadge = toolManager.chargeLimitPhase.compactPopoverBadgeText {
                        let badgeColor: Color = {
                            switch toolManager.chargeLimitPhase {
                            case .thermalPaused: return TarsierPalette.warning
                            case .topUpToFull: return TarsierPalette.accent
                            default: return TarsierPalette.battery
                            }
                        }()
                        Text(capBadge)
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(badgeColor.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Text(monitor.battery.isPresent ? "\(monitor.battery.percentage)%" : L10n.t("交流电", "AC Power"))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .foregroundStyle(accent)
                }
                batteryBar(accent: accent).frame(height: 7).padding(.vertical, span >= 12 ? 4 : 6)
                Text(batterySubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help(
            monitor.battery.isPresent
                ? monitor.battery.powerTooltipText
                : L10n.t("交流电供电（无内置电池）", "AC powered (no internal battery)")
        )
    }

    private func batteryBar(accent: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule()
                .fill(accent)
                .scaleEffect(x: CGFloat(monitor.battery.isPresent ? monitor.battery.percentage : 100) / 100.0, y: 1, anchor: .leading)
        }
    }

    private var thermalCard: some View {
        let thermal = monitor.thermal
        let fans = thermal.fans
        let hasFans = !fans.isEmpty
        let hasManual = thermal.hasManualFanMode
        let anyRunning = fans.contains { $0.currentRPM >= 50 }
        let fanColor: Color = hasManual ? TarsierPalette.warning : (anyRunning ? TarsierPalette.thermal : .secondary)

        let tempSummary: String = {
            var parts: [String] = []
            if let cpuT = thermal.cpuTemperatureC { parts.append(String(format: "CPU %.0f°C", cpuT)) }
            if let gpuT = thermal.gpuTemperatureC { parts.append(String(format: "GPU %.0f°C", gpuT)) }
            if let sysW = thermal.systemPowerWatts { parts.append(String(format: "%.1fW", sysW)) }
            return parts.isEmpty ? thermal.thermalPressure.localizedTitle : parts.joined(separator: " · ")
        }()

        let fanSummary: String = {
            if fans.count >= 2 {
                return "\(Int(round(max(0, fans[0].currentRPM)))) / \(Int(round(max(0, fans[1].currentRPM)))) RPM"
            }
            if let first = fans.first {
                return "\(Int(round(max(0, first.currentRPM)))) RPM"
            }
            return L10n.t("被动散热", "Fanless")
        }()

        return Button {
            guard !isEditorPreview else { return }
            onOpenMainWindow?(.performance, .thermal)
        } label: {
            Group {
                if span >= 12 {
                    // 现版紧凑通栏散热条
                    HStack(spacing: 7) {
                        Image(systemName: anyRunning ? "fanblades.fill" : "fanblades")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(fanColor)
                        Text(L10n.t("散热", "Thermal"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(verbatim: tempSummary)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if hasManual {
                            Text(L10n.t("手动", "Manual"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(TarsierPalette.warning)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(TarsierPalette.warning.opacity(0.14), in: Capsule())
                        }
                        Text(verbatim: fanSummary)
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(hasManual ? TarsierPalette.warning : (hasFans && anyRunning ? TarsierPalette.thermal : .secondary))
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                } else if span <= 4 {
                    // 3 列紧凑卡
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: anyRunning ? "fanblades.fill" : "fanblades")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(fanColor)
                            Text(L10n.t("散热", "Therm"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(thermal.cpuTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--")
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                        }
                        Text(fans.first.map { "\(Int(round(max(0, $0.currentRPM)))) RPM" } ?? L10n.t("被动散热", "Fanless"))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(fanColor)
                            .lineLimit(1)
                        Text(thermal.systemPowerWatts.map { String(format: "%.1fW", $0) } ?? thermal.thermalPressure.localizedTitle)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(8)
                } else {
                    // 半宽标准卡
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label(L10n.t("散热", "Thermal"), systemImage: anyRunning ? "fanblades.fill" : "fanblades")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(thermal.cpuTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--")
                                .font(.system(size: 13, weight: .bold).monospacedDigit())
                        }
                        HStack(spacing: 6) {
                            Text(verbatim: fanSummary)
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(fanColor)
                                .lineLimit(1)
                            if hasManual {
                                Text(L10n.t("手动", "Manual"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(TarsierPalette.warning)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(TarsierPalette.warning.opacity(0.14), in: Capsule())
                            }
                        }
                        .padding(.vertical, 2)
                        Text(tempSummary)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(9)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(cardFill, in: RoundedRectangle(cornerRadius: span >= 12 ? 10 : 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: span >= 12 ? 10 : 11, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("点击打开散热与传感器面板", "Click to open Thermal & Sensors"))
    }

    // MARK: - 3. Quick Tools Category (2 = Pure Icon, 3, 4, 6, 12)

    private func quickToolWidget(toolID: SystemToolID) -> some View {
        let descriptor = SystemToolRegistry.descriptor(for: toolID)
        let accent = Self.color(for: descriptor.accent)
        let isActive = Self.isToolActive(toolID, manager: toolManager)
        let isBusy = toolManager.runningToolIDs.contains(toolID) || (toolID == .chargeLimit && toolManager.isChargeLimitBusy)
        let statusText = Self.toolStatusText(toolID, manager: toolManager)

        let activeFill: Color = isActive
            ? accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
            : cardFill
        let activeBorder: Color = isActive
            ? accent.opacity(colorScheme == .dark ? 0.55 : 0.36)
            : cardBorder

        return Button {
            guard !isEditorPreview else { return }
            if toolID == .sleepAssertions
                || toolID == .clearQuarantine
                || toolID == .networkDiagnostics
                || toolID == .dsStoreManager {
                toolManager.requestOpenInspector(toolID)
                onOpenMainWindow?(.toolbox, nil)
                return
            }
            toolManager.runAction(toolID)
        } label: {
            Group {
                switch span {
                case 2:
                    // 2/12 格：纯图标模式
                    toolGlyph(isBusy: isBusy, isActive: isActive, accent: accent, size: 14.5)
                        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)

                case 3:
                    // 3/12 格：图标 + 短字
                    HStack(spacing: 4.5) {
                        toolGlyph(isBusy: isBusy, isActive: isActive, accent: accent, size: 12)
                        Text(kind.localizedShortTitle)
                            .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? accent : .primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)

                case 4:
                    // 4/12 格：图标 + 名称 + 活跃指示点
                    HStack(spacing: 6) {
                        toolGlyph(isBusy: isBusy, isActive: isActive, accent: accent, size: 12.5)
                        Text(kind.localizedShortTitle)
                            .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? accent : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if isActive {
                            Circle()
                                .fill(accent)
                                .frame(width: 5.5, height: 5.5)
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)

                case 6:
                    // 6/12 格：半宽卡片（图标徽章 + 标题 + 当前状态）
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isActive ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                .frame(width: 28, height: 28)
                            toolGlyph(isBusy: isBusy, isActive: isActive, accent: accent, size: 12.5)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(kind.localizedTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(statusText)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(isActive ? accent : .secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 46, maxHeight: .infinity, alignment: .leading)

                default:
                    // 12/12 格：通栏工具行（图标 + 全称 + 简述 + 状态胶囊）
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isActive ? accent.opacity(0.20) : Color.primary.opacity(0.06))
                                .frame(width: 30, height: 30)
                            toolGlyph(isBusy: isBusy, isActive: isActive, accent: accent, size: 13)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.localizedTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let caption = kind.localizedFullRowCaption {
                                Text(caption)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        Text(statusText)
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isActive ? .white : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                isActive ? accent : Color.primary.opacity(0.07),
                                in: Capsule()
                            )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 50, maxHeight: .infinity, alignment: .leading)
                }
            }
            .background(activeFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(activeBorder, lineWidth: isActive ? 1.0 : 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .help("\(kind.localizedTitle) · \(statusText)")
    }

    @ViewBuilder
    private func toolGlyph(isBusy: Bool, isActive: Bool, accent: Color, size: CGFloat) -> some View {
        if isBusy {
            ProgressView().controlSize(.mini)
        } else {
            let glyphColor: Color = isActive ? accent : (isHovered ? .primary : .secondary)
            Image(systemName: kind.symbolName)
                .font(.system(size: size, weight: isActive ? .semibold : .medium))
                .foregroundStyle(glyphColor)
        }
    }

    // MARK: - Helpers

    private var memoryBar: some View {
        GeometryReader { geo in
            let total = max(1.0, Double(monitor.memory.totalBytes))
            let appW = geo.size.width * (Double(monitor.memory.appBytes) / total)
            let wiredW = geo.size.width * (Double(monitor.memory.wiredBytes) / total)
            let compW = geo.size.width * (Double(monitor.memory.compressedBytes) / total)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                HStack(spacing: 0) {
                    TarsierPalette.cpu.frame(width: max(0, appW))
                    TarsierPalette.memory.frame(width: max(0, wiredW))
                    TarsierPalette.disk.frame(width: max(0, compW))
                }
                .clipShape(Capsule())
            }
        }
    }

    private var cpuSubtitle: String {
        let tempPart = monitor.cpu.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
        if let clusterSummary = monitor.cpu.popoverClusterUsageSummary {
            return "\(clusterSummary)\(tempPart)"
        }
        return L10n.format(
            "用户 %.0f%% · 系统 %.0f%%%@",
            "User %.0f%% · Sys %.0f%%%@",
            monitor.cpu.userUsage,
            monitor.cpu.systemUsage,
            tempPart
        )
    }

    private var gpuSubtitle: String {
        let mem = L10n.t(
            "显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))",
            "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"
        )
        if let temp = monitor.gpu.temperatureC {
            return "\(mem) · \(String(format: "%.0f°C", temp))"
        }
        return "\(monitor.gpu.modelName) · \(mem)"
    }

    private var pressureColor: Color {
        switch monitor.memory.pressure {
        case .normal: return TarsierPalette.success
        case .warning: return TarsierPalette.warning
        case .critical: return TarsierPalette.danger
        }
    }

    private var batterySubtitle: String {
        guard monitor.battery.isPresent else {
            return L10n.t("台式 Mac · 持续供电", "Desktop Mac · AC Power")
        }
        let pwr = monitor.battery.compactPowerText
        return L10n.t(
            "\(pwr) · 健康 \(monitor.battery.healthPercentage)% · \(monitor.battery.cycleCount)次",
            "\(pwr) · Health \(monitor.battery.healthPercentage)% · \(monitor.battery.cycleCount) cyc"
        )
    }

    static func color(for accent: SystemToolAccent) -> Color {
        switch accent {
        case .cpu: return TarsierPalette.cpu
        case .memory: return TarsierPalette.memory
        case .disk: return TarsierPalette.disk
        case .network: return TarsierPalette.network
        case .battery: return TarsierPalette.battery
        case .thermal: return TarsierPalette.thermal
        case .gpu: return TarsierPalette.gpu
        }
    }

    static func isToolActive(_ id: SystemToolID, manager: SystemToolManager) -> Bool {
        switch id {
        case .keepAwake: return manager.isKeepAwakeActive
        case .chargeLimit: return manager.isChargeLimitEnabled
        case .keyboardLock: return manager.isKeyboardLocked || manager.isScreenCleaningBlackoutActive
        case .hideDesktopIcons: return manager.isDesktopIconsHidden
        case .showHiddenFiles: return manager.isShowHiddenFilesEnabled
        case .toggleAppearance: return manager.isSystemDarkMode
        case .screenTest: return manager.isScreenTestActive
        default: return false
        }
    }

    static func toolStatusText(_ id: SystemToolID, manager: SystemToolManager) -> String {
        if manager.runningToolIDs.contains(id) || (id == .chargeLimit && manager.isChargeLimitBusy) {
            return L10n.t("执行中...", "Working...")
        }
        switch id {
        case .keepAwake:
            return manager.isKeepAwakeActive ? L10n.t("已开启", "Active") : L10n.t("未开启", "Off")
        case .chargeLimit:
            return manager.isChargeLimitEnabled
                ? L10n.t("上限 \(manager.chargeLimitPercent)%", "Cap \(manager.chargeLimitPercent)%")
                : L10n.t("未开启", "Off")
        case .keyboardLock:
            if manager.isScreenCleaningBlackoutActive && manager.isKeyboardLocked {
                return L10n.t("黑屏锁定", "Blackout")
            }
            if manager.isScreenCleaningBlackoutActive {
                return L10n.t("黑屏擦屏", "Blackout")
            }
            return manager.isKeyboardLocked ? L10n.t("已锁定", "Locked") : L10n.t("未锁定", "Off")
        case .hideDesktopIcons:
            return manager.isDesktopIconsHidden ? L10n.t("已隐藏", "Hidden") : L10n.t("显示中", "Visible")
        case .showHiddenFiles:
            return manager.isShowHiddenFilesEnabled ? L10n.t("已显示", "Shown") : L10n.t("已隐藏", "Hidden")
        case .systemProxyReset:
            if manager.isInspectingProxies { return L10n.t("检查中", "Checking") }
            if manager.proxyReadError != nil { return L10n.t("读取失败", "Unavailable") }
            return manager.activeProxyCount > 0
                ? L10n.t("\(manager.activeProxyCount) 项代理", "\(manager.activeProxyCount) active")
                : L10n.t("点击检查", "Check")
        case .ejectAllVolumes:
            return manager.externalVolumes.isEmpty
                ? L10n.t("无外接卷", "None")
                : L10n.t("\(manager.externalVolumes.count) 个外接卷", "\(manager.externalVolumes.count) mounted")
        case .sleepAssertions:
            return manager.sleepAssertions.isEmpty
                ? L10n.t("可正常休眠", "Clear")
                : L10n.t("\(manager.sleepAssertions.count) 项阻止", "\(manager.sleepAssertions.count) active")
        case .clearQuarantine:
            return L10n.t("拖入检查", "Inspect")
        case .toggleAppearance:
            return manager.isSystemDarkMode ? L10n.t("深色", "Dark") : L10n.t("浅色", "Light")
        case .networkDiagnostics:
            return manager.networkSnapshot?.localIPv4 ?? L10n.t("点击检查", "Inspect")
        case .dsStoreManager:
            return (manager.dsStorePrefs.dontWriteUSBStores || manager.dsStorePrefs.dontWriteNetworkStores)
                ? L10n.t("已防护", "Protected")
                : L10n.t("点击管理", "Manage")
        case .clipboardClean:
            return L10n.t("点击清空", "Clear")
        case .displaySleepNow:
            return L10n.t("点击息屏", "Sleep")
        case .lockScreen:
            return L10n.t("点击锁屏", "Lock")
        case .screenTest:
            return manager.isScreenTestActive ? L10n.t("检测中", "Active") : L10n.t("全屏检测", "Test")
        default:
            return L10n.t("点击执行", "Run")
        }
    }
}

/// 悬浮面板磁盘卡片右下角的清空废纸篓快捷图标（独立观察 `StorageState`，避免无关高频重绘）
private struct PopoverTrashQuickButton: View {
    let monitor: SystemMonitor
    @ObservedObject var storageState: SystemMonitor.StorageState
    @State private var isHovered: Bool = false

    private var isBusy: Bool {
        storageState.isEmptyingTrashQuick || storageState.isExecutingCleanup
    }

    var body: some View {
        Button {
            monitor.promptAndEmptyTrashFromPopover()
        } label: {
            ZStack {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(isHovered ? TarsierPalette.danger : .secondary)
                }
            }
            .frame(width: 20, height: 20)
            .background(
                (isHovered ? TarsierPalette.danger.opacity(0.14) : Color.primary.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(L10n.t("清空废纸篓", "Empty Trash"))
        .accessibilityLabel(L10n.t("清空废纸篓", "Empty Trash"))
    }
}
