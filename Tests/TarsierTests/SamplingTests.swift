import Combine
import Darwin
import Foundation
import Testing
@testable import Tarsier

struct SamplingTests {
    @Test func historyOnlyDiskSamplesSkipDiscoveryAndPreservePreviouslyLoadedVolumes() throws {
        let collector = NetworkAndDiskCollector()
        let initial = collector.collectDisk(refreshDetails: false)
        #expect(initial.volumes.isEmpty)
        #expect(initial.smart == nil)
        let visible = collector.collectDisk()
        try #require(visible.volumes.first?.isRootVolume == true)
        let background = collector.collectDisk(refreshDetails: false)
        #expect(background.volumes == visible.volumes)
        #expect(background.smart == visible.smart)
        #expect(background.readBytesPerSec.isFinite && background.writeBytesPerSec.isFinite)
        #expect(background.readIOPS >= 0 && background.writeIOPS >= 0)
    }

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

    @Test func processCollectorBatchesRunningAppsAndAlignsTimestamps() throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() -> Int {
                lock.lock()
                defer { lock.unlock() }
                value += 1
                return value
            }

            func get() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let counter = Counter()
        let selfPid = getpid()
        let collector = ProcessCollector(runningAppsProvider: {
            let call = counter.increment()
            if call == 1 {
                Thread.sleep(forTimeInterval: 0.12)
            }
            return [
                selfPid: ProcessCollector.RunningAppInfo(
                    architecture: .apple,
                    bundlePath: nil,
                    name: "TarsierTest",
                    isDirectOuter: false
                )
            ]
        })

        let first = collector.collectProcesses(includeInspectorDetails: false)
        let firstCalls = counter.get()
        #expect(firstCalls == 1)
        let firstSelf = try #require(first.first { $0.pid == selfPid })
        #expect(firstSelf.memoryBytes > 0)

        let second = collector.collectProcesses(includeInspectorDetails: false)
        let secondCalls = counter.get()
        #expect(secondCalls <= 2)
        let secondSelf = try #require(second.first { $0.pid == selfPid })
        #expect(secondSelf.startTimeKey == firstSelf.startTimeKey)
        #expect(secondSelf.cpuPercent >= 0)
        #expect(secondSelf.cpuPercent.isFinite)
        #expect(secondSelf.cpuPercent < Double(ProcessInfo.processInfo.activeProcessorCount + 1) * 100.0)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func metricsSamplingDoesNotBlockBehindSlowProcessScan() async throws {
        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var didEnter = false
            private let releaseSemaphore = DispatchSemaphore(value: 0)

            func enterAndWait() {
                lock.lock()
                let shouldWait = !didEnter
                didEnter = true
                lock.unlock()
                if shouldWait {
                    _ = releaseSemaphore.wait(timeout: .now() + 10.0)
                }
            }

            func hasEntered() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return didEnter
            }

            func release() {
                releaseSemaphore.signal()
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-decoupled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let historyStore = HistoryStore(dbURL: tempDir.appendingPathComponent("history.sqlite"))
        let gate = Gate()
        let slowCollector = ProcessCollector(runningAppsProvider: {
            gate.enterAndWait()
            return [:]
        })

        let monitor = SystemMonitor(historyStore: historyStore, processCollector: slowCollector)
        defer {
            gate.release()
            monitor.stop()
        }

        monitor.sampleNow(includeConnections: false, forceAll: true)

        // 等待 processQueue 确实阻塞在慢进程扫描中
        for _ in 0..<100 where !gate.hasEntered() {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(gate.hasEntered())

        // 进程扫描仍被阻塞时，第一帧轻量系统指标必须正常产出且不提前标记首采完成
        for _ in 0..<100 where monitor.performanceHistory.chart(for: .twoMinutes).samples.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(monitor.performanceHistory.chart(for: .twoMinutes).samples.count >= 1)
        #expect(!monitor.hasCompletedInitialSample)

        // 再次触发普通采样，仍应立即追加新样本，不被阻塞的 processQueue 拖住
        let beforeSecond = monitor.performanceHistory.chart(for: .twoMinutes).samples.count
        monitor.sampleNow(includeConnections: false, forceAll: false)
        for _ in 0..<100 where monitor.performanceHistory.chart(for: .twoMinutes).samples.count <= beforeSecond {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(monitor.performanceHistory.chart(for: .twoMinutes).samples.count > beforeSecond)
        #expect(monitor.processes.isEmpty)

        // 放行进程扫描后，进程列表与历史快照应正常落盘
        gate.release()
        for _ in 0..<100 where monitor.processes.isEmpty || !monitor.hasCompletedInitialSample {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(!monitor.processes.isEmpty)
        #expect(monitor.hasCompletedInitialSample)

        var persisted: [PerformanceSample] = []
        for _ in 0..<50 {
            persisted = try await historyStore.fetchPerformance(through: Date().timeIntervalSince1970 + 10)
            if !persisted.isEmpty { break }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        #expect(!persisted.isEmpty)
    }

    @Test func runningApplicationCacheBootstrapsOnceAndTracksLifecycleEvents() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            func get() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let bootstrapCalls = Counter()
        let cache = ProcessCollector.RunningApplicationCache(
            bootstrap: {
                bootstrapCalls.increment()
                return [
                    100: ProcessCollector.RunningAppInfo(
                        architecture: .apple,
                        bundlePath: "/Applications/Initial.app",
                        name: "Initial",
                        isDirectOuter: true
                    )
                ]
            },
            registerWorkspaceObservers: false
        )

        let first = cache.snapshot()
        let second = cache.snapshot()
        #expect(bootstrapCalls.get() == 1)
        #expect(first[100]?.name == "Initial")
        #expect(second[100]?.name == "Initial")

        cache.recordLaunch(
            pid: 200,
            info: ProcessCollector.RunningAppInfo(
                architecture: .rosetta,
                bundlePath: "/Applications/Added.app",
                name: "Added",
                isDirectOuter: true
            )
        )
        let afterLaunch = cache.snapshot()
        #expect(bootstrapCalls.get() == 1)
        #expect(afterLaunch[200]?.name == "Added")
        #expect(afterLaunch[200]?.architecture == .rosetta)

        cache.recordTermination(pid: 100)
        let afterTerminate = cache.snapshot()
        #expect(bootstrapCalls.get() == 1)
        #expect(afterTerminate[100] == nil)
        #expect(afterTerminate[200]?.name == "Added")
    }
}
