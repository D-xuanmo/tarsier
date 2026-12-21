import Foundation

// MARK: - Deterministic Ordering

enum ProcessListOrdering {
    static func sortAppGroups(
        _ groups: [AppProcessGroup],
        by sortCol: ProcessSortColumn,
        ascending: Bool
    ) -> [AppProcessGroup] {
        groups.sorted { a, b in
            switch sortCol {
            case .name:
                let cmp = a.appName.localizedCaseInsensitiveCompare(b.appName)
                if cmp != .orderedSame {
                    return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
                }
            case .pid:
                if a.primaryPid != b.primaryPid {
                    return ascending ? a.primaryPid < b.primaryPid : a.primaryPid > b.primaryPid
                }
            case .cpu:
                if a.totalCPU != b.totalCPU {
                    return ascending ? a.totalCPU < b.totalCPU : a.totalCPU > b.totalCPU
                }
            case .memory:
                if a.totalMemoryBytes != b.totalMemoryBytes {
                    return ascending ? a.totalMemoryBytes < b.totalMemoryBytes : a.totalMemoryBytes > b.totalMemoryBytes
                }
            case .diskRead:
                if a.totalDiskReadBytesPerSec != b.totalDiskReadBytesPerSec {
                    return ascending ? a.totalDiskReadBytesPerSec < b.totalDiskReadBytesPerSec : a.totalDiskReadBytesPerSec > b.totalDiskReadBytesPerSec
                }
            case .diskWrite:
                if a.totalDiskWriteBytesPerSec != b.totalDiskWriteBytesPerSec {
                    return ascending ? a.totalDiskWriteBytesPerSec < b.totalDiskWriteBytesPerSec : a.totalDiskWriteBytesPerSec > b.totalDiskWriteBytesPerSec
                }
            case .threads:
                if a.totalThreads != b.totalThreads {
                    return ascending ? a.totalThreads < b.totalThreads : a.totalThreads > b.totalThreads
                }
            case .handles:
                if a.totalHandles != b.totalHandles {
                    return ascending ? a.totalHandles < b.totalHandles : a.totalHandles > b.totalHandles
                }
            }

            if sortCol != .memory && a.totalMemoryBytes != b.totalMemoryBytes {
                return a.totalMemoryBytes > b.totalMemoryBytes
            }
            let nameCmp = a.appName.localizedCaseInsensitiveCompare(b.appName)
            if nameCmp != .orderedSame {
                return nameCmp == .orderedAscending
            }
            if a.primaryPid != b.primaryPid {
                return a.primaryPid < b.primaryPid
            }
            return a.groupKey < b.groupKey
        }
    }

    static func sortProcesses(
        _ processes: [ProcessItem],
        by sortCol: ProcessSortColumn,
        ascending: Bool
    ) -> [ProcessItem] {
        processes.sorted { a, b in
            switch sortCol {
            case .name:
                let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
                if cmp != .orderedSame {
                    return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
                }
            case .pid:
                if a.pid != b.pid {
                    return ascending ? a.pid < b.pid : a.pid > b.pid
                }
            case .cpu:
                if a.cpuPercent != b.cpuPercent {
                    return ascending ? a.cpuPercent < b.cpuPercent : a.cpuPercent > b.cpuPercent
                }
            case .memory:
                if a.memoryBytes != b.memoryBytes {
                    return ascending ? a.memoryBytes < b.memoryBytes : a.memoryBytes > b.memoryBytes
                }
            case .diskRead:
                if a.diskReadBytesPerSec != b.diskReadBytesPerSec {
                    return ascending ? a.diskReadBytesPerSec < b.diskReadBytesPerSec : a.diskReadBytesPerSec > b.diskReadBytesPerSec
                }
            case .diskWrite:
                if a.diskWriteBytesPerSec != b.diskWriteBytesPerSec {
                    return ascending ? a.diskWriteBytesPerSec < b.diskWriteBytesPerSec : a.diskWriteBytesPerSec > b.diskWriteBytesPerSec
                }
            case .threads:
                if a.threadCount != b.threadCount {
                    return ascending ? a.threadCount < b.threadCount : a.threadCount > b.threadCount
                }
            case .handles:
                if a.handleCount != b.handleCount {
                    return ascending ? a.handleCount < b.handleCount : a.handleCount > b.handleCount
                }
            }

            if sortCol != .memory && a.memoryBytes != b.memoryBytes {
                return a.memoryBytes > b.memoryBytes
            }
            let nameCmp = a.name.localizedCaseInsensitiveCompare(b.name)
            if nameCmp != .orderedSame {
                return nameCmp == .orderedAscending
            }
            return a.pid < b.pid
        }
    }
}

