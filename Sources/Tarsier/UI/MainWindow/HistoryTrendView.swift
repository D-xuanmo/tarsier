import SwiftUI

enum HistoryFormat {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    static func time(_ timestamp: TimeInterval) -> String {
        formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    @MainActor static func duration(_ interval: TimeInterval) -> String {
        if interval > 0 && interval < 1 { return L10n.t("不足 1 秒", "<1s") }
        let seconds = Int(interval.rounded())
        if seconds < 60 { return L10n.t("\(seconds) 秒", "\(seconds)s") }
        if seconds < 3600 { return L10n.t("\(seconds / 60) 分 \(seconds % 60) 秒", "\(seconds / 60)m \(seconds % 60)s") }
        return L10n.t("\(seconds / 3600) 小时 \(seconds / 60 % 60) 分", "\(seconds / 3600)h \(seconds / 60 % 60)m")
    }
}

extension HistoryMetric {
    @MainActor var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L10n.t("内存", "Memory")
        case .gpu: return "GPU"
        case .disk: return L10n.t("磁盘总速率", "Disk I/O")
        case .read: return L10n.t("磁盘读取", "Read")
        case .write: return L10n.t("磁盘写入", "Write")
        case .download: return L10n.t("下载", "Download")
        case .upload: return L10n.t("上传", "Upload")
        case .cpuTemp: return L10n.t("CPU 温度", "CPU temp")
        case .gpuTemp: return L10n.t("GPU 温度", "GPU temp")
        case .fan: return L10n.t("最高风扇转速", "Fastest fan")
        case .battery: return L10n.t("电池功率", "Battery")
        case .systemPower: return L10n.t("整机功耗", "System")
        case .process(let id): return "\(id.name) · PID \(id.pid)"
        }
    }

    var color: Color {
        switch self {
        case .cpu, .upload, .write, .process: return TarsierPalette.cpu
        case .memory: return TarsierPalette.memory
        case .gpu, .gpuTemp: return TarsierPalette.gpu
        case .disk, .read, .cpuTemp: return TarsierPalette.disk
        case .download, .battery: return TarsierPalette.network
        case .fan, .systemPower: return TarsierPalette.thermal
        }
    }

    var unit: String {
        switch self {
        case .cpu, .memory, .gpu, .process: return "%"
        case .disk, .read, .write, .download, .upload: return "MB/s"
        case .cpuTemp, .gpuTemp: return "°C"
        case .fan: return "RPM"
        case .battery, .systemPower: return "W"
        }
    }

    func format(_ value: Double?) -> String {
        guard let value else { return "—" }
        switch unit {
        case "%": return String(format: "%.1f%%", value)
        case "°C": return String(format: "%.1f°C", value)
        case "RPM": return String(format: "%.0f RPM", value)
        case "W": return EnergyFormat.watts(value)
        default: return ByteFormat.speed(value * 1_048_576)
        }
    }
}

enum HistoryTrend: Hashable, Sendable {
    case overview, gpu, disk, diskIO, network, temperature, fan, power
    case process(HistoryTopProcess.ID)

    static let resources: [Self] = [.overview, .gpu, .disk, .diskIO, .network, .temperature, .fan, .power]

    var metrics: (HistoryMetric, HistoryMetric?) {
        switch self {
        case .overview: return (.cpu, .memory)
        case .gpu: return (.gpu, nil)
        case .disk: return (.disk, nil)
        case .diskIO: return (.read, .write)
        case .network: return (.download, .upload)
        case .temperature: return (.cpuTemp, .gpuTemp)
        case .fan: return (.fan, nil)
        case .power: return (.battery, .systemPower)
        case .process(let id): return (.process(id), nil)
        }
    }

    static func forMetric(_ metric: HistoryMetric) -> Self {
        if case .process(let id) = metric { return .process(id) }
        return resources.first { $0.metrics.0 == metric || $0.metrics.1 == metric } ?? .overview
    }

    @MainActor var title: String {
        switch self {
        case .overview: return L10n.t("CPU 与内存", "CPU & Memory")
        case .gpu: return "GPU"
        case .disk: return L10n.t("磁盘", "Disk")
        case .diskIO: return L10n.t("读写", "Read / Write")
        case .network: return L10n.t("网络", "Network")
        case .temperature: return L10n.t("温度", "Temp")
        case .fan: return L10n.t("风扇", "Fan")
        case .power: return L10n.t("功耗", "Power")
        case .process: return L10n.t("进程 CPU", "Process CPU")
        }
    }
}

private struct HistorySeries: Sendable {
    let trend: HistoryTrend
    let primary: [Double?]
    let secondary: [Double?]?
    let plot: SmoothWaveChart.PreparedPlot

    static func make(_ trend: HistoryTrend, analysis: HistoryAnalysis) async -> Self {
        let (first, second) = trend.metrics
        let primary = analysis.samples.map(first.value)
        let secondary = second.map { analysis.samples.map($0.value) }
        let plot = SmoothWaveChart.PreparedPlot(axis: analysis.axis, primary: primary, secondary: secondary, width: 2048)
        return Self(trend: trend, primary: primary, secondary: secondary, plot: plot)
    }
}

