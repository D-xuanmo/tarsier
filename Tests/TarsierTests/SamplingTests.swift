import Darwin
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
}