// MARK: - Pin Target & Anchor

enum ProcessRowPinTarget: Hashable, Sendable {
    case appGroup(groupKey: String, childPid: Int32?)
    case flatProcess(pid: Int32)
    case treeProcess(rootPid: Int32, pid: Int32)
}

struct ProcessRowPinAnchor: Equatable, Sendable {
    let target: ProcessRowPinTarget
    let primaryIndex: Int
    let childIndex: Int?
    let branchOrder: [Int32]?

    init(
        target: ProcessRowPinTarget,
        primaryIndex: Int,
        childIndex: Int? = nil,
        branchOrder: [Int32]? = nil
    ) {
        self.target = target
        self.primaryIndex = primaryIndex
        self.childIndex = childIndex
        self.branchOrder = branchOrder
    }
}

// MARK: - Pure Row-Order Stabilizer

enum ProcessListStabilizer {
    static func applyPinnedOrder<T, ID: Hashable>(
        sorted: [T],
        id: (T) -> ID,
        pins: [(id: ID, index: Int)]
    ) -> [T] {
        guard !sorted.isEmpty, !pins.isEmpty else { return sorted }

        var itemById: [ID: T] = [:]
        itemById.reserveCapacity(sorted.count)
        for item in sorted {
            itemById[id(item)] = item
        }

        let maxIndex = sorted.count - 1
        var seen: Set<ID> = []
        var validPins: [(id: ID, index: Int, item: T)] = []
        for pin in pins {
            guard let item = itemById[pin.id], seen.insert(pin.id).inserted else { continue }
            let clamped = min(maxIndex, max(0, pin.index))
            validPins.append((id: pin.id, index: clamped, item: item))
        }
        guard !validPins.isEmpty else { return sorted }

        // 按目标槽位升序排列；相同槽位保持传入顺序（click 优先于 hover）。
        let orderedPins = validPins.enumerated().sorted { lhs, rhs in
            if lhs.element.index != rhs.element.index {
                return lhs.element.index < rhs.element.index
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        let unpinned = sorted.filter { !seen.contains(id($0)) }
        var result: [T] = []
        result.reserveCapacity(sorted.count)

        var unpinnedCursor = 0
        var pinCursor = 0

        for slot in 0..<sorted.count {
            if pinCursor < orderedPins.count && orderedPins[pinCursor].index <= slot {
                result.append(orderedPins[pinCursor].item)
                pinCursor += 1
            } else if unpinnedCursor < unpinned.count {
                result.append(unpinned[unpinnedCursor])
                unpinnedCursor += 1
            } else if pinCursor < orderedPins.count {
                result.append(orderedPins[pinCursor].item)
                pinCursor += 1
            }
        }

        return result
    }

    static func stabilizeAppGroups(
        _ sortedGroups: [AppProcessGroup],
        clickPin: ProcessRowPinAnchor?,
        hoverPin: ProcessRowPinAnchor?
    ) -> [AppProcessGroup] {
        var groupPins: [(id: String, index: Int)] = []
        var childPinsByGroup: [String: [(id: Int32, index: Int)]] = [:]

        for anchor in [clickPin, hoverPin].compactMap({ $0 }) {
            guard case let .appGroup(groupKey, childPid) = anchor.target else { continue }
            groupPins.append((id: groupKey, index: anchor.primaryIndex))
            if let childPid, let childIndex = anchor.childIndex {
                childPinsByGroup[groupKey, default: []].append((id: childPid, index: childIndex))
            }
        }

        guard !groupPins.isEmpty else { return sortedGroups }

        var stabilized = applyPinnedOrder(
            sorted: sortedGroups,
            id: \.groupKey,
            pins: groupPins
        )

        if !childPinsByGroup.isEmpty {
            for idx in stabilized.indices {
                let key = stabilized[idx].groupKey
                guard let childPins = childPinsByGroup[key] else { continue }
                stabilized[idx].processes = applyPinnedOrder(
                    sorted: stabilized[idx].processes,
                    id: \.pid,
                    pins: childPins
                )
            }
        }

        return stabilized
    }

    static func stabilizeFlatProcesses(
        _ sortedProcesses: [ProcessItem],
        clickPin: ProcessRowPinAnchor?,
        hoverPin: ProcessRowPinAnchor?
    ) -> [ProcessItem] {
        var pins: [(id: Int32, index: Int)] = []
        for anchor in [clickPin, hoverPin].compactMap({ $0 }) {
            guard case let .flatProcess(pid) = anchor.target else { continue }
            pins.append((id: pid, index: anchor.primaryIndex))
        }
        guard !pins.isEmpty else { return sortedProcesses }
        return applyPinnedOrder(sorted: sortedProcesses, id: \.pid, pins: pins)
    }

    static func splitTreeBranches(_ nodes: [ProcessTreeNode]) -> [[ProcessTreeNode]] {
        var branches: [[ProcessTreeNode]] = []
        for node in nodes {
            if node.depth == 0 || branches.isEmpty {
                branches.append([node])
            } else {
                branches[branches.count - 1].append(node)
            }
        }
        return branches
    }

    static func stabilizeTreeNodes(
        _ nodes: [ProcessTreeNode],
        clickPin: ProcessRowPinAnchor?,
        hoverPin: ProcessRowPinAnchor?
    ) -> [ProcessTreeNode] {
        var branchPins: [(id: Int32, index: Int)] = []
        var branchOrderByRoot: [Int32: [Int32]] = [:]

        for anchor in [clickPin, hoverPin].compactMap({ $0 }) {
            guard case let .treeProcess(rootPid, _) = anchor.target else { continue }
            branchPins.append((id: rootPid, index: anchor.primaryIndex))
            if let order = anchor.branchOrder, branchOrderByRoot[rootPid] == nil {
                branchOrderByRoot[rootPid] = order
            }
        }

        guard !branchPins.isEmpty else { return nodes }

        let branches = splitTreeBranches(nodes)
        var stabilizedBranches = applyPinnedOrder(
            sorted: branches,
            id: { $0[0].process.pid },
            pins: branchPins
        )

        if !branchOrderByRoot.isEmpty {
            for idx in stabilizedBranches.indices {
                let rootPid = stabilizedBranches[idx][0].process.pid
                guard let order = branchOrderByRoot[rootPid] else { continue }
                var liveByPid: [Int32: ProcessTreeNode] = [:]
                liveByPid.reserveCapacity(stabilizedBranches[idx].count)
                for node in stabilizedBranches[idx] {
                    liveByPid[node.process.pid] = node
                }

                var reordered: [ProcessTreeNode] = []
                reordered.reserveCapacity(stabilizedBranches[idx].count)
                var placed: Set<Int32> = []
                for pid in order {
                    if let node = liveByPid[pid], placed.insert(pid).inserted {
                        reordered.append(node)
                    }
                }
                for node in stabilizedBranches[idx] where !placed.contains(node.process.pid) {
                    reordered.append(node)
                }
                stabilizedBranches[idx] = reordered
            }
        }

        return stabilizedBranches.flatMap { $0 }
    }

    static func isAppGroupHoverDisplaced(
        sortedGroups: [AppProcessGroup],
        stabilizedGroups: [AppProcessGroup],
        hoverPin: ProcessRowPinAnchor?
    ) -> Bool {
        guard let hoverPin, case let .appGroup(groupKey, childPid) = hoverPin.target else {
            return false
        }
        let sortedGroupIdx = sortedGroups.firstIndex(where: { $0.groupKey == groupKey })
        let stabilizedGroupIdx = stabilizedGroups.firstIndex(where: { $0.groupKey == groupKey })
        if sortedGroupIdx != stabilizedGroupIdx {
            return true
        }
        if let childPid,
           let sIdx = sortedGroupIdx,
           let stIdx = stabilizedGroupIdx {
            let sortedChildIdx = sortedGroups[sIdx].processes.firstIndex(where: { $0.pid == childPid })
            let stabilizedChildIdx = stabilizedGroups[stIdx].processes.firstIndex(where: { $0.pid == childPid })
            if sortedChildIdx != stabilizedChildIdx {
                return true
            }
        }
        return false
    }

    static func isFlatHoverDisplaced(
        sortedProcesses: [ProcessItem],
        stabilizedProcesses: [ProcessItem],
        hoverPin: ProcessRowPinAnchor?
    ) -> Bool {
        guard let hoverPin, case let .flatProcess(pid) = hoverPin.target else {
            return false
        }
        return sortedProcesses.firstIndex(where: { $0.pid == pid })
            != stabilizedProcesses.firstIndex(where: { $0.pid == pid })
    }

    static func isTreeHoverDisplaced(
        sortedNodes: [ProcessTreeNode],
        stabilizedNodes: [ProcessTreeNode],
        hoverPin: ProcessRowPinAnchor?
    ) -> Bool {
        guard let hoverPin, case let .treeProcess(_, pid) = hoverPin.target else {
            return false
        }
        return sortedNodes.firstIndex(where: { $0.process.pid == pid })
            != stabilizedNodes.firstIndex(where: { $0.process.pid == pid })
    }
}

// MARK: - Smart Freeze Lifecycle Controller

@MainActor
final class ProcessRowFreezeController: ObservableObject {
    @Published private(set) var clickPinnedTarget: ProcessRowPinTarget? = nil
    @Published private(set) var pinRevision: UInt64 = 0

    let hoverGraceDuration: TimeInterval
    let clickIdleDuration: TimeInterval
    let scrollSettleDuration: TimeInterval

    private(set) var clickAnchor: ProcessRowPinAnchor? = nil
    private(set) var hoverAnchor: ProcessRowPinAnchor? = nil
    private(set) var isHoveringInspector: Bool = false
    private(set) var isUserScrolling: Bool = false
    private(set) var hasDeferredUpdateDuringScroll: Bool = false
    private var hoverWasDisplaced: Bool = false

    private var hoverGraceWorkItem: DispatchWorkItem? = nil
    private var clickIdleWorkItem: DispatchWorkItem? = nil
    private var scrollSettleWorkItem: DispatchWorkItem? = nil

    init(
        hoverGraceDuration: TimeInterval = 0.5,
        clickIdleDuration: TimeInterval = 10.0,
        scrollSettleDuration: TimeInterval = 0.16
    ) {
        self.hoverGraceDuration = hoverGraceDuration
        self.clickIdleDuration = clickIdleDuration
        self.scrollSettleDuration = scrollSettleDuration
    }

    // MARK: - Hover Freeze (non-publishing: zero root rebuild during mouse sweep)

    func hoverEntered(anchor: ProcessRowPinAnchor) {
        hoverGraceWorkItem?.cancel()
        hoverGraceWorkItem = nil
        hoverAnchor = anchor
        hoverWasDisplaced = false

        if anchor.target == clickAnchor?.target {
            cancelClickIdleTimer()
        }
    }

    func hoverExited(target: ProcessRowPinTarget) {
        guard hoverAnchor?.target == target else { return }
        scheduleHoverGraceRelease(for: target)
    }

    private func scheduleHoverGraceRelease(for target: ProcessRowPinTarget) {
        hoverGraceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverGraceWorkItem = nil
            guard self.hoverAnchor?.target == target else { return }

            // 右键菜单打开期间 SwiftUI 会触发 onHover(false)；延后释放直到菜单关闭。
            if RunLoop.current.currentMode == .eventTracking {
                self.scheduleHoverGraceRelease(for: target)
                return
            }

            self.hoverAnchor = nil
            if self.clickAnchor != nil && !self.isHoveringInspector {
                self.scheduleClickIdleTimer()
            }
            if self.hoverWasDisplaced {
                self.hoverWasDisplaced = false
                self.pinRevision &+= 1
            }
        }
        hoverGraceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + hoverGraceDuration, execute: item)
    }

