import Foundation
import IOKit

public struct SMCWriteError: Error, Sendable, Equatable {
    public let message: String
    let smcResult: UInt8?

    public init(message: String, smcResult: UInt8? = nil) {
        self.message = message
        self.smcResult = smcResult
    }
}

/// 底层 AppleSMC 风扇转速写入器（仅读写风扇相关的安全 SMC 键值，并严格钳制在硬件标称安全转速区间内）。
public final class SMCFanWriter {
    private struct SMCKeyData {
        var key: UInt32 = 0
        var versMajor: UInt8 = 0
        var versMinor: UInt8 = 0
        var versBuild: UInt8 = 0
        var versReserved: UInt8 = 0
        var versRelease: UInt16 = 0
        var padVers: UInt16 = 0
        var pLimitVersion: UInt16 = 0
        var pLimitLength: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var padInfo1: UInt8 = 0
        var padInfo2: UInt8 = 0
        var padInfo3: UInt8 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var padData: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct KeySpec {
        let key: UInt32
        let size: UInt32
        let typeCode: UInt32
        let type: String
    }

    private var conn: io_connect_t = 0

    public init() {}

    deinit {
        close()
    }

    public func close() {
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
    }

    private func openSMC() -> Result<Void, SMCWriteError> {
        if conn != 0 { return .success(()) }
        guard let matching = IOServiceMatching("AppleSMC") else {
            return .failure(SMCWriteError(message: "Unable to create AppleSMC matching dictionary"))
        }
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard svc != 0 else {
            return .failure(SMCWriteError(message: "AppleSMC service not found"))
        }
        defer { IOObjectRelease(svc) }
        var c: io_connect_t = 0
        let kr = IOServiceOpen(svc, mach_task_self_, 0, &c)
        guard kr == KERN_SUCCESS, c != 0 else {
            return .failure(SMCWriteError(message: "IOServiceOpen(AppleSMC) failed: \(kr)"))
        }
        conn = c
        return .success(())
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var r: UInt32 = 0
        for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
        return r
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

    private func callSMC(_ input: SMCKeyData) -> (kern_return_t, SMCKeyData) {
        var inp = input
        var out = SMCKeyData()
        let inSize = MemoryLayout<SMCKeyData>.stride
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(conn, 2, &inp, inSize, &out, &outSize)
        return (kr, out)
    }

    private func getKeyInfo(_ keyStr: String) -> KeySpec? {
        var inp = SMCKeyData()
        inp.key = Self.fourCC(keyStr)
        inp.data8 = 9 // kSMCGetKeyInfo
        let (kr, out) = callSMC(inp)
        guard kr == KERN_SUCCESS, out.result == 0, out.dataSize > 0, out.dataSize <= 32 else { return nil }
        return KeySpec(key: inp.key, size: out.dataSize, typeCode: out.dataType, type: Self.fourCCStr(out.dataType))
    }

    private func readBytes(_ spec: KeySpec) -> [UInt8]? {
        var inp = SMCKeyData()
        inp.key = spec.key
        inp.dataSize = spec.size
        inp.data8 = 5 // kSMCReadKey
        let (kr, out) = callSMC(inp)
        guard kr == KERN_SUCCESS, out.result == 0 else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(spec.size))) }
    }

    private func writeBytes(_ spec: KeySpec, payload: [UInt8]) -> Result<Void, SMCWriteError> {
        guard payload.count >= Int(spec.size) else {
            return .failure(SMCWriteError(message: "Payload size mismatch for \(Self.fourCCStr(spec.key))"))
        }
        var inp = SMCKeyData()
        inp.key = spec.key
        inp.dataSize = spec.size
        inp.dataType = spec.typeCode
        inp.data8 = 6 // kSMCWriteKey
        withUnsafeMutableBytes(of: &inp.bytes) { buf in
            for i in 0..<Int(spec.size) {
                buf[i] = payload[i]
            }
        }
        let (kr, out) = callSMC(inp)
        guard kr == KERN_SUCCESS, out.result == 0 else {
            return .failure(SMCWriteError(message: "SMC write \(Self.fourCCStr(spec.key)) failed (kr=\(kr), result=\(out.result))"))
        }
        return .success(())
    }

    private func decodeNumeric(_ spec: KeySpec) -> Double? {
        guard let bytes = readBytes(spec) else { return nil }
        switch spec.type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : nil
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 4.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        default:
            return nil
        }
    }

    private func encodeNumeric(_ value: Double, spec: KeySpec) -> [UInt8]? {
        switch spec.type {
        case "flt ":
            guard spec.size == 4 else { return nil }
            let bits = Float(value).bitPattern
            return [
                UInt8(bits & 0xff),
                UInt8((bits >> 8) & 0xff),
                UInt8((bits >> 16) & 0xff),
                UInt8((bits >> 24) & 0xff)
            ]
        case "fpe2":
            guard spec.size == 2 else { return nil }
            let raw = UInt16(min(65535, max(0, Int(round(value * 4.0)))))
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        case "ui8 ":
            guard spec.size == 1 else { return nil }
            let raw = UInt8(min(255, max(0, Int(round(value)))))
            return [raw]
        case "ui16":
            guard spec.size == 2 else { return nil }
            let raw = UInt16(min(65535, max(0, Int(round(value)))))
            return [UInt8((raw >> 8) & 0xff), UInt8(raw & 0xff)]
        default:
            return nil
        }
    }

    private func fanCount() -> Int {
        guard let spec = getKeyInfo("FNum"), let v = decodeNumeric(spec),
              let count = Int(exactly: v), (1...FanHelperProtocol.maxFanCount).contains(count) else { return 0 }
        return count
    }

    private func fanBounds(index: Int) -> (minRPM: Double, maxRPM: Double) {
        let minVal = getKeyInfo("F\(index)Mn").flatMap(decodeNumeric) ?? 1000.0
        let maxVal = getKeyInfo("F\(index)Mx").flatMap(decodeNumeric) ?? 6000.0
        let safeMin = max(500.0, minVal)
        let safeMax = max(safeMin, min(12000.0, maxVal))
        return (safeMin, safeMax)
    }

    private func setThermalUnlockIfPresent(_ unlocked: Bool) -> Result<Void, SMCWriteError> {
        guard let ftstSpec = getKeyInfo("Ftst") else { return .success(()) }
        guard let payload = encodeNumeric(unlocked ? 1.0 : 0.0, spec: ftstSpec) else {
            return .failure(SMCWriteError(message: "Unsupported Ftst type: \(ftstSpec.type)"))
        }
        return writeBytes(ftstSpec, payload: payload)
    }

    private func setMode(fanIndex: Int, manual: Bool) -> Result<Void, SMCWriteError> {
        if let mdSpec = getKeyInfo("F\(fanIndex)Md") {
            guard let payload = encodeNumeric(manual ? 1.0 : 0.0, spec: mdSpec) else {
                return .failure(SMCWriteError(message: "Unsupported F\(fanIndex)Md type: \(mdSpec.type)"))
            }
            return writeBytes(mdSpec, payload: payload)
        }
        if let fsSpec = getKeyInfo("FS! ") {
            guard let value = decodeNumeric(fsSpec), let currentMask = Int(exactly: value),
                  (0...65535).contains(currentMask) else {
                return .failure(SMCWriteError(message: "Cannot read fan mode mask"))
            }
            let bit = 1 << fanIndex
            let nextMask = manual ? (currentMask | bit) : (currentMask & ~bit)
            guard let payload = encodeNumeric(Double(nextMask), spec: fsSpec) else {
                return .failure(SMCWriteError(message: "Unsupported FS! type: \(fsSpec.type)"))
            }
            return writeBytes(fsSpec, payload: payload)
        }
        return .failure(SMCWriteError(message: "Fan mode SMC key not supported on this Mac"))
    }

    private func writeTargetRPM(fanIndex: Int, rpm: Double) -> Result<Void, SMCWriteError> {
        guard let tgSpec = getKeyInfo("F\(fanIndex)Tg") else {
            return .failure(SMCWriteError(message: "F\(fanIndex)Tg key not found"))
        }
        let (minRPM, maxRPM) = fanBounds(index: fanIndex)
        let clamped = min(maxRPM, max(minRPM, rpm))
        guard let payload = encodeNumeric(clamped, spec: tgSpec) else {
            return .failure(SMCWriteError(message: "Unsupported F\(fanIndex)Tg type: \(tgSpec.type)"))
        }
        return writeBytes(tgSpec, payload: payload)
    }

    public func execute(_ command: FanHelperCommand) -> Result<Void, SMCWriteError> {
        switch command {
        case .ping:
            return .success(())
        case .autoAll:
            return setAllAuto()
        case .autoFan(let index):
            return setAuto(fanIndex: index)
        case .setAllPercent(let percent):
            return setAllPercent(percent)
        case .setFanRPM(let index, let rpm):
            return setManualRPM(fanIndex: index, targetRPM: rpm)
        case .setAllFanRPMs(let rpms):
            return setAllManualRPMs(rpms)
        case .flushDNS, .restartCoreAudio, .restartBluetooth, .clearProxy:
            return PrivilegedMaintenanceExecutor.execute(command)
        case .setBatteryChargeInhibit, .setBatteryHardwareLimit, .restoreBatteryCharging:
            return SMCBatteryWriter().execute(command)
        }
    }

    public func setManualRPM(fanIndex: Int, targetRPM: Double) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard fanIndex >= 0, fanIndex < count else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        if case .failure(let e) = setThermalUnlockIfPresent(true) { return .failure(e) }
        if case .failure(let e) = setMode(fanIndex: fanIndex, manual: true) { return .failure(e) }
        return writeTargetRPM(fanIndex: fanIndex, rpm: targetRPM)
    }

    public func setAllPercent(_ percent: Double) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "No physical fans detected"))
        }
        let ratio = min(1.0, max(0.0, percent / 100.0))
        if case .failure(let e) = setThermalUnlockIfPresent(true) { return .failure(e) }
        for idx in 0..<count {
            let (minRPM, maxRPM) = fanBounds(index: idx)
            let target = minRPM + (maxRPM - minRPM) * ratio
            if case .failure(let e) = setMode(fanIndex: idx, manual: true) { return .failure(e) }
            if case .failure(let e) = writeTargetRPM(fanIndex: idx, rpm: target) { return .failure(e) }
        }
        return .success(())
    }

    public func setAllManualRPMs(_ rpms: [Double]) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "No physical fans detected"))
        }
        if case .failure(let e) = setThermalUnlockIfPresent(true) { return .failure(e) }
        for idx in 0..<min(count, rpms.count) {
            if case .failure(let e) = setMode(fanIndex: idx, manual: true) { return .failure(e) }
            if case .failure(let e) = writeTargetRPM(fanIndex: idx, rpm: rpms[idx]) { return .failure(e) }
        }
        return .success(())
    }

    public func setAuto(fanIndex: Int) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard fanIndex >= 0, fanIndex < count else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        if case .failure(let e) = setMode(fanIndex: fanIndex, manual: false) { return .failure(e) }
        return finishRestore(count: count, restoring: fanIndex)
    }

    public func setAllAuto() -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "Cannot determine the number of fans to restore"))
        }
        for idx in 0..<count {
            if case .failure(let e) = setMode(fanIndex: idx, manual: false) { return .failure(e) }
        }
        // 先释放手动控制，再回读验证。读回失败也不能让全局手动控制保持开启。
        if case .failure(let e) = setThermalUnlockIfPresent(false) { return .failure(e) }
        return finishRestore(count: count, restoring: nil)
    }

    private func finishRestore(count: Int, restoring index: Int?) -> Result<Void, SMCWriteError> {
        let verification = Self.verifyRestore(
            count: count,
            restoring: index,
            readState: {
                let mask = self.getKeyInfo("FS! ").flatMap(self.decodeNumeric)
                let modes = (0..<count).map { self.getKeyInfo("F\($0)Md").flatMap(self.decodeNumeric) }
                return (modes, mask)
            },
            sleep: { Thread.sleep(forTimeInterval: $0) }
        )
        switch verification {
        case .failure(let error):
            return .failure(error)
        case .success(let otherFanIsManual):
            if index != nil && !otherFanIsManual {
                return setThermalUnlockIfPresent(false)
            }
            return .success(())
        }
    }

    /// Apple Silicon 的 AppleSMC 固件对 `F%dMd` 的状态切换是异步的（实测需约 100–250ms 才会从 1 回落到 0），
    /// 写入自动模式后需短暂轮询回读，避免误判为仍处于手动模式。
    public static func verifyRestore(
        count: Int,
        restoring index: Int?,
        maxAttempts: Int = 30,
        pollInterval: TimeInterval = 0.05,
        readState: () -> (modes: [Double?], mask: Double?),
        sleep: (TimeInterval) -> Void
    ) -> Result<Bool, SMCWriteError> {
        let attempts = max(1, maxAttempts)
        var lastError = SMCWriteError(message: "Cannot verify fan mode")

        for attempt in 0..<attempts {
            let (modes, mask) = readState()
            var otherFanIsManual = false
            var attemptError: SMCWriteError?

            for i in 0..<count {
                let mode = i < modes.count ? modes[i] : nil
                guard let manual = Self.manualMode(index: i, mode: mode, mask: mask) else {
                    attemptError = SMCWriteError(message: "Cannot verify fan \(i + 1) mode")
                    break
                }
                if manual {
                    if index == nil || index == i {
                        attemptError = SMCWriteError(message: "Fan \(i + 1) is still in manual mode")
                        break
                    }
                    otherFanIsManual = true
                }
            }

            if let attemptError {
                lastError = attemptError
                if attempt + 1 < attempts {
                    sleep(pollInterval)
                }
            } else {
                return .success(otherFanIsManual)
            }
        }

        return .failure(lastError)
    }

    public static func manualMode(index: Int, mode: Double?, mask: Double?) -> Bool? {
        guard (0..<FanHelperProtocol.maxFanCount).contains(index) else { return nil }
        if let mode, (0...10).contains(mode) { return mode.rounded() != 0 }
        guard let mask, let bits = UInt16(exactly: mask) else { return nil }
        return bits & (1 << index) != 0
    }
}
