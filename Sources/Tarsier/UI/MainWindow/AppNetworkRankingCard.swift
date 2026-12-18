import SwiftUI

struct AppNetworkRankingCard: View {
    let monitor: SystemMonitor
    let interval: TimeInterval?

    @State private var hidden = NSApplication.shared.isHidden
    @State private var result: Result<AppNetworkTraffic, DiagnosisToolError>?
    @State private var sort = AppNetworkTraffic.Sort.download
    @State private var expandedID: String?

    private static let titleHeight: CGFloat = 38
    private static let headerHeight: CGFloat = 28
    private static let rowHeight: CGFloat = 36
    private static let countWidth: CGFloat = 44
    static let height = titleHeight + headerHeight + 5 * rowHeight

    private var sampleSeconds: Int? {
        guard let interval, !hidden else { return nil }
        // nettop 的 -s 参数只接受整秒。
        return Int(min(5, max(1, interval)))
    }

    var body: some View {
        GeometryReader { geometry in
            let rateWidth = max(82, geometry.size.width * 0.22)
            VStack(spacing: 0) {
                title
                columns(rateWidth: rateWidth)
                switch result {
                case nil:
                    message(L10n.t("正在采集应用网速…", "Measuring app traffic…"))
                case .failure(let error):
                    message("nettop · \(error.localizedReason)", warning: true)
                case .success(let traffic):
                    if !traffic.apps.isEmpty {
                        table(traffic, rateWidth: rateWidth)
                    } else if traffic.incomplete {
                        message(incompleteMessage, warning: true)
                    } else {
                        message(L10n.t("采样期间没有应用收发数据", "No app traffic during this sample"))
                    }
                }
            }
        }
        .frame(height: Self.height)
        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    private var incompleteMessage: String {
        L10n.t("部分进程缺少可比较的流量数据", "Some processes lack comparable counters")
    }

    private var title: some View {
        HStack {
            if case .success(let traffic) = result, !traffic.apps.isEmpty {
                Text(L10n.t("应用实时网速（\(traffic.apps.count)）", "Live App Traffic (\(traffic.apps.count))"))
                    .font(.system(size: 13, weight: .semibold))
                if traffic.incomplete {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(TarsierPalette.warning)
                        .help(incompleteMessage)
                        .accessibilityLabel(incompleteMessage)
                }
            } else {
                Text(L10n.t("应用实时网速", "Live App Traffic"))
                    .font(.system(size: 13, weight: .semibold))
            }
            Spacer()
            Text(L10n.t("含本机和代理流量", "Includes local and proxy traffic"))
                .foregroundStyle(.secondary)
                .help(L10n.t("仅列出采样期间有收发的进程。代理或 VPN 可能重复计入同一笔传输，合计可能与整机网速不同。",
                             "Only processes with traffic during the sample are shown. Proxies and VPNs may count a transfer twice, so totals can differ from system rates."))
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: Self.titleHeight)
    }

    private func message(_ text: String, warning: Bool = false) -> some View {
        Text(verbatim: text)
            .foregroundStyle(warning ? TarsierPalette.warning : .secondary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func columns(rateWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            Text(L10n.t("应用", "App")).frame(maxWidth: .infinity, alignment: .leading)
            sortButton(L10n.t("下载速度", "Download"), .download).frame(width: rateWidth)
            sortButton(L10n.t("上传速度", "Upload"), .upload).frame(width: rateWidth)
            Text(L10n.t("进程数", "Procs")).frame(width: Self.countWidth, alignment: .trailing)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
        .background(TarsierPalette.subtleSurface)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(sort == column ? L10n.t("降序", "Descending") : "")
    }

    private func table(_ traffic: AppNetworkTraffic, rateWidth: CGFloat) -> some View {
        let apps = traffic.ranked(by: sort)
        let maxDown = apps.map(\.down).max() ?? 0
        let maxUp = apps.map(\.up).max() ?? 0
        return ScrollView(.vertical) {
            // 展开进程会改变每个应用的行数，按实际内容计算滚动范围。
            VStack(spacing: 0) {
                ForEach(apps) { app in
                    appRow(app, maxDown: maxDown, maxUp: maxUp, rateWidth: rateWidth)
                    if expandedID == app.id {
                        ForEach(app.members) { member in
                            processRow(member, rateWidth: rateWidth)
                        }
                    }
                }
            }
        }
        .id(sort)
    }

    private func appRow(_ app: AppNetworkTraffic.App, maxDown: Double, maxUp: Double, rateWidth: CGFloat) -> some View {
        let expanded = expandedID == app.id
        return Button {
            expandedID = expanded ? nil : app.id
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    AsyncAppIconView(monitor: monitor, bundlePath: app.bundlePath,
                                     executablePath: app.executablePath, size: 20)
                    Text(verbatim: app.name).lineLimit(1).minimumScaleFactor(0.9).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                speed(app.down, peak: maxDown, tint: TarsierPalette.network, width: rateWidth)
                speed(app.up, peak: maxUp, tint: TarsierPalette.cpu, width: rateWidth)
                Text(verbatim: String(app.members.count)).frame(width: Self.countWidth, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider() }
        .help(app.name)
        .accessibilityHint(expanded ? L10n.t("收起进程", "Collapse processes") : L10n.t("展开进程", "Show processes"))
    }

    private func processRow(_ member: AppNetworkTraffic.Member, rateWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: member.name).truncationMode(.middle)
                Text(verbatim: "PID \(member.id)").font(.system(size: 10).monospacedDigit())
            }
            .padding(.leading, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ByteFormat.speed(member.down)).frame(width: rateWidth, alignment: .trailing)
            Text(ByteFormat.speed(member.up)).frame(width: rateWidth, alignment: .trailing)
            Spacer().frame(width: Self.countWidth)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .foregroundStyle(.secondary)
        .background(TarsierPalette.subtleSurface)
        .help(member.name)
    }

    private func speed(_ rate: Double, peak: Double, tint: Color, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            if width >= 108 {
                MetricShareBar(share: peak > 0 ? rate / peak : 0, tint: tint)
                    .padding(.leading, 6)
            }
            Text(ByteFormat.speed(rate))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 64, alignment: .trailing)
        }
        .frame(width: width, alignment: .trailing)
    }
}
