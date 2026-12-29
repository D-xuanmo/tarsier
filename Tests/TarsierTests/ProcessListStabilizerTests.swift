import Combine
import Foundation
import Testing
@testable import Tarsier

struct ProcessListStabilizerTests {
    // MARK: - Helpers

    private func makeProcess(
        pid: Int32,
        ppid: Int32 = 1,
        name: String,
        appName: String? = nil,
        cpu: Double = 0.0,
        memory: UInt64 = 100
    ) -> ProcessItem {
        ProcessItem(
            pid: pid,
            ppid: ppid,
            uid: 501,
            user: "tester",
            name: name,
            appName: appName ?? name,
            bundlePath: "/Applications/\(appName ?? name).app",
            executablePath: "/Applications/\(appName ?? name).app/Contents/MacOS/\(name)",
            cpuPercent: cpu,
            memoryBytes: memory,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            architecture: .apple,
            isEfficiencyMode: false,
            niceValue: 0,
            threadCount: 4,
            handleCount: 20
        )
    }

    private func makeGroup(
        key: String,
        name: String,
        primaryPid: Int32,
        cpu: Double = 0.0,
        memory: UInt64 = 100,
        processes: [ProcessItem] = []
    ) -> AppProcessGroup {
        AppProcessGroup(
            groupKey: key,
            appName: name,
            bundlePath: "/Applications/\(name).app",
            primaryPid: primaryPid,
            totalCPU: cpu,
            totalMemoryBytes: memory,
            totalDiskReadBytesPerSec: 0,
            totalDiskWriteBytesPerSec: 0,
            totalDiskBytesPerSec: 0,
            totalThreads: 4,
            totalHandles: 20,
            processes: processes
        )
    }

    // MARK: - 1. Deterministic Tie-Breaking

    @Test func appGroupSortIsDeterministicOnEqualCPU() {
        let g1 = makeGroup(key: "a", name: "Beta", primaryPid: 20, cpu: 0.0, memory: 200)
        let g2 = makeGroup(key: "b", name: "Alpha", primaryPid: 30, cpu: 0.0, memory: 500)
        let g3 = makeGroup(key: "c", name: "Alpha", primaryPid: 10, cpu: 0.0, memory: 200)
        let g4 = makeGroup(key: "d", name: "alpha", primaryPid: 10, cpu: 0.0, memory: 200)

        let forward = ProcessListOrdering.sortAppGroups([g1, g2, g3, g4], by: .cpu, ascending: false).map(\.groupKey)
        let reversed = ProcessListOrdering.sortAppGroups([g4, g3, g2, g1], by: .cpu, ascending: false).map(\.groupKey)
        let shuffled = ProcessListOrdering.sortAppGroups([g3, g1, g4, g2], by: .cpu, ascending: false).map(\.groupKey)

        // Memory desc (500 -> b), then name asc (alpha/Alpha before Beta), then pid asc, then groupKey asc
        #expect(forward == ["b", "c", "d", "a"])
        #expect(reversed == forward)
        #expect(shuffled == forward)
    }

    @Test func flatProcessSortIsDeterministicOnEqualCPU() {
        let p1 = makeProcess(pid: 50, name: "Worker", cpu: 0.0, memory: 120)
        let p2 = makeProcess(pid: 12, name: "Helper", cpu: 0.0, memory: 500)
        let p3 = makeProcess(pid: 40, name: "Alpha", cpu: 0.0, memory: 120)
        let p4 = makeProcess(pid: 10, name: "Alpha", cpu: 0.0, memory: 120)

        let forward = ProcessListOrdering.sortProcesses([p1, p2, p3, p4], by: .cpu, ascending: false).map(\.pid)
        let reversed = ProcessListOrdering.sortProcesses([p4, p3, p2, p1], by: .cpu, ascending: false).map(\.pid)
        let shuffled = ProcessListOrdering.sortProcesses([p3, p1, p4, p2], by: .cpu, ascending: false).map(\.pid)

        #expect(forward == [12, 10, 40, 50])
        #expect(reversed == forward)
        #expect(shuffled == forward)
    }

    @MainActor
    @Test func buildProcessTreeIsDeterministicOnEqualCPU() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = SystemMonitor(historyStore: HistoryStore(dbURL: tempDir.appendingPathComponent("history.sqlite")))
        let rootA = makeProcess(pid: 100, ppid: 1, name: "RootA", cpu: 0.0, memory: 200)
        let rootB = makeProcess(pid: 200, ppid: 1, name: "RootB", cpu: 0.0, memory: 500)
        let childA1 = makeProcess(pid: 101, ppid: 100, name: "Child1", cpu: 0.0, memory: 100)
        let childA2 = makeProcess(pid: 102, ppid: 100, name: "Child2", cpu: 0.0, memory: 300)
        let childA3 = makeProcess(pid: 103, ppid: 100, name: "Child1", cpu: 0.0, memory: 100)

