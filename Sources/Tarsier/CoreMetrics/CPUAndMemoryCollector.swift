import Foundation
import Darwin

final class CPUAndMemoryCollector {
    private var previousTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
    private let brandName: String
    private let architecture: String
    private let totalCoreCount: Int
    private let pCoreCount: Int
    private let eCoreCount: Int
    private let clusterTemplates: [CPUCoreCluster]
    private let totalMemoryBytes: UInt64
    private let pL1I: UInt64
    private let pL1D: UInt64
    private let pL2: UInt64
    private let eL1I: UInt64
    private let eL1D: UInt64
    private let eL2: UInt64
    private let bootTimestamp: TimeInterval

    init() {
        self.brandName = Self.readSysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        self.architecture = Self.readSysctlString("hw.machine") ?? "arm64"
        let total = max(1, ProcessInfo.processInfo.processorCount)
        self.totalCoreCount = total

        let globalL1I = Self.readSysctlUInt64("hw.l1icachesize")
        let globalL1D = Self.readSysctlUInt64("hw.l1dcachesize")
        let globalL2 = Self.readSysctlUInt64("hw.l2cachesize")

        let detectedClusters = Self.detectCoreClusters(
            totalLogicalCores: total,
            globalL1I: globalL1I,
            globalL1D: globalL1D,
            globalL2: globalL2
        )
        self.clusterTemplates = detectedClusters

        if detectedClusters.count > 1 {
            let effCores = detectedClusters.filter { $0.kind == .efficiency }.reduce(0) { $0 + $1.coreCount }
            let perfCores = detectedClusters.filter { $0.kind != .efficiency }.reduce(0) { $0 + $1.coreCount }
            self.pCoreCount = perfCores
            self.eCoreCount = effCores
        } else {
            self.pCoreCount = total
            self.eCoreCount = 0
        }

        self.totalMemoryBytes = ProcessInfo.processInfo.physicalMemory

        let primaryPerfCluster = detectedClusters.first(where: { $0.kind != .efficiency }) ?? detectedClusters.first
        let efficiencyCluster = detectedClusters.first(where: { $0.kind == .efficiency })
        self.pL1I = (primaryPerfCluster?.l1ICacheBytes ?? 0) > 0 ? (primaryPerfCluster?.l1ICacheBytes ?? 0) : globalL1I
        self.pL1D = (primaryPerfCluster?.l1DCacheBytes ?? 0) > 0 ? (primaryPerfCluster?.l1DCacheBytes ?? 0) : globalL1D
        self.pL2 = (primaryPerfCluster?.l2CacheBytes ?? 0) > 0 ? (primaryPerfCluster?.l2CacheBytes ?? 0) : globalL2
        self.eL1I = efficiencyCluster?.l1ICacheBytes ?? 0
        self.eL1D = efficiencyCluster?.l1DCacheBytes ?? 0
        self.eL2 = efficiencyCluster?.l2CacheBytes ?? 0
        self.bootTimestamp = Self.readBootTimestamp()
    }

