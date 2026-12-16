import Foundation
import AppKit

// MARK: - Hardware Snapshots

enum CPUClusterKind: String, Sendable, Equatable {
    case superCore
    case performance
    case efficiency
    case standard

    var shortCode: String {
        switch self {
        case .superCore: return "S"
        case .performance: return "P"
        case .efficiency: return "E"
        case .standard: return "C"
        }
    }

    @MainActor
    var localizedName: String {
        switch self {
        case .superCore: return L10n.t("超级核", "Super")
        case .performance: return L10n.t("性能核", "Performance")
        case .efficiency: return L10n.t("能效核", "Efficiency")
        case .standard: return L10n.t("逻辑核", "Core")
        }
    }

    @MainActor
    var localizedShortBadge: String {
        switch self {
        case .superCore: return L10n.t("超级核", "Super")
        case .performance: return L10n.t("性能核", "Perf")
        case .efficiency: return L10n.t("能效核", "Eff")
        case .standard: return L10n.t("核心", "Core")
        }
    }

    @MainActor
    func localizedClusterTitle(coreCount: Int) -> String {
        switch self {
        case .superCore:
            return L10n.t("超级核集群 S-Core (\(coreCount) 核)", "Super Cluster (\(coreCount) S-Cores)")
        case .performance:
            return L10n.t("性能核集群 P-Core (\(coreCount) 核)", "Performance Cluster (\(coreCount) P-Cores)")
        case .efficiency:
            return L10n.t("能效核集群 E-Core (\(coreCount) 核)", "Efficiency Cluster (\(coreCount) E-Cores)")
        case .standard:
            return L10n.t("核心集群 (\(coreCount) 核)", "Core Cluster (\(coreCount) Cores)")
        }
    }

    @MainActor
    var localizedLegendLabel: String {
        switch self {
        case .superCore: return L10n.t("超级核 S-Core", "S-Core")
        case .performance: return L10n.t("性能核 P-Core", "P-Core")
        case .efficiency: return L10n.t("能效核 E-Core", "E-Core")
        case .standard: return L10n.t("逻辑核", "Core")
        }
    }

    var cachePrefix: String {
        switch self {
        case .superCore: return "S-Core"
        case .performance: return "P-Core"
        case .efficiency: return "E-Core"
        case .standard: return ""
        }
    }
}

struct CPUCoreCluster: Identifiable, Sendable {
    var id: String { "perflevel-\(perfLevel)" }
    var perfLevel: Int
    var rawName: String
    var kind: CPUClusterKind
    var coreCount: Int
    var coreRangeStart: Int
    var averageUsage: Double = 0
    var l1ICacheBytes: UInt64 = 0
    var l1DCacheBytes: UInt64 = 0
    var l2CacheBytes: UInt64 = 0

    var coreRange: Range<Int> {
        coreRangeStart..<(coreRangeStart + coreCount)
    }

    var displayShortCode: String {
        if kind != .standard {
            return kind.shortCode
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first.isLetter {
            return String(first).uppercased()
        }
        return "L\(perfLevel)"
    }
}

struct CPUMetrics: Sendable {
    var totalUsage: Double = 0
    var userUsage: Double = 0
    var systemUsage: Double = 0
    var idleUsage: Double = 100
    var coreUsages: [Double] = []
    var totalCoreCount: Int = 0
    var performanceCoreCount: Int = 0
    var efficiencyCoreCount: Int = 0
    var clusters: [CPUCoreCluster] = []
    var brandName: String = "Apple Silicon"
    var architecture: String = "arm64"
    var pCoreAverage: Double = 0
    var eCoreAverage: Double = 0
    var loadAverage: (Double, Double, Double) = (0, 0, 0)
    var temperatureC: Double? = nil
    var pCoreL1ICacheBytes: UInt64 = 0
    var pCoreL1DCacheBytes: UInt64 = 0
    var pCoreL2CacheBytes: UInt64 = 0
    var eCoreL1ICacheBytes: UInt64 = 0
    var eCoreL1DCacheBytes: UInt64 = 0
    var eCoreL2CacheBytes: UInt64 = 0
    var uptimeSeconds: TimeInterval = 0

    var resolvedTotalCoreCount: Int {
        let clusterSum = clusters.reduce(0) { $0 + $1.coreCount }
        return max(coreUsages.count, totalCoreCount, clusterSum, performanceCoreCount + efficiencyCoreCount)
    }

    var isHybridTopology: Bool {
        guard clusters.count > 1 else { return false }
        let clusterSum = clusters.reduce(0) { $0 + $1.coreCount }
        guard clusterSum > 0 else { return false }
        return coreUsages.isEmpty || clusterSum == coreUsages.count
    }