        let forward = monitor.buildProcessTree(filtered: [rootA, rootB, childA1, childA2, childA3]).map(\.process.pid)
        let reversed = monitor.buildProcessTree(filtered: [childA3, childA2, childA1, rootB, rootA]).map(\.process.pid)

        // RootB (500 mem) before RootA (200 mem); inside RootA: Child2 (300) then Child1 (101) then Child1 (103)
        #expect(forward == [200, 100, 102, 101, 103])
        #expect(reversed == forward)
    }

    // MARK: - 2. applyPinnedOrder

    @Test func applyPinnedOrderHandlesSingleDualDuplicateClampAndMissing() {
        let sorted = ["A", "B", "C", "D", "E"]

        // Single pin moves D to index 1 while keeping unpinned order A, B, C, E
        let single = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "D", index: 1)]
        )
        #expect(single == ["A", "D", "B", "C", "E"])

        // Dual simultaneous pins (click + hover)
        let dual = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "E", index: 0), (id: "A", index: 3)]
        )
        #expect(dual == ["E", "B", "C", "A", "D"])

        // Duplicate target: first pin wins (slot 1)
        let dup = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "E", index: 1), (id: "E", index: 4)]
        )
        #expect(dup == ["A", "E", "B", "C", "D"])

        // Index clamping (negative -> 0, overflow -> count - 1)
        let clampedLow = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "C", index: -5)]
        )
        #expect(clampedLow == ["C", "A", "B", "D", "E"])

        let clampedHigh = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "A", index: 99)]
        )
        #expect(clampedHigh == ["B", "C", "D", "E", "A"])

        // Missing/exited ID is ignored cleanly
        let missing = ProcessListStabilizer.applyPinnedOrder(
            sorted: sorted,
            id: { $0 },
            pins: [(id: "GONE", index: 1)]
        )
        #expect(missing == sorted)
    }

    // MARK: - 3. stabilizeAppGroups (Parent + Child Pinning)

    @Test func stabilizeAppGroupsPinsParentAndChildWithLiveMetrics() {
        let child1 = makeProcess(pid: 11, name: "Helper1", appName: "AppB", cpu: 80.0, memory: 200)
        let child2 = makeProcess(pid: 12, name: "Helper2", appName: "AppB", cpu: 10.0, memory: 150)
        let child3 = makeProcess(pid: 13, name: "Helper3", appName: "AppB", cpu: 5.0, memory: 100)

        let sortedGroups = [
            makeGroup(key: "A", name: "AppA", primaryPid: 1, cpu: 90.0),
            makeGroup(key: "C", name: "AppC", primaryPid: 3, cpu: 50.0),
            makeGroup(key: "B", name: "AppB", primaryPid: 10, cpu: 1.0, processes: [child1, child2, child3])
        ]

        // Previously AppB was at slot 0, and child3 (now lowest CPU) was at child slot 1
        let anchor = ProcessRowPinAnchor(
            target: .appGroup(groupKey: "B", childPid: 13),
            primaryIndex: 0,
            childIndex: 1
        )

        let stabilized = ProcessListStabilizer.stabilizeAppGroups(sortedGroups, clickPin: anchor, hoverPin: nil)
        #expect(stabilized.map(\.groupKey) == ["B", "A", "C"])
        #expect(stabilized[0].processes.map(\.pid) == [11, 13, 12])
        // Live metrics are preserved on the pinned child
        #expect(stabilized[0].processes[1].cpuPercent == 5.0)
        #expect(ProcessListStabilizer.isAppGroupHoverDisplaced(sortedGroups: sortedGroups, stabilizedGroups: stabilized, hoverPin: anchor))
    }

    // MARK: - 4. stabilizeTreeNodes

    @Test func stabilizeTreeNodesPinsBranchAndChildOrderWithNewAndExitedChildren() {
        let rootA = ProcessTreeNode(process: makeProcess(pid: 1, name: "RootA", cpu: 90), depth: 0, hasChildren: false)
        let rootB = ProcessTreeNode(process: makeProcess(pid: 2, name: "RootB", cpu: 10), depth: 0, hasChildren: true)
        let childB1 = ProcessTreeNode(process: makeProcess(pid: 21, ppid: 2, name: "B1", cpu: 40), depth: 1, hasChildren: false)
        let childB2 = ProcessTreeNode(process: makeProcess(pid: 22, ppid: 2, name: "B2", cpu: 5), depth: 1, hasChildren: false)
        let childBNew = ProcessTreeNode(process: makeProcess(pid: 24, ppid: 2, name: "BNew", cpu: 60), depth: 1, hasChildren: false)

        // Live sorted tree puts RootA first, then RootB with [BNew, B1, B2] (and old child 23 exited)
        let sortedNodes = [rootA, rootB, childBNew, childB1, childB2]
        let anchor = ProcessRowPinAnchor(
            target: .treeProcess(rootPid: 2, pid: 22),
            primaryIndex: 0,
            branchOrder: [2, 23, 22, 21]
        )

        let stabilized = ProcessListStabilizer.stabilizeTreeNodes(sortedNodes, clickPin: anchor, hoverPin: nil)
        // RootB pinned at branch 0; exited 23 dropped; 22 stays before 21; newly spawned 24 appended at end of branch
        #expect(stabilized.map(\.process.pid) == [2, 22, 21, 24, 1])
        #expect(ProcessListStabilizer.isTreeHoverDisplaced(sortedNodes: sortedNodes, stabilizedNodes: stabilized, hoverPin: anchor))
    }

    // MARK: - 5. Smart Freeze Controller Lifecycle

    @MainActor
    @Test func hoverFreezesWithoutPublishingAndReleasesAfterGraceWindow() async throws {
        let controller = ProcessRowFreezeController(
            hoverGraceDuration: 0.18,
            clickIdleDuration: 0.12,
            scrollSettleDuration: 0.05
        )
        let target = ProcessRowPinTarget.flatProcess(pid: 42)
        let anchor = ProcessRowPinAnchor(target: target, primaryIndex: 2)

        let initialRev = controller.pinRevision
        controller.hoverEntered(anchor: anchor)
        #expect(controller.hoverAnchor == anchor)
        #expect(controller.pinRevision == initialRev)

        controller.markHoverDisplaced(true)
        // 并行测试可能让主线程停顿超过整个宽限期。直接记录解除冻结的时刻，
        // 避免把 Task.sleep 的最短等待时间当成实际恢复时间。
        var releasedAt: ContinuousClock.Instant?
        let subscription = controller.$pinRevision.dropFirst().sink { _ in releasedAt = .now }
        defer { subscription.cancel() }
        let exitedAt = ContinuousClock.now
        controller.hoverExited(target: target)
        #expect(controller.hoverAnchor == anchor)

        try await Task.sleep(for: .milliseconds(270))
        let release = try #require(releasedAt)
        #expect(exitedAt.duration(to: release) >= .seconds(controller.hoverGraceDuration))
        #expect(controller.hoverAnchor == nil)
        #expect(controller.pinRevision == initialRev + 1)
    }

    @MainActor
    @Test func clickFreezePausesWhileHoveringInspectorAndAutoUnpinsWhenIdle() async throws {
        let controller = ProcessRowFreezeController(
            hoverGraceDuration: 0.05,
            clickIdleDuration: 0.10,
            scrollSettleDuration: 0.05
        )
        let target = ProcessRowPinTarget.flatProcess(pid: 99)
        let anchor = ProcessRowPinAnchor(target: target, primaryIndex: 1)

        controller.setInspectorHovering(true)
        controller.clickRow(anchor: anchor)
        #expect(controller.clickPinnedTarget == target)

        // Wait longer than clickIdleDuration while hovering inspector — must remain pinned
        try await Task.sleep(nanoseconds: 160_000_000)
        #expect(controller.clickPinnedTarget == target)

        // Leave inspector -> countdown starts and unpins after idle duration
        controller.setInspectorHovering(false)
        try await Task.sleep(nanoseconds: 160_000_000)
        #expect(controller.clickPinnedTarget == nil)
        #expect(controller.clickAnchor == nil)
    }

    @MainActor
    @Test func scrollingUnpinsClickAndFlushesDeferredUpdateOnSettle() async throws {
        let controller = ProcessRowFreezeController(
            hoverGraceDuration: 0.05,
            clickIdleDuration: 5.0,
            scrollSettleDuration: 0.06
        )
        let target = ProcessRowPinTarget.flatProcess(pid: 77)
        let anchor = ProcessRowPinAnchor(target: target, primaryIndex: 0)

        controller.clickRow(anchor: anchor)
        #expect(controller.clickPinnedTarget == target)

        var flushed = false
        controller.userDidStartScrolling { flushed = true }
        #expect(controller.isUserScrolling == true)
        #expect(controller.clickPinnedTarget == nil)

        controller.markDeferredUpdateDuringScroll()
        controller.userDidEndLiveScrolling { flushed = true }

        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(controller.isUserScrolling == false)
        #expect(flushed == true)
    }

    @MainActor
    @Test func sortFilterChangeAndManualUnpinClearClickPinImmediately() {
        let controller = ProcessRowFreezeController(
            hoverGraceDuration: 0.5,
            clickIdleDuration: 10.0,
            scrollSettleDuration: 0.16
        )
        let target = ProcessRowPinTarget.appGroup(groupKey: "Safari", childPid: nil)
        let anchor = ProcessRowPinAnchor(target: target, primaryIndex: 0)

        controller.clickRow(anchor: anchor)
        #expect(controller.clickPinnedTarget == target)

        controller.unpinClicked()
        #expect(controller.clickPinnedTarget == nil)
        #expect(controller.clickAnchor == nil)

        controller.clickRow(anchor: anchor)
        controller.hoverEntered(anchor: anchor)
        controller.invalidateForSortOrFilterChange()
        #expect(controller.clickPinnedTarget == nil)
        #expect(controller.clickAnchor == nil)
        #expect(controller.hoverAnchor == nil)
    }
}
