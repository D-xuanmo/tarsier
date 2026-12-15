import Foundation
import IOKit
import IOKit.ps
import TarsierFanCore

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
    private var hidEnclosureSensors: [AnyObject] = []
    private var hidAmbientSensors: [AnyObject] = []

    // MARK: - GPU Model Cache

    private var cachedGPUModelName: String? = nil
    private var cachedGPUCoreCount: Int? = nil

    // MARK: - Desktop Mac No-Battery Cache

    private var lastNoBatteryCheckTime: TimeInterval = 0
    private var confirmedNoBattery: Bool = false

    // MARK: - AppleSMC Persistent Connection (Primary, Read-Only)

    private struct SMCKeySpec {
        let key: UInt32
        let size: UInt32
        let type: String
    }

    private struct SMCFanCache {
        let index: Int
        let rawName: String?
        let actualKey: SMCKeySpec
        let minKey: SMCKeySpec?
        let maxKey: SMCKeySpec?
        let targetKey: SMCKeySpec?
        let modeKey: SMCKeySpec?
    }

    private var smcConn: io_connect_t = 0
    private var smcInitialized = false
    private var smcKeyCacheInitialized = false
    private var activeCPUKeys: [SMCKeySpec] = []
    private var activeGPUKeys: [SMCKeySpec] = []
    private var activeSOCKeys: [SMCKeySpec] = []
    private var activeNANDKeys: [SMCKeySpec] = []
    private var activeBatteryKeys: [SMCKeySpec] = []
    private var activeEnclosureKeys: [SMCKeySpec] = []
    private var activeAmbientKeys: [SMCKeySpec] = []
    private var activeWirelessKeys: [SMCKeySpec] = []
    private var activeFans: [SMCFanCache] = []
    private var activeFanForceMaskKey: SMCKeySpec? = nil
    private var activeSystemPowerKey: SMCKeySpec? = nil
    private var activeDCInPowerKey: SMCKeySpec? = nil
    private var activeDCInVoltageKey: SMCKeySpec? = nil
    private var activeDCInCurrentKey: SMCKeySpec? = nil

    // MARK: - IOReport GPU Telemetry (Dynamic, Read-Only, No Root Required)

    private typealias IOReportCopyChannelsInGroupFunc = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias IOReportMergeChannelsFunc = @convention(c) (CFMutableDictionary, CFDictionary, CFTypeRef?) -> Void
    private typealias IOReportCreateSubscriptionFunc = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> UnsafeMutableRawPointer?
    private typealias IOReportCreateSamplesFunc = @convention(c) (UnsafeMutableRawPointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IOReportCreateSamplesDeltaFunc = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IOReportIterateBlock = @convention(block) (CFDictionary) -> Int32
    private typealias IOReportIterateFunc = @convention(c) (CFDictionary, IOReportIterateBlock) -> Void
    private typealias IOReportGetStringFunc = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias IOReportGetSimpleIntFunc = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias IOReportGetStateCountFunc = @convention(c) (CFDictionary) -> Int32
    private typealias IOReportGetStateNameFunc = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias IOReportGetStateResidencyFunc = @convention(c) (CFDictionary, Int32) -> Int64

    private var iorHandle: UnsafeMutableRawPointer?
    private var iorInitialized = false
    private var iorSubscription: UnsafeMutableRawPointer?
    private var iorSubbedChannels: CFMutableDictionary?
    private var iorCreateSamples: IOReportCreateSamplesFunc?
    private var iorCreateDelta: IOReportCreateSamplesDeltaFunc?
    private var iorIterate: IOReportIterateFunc?
    private var iorGetGroup: IOReportGetStringFunc?
    private var iorGetSubGroup: IOReportGetStringFunc?
    private var iorGetName: IOReportGetStringFunc?
    private var iorGetUnit: IOReportGetStringFunc?
    private var iorGetSimpleInt: IOReportGetSimpleIntFunc?
    private var iorGetStateCount: IOReportGetStateCountFunc?
    private var iorGetStateName: IOReportGetStateNameFunc?
    private var iorGetStateResidency: IOReportGetStateResidencyFunc?
    private var gpuFreqTableMHz: [Double] = []
    private var lastIOReportSample: CFDictionary?
    private var lastIOReportTime: TimeInterval = 0
    private var cachedGPUPowerWatts: Double? = nil
    private var cachedGPUFreqMHz: Double? = nil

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
        hidEnclosureSensors.removeAll()
        hidAmbientSensors.removeAll()
        hidClient = nil
        lastIOReportSample = nil
        iorSubbedChannels = nil
        if let sub = iorSubscription {
            Unmanaged<AnyObject>.fromOpaque(sub).release()
            iorSubscription = nil
        }
        if let iorHandle {
            dlclose(iorHandle)
        }
        if let iokitHandle {
            dlclose(iokitHandle)
        }
    }

    // MARK: - Thermal, Fans & Power Sensors (AppleSMC Primary + HID Fallback, Read-Only)

    enum ThermalScope: Equatable {
        case full
        case menuBar(cpu: Bool, fans: Bool, power: Bool = false)

        var includesCPU: Bool {
            if case let .menuBar(cpu, _, _) = self { return cpu }
            return true
        }
    }

    func collectTemperatures(scope: ThermalScope = .full) -> ThermalMetrics {
        var result = collectSMCSensors(scope: scope)
        result.thermalPressure = SystemThermalPressure(processInfoState: ProcessInfo.processInfo.thermalState)
        result.hasSMCConnection = (smcConn != 0)

        let full = scope == .full
        let needCPU = scope.includesCPU && result.cpuTemperatureC == nil
        let needGPU = full && result.gpuTemperatureC == nil
        let needSOC = full && result.socTemperatureC == nil
        let needNAND = full && result.nandTemperatureC == nil
        let needBat = full && result.batteryTemperatureC == nil
        let needEnc = full && result.enclosureTemperatureC == nil
        let needAmb = full && result.ambientTemperatureC == nil

        // 仅当某项温度在 SMC 中未采集到时，从已缓存的 HID 传感器兜底读取
        if needCPU || needGPU || needSOC || needNAND || needBat || needEnc || needAmb {
            let hid = collectHIDTemperatures(
                needCPU: needCPU,
                needGPU: needGPU,
                needSOC: needSOC,
                needNAND: needNAND,
                needBattery: needBat,
                needEnclosure: needEnc,
                needAmbient: needAmb
            )
            if needCPU, let v = hid.cpu {
                result.cpuTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "cpu", category: .cpu, nameZh: "CPU 核心", nameEn: "CPU Cores", temperatureC: v, source: "IOHID"
                ))
            }
            if needGPU, let v = hid.gpu {
                result.gpuTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "gpu", category: .gpu, nameZh: "GPU 核心", nameEn: "GPU Cores", temperatureC: v, source: "IOHID"
                ))
            }
            if needSOC, let v = hid.soc {
                result.socTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "soc", category: .soc, nameZh: "SoC / 主板", nameEn: "SoC / Board", temperatureC: v, source: "IOHID"
                ))
            }
            if needNAND, let v = hid.nand {
                result.nandTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "nand", category: .nand, nameZh: "SSD / NAND", nameEn: "SSD / NAND", temperatureC: v, source: "IOHID"
                ))
            }
            if needBat, let v = hid.battery {
                result.batteryTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "battery", category: .battery, nameZh: "电池模组", nameEn: "Battery Pack", temperatureC: v, source: "IOHID"
                ))
            }
            if needEnc, let v = hid.enclosure {
                result.enclosureTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "enclosure", category: .enclosure, nameZh: "机身 / 掌托", nameEn: "Palm Rest / Enclosure", temperatureC: v, source: "IOHID"
                ))
            }
            if needAmb, let v = hid.ambient {
                result.ambientTemperatureC = v
                result.temperatureSensors.append(TemperatureSensorItem(
                    id: "ambient", category: .ambient, nameZh: "进风 / 环境", nameEn: "Airflow / Ambient", temperatureC: v, source: "IOHID"
                ))
            }
        }

        // 统一按重要程度排序传感器列表
        let order: [String: Int] = [
            "cpu": 0, "gpu": 1, "soc": 2, "nand": 3, "battery": 4,
            "enclosure": 5, "ambient": 6, "wireless": 7
        ]
        result.temperatureSensors.sort { (order[$0.id] ?? 99) < (order[$1.id] ?? 99) }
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

    private func getSMCKeyInfo(_ keyStr: String) -> SMCKeySpec? {
        let code = Self.fourCC(keyStr)
        var inp = SMCKeyData()
        inp.key = code
        inp.data8 = 9 // kSMCGetKeyInfo
        guard let info = callSMC(inp), info.dataSize > 0, info.dataSize <= 32 else { return nil }
        return SMCKeySpec(key: code, size: info.dataSize, type: Self.fourCCStr(info.dataType))
    }

    private func readSMCRawBytes(_ spec: SMCKeySpec) -> [UInt8]? {
        var inp = SMCKeyData()
        inp.key = spec.key
        inp.dataSize = spec.size
        inp.data8 = 5 // kSMCReadKey
        guard let out = callSMC(inp) else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(spec.size))) }
    }

    private func decodeSMCNumeric(bytes: [UInt8], type: String) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let val = Double(Float(bitPattern: bits))
            return val.isFinite ? val : nil
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "fp88":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 256.0
        case "fp79":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 512.0
        case "fp6a":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 1024.0
        case "fp5b":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 2048.0
        case "fp4c":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 4096.0
        case "fpa6":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 64.0
        case "fpc4":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 16.0
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "sp87":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 128.0
        case "sp69":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 512.0
        case "sp5a":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 1024.0
        case "sp4b":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 2048.0
        case "sp3c":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 4096.0
        case "sp96":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 64.0
        case "spa5":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 32.0
        default:
            return nil
        }
    }

    private func readSMCNumeric(_ spec: SMCKeySpec, validRange: ClosedRange<Double>) -> Double? {
        guard let bytes = readSMCRawBytes(spec),
              let val = decodeSMCNumeric(bytes: bytes, type: spec.type),
              val.isFinite,
              validRange.contains(val) else {
            return nil
        }
        return val
    }

    private func probeSMCTemperatureKey(_ keyStr: String) -> SMCKeySpec? {
        guard let spec = getSMCKeyInfo(keyStr),
              spec.type == "flt " || spec.type == "sp78" else {
            return nil
        }
        guard readSMCNumeric(spec, validRange: 5.0...130.0) != nil else { return nil }
        return spec
    }

    private func probeSMCNumericKey(_ keyStr: String, validRange: ClosedRange<Double>) -> SMCKeySpec? {
        guard let spec = getSMCKeyInfo(keyStr) else { return nil }
        guard readSMCNumeric(spec, validRange: validRange) != nil else { return nil }
        return spec
    }

    private func readSMCFanLabel(index: Int) -> String? {
        guard let spec = getSMCKeyInfo("F\(index)ID"),
              let bytes = readSMCRawBytes(spec),
              bytes.count > 4 else {
            return nil
        }
        // Apple FanTypeDescStruct: bytes 4..<16 为 ASCII 风扇位置名称（如 Left side / Right side / Exhaust）
        let slice = bytes[4..<min(bytes.count, 16)]
        let filtered = slice.prefix { $0 != 0 }.filter { $0 >= 32 && $0 < 127 }
        guard !filtered.isEmpty,
              let name = String(bytes: filtered, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        return name
    }

    private func ensureSMCKeyCache() {
        guard !smcKeyCacheInitialized else { return }
        smcKeyCacheInitialized = true
        guard smcConn != 0 else { return }

        // 1. CPU 核心温度传感器（兼容 M1 / M2 / M3 / M4 全系列及 Intel Mac）
        let cpuCandidates = [
            "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
            "Tp0f", "Tp0j", "Tp1h", "Tp1t", "Tp1p", "Tp1l",
            "Te01", "Te05", "Te09", "Te0H", "Te0L", "Te0P", "Te0S",
            "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
            "Tc0a", "Tc0b",
            "TC0P", "TC0D", "TC0E", "TC0F", "TC0H", "TC0c"
        ]
        let gpuCandidates = [
            "Tg04", "Tg05", "Tg0C", "Tg0D", "Tg0K", "Tg0L", "Tg0S", "Tg0T", "Tg0f", "Tg0j",
            "Tg1b", "Tg1d", "Tg1U", "Tg1k",
            "Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A",
            "TG0P", "TG0D"
        ]
        let socCandidates = [
            "Tm0P", "TM0P", "TM0S", "Tm0p", "Tp0M", "TS0D", "TS0P"
        ]
        let nandCandidates = [
            "TH0a", "TH0b", "TH0x", "TH0A", "TH0B", "TH0C", "TH1a", "TH1b"
        ]
        let batteryCandidates = [
            "TB0T", "TB1T", "TB2T"
        ]
        let enclosureCandidates = [
            "Ts0P", "Ts1P", "Ts0S", "Ts1S", "Ts2S"
        ]
        let ambientCandidates = [
            "TA0P", "TA1P", "TaLP", "TaRF", "TaLC", "TaRC"
        ]
        let wirelessCandidates = [
            "TW0P", "Tw0P"
        ]

        activeCPUKeys = cpuCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeGPUKeys = gpuCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeSOCKeys = socCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeNANDKeys = nandCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeBatteryKeys = batteryCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeEnclosureKeys = enclosureCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeAmbientKeys = ambientCandidates.compactMap { probeSMCTemperatureKey($0) }
        activeWirelessKeys = wirelessCandidates.compactMap { probeSMCTemperatureKey($0) }

        // 2. 风扇探测（FNum + F%dAc / F%dMn / F%dMx / F%dTg / F%dMd / FS!  / F%dID）
        activeFanForceMaskKey = getSMCKeyInfo("FS! ")
        if let fnumSpec = getSMCKeyInfo("FNum"),
           let fnumVal = readSMCNumeric(fnumSpec, validRange: 0.0...8.0) {
            let count = min(8, max(0, Int(round(fnumVal))))
            var fans: [SMCFanCache] = []
            for idx in 0..<count {
                guard let actualSpec = probeSMCNumericKey("F\(idx)Ac", validRange: 0.0...15000.0) else {
                    continue
                }
                let minSpec = probeSMCNumericKey("F\(idx)Mn", validRange: 0.0...15000.0)
                let maxSpec = probeSMCNumericKey("F\(idx)Mx", validRange: 100.0...15000.0)
                let targetSpec = probeSMCNumericKey("F\(idx)Tg", validRange: 0.0...15000.0)
                let modeSpec = getSMCKeyInfo("F\(idx)Md")
                let label = readSMCFanLabel(index: idx)
                fans.append(SMCFanCache(
                    index: idx,
                    rawName: label,
                    actualKey: actualSpec,
                    minKey: minSpec,
                    maxKey: maxSpec,
                    targetKey: targetSpec,
                    modeKey: modeSpec
                ))
            }
            activeFans = fans
        }

        // 3. 整机功耗与直流电源输入传感器（只读）
        activeSystemPowerKey = ["PSTR", "PCTR", "PCPC"].compactMap {
            probeSMCNumericKey($0, validRange: 0.0...500.0)
        }.first
        activeDCInPowerKey = ["PDTR", "PD0R"].compactMap {
            probeSMCNumericKey($0, validRange: 0.0...500.0)
        }.first
        activeDCInVoltageKey = ["VD0R", "VP0R"].compactMap {
            probeSMCNumericKey($0, validRange: 0.5...60.0)
        }.first
        activeDCInCurrentKey = ["ID0R", "IP0R"].compactMap {
            probeSMCNumericKey($0, validRange: 0.0...30.0)
        }.first
    }

    private func collectSMCSensors(scope: ThermalScope) -> ThermalMetrics {
        ensureSMCConnection()
        guard smcConn != 0 else { return ThermalMetrics() }
        ensureSMCKeyCache()

        func avgTemp(for keys: [SMCKeySpec]) -> Double? {
            let vals = keys.compactMap { readSMCNumeric($0, validRange: 5.0...130.0) }
            guard !vals.isEmpty else { return nil }
            return vals.reduce(0, +) / Double(vals.count)
        }

        var metrics = ThermalMetrics()
        metrics.hasSMCConnection = true

        if case let .menuBar(cpu, fans, power) = scope {
            if cpu { metrics.cpuTemperatureC = avgTemp(for: activeCPUKeys) }
            if fans { metrics.fans = collectFans() }
            if power { collectPower(into: &metrics) }
            return metrics
        }

        metrics.cpuTemperatureC = avgTemp(for: activeCPUKeys)
        var gpuZones: [GPUThermalZone] = []
        gpuZones.reserveCapacity(activeGPUKeys.count)
        for spec in activeGPUKeys {
            if let v = readSMCNumeric(spec, validRange: 5.0...130.0) {
                gpuZones.append(GPUThermalZone(
                    id: Self.fourCCStr(spec.key),
                    index: gpuZones.count + 1,
                    temperatureC: v
                ))
            }
        }
        metrics.gpuZoneTemperatures = gpuZones
        metrics.gpuTemperatureC = gpuZones.isEmpty
            ? nil
            : gpuZones.reduce(0.0) { $0 + $1.temperatureC } / Double(gpuZones.count)
        metrics.socTemperatureC = avgTemp(for: activeSOCKeys)
        metrics.nandTemperatureC = avgTemp(for: activeNANDKeys)
        metrics.batteryTemperatureC = avgTemp(for: activeBatteryKeys)
        metrics.enclosureTemperatureC = avgTemp(for: activeEnclosureKeys)
        metrics.ambientTemperatureC = avgTemp(for: activeAmbientKeys)
        let wirelessTemp = avgTemp(for: activeWirelessKeys)

        var sensors: [TemperatureSensorItem] = []
        if let v = metrics.cpuTemperatureC {
            sensors.append(TemperatureSensorItem(id: "cpu", category: .cpu, nameZh: "CPU 核心", nameEn: "CPU Cores", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.gpuTemperatureC {
            sensors.append(TemperatureSensorItem(id: "gpu", category: .gpu, nameZh: "GPU 核心", nameEn: "GPU Cores", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.socTemperatureC {
            sensors.append(TemperatureSensorItem(id: "soc", category: .soc, nameZh: "SoC / 主板", nameEn: "SoC / Board", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.nandTemperatureC {
            sensors.append(TemperatureSensorItem(id: "nand", category: .nand, nameZh: "SSD / NAND", nameEn: "SSD / NAND", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.batteryTemperatureC {
            sensors.append(TemperatureSensorItem(id: "battery", category: .battery, nameZh: "电池模组", nameEn: "Battery Pack", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.enclosureTemperatureC {
            sensors.append(TemperatureSensorItem(id: "enclosure", category: .enclosure, nameZh: "机身 / 掌托", nameEn: "Palm Rest / Enclosure", temperatureC: v, source: "AppleSMC"))
        }
        if let v = metrics.ambientTemperatureC {
            sensors.append(TemperatureSensorItem(id: "ambient", category: .ambient, nameZh: "进风 / 环境", nameEn: "Airflow / Ambient", temperatureC: v, source: "AppleSMC"))
        }
        if let v = wirelessTemp {
            sensors.append(TemperatureSensorItem(id: "wireless", category: .other, nameZh: "无线网卡", nameEn: "Wireless Module", temperatureC: v, source: "AppleSMC"))
        }
        metrics.temperatureSensors = sensors
        metrics.fans = collectFans()

        // 读取整机功耗与直流输入
        collectPower(into: &metrics)

        return metrics
    }

    private func collectPower(into metrics: inout ThermalMetrics) {
        if let key = activeSystemPowerKey {
            metrics.systemPowerWatts = readSMCNumeric(key, validRange: 0.0...500.0)
        }
        if let key = activeDCInVoltageKey {
            metrics.dcInVoltageV = readSMCNumeric(key, validRange: 0.5...60.0)
        }
        if let key = activeDCInCurrentKey {
            metrics.dcInCurrentA = readSMCNumeric(key, validRange: 0.0...30.0)
        }
        if let key = activeDCInPowerKey {
            metrics.dcInPowerWatts = readSMCNumeric(key, validRange: 0.0...500.0)
        } else if let v = metrics.dcInVoltageV, let a = metrics.dcInCurrentA {
            metrics.dcInPowerWatts = v * a
        }
    }

    private func collectFans() -> [FanSensorMetrics] {
        guard !activeFans.isEmpty else { return [] }
        let forceMask = activeFanForceMaskKey.flatMap {
            readSMCNumeric($0, validRange: 0.0...65535.0)
        }
        return activeFans.compactMap { fan in
            guard let current = readSMCNumeric(fan.actualKey, validRange: 0.0...15000.0) else { return nil }
            let mode = fan.modeKey.flatMap { readSMCNumeric($0, validRange: 0.0...255.0) }
            let controlMode: FanSensorMetrics.ControlMode
            switch SMCFanWriter.manualMode(index: fan.index, mode: mode, mask: forceMask) {
            case true: controlMode = .manual
            case false: controlMode = .automatic
            case nil: controlMode = fan.modeKey == nil && activeFanForceMaskKey == nil ? .unavailable : .unknown
            }
            return FanSensorMetrics(
                index: fan.index,
                rawName: fan.rawName,
                currentRPM: current,
                minRPM: fan.minKey.flatMap { readSMCNumeric($0, validRange: 0.0...15000.0) },
                maxRPM: fan.maxKey.flatMap { readSMCNumeric($0, validRange: 100.0...15000.0) },
                targetRPM: fan.targetKey.flatMap { readSMCNumeric($0, validRange: 0.0...15000.0) },
                controlMode: controlMode
            )
        }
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
            if lower.contains("palm") || lower.contains("enclosure") || lower.contains("skin") {
                hidEnclosureSensors.append(svc)
                continue
            }
            if lower.contains("airflow") || lower.contains("ambient") {
                hidAmbientSensors.append(svc)
                continue
            }
            if lower.contains("tcal") || lower.contains("tdev") || lower.contains("charger") {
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
        needSOC: Bool,
        needNAND: Bool,
        needBattery: Bool,
        needEnclosure: Bool,
        needAmbient: Bool
    ) -> (cpu: Double?, gpu: Double?, soc: Double?, nand: Double?, battery: Double?, enclosure: Double?, ambient: Double?) {
        ensureHIDSensorsCached()
        guard let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloat else {
            return (nil, nil, nil, nil, nil, nil, nil)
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

        let socTemp: Double? = (needSOC || needCPU) ? readAverage(from: hidSOCSensors) : nil
        let cpuTemp: Double? = needCPU ? (readAverage(from: hidCPUSensors) ?? socTemp) : nil
        let gpuTemp: Double? = needGPU ? readAverage(from: hidGPUSensors) : nil
        let nandTemp: Double? = needNAND ? readAverage(from: hidNANDSensors) : nil
        let batTemp: Double? = needBattery ? readAverage(from: hidBatterySensors) : nil
        let encTemp: Double? = needEnclosure ? readAverage(from: hidEnclosureSensors) : nil
        let ambTemp: Double? = needAmbient ? readAverage(from: hidAmbientSensors) : nil

        return (cpuTemp, gpuTemp, needSOC ? socTemp : nil, nandTemp, batTemp, encTemp, ambTemp)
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
                let pbSize = (perf["Allocated PB Size"] as? NSNumber)?.uint64Value ?? 0
                let recCount = (perf["recoveryCount"] as? NSNumber)?.intValue ?? 0
                let splitCount = (perf["SplitSceneCount"] as? NSNumber)?.intValue ?? 0

                metrics.utilizationPercent = max(metrics.utilizationPercent, min(100, devUtil))
                metrics.rendererPercent = max(metrics.rendererPercent, min(100, rendUtil))
                metrics.tilerPercent = max(metrics.tilerPercent, min(100, tilerUtil))
                metrics.inUseMemoryBytes = max(metrics.inUseMemoryBytes, inUse)
                metrics.allocMemoryBytes = max(metrics.allocMemoryBytes, alloc)
                metrics.allocatedPBBytes = max(metrics.allocatedPBBytes, pbSize)
                metrics.recoveryCount = max(metrics.recoveryCount, recCount)
                metrics.splitSceneCount = max(metrics.splitSceneCount, splitCount)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }

        // Apple Silicon IOReport 进阶 GPU 遥测（实时功耗 W + 实时/峰值频率 MHz，免 root）
        let ior = collectIOReportGPU()
        metrics.powerWatts = ior.powerWatts
        metrics.frequencyMHz = ior.frequencyMHz
        metrics.maxFrequencyMHz = ior.maxFrequencyMHz

        return metrics
    }

    private static func loadGPUFreqTableMHz() -> [Double] {
        guard let matching = IOServiceMatching("AppleARMIODevice") else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }

        var svc = IOIteratorNext(iter)
        while svc != 0 {
            defer { IOObjectRelease(svc); svc = IOIteratorNext(iter) }
            var nameBuf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(svc, &nameBuf)
            if String(cString: nameBuf) == "pmgr" {
                for propKey in ["voltage-states9-sram", "voltage-states9"] {
                    if let data = IORegistryEntryCreateCFProperty(svc, propKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                       data.count >= 8 {
                        var freqs: [Double] = []
                        let count = data.count / 8
                        freqs.reserveCapacity(count)
                        for i in 0..<count {
                            let base = i * 8
                            let hz = UInt32(data[base])
                                | (UInt32(data[base + 1]) << 8)
                                | (UInt32(data[base + 2]) << 16)
                                | (UInt32(data[base + 3]) << 24)
                            if hz > 0 {
                                freqs.append(Double(hz) / 1_000_000.0)
                            }
                        }
                        if !freqs.isEmpty {
                            return freqs
                        }
                    }
                }
            }
        }
        return []
    }

    private func ensureIOReportGPU() {
        guard !iorInitialized else { return }
        iorInitialized = true

        gpuFreqTableMHz = Self.loadGPUFreqTableMHz()
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY) else { return }
        iorHandle = handle

        guard let copySym = dlsym(handle, "IOReportCopyChannelsInGroup"),
              let mergeSym = dlsym(handle, "IOReportMergeChannels"),
              let subSym = dlsym(handle, "IOReportCreateSubscription"),
              let samplesSym = dlsym(handle, "IOReportCreateSamples"),
              let deltaSym = dlsym(handle, "IOReportCreateSamplesDelta"),
              let iterSym = dlsym(handle, "IOReportIterate"),
              let groupSym = dlsym(handle, "IOReportChannelGetGroup"),
              let subGroupSym = dlsym(handle, "IOReportChannelGetSubGroup"),
              let nameSym = dlsym(handle, "IOReportChannelGetChannelName"),
              let unitSym = dlsym(handle, "IOReportChannelGetUnitLabel"),
              let intSym = dlsym(handle, "IOReportSimpleGetIntegerValue"),
              let stateCntSym = dlsym(handle, "IOReportStateGetCount"),
              let stateNameSym = dlsym(handle, "IOReportStateGetNameForIndex"),
              let stateResSym = dlsym(handle, "IOReportStateGetResidency") else {
            return
        }

        let copyChannels = unsafeBitCast(copySym, to: IOReportCopyChannelsInGroupFunc.self)
        let mergeChannels = unsafeBitCast(mergeSym, to: IOReportMergeChannelsFunc.self)
        let createSub = unsafeBitCast(subSym, to: IOReportCreateSubscriptionFunc.self)

        iorCreateSamples = unsafeBitCast(samplesSym, to: IOReportCreateSamplesFunc.self)
        iorCreateDelta = unsafeBitCast(deltaSym, to: IOReportCreateSamplesDeltaFunc.self)
        iorIterate = unsafeBitCast(iterSym, to: IOReportIterateFunc.self)
        iorGetGroup = unsafeBitCast(groupSym, to: IOReportGetStringFunc.self)
        iorGetSubGroup = unsafeBitCast(subGroupSym, to: IOReportGetStringFunc.self)
        iorGetName = unsafeBitCast(nameSym, to: IOReportGetStringFunc.self)
        iorGetUnit = unsafeBitCast(unitSym, to: IOReportGetStringFunc.self)
        iorGetSimpleInt = unsafeBitCast(intSym, to: IOReportGetSimpleIntFunc.self)
        iorGetStateCount = unsafeBitCast(stateCntSym, to: IOReportGetStateCountFunc.self)
        iorGetStateName = unsafeBitCast(stateNameSym, to: IOReportGetStateNameFunc.self)
        iorGetStateResidency = unsafeBitCast(stateResSym, to: IOReportGetStateResidencyFunc.self)

        let energyCh = copyChannels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        let gpuCh = copyChannels("GPU Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        guard let base = energyCh ?? gpuCh,
              let merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, base) else {
            return
        }
        if let energyCh, let gpuCh {
            _ = energyCh
            mergeChannels(merged, gpuCh, nil)
        }

        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = createSub(nil, merged, &subbed, 0, nil),
              let subDict = subbed?.takeRetainedValue() else {
            return
        }
        iorSubscription = sub
        iorSubbedChannels = subDict
    }

    private func collectIOReportGPU() -> (powerWatts: Double?, frequencyMHz: Double?, maxFrequencyMHz: Double?) {
        ensureIOReportGPU()
        let maxFreq = gpuFreqTableMHz.last
        guard let sub = iorSubscription,
              let subDict = iorSubbedChannels,
              let createSamples = iorCreateSamples,
              let createDelta = iorCreateDelta,
              let iterate = iorIterate,
              let getGroup = iorGetGroup,
              let getSubGroup = iorGetSubGroup,
              let getName = iorGetName,
              let getUnit = iorGetUnit,
              let getSimpleInt = iorGetSimpleInt,
              let getStateCount = iorGetStateCount,
              let getStateName = iorGetStateName,
              let getStateResidency = iorGetStateResidency else {
            return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
        }

        let now = Date().timeIntervalSinceReferenceDate
        guard let prev = lastIOReportSample else {
            lastIOReportSample = createSamples(sub, subDict, nil)?.takeRetainedValue()
            lastIOReportTime = now
            return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
        }

        let dt = now - lastIOReportTime
        if dt < 0.15 {
            return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
        }

        guard let cur = createSamples(sub, subDict, nil)?.takeRetainedValue() else {
            return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
        }
        lastIOReportSample = cur
        lastIOReportTime = now

        guard let delta = createDelta(prev, cur, nil)?.takeRetainedValue() else {
            return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
        }

        var gpuEnergyJoules: Double? = nil
        var fallbackGPU0Joules: Double? = nil
        var measuredFreqMHz: Double? = nil
        let freqs = gpuFreqTableMHz

        iterate(delta) { ch in
            let group = (getGroup(ch)?.takeUnretainedValue() as String?) ?? ""
            let subGroup = (getSubGroup(ch)?.takeUnretainedValue() as String?) ?? ""
            let name = (getName(ch)?.takeUnretainedValue() as String?) ?? ""

            if group == "Energy Model" {
                if name == "GPU Energy" || name == "GPU0" {
                    let raw = getSimpleInt(ch, 0)
                    if raw >= 0 {
                        let unit = ((getUnit(ch)?.takeUnretainedValue() as String?) ?? "").trimmingCharacters(in: .whitespaces)
                        let scale: Double
                        switch unit {
                        case "nJ": scale = 1e-9
                        case "uJ", "µJ": scale = 1e-6
                        case "mJ": scale = 1e-3
                        case "J": scale = 1.0
                        default: scale = 1e-3
                        }
                        let joules = Double(raw) * scale
                        if name == "GPU Energy" {
                            gpuEnergyJoules = joules
                        } else if fallbackGPU0Joules == nil || joules > 0 {
                            fallbackGPU0Joules = joules
                        }
                    }
                }
            } else if subGroup == "GPU Performance States" && name == "GPUPH" && !freqs.isEmpty {
                let count = getStateCount(ch)
                var activeRes: Double = 0
                var weightedFreq: Double = 0
                for idx in 0..<count {
                    let stateName = (getStateName(ch, idx)?.takeUnretainedValue() as String?) ?? ""
                    let res = Double(max(0, getStateResidency(ch, idx)))
                    guard res > 0 else { continue }
                    if stateName.hasPrefix("P"), let pNum = Int(stateName.dropFirst()), pNum >= 1 {
                        let fIdx = min(freqs.count - 1, pNum - 1)
                        activeRes += res
                        weightedFreq += res * freqs[fIdx]
                    }
                }
                if activeRes > 0 {
                    measuredFreqMHz = weightedFreq / activeRes
                } else {
                    measuredFreqMHz = 0
                }
            }
            return 0
        }

        if let joules = gpuEnergyJoules ?? fallbackGPU0Joules {
            let watts = max(0, joules / dt)
            if watts.isFinite && watts < 300.0 {
                cachedGPUPowerWatts = watts
            }
        }
        if let f = measuredFreqMHz, f.isFinite {
            cachedGPUFreqMHz = f
        }

        return (cachedGPUPowerWatts, cachedGPUFreqMHz, maxFreq)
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
                    // 充满后可能停止充电。AppleSmartBattery 未提供外接电源状态时仍按接电频率刷新。
                    if desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                       desc[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue {
                        metrics.isPluggedIn = true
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