    @MainActor
    var detailedTopologyChipText: String {
        if isHybridTopology {
            return clusters.map { cluster in
                let code = cluster.displayShortCode
                return L10n.t(
                    "\(cluster.coreCount) \(cluster.kind.localizedName) (\(code))",
                    "\(cluster.coreCount) \(cluster.kind.localizedName)"
                )
            }.joined(separator: " + ")
        }
        let total = max(1, resolvedTotalCoreCount)
        return L10n.t("\(total) 逻辑核心", "\(total) Logical Cores")
    }

    @MainActor
    var specTopologyText: String {
        let total = max(1, resolvedTotalCoreCount)
        if isHybridTopology {
            let breakdown = clusters.map { "\($0.coreCount)\($0.displayShortCode)" }.joined(separator: " + ")
            return L10n.t("\(breakdown)（共 \(total) 核）", "\(breakdown) (\(total) Cores)")
        }
        return L10n.t("\(total) 核", "\(total) Cores")
    }

    @MainActor
    var compactSidebarSubtitle: String {
        if isHybridTopology {
            return clusters.map { "\($0.coreCount)\($0.displayShortCode)" }.joined(separator: "+")
        }
        let total = max(1, resolvedTotalCoreCount)
        return L10n.t("\(total) 核", "\(total) Cores")
    }

    var compactClusterUsageSummary: String? {
        guard isHybridTopology else { return nil }
        return clusters.map { String(format: "%@ %.0f%%", $0.displayShortCode, $0.averageUsage) }.joined(separator: " · ")
    }

    @MainActor
    var popoverClusterUsageSummary: String? {
        guard isHybridTopology else { return nil }
        if clusters.count == 2 && clusters[0].kind == .performance && clusters[1].kind == .efficiency {
            return L10n.format(
                "P核 %.0f%% · E核 %.0f%%",
                "P %.0f%% · E %.0f%%",
                clusters[0].averageUsage,
                clusters[1].averageUsage
            )
        }
        return clusters.map { String(format: "%@ %.0f%%", $0.displayShortCode, $0.averageUsage) }.joined(separator: " · ")
    }
}

enum MemoryPressureLevel: String, Sendable {
    case normal = "正常"
    case warning = "偏高"
    case critical = "紧张"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .normal: return L10n.t("正常", "Normal")
        case .warning: return L10n.t("偏高", "Elevated")
        case .critical: return L10n.t("紧张", "Critical")
        }
    }
}

struct MemoryMetrics: Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var cachedBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var purgeableBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var inactiveBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    var pageSizeBytes: UInt64 = 16384
    var pageIns: UInt64 = 0
    var pageOuts: UInt64 = 0
    var compressions: UInt64 = 0
    var decompressions: UInt64 = 0
    var pressure: MemoryPressureLevel = .normal

    var usedPercentage: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, (Double(usedBytes) / Double(totalBytes)) * 100)
    }

    var availableBytes: UInt64 {
        totalBytes > usedBytes ? (totalBytes - usedBytes) : 0
    }
}

enum DiskSMARTHealthLevel: String, Sendable, Equatable {
    case healthy
    case caution
    case critical
}

struct DiskSMARTMetrics: Sendable, Equatable {
    var modelName: String = ""
    var firmwareRevision: String = ""
    var capacityBytes: UInt64 = 0
    var isInternal: Bool = true

    var criticalWarning: UInt8 = 0
    var temperatureC: Double? = nil
    var availableSparePercent: Int? = nil
    var availableSpareThresholdPercent: Int? = nil
    var percentageUsed: Int? = nil

    var dataUnitsReadBytes: UInt64? = nil       // 硬盘生涯累计读取（NVMe Data Units Read × 512,000 B）
    var dataUnitsWrittenBytes: UInt64? = nil    // 硬盘生涯累计写入（NVMe Data Units Written × 512,000 B）
    var powerCycles: UInt64? = nil              // 累计通电次数
    var powerOnHours: UInt64? = nil             // 累计通电时长（小时）
    var unsafeShutdowns: UInt64? = nil          // 异常断电次数
    var mediaErrors: UInt64? = nil              // 介质与数据完整性错误数
    var errorInfoLogEntries: UInt64? = nil      // 错误信息日志条数

    var isSelfTestPassed: Bool {
        criticalWarning == 0 && (mediaErrors ?? 0) == 0
    }

    var remainingHealthPercent: Int? {
        guard let used = percentageUsed else { return nil }
        return max(0, min(100, 100 - used))
    }

    var isSpareHealthy: Bool {
        guard let spare = availableSparePercent else { return true }
        let threshold = availableSpareThresholdPercent ?? 10
        return spare >= threshold
    }

    var overallHealthLevel: DiskSMARTHealthLevel {
        if !isSelfTestPassed || !isSpareHealthy || (percentageUsed ?? 0) >= 90 {
            return .critical
        }
        if (percentageUsed ?? 0) >= 75 || (unsafeShutdowns ?? 0) >= 10 {
            return .caution
        }
        return .healthy
    }

