import SQLite3
import SwiftUI
import Testing
@testable import Tarsier

struct HistoryAnalysisTests {
    private func sample(_ time: Double, cpu: Double = 12, gpu: Double? = 15, memory: Double = 26,
                        disk: Double = 22, processes: [HistoryTopProcess] = []) -> HistorySample {
        HistorySample(PerformanceSample(timestamp: time, cpu: cpu, memory: memory, diskTotal: disk,
                                        netDown: 2, gpu: gpu, batteryPower: 5, details: nil),
                      topProcesses: processes)
    }

    @Test func peaksAndMeansAreCalculatedBeforeRendering() throws {
        let samples = (0...1000).map { sample(Double($0 * 10), cpu: $0 == 1 ? 99 : 0) }
        let analysis = try HistoryAnalysis(samples: samples, window: 0...10000)
        let stats = try #require(analysis.summaries[.cpu])
        #expect(stats.peak == 99 && stats.peakIndex == 1)
        #expect(stats.mean == 99.0 / 1001)
        #expect(analysis.events.count == 1)
        #expect(analysis.events.first?.duration == 0)
        #expect(analysis.axis.plotSegments(values: samples.map(\.cpu), width: 16).first?.contains(1) == true)
        #expect(analysis.axis.nearestIndex(to: 0.001) == 1)
        #expect(analysis.axis.time(at: 0.25) == 2500)
        #expect(samples[0].read == nil && samples[0].upload == nil && samples[0].cpuTemp == nil)
    }

