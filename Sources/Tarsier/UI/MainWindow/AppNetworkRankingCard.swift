import SwiftUI

struct AppNetworkRankingCard: View {
    let monitor: SystemMonitor
    let interval: TimeInterval?

    @State private var hidden = NSApplication.shared.isHidden
    @State private var result: Result<AppNetworkTraffic, DiagnosisToolError>?
    @State private var sort = AppNetworkTraffic.Sort.download
    @State private var expandedID: String?
    @State private var showAll = false

    private var sampleSeconds: Int? {
        guard let interval, !hidden else { return nil }
        // nettop 的 -s 参数只接受整秒。
        return Int(min(5, max(1, interval)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("应用实时网速", "Live App Traffic"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(L10n.t("按应用合并进程 · 含本机和代理流量", "Grouped by app · Includes local and proxy traffic"))
                    .foregroundStyle(.secondary)
                    .help(L10n.t("仅列出采样期间有收发的进程。代理或 VPN 可能重复计入同一笔传输，合计可能与整机网速不同。",
                                 "Only processes with traffic during the sample are shown. Proxies and VPNs may count a transfer twice, so totals can differ from system rates."))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            switch result {
            case nil:
                message(L10n.t("正在采集应用网速…", "Measuring app traffic…"))
            case .failure(let error):
                message("nettop · \(error.localizedReason)", warning: true)
            case .success(let traffic):
                if !traffic.apps.isEmpty {
                    table(traffic)
                } else if !traffic.incomplete {
                    message(L10n.t("采样期间没有应用收发数据", "No app traffic during this sample"))
                }
                if traffic.incomplete {
                    message(L10n.t("部分进程缺少可比较的流量数据", "Some processes lack comparable counters"), warning: true)
                }
            }
        }
        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        .tarsierGlassCard(cornerRadius: 12)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in hidden = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in hidden = false }
        .task(id: sampleSeconds) {
            result = nil
            guard let seconds = sampleSeconds else { return }
            while !Task.isCancelled {
                do {
                    let traffic = try await AppNetworkTraffic.collect(groups: monitor.appGroups, seconds: seconds)
                    try Task.checkCancellation()
                    result = .success(traffic)
                } catch {
                    guard !Task.isCancelled else { return }
                    result = .failure(error as? DiagnosisToolError ?? .unavailable)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    private func message(_ text: String, warning: Bool = false) -> some View {
        Text(verbatim: text)
            .foregroundStyle(warning ? TarsierPalette.warning : .secondary)
            .padding(.bottom, 14)
    }

    private func sortButton(_ title: String, _ column: AppNetworkTraffic.Sort) -> some View {
        Button {
            sort = column
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if sort == column { Image(systemName: "arrow.down") }
            }
            .foregroundStyle(sort == column ? Color.primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: 27, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(sort == column ? L10n.t("降序", "Descending") : "")
    }

    private func table(_ traffic: AppNetworkTraffic) -> some View {
        let apps = traffic.ranked(by: sort)
        let maxDown = apps.map(\.down).max() ?? 0
        let maxUp = apps.map(\.up).max() ?? 0
        let limit = 5
        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(L10n.t("应用", "App")).frame(maxWidth: .infinity, alignment: .leading)
                sortButton(L10n.t("下载速度", "Download"), .download)
                sortButton(L10n.t("上传速度", "Upload"), .upload)
                Text(L10n.t("进程数", "Processes")).frame(width: 76, alignment: .trailing)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .background(TarsierPalette.subtleSurface)

            ForEach(apps.prefix(showAll ? apps.count : limit)) { app in
                let expanded = expandedID == app.id
                Divider()
                Button {
                    expandedID = expanded ? nil : app.id
                } label: {
                    HStack(spacing: 16) {
                        HStack(spacing: 8) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 10)
                            AsyncAppIconView(monitor: monitor, bundlePath: app.bundlePath,
                                             executablePath: app.executablePath, size: 21)
                            Text(verbatim: app.name).lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        speed(app.down, peak: maxDown, tint: TarsierPalette.network)
                        speed(app.up, peak: maxUp, tint: TarsierPalette.cpu)
                        Text(verbatim: String(app.members.count)).frame(width: 76, alignment: .trailing)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(app.name)
                .accessibilityHint(expanded ? L10n.t("收起进程", "Collapse processes") : L10n.t("展开进程", "Show processes"))
                if expanded {
                    ForEach(app.members) { member in
                        HStack(spacing: 16) {
                            HStack {
                                Text(verbatim: member.name).lineLimit(1).truncationMode(.middle)
                                Text(verbatim: "PID \(member.id)").fixedSize()
                            }
                            .padding(.leading, 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(ByteFormat.speed(member.down)).frame(maxWidth: .infinity, alignment: .trailing)
                            Text(ByteFormat.speed(member.up)).frame(maxWidth: .infinity, alignment: .trailing)
                            Spacer().frame(width: 76)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 27)
                        .foregroundStyle(.secondary)
                        .background(TarsierPalette.subtleSurface)
                        .help(member.name)
                    }
                }
            }
            if apps.count > limit {
                Divider()
                Button {
                    showAll.toggle()
                } label: {
                    HStack {
                        Text(showAll ? L10n.t("收起至前 \(limit) 项", "Show top \(limit)")
                             : L10n.t("查看全部 \(apps.count) 个应用", "Show all \(apps.count) apps"))
                        Image(systemName: showAll ? "chevron.up" : "chevron.down")
                    }
                    .foregroundStyle(TarsierPalette.cpu)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func speed(_ rate: Double, peak: Double, tint: Color) -> some View {
        HStack(spacing: 10) {
            MetricShareBar(share: peak > 0 ? rate / peak : 0, tint: tint)
            Text(ByteFormat.speed(rate))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 90, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
