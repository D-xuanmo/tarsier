import SQLite3
import SwiftUI
import Testing
@testable import Tarsier

struct PerformanceHistoryTests {
    private func sample(_ time: TimeInterval) -> PerformanceSample {
        PerformanceSample(
            timestamp: time,
            cpu: CPUMetrics(totalUsage: 48, systemUsage: 8, coreUsages: [26, 70], clusters: [
                CPUCoreCluster(perfLevel: 0, rawName: "P", kind: .performance, coreCount: 2,
                               coreRangeStart: 0, averageUsage: 48)
            ]),
            memory: MemoryMetrics(totalBytes: 16, usedBytes: 12),
            disk: DiskMetrics(readBytesPerSec: 1_048_576, writeBytesPerSec: 2_097_152, readIOPS: 4, writeIOPS: 6),
            network: NetworkMetrics(downBytesPerSec: 3_145_728, upBytesPerSec: 524_288),
            gpu: GPUMetrics(utilizationPercent: 30, rendererPercent: 20, tilerPercent: 10,
                            inUseMemoryBytes: 1_073_741_824, powerWatts: 3, frequencyMHz: 500),
            battery: BatteryMetrics(powerWatts: -18),
            thermal: ThermalMetrics(cpuTemperatureC: 51, gpuTemperatureC: 45,
                                    fans: [FanSensorMetrics(index: 0, currentRPM: 1400)], systemPowerWatts: 21)
        )
    }

    @Test func windowsFollowTimeAcrossIntervalChangesAndRestarts() {
        var history = PerformanceHistory()
        for t in stride(from: 0, through: 300, by: 5) {
            history.append(sample(Double(t)), isSnapshot: t % 10 == 0)
        }
        for t in 1...600 {
            history.append(sample(300 + Double(t) / 2), isSnapshot: t % 20 == 0)
        }
        history.prepend([-86_000, -1_200, -10, 0, 10].map { sample($0) })
        let short = history.chart(for: .twoMinutes)
        #expect(short.samples.count == 241)
        #expect(short.axis.timestamps.first == 480)
        #expect(short.axis.fraction(at: 120) == 0.5)
        #expect(history.chart(for: .tenMinutes).samples.count == 661)
        #expect(history.recentValues { $0.cpu }.count == 60)

        history.append(sample(601), isSnapshot: false)
        let day = history.chart(for: .oneDay)
        #expect(day.axis.timestamps.first == -1_200)
        #expect(day.axis.timestamps.suffix(2) == [600, 601])
        #expect(day.axis.timestamps.count == Set(day.axis.timestamps).count)
        #expect(day.samples.count == 64)
        #expect(history.chart(for: .tenMinutes).axis.timestamps.first == 5)
        #expect(history.chart(for: .fiveMinutes).axis.timestamps.first == 301)
        #expect(history.chart(for: .oneDay).axis.timestamps == day.axis.timestamps)
    }

    @Test func backgroundKeepsOnlyRecentSnapshotsAndAllLiveReadings() {
        var history = PerformanceHistory()
        for time in stride(from: 0, through: 86_400, by: 2) {
            history.append(sample(Double(time)), isSnapshot: time.isMultiple(of: 10))
        }
        let live = history.chart(for: .tenMinutes)
        #expect(live.samples.count == 301)
        #expect(live.axis.timestamps.first == 85_800)
        #expect(history.chart(for: .oneDay).samples.count == 61)
        #expect(history.recentValues { $0.cpu }.count == 60)
    }

    @Test @MainActor func longerRangesReloadFromSQLiteAfterLeavingPerformance() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(dbURL: dir.appendingPathComponent("history.sqlite"))
        let now = Date().timeIntervalSince1970.rounded(.down)
        let times = [now - 84_000, now - 3_000, now - 600, now - 60]
        for time in times {
            store.record(sample(time), topProcesses: []) { Issue.record($0) }
        }
        let short = try await store.fetchPerformance(through: now, range: .tenMinutes)
        #expect(short.map(\.timestamp) == Array(times.suffix(2)))

