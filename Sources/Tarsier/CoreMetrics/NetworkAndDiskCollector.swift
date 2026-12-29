import Foundation
import Darwin
import IOKit
import CNVMeSMART

enum NVMeSMARTParser {
    /// NVMe 规范 5.10.1.2：1 Data Unit = 1,000 × 512 字节 = 512,000 字节
    static let bytesPerDataUnit: UInt64 = 512_000

    static func dataUnitsToBytes(lo: UInt64, hi: UInt64) -> UInt64 {
        if hi > 0 {
            return UInt64.max
        }
        let (bytes, overflow) = lo.multipliedReportingOverflow(by: bytesPerDataUnit)
        return overflow ? UInt64.max : bytes
    }

    static func kelvinToCelsius(_ kelvin: UInt16) -> Double? {
        guard kelvin >= 200 && kelvin <= 450 else { return nil }
        return Double(kelvin) - 273.15
    }

    static func parse(_ raw: TarsierNVMeSMARTResult) -> DiskSMARTMetrics? {
        guard raw.valid else { return nil }

        let model = cString(from: raw.modelNumber)
        let firmware = cString(from: raw.firmwareRevision)

        return DiskSMARTMetrics(
            modelName: model,
            firmwareRevision: firmware,
            capacityBytes: raw.capacityBytes,
            isInternal: raw.isInternal,
            criticalWarning: raw.criticalWarning,
            temperatureC: kelvinToCelsius(raw.temperatureKelvin),
            availableSparePercent: Int(raw.availableSpare),
            availableSpareThresholdPercent: Int(raw.availableSpareThreshold),
            percentageUsed: Int(raw.percentageUsed),
            dataUnitsReadBytes: dataUnitsToBytes(lo: raw.dataUnitsReadLo, hi: raw.dataUnitsReadHi),
            dataUnitsWrittenBytes: dataUnitsToBytes(lo: raw.dataUnitsWrittenLo, hi: raw.dataUnitsWrittenHi),
            powerCycles: raw.powerCycles,
            powerOnHours: raw.powerOnHours,
            unsafeShutdowns: raw.unsafeShutdowns,
            mediaErrors: raw.mediaErrors,
            errorInfoLogEntries: raw.errorInfoLogEntries
        )
    }

    private static func cString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

final class NetworkAndDiskCollector {
    private struct Link {
        let index: UInt16
        let isUp: Bool
        let full: if_data64?
        let basic: if_data
        var down: UInt64 { full?.ifi_ibytes ?? UInt64(basic.ifi_ibytes) }
        var up: UInt64 { full?.ifi_obytes ?? UInt64(basic.ifi_obytes) }
        var pktsIn: UInt64 { full?.ifi_ipackets ?? UInt64(basic.ifi_ipackets) }
        var pktsOut: UInt64 { full?.ifi_opackets ?? UInt64(basic.ifi_opackets) }
    }
    private var previousLinks: [String: Link] = [:]
    private var prevNetTimestamp: TimeInterval = 0

    private var prevDiskRead: UInt64 = 0
    private var prevDiskWrite: UInt64 = 0
    private var prevDiskReadOps: UInt64 = 0
    private var prevDiskWriteOps: UInt64 = 0
    private var prevDiskReadTimeNs: UInt64 = 0
    private var prevDiskWriteTimeNs: UInt64 = 0
    private var prevDiskTimestamp: TimeInterval = 0

    // 多卷空间（DiskVolumeCollector）与 NVMe SMART 低频缓存（避免每秒触发昂贵的 APFS purgeable space 与 IORegistry 遍历）
    private let volumeCollector = DiskVolumeCollector()
    private var cachedVolumes: [DiskVolumeInfo] = []
    private var lastVolumeCheckTime: TimeInterval = 0

    private var cachedSmart: DiskSMARTMetrics? = nil
    private var lastSmartCheckTime: TimeInterval = 0

    /// 当异步 APFS 可清除空间查询完成并更新缓存时触发，便于上层立刻回推 UI
    var onVolumeCapacityUpdated: (() -> Void)? {
        get { volumeCollector.onImportantCapacityUpdated }
        set { volumeCollector.onImportantCapacityUpdated = newValue }
    }

    // getifaddrs 的 if_data 字节计数每 4 GiB 回绕。批量读取 IFMIB 的 64 位计数，按接口名关联地址。
    private static func linkCounters() -> [String: if_data64] {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFALLDATA, 0, IFDATA_GENERAL]
        let stride = MemoryLayout<ifmibdata>.stride
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0, size.isMultiple(of: stride) else { return [:] }
        var data = [ifmibdata](repeating: ifmibdata(), count: size / stride)
        guard sysctl(&mib, 6, &data, &size, nil, 0) == 0 else { return [:] }
        return linkCounters(from: data.prefix(size / stride))
    }