    var modelWithCapacity: String {
        let base = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return "" }
        guard capacityBytes > 0 else { return base }
        return "\(base) (\(ByteFormat.storageCapacity(capacityBytes)))"
    }
}

struct DiskMetrics: Sendable {
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0
    var readIOPS: Double = 0
    var writeIOPS: Double = 0
    var avgLatencyMs: Double = 0
    var totalReadBytes: UInt64 = 0
    var totalWriteBytes: UInt64 = 0
    var totalReadOps: UInt64 = 0
    var totalWriteOps: UInt64 = 0
    var volumeName: String = "Macintosh HD"
    var fileSystemType: String = "APFS"
    var totalSpaceBytes: UInt64 = 0
    var availableSpaceBytes: UInt64 = 0
    var purgeableSpaceBytes: UInt64 = 0
    var usedSpaceBytes: UInt64 = 0
    var volumes: [DiskVolumeInfo] = []
    var smartStatus: String = ""
    var smartTemperatureC: Double? = nil
    var smartPercentageUsed: Int? = nil
    var smartPowerOnHours: Int? = nil
    var smart: DiskSMARTMetrics? = nil

    @MainActor
    var localizedSmartStatus: String {
        smartStatus.isEmpty ? L10n.t("良好 (APFS / NVMe)", "Healthy (APFS / NVMe)") : smartStatus
    }

    /// 访达口径可用空间（立即可用 + APFS 可清除）
    var effectiveAvailableSpaceBytes: UInt64 {
        let combined = availableSpaceBytes &+ purgeableSpaceBytes
        return totalSpaceBytes > 0 ? min(totalSpaceBytes, combined) : combined
    }

    var spaceUsedPercentage: Double {
        guard totalSpaceBytes > 0 else { return 0 }
        return min(100, Double(usedSpaceBytes) / Double(totalSpaceBytes) * 100.0)
    }
}

struct NetworkInterfaceStats: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var displayName: String
    var ipv4: String
    var ipv6: String = "--"
    var mtu: UInt32 = 0
    var linkSpeedMbps: UInt64 = 0
    var downBytesPerSec: Double
    var upBytesPerSec: Double
    var packetsInPerSec: Double = 0
    var packetsOutPerSec: Double = 0
    var totalDownBytes: UInt64
    var totalUpBytes: UInt64
    var isUp: Bool

    @MainActor
    var localizedDisplayName: String {
        L10n.friendlyInterfaceName(name)
    }
}

struct NetworkMetrics: Sendable {
    var downBytesPerSec: Double = 0
    var upBytesPerSec: Double = 0
    var packetsInPerSec: Double = 0
    var packetsOutPerSec: Double = 0
    var totalDownBytes: UInt64 = 0
    var totalUpBytes: UInt64 = 0
    var primaryInterfaceName: String = "en0"
    var primaryInterface: String = "en0"
    var primaryIPv4: String = "--"
    var primaryIPv6: String = "--"
    var interfaces: [NetworkInterfaceStats] = []

    @MainActor
    var localizedPrimaryInterface: String {
        L10n.friendlyInterfaceName(primaryInterfaceName)
    }
}

struct GPUThermalZone: Identifiable, Sendable, Equatable {
    var id: String
    var index: Int
    var temperatureC: Double
}

struct GPUMetrics: Sendable {
    var modelName: String = "Apple GPU"
    var coreCount: Int? = nil
    var utilizationPercent: Double = 0
    var rendererPercent: Double = 0
    var tilerPercent: Double = 0
    var inUseMemoryBytes: UInt64 = 0
    var allocMemoryBytes: UInt64 = 0
    var allocatedPBBytes: UInt64 = 0
    var recoveryCount: Int = 0
    var splitSceneCount: Int = 0
    var temperatureC: Double? = nil
    var powerWatts: Double? = nil
    var frequencyMHz: Double? = nil
    var maxFrequencyMHz: Double? = nil
    var zoneTemperatures: [GPUThermalZone] = []
}

enum BatteryCondition: Equatable, Sendable {
    case normal
    case fair
    case serviceRecommended
    case custom(String)

    @MainActor
    var localizedTitle: String {
        switch self {
        case .normal: return L10n.t("正常", "Normal")
        case .fair: return L10n.t("一般", "Fair")
        case .serviceRecommended: return L10n.t("建议维修", "Service Recommended")
        case .custom(let raw): return raw
        }
    }
}

enum BatteryPowerState: Equatable, Sendable {
    case charging
    case discharging
    case passthrough
    case idle
}

struct BatteryMetrics: Sendable {
    var isPresent: Bool = false
    var percentage: Int = 100
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var powerWatts: Double = 0 // 负值表示放电，正值表示充电
    var healthPercentage: Int = 100
    var condition: BatteryCondition = .normal
    var designCapacityMAh: Int = 0
    var maxCapacityMAh: Int = 0
    var nominalCapacityMAh: Int = 0
    var cycleCount: Int = 0
    var temperatureC: Double? = nil
    var adapterWatts: Int? = nil
    var timeRemainingMinutes: Int? = nil
    var voltageMV: Int = 0
    var amperageMA: Int = 0

