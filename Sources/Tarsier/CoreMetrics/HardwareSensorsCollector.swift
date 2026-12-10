import Foundation
import IOKit
import IOKit.ps

struct ThermalMetrics: Sendable {
    var cpuTemperatureC: Double? = nil
    var gpuTemperatureC: Double? = nil
    var nandTemperatureC: Double? = nil
    var batteryTemperatureC: Double? = nil
}

final class HardwareSensorsCollector {
    // MARK: - HID Dynamic Loading (Fallback)

    private typealias IOHIDEventSystemClientCreateFunc = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias IOHIDEventSystemClientSetMatchingFunc = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias IOHIDEventSystemClientCopyServicesFunc = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias IOHIDServiceClientCopyPropertyFunc = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias IOHIDServiceClientCopyEventFunc = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias IOHIDEventGetFloatValueFunc = @convention(c) (AnyObject, Int32) -> Double

    private var iokitHandle: UnsafeMutableRawPointer?
    private var hidClient: AnyObject?
    private var hidCopyServices: IOHIDEventSystemClientCopyServicesFunc?
    private var hidCopyProperty: IOHIDServiceClientCopyPropertyFunc?
    private var hidCopyEvent: IOHIDServiceClientCopyEventFunc?
    private var hidGetFloat: IOHIDEventGetFloatValueFunc?
    private var hidInitialized = false
    private var hidSensorsCached = false
    private var hidCPUSensors: [AnyObject] = []
    private var hidSOCSensors: [AnyObject] = []
    private var hidGPUSensors: [AnyObject] = []
    private var hidNANDSensors: [AnyObject] = []
    private var hidBatterySensors: [AnyObject] = []

    // MARK: - GPU Model Cache

    private var cachedGPUModelName: String? = nil
    private var cachedGPUCoreCount: Int? = nil

    // MARK: - Desktop Mac No-Battery Cache

    private var lastNoBatteryCheckTime: TimeInterval = 0
    private var confirmedNoBattery: Bool = false

    // MARK: - AppleSMC Persistent Connection (Primary)

    private var smcConn: io_connect_t = 0
    private var smcInitialized = false
    private var smcKeyCacheInitialized = false
    private var activeCPUKeys: [(key: UInt32, size: UInt32, type: String)] = []
    private var activeGPUKeys: [(key: UInt32, size: UInt32, type: String)] = []
    private var activeNANDKeys: [(key: UInt32, size: UInt32, type: String)] = []
    private var activeBatteryKeys: [(key: UInt32, size: UInt32, type: String)] = []

    // MARK: - Cached Official macOS Battery Health (system_profiler)

    private let healthLock = NSLock()
    private var cachedOfficialMaxCapacity: Int? = nil
    private var cachedOfficialCondition: BatteryCondition? = nil
    private var lastHealthFetchTime: TimeInterval = 0
    private var isFetchingOfficialHealth: Bool = false

    deinit {
        if smcConn != 0 {
            IOServiceClose(smcConn)
            smcConn = 0
        }
        hidCPUSensors.removeAll()
        hidSOCSensors.removeAll()
        hidGPUSensors.removeAll()
        hidNANDSensors.removeAll()
        hidBatterySensors.removeAll()
        hidClient = nil
        if let iokitHandle {
            dlclose(iokitHandle)
        }
    }

    // MARK: - Temperatures (AppleSMC Primary + HID Fallback)

    func collectTemperatures() -> ThermalMetrics {
        var result = collectSMCTemperatures()

        let needCPU = (result.cpuTemperatureC == nil)
        let needGPU = (result.gpuTemperatureC == nil)
        let needNAND = (result.nandTemperatureC == nil)
        let needBat = (result.batteryTemperatureC == nil)

        // 仅当某项指标在 SMC 中未采集到时，再从已缓存的 HID 传感器兜底读取
        if needCPU || needGPU || needNAND || needBat {
            let hid = collectHIDTemperatures(
                needCPU: needCPU,
                needGPU: needGPU,
                needNAND: needNAND,
                needBattery: needBat
            )
            if needCPU { result.cpuTemperatureC = hid.cpuTemperatureC }
            if needGPU { result.gpuTemperatureC = hid.gpuTemperatureC }
            if needNAND { result.nandTemperatureC = hid.nandTemperatureC }
            if needBat { result.batteryTemperatureC = hid.batteryTemperatureC }
        }
        return result
    }