    @Test func eventsSplitOnMissingValuesThresholdCrossingsAndSleep() throws {
        let rows = [
            sample(0, cpu: 90, gpu: 92), sample(10, cpu: 98, gpu: nil),
            sample(21, cpu: 89, gpu: 96, memory: 90, disk: 100),
            sample(32, cpu: 91, gpu: 99), sample(90, cpu: 100, gpu: 0)
        ]
        let analysis = try HistoryAnalysis(samples: rows, window: 0...100)
        let cpu = analysis.events.filter { $0.metric == .cpu }
        let gpu = analysis.events.filter { $0.metric == .gpu }
        #expect(cpu.map(\.start) == [90, 32, 0])
        #expect(cpu.map(\.duration) == [0, 0, 10])
        #expect(cpu.map(\.peakIndex) == [4, 3, 1])
        #expect(gpu.map(\.duration) == [11, 0])
        #expect(analysis.events.count == 7)
        #expect(analysis.sustainedCount == 2)
        #expect(analysis.axis.chartIndex(at: 0.1, width: 800, primary: rows.map(\.gpu),
                                         secondary: rows.map(\.cpu)) == 1)
        #expect(analysis.summaries[.gpu]?.mean == (92.0 + 96 + 99) / 4)
        #expect(analysis.axis.nearestIndex(to: 0.6) == nil)
        #expect(analysis.axis.plotSegments(values: rows.map(\.gpu), width: 800) == [[0], [2, 3], [4]])
    }

    @Test func processTrackingHandlesReusedPIDsAndInterruptedReadings() throws {
        func process(_ cpu: Double, memory: UInt64 = 1, start: UInt64 = 33) -> HistoryTopProcess {
            .init(pid: 78, name: "worker", cpuPercent: cpu, memoryBytes: memory, startTimeKey: start)
        }
        let rows = [
            sample(0, processes: [process(81)]), sample(11, processes: [process(3, memory: 20)]),
            sample(21), sample(31, processes: [process(80)]), sample(91, processes: [process(199)]),
            sample(101, processes: [process(10, start: 90)])
        ]
        let analysis = try HistoryAnalysis(samples: rows, window: 0...101, totalMemory: 100)
        #expect(analysis.processes.count == 2)
        let first = try #require(analysis.processes.first)
        #expect(first.peakCPU == 199 && first.peakIndex == 4)
        #expect(first.highCount == 4 && first.highDuration == 11)
        #expect(analysis.processes.last?.highCount == 0)
        let curve = rows.map(HistoryMetric.process(first.id).value)
        #expect(curve == [81, 3, nil, 80, 199, nil])
        #expect(analysis.axis.plotSegments(values: curve, width: 300) == [[0, 1], [3], [4]])
        #expect(!analysis.includesLegacyProcesses)
    }

    @Test func captureIncludesHighLoadBeyondTopFive() {
        let processes: [ProcessItem] = (1...8).map { (i: Int) -> ProcessItem in
            let cpu: Double = i > 6 ? 1 : Double(100 - i)
            let bytes: UInt64 = i == 8 ? 20 : 1
            return ProcessItem(pid: Int32(i), ppid: 1, uid: 1, user: "test", name: "app", appName: "app",
                        executablePath: "", cpuPercent: cpu,
                        memoryBytes: bytes, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                        architecture: .apple, isEfficiencyMode: false, niceValue: 0, threadCount: 1,
                        handleCount: 1, startTimeKey: UInt64(i))
        }
        let captured = HistoryTopProcess.capture(processes, totalMemory: 100)
        #expect(captured.map(\.pid) == [1, 2, 3, 4, 5, 6, 8])
        #expect(captured.last?.startTimeKey == 8)
    }

    @Test func windowQuerySupportsLegacyRowsAndReportsCorruption() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let store = HistoryStore(dbURL: url)
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            INSERT INTO samples(ts,cpu,mem,disk_mbs,net_down_mbs,gpu,bat_w,top_json) VALUES
            (5,95,35,4,8,2,10,'[{"pid":7,"name":"app","cpuPercent":110,"memoryBytes":5}]'),
            (30,5,65,1,5,4,2,'invalid');
            """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let point = PerformanceSample(timestamp: 20, cpu: CPUMetrics(totalUsage: 7),
                                      memory: MemoryMetrics(totalBytes: 10, usedBytes: 8),
                                      disk: DiskMetrics(readBytesPerSec: 1048576),
                                      network: NetworkMetrics(upBytesPerSec: 2097152),
                                      gpu: GPUMetrics(), battery: BatteryMetrics(isPresent: true, powerWatts: -8),
                                      thermal: ThermalMetrics(cpuTemperatureC: 96, gpuTemperatureC: 90,
                                                              fans: [FanSensorMetrics(index: 0, currentRPM: 1480)]))
        store.record(point, topProcesses: [
            HistoryTopProcess(pid: 7, name: "app", cpuPercent: 1, memoryBytes: 8, startTimeKey: 42)
        ]) { Issue.record($0) }
        let report = try await store.fetchAnalysis(in: 5...20)
        #expect(report.axis.timestamps == [5, 20])
        #expect(report.samples.last?.read == 1 && report.samples.last?.upload == 2)
        #expect(report.samples.last?.fan == 1480 && report.samples.last?.battery == 8)
        #expect(report.events.map(\.metric) == [.gpuTemp, .cpuTemp, .cpu])
        #expect(report.includesLegacyProcesses && report.processes.count == 2)
        #expect(try await store.fetchAnalysis(in: 6...19).samples.isEmpty)
        await #expect(throws: DecodingError.self) { try await store.fetchAnalysis(in: 5...30) }
        #expect(try await store.fetchPerformance(through: 30).count == 3)
        try await store.clearAll()
        #expect(try await store.fetchAnalysis(in: 0...30).samples.isEmpty)
    }

    @Test @MainActor func subsecondDurationStaysDistinctFromZero() {
        #expect(HistoryFormat.duration(0.115) == L10n.t("不足 1 秒", "<1s"))
        #expect(HistoryFormat.duration(1) == L10n.t("1 秒", "1s"))
    }

    @Test @MainActor func dashboardFitsMinimumWindowAndOneSample() throws {
        let item = HistoryTopProcess(pid: 98765, name: String(repeating: "Worker", count: 16),
                                     cpuPercent: 105.3, memoryBytes: 500_000_000)
        let analysis = try HistoryAnalysis(samples: [sample(10, cpu: 100, processes: [item])], window: 0...100)
        let dashboard = HistoryDashboard(analysis: analysis, trend: .constant(.process(item.id)), zoom: { _ in }, scroll: { _ in })
        let renderer = ImageRenderer(content: dashboard)
        renderer.proposedSize = .init(width: 839, height: nil)
        var size = CGSize.zero
        renderer.render { measured, _ in size = measured }
        #expect(size.width <= 839 && size.height > 600)
    }
}
