import SwiftUI

struct HistoryEventList: View {
    let analysis: HistoryAnalysis
    let select: (HistoryEvent) -> Void
    @State private var sustainedOnly = false
    @State private var filter: HistoryMetric?
    @State private var page = 0
    @State private var showRules = false
    private let pageSize = 6

    private var events: [HistoryEvent] {
        guard sustainedOnly || filter != nil else { return analysis.events }
        return analysis.events.filter { event in
            (!sustainedOnly || event.duration > 0) && (filter == nil || event.metric == filter)
        }
    }

    var body: some View {
        let events = self.events
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(L10n.t("异常事件时间线", "Event timeline")).font(.system(size: 13, weight: .semibold))
                Text(String(events.count)).historyCount()
                TarsierIconButton(systemImage: "info.circle", size: 24) { showRules.toggle() }
                    .help(L10n.t("查看判定条件", "View thresholds"))
                    .popover(isPresented: $showRules) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("事件阈值", "Event thresholds")).font(.headline)
                            ForEach(HistoryMetric.monitored, id: \.self) { metric in
                                Text("\(metric.title) ≥ \(metric.format(metric.threshold))")
                            }
                            Text(L10n.t("相邻达标读数合并为一条事件。缺少读数或间隔超过 30 秒时分开计算。事件仅提示高读数，不能直接判定故障。",
                                        "Consecutive readings at or above each threshold form one event. Missing values or gaps over 30 seconds end the event. High readings alone do not imply a fault."))
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 12)).frame(width: 265, alignment: .leading).padding(16)
                    }
                Spacer()
                HistoryPager(page: $page, count: events.count, size: pageSize)
            }
            HStack(spacing: 10) {
                TarsierSegmentedControl(
                    items: [(L10n.t("全部指标", "All metrics"), nil)] + HistoryMetric.monitored.map { ($0.title, Optional($0)) },
                    selection: $filter, size: .compact
                )
                .onChangeCompat(of: filter) { _ in page = 0 }
                Spacer()
                Toggle(L10n.t("仅看持续事件", "Sustained only"), isOn: $sustainedOnly)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5, weight: .medium))
                    .onChangeCompat(of: sustainedOnly) { _ in page = 0 }
            }
            if events.isEmpty {
                Text(analysis.events.isEmpty
                     ? L10n.t("该时段内未发现达到阈值的读数", "No readings reached the event thresholds")
                     : L10n.t("没有符合筛选条件的事件", "No matching events"))
                    .foregroundStyle(.secondary).padding(.vertical, 6)
            } else {
                HStack(spacing: 10) {
                    Text(L10n.t("开始时间", "Start")).frame(width: 130, alignment: .leading)
                    Text(L10n.t("指标", "Metric")).frame(width: 106, alignment: .leading)
                    Text(L10n.t("峰值时 CPU 最高的进程", "Top CPU process at peak"))
                    Spacer(minLength: 0)
                    Text(L10n.t("峰值", "Peak")).frame(width: 108, alignment: .trailing)
                    Text(L10n.t("持续时间", "Duration")).frame(width: 115, alignment: .trailing)
                    Text(L10n.t("定位峰值", "Go to peak")).frame(width: 90, alignment: .trailing)
                }
                .historyTableHeader()
                ForEach(events.dropFirst(page * pageSize).prefix(pageSize)) { event in
                    Button { select(event) } label: {
                        HStack(spacing: 10) {
                            Text(HistoryFormat.time(event.start)).frame(width: 130, alignment: .leading)
                            HStack(spacing: 6) {
                                Circle().fill(event.metric.color).frame(width: 7, height: 7)
                                Text(event.metric.title)
                            }
                            .frame(width: 106, alignment: .leading)
                            let top = analysis.samples[event.peakIndex].topProcesses.first
                            Text(top?.name ?? "—").lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(event.metric.format(event.peak)).fontWeight(.semibold)
                                .foregroundStyle(event.metric.color).frame(width: 108, alignment: .trailing)
                            Text(event.duration > 0 ? HistoryFormat.duration(event.duration) : L10n.t("单次采样", "Single sample"))
                                .frame(width: 115, alignment: .trailing)
                            Image(systemName: "scope").foregroundStyle(TarsierPalette.accent)
                                .frame(width: 90, alignment: .trailing)
                        }
                        .historyTableRow()
                    }
                    .buttonStyle(HistoryRowButtonStyle())
                    .help(L10n.t("查看峰值时刻的快照", "Inspect the snapshot at the peak"))
                }
            }
        }
        .historyPanel()
    }
}

struct HistoryRanking: View {
    let analysis: HistoryAnalysis
    let select: (ProcessHistory) -> Void
    @State private var page = 0
    @State private var order: Order = .peak
    @State private var search = ""
    private let pageSize = 8

    private enum Order: CaseIterable {
        case peak, count, duration

