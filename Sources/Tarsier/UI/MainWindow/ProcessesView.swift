import SwiftUI
import AppKit

enum ProcessViewMode: String, CaseIterable {
    case app = "应用视图"
    case tree = "进程树"
    case flat = "平铺列表"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .app: return L10n.t("应用视图", "Apps")
        case .tree: return L10n.t("进程树", "Tree")
        case .flat: return L10n.t("平铺列表", "List")
        }
    }
}

enum ProcessSortColumn: String, CaseIterable {
    case name = "名称"
    case pid = "PID"
    case cpu = "CPU"
    case memory = "内存"
    case diskRead = "磁盘读取"
    case diskWrite = "磁盘写入"
    case threads = "线程"
    case handles = "句柄"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .name: return L10n.t("名称", "Name")
        case .pid: return "PID"
        case .cpu: return "CPU"
        case .memory: return L10n.t("内存", "Memory")
        case .diskRead: return L10n.t("磁盘读取", "Disk R")
        case .diskWrite: return L10n.t("磁盘写入", "Disk W")
        case .threads: return L10n.t("线程", "Threads")
        case .handles: return L10n.t("句柄", "Handles")
        }
    }
}

private enum ProcessTableCol {
    static let pid: CGFloat = 48
    static let cpu: CGFloat = 62
    static let memory: CGFloat = 74
    static let diskRead: CGFloat = 62
    static let diskWrite: CGFloat = 62
    static let threads: CGFloat = 58
    static let handles: CGFloat = 60
    static let rowHeight: CGFloat = 30
}

private func formatProcessCount(_ value: Int) -> String {
    value.formatted(.number.grouping(.automatic))
}

// MARK: - Equatable Row Models

private struct AppGroupRowModel: Equatable {
    let groupKey: String
    let appName: String
    let bundlePath: String?
    let executablePath: String
    let primaryPid: Int32
    let processCount: Int
    let isMulti: Bool
    let isExpanded: Bool
    let isRosetta: Bool
    let isRestricted: Bool
    let totalCPU: Double
    let totalMemoryBytes: UInt64
    let totalDiskReadBytesPerSec: Double
    let totalDiskWriteBytesPerSec: Double
    let totalThreads: Int32
    let totalHandles: Int32
    let isSelected: Bool
    let isClickPinned: Bool
    let managedServiceCount: Int
    let pinAnchor: ProcessRowPinAnchor
    let totalSystemMemoryBytes: UInt64
}

private struct ProcessRowModel: Equatable {
    let pid: Int32
    let name: String
    let bundlePath: String?
    let executablePath: String
    let indent: CGFloat
    let isEfficiencyMode: Bool
    let isRosetta: Bool
    let isRestricted: Bool
    let cpuPercent: Double
    let memoryBytes: UInt64
    let diskReadBytesPerSec: Double
    let diskWriteBytesPerSec: Double
    let threadCount: Int32
    let handleCount: Int32
    let isSelected: Bool
    let isClickPinned: Bool
    let pinAnchor: ProcessRowPinAnchor
    let totalSystemMemoryBytes: UInt64
}

private enum ProcessDisplayRow: Identifiable, Equatable {
    case appGroup(AppGroupRowModel)
    case process(ProcessRowModel)

    var id: String {
        switch self {
        case let .appGroup(model): return "grp:\(model.groupKey)"
        case let .process(model): return "pid:\(model.pid)"
        }
    }
}

// MARK: - Main View

