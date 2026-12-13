import Darwin
import Foundation
import Testing
@testable import Tarsier

struct ProcessDiagnosisTests {
    private func item(_ pid: Int32) -> ProcessItem {
        ProcessItem(pid: pid, ppid: 1, uid: getuid(), user: "test", name: "Worker", appName: "App",
                    bundlePath: "/test/App.app", executablePath: "/test/App.app/Worker",
                    cpuPercent: 0, memoryBytes: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                    architecture: .apple, isEfficiencyMode: false, niceValue: 0, threadCount: 1,
                    handleCount: 1, startTimeKey: 1)
    }

    @Test func rankingRequiresSharedBundleAndUser() {
        let target = item(40), helper = item(42)
        var otherUser = item(43)
        otherUser.uid += 1
        let group = AppProcessGroup(groupKey: "app", appName: "App", bundlePath: target.bundlePath,
                                    primaryPid: helper.pid, totalCPU: 0, totalMemoryBytes: 0,
                                    totalDiskReadBytesPerSec: 0, totalDiskWriteBytesPerSec: 0, totalDiskBytesPerSec: 0,
                                    totalThreads: 0, totalHandles: 0, processes: [helper, target, otherUser])
        #expect(ProcessDiagnosis.members(of: target, groups: [group]).map(\.pid) == [40, 42])
        var unbundled = target
        unbundled.bundlePath = nil
        #expect(ProcessDiagnosis.members(of: unbundled, groups: [group]).count == 1)
    }

    @Test func resourceRatesRejectResetsAndIdentityChanges() throws {
        var start = rusage_info_v6()
        start.ri_proc_start_abstime = 10
        start.ri_phys_footprint = 12_000
        start.ri_diskio_byteswritten = 123
        var end = start
        end.ri_phys_footprint = 1000
        end.ri_user_time = 20_000_000
        end.ri_system_time = 10_000_000
        end.ri_diskio_byteswritten += 5000
        end.ri_diskio_bytesread = 2000
        end.ri_interrupt_wkups = 80
        func usage() -> ProcessDiagnosis.Usage? {
            ProcessDiagnosis.Usage(item: item(40), start: start, end: end, elapsed: 2)
        }
        let row = try #require(usage())
        #expect(row.read == 1000 && row.write == 2500)
        #expect(row.initialMemory == 12_000 && row.memory == 1000)
        #expect(row.wakeups == 40)
        #expect(row.cpu == Double(ProcessCollector.nanoseconds(30_000_000)) / 1e9 / 2 * 100)
        end.ri_proc_start_abstime += 1
        #expect(usage() == nil)
        end.ri_proc_start_abstime = start.ri_proc_start_abstime
        end.ri_diskio_byteswritten = 0
        #expect(usage() == nil)
    }