    // MARK: - Click Freeze (smart idle + inspector pause + scroll release)

    func clickRow(anchor: ProcessRowPinAnchor) {
        clickAnchor = anchor
        if clickPinnedTarget != anchor.target {
            clickPinnedTarget = anchor.target
        }
        pinRevision &+= 1

        if hoverAnchor?.target == anchor.target || isHoveringInspector {
            cancelClickIdleTimer()
        } else {
            scheduleClickIdleTimer()
        }
    }

    func unpinClicked() {
        cancelClickIdleTimer()
        let hadPin = (clickAnchor != nil || clickPinnedTarget != nil)
        clickAnchor = nil
        if clickPinnedTarget != nil {
            clickPinnedTarget = nil
        }
        if hadPin {
            pinRevision &+= 1
        }
    }

    func setInspectorHovering(_ hovering: Bool) {
        guard isHoveringInspector != hovering else { return }
        isHoveringInspector = hovering
        if hovering {
            cancelClickIdleTimer()
        } else if let clickAnchor, hoverAnchor?.target != clickAnchor.target {
            scheduleClickIdleTimer()
        }
    }

    private func scheduleClickIdleTimer() {
        clickIdleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.clickIdleWorkItem = nil
            guard let clickAnchor = self.clickAnchor else { return }
            if self.isHoveringInspector || self.hoverAnchor?.target == clickAnchor.target {
                return
            }
            self.clickAnchor = nil
            self.clickPinnedTarget = nil
            self.pinRevision &+= 1
        }
        clickIdleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + clickIdleDuration, execute: item)
    }

    private func cancelClickIdleTimer() {
        clickIdleWorkItem?.cancel()
        clickIdleWorkItem = nil
    }

    // MARK: - Sort / Filter / Scroll Lifecycle

    func invalidateForSortOrFilterChange() {
        hoverGraceWorkItem?.cancel()
        hoverGraceWorkItem = nil
        cancelClickIdleTimer()

        let hadAnyPin = (clickAnchor != nil || clickPinnedTarget != nil || hoverAnchor != nil)
        clickAnchor = nil
        if clickPinnedTarget != nil {
            clickPinnedTarget = nil
        }
        hoverAnchor = nil
        hoverWasDisplaced = false

        if hadAnyPin {
            pinRevision &+= 1
        }
    }

    func userDidStartScrolling(onSettled: @escaping () -> Void) {
        isUserScrolling = true
        if clickAnchor != nil || clickPinnedTarget != nil {
            cancelClickIdleTimer()
            clickAnchor = nil
            clickPinnedTarget = nil
            pinRevision &+= 1
        }
        scheduleScrollSettle(onSettled: onSettled)
    }

    func userDidEndLiveScrolling(onSettled: @escaping () -> Void) {
        scheduleScrollSettle(onSettled: onSettled)
    }

    private func scheduleScrollSettle(onSettled: @escaping () -> Void) {
        scrollSettleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollSettleWorkItem = nil
            self.isUserScrolling = false
            if self.hasDeferredUpdateDuringScroll {
                self.hasDeferredUpdateDuringScroll = false
                onSettled()
            }
        }
        scrollSettleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + scrollSettleDuration, execute: item)
    }

    func markDeferredUpdateDuringScroll() {
        hasDeferredUpdateDuringScroll = true
    }

    func markHoverDisplaced(_ displaced: Bool) {
        hoverWasDisplaced = displaced
    }

    func pruneMissingPins(appGroupKeys: Set<String>, pids: Set<Int32>) {
        if let clickAnchor, !Self.anchorExists(clickAnchor, appGroupKeys: appGroupKeys, pids: pids) {
            cancelClickIdleTimer()
            self.clickAnchor = nil
            if clickPinnedTarget != nil {
                clickPinnedTarget = nil
            }
        }
        if let hoverAnchor, !Self.anchorExists(hoverAnchor, appGroupKeys: appGroupKeys, pids: pids) {
            hoverGraceWorkItem?.cancel()
            hoverGraceWorkItem = nil
            self.hoverAnchor = nil
            hoverWasDisplaced = false
        }
    }

    private static func anchorExists(
        _ anchor: ProcessRowPinAnchor,
        appGroupKeys: Set<String>,
        pids: Set<Int32>
    ) -> Bool {
        switch anchor.target {
        case let .appGroup(groupKey, childPid):
            guard appGroupKeys.contains(groupKey) else { return false }
            if let childPid {
                return pids.contains(childPid)
            }
            return true
        case let .flatProcess(pid):
            return pids.contains(pid)
        case let .treeProcess(_, pid):
            return pids.contains(pid)
        }
    }

    func resetAll() {
        hoverGraceWorkItem?.cancel()
        hoverGraceWorkItem = nil
        cancelClickIdleTimer()
        scrollSettleWorkItem?.cancel()
        scrollSettleWorkItem = nil

        clickAnchor = nil
        clickPinnedTarget = nil
        hoverAnchor = nil
        isHoveringInspector = false
        isUserScrolling = false
        hasDeferredUpdateDuringScroll = false
        hoverWasDisplaced = false
    }
}