    var powerState: BatteryPowerState {
        if powerWatts >= 0.05 {
            return .charging
        }
        if powerWatts <= -0.05 {
            return .discharging
        }
        if isPluggedIn && !isCharging {
            return .passthrough
        }
        return .idle
    }

    var isPassthrough: Bool {
        powerState == .passthrough
    }

    @MainActor
    var compactPowerText: String {
        switch powerState {
        case .passthrough:
            return L10n.t("电源直通", "AC Direct")
        case .charging:
            return String(format: "+%.1fW", abs(powerWatts))
        case .discharging:
            return String(format: "-%.1fW", abs(powerWatts))
        case .idle:
            return "0.0W"
        }
    }

    @MainActor
    var detailedPowerBadgeText: String {
        switch powerState {
        case .passthrough:
            return L10n.t("0.0 W · 电源直通", "0.0 W · AC Direct")
        case .charging:
            return L10n.format("+%.1f W · 充电", "+%.1f W · Charging", abs(powerWatts))
        case .discharging:
            return L10n.format("%.1f W · 放电", "%.1f W · Discharging", abs(powerWatts))
        case .idle:
            return isCharging
                ? L10n.t("0.0 W · 充电", "0.0 W · Charging")
                : L10n.t("0.0 W · 待机", "0.0 W · Idle")
        }
    }

    @MainActor
    var powerTileValueText: String {
        switch powerState {
        case .passthrough:
            return L10n.t("0.0 W · 直通", "0.0 W · Direct")
        case .charging:
            return String(format: "+%.1f W", abs(powerWatts))
        case .discharging:
            return String(format: "-%.1f W", abs(powerWatts))
        case .idle:
            return "0.0 W"
        }
    }

    @MainActor
    var powerTooltipText: String {
        switch powerState {
        case .passthrough:
            return L10n.t("适配器直通供电，电池不充不放（0W）", "Powered by adapter directly; battery idle (0W)")
        case .charging:
            return L10n.t("电池充电功率（不含整机功耗）", "Battery charging power")
        case .discharging:
            return L10n.t("电池实时放电功率", "Battery discharge power")
        case .idle:
            return L10n.t("电池当前无充放电（0W）", "Battery idle (0W)")
        }
    }
}

// MARK: - Thermal, Fans & Hardware Sensors (Read-Only)

enum SystemThermalPressure: Int, Sendable, Equatable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    init(processInfoState: ProcessInfo.ThermalState) {
        switch processInfoState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .nominal: return L10n.t("正常", "Nominal")
        case .fair: return L10n.t("轻微升温", "Fair")
        case .serious: return L10n.t("高温预警", "Serious")
        case .critical: return L10n.t("过热降频", "Critical")
        }
    }

    @MainActor
    var localizedDescription: String {
        switch self {
        case .nominal:
            return L10n.t("系统散热充裕，未触发热节流", "Thermal headroom is normal; no throttling")
        case .fair:
            return L10n.t("温度略有上升，风扇可能开始提速", "Temperature slightly elevated; fans may ramp up")
        case .serious:
            return L10n.t("散热压力较高，系统可能主动限制后台性能", "High thermal load; system may throttle background work")
        case .critical:
            return L10n.t("触发严重过热保护，处理器已主动降频降温", "Critical thermal state; CPU/GPU performance is throttled")
        }
    }
}

struct FanSensorMetrics: Identifiable, Sendable, Equatable {
    enum ControlMode: Sendable {
        case automatic, manual, unknown, unavailable

        @MainActor var label: String {
            switch self {
            case .automatic: return L10n.t("自动", "Auto")
            case .manual: return L10n.t("手动", "Manual")
            case .unknown, .unavailable: return L10n.t("模式未知", "Unknown")
            }
        }
    }

    var id: Int { index }
    var index: Int
    var rawName: String? = nil
    var currentRPM: Double = 0
    var minRPM: Double? = nil
    var maxRPM: Double? = nil
    var targetRPM: Double? = nil
    var controlMode: ControlMode = .unavailable
    var isManualMode: Bool { controlMode == .manual }

    var speedRatio: Double {
        guard let maxRPM, maxRPM > 0 else { return 0 }
        return min(1.0, max(0.0, currentRPM / maxRPM))
    }

    var speedPercentage: Int {
        Int(round(speedRatio * 100.0))
    }

