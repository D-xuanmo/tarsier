import Darwin
import Foundation
import Testing
import UserNotifications
@testable import Tarsier

struct EfficiencySuggestionTests {
    @Test @MainActor func bannersAreSilentBatchedAndThrottledAcrossApps() throws {
        let one = EfficiencySuggestion(process: process(60), cpu: 100, performanceShare: 85)
        var other = process(80)
        other.pid += 1
        other.executablePath = "/test/Other"
        let two = EfficiencySuggestion(process: other, cpu: 130, performanceShare: 75)
        let single = try #require(EfficiencyAdvisor.notification(for: [one], lastSent: 0, now: 2000))
        #expect(single.sound == nil)
        #expect(single.userInfo["target"] as? String == one.id)
        #expect(!single.categoryIdentifier.isEmpty)
        #expect(EfficiencyAdvisor.notification(for: [two], lastSent: 2000, now: 3799) == nil)
        let group = try #require(EfficiencyAdvisor.notification(for: [one, two], lastSent: 2000, now: 3800))
        #expect(group.sound == nil)
        #expect(group.categoryIdentifier.isEmpty)
        #expect(group.userInfo["target"] == nil)
        #expect(EfficiencyAdvisor.notification(for: [], lastSent: 0, now: 4000) == nil)
    }

    private func process(_ seconds: Double, share: Double = 0.85) -> ProcessItem {
        ProcessItem(pid: 999_001, ppid: 1, uid: getuid(), user: "test", name: "Indexer", appName: "Indexer",
                    executablePath: "/test/Indexer", cpuPercent: 0, memoryBytes: 1, diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0, architecture: .apple, isEfficiencyMode: false,
                    cpuTimes: .init(total: seconds, performance: seconds * share),
                    niceValue: 0, threadCount: 1, handleCount: 1, startTimeKey: 1)
    }

    @Test func weightedCoreTimeSurvivesChangingSampleIntervalsAndExpiresAtIdle() throws {
        var tracker = EfficiencyTracker()
        for t in [0.0, 10, 20, 30, 33, 39, 49, 59] {
            #expect(tracker.sample([process(t)], at: t, frontPID: 42, frontPath: nil, pressure: true).isEmpty)
        }
        let result = tracker.sample([process(60)], at: 60, frontPID: 42, frontPath: nil, pressure: true)
        let item = try #require(result.first)
        #expect(item.cpu == 100)
        #expect(item.performanceShare == 85)
        #expect(tracker.sample([process(60)], at: 63, frontPID: 42, frontPath: nil, pressure: true).isEmpty)
    }

    @Test func rejectsUnsafeAndLowValueSuggestions() {
        var tracker = EfficiencyTracker()
        for t in stride(from: 0.0, through: 70, by: 10) {
            var items = (0..<10).map { i in
                var item = process(t)
                item.pid += Int32(i)
                item.executablePath += String(i)
                return item
            }
            items[0].ppid = 42
            items[1].ppid = items[0].pid
            items[2].uid = getuid() + 1
            items[3].isEfficiencyMode = true
            items[4].cpuTimes = nil
            items[5].cpuTimes = process(t, share: 0.1).cpuTimes
            items[6].cpuTimes = process(t * 0.79).cpuTimes
            items[7].isSystemRestricted = true
            items[8].bundlePath = "/active.app"
            items[9].cpuTimes = process(t, share: 1.2).cpuTimes
            #expect(tracker.sample(items, at: t, frontPID: 42, frontPath: "/active.app", pressure: true).isEmpty)
        }
    }

    @Test func newProcessAndSamplingGapsCannotInheritAnOldSuggestion() {
        for mode in 0...3 {
            var tracker = EfficiencyTracker()
            for t in stride(from: 0.0, through: 60, by: 10) {
                #expect(tracker.sample([process(t)], at: t, frontPID: 42, frontPath: nil, pressure: false).isEmpty)
            }
            var next = process(100)
            if mode == 0 { next.startTimeKey += 1 }
            if mode == 1 { tracker.activated(pid: next.pid, path: nil) }
            if mode == 2 { next.cpuTimes = process(1).cpuTimes }
            #expect(tracker.sample([next], at: mode == 3 ? 100 : 70, frontPID: 42, frontPath: nil, pressure: true).isEmpty)
        }
    }

    @Test func niceAndBackgroundFlagsAreIndependentAndGuardAgainstPIDReuse() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["10"]
        try child.run()
        defer { if child.isRunning { child.terminate() }; child.waitUntilExit() }
        let collector = ProcessCollector()
        func snapshot() throws -> ProcessItem {
            try #require(collector.collectProcesses().first { $0.pid == child.processIdentifier })
        }
        var stale = try snapshot()
        stale.startTimeKey += 1
        #expect(!ProcessCollector.setEfficiencyMode(for: stale, enabled: true))
        #expect(ProcessCollector.setNiceValue(pid: child.processIdentifier, nice: 15))
        let nice = try snapshot()
        #expect(nice.niceValue == 15)
        #expect(!nice.isEfficiencyMode)
        #expect(ProcessCollector.setEfficiencyMode(for: nice, enabled: true))
        let background = try snapshot()
        #expect(background.isEfficiencyMode)
        #expect(ProcessCollector.setEfficiencyMode(for: background, enabled: false))
        let restored = try snapshot()
        #expect(!restored.isEfficiencyMode)
        #expect(restored.niceValue == 15)
    }
}