    func collectCPU() -> CPUMetrics {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )

        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return CPUMetrics(
                totalCoreCount: totalCoreCount,
                performanceCoreCount: pCoreCount,
                efficiencyCoreCount: eCoreCount,
                clusters: clusterTemplates,
                brandName: brandName,
                architecture: architecture
            )
        }

        defer {
            let size = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let count = Int(numCPUs)
        var currentTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
        currentTicks.reserveCapacity(count)

        var coreUsages: [Double] = Array(repeating: 0, count: count)
        var totalUserDelta: UInt64 = 0
        var totalSysDelta: UInt64 = 0
        var totalIdleDelta: UInt64 = 0

        for i in 0..<count {
            let base = i * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            currentTicks.append((user, system, idle, nice))

            if previousTicks.count == count {
                let prev = previousTicks[i]
                let dUser = user >= prev.user ? user - prev.user : 0
                let dSys = system >= prev.system ? system - prev.system : 0
                let dIdle = idle >= prev.idle ? idle - prev.idle : 0
                let dNice = nice >= prev.nice ? nice - prev.nice : 0
                let dTotal = dUser + dSys + dIdle + dNice

                totalUserDelta += (dUser + dNice)
                totalSysDelta += dSys
                totalIdleDelta += dIdle

                if dTotal > 0 {
                    coreUsages[i] = min(100, Double(dUser + dSys + dNice) / Double(dTotal) * 100.0)
                }
            }
        }

        previousTicks = currentTicks

        let grandTotal = totalUserDelta + totalSysDelta + totalIdleDelta
        let userPct = grandTotal > 0 ? Double(totalUserDelta) / Double(grandTotal) * 100.0 : 0
        let sysPct = grandTotal > 0 ? Double(totalSysDelta) / Double(grandTotal) * 100.0 : 0
        let totalPct = min(100, userPct + sysPct)
        let idlePct = max(0, 100.0 - totalPct)

        // 按 hw.perflevel0..N 拓扑映射各集群平均利用率：
        // macOS Apple Silicon 上 host_processor_info 的索引顺序通常为 Efficiency 集群在前（0..<eCount），
        // 其余更高性能集群（如 Super / Performance）按 perflevel0.. 依次排在后续索引。
        var liveClusters = clusterTemplates
        let clusterTotalCores = liveClusters.reduce(0) { $0 + $1.coreCount }
        var eWeightedSum = 0.0
        var eWeightCount = 0
        var pWeightedSum = 0.0
        var pWeightCount = 0

        if liveClusters.count > 1 && clusterTotalCores == count {
            for idx in liveClusters.indices {
                let range = liveClusters[idx].coreRange
                guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty else { continue }
                let slice = coreUsages[range]
                let avg = slice.reduce(0, +) / Double(slice.count)
                liveClusters[idx].averageUsage = avg
                if liveClusters[idx].kind == .efficiency {
                    eWeightedSum += avg * Double(slice.count)
                    eWeightCount += slice.count
                } else {
                    pWeightedSum += avg * Double(slice.count)
                    pWeightCount += slice.count
                }
            }
        } else if !coreUsages.isEmpty {
            let overallAvg = coreUsages.reduce(0, +) / Double(coreUsages.count)
            if liveClusters.count == 1 {
                liveClusters[0].averageUsage = overallAvg
            }
            pWeightedSum = overallAvg
            pWeightCount = 1
        }

        let eAvg = eWeightCount > 0 ? (eWeightedSum / Double(eWeightCount)) : 0.0
        let pAvg = pWeightCount > 0 ? (pWeightedSum / Double(pWeightCount)) : 0.0

        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)

        let nowUnix = Date().timeIntervalSince1970
        let uptime = bootTimestamp > 0 ? max(0, nowUnix - bootTimestamp) : ProcessInfo.processInfo.systemUptime

        return CPUMetrics(
            totalUsage: totalPct,
            userUsage: userPct,
            systemUsage: sysPct,
            idleUsage: idlePct,
            coreUsages: coreUsages,
            totalCoreCount: max(count, totalCoreCount),
            performanceCoreCount: pCoreCount,
            efficiencyCoreCount: eCoreCount,
            clusters: liveClusters,
            brandName: brandName,
            architecture: architecture,
            pCoreAverage: pAvg,
            eCoreAverage: eAvg,
            loadAverage: (loads[0], loads[1], loads[2]),
            pCoreL1ICacheBytes: pL1I,
            pCoreL1DCacheBytes: pL1D,
            pCoreL2CacheBytes: pL2,
            eCoreL1ICacheBytes: eL1I,
            eCoreL1DCacheBytes: eL1D,
            eCoreL2CacheBytes: eL2,
            uptimeSeconds: uptime
        )
    }

    func collectMemory() -> MemoryMetrics {
        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        let pageSize = UInt64(vm_kernel_page_size)
        guard kr == KERN_SUCCESS else {
            return MemoryMetrics(totalBytes: totalMemoryBytes)
        }

        let internalPages = UInt64(vmStat.internal_page_count)
        let purgeablePages = UInt64(vmStat.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : internalPages
        let wiredPages = UInt64(vmStat.wire_count)
        let compressedPages = UInt64(vmStat.compressor_page_count)
        let cachedPages = UInt64(vmStat.external_page_count) + purgeablePages
        let freePages = UInt64(vmStat.free_count)

        let appBytes = appPages * pageSize
        let wiredBytes = wiredPages * pageSize
        let compressedBytes = compressedPages * pageSize
        let cachedBytes = cachedPages * pageSize
        let freeBytes = freePages * pageSize
        let purgeableBytes = purgeablePages * pageSize
        let activeBytes = UInt64(vmStat.active_count) * pageSize
        let inactiveBytes = UInt64(vmStat.inactive_count) * pageSize
        let usedBytes = min(totalMemoryBytes, appBytes + wiredBytes + compressedBytes)

        var swapUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapUsed: UInt64 = 0
        var swapTotal: UInt64 = 0
        if sysctlbyname("vm.swapusage", &swapUsage, &swapSize, nil, 0) == 0 {
            swapUsed = swapUsage.xsu_used
            swapTotal = swapUsage.xsu_total
        }

        let pressure: MemoryPressureLevel
        if let pressureRaw = Self.readSysctlIntOptional("kern.memorystatus_vm_pressure_level") {
            switch pressureRaw {
            case 4:
                pressure = .critical
            case 2:
                pressure = .warning
            case 1:
                pressure = .normal
            default:
                if pressureRaw > 4 {
                    pressure = .critical
                } else {
                    pressure = Self.fallbackMemoryPressure(usedBytes: usedBytes, totalMemoryBytes: totalMemoryBytes)
                }
            }
        } else {
            pressure = Self.fallbackMemoryPressure(usedBytes: usedBytes, totalMemoryBytes: totalMemoryBytes)
        }

        return MemoryMetrics(
            totalBytes: totalMemoryBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            freeBytes: freeBytes,
            purgeableBytes: purgeableBytes,
            activeBytes: activeBytes,
            inactiveBytes: inactiveBytes,
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            pageSizeBytes: pageSize,
            pageIns: UInt64(vmStat.pageins),
            pageOuts: UInt64(vmStat.pageouts),
            compressions: UInt64(vmStat.compressions),
            decompressions: UInt64(vmStat.decompressions),
            pressure: pressure
        )
    }

    private static func readSysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func detectCoreClusters(
        totalLogicalCores: Int,
        globalL1I: UInt64,
        globalL1D: UInt64,
        globalL2: UInt64
    ) -> [CPUCoreCluster] {
        let reportedLevels = Self.readSysctlInt("hw.nperflevels")
        let levelProbeCount = reportedLevels > 0 ? reportedLevels : 2

        var rawClusters: [CPUCoreCluster] = []
        for level in 0..<levelProbeCount {
            let coreCount = Self.readSysctlInt("hw.perflevel\(level).logicalcpu")
            guard coreCount > 0 else { continue }
            let rawName = Self.readSysctlString("hw.perflevel\(level).name") ?? ""
            let l1i = Self.readSysctlUInt64("hw.perflevel\(level).l1icachesize")
            let l1d = Self.readSysctlUInt64("hw.perflevel\(level).l1dcachesize")
            let l2 = Self.readSysctlUInt64("hw.perflevel\(level).l2cachesize")
            rawClusters.append(CPUCoreCluster(
                perfLevel: level,
                rawName: rawName,
                kind: .standard,
                coreCount: coreCount,
                coreRangeStart: 0,
                l1ICacheBytes: l1i,
                l1DCacheBytes: l1d,
                l2CacheBytes: l2
            ))
        }

        if rawClusters.isEmpty {
            return [CPUCoreCluster(
                perfLevel: 0,
                rawName: "Standard",
                kind: .standard,
                coreCount: totalLogicalCores,
                coreRangeStart: 0,
                l1ICacheBytes: globalL1I,
                l1DCacheBytes: globalL1D,
                l2CacheBytes: globalL2
            )]
        }

        let levelCount = rawClusters.count
        for i in rawClusters.indices {
            rawClusters[i].kind = Self.classifyClusterKind(
                rawName: rawClusters[i].rawName,
                perfLevel: rawClusters[i].perfLevel,
                totalLevels: levelCount
            )
            if levelCount == 1 {
                if rawClusters[i].l1ICacheBytes == 0 { rawClusters[i].l1ICacheBytes = globalL1I }
                if rawClusters[i].l1DCacheBytes == 0 { rawClusters[i].l1DCacheBytes = globalL1D }
                if rawClusters[i].l2CacheBytes == 0 { rawClusters[i].l2CacheBytes = globalL2 }
            }
        }

        // Apple Silicon（两档 M1-M5 与三档 M6 等）上 host_processor_info 的核心索引排布：
        // Efficiency 集群位于低位索引 0..<eCount，其后按 perflevel0..N 排布 Super / Performance 集群。
        if levelCount > 1 {
            var nextIndex = 0
            for i in rawClusters.indices where rawClusters[i].kind == .efficiency {
                rawClusters[i].coreRangeStart = nextIndex
                nextIndex += rawClusters[i].coreCount
            }
            for i in rawClusters.indices where rawClusters[i].kind != .efficiency {
                rawClusters[i].coreRangeStart = nextIndex
                nextIndex += rawClusters[i].coreCount
            }
        }

        return rawClusters
    }

    private static func classifyClusterKind(rawName: String, perfLevel: Int, totalLevels: Int) -> CPUClusterKind {
        let lower = rawName.lowercased()
        if lower.contains("super") {
            return .superCore
        }
        if lower.contains("efficiency") || lower.contains("eff") {
            return .efficiency
        }
        if lower.contains("performance") || lower.contains("perf") {
            return .performance
        }
        if totalLevels <= 1 {
            return .standard
        }
        if perfLevel == totalLevels - 1 {
            return .efficiency
        }
        if totalLevels >= 3 && perfLevel == 0 {
            return .superCore
        }
        return .performance
    }

    private static func fallbackMemoryPressure(usedBytes: UInt64, totalMemoryBytes: UInt64) -> MemoryPressureLevel {
        let pct = totalMemoryBytes > 0 ? Double(usedBytes) / Double(totalMemoryBytes) : 0
        if pct > 0.88 { return .critical }
        if pct > 0.74 { return .warning }
        return .normal
    }

    private static func readSysctlIntOptional(_ name: String) -> Int? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return nil }
        return Int(val)
    }

    private static func readSysctlInt(_ name: String) -> Int {
        readSysctlIntOptional(name) ?? 0
    }

    private static func readSysctlUInt64(_ name: String) -> UInt64 {
        var val: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctlbyname(name, &val, &size, nil, 0) == 0 {
            return val
        }
        var val32: UInt32 = 0
        var size32 = MemoryLayout<UInt32>.size
        if sysctlbyname(name, &val32, &size32, nil, 0) == 0 {
            return UInt64(val32)
        }
        return 0
    }

    private static func readBootTimestamp() -> TimeInterval {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
        return TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000.0
    }
}
