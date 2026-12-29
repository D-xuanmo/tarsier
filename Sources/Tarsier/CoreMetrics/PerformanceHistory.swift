import Foundation

enum PerformanceRange: Int, CaseIterable {
    case twoMinutes = 2, fiveMinutes = 5, tenMinutes = 10, thirtyMinutes = 30
    case oneHour = 60, sixHours = 360, oneDay = 1440

    var duration: TimeInterval { TimeInterval(rawValue * 60) }

    @MainActor var localizedTitle: String {
        if rawValue < 60 { return L10n.t("\(rawValue) 分钟", "\(rawValue)m") }
        return L10n.t("\(rawValue / 60) 小时", "\(rawValue / 60)h")
    }
}

/// 与历史分析共用基础指标。旧版快照没有 details，不能从合计值推算分项。
struct PerformanceSample: Sendable {
    struct Details: Codable, Sendable {
        var cpuSystem: Double
        var cores: [Double]
        var clusters: [String: Double]
        var diskRead: Double?
        var diskWrite: Double?
        var diskIOPS: Double?
        var netUp: Double?
        var gpuRenderer: Double?
        var gpuTiler: Double?
        var gpuMemoryGB: Double?
        var gpuPower: Double?
        var gpuFrequency: Double?
        var fanRPM: [Double]
        var cpuTemp: Double?
        var gpuTemp: Double?
        var systemPower: Double?
        var batteryPresent: Bool?
    }

    let timestamp: TimeInterval
    let cpu: Double
    let memory: Double
    let diskTotal: Double?
    let netDown: Double?
    let gpu: Double?
    let batteryPower: Double?
    let details: Details?
}

extension PerformanceSample {
    init(timestamp: TimeInterval, cpu: CPUMetrics, memory: MemoryMetrics, disk: DiskMetrics?,
         network: NetworkMetrics?, gpu: GPUMetrics?, battery: BatteryMetrics?, thermal: ThermalMetrics?) {
        let mb = 1_048_576.0
        self.init(
            timestamp: timestamp, cpu: cpu.totalUsage, memory: memory.usedPercentage,
            diskTotal: disk.map { ($0.readBytesPerSec + $0.writeBytesPerSec) / mb },
            netDown: network.map { $0.downBytesPerSec / mb },
            gpu: gpu?.utilizationPercent, batteryPower: battery.map { abs($0.powerWatts) },
            details: Details(
                cpuSystem: cpu.systemUsage,
                cores: cpu.coreUsages,
                clusters: Dictionary(uniqueKeysWithValues: cpu.clusters.map { ($0.id, $0.averageUsage) }),
                diskRead: disk.map { $0.readBytesPerSec / mb },
                diskWrite: disk.map { $0.writeBytesPerSec / mb },
                diskIOPS: disk.map { $0.readIOPS + $0.writeIOPS },
                netUp: network.map { $0.upBytesPerSec / mb },
                gpuRenderer: gpu?.rendererPercent,
                gpuTiler: gpu?.tilerPercent,
                gpuMemoryGB: gpu.map { Double($0.inUseMemoryBytes) / 1_073_741_824.0 },
                gpuPower: gpu?.powerWatts, gpuFrequency: gpu?.frequencyMHz,
                fanRPM: thermal?.fans.map(\.currentRPM) ?? [],
                cpuTemp: thermal?.cpuTemperatureC, gpuTemp: thermal?.gpuTemperatureC,
                systemPower: thermal?.systemPowerWatts ?? thermal?.dcInPowerWatts,
                batteryPresent: battery?.isPresent
            )
        )
    }
}

/// 常驻最近十分钟。更早的快照只在查看长时段曲线时从 SQLite 补入。
struct PerformanceHistory {
    private var live: [PerformanceSample] = []
    private var snapshots: [PerformanceSample] = []
    private(set) var loadedRange: PerformanceRange?

    mutating func append(_ sample: PerformanceSample, isSnapshot: Bool) {
        let now = sample.timestamp
        if let last = live.last, last.timestamp >= now {
            live.removeAll { $0.timestamp >= now }
            snapshots.removeAll { $0.timestamp >= now }
        }
        live.removeFirst(live.prefix { $0.timestamp < now - PerformanceRange.tenMinutes.duration }.count)
        live.append(sample)
        if isSnapshot {
            let cutoff = now - (loadedRange ?? .tenMinutes).duration
            snapshots.removeFirst(snapshots.prefix { $0.timestamp < cutoff }.count)
            if snapshots.last?.timestamp != now { snapshots.append(sample) }
        }
    }

    func recentValues(_ value: (PerformanceSample) -> Double?) -> [Double] {
        var result: [Double] = []
        for sample in live.reversed() {
            if let reading = value(sample) { result.append(reading) }
            if result.count == 60 { break }
        }
        return result.reversed()
    }

    mutating func prepend(_ stored: [PerformanceSample], for range: PerformanceRange = .oneDay) {
        let first = snapshots.first?.timestamp ?? .infinity
        snapshots.insert(contentsOf: stored.prefix { $0.timestamp < first }, at: 0)
        loadedRange = range
    }

    mutating func trimSnapshots(to range: PerformanceRange) {
        guard let loadedRange, loadedRange.duration > range.duration else { return }
        self.loadedRange = range
        let end = live.last?.timestamp ?? Date().timeIntervalSince1970
        // 重新分配较小的数组，让长时段快照占用的底层缓冲区也能释放。
        snapshots = Array(snapshots.drop { $0.timestamp < end - range.duration })
    }

