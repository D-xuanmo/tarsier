import SwiftUI

struct ConnectionsView: View {
    let monitor: SystemMonitor
    @ObservedObject var connectionsState: SystemMonitor.ConnectionsState
    @ObservedObject private var settings = AppSettings.shared

    @State private var listenOnly: Bool = true
    @State private var protoFilter: String = "ALL"
    @State private var searchText: String = ""

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.connectionsState = monitor.connectionsState
    }

    private var filtered: [PortConnection] {
        let q = searchText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ":", with: "").lowercased()
        return connectionsState.connections.filter { c in
            if listenOnly && c.state != "LISTEN" { return false }
            if protoFilter != "ALL" && c.proto != protoFilter { return false }
            if q.isEmpty { return true }
            return "\(c.localPort)".contains(q)
                || "\(c.remotePort)".contains(q)
                || c.processName.lowercased().contains(q)
                || c.localAddress.lowercased().contains(q)
                || "\(c.pid)".contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TarsierSegmentedControl(
                    items: [(L10n.t("监听端口", "Listening"), true), (L10n.t("全部连接", "All Connections"), false)],
                    selection: $listenOnly
                )

                TarsierSegmentedControl(
                    items: [(L10n.t("全部", "All"), "ALL"), ("TCP", "TCP"), ("UDP", "UDP")],
                    selection: $protoFilter
                )

                Button {
                    monitor.refreshConnectionsNow()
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

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("端口号 (如 3000) 或进程名", "Port (e.g. 3000) or process name"), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 190)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    TarsierPalette.cardBackground,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 8) {
                Text(L10n.t("协议", "Proto")).frame(width: 48, alignment: .leading)
                Text(L10n.t("本地地址 : 端口", "Local Address : Port")).frame(width: 180, alignment: .leading)
                Text(L10n.t("远端地址", "Remote Address")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.t("状态", "State")).frame(width: 96, alignment: .leading)
                Text(L10n.t("归属进程 / PID", "Process / PID")).frame(width: 180, alignment: .leading)
                Text(L10n.t("操作", "Action")).frame(width: 80, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.03))

            Divider()

            ScrollView {
                LazyVStack(spacing: 1) {
                    if filtered.isEmpty {
                        Text(L10n.t("暂无匹配的端口连接（当前仅显示本用户的进程端口）", "No matching connections (shows current user's processes only)"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(filtered) { conn in
                            HStack(spacing: 8) {
                                Text(conn.proto)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(width: 48, alignment: .leading)
                                Text(verbatim: "\(conn.localAddress):\(conn.localPort)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(TarsierPalette.accent)
                                    .frame(width: 180, alignment: .leading)
                                    .lineLimit(1)
                                Text(verbatim: conn.remotePort > 0 ? "\(conn.remoteAddress):\(conn.remotePort)" : "*:*")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .lineLimit(1)
                                Text(conn.state)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(conn.state == "LISTEN" ? TarsierPalette.success : .secondary)
                                    .frame(width: 96, alignment: .leading)
                                Text(verbatim: "\(conn.processName) (\(conn.pid))")
                                    .font(.system(size: 12))
                                    .frame(width: 180, alignment: .leading)
                                    .lineLimit(1)
                                TarsierActionButton(L10n.t("释放端口", "Release"), variant: .destructive, size: .compact) {
                                    monitor.terminateProcess(pid: conn.pid, name: conn.processName, force: false)
                                }
                                .frame(width: 80, alignment: .trailing)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }
        .onAppear {
            monitor.refreshConnectionsNow()
        }
    }
}
