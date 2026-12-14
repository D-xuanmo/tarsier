import Combine
import Darwin
import Foundation
import Testing
@testable import Tarsier

struct SamplingTests {
    @Test func onlyBackgroundBatterySamplingIsThrottled() {
        let battery = BatteryMetrics(isPresent: true)
        for interval in [0.5, 1, 2, 5] {
            #expect(SystemMonitor.samplingInterval(requested: interval, visible: false, battery: battery) == max(2, interval))
            #expect(SystemMonitor.samplingInterval(requested: interval, visible: true, battery: battery) == interval)
            for source in [BatteryMetrics(), BatteryMetrics(isPresent: true, isPluggedIn: true),
                           BatteryMetrics(isPresent: true, isCharging: true)] {
                #expect(SystemMonitor.samplingInterval(requested: interval, visible: false, battery: source) == interval)
            }
        }
    }

    @Test func lightweightProcessSampleKeepsIdentityAndRestoresInspectorDetails() throws {
        let collector = ProcessCollector()
        let pid = getpid()
        let initial = try #require(collector.collectProcesses().first { $0.pid == pid })
        let light = try #require(collector.collectProcesses(includeInspectorDetails: false).first { $0.pid == pid })
        let full = try #require(collector.collectProcesses().first { $0.pid == pid })
        for sample in [light, full] {
            #expect(sample.startTimeKey == initial.startTimeKey)
            #expect(sample.name == initial.name)
            #expect(sample.executablePath == initial.executablePath)
            #expect(!sample.isSystemRestricted)
            #expect(sample.memoryBytes > 0)
        }
        #expect(full.threadCount > 0)
    }

    @Test func limitedSensorSamplesOmitUnrequestedValues() {
        let collector = HardwareSensorsCollector()
        let cpuOnly = collector.collectTemperatures(scope: .menuBar(cpu: true, fans: false))
        #expect(cpuOnly.fans.isEmpty)
        #expect(cpuOnly.gpuTemperatureC == nil)
        #expect(cpuOnly.systemPowerWatts == nil)
        #expect(cpuOnly.dcInPowerWatts == nil)
        let fansOnly = collector.collectTemperatures(scope: .menuBar(cpu: false, fans: true))
        #expect(fansOnly.cpuTemperatureC == nil)
        #expect(fansOnly.gpuTemperatureC == nil)
        #expect(fansOnly.systemPowerWatts == nil)
        #expect(fansOnly.dcInPowerWatts == nil)
        let powerOnly = collector.collectTemperatures(scope: .menuBar(cpu: false, fans: false, power: true))
        #expect(powerOnly.cpuTemperatureC == nil)
        #expect(powerOnly.fans.isEmpty)
        #expect(powerOnly.gpuTemperatureC == nil)
    }

    @MainActor
    private static func spinEventTrackingRunLoop(duration: TimeInterval) {
        RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(duration))
    }

    @MainActor
    @Test func popoverProcessesKeepRefreshingAcrossTicksAndEventTracking() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-sampling-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = SystemMonitor(historyStore: HistoryStore(dbURL: tempDir.appendingPathComponent("history.sqlite")))
        defer { monitor.stop() }

        var changeCount = 0
        let sub = monitor.objectWillChange.sink { changeCount += 1 }
        defer { sub.cancel() }

        monitor.setPopoverVisible(true)
        monitor.setPopoverTab(.procs)

        // 等待首次采样完成
        for _ in 0..<40 where monitor.processes.isEmpty {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(!monitor.processes.isEmpty)
        let afterFirst = changeCount

        // 切到其他 Tab 再切回 Top 进程，后续普通采样必须持续更新进程列表并通知 UI
        monitor.setPopoverTab(.thermal)
        monitor.setPopoverTab(.procs)
        try await Task.sleep(nanoseconds: 150_000_000)
        let beforeTick = changeCount
        monitor.sampleNow(includeConnections: false, forceAll: false)
        for _ in 0..<40 where changeCount == beforeTick {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(changeCount > beforeTick)
        #expect(changeCount > afterFirst)

        // 验证定时器注册在 .common 模式：在 .eventTracking（滚动/交互）期间仍能触发刷新
        let previousInterval = AppSettings.shared.refreshInterval
        AppSettings.shared.refreshInterval = 0.5
        defer { AppSettings.shared.refreshInterval = previousInterval }
        monitor.start()
        let beforeTracking = changeCount
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline && changeCount == beforeTracking {
            Self.spinEventTrackingRunLoop(duration: 0.05)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(changeCount > beforeTracking)
    }
}