    func chart(for range: PerformanceRange) -> PerformanceChartData {
        let end = live.last?.timestamp ?? Date().timeIntervalSince1970
        let start = end - range.duration
        // 长时段采用同一采样密度，最新一次快照之后仍接上实时读数。
        let tail: ArraySlice<PerformanceSample>
        if range.duration <= PerformanceRange.tenMinutes.duration {
            tail = live.drop { $0.timestamp < start }
        } else {
            let lastSnapshot = snapshots.last?.timestamp ?? -.infinity
            let index = live.lastIndex { $0.timestamp <= lastSnapshot }
            tail = live[(index.map { $0 + 1 } ?? 0)...]
        }
        let cutoff = tail.first?.timestamp ?? .infinity
        let pastEnd = snapshots.lastIndex { $0.timestamp < cutoff }.map { $0 + 1 } ?? 0
        let pastStart = snapshots[..<pastEnd].lastIndex { $0.timestamp < start }.map { $0 + 1 } ?? 0
        return PerformanceChartData(
            range: range, end: end,
            samples: Array(snapshots[pastStart..<pastEnd]) + tail
        )
    }
}

struct PerformanceChartData {
    let axis: PerformanceAxis
    let samples: [PerformanceSample]
    let hasLegacySamples: Bool

    init(range: PerformanceRange, end: TimeInterval, samples: [PerformanceSample]) {
        self.samples = samples
        self.hasLegacySamples = samples.contains { $0.details == nil }
        self.axis = PerformanceAxis(range: range, end: end, timestamps: samples.map(\.timestamp))
    }

    func values(_ value: (PerformanceSample) -> Double?) -> [Double?] {
        samples.map(value)
    }
}

struct PerformanceAxis: Sendable {
    let range: PerformanceRange?
    let duration: TimeInterval
    let end: TimeInterval
    let timestamps: [TimeInterval]

    init(range: PerformanceRange, end: TimeInterval, timestamps: [TimeInterval]) {
        self.range = range
        duration = range.duration
        self.end = end
        self.timestamps = timestamps
    }

    init(window: ClosedRange<TimeInterval>, timestamps: [TimeInterval]) {
        range = nil
        end = window.upperBound
        duration = max(0.001, end - window.lowerBound)
        self.timestamps = timestamps
    }

    func time(at fraction: Double) -> TimeInterval {
        end - (1 - min(1, max(0, fraction))) * duration
    }

    func fraction(at index: Int) -> Double {
        1 - (end - timestamps[index]) / duration
    }

    // 超过 30 秒仍无读数时，保留断点。
    func hasGap(from previous: Int, to next: Int) -> Bool {
        timestamps[next] - timestamps[previous] > 30
    }

    // 先按真实采样间隔断开曲线，再保留每个横向像素内的极值和每段的首尾。
    func plotSegments(values: [Double?], width: Int) -> [[Int]] {
        guard values.count == timestamps.count, width > 0 else { return [] }
        var segments: [[Int]] = []
        var indices: [Int] = []
        var previous: Int?
        var column = -1
        var low = (index: 0, value: 0.0), high = (index: 0, value: 0.0)
        func flushColumn() {
            guard column >= 0 else { return }
            let first = min(low.index, high.index)
            if indices.last != first { indices.append(first) }
            if low.index != high.index { indices.append(max(low.index, high.index)) }
        }
        func finish() {
            flushColumn()
            if let previous, indices.last != previous { indices.append(previous) }
            if !indices.isEmpty { segments.append(indices) }
            indices = []
            column = -1
        }
        for i in timestamps.indices {
            guard let value = values[i] else { continue }
            if let previous, hasGap(from: previous, to: i) || (range == nil && i > previous + 1) { finish() }
            let x = Int(fraction(at: i) * Double(width))
            if column != x {
                flushColumn()
                if indices.isEmpty { indices.append(i) }
                column = x
                low = (i, value)
                high = (i, value)
            } else {
                if value < low.value { low = (i, value) }
                if value > high.value { high = (i, value) }
            }
            previous = i
        }
        finish()
        return segments
    }

    // 长时段同一像素可能覆盖多次采样，悬停与点击使用同一选择规则。
    func chartIndex(at fraction: Double, width: Double, primary: [Double?], secondary: [Double?]?) -> Int? {
        guard width > 0 else { return nil }
        let tolerance = range == nil ? max(15, duration / width) : 15
        return nearestIndex(to: fraction, values: primary, secondary: secondary, tolerance: tolerance)
    }

    func nearestIndex(to fraction: Double, values: [Double?]? = nil,
                      secondary: [Double?]? = nil, tolerance: Double = 15) -> Int? {
        if let values, values.count != timestamps.count { return nil }
        if let secondary, secondary.count != timestamps.count { return nil }
        let target = time(at: fraction)
        var low = 0
        var high = timestamps.count
        while low < high {
            let mid = (low + high) / 2
            if timestamps[mid] < target - tolerance { low = mid + 1 }
            else { high = mid }
        }
        var best: Int?
        var distance = tolerance
        for i in low..<timestamps.count {
            if timestamps[i] > target + distance { break }
            if let values, values[i] == nil && secondary?[i] == nil { continue }
            let delta = abs(timestamps[i] - target)
            if delta <= distance {
                best = i
                distance = delta
            }
        }
        return best
    }
}
