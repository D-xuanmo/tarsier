import SwiftUI

private struct HistoryQuery {
    let id = UUID()
    let hours: Int?
    let window: ClosedRange<TimeInterval>

    init(hours: Int) {
        let end = Date().timeIntervalSince1970
        self.hours = hours
        window = (end - Double(hours * 3600))...end
    }

    init(window: ClosedRange<TimeInterval>) {
        hours = nil
        self.window = window
    }
}

struct HistoryView: View {
    let monitor: SystemMonitor
    @ObservedObject private var settings = AppSettings.shared
    @State private var query = HistoryQuery(hours: 24)
    @State private var zoomHistory: [HistoryQuery] = []
    @State private var showCustom = false
    @State private var analysis: HistoryAnalysis?
    @State private var errorMessage: String?
    @State private var trend: HistoryTrend = .overview

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            Group {
                if let errorMessage {
                    placeholder("exclamationmark.triangle", L10n.t("读取历史记录失败", "Could not load history"), errorMessage)
                } else if let analysis {
                    if analysis.samples.isEmpty {
                        placeholder("calendar.badge.clock", L10n.t("这段时间没有记录", "No samples in this range"),
                                    L10n.t("运行期间约每 10 秒记录一次，当前保留 \(settings.historyRetentionDays) 天。可更换时段或稍后刷新。",
                                           "Samples are saved about every 10 seconds while running and kept for \(settings.historyRetentionDays) days. Try another range or refresh later."))
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                HistoryDashboard(analysis: analysis, trend: $trend, zoom: { window in
                                    zoomHistory.append(query)
                                    query = HistoryQuery(window: window)
                                }, scroll: { section in
                                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(section, anchor: .top) }
                                })
                                .padding(16)
                            }
                        }
                        .id(query.id)
                    }
                } else {
                    ProgressView(L10n.t("正在分析本地记录…", "Analyzing local history…"))
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: query.id) {
            let request = query
            errorMessage = nil
            analysis = nil
            do {
                let result = try await monitor.historyStore.fetchAnalysis(in: request.window)
                guard !Task.isCancelled, query.id == request.id else { return }
                analysis = result
            } catch {
                guard !Task.isCancelled, query.id == request.id else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TarsierSegmentedControl(
                items: [(L10n.t("近 1 小时", "Last 1h"), 1), (L10n.t("近 24 小时", "Last 24h"), 24),
                        (L10n.t("近 7 天", "Last 7d"), 168), (L10n.t("近 30 天", "Last 30d"), 720)],
                selection: query.hours ?? 0, size: .compact
            ) { hours in
                zoomHistory.removeAll()
                query = HistoryQuery(hours: hours)
            }
            TarsierActionButton(L10n.t("自定义", "Custom"), systemImage: "calendar",
                                variant: query.hours == nil ? .primary() : .secondary) {
                showCustom = true
            }
            .popover(isPresented: $showCustom) {
                HistoryDatePicker(window: query.window) { window in
                    showCustom = false
                    zoomHistory.removeAll()
                    query = HistoryQuery(window: window)
                }
            }
            if !zoomHistory.isEmpty {
                TarsierActionButton(L10n.t("缩小", "Zoom out"), systemImage: "minus.magnifyingglass") {
                    if let previous = zoomHistory.popLast() { query = previous }
                }
            }
            Spacer(minLength: 0)
            if query.hours == nil {
                Text(HistoryFormat.time(query.window.lowerBound) + " – " + HistoryFormat.time(query.window.upperBound))
                    .lineLimit(1).monospacedDigit().foregroundStyle(.secondary)
            } else if let analysis {
                Text(L10n.t("\(analysis.samples.count) 个采样点", "\(analysis.samples.count) samples"))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            TarsierActionButton(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise") {
                query = query.hours.map { HistoryQuery(hours: $0) } ?? HistoryQuery(window: query.window)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func placeholder(_ symbol: String, _ title: String, _ caption: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 27)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(caption).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 430)
    }
}

private struct HistoryDatePicker: View {
    @State private var start: Date
    @State private var end: Date
    @Environment(\.dismiss) private var dismiss
    let apply: (ClosedRange<TimeInterval>) -> Void

    init(window: ClosedRange<TimeInterval>, apply: @escaping (ClosedRange<TimeInterval>) -> Void) {
        _start = State(initialValue: Date(timeIntervalSince1970: floor(window.lowerBound / 60) * 60))
        _end = State(initialValue: Date(timeIntervalSince1970: floor(window.upperBound / 60) * 60))
        self.apply = apply
    }

    private func dateRow(_ title: String, value: Binding<Date>) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            DatePicker(title, selection: value, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field)
                .labelsHidden()
                .controlSize(.small)
                .tint(TarsierPalette.accent)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TarsierPalette.hairline, lineWidth: 0.75))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("自定义时间范围", "Custom range")).font(.system(size: 13, weight: .semibold))
            dateRow(L10n.t("开始", "From"), value: $start)
            dateRow(L10n.t("结束", "To"), value: $end)
            HStack {
                if start >= end {
                    Text(L10n.t("结束时间需晚于开始时间", "End must be after start"))
                        .foregroundStyle(TarsierPalette.danger).font(.caption)
                }
                Spacer()
                TarsierActionButton(L10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                TarsierActionButton(L10n.t("应用", "Apply"), variant: .primary()) {
                    guard start < end else { return }
                    let upper = min(Date().timeIntervalSince1970, (end.timeIntervalSince1970 + 60).nextDown)
                    apply(start.timeIntervalSince1970...upper)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(start >= end)
            }
        }
        .frame(width: 330)
        .padding(18)
    }
}