struct ProcessesView: View {
    let monitor: SystemMonitor
    @ObservedObject private var listSignal: SystemMonitor.ProcessListSignal
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var freezeController = ProcessRowFreezeController()

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.listSignal = monitor.processListSignal
    }

    @State private var viewMode: ProcessViewMode = .app
    @State private var archFilter: ProcessArchitecture = .all
    @State private var sortCol: ProcessSortColumn = .cpu
    @State private var sortAscending: Bool = false
    @State private var onlyHighLoad: Bool = false
    @State private var searchText: String = ""
    @State private var expandedGroups: Set<String> = []
    @State private var diagnosisTarget: ProcessItem?
    @State private var hoveredSortCol: ProcessSortColumn? = nil

    @State private var displayRows: [ProcessDisplayRow] = []
    @State private var displayCount: Int = 0
    @State private var displayWarningCount: Int = 0
    @State private var displayRunningAppCount: Int = 0

    var body: some View {
        VStack(spacing: 12) {
            ProcessMetricsOverviewBar(monitor: monitor)
            toolbar
            HStack(spacing: 12) {
                processListPane
                    .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
                ProcessInspectorPane(
                    monitor: monitor,
                    terminationState: monitor.terminationState,
                    startupState: monitor.startupState,
                    freezeController: freezeController,
                    diagnosisTarget: $diagnosisTarget
                )
                .frame(width: 272)
                .frame(maxHeight: .infinity)
            }
        }
        .padding(14)
        .onAppear {
            rebuildDisplayRows(force: true)
        }
        .onDisappear {
            freezeController.resetAll()
        }
        .onChangeCompat(of: listSignal.revision) { _ in
            rebuildDisplayRows()
        }
        .onChangeCompat(of: listSignal.selectedPid) { _ in
            rebuildDisplayRows()
        }
        .onChangeCompat(of: freezeController.pinRevision) { _ in
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: expandedGroups) { _ in
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: viewMode) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: archFilter) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: sortCol) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: sortAscending) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: onlyHighLoad) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .onChangeCompat(of: searchText) { _ in
            freezeController.invalidateForSortOrFilterChange()
            rebuildDisplayRows(force: true)
        }
        .sheet(item: $diagnosisTarget) { target in
            ProcessDiagnosisSheet(target: target, monitor: monitor)
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        let count = onlyHighLoad ? displayWarningCount : displayCount
        return HStack(spacing: 10) {
            TarsierSegmentedControl(
                options: ProcessViewMode.allCases,
                selection: $viewMode,
                title: \.localizedTitle
            )

            TarsierSegmentedControl(
                options: ProcessArchitecture.allCases,
                selection: $archFilter,
                title: \.localizedTitle
            )

            Text(verbatim: viewMode == .app && searchText.isEmpty && archFilter == .all && !onlyHighLoad
                 ? L10n.t("\(displayRunningAppCount) 个应用 · \(count) 个进程", "\(displayRunningAppCount) apps · \(count) procs")
                 : L10n.t("\(count) 个进程", "\(count) procs"))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if displayWarningCount > 0 || onlyHighLoad {
                Button {
                    onlyHighLoad.toggle()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: onlyHighLoad ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(verbatim: onlyHighLoad
                             ? L10n.t("仅看高负载 (\(displayWarningCount))", "High Load (\(displayWarningCount))")
                             : "\(displayWarningCount)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if onlyHighLoad {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                    }
                    .foregroundStyle(onlyHighLoad ? Color.white : TarsierPalette.warning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        onlyHighLoad ? TarsierPalette.warningSolid : TarsierPalette.warningPillFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .help(onlyHighLoad
                      ? L10n.t("点击恢复显示全部进程", "Click to show all processes")
                      : L10n.t(
                        "发现 \(displayWarningCount) 个高负载进程（CPU ≥ 80% 或内存 ≥ 20%），点击仅看高负载",
                        "\(displayWarningCount) high-load \(displayWarningCount == 1 ? "process" : "processes") (CPU ≥ 80% or Mem ≥ 20%). Click to filter."
                      ))
            }

            Spacer()

            TarsierSearchField(placeholder: L10n.t("过滤进程 / PID / 用户", "Filter process / PID / user"), text: $searchText)
        }
    }

    // MARK: - Process Table Card

    private var processListPane: some View {
        VStack(spacing: 0) {
            processTableHeader
            Rectangle()
                .fill(TarsierPalette.hairline)
                .frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(displayRows) { row in
                        switch row {
                        case let .appGroup(model):
                            AppGroupDisplayRowView(
                                monitor: monitor,
                                model: model,
                                onToggleExpand: toggleGroupExpansion,
                                onSelect: handleSelectGroup,
                                onHoverChange: handleHoverChange,
                                onUnpin: handleUnpin,
                                onQuitGroup: handleQuitGroup,
                                onForceQuitGroup: handleForceQuitGroup,
                                onStopManagedServices: handleStopGroupServices,
                                onTerminateSingle: handleTerminateSingle,
                                onTerminateTree: handleTerminateTree
                            )
                            .equatable()
                        case let .process(model):
                            ProcessItemDisplayRowView(
                                monitor: monitor,
                                model: model,
                                onSelect: handleSelectProcess,
                                onHoverChange: handleHoverChange,
                                onUnpin: handleUnpin,
                                onTerminateSingle: handleTerminateSingle,
                                onTerminateTree: handleTerminateTree
                            )
                            .equatable()
                        }
                    }
                }
                .padding(.vertical, 6)
                .background(
                    ProcessScrollObserver(
                        onScrollStart: {
                            freezeController.userDidStartScrolling {
                                rebuildDisplayRows(force: true)
                            }
                        },
                        onScrollEnd: {
                            freezeController.userDidEndLiveScrolling {
                                rebuildDisplayRows(force: true)
                            }
                        }
                    )
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .tarsierGlassCard(cornerRadius: 12)
    }

    // MARK: - Single-Row Table Header

    private var processTableHeader: some View {
        HStack(spacing: 6) {
            tableHeaderCell(column: .name, width: nil, alignment: .leading)
            tableHeaderCell(column: .pid, width: ProcessTableCol.pid, alignment: .trailing)
            tableHeaderCell(column: .cpu, width: ProcessTableCol.cpu, alignment: .trailing)
            tableHeaderCell(column: .memory, width: ProcessTableCol.memory, alignment: .trailing)
            tableHeaderCell(column: .diskRead, width: ProcessTableCol.diskRead, alignment: .trailing)
            tableHeaderCell(column: .diskWrite, width: ProcessTableCol.diskWrite, alignment: .trailing)
            tableHeaderCell(column: .threads, width: ProcessTableCol.threads, alignment: .trailing)
            tableHeaderCell(column: .handles, width: ProcessTableCol.handles, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .background(TarsierPalette.subtleSurface.opacity(0.65))
    }

    private func tableHeaderCell(
        column: ProcessSortColumn,
        width: CGFloat?,
        alignment: Alignment
    ) -> some View {
        let isSorted = sortCol == column
        let isHovered = hoveredSortCol == column

        return Button {
            toggleSort(column)
        } label: {
            HStack(spacing: 3) {
                Text(column.localizedTitle)
                    .font(.system(size: 11, weight: isSorted ? .semibold : .medium))
                    .foregroundStyle(isSorted ? .primary : .secondary)
                    .lineLimit(1)
                if isSorted {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 3)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .frame(width: width, alignment: alignment)
            .background(isHovered ? TarsierPalette.hoverSurface : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredSortCol = hovering ? column : (hoveredSortCol == column ? nil : hoveredSortCol)
        }
    }

    private func toggleSort(_ column: ProcessSortColumn) {
        if sortCol == column {
            sortAscending.toggle()
        } else {
            sortCol = column
            sortAscending = (column == .name)
        }
    }

    // MARK: - Row Actions (resolve live models from monitor at action time)

    private func toggleGroupExpansion(_ groupKey: String) {
        if expandedGroups.contains(groupKey) {
            expandedGroups.remove(groupKey)
        } else {
            expandedGroups.insert(groupKey)
        }
    }

    private func handleSelectGroup(_ primaryPid: Int32, _ anchor: ProcessRowPinAnchor) {
        monitor.selectedPid = primaryPid
        freezeController.clickRow(anchor: anchor)
    }

    private func handleSelectProcess(_ pid: Int32, _ anchor: ProcessRowPinAnchor) {
        monitor.selectedPid = pid
        freezeController.clickRow(anchor: anchor)
    }

    private func handleHoverChange(_ hovering: Bool, _ anchor: ProcessRowPinAnchor) {
        if hovering {
            freezeController.hoverEntered(anchor: anchor)
        } else {
            freezeController.hoverExited(target: anchor.target)
        }
    }

    private func handleUnpin() {
        freezeController.unpinClicked()
    }

    private func handleQuitGroup(_ groupKey: String) {
        guard let grp = monitor.appGroups.first(where: { $0.groupKey == groupKey }) else { return }
        monitor.terminateProcesses(grp.processes.map { (pid: $0.pid, name: $0.name) }, force: false)
    }

    private func handleForceQuitGroup(_ groupKey: String) {
        guard let grp = monitor.appGroups.first(where: { $0.groupKey == groupKey }) else { return }
        monitor.terminateProcesses(grp.processes.map { (pid: $0.pid, name: $0.name) }, force: true)
    }

    private func handleStopGroupServices(_ groupKey: String) {
        guard let grp = monitor.appGroups.first(where: { $0.groupKey == groupKey }) else { return }
        monitor.stopManagedServices(for: grp.processes, displayName: grp.appName)
    }

    private func handleTerminateSingle(_ pid: Int32, _ force: Bool) {
        guard let proc = monitor.processes.first(where: { $0.pid == pid }) else { return }
        monitor.terminateProcess(pid: proc.pid, name: proc.name, force: force)
    }

    private func handleTerminateTree(_ pid: Int32, _ force: Bool) {
        guard let proc = monitor.processes.first(where: { $0.pid == pid }) else { return }
        monitor.terminateProcessTree(pid: proc.pid, name: proc.name, force: force)
    }

    // MARK: - Cached Display Row Builder

    private func isHighLoad(_ p: ProcessItem, totalMemory: UInt64) -> Bool {
        ProcessItem.isHighLoad(cpu: p.cpuPercent, memory: p.memoryBytes, totalMemory: totalMemory)
    }

    private func matchesBaseFilter(_ p: ProcessItem, query: String) -> Bool {
        if archFilter != .all && p.architecture != archFilter { return false }
        if query.isEmpty { return true }
        return p.name.lowercased().contains(query)
            || p.appName.lowercased().contains(query)
            || "\(p.pid)".contains(query)
            || p.user.lowercased().contains(query)
    }

    private func isClickPinnedPid(_ pid: Int32, in target: ProcessRowPinTarget?) -> Bool {
        guard let target else { return false }
        switch target {
        case let .flatProcess(pinnedPid):
            return pinnedPid == pid
        case let .treeProcess(_, pinnedPid):
            return pinnedPid == pid
        case let .appGroup(_, childPid):
            return childPid == pid
        }
    }

    private struct StartupServiceIndex {
        var byPid: [Int32: Set<String>] = [:]
        var byExec: [String: Set<String>] = [:]
        var byBundlePrefix: [(prefix: String, plistPath: String)] = []

        init(items: [StartupItem]) {
            guard !items.isEmpty else { return }
            for item in items {
                if let pid = item.pid {
                    byPid[pid, default: []].insert(item.plistPath)
                }
                let prog = StartupManager.normalizedPath(item.program)
                if !prog.isEmpty && !StartupManager.isGenericExecutable(prog) {
                    byExec[prog, default: []].insert(item.plistPath)
                }
                if !prog.isEmpty {
                    byBundlePrefix.append((prefix: prog, plistPath: item.plistPath))
                }
            }
        }

        func count(for processes: [ProcessItem]) -> Int {
            guard !byBundlePrefix.isEmpty || !byPid.isEmpty || !byExec.isEmpty else { return 0 }
            var matched: Set<String> = []
            var checkedBundles: Set<String> = []
            for proc in processes {
                if let pidMatches = byPid[proc.pid] {
                    matched.formUnion(pidMatches)
                }
                let exec = StartupManager.normalizedPath(proc.executablePath)
                if !exec.isEmpty && !StartupManager.isGenericExecutable(exec),
                   let execMatches = byExec[exec] {
                    matched.formUnion(execMatches)
                }
                let bundleRoot: String? = {
                    if let bp = proc.bundlePath, !bp.isEmpty {
                        return StartupManager.normalizedPath(bp)
                    }
                    return StartupManager.enclosingAppBundlePath(for: exec)
                }()
                if let bundleRoot, checkedBundles.insert(bundleRoot).inserted {
                    let prefix = bundleRoot + "/"
                    for entry in byBundlePrefix where entry.prefix.hasPrefix(prefix) {
                        matched.insert(entry.plistPath)
                    }
                }
            }
            return matched.count
        }
    }

    private func rebuildDisplayRows(force: Bool = false) {
        if !force && freezeController.isUserScrolling {
            freezeController.markDeferredUpdateDuringScroll()
            return
        }

        let totalMemory = monitor.memory.totalBytes
        let allProcesses = monitor.processes
        let allGroups = monitor.appGroups
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()

        let baseProcesses: [ProcessItem] = (q.isEmpty && archFilter == .all)
            ? allProcesses
            : allProcesses.filter { matchesBaseFilter($0, query: q) }
        let warningCount = (q.isEmpty && archFilter == .all)
            ? monitor.highLoadProcessCount
            : baseProcesses.reduce(0) { $0 + (isHighLoad($1, totalMemory: totalMemory) ? 1 : 0) }

        displayCount = baseProcesses.count
        displayWarningCount = warningCount
        displayRunningAppCount = monitor.runningAppCount

        let liveGroupKeys = Set(allGroups.map(\.groupKey))
        let livePids = Set(allProcesses.map(\.pid))
        freezeController.pruneMissingPins(appGroupKeys: liveGroupKeys, pids: livePids)

        let clickAnchor = freezeController.clickAnchor
        let hoverAnchor = freezeController.hoverAnchor
        let clickTarget = freezeController.clickPinnedTarget
        let selectedPid = monitor.selectedPid

        switch viewMode {
        case .app:
            let baseGroups: [AppProcessGroup]
            if q.isEmpty && archFilter == .all && !onlyHighLoad {
                baseGroups = allGroups
            } else {
                baseGroups = allGroups.compactMap { grp -> AppProcessGroup? in
                    let isClickPinnedGroup: Bool
                    let clickPinnedChildPid: Int32?
                    if case let .appGroup(pinnedKey, pinnedChild) = clickTarget, pinnedKey == grp.groupKey {
                        isClickPinnedGroup = true
                        clickPinnedChildPid = pinnedChild
                    } else {
                        isClickPinnedGroup = false
                        clickPinnedChildPid = nil
                    }

                    let kids = grp.processes.filter { p in
                        guard matchesBaseFilter(p, query: q) else { return false }
                        if !onlyHighLoad { return true }
                        if isHighLoad(p, totalMemory: totalMemory) { return true }
                        if isClickPinnedGroup {
                            if let clickPinnedChildPid {
                                return p.pid == clickPinnedChildPid
                            }
                            return true
                        }
                        return false
                    }
                    guard !kids.isEmpty else { return nil }
                    let totalRead = kids.reduce(0) { $0 + $1.diskReadBytesPerSec }
                    let totalWrite = kids.reduce(0) { $0 + $1.diskWriteBytesPerSec }
                    return AppProcessGroup(
                        groupKey: grp.groupKey,
                        appName: grp.appName,
                        bundlePath: grp.bundlePath,
                        primaryPid: kids[0].pid,
                        totalCPU: kids.reduce(0) { $0 + $1.cpuPercent },
                        totalMemoryBytes: kids.reduce(0) { $0 + $1.memoryBytes },
                        totalDiskReadBytesPerSec: totalRead,
                        totalDiskWriteBytesPerSec: totalWrite,
                        totalDiskBytesPerSec: totalRead + totalWrite,
                        totalThreads: kids.reduce(0) { $0 + $1.threadCount },
                        totalHandles: kids.reduce(0) { $0 + $1.handleCount },
                        processes: kids
                    )
                }
            }

            let sortedGroups: [AppProcessGroup]
            if q.isEmpty && archFilter == .all && !onlyHighLoad && sortCol == .cpu && !sortAscending {
                // 默认排序已在后台按 totalCPU 降序 + 确定性次级键排好，避免主线程重复排序
                sortedGroups = baseGroups
            } else {
                sortedGroups = ProcessListOrdering.sortAppGroups(baseGroups, by: sortCol, ascending: sortAscending)
            }

            let stabilizedGroups = ProcessListStabilizer.stabilizeAppGroups(
                sortedGroups,
                clickPin: clickAnchor,
                hoverPin: hoverAnchor
            )
            freezeController.markHoverDisplaced(
                ProcessListStabilizer.isAppGroupHoverDisplaced(
                    sortedGroups: sortedGroups,
                    stabilizedGroups: stabilizedGroups,
                    hoverPin: hoverAnchor
                )
            )

            let serviceIndex = monitor.startupItems.isEmpty ? nil : StartupServiceIndex(items: monitor.startupItems)
            var rows: [ProcessDisplayRow] = []
            rows.reserveCapacity(stabilizedGroups.count + expandedGroups.count * 4)

            for (gIdx, grp) in stabilizedGroups.enumerated() {
                let isMulti = grp.processes.count > 1
                let isExpanded = expandedGroups.contains(grp.groupKey)
                let parentTarget = ProcessRowPinTarget.appGroup(groupKey: grp.groupKey, childPid: nil)
                let parentAnchor = ProcessRowPinAnchor(target: parentTarget, primaryIndex: gIdx)
                let managedCount = (isMulti && serviceIndex != nil) ? serviceIndex!.count(for: grp.processes) : 0

                rows.append(.appGroup(AppGroupRowModel(
                    groupKey: grp.groupKey,
                    appName: grp.appName,
                    bundlePath: grp.bundlePath,
                    executablePath: grp.processes.first?.executablePath ?? "",
                    primaryPid: grp.primaryPid,
                    processCount: grp.processes.count,
                    isMulti: isMulti,
                    isExpanded: isExpanded,
                    isRosetta: grp.processes.first?.architecture == .rosetta,
                    isRestricted: grp.processes.allSatisfy(\.isSystemRestricted),
                    totalCPU: grp.totalCPU,
                    totalMemoryBytes: grp.totalMemoryBytes,
                    totalDiskReadBytesPerSec: grp.totalDiskReadBytesPerSec,
                    totalDiskWriteBytesPerSec: grp.totalDiskWriteBytesPerSec,
                    totalThreads: grp.totalThreads,
                    totalHandles: grp.totalHandles,
                    isSelected: selectedPid == grp.primaryPid,
                    isClickPinned: clickTarget == parentTarget,
                    managedServiceCount: managedCount,
                    pinAnchor: parentAnchor,
                    totalSystemMemoryBytes: totalMemory
                )))

                if isMulti && isExpanded {
                    for (cIdx, child) in grp.processes.enumerated() {
                        let childTarget = ProcessRowPinTarget.appGroup(groupKey: grp.groupKey, childPid: child.pid)
                        let childAnchor = ProcessRowPinAnchor(
                            target: childTarget,
                            primaryIndex: gIdx,
                            childIndex: cIdx
                        )
                        rows.append(.process(ProcessRowModel(
                            pid: child.pid,
                            name: child.name,
                            bundlePath: child.bundlePath,
                            executablePath: child.executablePath,
                            indent: 24,
                            isEfficiencyMode: child.isEfficiencyMode,
                            isRosetta: child.architecture == .rosetta,
                            isRestricted: child.isSystemRestricted,
                            cpuPercent: child.cpuPercent,
                            memoryBytes: child.memoryBytes,
                            diskReadBytesPerSec: child.diskReadBytesPerSec,
                            diskWriteBytesPerSec: child.diskWriteBytesPerSec,
                            threadCount: child.threadCount,
                            handleCount: child.handleCount,
                            isSelected: selectedPid == child.pid,
                            isClickPinned: clickTarget == childTarget,
                            pinAnchor: childAnchor,
                            totalSystemMemoryBytes: totalMemory
                        )))
                    }
                }
            }
            displayRows = rows

        case .tree:
            let filtered = onlyHighLoad
                ? baseProcesses.filter { isHighLoad($0, totalMemory: totalMemory) || isClickPinnedPid($0.pid, in: clickTarget) }
                : baseProcesses
            let sortedNodes = monitor.buildProcessTree(filtered: filtered)
            let stabilizedNodes = ProcessListStabilizer.stabilizeTreeNodes(
                sortedNodes,
                clickPin: clickAnchor,
                hoverPin: hoverAnchor
            )
            freezeController.markHoverDisplaced(
                ProcessListStabilizer.isTreeHoverDisplaced(
                    sortedNodes: sortedNodes,
                    stabilizedNodes: stabilizedNodes,
                    hoverPin: hoverAnchor
                )
            )

            let branches = ProcessListStabilizer.splitTreeBranches(stabilizedNodes)
            var rows: [ProcessDisplayRow] = []
            rows.reserveCapacity(stabilizedNodes.count)

            for (branchIdx, branch) in branches.enumerated() {
                guard let rootPid = branch.first?.process.pid else { continue }
                let branchOrder = branch.map(\.process.pid)
                for node in branch {
                    let proc = node.process
                    let target = ProcessRowPinTarget.treeProcess(rootPid: rootPid, pid: proc.pid)
                    let anchor = ProcessRowPinAnchor(
                        target: target,
                        primaryIndex: branchIdx,
                        branchOrder: branchOrder
                    )
                    rows.append(.process(ProcessRowModel(
                        pid: proc.pid,
                        name: proc.name,
                        bundlePath: proc.bundlePath,
                        executablePath: proc.executablePath,
                        indent: CGFloat(node.depth) * 16,
                        isEfficiencyMode: proc.isEfficiencyMode,
                        isRosetta: proc.architecture == .rosetta,
                        isRestricted: proc.isSystemRestricted,
                        cpuPercent: proc.cpuPercent,
                        memoryBytes: proc.memoryBytes,
                        diskReadBytesPerSec: proc.diskReadBytesPerSec,
                        diskWriteBytesPerSec: proc.diskWriteBytesPerSec,
                        threadCount: proc.threadCount,
                        handleCount: proc.handleCount,
                        isSelected: selectedPid == proc.pid,
                        isClickPinned: clickTarget == target,
                        pinAnchor: anchor,
                        totalSystemMemoryBytes: totalMemory
                    )))
                }
            }
            displayRows = rows

        case .flat:
            let filtered = onlyHighLoad
                ? baseProcesses.filter { isHighLoad($0, totalMemory: totalMemory) || isClickPinnedPid($0.pid, in: clickTarget) }
                : baseProcesses
            let sortedProcs = ProcessListOrdering.sortProcesses(filtered, by: sortCol, ascending: sortAscending)
            let stabilizedProcs = ProcessListStabilizer.stabilizeFlatProcesses(
                sortedProcs,
                clickPin: clickAnchor,
                hoverPin: hoverAnchor
            )
            freezeController.markHoverDisplaced(
                ProcessListStabilizer.isFlatHoverDisplaced(
                    sortedProcesses: sortedProcs,
                    stabilizedProcesses: stabilizedProcs,
                    hoverPin: hoverAnchor
                )
            )

            var rows: [ProcessDisplayRow] = []
            rows.reserveCapacity(stabilizedProcs.count)
            for (idx, proc) in stabilizedProcs.enumerated() {
                let target = ProcessRowPinTarget.flatProcess(pid: proc.pid)
                let anchor = ProcessRowPinAnchor(target: target, primaryIndex: idx)
                rows.append(.process(ProcessRowModel(
                    pid: proc.pid,
                    name: proc.name,
                    bundlePath: proc.bundlePath,
                    executablePath: proc.executablePath,
                    indent: 0,
                    isEfficiencyMode: proc.isEfficiencyMode,
                    isRosetta: proc.architecture == .rosetta,
                    isRestricted: proc.isSystemRestricted,
                    cpuPercent: proc.cpuPercent,
                    memoryBytes: proc.memoryBytes,
                    diskReadBytesPerSec: proc.diskReadBytesPerSec,
                    diskWriteBytesPerSec: proc.diskWriteBytesPerSec,
                    threadCount: proc.threadCount,
                    handleCount: proc.handleCount,
                    isSelected: selectedPid == proc.pid,
                    isClickPinned: clickTarget == target,
                    pinAnchor: anchor,
                    totalSystemMemoryBytes: totalMemory
                )))
            }
            displayRows = rows
        }
    }
}

// MARK: - Async Process Icon

private struct ProcessAsyncIconView: View {
    let monitor: SystemMonitor
    let bundlePath: String?
    let executablePath: String
    let size: CGFloat

    @State private var loadedKey: String = ""
    @State private var asyncImage: NSImage? = nil

    private var cacheKey: String {
        bundlePath ?? executablePath
    }

    var body: some View {
        let key = cacheKey
        let resolved = monitor.cachedIcon(for: bundlePath, executablePath: executablePath)
            ?? (loadedKey == key ? asyncImage : nil)
            ?? monitor.placeholderExecutableIcon

        Image(nsImage: resolved)
            .resizable()
            .frame(width: size, height: size)
            .task(id: key) {
                if monitor.cachedIcon(for: bundlePath, executablePath: executablePath) != nil {
                    asyncImage = nil
                    loadedKey = key
                    return
                }
                let expectedKey = key
                monitor.loadIconAsync(for: bundlePath, executablePath: executablePath) { img in
                    guard expectedKey == cacheKey else { return }
                    loadedKey = expectedKey
                    asyncImage = img
                }
            }
    }
}

// MARK: - Equatable Row Views (Local Hover State + Fixed Height)

private struct AppGroupDisplayRowView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    let model: AppGroupRowModel
    let onToggleExpand: (String) -> Void
    let onSelect: (Int32, ProcessRowPinAnchor) -> Void
    let onHoverChange: (Bool, ProcessRowPinAnchor) -> Void
    let onUnpin: () -> Void
    let onQuitGroup: (String) -> Void
    let onForceQuitGroup: (String) -> Void
    let onStopManagedServices: (String) -> Void
    let onTerminateSingle: (Int32, Bool) -> Void
    let onTerminateTree: (Int32, Bool) -> Void

    @State private var isHovered: Bool = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if model.isMulti {
                    Button {
                        onToggleExpand(model.groupKey)
                    } label: {
                        Image(systemName: model.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14)
                }

                ProcessAsyncIconView(
                    monitor: monitor,
                    bundlePath: model.bundlePath,
                    executablePath: model.executablePath,
                    size: 16
                )

                Text(model.appName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if model.isMulti {
                    Text("\(model.processCount)")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                if model.isRosetta {
                    Text("Rosetta")
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(TarsierPalette.warning)
                }

                if model.isClickPinned {
                    Button(action: onUnpin) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(TarsierPalette.cpu.opacity(0.85))
                            .padding(.horizontal, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("已固定当前位置，点击取消固定", "Position pinned — click to unpin"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            Text(verbatim: model.isMulti ? "—" : "\(model.primaryPid)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.pid, alignment: .trailing)

            HeatMetricCell(
                text: model.isRestricted ? "—" : String(format: "%.1f%%", model.totalCPU),
                ratio: model.isRestricted ? 0 : model.totalCPU / 100.0,
                tint: model.totalCPU > 50 ? TarsierPalette.disk : TarsierPalette.cpu,
                highlightText: !model.isRestricted && model.totalCPU > 20
            )
            .frame(width: ProcessTableCol.cpu)

            HeatMetricCell(
                text: model.isRestricted ? "—" : ByteFormat.memory(model.totalMemoryBytes),
                ratio: model.isRestricted ? 0 : Double(model.totalMemoryBytes) / max(1, Double(model.totalSystemMemoryBytes) * 0.25),
                tint: TarsierPalette.memory
            )
            .frame(width: ProcessTableCol.memory)

            Text(model.isRestricted ? "—" : ByteFormat.speedCompact(model.totalDiskReadBytesPerSec))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(!model.isRestricted && model.totalDiskReadBytesPerSec > 1024 ? .primary : .secondary)
                .frame(width: ProcessTableCol.diskRead, alignment: .trailing)

            Text(model.isRestricted ? "—" : ByteFormat.speedCompact(model.totalDiskWriteBytesPerSec))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(!model.isRestricted && model.totalDiskWriteBytesPerSec > 1024 ? .primary : .secondary)
                .frame(width: ProcessTableCol.diskWrite, alignment: .trailing)

            Text(model.isRestricted ? "—" : formatProcessCount(Int(model.totalThreads)))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.threads, alignment: .trailing)

            Text(model.isRestricted ? "—" : formatProcessCount(Int(model.totalHandles)))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.handles, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: ProcessTableCol.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    model.isSelected
                        ? TarsierPalette.cpu.opacity(colorScheme == .dark ? 0.22 : 0.12)
                        : (isHovered ? TarsierPalette.subtleSurface : Color.clear)
                )
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
            onHoverChange(hovering, model.pinAnchor)
        }
        .onTapGesture {
            onSelect(model.primaryPid, model.pinAnchor)
        }
        .contextMenu {
            if model.isMulti {
                Button {
                    onQuitGroup(model.groupKey)
                } label: {
                    Label(
                        L10n.t("优雅退出全部进程 (\(model.processCount))", "Quit All Processes (\(model.processCount))"),
                        systemImage: "power"
                    )
                }
                Button(role: .destructive) {
                    onForceQuitGroup(model.groupKey)
                } label: {
                    Label(
                        L10n.t("强制结束全部进程 (\(model.processCount))", "Force Quit All Processes (\(model.processCount))"),
                        systemImage: "xmark.octagon"
                    )
                }
                if model.managedServiceCount > 0 {
                    Divider()
                    Button(role: .destructive) {
                        onStopManagedServices(model.groupKey)
                    } label: {
                        Label(
                            L10n.t("停用守护服务 (\(model.managedServiceCount))", "Stop Managed Services (\(model.managedServiceCount))"),
                            systemImage: "shield.slash"
                        )
                    }
                }
            } else {
                processTerminationContextMenu(
                    pid: model.primaryPid,
                    onTerminateSingle: onTerminateSingle,
                    onTerminateTree: onTerminateTree
                )
            }
        }
    }
}

private struct ProcessItemDisplayRowView: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    let model: ProcessRowModel
    let onSelect: (Int32, ProcessRowPinAnchor) -> Void
    let onHoverChange: (Bool, ProcessRowPinAnchor) -> Void
    let onUnpin: () -> Void
    let onTerminateSingle: (Int32, Bool) -> Void
    let onTerminateTree: (Int32, Bool) -> Void

    @State private var isHovered: Bool = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model == rhs.model
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if model.indent > 0 {
                    Spacer().frame(width: model.indent)
                    Text("└")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                ProcessAsyncIconView(
                    monitor: monitor,
                    bundlePath: model.bundlePath,
                    executablePath: model.executablePath,
                    size: 15
                )
                Text(model.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if model.isEfficiencyMode {
                    Text(L10n.t("能效", "Efficiency"))
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(TarsierPalette.battery.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(TarsierPalette.battery)
                }
                if model.isRosetta {
                    Text("Rosetta")
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(TarsierPalette.warning)
                }
                if model.isClickPinned {
                    Button(action: onUnpin) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(TarsierPalette.cpu.opacity(0.85))
                            .padding(.horizontal, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("已固定当前位置，点击取消固定", "Position pinned — click to unpin"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            Text(verbatim: "\(model.pid)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.pid, alignment: .trailing)

            HeatMetricCell(
                text: model.isRestricted ? "—" : String(format: "%.1f%%", model.cpuPercent),
                ratio: model.isRestricted ? 0 : model.cpuPercent / 100.0,
                tint: model.cpuPercent > 50 ? TarsierPalette.disk : TarsierPalette.cpu,
                highlightText: !model.isRestricted && model.cpuPercent > 20
            )
            .frame(width: ProcessTableCol.cpu)

            HeatMetricCell(
                text: model.isRestricted ? "—" : ByteFormat.memory(model.memoryBytes),
                ratio: model.isRestricted ? 0 : Double(model.memoryBytes) / max(1, Double(model.totalSystemMemoryBytes) * 0.25),
                tint: TarsierPalette.memory
            )
            .frame(width: ProcessTableCol.memory)

            Text(model.isRestricted ? "—" : ByteFormat.speedCompact(model.diskReadBytesPerSec))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(!model.isRestricted && model.diskReadBytesPerSec > 1024 ? .primary : .secondary)
                .frame(width: ProcessTableCol.diskRead, alignment: .trailing)

            Text(model.isRestricted ? "—" : ByteFormat.speedCompact(model.diskWriteBytesPerSec))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(!model.isRestricted && model.diskWriteBytesPerSec > 1024 ? .primary : .secondary)
                .frame(width: ProcessTableCol.diskWrite, alignment: .trailing)

            Text(model.isRestricted ? "—" : formatProcessCount(Int(model.threadCount)))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.threads, alignment: .trailing)

            Text(model.isRestricted ? "—" : formatProcessCount(Int(model.handleCount)))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: ProcessTableCol.handles, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: ProcessTableCol.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    model.isSelected
                        ? TarsierPalette.cpu.opacity(colorScheme == .dark ? 0.22 : 0.12)
                        : (isHovered ? TarsierPalette.subtleSurface : Color.clear)
                )
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
            onHoverChange(hovering, model.pinAnchor)
        }
        .onTapGesture {
            onSelect(model.pid, model.pinAnchor)
        }
        .contextMenu {
            processTerminationContextMenu(
                pid: model.pid,
                onTerminateSingle: onTerminateSingle,
                onTerminateTree: onTerminateTree
            )
        }
    }
}

@MainActor
@ViewBuilder
private func processTerminationContextMenu(
    pid: Int32,
    onTerminateSingle: @escaping (Int32, Bool) -> Void,
    onTerminateTree: @escaping (Int32, Bool) -> Void
) -> some View {
    Button {
        onTerminateSingle(pid, false)
    } label: {
        Label(L10n.t("优雅退出 (SIGTERM)", "Quit (SIGTERM)"), systemImage: "power")
    }
    Button {
        onTerminateTree(pid, false)
    } label: {
        Label(L10n.t("退出进程树 (SIGTERM)", "Quit Process Tree (SIGTERM)"), systemImage: "arrow.branch")
    }
    Divider()
    Button(role: .destructive) {
        onTerminateSingle(pid, true)
    } label: {
        Label(L10n.t("强制结束 (SIGKILL)", "Force Quit (SIGKILL)"), systemImage: "xmark.octagon")
    }
    Button(role: .destructive) {
        onTerminateTree(pid, true)
    } label: {
        Label(L10n.t("强杀进程树 (SIGKILL)", "Force Kill Tree (SIGKILL)"), systemImage: "trash")
    }
}

// MARK: - Native NSScrollView Live-Scroll Observer (macOS 13+)

private struct ProcessScrollObserver: NSViewRepresentable {
    let onScrollStart: () -> Void
    let onScrollEnd: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScrollStart: onScrollStart, onScrollEnd: onScrollEnd)
    }

    func makeNSView(context: Context) -> ScrollObserverView {
        let view = ScrollObserverView()
        let coordinator = context.coordinator
        view.onAttach = { scrollView in
            coordinator.attach(to: scrollView)
        }
        DispatchQueue.main.async { [weak view] in
            coordinator.attach(to: view?.enclosingScrollView)
        }
        return view
    }

    func updateNSView(_ nsView: ScrollObserverView, context: Context) {
        context.coordinator.onScrollStart = onScrollStart
        context.coordinator.onScrollEnd = onScrollEnd
        context.coordinator.attach(to: nsView.enclosingScrollView)
    }

    static func dismantleNSView(_ nsView: ScrollObserverView, coordinator: Coordinator) {
        nsView.onAttach = nil
        coordinator.detach()
    }

    final class ScrollObserverView: NSView {
        var onAttach: ((NSScrollView?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(enclosingScrollView)
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if window != nil {
                onAttach?(enclosingScrollView)
            }
        }
    }

    final class Coordinator {
        var onScrollStart: () -> Void
        var onScrollEnd: () -> Void

        private weak var observedScrollView: NSScrollView?
        private var lastOriginY: CGFloat = 0
        private var tokens: [NSObjectProtocol] = []

        init(onScrollStart: @escaping () -> Void, onScrollEnd: @escaping () -> Void) {
            self.onScrollStart = onScrollStart
            self.onScrollEnd = onScrollEnd
        }

        deinit {
            detach()
        }

        func attach(to scrollView: NSScrollView?) {
            guard scrollView !== observedScrollView else { return }
            detach()
            guard let scrollView else { return }

            observedScrollView = scrollView
            let clipView = scrollView.contentView
            lastOriginY = clipView.bounds.origin.y
            clipView.postsBoundsChangedNotifications = true

            let nc = NotificationCenter.default
            tokens.append(nc.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.onScrollStart()
            })
            tokens.append(nc.addObserver(
                forName: NSScrollView.didLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.onScrollStart()
            })
            tokens.append(nc.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.onScrollEnd()
            })
            tokens.append(nc.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self, weak clipView] _ in
                guard let self, let clipView else { return }
                let newY = clipView.bounds.origin.y
                let delta = abs(newY - self.lastOriginY)
                self.lastOriginY = newY
                if NSApp.currentEvent?.type == .scrollWheel && delta > 1.0 {
                    self.onScrollStart()
                }
            })
        }

        func detach() {
            let nc = NotificationCenter.default
            for token in tokens {
                nc.removeObserver(token)
            }
            tokens.removeAll()
            observedScrollView = nil
        }
    }
}

// MARK: - Isolated Top 5 Hardware Monitoring Strip

private struct ProcessMetricsOverviewBar: View {
    @ObservedObject var monitor: SystemMonitor
    @State private var hoveredMetricTab: PerformanceSubTab? = nil

    var body: some View {
        HStack(spacing: 10) {
            overviewMetricCard(
                tab: .cpu,
                title: "CPU",
                icon: "cpu",
                accent: TarsierPalette.cpu,
                valueText: String(format: "%.1f%%", monitor.cpu.totalUsage),
                footerLeft: cpuFooterLeft,
                footerRight: monitor.cpu.temperatureC.map { String(format: "%.1f°C", $0) } ?? "--°C",
                footerRightColor: temperatureColor(monitor.cpu.temperatureC)
            ) {
                SmoothWaveChart(
                    primary: monitor.cpuHistory,
                    secondary: monitor.cpuSysHistory,
                    primaryColor: TarsierPalette.cpu,
                    secondaryColor: TarsierPalette.cpuSystem,
                    maxValue: 100
                )
            }

            overviewMetricCard(
                tab: .memory,
                title: L10n.t("内存", "Memory"),
                icon: "memorychip",
                accent: TarsierPalette.memory,
                valueText: String(format: "%.0f%%", monitor.memory.usedPercentage),
                footerLeft: "\(ByteFormat.memoryCompact(monitor.memory.usedBytes))/\(ByteFormat.memoryCompact(monitor.memory.totalBytes))",
                footerRight: L10n.t("压力\(monitor.memory.pressure.localizedTitle)", monitor.memory.pressure.localizedTitle),
                footerRightColor: memoryPressureColor
            ) {
                SmoothWaveChart(
                    primary: monitor.memHistory,
                    primaryColor: TarsierPalette.memory,
                    maxValue: 100
                )
            }

            overviewMetricCard(
                tab: .disk,
                title: L10n.t("磁盘", "Disk"),
                icon: "internaldrive",
                accent: TarsierPalette.disk,
                valueText: ByteFormat.speedCompact(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec),
                footerLeft: L10n.t(
                    "读 \(ByteFormat.speedCompact(monitor.disk.readBytesPerSec)) · 写 \(ByteFormat.speedCompact(monitor.disk.writeBytesPerSec))",
                    "R \(ByteFormat.speedCompact(monitor.disk.readBytesPerSec)) · W \(ByteFormat.speedCompact(monitor.disk.writeBytesPerSec))"
                ),
                footerRight: monitor.disk.smartTemperatureC.map { String(format: "%.0f°C", $0) }
                    ?? L10n.t("余\(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes))", "\(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes)) free"),
                footerRightColor: monitor.disk.smartTemperatureC != nil ? temperatureColor(monitor.disk.smartTemperatureC) : .secondary
            ) {
                SmoothWaveChart(
                    primary: monitor.diskReadHistory,
                    secondary: monitor.diskWriteHistory,
                    primaryColor: TarsierPalette.memory,
                    secondaryColor: TarsierPalette.disk,
                    maxValue: 0
                )
            }

            overviewMetricCard(
                tab: .network,
                title: L10n.t("网络", "Network"),
                icon: "wifi",
                accent: TarsierPalette.network,
                valueText: "↓\(ByteFormat.speedCompact(monitor.network.downBytesPerSec))",
                footerLeft: "↑ \(ByteFormat.speedCompact(monitor.network.upBytesPerSec))",
                footerRight: shortNetworkInterface,
                footerRightColor: .secondary
            ) {
                SmoothWaveChart(
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
                    primaryColor: TarsierPalette.network,
                    secondaryColor: TarsierPalette.cpu,
                    maxValue: 0
                )
            }

            overviewMetricCard(
                tab: .gpu,
                title: "GPU",
                icon: "display",
                accent: TarsierPalette.gpu,
                valueText: String(format: "%.0f%%", monitor.gpu.utilizationPercent),
                footerLeft: L10n.t("显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))", "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"),
                footerRight: monitor.gpu.temperatureC.map { String(format: "%.1f°C", $0) }
                    ?? L10n.format("渲染 %.0f%%", "Rend %.0f%%", monitor.gpu.rendererPercent),
                footerRightColor: monitor.gpu.temperatureC != nil ? temperatureColor(monitor.gpu.temperatureC) : .secondary
            ) {
                SmoothWaveChart(
                    primary: monitor.gpuHistory,
                    primaryColor: TarsierPalette.gpu,
                    maxValue: 100
                )
            }
        }
    }

    private func overviewMetricCard<ChartContent: View>(
        tab: PerformanceSubTab,
        title: String,
        icon: String,
        accent: Color,
        valueText: String,
        footerLeft: String,
        footerRight: String,
        footerRightColor: Color,
        @ViewBuilder chart: () -> ChartContent
    ) -> some View {
        let isHovered = hoveredMetricTab == tab
        return Button {
            monitor.activePerfTab = tab
            monitor.selectNav(.performance)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(accent.opacity(0.13))
                            .frame(width: 19, height: 19)
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(valueText)
                        .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                chart()
                    .frame(height: 36)

                HStack(spacing: 4) {
                    Text(footerLeft)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(footerRight)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(footerRightColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tarsierGlassCard(cornerRadius: 11, interactive: true)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isHovered ? accent.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredMetricTab = hovering ? tab : (hoveredMetricTab == tab ? nil : hoveredMetricTab)
        }
        .help(L10n.t("点击查看 \(title) 详细性能监控", "View detailed \(title) performance metrics"))
    }

    private var cpuFooterLeft: String {
        if let summary = monitor.cpu.compactClusterUsageSummary {
            return summary
        }
        return L10n.format("用户 %.0f%% · 内核 %.0f%%", "User %.0f%% · Sys %.0f%%", monitor.cpu.userUsage, monitor.cpu.systemUsage)
    }

    private var shortNetworkInterface: String {
        if let active = monitor.network.interfaces.first(where: { $0.name.hasPrefix("en") && $0.ipv4 != "--" }) {
            return active.name
        }
        return monitor.network.interfaces.first?.name ?? "en0"
    }

    private var memoryPressureColor: Color {
        switch monitor.memory.pressure {
        case .normal: return TarsierPalette.battery
        case .warning: return TarsierPalette.warning
        case .critical: return TarsierPalette.danger
        }
    }

    private func temperatureColor(_ tempC: Double?) -> Color {
        guard let tempC else { return .secondary }
        if tempC >= 82 { return TarsierPalette.danger }
        if tempC >= 68 { return TarsierPalette.warning }
        return .secondary
    }
}

// MARK: - Isolated Inspector Card

private struct ProcessInspectorPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var terminationState: SystemMonitor.TerminationState
    @ObservedObject var startupState: SystemMonitor.StartupState
    let freezeController: ProcessRowFreezeController
    @Binding var diagnosisTarget: ProcessItem?

    @State private var cachedCommandLine: String = ""

    private var selectedProcess: ProcessItem? {
        if let pid = monitor.selectedPid, let found = monitor.processes.first(where: { $0.pid == pid }) {
            return found
        }
        return monitor.processes.first
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if let proc = selectedProcess {
                VStack(alignment: .leading, spacing: 14) {
                    // 进程头信息
                    HStack(spacing: 10) {
                        ProcessAsyncIconView(
                            monitor: monitor,
                            bundlePath: proc.bundlePath,
                            executablePath: proc.executablePath,
                            size: 34
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(proc.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(2)
                            Text(verbatim: "PID \(proc.pid) · PPID \(proc.ppid) · \(proc.user)")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    inspectorActionButton(title: L10n.t("深度诊断", "Deep Diagnosis"), icon: "waveform.path.ecg", destructive: false) {
                        diagnosisTarget = proc
                    }
                    .help(L10n.t("在本机采样 5 秒，分析此进程及同一应用的资源占用",
                                 "Sample this process and compare app resource use locally for 5 seconds"))

                    VStack(spacing: 7) {
                        inspectorEfficiencyToggleRow(for: proc)

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
                            inspectorActionButton(title: L10n.t("Finder 定位", "In Finder"), icon: "folder", destructive: false) {
                                let target = proc.bundlePath ?? proc.executablePath
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: target)])
                            }
                            inspectorActionButton(title: L10n.t("复制路径", "Copy Path"), icon: "doc.on.doc", destructive: false) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(proc.executablePath, forType: .string)
                                monitor.showToast(L10n.t("已复制可执行文件路径", "Copied executable path"))
                            }

                            inspectorActionButton(title: L10n.t("优雅退出", "Quit"), icon: "power", destructive: false) {
                                monitor.terminateProcess(pid: proc.pid, name: proc.name, force: false)
                            }
                            .help(L10n.t(
                                "发送 SIGTERM 请求当前进程自行退出，保留未保存数据",
                                "Send SIGTERM to ask this process to quit gracefully"
                            ))

                            inspectorActionButton(title: L10n.t("退出进程树", "Quit Tree"), icon: "arrow.branch", destructive: false) {
                                monitor.terminateProcessTree(pid: proc.pid, name: proc.name, force: false)
                            }
                            .help(L10n.t(
                                "发送 SIGTERM 请求当前进程及全部子进程依次退出",
                                "Send SIGTERM to ask this process and all child processes to quit gracefully"
                            ))

                            inspectorActionButton(title: L10n.t("强制结束", "Force Quit"), icon: "xmark.octagon", destructive: true) {
                                monitor.terminateProcess(pid: proc.pid, name: proc.name, force: true)
                            }
                            .help(L10n.t(
                                "发送 SIGKILL 立即强制终止当前进程（适用于卡死或无响应进程）",
                                "Send SIGKILL to immediately terminate this process (for hung or deadlocked processes)"
                            ))

                            inspectorActionButton(title: L10n.t("强杀进程树", "Force Tree"), icon: "trash", destructive: true) {
                                monitor.terminateProcessTree(pid: proc.pid, name: proc.name, force: true)
                            }
                            .help(L10n.t(
                                "发送 SIGKILL 立即强制终止当前进程及全部子进程",
                                "Send SIGKILL to immediately terminate this process and all child processes"
                            ))
                        }

                        let procUnresponsive = terminationState.isUnresponsive(pid: proc.pid, startTimeKey: proc.startTimeKey)
                        let treeUnresponsive = !procUnresponsive
                            && !terminationState.unresponsivePids.isEmpty
                            && terminationState.hasAnyUnresponsive(
                                pids: ProcessCollector.collectProcessTreePids(rootPid: proc.pid, allProcesses: monitor.processes)
                            )
                        if procUnresponsive || treeUnresponsive {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TarsierPalette.danger)
                                Text(procUnresponsive
                                    ? L10n.t(
                                        "该进程未响应优雅退出（SIGTERM），建议改用「强制结束」或「强杀进程树」",
                                        "Not responding to graceful quit (SIGTERM). Use Force Quit or Force Tree."
                                    )
                                    : L10n.t(
                                        "该进程树下仍有子进程未响应优雅退出，建议改用「强杀进程树」",
                                        "Child processes in this tree didn't respond to quit. Use Force Tree."
                                    ))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(TarsierPalette.danger)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                            )
                        }

                        let respawnNotice = terminationState.respawnNotice(for: proc.executablePath)
                        let managedServices = monitor.matchingStartupServices(for: proc, includeSiblingBundleItems: true)
                        let hasManagedDaemon = managedServices.contains(where: { $0.keepAlive || $0.isRunning || $0.scope == .systemDaemon })
                        if respawnNotice != nil || hasManagedDaemon {
                            managedDaemonBanner(for: proc, respawnNotice: respawnNotice, services: managedServices)
                        }
                    }

                    Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)], spacing: 7) {
                        metricBox(title: "CPU", value: proc.isSystemRestricted ? "—" : String(format: "%.1f%%", proc.cpuPercent), tint: TarsierPalette.cpu)
                        metricBox(title: L10n.t("物理内存", "Memory"), value: proc.isSystemRestricted ? "—" : ByteFormat.memoryCompact(proc.memoryBytes), tint: TarsierPalette.memory)
                        metricBox(title: L10n.t("线程", "Threads"), value: proc.isSystemRestricted ? "—" : formatProcessCount(Int(proc.threadCount)), tint: .primary)
                        metricBox(title: L10n.t("句柄", "Handles"), value: proc.isSystemRestricted ? "—" : formatProcessCount(Int(proc.handleCount)), tint: .primary)
                    }

                    if proc.isSystemRestricted {
                        Text(L10n.t("受系统保护的进程，当前权限仅可查看基本信息", "System-protected process; only basic info is accessible with current privileges"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        inspectorChip(L10n.t("架构 \(proc.architecture.localizedTitle)", "Arch \(proc.architecture.localizedTitle)"), accent: proc.architecture == .rosetta ? TarsierPalette.warning : .secondary)
                        inspectorChip("Nice \(proc.niceValue)", accent: .secondary)
                        if proc.isEfficiencyMode {
                            inspectorChip(L10n.t("后台能效", "Efficiency"), accent: TarsierPalette.battery)
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("可执行文件路径", "Executable Path"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(proc.executablePath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.88))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    if !cachedCommandLine.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L10n.t("启动命令行", "Command Line"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(cachedCommandLine)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.88))
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }

                    let scan = monitor.selectedProcessPorts
                    let procPorts = scan.connections
                    LazyVStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("关联端口与连接 (\(procPorts.count))", "Ports & Connections (\(procPorts.count))"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let warning = scan.warning {
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        if procPorts.isEmpty && scan.warning == nil {
                            Text(L10n.t("暂无网络连接", "No active network connections"))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        } else {
                            ForEach(procPorts) { c in
                                HStack {
                                    Text(verbatim: "\(c.proto) :\(c.localPort)")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(TarsierPalette.cpu)
                                    Spacer()
                                    if c.isSystemReported {
                                        Image(systemName: "lock")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .help(L10n.t("由 macOS nettop 报告", "Reported by macOS nettop"))
                                    }
                                    Text(c.state)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(c.state == "LISTEN" ? TarsierPalette.battery : .secondary)
                                }
                                .help(c.remotePort == 0 ? c.localEndpoint : "\(c.localEndpoint) → \(c.remoteEndpoint)")
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                        }
                    }
                }
                .padding(14)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("选择一个进程查看详情", "Select a process to view details"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .tarsierGlassCard(cornerRadius: 12)
        .onHover { hovering in
            freezeController.setInspectorHovering(hovering)
        }
        .onChangeCompat(of: monitor.selectedPid) { newPid in
            updateCommandLine(for: newPid)
            monitor.refreshSelectedProcessConnections()
            if let proc = selectedProcess, proc.ppid == 1 || proc.isSystemRestricted {
                monitor.ensureStartupItemsLoaded()
            }
        }
        .onAppear {
            updateCommandLine(for: monitor.selectedPid)
            monitor.refreshSelectedProcessConnections()
            if let proc = selectedProcess, proc.ppid == 1 || proc.isSystemRestricted {
                monitor.ensureStartupItemsLoaded()
            }
        }
    }

    private func inspectorEfficiencyToggleRow(for proc: ProcessItem) -> some View {
        let isOn = proc.isEfficiencyMode
        return HStack(spacing: 6) {
            Image(systemName: isOn ? "leaf.fill" : "leaf")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? TarsierPalette.battery : Color.primary.opacity(0.72))

            Text(L10n.t("后台能效模式", "Efficiency Mode"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 6)

            Toggle(
                "",
                isOn: Binding(
                    get: { proc.isEfficiencyMode },
                    set: { newValue in
                        guard newValue != proc.isEfficiencyMode else { return }
                        monitor.toggleEfficiencyMode(for: proc)
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(TarsierPalette.battery)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity)
        .background(
            isOn
                ? TarsierPalette.battery.opacity(colorScheme == .dark ? 0.14 : 0.08)
                : TarsierPalette.subtleSurface,
            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(
                    isOn ? TarsierPalette.battery.opacity(0.32) : TarsierPalette.hairline,
                    lineWidth: 0.75
                )
        )
        .help(L10n.t(
            "开启后将进程限制到能效核（E-Core）并降低后台优先级，关闭则恢复默认调度",
            "Constrain this process to E-Cores with lower background priority; turn off to restore default scheduling"
        ))
    }

    @ViewBuilder
    private func managedDaemonBanner(
        for proc: ProcessItem,
        respawnNotice: SystemMonitor.TerminationState.RespawnNotice?,
        services: [StartupItem]
    ) -> some View {
        let searchQuery = proc.appName.isEmpty ? proc.name : proc.appName
        let isRespawned = respawnNotice != nil
        let accent = isRespawned ? TarsierPalette.danger : TarsierPalette.warning
        let fill = isRespawned ? TarsierPalette.dangerPillFill : TarsierPalette.warningPillFill
        let border = isRespawned ? TarsierPalette.dangerPillBorder : TarsierPalette.warningPillBorder

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isRespawned ? "arrow.triangle.2.circlepath.circle.fill" : "shield.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(accent)
                    .padding(.top, 1)
                Text(isRespawned
                    ? L10n.t(
                        "该进程终止后已被系统守护服务自动重启（新 PID \(respawnNotice?.newPid ?? proc.pid)），仅结束进程无法彻底关闭。",
                        "Auto-restarted by a system daemon (new PID \(respawnNotice?.newPid ?? proc.pid)). Killing the process alone won't stop it."
                    )
                    : (services.count > 1
                        ? L10n.t(
                            "该应用由 \(services.count) 个系统守护服务托管，直接结束进程后可能会自动重启。",
                            "Managed by \(services.count) system services; killing this process may trigger an automatic restart."
                        )
                        : L10n.t(
                            "该进程由系统守护服务（KeepAlive）托管，直接结束进程后可能会自动重启。",
                            "Managed by a KeepAlive service; killing this process may trigger an automatic restart."
                        )))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                if !services.isEmpty {
                    Button {
                        monitor.stopManagedServices(for: proc)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.circle.fill")
                                .font(.system(size: 10))
                            Text(services.count > 1
                                ? L10n.t("停用全部服务 (\(services.count))", "Stop Services (\(services.count))")
                                : L10n.t("停用守护服务", "Stop Service"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(TarsierPalette.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .frame(maxWidth: .infinity)
                        .background(TarsierPalette.cardBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(startupState.isPerformingAction)
                    .help(L10n.t(
                        "通过 launchctl 停用并禁止自动重启相关守护服务（系统级服务需管理员授权）",
                        "Unload and disable related LaunchDaemons/Agents via launchctl (admin approval required for system daemons)"
                    ))
                }

                Button {
                    monitor.openStartupServices(searchQuery: searchQuery)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10))
                        Text(L10n.t("查看服务", "View Services"))
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .frame(maxWidth: services.isEmpty ? .infinity : nil)
                    .background(TarsierPalette.cardBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(border, lineWidth: 0.75)
        )
    }

    private func inspectorActionButton(title: String, icon: String, destructive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(destructive ? TarsierPalette.danger : Color.primary.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity)
            .background(
                destructive ? TarsierPalette.dangerPillFill : TarsierPalette.subtleSurface,
                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(destructive ? TarsierPalette.dangerPillBorder : TarsierPalette.hairline, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func inspectorChip(_ text: String, accent: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(accent.opacity(0.10), in: Capsule())
    }

    private func metricBox(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func updateCommandLine(for pid: Int32?) {
        guard let pid else { cachedCommandLine = ""; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let cmd = ProcessCollector.commandLine(for: pid)
            Task { @MainActor in
                if monitor.selectedPid == pid {
                    cachedCommandLine = cmd
                }
            }
        }
    }
}