        @MainActor var title: String {
            switch self {
            case .peak: return L10n.t("CPU 峰值", "Peak CPU")
            case .count: return L10n.t("高负载采样数", "High samples")
            case .duration: return L10n.t("高负载时长", "High load time")
            }
        }
    }

    private var sorted: [ProcessHistory] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = q.isEmpty ? analysis.processes : analysis.processes.filter {
            $0.id.name.localizedCaseInsensitiveContains(q) || String($0.id.pid).contains(q)
        }
        switch order {
        case .peak: return items
        case .count: return items.sorted { $0.highCount > $1.highCount }
        case .duration: return items.sorted { $0.highDuration > $1.highDuration }
        }
    }

    var body: some View {
        let items = sorted
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Text(L10n.t("历史进程排行", "Process ranking")).font(.system(size: 13, weight: .semibold))
                Text(String(items.count)).historyCount()
                Spacer()
                TarsierSearchField(placeholder: L10n.t("进程名或 PID", "Name or PID"), text: $search)
                HistoryPager(page: $page, count: items.count, size: pageSize)
            }
            Text(L10n.t("记录 CPU 前五及高负载进程（CPU ≥ 80% 或内存 ≥ 20%）。时长只累计连续达标的采样间隔。",
                        "Includes the top five by CPU and high-load processes (CPU ≥ 80% or memory ≥ 20%). Time counts only intervals between consecutive high readings."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if analysis.includesLegacyProcesses {
                Text(L10n.t("旧记录仅含 CPU 前五，按名称和 PID 归组。", "Older samples include only the top five by CPU, grouped by name and PID."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if items.isEmpty {
                Text(L10n.t("没有符合条件的进程记录", "No matching processes")).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Text("#").frame(width: 34)
                    Text(L10n.t("进程 / PID", "Process / PID"))
                    Spacer()
                    ForEach(Order.allCases, id: \.self) { column in
                        Button {
                            order = column
                            page = 0
                        } label: {
                            HStack(spacing: 3) {
                                Text(column.title)
                                    .font(.system(size: 11, weight: order == column ? .semibold : .medium))
                                    .foregroundStyle(order == column ? .primary : .secondary)
                                if order == column {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 112, height: 27, alignment: .trailing)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HistoryRowButtonStyle())
                    }
                    Text(L10n.t("CPU 趋势", "CPU trend")).frame(width: 90, alignment: .trailing)
                }
                .historyTableHeader()
                ForEach(Array(items.dropFirst(page * pageSize).prefix(pageSize).enumerated()), id: \.element.id) { i, item in
                    Button { select(item) } label: {
                        HStack(spacing: 10) {
                            Text(String(page * pageSize + i + 1)).frame(width: 34).foregroundStyle(.secondary)
                            Text(item.id.name).lineLimit(1).truncationMode(.middle)
                            Text(String(item.id.pid)).font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Text(HistoryMetric.cpu.format(item.peakCPU))
                                .foregroundStyle(TarsierPalette.cpu).fontWeight(.semibold)
                                .frame(width: 112, alignment: .trailing)
                            Text(String(item.highCount)).frame(width: 112, alignment: .trailing)
                            Text(item.highDuration > 0 ? HistoryFormat.duration(item.highDuration) : "—")
                                .frame(width: 112, alignment: .trailing)
                            Image(systemName: "chart.xyaxis.line").foregroundStyle(TarsierPalette.accent)
                                .frame(width: 90, alignment: .trailing)
                        }
                        .historyTableRow()
                    }
                    .buttonStyle(HistoryRowButtonStyle())
                    .help(item.id.name + " · " + HistoryFormat.time(analysis.samples[item.peakIndex].timestamp))
                }
            }
        }
        .historyPanel()
        .onChangeCompat(of: search) { _ in page = 0 }
    }
}

private struct HistoryPager: View {
    @Binding var page: Int
    let count: Int
    let size: Int

    var body: some View {
        if count > size {
            HStack(spacing: 9) {
                TarsierIconButton(systemImage: "chevron.left", size: 24) { page -= 1 }
                    .disabled(page == 0)
                    .help(L10n.t("上一页", "Previous page"))
                Text("\(page + 1) / \((count + size - 1) / size)").font(.system(size: 11)).foregroundStyle(.secondary)
                TarsierIconButton(systemImage: "chevron.right", size: 24) { page += 1 }
                    .disabled((page + 1) * size >= count)
                    .help(L10n.t("下一页", "Next page"))
            }
        }
    }
}

struct HistoryRowButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered ? TarsierPalette.hoverSurface : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovered = $0 }
    }
}

private extension View {
    func historyCount() -> some View {
        font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(TarsierPalette.subtleSurface, in: Capsule())
    }

    func historyTableHeader() -> some View {
        font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).frame(height: 27)
            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
    }

    func historyTableRow() -> some View {
        padding(.horizontal, 10).frame(height: 25).contentShape(Rectangle())
    }
}
