import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FileLocksView: View {
    let monitor: SystemMonitor
    @ObservedObject var fileLocksState: SystemMonitor.FileLocksState
    @ObservedObject private var settings = AppSettings.shared
    @State private var isDropTargeted: Bool = false

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.fileLocksState = monitor.fileLocksState
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: "lock.open.desktopcomputer")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.t("将任意文件、文件夹或无法推出的外接硬盘拖放到这里", "Drop any file, folder, or un-ejectable external drive here"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L10n.t("快速查找正在使用该文件或文件夹的进程，方便安全解除占用", "Quickly find processes holding a file or folder open so you can release them safely"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        TarsierActionButton(
                            L10n.t("选择文件 / 文件夹", "Choose File / Folder"),
                            systemImage: "folder.badge.plus",
                            variant: .primary(accent: TarsierPalette.cpu)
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
                            isDropTargeted ? Color.accentColor : Color.primary.opacity(0.22),
                            style: StrokeStyle(lineWidth: 2, dash: [6, 5])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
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
                                TarsierActionButton(
                                    L10n.t("一键解除全部占用", "Release All Locks"),
                                    systemImage: "xmark.octagon",
                                    variant: .destructiveProminent,
                                    size: .compact
                                ) {
                                    let pids = Set(fileLocksState.fileLocks.map(\.pid))
                                    for pid in pids {
                                        if let item = fileLocksState.fileLocks.first(where: { $0.pid == pid }) {
                                            monitor.terminateProcess(pid: pid, name: item.processName, force: false)
                                        }
                                    }
                                }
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
                            Label(L10n.t("未发现占用进程，可安全删除或推出磁盘", "No locking processes found — safe to delete or eject"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.system(size: 13, weight: .medium))
                                .padding(.vertical, 12)
                        } else {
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
                                    TarsierActionButton(L10n.t("结束进程", "Quit"), variant: .destructive, size: .compact) {
                                        monitor.terminateProcess(pid: lock.pid, name: lock.processName, force: false)
                                    }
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