struct HistoryTrendView: View {
    let analysis: HistoryAnalysis
    @Binding var trend: HistoryTrend
    @Binding var selectedIndex: Int
    let zoom: (ClosedRange<TimeInterval>) -> Void
    @State private var series: HistorySeries?
    @GestureState private var brush: ClosedRange<CGFloat>?

    private var axis: PerformanceAxis { analysis.axis }
    private var options: [HistoryTrend] {
        if case .process = trend { return HistoryTrend.resources + [trend] }
        return HistoryTrend.resources
    }

    var body: some View {
        let (first, second) = trend.metrics
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(L10n.t("资源趋势", "Trends")).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                TarsierSegmentedControl(options: options, selection: $trend, title: \.title, size: .compact)
            }
            HStack(spacing: 16) {
                legend(first)
                if let second { legend(second) }
                Spacer(minLength: 4)
                Text(L10n.t("点击定位 · 拖动框选放大", "Click to inspect · Drag to zoom"))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11)).lineLimit(1)
            GeometryReader { geo in
                if let series, series.trend == trend {
                    if series.plot.primary.isEmpty && (series.plot.secondary?.isEmpty ?? true) {
                        Text(L10n.t("所选时段没有这项读数", "No readings for this metric in the selected range"))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        chart(series, width: geo.size.width)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 166)
            HStack(spacing: 10) {
                Text(HistoryFormat.time(analysis.samples[selectedIndex].timestamp))
                    .font(.system(size: 11.5, weight: .medium))
                TarsierIconButton(systemImage: "chevron.left", size: 24) { selectedIndex -= 1 }
                    .disabled(selectedIndex == 0).help(L10n.t("上一条", "Previous sample"))
                Slider(value: Binding(get: { Double(selectedIndex) }, set: { selectedIndex = Int($0.rounded()) }),
                       in: 0...Double(max(1, analysis.samples.count - 1)))
                    .tint(first.color)
                    .disabled(analysis.samples.count == 1)
                    .accessibilityLabel(L10n.t("采样点", "Sample"))
                TarsierIconButton(systemImage: "chevron.right", size: 24) { selectedIndex += 1 }
                    .disabled(selectedIndex + 1 >= analysis.samples.count).help(L10n.t("下一条", "Next sample"))
            }
            .controlSize(.small)
        }
        .historyPanel()
        .task(id: trend) {
            let result = await HistorySeries.make(trend, analysis: analysis)
            if !Task.isCancelled { series = result }
        }
    }

    private func legend(_ metric: HistoryMetric) -> some View {
        HStack(spacing: 5) {
            Circle().fill(metric.color).frame(width: 7, height: 7)
            Text(metric.title).foregroundStyle(.secondary).truncationMode(.middle)
            Text(metric.format(metric.value(in: analysis.samples[selectedIndex]))).fontWeight(.semibold)
        }
    }

    private func chart(_ series: HistorySeries, width: CGFloat) -> some View {
        let (first, second) = series.trend.metrics
        let fraction = axis.fraction(at: selectedIndex)
        return SmoothWaveChart(
            axis: axis, primary: series.primary, secondary: series.secondary, primaryColor: first.color,
            secondaryColor: second?.color ?? .secondary, maxValue: first.unit == "%" ? 100 : 0,
            showGrid: true, showVerticalGrid: true, showBorder: true, showScaleLabels: true, secondaryDashed: true,
            unitLabel: first.unit, enableHoverTooltip: true, primaryLabel: first.title, secondaryLabel: second?.title,
            valueFormatter: { first.format($0) }, preparedPlot: series.plot
        )
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.primary.opacity(0.55))
                    .frame(width: 1.2).offset(x: min(max(0, width * fraction), max(0, width - 1.2)))
                if let brush {
                    Rectangle().fill(TarsierPalette.accent.opacity(0.16))
                        .overlay(Rectangle().strokeBorder(TarsierPalette.accent))
                        .frame(width: brush.upperBound - brush.lowerBound).offset(x: brush.lowerBound)
                }
            }
            .padding(.bottom, 18)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($brush) { drag, selection, _ in
                if abs(drag.translation.width) >= 6 {
                    let a = min(width, max(0, drag.startLocation.x))
                    let b = min(width, max(0, drag.location.x))
                    selection = min(a, b)...max(a, b)
                }
            }
            .onEnded { drag in
                guard width > 0 else { return }
                let x = drag.location.x / width
                if abs(drag.translation.width) >= 6 {
                    let a = axis.time(at: drag.startLocation.x / width)
                    let b = axis.time(at: x)
                    if abs(a - b) >= 1 { zoom(min(a, b)...max(a, b)) }
                } else {
                    if let index = axis.chartIndex(at: x, width: width, primary: series.primary, secondary: series.secondary) {
                        selectedIndex = index
                    }
                }
            }
        )
    }
}
