import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 1. Network Diagnostics Inspector Popover

struct NetworkDiagnosticsInspectorPopover: View {
    @ObservedObject var toolManager: SystemToolManager
    var onCopy: (String, String) -> Void

    var body: some View {
        let snap = toolManager.networkSnapshot
        let report = toolManager.connectivityReport
        let isOffline = (snap?.localIPv4 == nil && snap?.gateway == nil)

        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isOffline ? TarsierPalette.warning : TarsierPalette.network)

                Text(L10n.t("本机网络速查与自检", "Network Diagnostics"))
                    .font(.system(size: 13, weight: .semibold))

                Spacer(minLength: 4)

                if toolManager.isRefreshingNetworkSnapshot && snap == nil {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L10n.t("读取中", "Loading"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(TarsierPalette.subtleSurface, in: Capsule())
                } else if let iface = snap?.primaryInterface {
                    tier2StatusPill(iface, color: TarsierPalette.network)
                } else {
                    tier2StatusPill(L10n.t("未连接", "Offline"), color: TarsierPalette.warning)
                }
            }

            // Local Network Snapshot Card
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("本地网络参数（仅本机读取）", "Local Network Parameters"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    copyableRow(
                        label: L10n.t("活跃网卡", "Interface"),
                        value: snap?.primaryInterface ?? "--",
                        copyLabel: nil
                    )
                    rowDivider
                    copyableRow(
                        label: "IPv4",
                        value: snap?.localIPv4 ?? "--",
                        copyLabel: snap?.localIPv4 != nil ? L10n.t("已复制 IPv4", "Copied IPv4") : nil
                    )
                    if let ip6 = snap?.localIPv6, !ip6.isEmpty {
                        rowDivider
                        copyableRow(
                            label: "IPv6",
                            value: ip6,
                            copyLabel: L10n.t("已复制 IPv6", "Copied IPv6")
                        )
                    }
                    rowDivider
                    copyableRow(
                        label: L10n.t("默认网关", "Gateway"),
                        value: snap?.gateway ?? "--",
                        copyLabel: snap?.gateway != nil ? L10n.t("已复制网关地址", "Copied gateway") : nil
                    )
                    rowDivider
                    let dnsText = (snap?.dnsServers.isEmpty == false) ? snap!.dnsServers.joined(separator: ", ") : "--"
                    copyableRow(
                        label: "DNS",
                        value: dnsText,
                        copyLabel: (snap?.dnsServers.isEmpty == false) ? L10n.t("已复制 DNS 列表", "Copied DNS servers") : nil
                    )
                    if let vpns = snap?.vpnInterfaces, !vpns.isEmpty {
                        rowDivider
                        copyableRow(
                            label: L10n.t("VPN 隧道", "VPN"),
                            value: vpns.joined(separator: ", "),
                            copyLabel: nil
                        )
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.subtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.6)
                        )
                )
            }

            // On-Demand Connectivity Self-Check
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("分段连通性自检", "Connectivity Self-Check"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(L10n.t("仅在点击后测试", "Manual trigger only"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                if toolManager.isProbingConnectivity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在依次检测网关、DNS 与外网 HTTPS (443)...", "Checking gateway, DNS, and external TCP 443..."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if let report {
                    VStack(spacing: 0) {
                        ForEach(Array(report.stages.enumerated()), id: \.element.id) { idx, stage in
                            if idx > 0 { rowDivider }
                            stageRow(stage)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(TarsierPalette.subtleSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(TarsierPalette.hairline, lineWidth: 0.6)
                            )
                    )

                    let summaryColor: Color = report.allPassed ? TarsierPalette.success : TarsierPalette.warning
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: report.allPassed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(summaryColor)
                            .padding(.top, 1.5)
                        Text(L10n.t(report.summaryZh, report.summaryEn))
                            .font(.system(size: 11))
                            .foregroundStyle(.primary.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(summaryColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Text(L10n.t(
                        "点击下方「开始自检」依次检测：局域网网关 ping → apple.com DNS 解析 → 外网 TCP 443 握手。",
                        "Click Run Probe to test: gateway ping → apple.com DNS lookup → external TCP 443 handshake."
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // Footer
            HStack(spacing: 8) {
                TarsierActionButton(
                    L10n.t("刷新本地信息", "Refresh"),
                    systemImage: "arrow.clockwise",
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.refreshNetworkSnapshot()
                }
                .disabled(toolManager.isRefreshingNetworkSnapshot || toolManager.isProbingConnectivity)

                Spacer(minLength: 4)

                TarsierActionButton(
                    toolManager.isProbingConnectivity
                        ? L10n.t("检测中...", "Probing...")
                        : (report == nil ? L10n.t("开始自检", "Run Probe") : L10n.t("重新自检", "Re-run Probe")),
                    systemImage: "stethoscope",
                    variant: .primary(accent: TarsierPalette.network),
                    size: .compact
                ) {
                    toolManager.runConnectivityProbe()
                }
                .disabled(toolManager.isProbingConnectivity)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(TarsierPalette.hairline.opacity(0.6))
            .frame(height: 1)
    }

    private func copyableRow(label: String, value: String, copyLabel: String?) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)

            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 4)

            if let copyLabel {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    onCopy(value, copyLabel)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("复制", "Copy"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func stageRow(_ stage: ConnectivityStageResult) -> some View {
        let color: Color
        let icon: String
        switch stage.status {
        case .passed:
            color = TarsierPalette.success
            icon = "checkmark.circle.fill"
        case .failed:
            color = TarsierPalette.danger
            icon = "xmark.circle.fill"
        case .skipped:
            color = .secondary
            icon = "minus.circle"
        }

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(color)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.t(stage.titleZh, stage.titleEn))
                    .font(.system(size: 11.5, weight: .semibold))
                Text(L10n.t(stage.detailZh, stage.detailEn))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if let ms = stage.latencyMs {
                Text("\(ms) ms")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(color.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}

// MARK: - 2. .DS_Store Manager Sheet (uses .sheet so NSOpenPanel won't dismiss it)

struct DSStoreManagerSheet: View {
    @ObservedObject var toolManager: SystemToolManager
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted: Bool = false

    private var isBusy: Bool {
        toolManager.runningToolIDs.contains(.dsStoreManager)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.disk.opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: "folder.badge.minus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TarsierPalette.disk)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t(".DS_Store 防生成与清理", ".DS_Store Manager"))
                        .font(.system(size: 14, weight: .bold))
                    Text(L10n.t("避免外接盘与网络共享残留隐藏索引文件，或按目录批量清理", "Prevent .DS_Store on external/network drives or clean a folder"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                TarsierIconButton(systemImage: "xmark", size: 26) {
                    dismiss()
                }
            }

            // Section 1: macOS Global Prevention Toggles
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("系统防生成偏好", "Prevention Preferences"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(L10n.t("禁止在 U 盘 / 外接卷生成 .DS_Store", "Don't write on USB / external drives"))
                                .font(.system(size: 12, weight: .medium))
                            Text(verbatim: "DSDontWriteUSBStores")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { toolManager.dsStorePrefs.dontWriteUSBStores },
                                set: { toolManager.setDSStoreUSBDisabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(isBusy)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8.5)

                    Rectangle()
                        .fill(TarsierPalette.hairline.opacity(0.65))
                        .frame(height: 1)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(L10n.t("禁止在网络卷 (SMB / NFS) 生成 .DS_Store", "Don't write on network volumes"))
                                .font(.system(size: 12, weight: .medium))
                            Text(verbatim: "DSDontWriteNetworkStores")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { toolManager.dsStorePrefs.dontWriteNetworkStores },
                                set: { toolManager.setDSStoreNetworkDisabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(isBusy)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8.5)
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TarsierPalette.subtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.65)
                        )
                )

                Text(L10n.t("偏好修改对新挂载的外接盘或下次重新登录后生效。", "Changes take effect for newly mounted volumes or after next login."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            // Section 2: Folder Drop Zone & Cleanup
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("按目录扫描与清理", "Clean Directory"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.minus")
                        .font(.system(size: 22))
                        .foregroundStyle(isDropTargeted ? TarsierPalette.accent : TarsierPalette.disk)
                    Text(L10n.t("将需要清理的文件夹拖放到这里", "Drop a folder here to scan for .DS_Store"))
                        .font(.system(size: 12, weight: .semibold))
                    TarsierActionButton(
                        L10n.t("选择文件夹", "Choose Folder"),
                        systemImage: "folder.badge.plus",
                        variant: .secondary,
                        size: .compact
                    ) {
                        openFolderPicker()
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? TarsierPalette.accent : Color.primary.opacity(0.20),
                            style: StrokeStyle(lineWidth: 1.8, dash: [6, 4])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isDropTargeted ? TarsierPalette.accentPillFill : Color.primary.opacity(0.025))
                        )
                )
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers: providers)
                }

                if toolManager.isScanningDSStores {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在递归扫描 .DS_Store 文件...", "Scanning for .DS_Store files..."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
                } else if let scan = toolManager.dsStoreScanResult {
                    scanResultCard(scan)
                }
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // Footer
            HStack(spacing: 8) {
                if let scan = toolManager.dsStoreScanResult {
                    TarsierActionButton(
                        L10n.t("重新扫描", "Rescan"),
                        systemImage: "arrow.clockwise",
                        variant: .secondary,
                        size: .compact
                    ) {
                        toolManager.scanDSStores(in: scan.directoryPath)
                    }
                    .disabled(toolManager.isScanningDSStores || isBusy)
                }

                Spacer()

                TarsierActionButton(
                    L10n.t("关闭", "Close"),
                    variant: .secondary,
                    size: .compact
                ) {
                    dismiss()
                }

                if let scan = toolManager.dsStoreScanResult,
                   !scan.isProtectedSystemPath,
                   !scan.filePaths.isEmpty {
                    TarsierActionButton(
                        isBusy
                            ? L10n.t("清理中...", "Cleaning...")
                            : L10n.t("清理 \(scan.filePaths.count) 个 .DS_Store", "Remove \(scan.filePaths.count)"),
                        systemImage: "trash",
                        variant: .primary(accent: TarsierPalette.disk),
                        size: .compact
                    ) {
                        toolManager.cleanScannedDSStores()
                    }
                    .disabled(isBusy || toolManager.isScanningDSStores)
                }
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func scanResultCard(_ scan: DSStoreScanResult) -> some View {
        let statusColor: Color
        let statusText: String
        if scan.isProtectedSystemPath {
            statusColor = TarsierPalette.danger
            statusText = L10n.t("系统保护目录", "Protected")
        } else if scan.filePaths.isEmpty {
            statusColor = TarsierPalette.success
            statusText = L10n.t("很干净", "Clean")
        } else {
            statusColor = TarsierPalette.warning
            statusText = L10n.t("\(scan.filePaths.count) 个 · \(ByteFormat.storageDecimal(scan.totalBytes))", "\(scan.filePaths.count) · \(ByteFormat.storageDecimal(scan.totalBytes))")
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(scan.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                tier2StatusPill(statusText, color: statusColor)
                Spacer()
            }
            Text(scan.directoryPath)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            if scan.isProtectedSystemPath {
                Text(L10n.t("该目录位于 macOS 系统保护路径下，已拒绝扫描和清理。", "Protected system directory — scanning and cleanup refused."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(TarsierPalette.danger)
            } else if scan.filePaths.isEmpty {
                Text(L10n.t("未在该目录及子目录中发现 .DS_Store 文件。", "No .DS_Store files found in this folder."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                let preview = scan.filePaths.prefix(50)
                let prefix = scan.directoryPath.hasSuffix("/") ? scan.directoryPath : scan.directoryPath + "/"
                ScrollView {
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(Array(preview), id: \.self) { path in
                            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
                            Text(rel)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if scan.filePaths.count > 50 {
                            Text(L10n.t("… 还有 \(scan.filePaths.count - 50) 个文件未展开", "… and \(scan.filePaths.count - 50) more"))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(TarsierPalette.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(statusColor.opacity(0.3), lineWidth: 0.75)
                )
        )
    }

    private func openFolderPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            toolManager.scanDSStores(in: url.path)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                Task { @MainActor in toolManager.scanDSStores(in: url.path) }
            } else if let url = item as? URL {
                Task { @MainActor in toolManager.scanDSStores(in: url.path) }
            }
        }
        return true
    }
}

// MARK: - Shared Pill Helper

private func tier2StatusPill(_ text: String, color: Color) -> some View {
    HStack(spacing: 4) {
        Circle()
            .fill(color)
            .frame(width: 5.5, height: 5.5)
        Text(text)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
    }
    .foregroundStyle(color)
    .padding(.horizontal, 6.5)
    .padding(.vertical, 1.5)
    .background(color.opacity(0.14), in: Capsule())
}