        let monitor = SystemMonitor(historyStore: store)
        monitor.selectNav(.performance)
        for range in [PerformanceRange.fiveMinutes, .oneHour, .oneDay, .oneHour, .oneDay] {
            await monitor.loadPerformanceHistory(for: range)
            let chart = monitor.performanceHistory.chart(for: range)
            #expect(chart.axis.timestamps == times.filter { $0 >= chart.axis.end - range.duration })
            #expect(chart.samples.allSatisfy { $0.details?.cores == [26, 70] })
        }
        monitor.selectNav(.history)
        #expect(monitor.performanceHistory.chart(for: .oneDay).axis.timestamps == [now - 60])
        monitor.selectNav(.performance)
        await monitor.loadPerformanceHistory(for: .oneDay)
        #expect(monitor.performanceHistory.chart(for: .oneDay).axis.timestamps == times)
        try await monitor.clearHistory()
        await monitor.loadPerformanceHistory(for: .oneDay)
        #expect(monitor.performanceHistory.chart(for: .oneDay).samples.isEmpty)
    }

    @Test func timeAxisPreservesGapsAndSkipsMissingReadings() {
        let axis = PerformanceAxis(range: .twoMinutes, end: 120, timestamps: [10, 12, 17, 19, 100, 120])
        let values: [Double?] = [10, nil, 0, 4, 9, 1]
        #expect(axis.plotSegments(values: values, width: 300) == [[0, 2, 3], [4, 5]])
        #expect(axis.plotSegments(values: Array(repeating: nil, count: 6), width: 300).isEmpty)
        #expect(axis.nearestIndex(to: 0.5, values: values) == nil)
        #expect(axis.nearestIndex(to: 17.0 / 120, values: values) == 2)
        #expect(axis.nearestIndex(to: 1, values: values) == 5)
    }

    @Test @MainActor func fullDayRenderingKeepsPeaksAndDoesNotCreateGaps() throws {
        let times = stride(from: 0.0, through: 86_400.0, by: 10).map { $0 }
        let axis = PerformanceAxis(range: .oneDay, end: 86_400, timestamps: times)
        var values: [Double?] = Array(repeating: 12, count: times.count)
        values[100] = 99
        values[101] = 0
        let segments = axis.plotSegments(values: values, width: 180)
        #expect(segments.count == 1)
        let points = try #require(segments.first)
        #expect(points.first == 0)
        #expect(points.last == 8_640)
        #expect(points.contains(100) && points.contains(101))
        #expect(points.count <= 2 * 180 + 2)
        #expect(points == Array(Set(points)).sorted())

        let chart = SmoothWaveChart(
            axis: axis, primary: values, showVerticalGrid: true, showScaleLabels: true, enableHoverTooltip: true
        ).frame(width: 810, height: 185)
        let rendered = try #require(ImageRenderer(content: chart).cgImage)
        #expect(rendered.width == 810 && rendered.height == 185)
    }

    @Test func unavailableDatabaseReportsFailure() async {
        let store = HistoryStore(dbURL: FileManager.default.temporaryDirectory)
        await #expect(throws: Error.self) {
            try await store.fetchPerformance(through: Date().timeIntervalSince1970)
        }
    }

    @Test @MainActor func oldDatabaseCanBeUpgradedReopenedAndCleared() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let end = Date().timeIntervalSince1970.rounded(.down)
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE samples (id INTEGER PRIMARY KEY, ts REAL NOT NULL, cpu REAL NOT NULL, mem REAL NOT NULL,
            disk_mbs REAL NOT NULL, net_down_mbs REAL NOT NULL, gpu REAL NOT NULL, bat_w REAL NOT NULL, top_json TEXT NOT NULL);
        INSERT INTO samples VALUES (1, \(end - 86401), 1, 1, 1, 1, 1, 1, '[]');
        INSERT INTO samples VALUES (2, \(end - 86400), 15, 70, 2, 3, 4, 5, '[]');
        INSERT INTO samples VALUES (3, \(end - 60), 25, 50, 99, 7, 8, 9, '[]');
        """
        let created = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        try #require(created == SQLITE_OK)

        do {
            let store = HistoryStore(dbURL: url)
            store.record(sample(end), topProcesses: [
                HistoryTopProcess(pid: 123, name: "测试", cpuPercent: 42, memoryBytes: 64)
            ]) { Issue.record($0) }
            let rows = try await store.fetchPerformance(through: end)
            #expect(rows.map(\.cpu) == [15, 25, 48])
            #expect(rows.first?.details == nil)
            #expect(rows.first?.diskTotal == 2)
            #expect(rows.last?.memory == 75)
            #expect(rows.last?.netDown == 3)
            #expect(rows.last?.batteryPower == 18)
            let details = try #require(rows.last?.details)
            #expect(details.cpuSystem == 8)
            #expect(details.cores == [26, 70])
            #expect(details.clusters["perflevel-0"] == 48)
            #expect(details.diskRead == 1 && details.diskWrite == 2 && details.diskIOPS == 10)
            #expect(details.netUp == 0.5)
            #expect(details.gpuMemoryGB == 1 && details.gpuFrequency == 500)
            #expect(details.fanRPM == [1400])
            #expect(details.cpuTemp == 51 && details.gpuTemp == 45 && details.systemPower == 21)
        }

        let store = HistoryStore(dbURL: url)
        let monitor = SystemMonitor(historyStore: store)
        await monitor.loadPerformanceHistory()
        let chart = monitor.performanceHistory.chart(for: .oneDay)
        #expect(chart.values { $0.diskTotal }.suffix(2) == [99, 3])
        #expect(chart.values { $0.details?.diskRead }.suffix(2) == [nil, 1])
        #expect(try await store.fetchAnalysis(in: (end - 3600)...end).samples.last?.topProcesses.first?.name == "测试")
        try await monitor.clearHistory()
        #expect(monitor.performanceHistory.chart(for: .oneDay).samples.isEmpty)
        #expect(try await store.fetchPerformance(through: end).isEmpty)
    }
}
