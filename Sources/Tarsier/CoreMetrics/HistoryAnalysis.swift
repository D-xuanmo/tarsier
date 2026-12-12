import Foundation

/// 长时间范围只保留分析用的读数，不驻留每次采集的分核、集群等数组。
struct HistorySample: Sendable {
    let timestamp: TimeInterval
    let hasDetails: Bool
    let cpu, memory: Double
    let gpu, disk, read, write, download, upload: Double?
    let cpuTemp, gpuTemp, fan, battery, systemPower: Double?
    let topProcesses: [HistoryTopProcess]

    init(_ sample: PerformanceSample, topProcesses: [HistoryTopProcess]) {
        timestamp = sample.timestamp
        hasDetails = sample.details != nil
        cpu = sample.cpu
        memory = sample.memory
        gpu = sample.gpu
        disk = sample.diskTotal
        read = sample.details?.diskRead
        write = sample.details?.diskWrite
        download = sample.netDown
        upload = sample.details?.netUp
        cpuTemp = sample.details?.cpuTemp
        gpuTemp = sample.details?.gpuTemp
        fan = sample.details?.fanRPM.max()
        battery = sample.details?.batteryPresent == false ? nil : sample.batteryPower
        systemPower = sample.details?.systemPower
        self.topProcesses = topProcesses
    }
}

enum HistoryMetric: Hashable, Sendable {
    case cpu, memory, gpu, disk, read, write, download, upload, cpuTemp, gpuTemp, fan, battery, systemPower
    case process(HistoryTopProcess.ID)

    static let overview: [Self] = [.cpu, .memory, .gpu, .disk]
    static let monitored: [Self] = overview + [.cpuTemp, .gpuTemp]

    var threshold: Double? {
        switch self {
        case .cpu, .memory, .gpu, .cpuTemp, .gpuTemp: return 90
        case .disk: return 100
        default: return nil
        }
    }

    func value(in sample: HistorySample) -> Double? {
        switch self {
        case .cpu: return sample.cpu
        case .memory: return sample.memory
        case .gpu: return sample.gpu
        case .disk: return sample.disk
        case .read: return sample.read
        case .write: return sample.write
        case .download: return sample.download
        case .upload: return sample.upload
        case .cpuTemp: return sample.cpuTemp
        case .gpuTemp: return sample.gpuTemp
        case .fan: return sample.fan
        case .battery: return sample.battery
        case .systemPower: return sample.systemPower
        case .process(let id): return sample.topProcesses.first { $0.id == id }?.cpuPercent
        }
    }
}

struct HistorySummary: Sendable {
    private var sum = 0.0
    private var count = 0
    private(set) var peak = 0.0
    private(set) var peakIndex = 0
    var mean: Double { sum / Double(count) }

    mutating func add(_ value: Double, at index: Int) {
        if count == 0 || value > peak {
            peak = value
            peakIndex = index
        }
        sum += value
        count += 1
    }
}

struct HistoryEvent: Identifiable, Sendable {
    let id: Int
    let metric: HistoryMetric
    let start: TimeInterval
    var end: TimeInterval
    var peak: Double
    var peakIndex: Int
    var duration: TimeInterval { end - start }
}

struct ProcessHistory: Identifiable, Sendable {
    let id: HistoryTopProcess.ID
    private(set) var peakCPU = 0.0
    private(set) var peakIndex = 0
    private(set) var highCount = 0
    private(set) var highDuration: TimeInterval = 0
    private var lastHigh: Int?

    init(id: HistoryTopProcess.ID, index: Int) {
        self.id = id
        peakIndex = index
    }

    mutating func add(_ process: HistoryTopProcess, index: Int, interval: TimeInterval?, totalMemory: UInt64) {
        if process.cpuPercent > peakCPU {
            peakIndex = index
            peakCPU = process.cpuPercent
        }
        guard ProcessItem.isHighLoad(cpu: process.cpuPercent, memory: process.memoryBytes, totalMemory: totalMemory)
        else { return }
        highCount += 1
        // 孤立的高负载读数无法推算时长，只累计相邻两次均达标的区间。
        if lastHigh == index - 1, let interval { highDuration += interval }
        lastHigh = index
    }
}

struct HistoryAnalysis: Sendable {
    let samples: [HistorySample]
    let axis: PerformanceAxis
    let summaries: [HistoryMetric: HistorySummary]
    let events: [HistoryEvent]
    let sustainedCount: Int
    let processes: [ProcessHistory]
    let includesLegacyProcesses: Bool

    init(samples: [HistorySample], window: ClosedRange<TimeInterval>,
         totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) throws {
        self.samples = samples
        let axis = PerformanceAxis(window: window, timestamps: samples.map(\.timestamp))
        self.axis = axis
        var stats: [HistoryMetric: HistorySummary] = [:]
        var ranks: [HistoryTopProcess.ID: ProcessHistory] = [:]
        var active: [HistoryMetric: Int] = [:]
        var events: [HistoryEvent] = []
        var legacy = false
        for (i, sample) in samples.enumerated() {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            let continuous = i > 0 && !axis.hasGap(from: i - 1, to: i)
            let interval = continuous ? sample.timestamp - samples[i - 1].timestamp : nil
            if !continuous { active.removeAll(keepingCapacity: true) }
            for metric in HistoryMetric.monitored {
                let reading = metric.value(in: sample)
                if let reading { stats[metric, default: HistorySummary()].add(reading, at: i) }
                guard let reading, let threshold = metric.threshold, reading >= threshold else {
                    active[metric] = nil
                    continue
                }
                if let current = active[metric] {
                    events[current].end = sample.timestamp
                    if reading > events[current].peak {
                        events[current].peak = reading
                        events[current].peakIndex = i
                    }
                } else {
                    active[metric] = events.count
                    events.append(HistoryEvent(id: events.count, metric: metric, start: sample.timestamp,
                                               end: sample.timestamp, peak: reading, peakIndex: i))
                }
            }
            for process in sample.topProcesses {
                if process.startTimeKey == nil { legacy = true }
                let id = process.id
                ranks[id, default: ProcessHistory(id: id, index: i)]
                    .add(process, index: i, interval: interval, totalMemory: totalMemory)
            }
        }
        self.summaries = stats
        self.events = events.reversed()
        self.sustainedCount = events.lazy.filter { $0.duration > 0 }.count
        self.processes = ranks.values.sorted { $0.peakCPU > $1.peakCPU }
        self.includesLegacyProcesses = legacy
    }
}