    @MainActor
    var localizedName: String {
        if let rawName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let lower = rawName.lowercased()
            if lower.contains("left") {
                return L10n.t("左侧风扇", "Left Fan")
            }
            if lower.contains("right") {
                return L10n.t("右侧风扇", "Right Fan")
            }
            if lower.contains("exhaust") {
                return L10n.t("主排风风扇", "Exhaust Fan")
            }
            if lower.contains("main") {
                return L10n.t("主风扇", "Main Fan")
            }
            return rawName
        }
        return L10n.t("风扇 \(index + 1)", "Fan \(index + 1)")
    }
}

enum TemperatureSensorCategory: String, Sendable, Equatable {
    case cpu
    case gpu
    case soc
    case nand
    case battery
    case enclosure
    case ambient
    case power
    case other

    @MainActor
    var localizedName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .soc: return L10n.t("SoC / 主板", "SoC / Board")
        case .nand: return L10n.t("SSD 存储", "SSD / NAND")
        case .battery: return L10n.t("电池", "Battery")
        case .enclosure: return L10n.t("机身 / 掌托", "Enclosure")
        case .ambient: return L10n.t("进风 / 环境", "Airflow / Ambient")
        case .power: return L10n.t("电源管理", "Power / PMU")
        case .other: return L10n.t("其他", "Other")
        }
    }
}

struct TemperatureSensorItem: Identifiable, Sendable, Equatable {
    var id: String
    var category: TemperatureSensorCategory
    var nameZh: String
    var nameEn: String
    var temperatureC: Double
    var source: String

    @MainActor
    var localizedName: String {
        L10n.t(nameZh, nameEn)
    }
}

struct ThermalMetrics: Sendable {
    var cpuTemperatureC: Double? = nil
    var gpuTemperatureC: Double? = nil
    var nandTemperatureC: Double? = nil
    var batteryTemperatureC: Double? = nil
    var socTemperatureC: Double? = nil
    var enclosureTemperatureC: Double? = nil
    var ambientTemperatureC: Double? = nil
    var fans: [FanSensorMetrics] = []
    var thermalPressure: SystemThermalPressure = .nominal
    var systemPowerWatts: Double? = nil
    var dcInPowerWatts: Double? = nil
    var dcInVoltageV: Double? = nil
    var dcInCurrentA: Double? = nil
    var temperatureSensors: [TemperatureSensorItem] = []
    var gpuZoneTemperatures: [GPUThermalZone] = []
    var hasSMCConnection: Bool = false

    var hasFans: Bool { !fans.isEmpty }

    var effectiveSystemPowerWatts: Double? {
        systemPowerWatts ?? dcInPowerWatts
    }

    var hasManualFanMode: Bool {
        fans.contains(where: \.isManualMode)
    }

    var allFansAutomatic: Bool {
        !fans.isEmpty && fans.allSatisfy { $0.controlMode == .automatic }
    }

    var needsFanControlCheck: Bool {
        fans.contains { $0.isManualMode || $0.controlMode == .unknown }
    }

    var maxFanRPM: Double {
        fans.map(\.currentRPM).max() ?? 0
    }

    var highestTemperatureC: Double? {
        let vals = temperatureSensors.map(\.temperatureC)
        if let maxVal = vals.max() { return maxVal }
        return [cpuTemperatureC, gpuTemperatureC, socTemperatureC, nandTemperatureC, batteryTemperatureC].compactMap { $0 }.max()
    }
}

// MARK: - Process Models

enum ProcessArchitecture: String, Sendable, CaseIterable {
    case all = "全部"
    case apple = "Apple"
    case rosetta = "Rosetta"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .apple: return "Apple"
        case .rosetta: return "Rosetta"
        }
    }
}

struct ProcessItem: Identifiable, Sendable {
    static func isHighCPU(_ cpu: Double) -> Bool { cpu >= 80 }

    static func isHighMemory(_ memory: UInt64, totalMemory: UInt64) -> Bool {
        totalMemory > 0 && Double(memory) / Double(totalMemory) >= 0.20
    }

    static func isHighLoad(cpu: Double, memory: UInt64, totalMemory: UInt64) -> Bool {
        isHighCPU(cpu) || isHighMemory(memory, totalMemory: totalMemory)
    }

    var id: Int32 { pid }
    var pid: Int32
    var ppid: Int32
    var uid: UInt32
    var user: String
    var name: String
    var appName: String
    var bundlePath: String?
    var executablePath: String
    var cpuPercent: Double
    var memoryBytes: UInt64
    var diskReadBytesPerSec: Double
    var diskWriteBytesPerSec: Double
    var totalDiskReadBytes: UInt64 = 0
    var totalDiskWriteBytes: UInt64 = 0
    var architecture: ProcessArchitecture
    var isEfficiencyMode: Bool
    var cpuTimes: ProcessCPUTimes? = nil
    var niceValue: Int32
    var threadCount: Int32
    var handleCount: Int32
    var isMainAppProcess: Bool = false
    var isSystemRestricted: Bool = false
    var startTimeKey: UInt64 = 0
    var energyPowerWatts: Double = 0
    var energyDeltaNanojoules: UInt64 = 0
    var cumulativeEnergyNanojoules: UInt64 = 0
    var pCoreEnergyNanojoules: UInt64 = 0
    var wakeupsPerSec: Double = 0
}

