import Foundation
import AppKit

// MARK: - Hardware Snapshots

struct CPUMetrics: Sendable {
    var totalUsage: Double = 0
    var userUsage: Double = 0
    var systemUsage: Double = 0
    var idleUsage: Double = 100
    var coreUsages: [Double] = []
    var performanceCoreCount: Int = 0
    var efficiencyCoreCount: Int = 0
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
}

enum MemoryPressureLevel: String, Sendable {
    case normal = "正常"
    case warning = "偏高"
    case critical = "紧张"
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
    var totalSpaceBytes: UInt64 = 0
    var availableSpaceBytes: UInt64 = 0
    var usedSpaceBytes: UInt64 = 0
    var smartStatus: String = "良好"
    var smartTemperatureC: Double? = nil
    var smartPercentageUsed: Int? = nil
    var smartPowerOnHours: Int? = nil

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
}

struct NetworkMetrics: Sendable {
    var downBytesPerSec: Double = 0
    var upBytesPerSec: Double = 0
    var packetsInPerSec: Double = 0
    var packetsOutPerSec: Double = 0
    var totalDownBytes: UInt64 = 0
    var totalUpBytes: UInt64 = 0
    var primaryInterface: String = "en0"
    var primaryIPv4: String = "--"
    var primaryIPv6: String = "--"
    var interfaces: [NetworkInterfaceStats] = []
}

struct GPUMetrics: Sendable {
    var modelName: String = "Apple GPU"
    var coreCount: Int? = nil
    var utilizationPercent: Double = 0
    var rendererPercent: Double = 0
    var tilerPercent: Double = 0
    var inUseMemoryBytes: UInt64 = 0
    var allocMemoryBytes: UInt64 = 0
    var temperatureC: Double? = nil
}

struct BatteryMetrics: Sendable {
    var isPresent: Bool = false
    var percentage: Int = 100
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var powerWatts: Double = 0 // 负值表示放电，正值表示充电
    var healthPercentage: Int = 100
    var condition: String = "正常"
    var designCapacityMAh: Int = 0
    var maxCapacityMAh: Int = 0
    var nominalCapacityMAh: Int = 0
    var cycleCount: Int = 0
    var temperatureC: Double? = nil
    var adapterWatts: Int? = nil
    var timeRemainingMinutes: Int? = nil
    var voltageMV: Int = 0
    var amperageMA: Int = 0
}

// MARK: - Process Models

enum ProcessArchitecture: String, Sendable, CaseIterable {
    case all = "全部"
    case apple = "Apple"
    case rosetta = "Rosetta"
}

struct ProcessItem: Identifiable, Sendable {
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
    var architecture: ProcessArchitecture
    var isEfficiencyMode: Bool
    var niceValue: Int32
    var threadCount: Int32
    var handleCount: Int32
    var isMainAppProcess: Bool = false
    var isSystemRestricted: Bool = false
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
    var id: String { "\(proto)-\(pid)-\(localAddress):\(localPort)-\(remoteAddress):\(remotePort)-\(state)" }
    var proto: String // TCP / UDP
    var localAddress: String
    var localPort: UInt16
    var remoteAddress: String
    var remotePort: UInt16
    var state: String
    var pid: Int32
    var processName: String
}

struct FileLockItem: Identifiable, Sendable {
    var id: String { "\(pid)-\(fd)-\(path)" }
    var pid: Int32
    var processName: String
    var fd: String
    var accessMode: String
    var path: String
    var executablePath: String
}

// MARK: - Startup & Daemons

enum StartupScope: String, CaseIterable, Sendable {
    case all = "全部"
    case userAgent = "用户启动项"
    case systemAgent = "系统启动项"
    case systemDaemon = "系统后台服务"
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
    var triggerDescription: String
}

// MARK: - Automation Rules

enum RuleActionType: String, CaseIterable, Codable, Sendable {
    case efficiencyMode = "后台能效模式 (E-Core)"
    case lowPriority = "降低优先级 (Nice +15)"
    case highPriority = "提高优先级 (Nice -5)"

    var displayName: String {
        switch self {
        case .efficiencyMode: return "后台能效模式"
        case .lowPriority: return "降低优先级"
        case .highPriority: return "提高优先级"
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
    var id: String { "\(name)-\(pid)" }
    var pid: Int32
    var name: String
    var cpuPercent: Double
    var memoryBytes: UInt64
}

struct HistorySample: Identifiable, Sendable {
    var id: Int64
    var timestamp: Date
    var cpuPercent: Double
    var memPercent: Double
    var diskMBs: Double
    var netDownMBs: Double
    var gpuPercent: Double
    var batteryWatts: Double
    var topProcesses: [HistoryTopProcess]
}

// MARK: - Formatting Helpers

enum ByteFormat {
    static func memory(_ bytes: UInt64) -> String {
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
