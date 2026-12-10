import SwiftUI

enum HistoryTimeRange: String, CaseIterable {
    case oneHour = "近 1 小时"
    case oneDay = "近 24 小时"
    case sevenDays = "近 7 天"
    case thirtyDays = "近 30 天"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .oneHour: return L10n.t("近 1 小时", "Last 1h")
        case .oneDay: return L10n.t("近 24 小时", "Last 24h")
        case .sevenDays: return L10n.t("近 7 天", "Last 7d")
        case .thirtyDays: return L10n.t("近 30 天", "Last 30d")
        }
    }

    var hours: Double {
        switch self {
        case .oneHour: return 1
        case .oneDay: return 24
        case .sevenDays: return 24 * 7
        case .thirtyDays: return 24 * 30
        }
    }
}

struct HistoryView: View {
    let monitor: SystemMonitor
    @ObservedObject var historyState: SystemMonitor.HistoryState
    @ObservedObject private var settings = AppSettings.shared
    @State private var range: HistoryTimeRange = .oneDay
    @State private var selectedIndex: Double = 0

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.historyState = monitor.historyState
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    private var samples: [HistorySample] { historyState.historySamples }

    private var selectedSample: HistorySample? {
        guard !samples.isEmpty else { return nil }
        let idx = min(samples.count - 1, max(0, Int(round(selectedIndex))))
        return samples[idx]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    TarsierSegmentedControl(
                        options: HistoryTimeRange.allCases,
                        selection: $range,
                        title: \.localizedTitle
                    )
                    .onChangeCompat(of: range) { newRange in
                        monitor.loadHistory(hours: newRange.hours)
                    }

                    Button {
                        monitor.loadHistory(hours: range.hours)
                    } label: {
                        Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }

                if samples.count < 2 {
                    VStack(spacing: 8) {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text(L10n.t("正在收集历史记录...", "Collecting history data..."))
                            .font(.system(size: 14, weight: .semibold))
                        Text(L10n.t(
                            "系统资源与高占用进程将自动保存在本地，稍等片刻点击「刷新」即可拖动时间轴回看。",
                            "System metrics and top processes are saved locally every 10s. Click Refresh shortly to scrub the timeline."
                        ))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .tarsierGlassCard(cornerRadius: 12)
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            SmoothWaveChart(
                                primary: samples.map(\.cpuPercent),
                                secondary: samples.map(\.memPercent),
                                primaryColor: TarsierPalette.cpu,
                                secondaryColor: TarsierPalette.memory,
                                maxValue: 100,
                                showGrid: true
                            )
                            GeometryReader { geo in
                                let ratio = samples.count > 1 ? selectedIndex / Double(samples.count - 1) : 0
                                let x = geo.size.width * CGFloat(min(1, max(0, ratio)))
                                Path { path in
                                    path.move(to: CGPoint(x: x, y: 0))
                                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                                }
                                .stroke(TarsierPalette.danger, lineWidth: 1.8)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { val in
                                            let r = min(1, max(0, val.location.x / max(1, geo.size.width)))
                                            selectedIndex = r * Double(samples.count - 1)
                                        }
                                )
                            }
                        }
                        .frame(height: 180)

                        HStack(spacing: 12) {
                            Text(L10n.t("时间游标", "Timeline")).font(.system(size: 12)).foregroundStyle(.secondary)
                            Slider(value: $selectedIndex, in: 0...Double(max(1, samples.count - 1)), step: 1)
                            if let cur = selectedSample {
                                Text(Self.timeFormatter.string(from: cur.timestamp))
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            }
                        }

                        HStack(spacing: 16) {
                            Label("CPU %", systemImage: "circle.fill").foregroundStyle(TarsierPalette.cpu)
                            Label(L10n.t("内存 %", "Memory %"), systemImage: "circle.fill").foregroundStyle(TarsierPalette.memory)
                            Spacer()
                            Text(L10n.t("点击或拖动曲线查看对应时刻的 Top 进程", "Click or drag on the chart to inspect top processes at that moment")).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11))
                    }
                    .padding(14)
                    .tarsierGlassCard(cornerRadius: 12)

                    if let cur = selectedSample {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(L10n.t("时刻快照 · \(Self.timeFormatter.string(from: cur.timestamp))", "Snapshot · \(Self.timeFormatter.string(from: cur.timestamp))"))
                                    .font(.system(size: 13, weight: .semibold))
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                    snapCell("CPU", String(format: "%.1f%%", cur.cpuPercent), TarsierPalette.cpu)
                                    snapCell(L10n.t("内存", "Memory"), String(format: "%.1f%%", cur.memPercent), TarsierPalette.memory)
                                    snapCell("GPU", String(format: "%.0f%%", cur.gpuPercent), TarsierPalette.gpu)
                                    snapCell(L10n.t("磁盘", "Disk"), String(format: "%.1f MB/s", cur.diskMBs), TarsierPalette.disk)
                                }
                            }
                            .padding(14)
                            .frame(width: 250)
                            .tarsierGlassCard(cornerRadius: 12)

                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.t("该时刻 Top 占用进程", "Top Processes at This Moment"))
                                    .font(.system(size: 13, weight: .semibold))
                                ForEach(Array(cur.topProcesses.enumerated()), id: \.offset) { idx, tp in
                                    HStack {
                                        Text("\(idx + 1)")
                                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                                            .frame(width: 20, height: 20)
                                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                                        Text(tp.name)
                                            .font(.system(size: 12, weight: .medium))
                                        Text(verbatim: "PID \(tp.pid)")
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(String(format: "CPU %.1f%%", tp.cpuPercent))
                                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(TarsierPalette.cpu)
                                        Text(ByteFormat.memoryCompact(tp.memoryBytes))
                                            .font(.system(size: 12).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 60, alignment: .trailing)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tarsierGlassCard(cornerRadius: 12)
                        }
                    }
                }
            }
            .padding(18)
        }
        .onAppear {
            monitor.loadHistory(hours: range.hours)
        }
        .onChangeCompat(of: historyState.historySamples.count) { newCount in
            if newCount > 0 {
                selectedIndex = Double(newCount - 1)
            }
        }
    }

    private func snapCell(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(tint)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
