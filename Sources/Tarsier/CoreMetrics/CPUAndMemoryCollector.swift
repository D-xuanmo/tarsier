import Foundation
import Darwin

final class CPUAndMemoryCollector {
    private var previousTicks: [(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)] = []
    private let brandName: String
    private let architecture: String
    private let pCoreCount: Int
    private let eCoreCount: Int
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
        let p = Self.readSysctlInt("hw.perflevel0.logicalcpu")
        let e = Self.readSysctlInt("hw.perflevel1.logicalcpu")
        let total = ProcessInfo.processInfo.processorCount
        if p > 0 || e > 0 {
            self.pCoreCount = p
            self.eCoreCount = e
        } else {
            self.pCoreCount = total
            self.eCoreCount = 0
        }
        self.totalMemoryBytes = ProcessInfo.processInfo.physicalMemory

        let l1i0 = Self.readSysctlUInt64("hw.perflevel0.l1icachesize")
        let l1d0 = Self.readSysctlUInt64("hw.perflevel0.l1dcachesize")
        let l20 = Self.readSysctlUInt64("hw.perflevel0.l2cachesize")
        self.pL1I = l1i0 > 0 ? l1i0 : Self.readSysctlUInt64("hw.l1icachesize")
        self.pL1D = l1d0 > 0 ? l1d0 : Self.readSysctlUInt64("hw.l1dcachesize")
        self.pL2 = l20 > 0 ? l20 : Self.readSysctlUInt64("hw.l2cachesize")
        self.eL1I = Self.readSysctlUInt64("hw.perflevel1.l1icachesize")
        self.eL1D = Self.readSysctlUInt64("hw.perflevel1.l1dcachesize")
        self.eL2 = Self.readSysctlUInt64("hw.perflevel1.l2cachesize")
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
                performanceCoreCount: pCoreCount,
                efficiencyCoreCount: eCoreCount,
                brandName: brandName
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

        // Apple Silicon 上通常前 eCoreCount 或后 eCoreCount，根据 macOS 拓扑：
        // perflevel1 (E-cores) 往往排在索引 0..<eCoreCount，perflevel0 (P-cores) 排在后续；
        // 但部分机型相反，这里按标准 Apple Silicon 拓扑分段，并在展示上区分 P/E 组。
        var eAvg = 0.0
        var pAvg = 0.0
        if eCoreCount > 0 && pCoreCount > 0 && coreUsages.count >= (eCoreCount + pCoreCount) {
            let eSlice = coreUsages[0..<eCoreCount]
            let pSlice = coreUsages[eCoreCount..<(eCoreCount + pCoreCount)]
            eAvg = eSlice.reduce(0, +) / Double(eSlice.count)
            pAvg = pSlice.reduce(0, +) / Double(pSlice.count)
        } else if !coreUsages.isEmpty {
            pAvg = coreUsages.reduce(0, +) / Double(coreUsages.count)
        }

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
            performanceCoreCount: pCoreCount,
            efficiencyCoreCount: eCoreCount,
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

        let pressureRaw = Self.readSysctlInt("kern.memorystatus_vm_pressure_level")
        let pressure: MemoryPressureLevel
        switch pressureRaw {
        case 4: pressure = .critical
        case 2: pressure = .warning
        default:
            let pct = totalMemoryBytes > 0 ? Double(usedBytes) / Double(totalMemoryBytes) : 0
            if pct > 0.88 { pressure = .critical }
            else if pct > 0.74 { pressure = .warning }
            else { pressure = .normal }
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

    private static func readSysctlInt(_ name: String) -> Int {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return 0 }
        return Int(val)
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