enum AppEnergyScope: String, CaseIterable {
    case live = "实时功耗"
    case cumulative = "累计耗电"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .live: return L10n.t("实时功耗", "Live Power")
        case .cumulative: return L10n.t("累计耗电", "Total Energy")
        }
    }
}

struct AppEnergyItem: Identifiable, Equatable, Sendable {
    var id: String { groupKey }
    var groupKey: String
    var appName: String
    var bundlePath: String?
    var executablePath: String
    var primaryPid: Int32
    var processCount: Int
    var isRosetta: Bool
    var livePowerWatts: Double
    var liveEnergyImpact: Double
    var totalEnergyWh: Double
    var liveShare: Double
    var totalShare: Double
    var wakeupsPerSec: Double
    var cpuPercent: Double
    var pCoreRatio: Double
}

struct AppProcessGroup: Identifiable, Sendable {
    var id: String { groupKey }
    var groupKey: String
    var appName: String
    var bundlePath: String?
    var primaryPid: Int32
    var totalCPU: Double
    var totalMemoryBytes: UInt64
    var totalDiskReadBytesPerSec: Double
    var totalDiskWriteBytesPerSec: Double
    var totalDiskBytesPerSec: Double
    var totalThreads: Int32
    var totalHandles: Int32
    var processes: [ProcessItem]
}

struct ProcessTreeNode: Identifiable, Sendable {
    var id: Int32 { process.pid }
    var process: ProcessItem
    var depth: Int
    var hasChildren: Bool
}

// MARK: - Ports & File Locks

struct PortConnection: Identifiable, Sendable {
    var id: String { "\(proto)-\(pid)-\(localEndpoint)-\(remoteEndpoint)" }
    var proto: String // TCP / UDP
    var localAddress: String
    var localPort: UInt16
    var remoteAddress: String
    var remotePort: UInt16
    var state: String
    var pid: Int32
    var processName: String
    var isSystemReported = false

    var canRelease: Bool { !isSystemReported && pid > 1 }
    var localEndpoint: String { Self.endpoint(localAddress, localPort) }
    var remoteEndpoint: String { remotePort == 0 ? "*:*" : Self.endpoint(remoteAddress, remotePort) }

    private static func endpoint(_ address: String, _ port: UInt16) -> String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }
}

struct PortScanResult: Sendable {
    let connections: [PortConnection]
    let listenPortCount: Int
    let processListUnavailable: Bool
    let systemTableUnavailable: Bool

    init(connections: [PortConnection] = [], processListUnavailable: Bool = false, systemTableUnavailable: Bool = false) {
        // 文件描述符记录在前，同一连接跨两次采样改变状态时保留已核实的归属。
        var seen = Set<String>()
        let unique = connections.filter { seen.insert($0.id).inserted }
        self.connections = unique.sorted { a, b in
            if (a.state == "LISTEN") != (b.state == "LISTEN") { return a.state == "LISTEN" }
            if a.localPort != b.localPort { return a.localPort < b.localPort }
            if a.pid != b.pid { return a.pid < b.pid }
            return a.id < b.id
        }
        listenPortCount = unique.lazy.filter { $0.state == "LISTEN" }.count
        self.processListUnavailable = processListUnavailable
        self.systemTableUnavailable = systemTableUnavailable
    }

    @MainActor
    var warning: String? {
        if processListUnavailable && systemTableUnavailable {
            return L10n.t("无法读取进程列表，系统连接表也不完整", "Process list unavailable. System connection data is incomplete.")
        }
        if processListUnavailable {
            return L10n.t("无法读取进程列表，仅显示系统报告的连接", "Process list unavailable. Showing system-reported connections only.")
        }
        if systemTableUnavailable {
            return L10n.t("系统连接表读取不完整，可能遗漏部分端口", "System connection data is incomplete. Some ports may be missing.")
        }
        return nil
    }

    func filtered(_ searchText: String, listeningOnly: Bool, proto: String = "ALL") -> [PortConnection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let portQuery = query.hasPrefix(":") && query.dropFirst().allSatisfy(\.isNumber)
        return connections.filter { c in
            if listeningOnly && c.state != "LISTEN" { return false }
            if proto != "ALL" && c.proto != proto { return false }
            if query.isEmpty || query == ":" { return true }
            if portQuery {
                let port = query.dropFirst()
                return String(c.localPort) == port || (c.remotePort > 0 && String(c.remotePort) == port)
            }
            return String(c.pid).contains(query) || c.processName.lowercased().contains(query)
                || c.localEndpoint.lowercased().contains(query)
                || (c.remotePort > 0 && c.remoteEndpoint.lowercased().contains(query))
        }
    }
}