    static func linkCounters(from records: ArraySlice<ifmibdata>) -> [String: if_data64] {
        var result: [String: if_data64] = [:]
        for record in records {
            let name = withUnsafeBytes(of: record.ifmd_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !name.isEmpty { result[name] = record.ifmd_data }
        }
        return result
    }

    func collectNetwork() -> NetworkMetrics {
        let now = Date().timeIntervalSinceReferenceDate
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return NetworkMetrics()
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ipv4Map: [String: String] = [:]
        var ipv6Map: [String: String] = [:]
        let counters = Self.linkCounters()
        var dataMap: [String: Link] = [:]

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let addr = cursor {
            let name = String(cString: addr.pointee.ifa_name)
            let flags = Int32(addr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if !isLoopback, let sa = addr.pointee.ifa_addr {
                let family = sa.pointee.sa_family
                if family == UInt8(AF_INET) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        ipv4Map[name] = String(cString: host)
                    }
                } else if family == UInt8(AF_INET6) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let s = String(cString: host)
                        // 优先保存非 link-local 的 IPv6，若无则兜底保留
                        if ipv6Map[name] == nil || !s.hasPrefix("fe80:") {
                            ipv6Map[name] = s.components(separatedBy: "%").first ?? s
                        }
                    }
                } else if family == UInt8(AF_LINK), let rawData = addr.pointee.ifa_data {
                    let index = UnsafeRawPointer(sa).assumingMemoryBound(to: sockaddr_dl.self).pointee.sdl_index
                    dataMap[name] = Link(index: index, isUp: isUp, full: counters[name],
                                         basic: rawData.assumingMemoryBound(to: if_data.self).pointee)
                }
            }
            cursor = addr.pointee.ifa_next
        }

        let dt = prevNetTimestamp > 0 ? max(0.1, now - prevNetTimestamp) : 1.0
        var totalDownRate = 0.0
        var totalUpRate = 0.0
        var totalPktsInRate = 0.0
        var totalPktsOutRate = 0.0
        var totalDownCum: UInt64 = 0
        var totalUpCum: UInt64 = 0
        var completeTotals = true
        var interfaces: [NetworkInterfaceStats] = []

        for (name, stats) in dataMap {
            guard name.hasPrefix("en") || name.hasPrefix("utun") || name.hasPrefix("bridge") || name.hasPrefix("awdl") else {
                continue
            }
            let ip = ipv4Map[name] ?? "--"
            let ip6 = ipv6Map[name] ?? "--"
            var downRate = 0.0
            var upRate = 0.0
            var pktsInRate = 0.0
            var pktsOutRate = 0.0
            // 64 位读数不可用时仅保留短间隔速率。切换计数来源或接口重建后重新建立基线。
            if prevNetTimestamp > 0, let prev = previousLinks[name], prev.index == stats.index,
               (prev.full == nil) == (stats.full == nil) {
                if stats.down >= prev.down { downRate = Double(stats.down - prev.down) / dt }
                if stats.up >= prev.up { upRate = Double(stats.up - prev.up) / dt }
                if stats.pktsIn >= prev.pktsIn { pktsInRate = Double(stats.pktsIn - prev.pktsIn) / dt }
                if stats.pktsOut >= prev.pktsOut { pktsOutRate = Double(stats.pktsOut - prev.pktsOut) / dt }
            }
            if name.hasPrefix("en") {
                totalDownRate += downRate
                totalUpRate += upRate
                totalPktsInRate += pktsInRate
                totalPktsOutRate += pktsOutRate
                totalDownCum += stats.down
                totalUpCum += stats.up
                if stats.full == nil { completeTotals = false }
            }

            if stats.isUp && (ip != "--" || stats.down > 0 || stats.up > 0) {
                interfaces.append(NetworkInterfaceStats(
                    name: name,
                    displayName: Self.friendlyInterfaceName(name),
                    ipv4: ip,
                    ipv6: ip6,
                    mtu: stats.basic.ifi_mtu,
                    linkSpeedMbps: (stats.full?.ifi_baudrate ?? UInt64(stats.basic.ifi_baudrate)) / 1_000_000,
                    downBytesPerSec: downRate,
                    upBytesPerSec: upRate,
                    packetsInPerSec: pktsInRate,
                    packetsOutPerSec: pktsOutRate,
                    totalDownBytes: stats.full?.ifi_ibytes,
                    totalUpBytes: stats.full?.ifi_obytes,
                    isUp: stats.isUp
                ))
            }
        }
        previousLinks = dataMap
        prevNetTimestamp = now

        interfaces.sort { a, b in
            if (a.ipv4 != "--") != (b.ipv4 != "--") { return a.ipv4 != "--" }
            return (a.downBytesPerSec + a.upBytesPerSec) > (b.downBytesPerSec + b.upBytesPerSec)
        }

        let primary = interfaces.first(where: { $0.name.hasPrefix("en") && $0.ipv4 != "--" }) ?? interfaces.first
        return NetworkMetrics(
            downBytesPerSec: totalDownRate,
            upBytesPerSec: totalUpRate,
            packetsInPerSec: totalPktsInRate,
            packetsOutPerSec: totalPktsOutRate,
            totalDownBytes: completeTotals ? totalDownCum : nil,
            totalUpBytes: completeTotals ? totalUpCum : nil,
            primaryInterfaceName: primary?.name ?? "en0",
            primaryInterface: primary?.displayName ?? "en0",
            primaryIPv4: primary?.ipv4 ?? "--",
            primaryIPv6: primary?.ipv6 ?? "--",
            interfaces: interfaces
        )
    }

    func collectDisk(refreshDetails: Bool = true) -> DiskMetrics {
        let now = Date().timeIntervalSinceReferenceDate
        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var totalReadOps: UInt64 = 0
        var totalWriteOps: UInt64 = 0
        var totalReadTimeNs: UInt64 = 0
        var totalWriteTimeNs: UInt64 = 0

        if let matching = IOServiceMatching("IOBlockStorageDriver") {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    // 仅读取 Statistics 单个属性，避免全量序列化整个驱动属性树
                    if let statsObj = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                       let stats = statsObj as? [String: Any] {
                        func u64(_ key: String) -> UInt64 {
                            if let v = stats[key] as? UInt64 { return v }
                            if let n = stats[key] as? NSNumber { return n.uint64Value }
                            return 0
                        }
                        totalRead += u64("Bytes (Read)")
                        totalWrite += u64("Bytes (Write)")
                        totalReadOps += u64("Operations (Read)")
                        totalWriteOps += u64("Operations (Write)")
                        totalReadTimeNs += u64("Total Time (Read)")
                        totalWriteTimeNs += u64("Total Time (Write)")
                    }
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }
            }
        }

        let dt = prevDiskTimestamp > 0 ? max(0.1, now - prevDiskTimestamp) : 1.0
        var readRate = 0.0
        var writeRate = 0.0
        var readIOPS = 0.0
        var writeIOPS = 0.0
        var avgLatencyMs = 0.0
        if prevDiskTimestamp > 0 {
            if totalRead >= prevDiskRead { readRate = Double(totalRead - prevDiskRead) / dt }
            if totalWrite >= prevDiskWrite { writeRate = Double(totalWrite - prevDiskWrite) / dt }
            let dROps = totalReadOps >= prevDiskReadOps ? (totalReadOps - prevDiskReadOps) : 0
            let dWOps = totalWriteOps >= prevDiskWriteOps ? (totalWriteOps - prevDiskWriteOps) : 0
            readIOPS = Double(dROps) / dt
            writeIOPS = Double(dWOps) / dt
            let dOps = dROps + dWOps
            if dOps > 0 {
                let dRTime = totalReadTimeNs >= prevDiskReadTimeNs ? (totalReadTimeNs - prevDiskReadTimeNs) : 0
                let dWTime = totalWriteTimeNs >= prevDiskWriteTimeNs ? (totalWriteTimeNs - prevDiskWriteTimeNs) : 0
                avgLatencyMs = (Double(dRTime + dWTime) / Double(dOps)) / 1_000_000.0
            }
        }
        prevDiskRead = totalRead
        prevDiskWrite = totalWrite
        prevDiskReadOps = totalReadOps
        prevDiskWriteOps = totalWriteOps
        prevDiskReadTimeNs = totalReadTimeNs
        prevDiskWriteTimeNs = totalWriteTimeNs
        prevDiskTimestamp = now

        // 后台历史只用读写速率和 IOPS，避免触发挂载卷遍历和 APFS 可清除空间查询。
        if refreshDetails && (lastVolumeCheckTime == 0 || (now - lastVolumeCheckTime) >= 5.0) {
            cachedVolumes = volumeCollector.collectVolumes(now: now)
            lastVolumeCheckTime = now
        }
        let rootVolume = cachedVolumes.first(where: \.isRootVolume) ?? cachedVolumes.first

        // NVMe SMART 每 120 秒刷新一次
        if refreshDetails && (lastSmartCheckTime == 0 || (now - lastSmartCheckTime) >= 120.0) {
            cachedSmart = readNVMeSMART()
            lastSmartCheckTime = now
        }

        return DiskMetrics(
            readBytesPerSec: readRate,
            writeBytesPerSec: writeRate,
            readIOPS: readIOPS,
            writeIOPS: writeIOPS,
            avgLatencyMs: avgLatencyMs,
            totalReadBytes: totalRead,
            totalWriteBytes: totalWrite,
            totalReadOps: totalReadOps,
            totalWriteOps: totalWriteOps,
            volumeName: rootVolume?.name ?? "Macintosh HD",
            fileSystemType: rootVolume?.fileSystemType ?? "APFS",
            totalSpaceBytes: rootVolume?.totalBytes ?? 0,
            availableSpaceBytes: rootVolume?.availableBytes ?? 0,
            purgeableSpaceBytes: rootVolume?.purgeableBytes ?? 0,
            usedSpaceBytes: rootVolume?.usedBytes ?? 0,
            volumes: cachedVolumes,
            smartStatus: cachedSmart?.modelName ?? "",
            smartTemperatureC: cachedSmart?.temperatureC,
            smartPercentageUsed: cachedSmart?.percentageUsed,
            smartPowerOnHours: cachedSmart?.powerOnHours.map { Int(clamping: $0) },
            smart: cachedSmart
        )
    }

    /// 立即刷新一次多卷快照（外接卷推出、删除/清空废纸篓或打开浮窗/存储空间页时调用）
    func refreshVolumesNow(forceImportant: Bool = true) -> [DiskVolumeInfo] {
        let now = Date().timeIntervalSinceReferenceDate
        let fresh = volumeCollector.collectVolumes(now: now, forceRefreshImportant: forceImportant)
        cachedVolumes = fresh
        lastVolumeCheckTime = now
        return fresh
    }

    /// 异步 APFS 可清除空间回填后重新拼装一次卷快照（不再强制触发新一轮异步查询）
    func recollectVolumesFromCache() -> [DiskVolumeInfo] {
        let now = Date().timeIntervalSinceReferenceDate
        let fresh = volumeCollector.collectVolumes(now: now, forceRefreshImportant: false)
        cachedVolumes = fresh
        lastVolumeCheckTime = now
        return fresh
    }

    private func readNVMeSMART() -> DiskSMARTMetrics? {
        var raw = TarsierNVMeSMARTResult()
        if tarsier_read_primary_nvme_smart(&raw), let parsed = NVMeSMARTParser.parse(raw) {
            return parsed
        }
        return readLegacyIORegistryNVMeSMART()
    }

    /// 兜底：部分旧款/非标准 NVMe 驱动仅在 IONVMeController 属性字典里暴露 SMART Data
    private func readLegacyIORegistryNVMeSMART() -> DiskSMARTMetrics? {
        var status = ""
        var tempC: Double? = nil
        var pctUsed: Int? = nil
        var hours: UInt64? = nil

        if let matching = IOServiceMatching("IONVMeController") {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                let service = IOIteratorNext(iterator)
                if service != 0 {
                    defer { IOObjectRelease(service) }
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let dict = propsRef?.takeRetainedValue() as? [String: Any] {
                        if let model = dict["Model Number"] as? String {
                            status = model.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if let smart = dict["SMART Data"] as? [String: Any] {
                            if let t = smart["TEMPERATURE"] as? Int { tempC = Double(t) }
                            if let p = smart["PERCENTAGE_USED"] as? Int { pctUsed = p }
                            if let h = smart["POWER_ON_HOURS_0"] as? Int, h >= 0 { hours = UInt64(h) }
                        }
                    }
                }
            }
        }
        guard !status.isEmpty || tempC != nil || pctUsed != nil || hours != nil else {
            return nil
        }
        return DiskSMARTMetrics(
            modelName: status,
            temperatureC: tempC,
            percentageUsed: pctUsed,
            powerOnHours: hours
        )
    }

    private static func friendlyInterfaceName(_ name: String) -> String {
        switch name {
        case "en0": return "Wi-Fi (en0)"
        case "en1": return "Ethernet / TB (en1)"
        default:
            if name.hasPrefix("utun") { return "VPN (\(name))" }
            if name.hasPrefix("bridge") { return "桥接 (\(name))" }
            return name
        }
    }
}
