import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FileLocksView: View {
    let monitor: SystemMonitor
    @ObservedObject var fileLocksState: SystemMonitor.FileLocksState
    @ObservedObject var terminationState: SystemMonitor.TerminationState
    @ObservedObject private var settings = AppSettings.shared
    @State private var isDropTargeted: Bool = false

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.fileLocksState = monitor.fileLocksState
        self.terminationState = monitor.terminationState
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "lock.open.desktopcomputer")
                        .font(.system(size: 28))
                        .foregroundStyle(TarsierPalette.accent)
                    Text(L10n.t("将任意文件、文件夹或无法推出的外接硬盘拖放到这里", "Drop any file, folder, or un-ejectable external drive here"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L10n.t("快速查找正在使用该文件或文件夹的进程，方便安全解除占用", "Quickly find processes holding a file or folder open so you can release them safely"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        TarsierActionButton(
                            L10n.t("选择文件 / 文件夹", "Choose File / Folder"),
                            systemImage: "folder.badge.plus",
                            variant: .primary(accent: TarsierPalette.accentSolid)
                        ) {
                            openFileDialog()
                        }

                        if !fileLocksState.fileLockTargetPath.isEmpty {
                            TarsierActionButton(L10n.t("重新扫描", "Rescan"), systemImage: "arrow.clockwise", variant: .secondary) {
                                monitor.scanFileLocks(for: fileLocksState.fileLockTargetPath)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? TarsierPalette.accent : Color.primary.opacity(0.22),
                            style: StrokeStyle(lineWidth: 2, dash: [6, 5])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(isDropTargeted ? TarsierPalette.accentPillFill : Color.primary.opacity(0.03))
                        )
                )
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers: providers)
                }

                if !fileLocksState.fileLockTargetPath.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("扫描目标路径", "Target Path")).font(.system(size: 11)).foregroundStyle(.secondary)
                                Text(fileLocksState.fileLockTargetPath)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            if !fileLocksState.fileLocks.isEmpty {
                                let hasUnresponsive = terminationState.hasAnyUnresponsive(pids: fileLocksState.fileLocks.map(\.pid))
                                TarsierActionButton(
                                    hasUnresponsive
                                        ? L10n.t("强制解除全部占用", "Force Release All")
                                        : L10n.t("一键解除全部占用", "Release All Locks"),
                                    systemImage: "xmark.octagon",
                                    variant: .destructiveProminent,
                                    size: .compact
                                ) {
                                    let targets = fileLocksState.fileLocks.map { (pid: $0.pid, name: $0.processName) }
                                    let force = hasUnresponsive || NSEvent.modifierFlags.contains(.option)
                                    monitor.terminateProcesses(targets, force: force)
                                }
                                .help(hasUnresponsive
                                    ? L10n.t("部分进程未响应优雅退出，点击发送 SIGKILL 强制结束全部占用进程", "Some processes didn't respond to quit. Click to force quit (SIGKILL) all.")
                                    : L10n.t("请求全部占用进程优雅退出 (SIGTERM)；按住 ⌥ 点击可强制结束 (SIGKILL)", "Ask all locking processes to quit (SIGTERM); Option-click to force quit (SIGKILL)"))
                            }
                        }

                        Divider()

                        if fileLocksState.isScanningFileLocks {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L10n.t("正在扫描占用进程...", "Scanning locking processes...")).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12)
                        } else if fileLocksState.fileLocks.isEmpty {
                            if let diag = fileLocksState.scanDiagnostics, diag.hasIncompleteCoverage {
                                VStack(alignment: .leading, spacing: 6) {
                                    Label(
                                        L10n.t(
                                            "未发现可读取的占用进程，但部分进程或文件描述符无法访问，请谨慎删除或推出",
                                            "No accessible locking processes found, but some processes or file descriptors could not be read"
                                        ),
                                        systemImage: "exclamationmark.triangle.fill"
                                    )
                                    .foregroundStyle(TarsierPalette.warning)
                                    .font(.system(size: 12.5, weight: .medium))

                                    Text(diagnosticsSummary(diag))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 10)
                            } else {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(L10n.t("未发现占用进程，可安全删除或推出磁盘", "No locking processes found — safe to delete or eject"), systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(TarsierPalette.success)
                                        .font(.system(size: 13, weight: .medium))
                                    if let diag = fileLocksState.scanDiagnostics, diag.hasPartialSkips {
                                        Text(diagnosticsSummary(diag))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 10)
                            }
                        } else {
                            if let diag = fileLocksState.scanDiagnostics, (diag.totalSkippedProcesses > 0 || diag.failedVnodeFds > 0) {
                                Text(diagnosticsSummary(diag))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(fileLocksState.fileLocks) { lock in
                                HStack(spacing: 10) {
                                    Image(nsImage: monitor.icon(for: nil, executablePath: lock.executablePath))
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: "\(lock.processName) (PID \(lock.pid))")
                                            .font(.system(size: 12, weight: .semibold))
                                        Text("\(lock.accessMode.localizedTitle) · \(lock.path)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    let needsForce = terminationState.isUnresponsive(pid: lock.pid)
                                    TarsierActionButton(
                                        needsForce ? L10n.t("强制结束", "Force Quit") : L10n.t("结束进程", "Quit"),
                                        variant: needsForce ? .destructiveProminent : .destructive,
                                        size: .compact
                                    ) {
                                        let force = needsForce || NSEvent.modifierFlags.contains(.option)
                                        monitor.terminateProcess(pid: lock.pid, name: lock.processName, force: force)
                                    }
                                    .help(needsForce
                                        ? L10n.t("进程未响应优雅退出，点击发送 SIGKILL 强制结束", "Process didn't respond to quit. Click to force quit (SIGKILL).")
                                        : L10n.t("请求优雅退出 (SIGTERM)；按住 ⌥ 点击可强制结束 (SIGKILL)", "Ask process to quit (SIGTERM); Option-click to force quit (SIGKILL)"))
                                }
                                .padding(10)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(14)
                    .tarsierGlassCard(cornerRadius: 12)
                }
            }
            .padding(18)
        }
    }

    private func diagnosticsSummary(_ diag: FileLockScanDiagnostics) -> String {
        var parts: [String] = [
            L10n.t("已检查 \(diag.inspectedProcesses)/\(diag.totalProcesses) 个进程", "Inspected \(diag.inspectedProcesses)/\(diag.totalProcesses) processes")
        ]
        if diag.skippedOwnUserProcesses > 0 {
            parts.append(L10n.t("\(diag.skippedOwnUserProcesses) 个当前用户进程读取受限", "\(diag.skippedOwnUserProcesses) user processes unreadable"))
        }
        if diag.skippedOtherUserProcesses > 0 {
            parts.append(L10n.t("跳过 \(diag.skippedOtherUserProcesses) 个系统/其他用户进程", "\(diag.skippedOtherUserProcesses) system/other-user processes skipped"))
        }
        if diag.failedVnodeFds > 0 {
            parts.append(L10n.t("\(diag.failedVnodeFds) 个文件描述符读取失败", "\(diag.failedVnodeFds) file descriptors failed"))
        }
        return parts.joined(separator: " · ")
    }

    private func openFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            monitor.scanFileLocks(for: url.path)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                Task { @MainActor in monitor.scanFileLocks(for: url.path) }
            } else if let url = item as? URL {
                Task { @MainActor in monitor.scanFileLocks(for: url.path) }
            }
        }
        return true
    }
}