    @Test func rejectsReusedPIDBeforeLaunchingTools() async throws {
        var current = try #require(ProcessCollector().collectProcesses().first { $0.pid == getpid() })
        #expect(ProcessCollector.verifiedInfo(for: current) != nil)
        current.startTimeKey += 1
        await #expect(throws: ProcessDiagnosis.Failure.identity) {
            _ = try await ProcessDiagnosis.collect(target: current, groups: [])
        }
    }

    @Test func threadsUseNanosecondsAndMatchBothSnapshots() {
        let start = ThreadActivity.Snapshot(times: [10: ("a", 1), 20: ("b", 3), 30: ("c", 5), 40: ("d", 0)])
        let end = ThreadActivity.Snapshot(times: [10: ("a", 500_000_001), 20: ("b", 2), 30: ("c", 5),
                                                   40: ("d", 1_000_000_000), 50: ("new", 3_000_000_000)])
        let rows = ThreadActivity.compare(start, end, elapsed: 2)
        #expect(rows.map(\.name) == ["d", "a"])
        #expect(rows.map(\.cpu) == [50, 25])
    }

    @Test func topOfStackIgnoresAncestorsWaitsAndImages() throws {
        let text = """
        Analysis of sampling Helper (pid 42) every 10 milliseconds
        Call graph:
            200 VTDecompressionSessionDecodeFrame (in VideoToolbox)
        Sort by top of stack, same collapsed (when >= 5):
            mach_msg2_trap  (in libsystem_kernel.dylib)        400
            __psynch_cvwait  (in libsystem_kernel.dylib)        300
            ???  (in App)        110
            sqlite3_step  (in libsqlite3.dylib)        13
            v8::internal::Execute  (in Engine)        47
        Binary Images:
            CGContextDrawImage  (in CoreGraphics)   123
        """
        let entries = try StackHotspot.parse(text, pid: 42)
        #expect(entries.map(\.count) == [47, 13])
        #expect(entries.compactMap(\.activity) == [.javaScript, .database])
        #expect(throws: DiagnosisToolError.invalidOutput) { try StackHotspot.parse(text, pid: 12) }
        #expect(throws: DiagnosisToolError.invalidOutput) { try StackHotspot.parse("access denied", pid: 42) }
    }

    @Test func memoryUsesDirtyColumnAndSkipsSecondTable() throws {
        let text = """
        Process:         Helper [42]
                          VIRTUAL  RESIDENT     DIRTY   SWAPPED
        REGION TYPE          SIZE      SIZE      SIZE      SIZE
        ===========       =======  ========     =====   =======
        Guard              385.0G        0K        0K        0K
        Stack               16.0M       64K       48K        0K
        Malloc Large        10.5M     10.5M      9.5M        0K     see MALLOC ZONE table below
        TOTAL              385.1G     10.6M      9.6M        0K
        Malloc Small       512.0M      512M      512M        0K
        """
        let regions = try MemoryRegion.parse(text, pid: 42)
        #expect(regions == [MemoryRegion(name: "Malloc Large", dirty: 9_961_472), MemoryRegion(name: "Stack", dirty: 49_152)])
        #expect(throws: DiagnosisToolError.invalidOutput) {
            try MemoryRegion.parse(text.replacingOccurrences(of: "DIRTY", with: "OTHER"), pid: 42)
        }
    }

    @Test func memoryKeepsNumericRegionNamesAndReadsBareByteCounts() throws {
        let text = """
        Process:         com.apple.Virtualization.VirtualMachine [42]
                                        VIRTUAL RESIDENT    DIRTY  SWAPPED VOLATILE   NONVOL    EMPTY   REGION
        REGION TYPE                        SIZE     SIZE     SIZE     SIZE     SIZE     SIZE     SIZE    COUNT (non-coalesced)
        ===========                     ======= ========    =====  ======= ========   ======    =====  =======
        App-Specific Tag 1                 7.9G     7.2G     2.3G     4.9G       0K       0K       0K       64
        Dyld Private Memory                172K       72       72      12K       0K       0K       0K        5
        Malloc Metadata                    320K      16K      16K     304K       0K       0K       0K        4         see MALLOC ZONE table below
        __AUTH                            2008K    1502K      432      19K       0K       0K       0K      190
        __CTF                               824      824       0K       0K       0K       0K       0K        1
        __OBJC_RW                         2740K    2292K     3712      32K       0K       0K       0K        1
        TOTAL                            395.4G     7.6G     2.3G     4.9G       0K      32K       0K     2630
        """
        let regions = try MemoryRegion.parse(text, pid: 42)
        #expect(regions.map(\.name) == ["App-Specific Tag 1", "Malloc Metadata", "__OBJC_RW", "__AUTH", "Dyld Private Memory"])
        #expect(regions.map(\.dirty) == [2_469_606_195, 16_384, 3712, 432, 72])
        #expect(throws: DiagnosisToolError.invalidOutput) {
            try MemoryRegion.parse(text.replacingOccurrences(of: "3712", with: "invalid"), pid: 42)
        }
    }

    @Test func trafficUsesTwoMatchingProcessTotalsAndNeverCountsMissingAsZero() {
        let header = ",state,bytes_in,bytes_out,\n"
        func table(_ first: String, _ last: String) -> SystemConnectionTable.Snapshot {
            SystemConnectionTable.parse(header + first + "\n" + header + last, processNames: [42: "App"], onlyPID: 42)
        }
        let start = "First, helper.42,,100,200,\ntcp4 127.0.0.1:1024<->127.0.0.1:1025,Established,95,20,"
        let end = "App.42,,500,260,\nOther.43,,9000,9000,\ntcp4 *:8080<->*:*,Listen,,,"
        let sample = table(start, end)
        #expect(sample.transfer == .init(received: 400, sent: 60))
        #expect(sample.connections.map(\.localPort) == [1024])
        #expect(table("", end).transfer == nil)
        #expect(table(start, "").transfer == nil)
        #expect(table(end, start).transfer == nil)
        #expect(table(start, "App.42,,oops,1000,").transfer == nil)
    }

    @Test func fileOffsetsAndLocksShareDescriptorInspection() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var tracker = FileActivity.Tracker()
        tracker.observe(pid: getpid())
        tracker.observe(pid: getpid())
        #expect(tracker.ranked.first(where: { $0.path.hasSuffix(path.lastPathComponent) })?.movements == 0)
        try file.seek(toOffset: 2)
        tracker.observe(pid: getpid())
        #expect(tracker.ranked.first(where: { $0.path.hasSuffix(path.lastPathComponent) })?.movements == 1)
        let locks = PortAndFileLockScanner().scanFileLocks(targetPath: path.path, processes: [item(getpid())])
        #expect(locks.locks.first?.accessMode == .readOnly)
        #expect(locks.diagnostics.inspectedProcesses == 1)
    }

    @Test func cancelledToolDoesNotWaitForFullDuration() async throws {
        let began = ContinuousClock.now
        let task = Task { try await DiagnosisTools.run("/bin/sleep", ["6"]) }
        try await Task.sleep(for: .milliseconds(120))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(began.duration(to: .now) < .seconds(3))
    }

    @Test func toolFailureAndTimeoutRemainDistinct() async {
        await #expect(throws: DiagnosisToolError.unavailable) {
            try await DiagnosisTools.run("/usr/bin/false", [])
        }
        await #expect(throws: DiagnosisToolError.timedOut) {
            try await DiagnosisTools.run("/bin/sleep", ["5"], timeout: 1)
        }
    }
}