enum HistorySection: Hashable { case trends, events }

struct HistoryDashboard: View {
    let analysis: HistoryAnalysis
    @Binding var trend: HistoryTrend
    let zoom: (ClosedRange<TimeInterval>) -> Void
    let scroll: (HistorySection) -> Void
    @State private var selectedIndex: Int
    @State private var expandedProcesses = false

    init(analysis: HistoryAnalysis, trend: Binding<HistoryTrend>, zoom: @escaping (ClosedRange<TimeInterval>) -> Void,
         scroll: @escaping (HistorySection) -> Void) {
        self.analysis = analysis
        _trend = trend
        self.zoom = zoom
        self.scroll = scroll
        _selectedIndex = State(initialValue: max(0, analysis.samples.count - 1))
    }

    private func focus(_ metric: HistoryMetric, index: Int) {
        trend = HistoryTrend.forMetric(metric)
        selectedIndex = index
        if case .process(let id) = metric {
            expandedProcesses = analysis.samples[index].topProcesses.dropFirst(5).contains { $0.id == id }
        } else {
            expandedProcesses = false
        }
        scroll(.trends)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(HistoryMetric.overview, id: \.self) { metric in
                    let stats = analysis.summaries[metric]
                    overviewButton(title: L10n.t("\(metric.title) 峰值", "Peak \(metric.title)"),
                                   value: metric.format(stats?.peak), tint: metric.color,
                                   subtitle: L10n.t("平均 ", "Avg ") + metric.format(stats?.mean)) {
                        if let stats { focus(metric, index: stats.peakIndex) }
                    }
                    .disabled(stats == nil)
                    .help(L10n.t("定位峰值", "Go to peak"))
                }
                overviewButton(title: L10n.t("异常事件", "Events"), value: String(analysis.events.count),
                               tint: analysis.events.isEmpty ? TarsierPalette.success : TarsierPalette.warning,
                               subtitle: L10n.t("持续事件 \(analysis.sustainedCount) 条", "\(analysis.sustainedCount) sustained")) {
                    scroll(.events)
                }
            }
            HistoryTrendView(analysis: analysis, trend: $trend, selectedIndex: $selectedIndex, zoom: zoom)
                .id(HistorySection.trends)
            if analysis.samples.indices.contains(selectedIndex) {
                let sample = analysis.samples[selectedIndex]
                EqualHeightSplitRow(trailingWidth: 390, minLeadingWidth: 400) {
                    snapshot(sample)
                    processes(sample)
                }
            }
            HistoryEventList(analysis: analysis) { event in
                focus(event.metric, index: event.peakIndex)
            }
            .id(HistorySection.events)
            HistoryRanking(analysis: analysis) { item in
                focus(.process(item.id), index: item.peakIndex)
            }
        }
    }

    private func overviewButton(title: String, value: String, tint: Color, subtitle: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 7, height: 7)
                    Text(title).font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 2)
                    Image(systemName: "arrow.up.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                }
                Text(value).font(.system(size: 21, weight: .semibold)).foregroundStyle(tint)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .monospacedDigit()
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tarsierGlassCard(interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func snapshot(_ sample: HistorySample) -> some View {
        let metrics: [HistoryMetric] = sample.hasDetails
            ? [.cpu, .memory, .gpu, .disk, .read, .write, .download, .upload, .cpuTemp, .gpuTemp, .fan,
               sample.battery == nil ? .systemPower : .battery]
            : [.cpu, .memory, .gpu, .disk, .download, .battery]
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(L10n.t("时刻快照", "Snapshot")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(HistoryFormat.time(sample.timestamp)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: sample.hasDetails ? 3 : 2), spacing: 8) {
                ForEach(metrics, id: \.self) { metric in
                    let value = metric.value(in: sample)
                    Button {
                        trend = HistoryTrend.forMetric(metric)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(metric.title).font(.system(size: 10)).foregroundStyle(.secondary)
                            Text(metric.format(value))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(value == nil ? Color.secondary : metric.color)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: sample.hasDetails ? 41 : 46, alignment: .leading)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("查看趋势", "Show trend"))
                }
            }
            if !sample.hasDetails {
                Text(L10n.t("旧版快照仅记录了以上指标。", "Only these metrics were saved in this older snapshot."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .historyPanel()
    }

    private func processes(_ sample: HistorySample) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L10n.t("该时刻高占用进程", "Processes at selection")).font(.system(size: 13, weight: .semibold))
                Spacer()
                if sample.topProcesses.count > 5 {
                    TarsierActionButton(
                        expandedProcesses ? L10n.t("收起", "Less") : L10n.t("全部 \(sample.topProcesses.count)", "All \(sample.topProcesses.count)"),
                        systemImage: expandedProcesses ? "chevron.up" : "chevron.down", size: .compact
                    ) {
                        expandedProcesses.toggle()
                    }
                }
            }
            HStack {
                Text(L10n.t("进程 / PID", "Process / PID"))
                Spacer()
                Text("CPU").frame(width: 70, alignment: .trailing)
                Text(L10n.t("内存", "Memory")).frame(width: 80, alignment: .trailing)
            }
            .foregroundStyle(.secondary).font(.system(size: 10.5))
            if sample.topProcesses.isEmpty {
                Text(L10n.t("未记录进程", "No processes recorded")).foregroundStyle(.secondary)
            }
            ForEach(sample.topProcesses.prefix(expandedProcesses ? sample.topProcesses.count : 5)) { process in
                Button { focus(.process(process.id), index: selectedIndex) } label: {
                    HStack(spacing: 7) {
                        Text(process.name).lineLimit(1).truncationMode(.middle)
                        Text(String(process.pid)).font(.system(size: 10)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(HistoryMetric.cpu.format(process.cpuPercent))
                            .foregroundStyle(TarsierPalette.cpu).fontWeight(.semibold).frame(width: 70, alignment: .trailing)
                        Text(ByteFormat.memory(process.memoryBytes)).frame(width: 80, alignment: .trailing)
                    }
                    .frame(height: 28)
                    .background(trend == .process(process.id) ? TarsierPalette.accentPillFill : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(HistoryRowButtonStyle())
                .help(L10n.t("查看 \(process.name) 的 CPU 趋势", "View CPU trend for \(process.name)"))
            }
        }
        .historyPanel()
    }
}

extension View {
    func historyPanel() -> some View {
        self.font(.system(size: 12)).monospacedDigit()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .tarsierGlassCard()
    }
}
