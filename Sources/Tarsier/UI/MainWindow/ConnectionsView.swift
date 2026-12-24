import SwiftUI
import AppKit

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

    var body: some View {
        let scan = connectionsState.scan
        let filtered = scan.filtered(searchText, listeningOnly: listenOnly, proto: protoFilter)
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
                    HStack(spacing: 5) {
                        if connectionsState.isScanning {
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        Text(connectionsState.isScanning ? L10n.t("扫描中", "Scanning") : L10n.t("刷新", "Refresh"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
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
                    TextField(L10n.t("端口、地址、进程或 PID", "Port, address, process or PID"), text: $searchText)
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

            if let warning = scan.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }

            ScrollView {
                LazyVStack(spacing: 1) {
                    if !connectionsState.hasCompletedInitialScan && connectionsState.isScanning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.t("正在扫描端口...", "Scanning ports..."))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 36)
                    } else if filtered.isEmpty && (scan.warning == nil || !scan.connections.isEmpty) {
                        Text(L10n.t("暂无匹配的端口连接", "No matching connections"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(filtered) { conn in
                            HStack(spacing: 8) {
                                Text(conn.proto)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(width: 48, alignment: .leading)
                                Text(verbatim: conn.localEndpoint)
                                    .help(conn.localEndpoint)
                                    .truncationMode(.middle)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(TarsierPalette.accent)
                                    .frame(width: 180, alignment: .leading)
                                    .lineLimit(1)
                                Text(verbatim: conn.remoteEndpoint)
                                    .help(conn.remoteEndpoint)
                                    .truncationMode(.middle)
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
                                PortReleaseAction(connection: conn, monitor: monitor)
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
    }
}

struct PortReleaseAction: View {
    let connection: PortConnection
    let monitor: SystemMonitor
    @ObservedObject var terminationState: SystemMonitor.TerminationState

    init(connection: PortConnection, monitor: SystemMonitor) {
        self.connection = connection
        self.monitor = monitor
        self.terminationState = monitor.terminationState
    }

    var body: some View {
        if connection.canRelease {
            let needsForce = terminationState.isUnresponsive(pid: connection.pid)
            TarsierActionButton(
                needsForce ? L10n.t("强制释放", "Force Release") : L10n.t("释放端口", "Release"),
                variant: needsForce ? .destructiveProminent : .destructive,
                size: .compact
            ) {
                let force = needsForce || NSEvent.modifierFlags.contains(.option)
                monitor.terminateProcess(pid: connection.pid, name: connection.processName, force: force)
            }
            .help(needsForce
                ? L10n.t("进程未响应优雅退出，点击发送 SIGKILL 强制结束并释放端口", "Process didn't respond to quit. Click to force quit (SIGKILL) and release port.")
                : L10n.t("请求退出占用端口的进程 (SIGTERM)；按住 ⌥ 点击可强制结束 (SIGKILL)", "Ask the process using this port to quit (SIGTERM); Option-click to force quit (SIGKILL)"))
        } else {
            Label(L10n.t("只读", "Read-only"), systemImage: "lock")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help(connection.isSystemReported
                    ? L10n.t("由 macOS nettop 报告，无法直接核实端口归属", "Reported by macOS nettop. Port ownership could not be verified directly.")
                    : L10n.t("受保护的系统进程", "Protected system process"))
        }
    }
}