    // Exact 80-byte C ABI layout matching Apple's SMCKeyData_t
    private struct SMCKeyData {
        var key: UInt32 = 0                  // 0..4
        var versMajor: UInt8 = 0             // 4
        var versMinor: UInt8 = 0             // 5
        var versBuild: UInt8 = 0             // 6
        var versReserved: UInt8 = 0          // 7
        var versRelease: UInt16 = 0          // 8..10
        var padVers: UInt16 = 0              // 10..12
        var pLimitVersion: UInt16 = 0        // 12..14
        var pLimitLength: UInt16 = 0         // 14..16
        var cpuPLimit: UInt32 = 0            // 16..20
        var gpuPLimit: UInt32 = 0            // 20..24
        var memPLimit: UInt32 = 0            // 24..28
        var dataSize: UInt32 = 0             // 28..32
        var dataType: UInt32 = 0             // 32..36
        var dataAttributes: UInt8 = 0        // 36
        var padInfo1: UInt8 = 0              // 37
        var padInfo2: UInt8 = 0              // 38
        var padInfo3: UInt8 = 0              // 39
        var result: UInt8 = 0                // 40
        var status: UInt8 = 0                // 41
        var data8: UInt8 = 0                 // 42
        var padData: UInt8 = 0               // 43
        var data32: UInt32 = 0               // 44..48
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )                                    // 48..80
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var res: UInt32 = 0
        for b in s.utf8.prefix(4) { res = (res << 8) | UInt32(b) }
        return res
    }

    private static func fourCCStr(_ v: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xff),
            UInt8((v >> 16) & 0xff),
            UInt8((v >> 8) & 0xff),
            UInt8(v & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private func ensureSMCConnection() {
        guard !smcInitialized else { return }
        smcInitialized = true

        guard let matching = IOServiceMatching("AppleSMC") else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        if IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS {
            smcConn = conn
        }
    }

    private func callSMC(_ input: SMCKeyData) -> SMCKeyData? {
        guard smcConn != 0 else { return nil }
        var inp = input
        var out = SMCKeyData()
        let inSize = MemoryLayout<SMCKeyData>.stride
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(smcConn, 2, &inp, inSize, &out, &outSize)
        guard kr == KERN_SUCCESS, out.result == 0 else { return nil }
        return out
    }

    private func probeSMCKey(_ keyStr: String) -> (key: UInt32, size: UInt32, type: String)? {
        let code = Self.fourCC(keyStr)
        var inp = SMCKeyData()
        inp.key = code
        inp.data8 = 9 // kSMCGetKeyInfo
        guard let info = callSMC(inp), info.dataSize > 0 else { return nil }
        let typeStr = Self.fourCCStr(info.dataType)
        guard typeStr == "flt " || typeStr == "sp78" else { return nil }
        // 验证可读且返回合理温度范围
        guard readSMCKeyValue(key: code, size: info.dataSize, type: typeStr) != nil else { return nil }
        return (code, info.dataSize, typeStr)
    }

    private func readSMCKeyValue(key: UInt32, size: UInt32, type: String) -> Double? {
        var inp = SMCKeyData()
        inp.key = key
        inp.dataSize = size
        inp.data8 = 5 // kSMCReadKey
        guard let out = callSMC(inp) else { return nil }

        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(size))) }
        let temp: Double?
        if type == "flt " && bytes.count >= 4 {
            let f = bytes.withUnsafeBytes { $0.load(as: Float.self) }
            temp = Double(f)
        } else if type == "sp78" && bytes.count >= 2 {
            let raw = (Int16(bytes[0]) << 8) | Int16(bytes[1])
            temp = Double(raw) / 256.0
        } else {
            temp = nil
        }

        if let t = temp, t.isFinite, t > 5.0, t < 130.0 {
            return t
        }
        return nil
    }

    private func ensureSMCKeyCache() {
        guard !smcKeyCacheInitialized else { return }
        smcKeyCacheInitialized = true
        guard smcConn != 0 else { return }

        // CPU 核心温度传感器（兼容 M1 / M1 Pro / M1 Max / M1 Ultra / M2 / M3 / M4 及 Intel Mac）
        let cpuCandidates = [
            // Apple Silicon Performance & Efficiency Core 实时核心温度
            "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
            "Tp0f", "Tp0j", "Tp1h", "Tp1t", "Tp1p", "Tp1l",
            "Te01", "Te05", "Te09", "Te0H", "Te0L", "Te0P", "Te0S",
            "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
            "Tc0a", "Tc0b",
            // Intel Mac
            "TC0P", "TC0D", "TC0E", "TC0F", "TC0H", "TC0c"
        ]
        let gpuCandidates = [
            "Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j",
            "Tg1b", "Tg1d", "Tg1U", "Tg1k",
            "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A",
            "TG0P", "TG0D"
        ]
        let nandCandidates = [
            "TH0a", "TH0b", "TH0x", "TH0A", "TH0B", "TH0C", "TH1a", "TH1b"
        ]
        let batteryCandidates = [
            "TB0T", "TB1T", "TB2T"
        ]

        activeCPUKeys = cpuCandidates.compactMap { probeSMCKey($0) }
        activeGPUKeys = gpuCandidates.compactMap { probeSMCKey($0) }
        activeNANDKeys = nandCandidates.compactMap { probeSMCKey($0) }
        activeBatteryKeys = batteryCandidates.compactMap { probeSMCKey($0) }
    }

    private func collectSMCTemperatures() -> ThermalMetrics {
        ensureSMCConnection()
        guard smcConn != 0 else { return ThermalMetrics() }
        ensureSMCKeyCache()

        func avg(for keys: [(key: UInt32, size: UInt32, type: String)]) -> Double? {
            let vals = keys.compactMap { readSMCKeyValue(key: $0.key, size: $0.size, type: $0.type) }
            guard !vals.isEmpty else { return nil }
            return vals.reduce(0, +) / Double(vals.count)
        }

        return ThermalMetrics(
            cpuTemperatureC: avg(for: activeCPUKeys),
            gpuTemperatureC: avg(for: activeGPUKeys),
            nandTemperatureC: avg(for: activeNANDKeys),
            batteryTemperatureC: avg(for: activeBatteryKeys)
        )
    }

    // MARK: - IOHIDEventSystemClient Fallback

    private func ensureHIDClient() {
        guard !hidInitialized else { return }
        hidInitialized = true

        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return }
        iokitHandle = handle

        guard let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let setMatchSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let copyServicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyPropSym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let copyEventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let getFloatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
            return
        }

        let create = unsafeBitCast(createSym, to: IOHIDEventSystemClientCreateFunc.self)
        let setMatching = unsafeBitCast(setMatchSym, to: IOHIDEventSystemClientSetMatchingFunc.self)
        self.hidCopyServices = unsafeBitCast(copyServicesSym, to: IOHIDEventSystemClientCopyServicesFunc.self)
        self.hidCopyProperty = unsafeBitCast(copyPropSym, to: IOHIDServiceClientCopyPropertyFunc.self)
        self.hidCopyEvent = unsafeBitCast(copyEventSym, to: IOHIDServiceClientCopyEventFunc.self)
        self.hidGetFloat = unsafeBitCast(getFloatSym, to: IOHIDEventGetFloatValueFunc.self)

        if let client = create(kCFAllocatorDefault)?.takeRetainedValue() {
            let matching: [String: Any] = [
                "PrimaryUsagePage": 0xff00,
                "PrimaryUsage": 5
            ]
            _ = setMatching(client, matching as CFDictionary)
            self.hidClient = client
        }
    }

    private func ensureHIDSensorsCached() {
        guard !hidSensorsCached else { return }
        hidSensorsCached = true

        ensureHIDClient()
        guard let client = hidClient,
              let copyServices = hidCopyServices,
              let copyProperty = hidCopyProperty else {
            return
        }

        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else {
            return
        }

        for svc in services {
            guard let name = copyProperty(svc, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            let lower = name.lowercased()
            if lower.contains("battery") {
                hidBatterySensors.append(svc)
                continue
            }
            if lower.contains("tcal") || lower.contains("tdev") || lower.contains("charger")
                || lower.contains("palm") || lower.contains("airflow") {
                continue
            }

            if lower.contains("pacc mtr temp") || lower.contains("eacc mtr temp") || lower.contains("tdie") || lower.contains("cpu") {
                hidCPUSensors.append(svc)
            } else if lower.contains("gpu mtr temp") || lower.contains("gpu") || (lower.contains("pmu tp") && lower.hasSuffix("g")) {
                hidGPUSensors.append(svc)
            } else if lower.contains("soc mtr temp") || (lower.contains("pmu tp") && lower.hasSuffix("s")) {
                hidSOCSensors.append(svc)
            } else if lower.contains("nand") {
                hidNANDSensors.append(svc)
            }
        }
    }

    private func collectHIDTemperatures(
        needCPU: Bool,
        needGPU: Bool,
        needNAND: Bool,
        needBattery: Bool
    ) -> ThermalMetrics {
        ensureHIDSensorsCached()
        guard let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloat else {
            return ThermalMetrics()
        }

        let kIOHIDEventTypeTemperature: Int64 = 15
        let kIOHIDEventFieldTemperatureLevel: Int32 = 15 << 16

        func readAverage(from sensors: [AnyObject]) -> Double? {
            guard !sensors.isEmpty else { return nil }
            var sum = 0.0
            var count = 0
            for svc in sensors {
                guard let event = copyEvent(svc, kIOHIDEventTypeTemperature, 0, 0)?.takeRetainedValue() else { continue }
                let val = getFloat(event, kIOHIDEventFieldTemperatureLevel)
                if val.isFinite, val > 5.0, val < 130.0 {
                    sum += val
                    count += 1
                }
            }
            return count > 0 ? sum / Double(count) : nil
        }

        let cpuTemp: Double? = needCPU ? (readAverage(from: hidCPUSensors) ?? readAverage(from: hidSOCSensors)) : nil
        let gpuTemp: Double? = needGPU ? readAverage(from: hidGPUSensors) : nil
        let nandTemp: Double? = needNAND ? readAverage(from: hidNANDSensors) : nil
        let batTemp: Double? = needBattery ? readAverage(from: hidBatterySensors) : nil

        return ThermalMetrics(
            cpuTemperatureC: cpuTemp,
            gpuTemperatureC: gpuTemp,
            nandTemperatureC: nandTemp,
            batteryTemperatureC: batTemp
        )
    }

    // MARK: - GPU

    func collectGPU() -> GPUMetrics {
        var metrics = GPUMetrics()
        if let cachedModel = cachedGPUModelName {
            metrics.modelName = cachedModel
        }
        if let cachedCores = cachedGPUCoreCount {
            metrics.coreCount = cachedCores
        }
        guard let matching = IOServiceMatching("IOAccelerator") else { return metrics }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return metrics
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            // 仅首次读取并缓存 GPU 型号名称与核心数
            if cachedGPUModelName == nil,
               let modelObj = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let model = modelObj as? String {
                    cachedGPUModelName = model
                    metrics.modelName = model
                } else if let modelData = modelObj as? Data,
                          let str = String(data: modelData, encoding: .utf8) {
                    let clean = str.trimmingCharacters(in: CharacterSet.controlCharacters.union(.whitespaces))
                    cachedGPUModelName = clean
                    metrics.modelName = clean
                }
            }
            if cachedGPUCoreCount == nil,
               let coreObj = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let num = coreObj as? NSNumber, num.intValue > 0 {
                cachedGPUCoreCount = num.intValue
                metrics.coreCount = num.intValue
            }

            // 只拉取单个 PerformanceStatistics 属性，避免序列化整个 IOAccelerator 字典树
            if let perfObj = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let perf = perfObj as? [String: Any] {
                let devUtil = (perf["Device Utilization %"] as? NSNumber)?.doubleValue
                    ?? (perf["GPU Activity(%)"] as? NSNumber)?.doubleValue
                    ?? 0
                let rendUtil = (perf["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? devUtil
                let tilerUtil = (perf["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? 0
                let inUse = (perf["In use system memory"] as? NSNumber)?.uint64Value
                    ?? (perf["vramUsedBytes"] as? NSNumber)?.uint64Value ?? 0
                let alloc = (perf["Alloc system memory"] as? NSNumber)?.uint64Value ?? inUse

                metrics.utilizationPercent = max(metrics.utilizationPercent, min(100, devUtil))
                metrics.rendererPercent = max(metrics.rendererPercent, min(100, rendUtil))
                metrics.tilerPercent = max(metrics.tilerPercent, min(100, tilerUtil))
                metrics.inUseMemoryBytes = max(metrics.inUseMemoryBytes, inUse)
                metrics.allocMemoryBytes = max(metrics.allocMemoryBytes, alloc)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return metrics
    }

    // MARK: - Battery

    func collectBattery() -> BatteryMetrics {
        let now = Date().timeIntervalSinceReferenceDate
        if confirmedNoBattery && (now - lastNoBatteryCheckTime) < 60 {
            return BatteryMetrics()
        }

        var metrics = BatteryMetrics()

        var rawMaxCap: Double? = nil
        var nominalCap: Double? = nil
        var designCap: Double? = nil

        // 1. IOKit AppleSmartBattery（兼容旧版顶层键与新版 macOS 嵌套 BatteryData 字典）
        if let matching = IOServiceMatching("AppleSmartBattery") {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            if service != 0 {
                defer { IOObjectRelease(service) }
                var propsRef: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = propsRef?.takeRetainedValue() as? [String: Any] {
                    let batteryData = dict["BatteryData"] as? [String: Any]

                    if !dict.isEmpty {
                        metrics.isPresent = (dict["BatteryInstalled"] as? NSNumber)?.boolValue ?? true
                    }

                    let curCap = (dict["CurrentCapacity"] as? NSNumber)?.intValue
                        ?? (batteryData?["CurrentCapacity"] as? NSNumber)?.intValue ?? 0
                    let maxCap = (dict["MaxCapacity"] as? NSNumber)?.intValue
                        ?? (batteryData?["MaxCapacity"] as? NSNumber)?.intValue ?? 100
                    if maxCap > 0 {
                        metrics.percentage = min(100, max(0, Int(round(Double(curCap) / Double(maxCap) * 100.0))))
                    }

                    rawMaxCap = (dict["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["FullChargeCapacity"] as? NSNumber)?.doubleValue
                    nominalCap = (dict["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                    designCap = (dict["DesignCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["DesignCapacity"] as? NSNumber)?.doubleValue

                    metrics.cycleCount = (dict["CycleCount"] as? NSNumber)?.intValue
                        ?? (batteryData?["CycleCount"] as? NSNumber)?.intValue ?? 0
                    metrics.isCharging = (dict["IsCharging"] as? NSNumber)?.boolValue ?? false
                    metrics.isPluggedIn = (dict["ExternalConnected"] as? NSNumber)?.boolValue ?? false

                    let voltageMV = (dict["Voltage"] as? NSNumber)?.intValue ?? 0
                    let amperageMA = (dict["InstantAmperage"] as? NSNumber)?.intValue
                        ?? (dict["Amperage"] as? NSNumber)?.intValue ?? 0
                    metrics.voltageMV = voltageMV
                    metrics.amperageMA = amperageMA
                    metrics.powerWatts = (Double(voltageMV) * Double(amperageMA)) / 1_000_000.0

                    if let rawTemp = (dict["Temperature"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["Temperature"] as? NSNumber)?.doubleValue,
                       rawTemp > 0 {
                        metrics.temperatureC = rawTemp / 100.0
                    }

                    if let adapter = dict["AdapterDetails"] as? [String: Any],
                       let watts = (adapter["Watts"] as? NSNumber)?.intValue, watts > 0 {
                        metrics.adapterWatts = watts
                    }
                    if let timeRem = (dict["TimeRemaining"] as? NSNumber)?.intValue, timeRem > 0, timeRem < 6000 {
                        metrics.timeRemainingMinutes = timeRem
                    }
                }
            }
        }

        // 2. 新版 macOS 上 AppleSmartBatteryPack.BatteryData 包含精确电池温度与容量字段
        if metrics.temperatureC == nil || designCap == nil || rawMaxCap == nil {
            if let packMatching = IOServiceMatching("AppleSmartBatteryPack") {
                let packSvc = IOServiceGetMatchingService(kIOMainPortDefault, packMatching)
                if packSvc != 0 {
                    defer { IOObjectRelease(packSvc) }
                    var propsRef: Unmanaged<CFMutableDictionary>?
                    if IORegistryEntryCreateCFProperties(packSvc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let packDict = propsRef?.takeRetainedValue() as? [String: Any],
                       let bdata = packDict["BatteryData"] as? [String: Any] {
                        if metrics.temperatureC == nil,
                           let rawTemp = (bdata["Temperature"] as? NSNumber)?.doubleValue
                            ?? (bdata["VirtualTemperature"] as? NSNumber)?.doubleValue,
                           rawTemp > 0 {
                            metrics.temperatureC = rawTemp / 100.0
                        }
                        if rawMaxCap == nil {
                            rawMaxCap = (bdata["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                        }
                        if nominalCap == nil {
                            nominalCap = (bdata["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                        }
                        if designCap == nil {
                            designCap = (bdata["DesignCapacity"] as? NSNumber)?.doubleValue
                        }
                    }
                }
            }
        }

        if let d = designCap, d > 0 {
            metrics.designCapacityMAh = Int(round(d))
        }
        if let m = rawMaxCap, m > 0 {
            metrics.maxCapacityMAh = Int(round(m))
        }
        if let n = nominalCap, n > 0 {
            metrics.nominalCapacityMAh = Int(round(n))
        }

        // 3. 异步刷新 macOS 官方系统报告的电池最大容量 % 与健康状态（与“系统设置 -> 电池”完全一致）
        if metrics.isPresent {
            refreshOfficialBatteryHealthIfNeeded()
        }

        let (officialHealth, officialCond) = readCachedOfficialHealth()
        if let officialHealth {
            metrics.healthPercentage = officialHealth
        } else if let design = designCap, design > 0, let effectiveMax = nominalCap ?? rawMaxCap, effectiveMax > 0 {
            metrics.healthPercentage = min(100, max(1, Int(round((effectiveMax / design) * 100.0))))
        }

        if let officialCond {
            metrics.condition = officialCond
        } else if metrics.healthPercentage < 80 {
            metrics.condition = .serviceRecommended
        } else {
            metrics.condition = .normal
        }

        // 4. 用 IOPSCopyPowerSourcesInfo 补充校准剩余百分比与时间
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for src in sources {
                if let desc = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue() as? [String: Any] {
                    metrics.isPresent = true
                    if let pct = desc[kIOPSCurrentCapacityKey] as? Int {
                        metrics.percentage = pct
                    }
                    if let charging = desc[kIOPSIsChargingKey] as? Bool {
                        metrics.isCharging = charging
                    }
                    if let timeToEmpty = desc[kIOPSTimeToEmptyKey] as? Int, timeToEmpty > 0 {
                        metrics.timeRemainingMinutes = timeToEmpty
                    }
                }
            }
        }

        if !metrics.isPresent {
            confirmedNoBattery = true
            lastNoBatteryCheckTime = now
        } else {
            confirmedNoBattery = false
        }

        return metrics
    }

    private func readCachedOfficialHealth() -> (Int?, BatteryCondition?) {
        healthLock.lock()
        defer { healthLock.unlock() }
        return (cachedOfficialMaxCapacity, cachedOfficialCondition)
    }

    private func refreshOfficialBatteryHealthIfNeeded() {
        let now = Date().timeIntervalSinceReferenceDate
        healthLock.lock()
        let shouldFetch = !isFetchingOfficialHealth && (lastHealthFetchTime == 0 || (now - lastHealthFetchTime) > 1800)
        if shouldFetch {
            isFetchingOfficialHealth = true
        }
        healthLock.unlock()

        guard shouldFetch else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let fetched = Self.fetchOfficialBatteryHealthViaProfiler()
            self.healthLock.lock()
            if let pct = fetched.maxCapacityPercent {
                self.cachedOfficialMaxCapacity = pct
            }
            if let cond = fetched.condition {
                self.cachedOfficialCondition = cond
            }
            self.lastHealthFetchTime = Date().timeIntervalSinceReferenceDate
            self.isFetchingOfficialHealth = false
            self.healthLock.unlock()
        }
    }

    private static func fetchOfficialBatteryHealthViaProfiler() -> (maxCapacityPercent: Int?, condition: BatteryCondition?) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPPowerDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return (nil, nil)
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else {
            return (nil, nil)
        }

        for item in items {
            if let healthInfo = item["sppower_battery_health_info"] as? [String: Any] {
                var pct: Int? = nil
                if let capStr = healthInfo["sppower_battery_health_maximum_capacity"] as? String {
                    let digits = capStr.filter(\.isNumber)
                    if let v = Int(digits), v > 0, v <= 100 {
                        pct = v
                    }
                } else if let capNum = healthInfo["sppower_battery_health_maximum_capacity"] as? Int, capNum > 0, capNum <= 100 {
                    pct = capNum
                }

                var cond: BatteryCondition? = nil
                if let rawCond = healthInfo["sppower_battery_health"] as? String {
                    let lower = rawCond.lowercased()
                    if lower.contains("good") || lower.contains("normal") {
                        cond = .normal
                    } else if lower.contains("fair") {
                        cond = .fair
                    } else if lower.contains("check") || lower.contains("service") || lower.contains("poor") || lower.contains("replace") {
                        cond = .serviceRecommended
                    } else {
                        cond = .custom(rawCond)
                    }
                }
                return (pct, cond)
            }
        }
        return (nil, nil)
    }
}
