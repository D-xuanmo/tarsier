import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 1. External Volumes Inspector Popover

struct ExternalVolumesInspectorPopover: View {
    @ObservedObject var toolManager: SystemToolManager
    var onOpenFileLocks: (String) -> Void

    private var activeFailures: [EjectVolumeFailure] {
        guard let report = toolManager.lastEjectReport, !report.failures.isEmpty else { return [] }
        let mountedPaths = Set(toolManager.externalVolumes.map(\.mountPath))
        return report.failures.filter { mountedPaths.contains($0.mountPath) }
    }

    private var isEjecting: Bool {
        toolManager.runningToolIDs.contains(.ejectAllVolumes)
    }

    var body: some View {
        let volumes = toolManager.externalVolumes
        let failures = activeFailures

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "eject.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(failures.isEmpty ? TarsierPalette.disk : TarsierPalette.warning)

                Text(L10n.t("外接磁盘与镜像", "External Volumes"))
                    .font(.system(size: 13, weight: .semibold))

                Spacer(minLength: 4)

                if toolManager.isRefreshingExternalVolumes && volumes.isEmpty {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L10n.t("检测中", "Checking"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(TarsierPalette.subtleSurface, in: Capsule())
                } else if volumes.isEmpty {
                    inspectorStatusPill(L10n.t("无外接卷", "None"), color: TarsierPalette.success)
                } else {
                    inspectorStatusPill(
                        L10n.t("已挂载 \(volumes.count) 个", "\(volumes.count) Mounted"),
                        color: failures.isEmpty ? TarsierPalette.disk : TarsierPalette.warning
                    )
                }
            }

            Text(
                L10n.t(
                    "查看并安全推出当前挂载的外接硬盘、U 盘、磁盘镜像与网络卷。若因被占用而推出失败，可直接跳转「文件占用」定位并释放锁进程。",
                    "View and safely eject mounted external drives, USB disks, DMGs, and network volumes. If a volume is busy, jump directly to File Locks to find locking processes."
                )
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)

            if !failures.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(TarsierPalette.warning)
                        Text(L10n.t("以下磁盘未能推出", "Failed to Eject"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(TarsierPalette.warning)
                    }

                    ForEach(failures) { failure in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(failure.name)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                Text(failure.message)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            TarsierActionButton(
                                L10n.t("排查文件占用", "Inspect Locks"),
                                systemImage: "lock.open.desktopcomputer",
                                variant: .primary(accent: TarsierPalette.warning),
                                size: .compact
                            ) {
                                onOpenFileLocks(failure.mountPath)
                            }
                        }
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.warningPillFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.7)
                        )
                )
            }

            if volumes.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(TarsierPalette.success)
                    Text(L10n.t("当前没有可推出的外接磁盘或镜像", "No ejectable external drives mounted"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 16)
            } else {
                let listContent = VStack(spacing: 0) {
                    ForEach(Array(volumes.enumerated()), id: \.element.id) { idx, vol in
                        if idx > 0 {
                            Rectangle()
                                .fill(TarsierPalette.hairline.opacity(0.65))
                                .frame(height: 1)
                        }
                        volumeRow(vol)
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

                if volumes.count > 4 {
                    ScrollView {
                        listContent
                    }
                    .frame(height: 220)
                } else {
                    listContent
                }
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            HStack(spacing: 8) {
                TarsierActionButton(
                    L10n.t("重新检测", "Refresh"),
                    systemImage: "arrow.clockwise",
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.refreshExternalVolumes()
                }
                .disabled(toolManager.isRefreshingExternalVolumes || isEjecting)

                Spacer(minLength: 4)

                if !volumes.isEmpty {
                    TarsierActionButton(
                        isEjecting ? L10n.t("正在推出...", "Ejecting...") : L10n.t("全部推出", "Eject All"),
                        systemImage: "eject.fill",
                        variant: .primary(accent: TarsierPalette.disk),
                        size: .compact
                    ) {
                        toolManager.runAction(.ejectAllVolumes)
                    }
                    .disabled(isEjecting)
                }
            }
        }
        .padding(14)
        .frame(width: 400)
    }

    private func volumeRow(_ vol: ExternalVolumeSummary) -> some View {
        let isEjectingThis = toolManager.ejectingVolumePath == vol.mountPath
        let isBusyAny = toolManager.runningToolIDs.contains(.ejectAllVolumes)

        return HStack(spacing: 9) {
            Image(systemName: vol.isNetworkVolume ? "externaldrive.connected.to.line.below" : "externaldrive")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TarsierPalette.disk)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(vol.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if !vol.fileSystemType.isEmpty {
                        Text(vol.fileSystemType)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if vol.totalBytes > 0 {
                        Text(ByteFormat.storageDecimal(vol.totalBytes))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(vol.mountPath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            TarsierIconButton(systemImage: "lock.open.desktopcomputer", size: 24) {
                onOpenFileLocks(vol.mountPath)
            }
            .help(L10n.t("在「文件占用」中扫描此磁盘", "Inspect locking processes for this volume"))

            if isEjectingThis {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 44, alignment: .trailing)
            } else {
                TarsierActionButton(
                    L10n.t("推出", "Eject"),
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.ejectExternalVolume(mountPath: vol.mountPath)
                }
                .disabled(isBusyAny)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

// MARK: - 2. Sleep Assertions & Wake Log Inspector Popover

struct SleepAssertionsInspectorPopover: View {
    @ObservedObject var toolManager: SystemToolManager
    var onLocateProcess: (Int32) -> Void

    private let currentPID = ProcessInfo.processInfo.processIdentifier

    var body: some View {
        let assertions = toolManager.sleepAssertions
        let events = toolManager.recentWakeEvents

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(assertions.isEmpty ? TarsierPalette.success : TarsierPalette.warning)

                Text(L10n.t("休眠阻止项与唤醒速查", "Sleep Blockers & Wake Log"))
                    .font(.system(size: 13, weight: .semibold))

                Spacer(minLength: 4)

                if assertions.isEmpty {
                    inspectorStatusPill(L10n.t("当前可正常休眠", "Sleep Allowed"), color: TarsierPalette.success)
                } else {
                    inspectorStatusPill(
                        L10n.t("\(assertions.count) 项阻止休眠", "\(assertions.count) Active"),
                        color: TarsierPalette.warning
                    )
                }
            }

            // Section 1: Active Assertions
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("当前阻止休眠 / 息屏的进程", "Active Sleep Assertions"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if toolManager.isInspectingSleepAssertions && assertions.isEmpty {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在读取电源断言...", "Reading power assertions..."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
                } else if assertions.isEmpty {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(TarsierPalette.success)
                        Text(L10n.t("当前没有进程阻止系统或显示器休眠", "No processes are currently preventing sleep"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    let list = VStack(spacing: 0) {
                        ForEach(Array(assertions.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle()
                                    .fill(TarsierPalette.hairline.opacity(0.65))
                                    .frame(height: 1)
                            }
                            assertionRow(item)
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

                    if assertions.count > 4 {
                        ScrollView { list }
                            .frame(height: 185)
                    } else {
                        list
                    }
                }
            }

            // Section 2: Recent Wake / Sleep Log
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("最近休眠与唤醒记录", "Recent Sleep / Wake Log"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                if toolManager.isLoadingWakeEvents {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在读取 pmset 唤醒日志...", "Loading pmset wake log..."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                } else if events.isEmpty {
                    Text(L10n.t("暂未读取到近期的休眠或唤醒事件", "No recent sleep or wake events found"))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    let logList = VStack(spacing: 0) {
                        ForEach(Array(events.enumerated()), id: \.element.id) { idx, ev in
                            if idx > 0 {
                                Rectangle()
                                    .fill(TarsierPalette.hairline.opacity(0.6))
                                    .frame(height: 1)
                            }
                            wakeEventRow(ev)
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

                    if events.count > 5 {
                        ScrollView { logList }
                            .frame(height: 170)
                    } else {
                        logList
                    }
                }
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            HStack {
                Text(L10n.t("数据来自原生 IOKit 与 pmset（只读，无需权限）", "Read-only via native IOKit & pmset (no admin required)"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                TarsierActionButton(
                    L10n.t("刷新", "Refresh"),
                    systemImage: "arrow.clockwise",
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.refreshSleepAssertions()
                    toolManager.refreshWakeEvents()
                }
                .disabled(toolManager.isInspectingSleepAssertions || toolManager.isLoadingWakeEvents)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private func assertionRow(_ item: SleepAssertionItem) -> some View {
        let isSelf = item.pid == currentPID
        let badgeColor: Color = item.blocksDisplaySleep ? TarsierPalette.warning : TarsierPalette.accent
        let badgeText = item.blocksDisplaySleep
            ? L10n.t("阻止息屏", "Display")
            : L10n.t("阻止休眠", "System")

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.processName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(verbatim: "PID \(item.pid)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text(badgeText)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.14), in: Capsule())
                    if isSelf {
                        Text(L10n.t("本应用", "This App"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(TarsierPalette.battery)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(TarsierPalette.battery.opacity(0.14), in: Capsule())
                    }
                }
                Text(item.reason)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.reason)
            }

            Spacer(minLength: 4)

            if !isSelf && item.pid > 1 {
                TarsierActionButton(
                    L10n.t("定位进程", "Locate"),
                    variant: .secondary,
                    size: .compact
                ) {
                    onLocateProcess(item.pid)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
    }

    private func wakeEventRow(_ event: WakeLogEvent) -> some View {
        let dotColor: Color
        let kindText: String
        switch event.kind {
        case .wake:
            dotColor = TarsierPalette.accent
            kindText = L10n.t("唤醒", "Wake")
        case .darkWake:
            dotColor = TarsierPalette.warning
            kindText = L10n.t("暗唤醒", "DarkWake")
        case .sleep:
            dotColor = .secondary
            kindText = L10n.t("休眠", "Sleep")
        }

        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
                .offset(y: -1)
            Text(event.timestampText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .fixedSize()
            Text(kindText)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(dotColor)
                .frame(minWidth: 38, alignment: .leading)
            Text(event.reason)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(event.reason)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - 3. Quarantine Inspector Sheet (uses .sheet so NSOpenPanel won't dismiss it)

struct QuarantineInspectorSheet: View {
    @ObservedObject var toolManager: SystemToolManager
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted: Bool = false

    private var isClearing: Bool {
        toolManager.runningToolIDs.contains(.clearQuarantine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.gpu.opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TarsierPalette.gpu)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t("解除应用隔离属性", "Clear App Quarantine"))
                        .font(.system(size: 14, weight: .bold))
                    Text(L10n.t("先检查隔离来源与签名，确认安全后再移除 com.apple.quarantine", "Inspect quarantine origin and signature before removing com.apple.quarantine"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                TarsierIconButton(systemImage: "xmark", size: 26) {
                    dismiss()
                }
            }

            // Drop Zone
            VStack(spacing: 9) {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 24))
                    .foregroundStyle(isDropTargeted ? TarsierPalette.accent : TarsierPalette.gpu)
                Text(L10n.t("将 .app 应用、安装包或文件夹拖放到这里", "Drop an .app bundle, installer, or folder here"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L10n.t("仅读取并清理所选目标的隔离标记，不会关闭系统 Gatekeeper", "Only inspects/clears the selected item — system Gatekeeper stays enabled"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TarsierActionButton(
                    L10n.t("选择应用 / 文件", "Choose App / File"),
                    systemImage: "folder.badge.plus",
                    variant: .secondary,
                    size: .compact
                ) {
                    openFilePicker()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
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

            // Inspection Result
            if toolManager.isInspectingQuarantine {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在检查隔离属性与代码签名...", "Inspecting quarantine metadata and code signature..."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 14)
            } else if let result = toolManager.quarantineInspection {
                inspectionResultCard(result)
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // Footer
            HStack(spacing: 8) {
                if let result = toolManager.quarantineInspection {
                    TarsierActionButton(
                        L10n.t("重新检查", "Recheck"),
                        systemImage: "arrow.clockwise",
                        variant: .secondary,
                        size: .compact
                    ) {
                        toolManager.inspectQuarantine(at: result.path)
                    }
                    .disabled(toolManager.isInspectingQuarantine || isClearing)
                }

                Spacer()

                TarsierActionButton(
                    L10n.t("关闭", "Close"),
                    variant: .secondary,
                    size: .compact
                ) {
                    dismiss()
                }

                if let result = toolManager.quarantineInspection {
                    TarsierActionButton(
                        isClearing ? L10n.t("移除中...", "Clearing...") : L10n.t("移除隔离标记", "Clear Quarantine"),
                        systemImage: "checkmark.shield.fill",
                        variant: .primary(accent: TarsierPalette.gpu),
                        size: .compact
                    ) {
                        toolManager.clearQuarantineForCurrentTarget()
                    }
                    .disabled(!result.hasQuarantine || result.isProtectedSystemPath || isClearing || toolManager.isInspectingQuarantine)
                }
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func inspectionResultCard(_ result: QuarantineInspectionResult) -> some View {
        let icon = NSWorkspace.shared.icon(forFile: result.path)
        let statusText: String
        let statusColor: Color
        if result.isProtectedSystemPath {
            statusText = L10n.t("系统保护路径", "System Protected")
            statusColor = TarsierPalette.danger
        } else if result.hasQuarantine {
            statusText = L10n.t("存在隔离标记", "Quarantined")
            statusColor = TarsierPalette.warning
        } else {
            statusText = L10n.t("无隔离标记", "Clean")
            statusColor = TarsierPalette.success
        }

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(result.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        inspectorStatusPill(statusText, color: statusColor)
                    }
                    Text(result.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }

            Rectangle().fill(TarsierPalette.hairline.opacity(0.65)).frame(height: 1)

            VStack(alignment: .leading, spacing: 5) {
                detailRow(
                    label: L10n.t("代码签名", "Code Signature"),
                    value: result.codeSignSummary
                )
                if let agent = result.quarantineAgent {
                    detailRow(
                        label: L10n.t("下载来源", "Download Agent"),
                        value: agent
                    )
                }
                if let ts = result.quarantineTimestamp {
                    detailRow(
                        label: L10n.t("隔离时间", "Quarantined At"),
                        value: Self.dateFormatter.string(from: ts)
                    )
                }
            }

            if result.isProtectedSystemPath {
                Text(L10n.t("该路径位于 macOS 系统保护目录下，已禁止修改其扩展属性。", "This path is inside a macOS system-protected location and cannot be modified."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(TarsierPalette.danger)
            } else if result.hasQuarantine {
                Text(L10n.t("仅对确认来自可信渠道的应用或文件移除隔离标记。", "Only clear quarantine on apps or files you trust and verified from their source."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(TarsierPalette.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(statusColor.opacity(0.32), lineWidth: 0.75)
                )
        )
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            toolManager.inspectQuarantine(at: url.path)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                Task { @MainActor in toolManager.inspectQuarantine(at: url.path) }
            } else if let url = item as? URL {
                Task { @MainActor in toolManager.inspectQuarantine(at: url.path) }
            }
        }
        return true
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()
}

// MARK: - Shared Status Pill

private func inspectorStatusPill(_ text: String, color: Color) -> some View {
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