enum FileLockAccessMode: Sendable {
    case workingDirectory
    case readWrite
    case writeOnly
    case readOnly

    @MainActor
    var localizedTitle: String {
        switch self {
        case .workingDirectory: return L10n.t("工作目录", "Working Dir")
        case .readWrite: return L10n.t("读/写", "Read/Write")
        case .writeOnly: return L10n.t("写入", "Write")
        case .readOnly: return L10n.t("只读", "Read-only")
        }
    }
}

struct FileLockItem: Identifiable, Sendable {
    var id: String { "\(pid)-\(fd)-\(path)" }
    var pid: Int32
    var processName: String
    var fd: String
    var accessMode: FileLockAccessMode
    var path: String
    var executablePath: String
}

struct FileLockScanDiagnostics: Sendable, Equatable {
    var totalProcesses: Int = 0
    var inspectedProcesses: Int = 0
    var skippedOwnUserProcesses: Int = 0
    var skippedOtherUserProcesses: Int = 0
    var inspectedVnodeFds: Int = 0
    var failedVnodeFds: Int = 0

    var totalSkippedProcesses: Int {
        skippedOwnUserProcesses + skippedOtherUserProcesses
    }

    var hasIncompleteCoverage: Bool {
        if inspectedProcesses == 0 { return true }
        if inspectedVnodeFds == 0 && failedVnodeFds > 0 { return true }
        // 正常 macOS 环境下少量 DataVault/TCC 受保护句柄返回 EPERM 属常态；
        // 仅当受限比例异常偏高（>= 20%）时才将扫描判定为严重受限并阻止「安全删除」绿标。
        if skippedOwnUserProcesses > 0 && skippedOwnUserProcesses * 5 >= max(1, inspectedProcesses) {
            return true
        }
        if failedVnodeFds > 0 && failedVnodeFds * 5 >= max(1, inspectedVnodeFds) {
            return true
        }
        return false
    }

    var hasPartialSkips: Bool {
        totalSkippedProcesses > 0 || failedVnodeFds > 0
    }
}

struct FileLockScanResult: Sendable {
    var locks: [FileLockItem]
    var diagnostics: FileLockScanDiagnostics
}

// MARK: - Startup & Daemons

enum StartupScope: String, CaseIterable, Sendable {
    case all = "全部"
    case userAgent = "用户启动项"
    case systemAgent = "系统启动项"
    case systemDaemon = "系统后台服务"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .userAgent: return L10n.t("用户启动项", "User Agents")
        case .systemAgent: return L10n.t("系统启动项", "System Agents")
        case .systemDaemon: return L10n.t("系统后台服务", "System Daemons")
        }
    }
}

struct StartupItem: Identifiable, Sendable {
    var id: String { plistPath }
    var label: String
    var displayName: String
    var program: String
    var plistPath: String
    var scope: StartupScope
    var isEnabled: Bool
    var isRunning: Bool
    var pid: Int32?
    var runAtLoad: Bool
    var keepAlive: Bool
    var startInterval: Int?

    @MainActor
    var localizedTriggerDescription: String {
        var triggers: [String] = []
        if runAtLoad { triggers.append(L10n.t("登录时启动", "Run at Login")) }
        if keepAlive { triggers.append(L10n.t("常驻后台", "Keep Alive")) }
        if let sec = startInterval {
            triggers.append(L10n.t("每 \(sec) 秒", "Every \(sec)s"))
        }
        if triggers.isEmpty { triggers.append(L10n.t("按需触发", "On Demand")) }
        return triggers.joined(separator: " · ")
    }
}

// MARK: - Automation Rules

enum RuleActionType: String, CaseIterable, Codable, Sendable {
    case efficiencyMode = "后台能效模式 (E-Core)"
    case lowPriority = "降低优先级 (Nice +15)"
    case highPriority = "提高优先级 (Nice -5)"

    @MainActor
    var displayName: String {
        switch self {
        case .efficiencyMode: return L10n.t("后台能效模式", "Efficiency Mode")
        case .lowPriority: return L10n.t("降低优先级", "Lower Priority")
        case .highPriority: return L10n.t("提高优先级", "Higher Priority")
        }
    }
}

struct AutomationRule: Identifiable, Codable, Sendable {
    var id: UUID = UUID()
    var matchPattern: String
    var action: RuleActionType
    var isEnabled: Bool = true
    var hitCount: Int = 0
    var lastHitDate: Date? = nil
}

// MARK: - History

struct HistoryTopProcess: Codable, Sendable, Identifiable {
    struct ID: Hashable, Sendable {
        let name: String
        let pid: Int32
        let startTimeKey: UInt64?
    }

    var id: ID { ID(name: name, pid: pid, startTimeKey: startTimeKey) }
    var pid: Int32
    var name: String
    var cpuPercent: Double
    var memoryBytes: UInt64
    // 旧记录仅有名称与 PID。新记录还用启动时间区分被复用的 PID。
    var startTimeKey: UInt64?

