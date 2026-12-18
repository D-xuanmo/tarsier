import Foundation
import Testing
@testable import Tarsier

struct AppNetworkTrafficTests {
    private let header = ",bytes_in,bytes_out,\n"

    @Test func interfaceTotalsPreserveHighBitsAndMatchByName() {
        var wifi = ifmibdata()
        wifi.ifmd_name.0 = 101 // en0
        wifi.ifmd_name.1 = 110
        wifi.ifmd_name.2 = 48
        wifi.ifmd_data.ifi_ibytes = (106 << 30) + 700
        wifi.ifmd_data.ifi_obytes = (25 << 30) + 321
        var ethernet = wifi
        ethernet.ifmd_name.2 = 49
        ethernet.ifmd_data.ifi_ibytes = 123
        let counters = NetworkAndDiskCollector.linkCounters(from: [ifmibdata(), ethernet, wifi])
        #expect(counters.count == 2)
        #expect(counters["en0"]?.ifi_ibytes == wifi.ifmd_data.ifi_ibytes)
        #expect(counters["en0"]?.ifi_obytes == wifi.ifmd_data.ifi_obytes)
        #expect(counters["en1"]?.ifi_ibytes == 123)
    }

    private func group(_ pids: [Int32]) -> AppProcessGroup {
        let members = pids.map { pid in
            ProcessItem(pid: pid, ppid: 1, uid: 501, user: "test", name: "Helper \(pid)", appName: "Browser",
                        bundlePath: "/Browser.app", executablePath: "/Browser.app/Contents/MacOS/Helper",
                        cpuPercent: 0, memoryBytes: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                        architecture: .apple, isEfficiencyMode: false, niceValue: 0, threadCount: 1,
                        handleCount: 1, startTimeKey: 100)
        }
        return AppProcessGroup(groupKey: "/Browser.app", appName: "Browser", bundlePath: "/Browser.app",
                               primaryPid: pids[0], totalCPU: 0, totalMemoryBytes: 0,
                               totalDiskReadBytesPerSec: 0, totalDiskWriteBytesPerSec: 0, totalDiskBytesPerSec: 0,
                               totalThreads: 0, totalHandles: 0, processes: members)
    }

    private func sample(_ first: String, _ last: String, groups: [AppProcessGroup] = [],
                        start: (Int32) -> UInt64? = { _ in 100 }) throws -> AppNetworkTraffic {
        try AppNetworkTraffic.parse(header + first + "\n" + header + last, groups: groups,
                                    seconds: 2, startKey: 200, processStart: start)
    }

    @Test func ratesGroupOnlyTransferringMembersAndSortBothDirections() throws {
        let traffic = try sample("""
            main.40,120,20,
            helper, name.1.41,4294967296,100,
            idle.42,900,900,
            other, task.2.43,0,0,
            """, """
            other, task.2.43,60,1200,
            helper, name.1.41,4294967496,160,
            main.40,220,20,
            idle.42,900,900,
            """, groups: [group([40, 41, 42])])
        #expect(!traffic.incomplete)
        #expect(traffic.ranked(by: .download).map(\.name) == ["Browser", "other, task.2"])
        #expect(traffic.ranked(by: .upload).map(\.name) == ["other, task.2", "Browser"])
        let app = try #require(traffic.ranked(by: .download).first)
        #expect(app.down == 150 && app.up == 30)
        #expect(app.members.map(\.id) == [40, 41])
        #expect(app.members.map(\.name) == ["Helper 40", "Helper 41"])
        #expect(app.members.map(\.down) == [50, 100])
    }

    @Test func changingProcessesAndCounterResetsDoNotCreateTraffic() throws {
        let traffic = try sample("""
            old.40,5,20,
            drop.41,123,200,
            reused.42,1,5,
            missing.43,2,5,
            changed.44,10,30,
            partial.45,0,9999,
            """, """
            new.99,9999,9999,
            drop.41,1,9000,
            reused.42,200,9000,
            missing.43,100,50,
            renamed.44,20,50,
            partial.45,10,12000,
            """, groups: [group([42, 43, 45])]) { pid in
                switch pid {
                case 42: return 201
                case 43: return nil
                default: return 120
                }
            }
        #expect(traffic.incomplete)
        #expect(traffic.apps.map(\.name) == ["partial"])
        #expect(traffic.apps.first?.bundlePath == nil)
        #expect(traffic.apps.first?.members.first?.id == 45)
    }

    @Test func distinguishesIdleFromMissingOrInvalidSamples() throws {
        let idle = try sample("idle.1,30,80,", "idle.1,30,80,")
        #expect(idle.apps.isEmpty && !idle.incomplete)
        let missing = try sample("A.3,30,80,", "B.4,30,80,")
        #expect(missing.apps.isEmpty && missing.incomplete)
        let partial = try sample("A.3,30,80,\nB.4,0,0,", "A.3,40,80,\nB.4,invalid,4,")
        #expect(partial.apps.count == 1 && partial.incomplete)
        for bad in ["", "permission denied", header, header + "A.3,3,4,", header + header,
                    header + "A.3,3,4,\nA.3,4,5,\n" + header + "A.3,4,5,"] {
            #expect(throws: DiagnosisToolError.invalidOutput) {
                try AppNetworkTraffic.parse(bad, groups: [], seconds: 1, startKey: 200, processStart: { _ in 1 })
            }
        }
    }
}