    static func capture(_ processes: [ProcessItem], totalMemory: UInt64) -> [Self] {
        processes.sorted { $0.cpuPercent > $1.cpuPercent }.enumerated().compactMap { rank, p in
            guard rank < 5 || ProcessItem.isHighLoad(cpu: p.cpuPercent, memory: p.memoryBytes, totalMemory: totalMemory)
            else { return nil }
            return Self(pid: p.pid, name: p.name, cpuPercent: p.cpuPercent, memoryBytes: p.memoryBytes,
                        startTimeKey: p.startTimeKey)
        }
    }
}

// MARK: - Formatting Helpers

enum ByteFormat {
    static func memory(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_099_511_627_776.0
        if tb >= 1.0 {
            return String(format: "%.2f TB", tb)
        }
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.0f MB", mb)
        }
        let kb = Double(bytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }

    /// 十进制存储单位（1 TB = 10^12 B，与 NVMe SMART / smartctl / SSD 标称口径一致）
    static func storageDecimal(_ bytes: UInt64) -> String {
        let pb = Double(bytes) / 1_000_000_000_000_000.0
        if pb >= 1.0 {
            return String(format: "%.2f PB", pb)
        }
        let tb = Double(bytes) / 1_000_000_000_000.0
        if tb >= 1.0 {
            return String(format: "%.2f TB", tb)
        }
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(bytes) / 1_000.0
        return String(format: "%.0f KB", kb)
    }

    /// 紧凑十进制存储单位（1 GB = 10^9 B，与 macOS 访达 / 系统设置口径一致，适合浮窗与窄标签）
    static func storageDecimalCompact(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000.0
        if tb >= 1.0 {
            return String(format: "%.2fT", tb)
        }
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.1fG", gb)
        }
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1.0 {
            return String(format: "%.0fM", mb)
        }
        let kb = Double(bytes) / 1_000.0
        return String(format: "%.0fK", kb)
    }

    /// 紧凑十进制硬盘标称容量（如 "500 GB" / "1 TB"）
    static func storageCapacity(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000.0
        if tb >= 1.0 {
            let rounded = (tb * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                return String(format: "%.0f TB", rounded)
            }
            return String(format: "%.1f TB", rounded)
        }
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.0f GB", gb)
        }
        let mb = Double(bytes) / 1_000_000.0
        return String(format: "%.0f MB", mb)
    }

    static func memoryCompact(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.1fG", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0fM", mb)
    }

    static func speed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576.0 {
            return String(format: "%.1f MB/s", bytesPerSec / 1_048_576.0)
        } else if bytesPerSec >= 1024.0 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024.0)
        } else {
            return String(format: "%.0f B/s", max(0, bytesPerSec))
        }
    }

    static func speedCompact(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576.0 {
            return String(format: "%.1fM", bytesPerSec / 1_048_576.0)
        } else if bytesPerSec >= 1024.0 {
            return String(format: "%.0fK", bytesPerSec / 1024.0)
        } else {
            return "0K"
        }
    }
}

enum EnergyFormat {
    static func wattsCompact(_ watts: Double) -> String {
        let w = max(0, watts)
        if w >= 99.95 {
            return String(format: "%.0fW", w)
        }
        return String(format: "%.1fW", w)
    }

    static func watts(_ watts: Double) -> String {
        let w = max(0, watts)
        if w >= 10.0 {
            return String(format: "%.1f W", w)
        } else if w >= 1.0 {
            return String(format: "%.2f W", w)
        } else if w >= 0.001 {
            return String(format: "%.0f mW", w * 1000.0)
        } else {
            return "0 mW"
        }
    }

    static func wattHours(_ wh: Double) -> String {
        let v = max(0, wh)
        if v >= 10.0 {
            return String(format: "%.1f Wh", v)
        } else if v >= 1.0 {
            return String(format: "%.2f Wh", v)
        } else if v >= 0.001 {
            return String(format: "%.0f mWh", v * 1000.0)
        } else if v > 0 {
            return "<1 mWh"
        } else {
            return "0 mWh"
        }
    }

    static func wakeups(_ perSec: Double) -> String {
        let v = max(0, perSec)
        if v >= 1000.0 {
            return String(format: "%.1fk/s", v / 1000.0)
        } else if v >= 1.0 {
            return String(format: "%.0f/s", v)
        } else if v >= 0.1 {
            return String(format: "%.1f/s", v)
        } else {
            return "0/s"
        }
    }
}

enum UptimeFormat {
    @MainActor
    static func formatted(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if days > 0 {
            return L10n.format("%d天 %02d:%02d:%02d", "%dd %02d:%02d:%02d", days, hours, mins, secs)
        }
        return String(format: "%02d:%02d:%02d", hours, mins, secs)
    }
}
