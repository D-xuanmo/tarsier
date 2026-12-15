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

protocol FanSMC {
    func open() -> Result<Void, SMCWriteError>
    func close()
    func hasKey(_ key: String) -> Bool
    func read(_ key: String) -> Double?
    func write(_ key: String, _ value: Double) -> Result<Void, SMCWriteError>
}

private final class AppleFanSMC: FanSMC {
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

    func close() {
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
    }

    func open() -> Result<Void, SMCWriteError> {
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
            return .failure(SMCWriteError(
                message: "SMC write \(Self.fourCCStr(spec.key)) failed (kr=\(kr), result=\(out.result))",
                smcResult: kr == KERN_SUCCESS ? out.result : nil
            ))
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

    func hasKey(_ key: String) -> Bool {
        getKeyInfo(key) != nil
    }

    func read(_ key: String) -> Double? {
        getKeyInfo(key).flatMap(decodeNumeric)
    }

    func write(_ key: String, _ value: Double) -> Result<Void, SMCWriteError> {
        guard let spec = getKeyInfo(key) else {
            return .failure(SMCWriteError(message: "\(key) key not found"))
        }
        guard let payload = encodeNumeric(value, spec: spec) else {
            return .failure(SMCWriteError(message: "Unsupported \(key) type: \(spec.type)"))
        }
        return writeBytes(spec, payload: payload)
    }
}

/// 风扇模式切换与调速。主程序和特权助手共用相同的回读与恢复逻辑。
public final class SMCFanWriter {
    private let smc: any FanSMC
    private let sleep: (TimeInterval) -> Void

    public convenience init() {
        self.init(smc: AppleFanSMC(), sleep: Thread.sleep(forTimeInterval:))
    }

    init(smc: any FanSMC, sleep: @escaping (TimeInterval) -> Void) {
        self.smc = smc
        self.sleep = sleep
    }

    deinit { close() }

    public func close() { smc.close() }

    private func fanCount() -> Int {
        guard let v = smc.read("FNum"),
              let count = Int(exactly: v), (1...FanHelperProtocol.maxFanCount).contains(count) else { return 0 }
        return count
    }

    private func fanBounds(index: Int) -> (minRPM: Double, maxRPM: Double) {
        let minVal = smc.read("F\(index)Mn") ?? 1000.0
        let maxVal = smc.read("F\(index)Mx") ?? 6000.0
        let safeMin = max(500.0, minVal)
        let safeMax = max(safeMin, min(12000.0, maxVal))
        return (safeMin, safeMax)
    }

    private func setMode(fanIndex: Int, manual: Bool) -> Result<Void, SMCWriteError> {
        let key = "F\(fanIndex)Md"
        if smc.hasKey(key) {
            return smc.write(key, manual ? 1 : 0)
        }
        if smc.hasKey("FS! ") {
            guard let value = smc.read("FS! "), let currentMask = Int(exactly: value),
                  (0...65535).contains(currentMask) else {
                return .failure(SMCWriteError(message: "Cannot read fan mode mask"))
            }
            let bit = 1 << fanIndex
            let nextMask = manual ? (currentMask | bit) : (currentMask & ~bit)
            return smc.write("FS! ", Double(nextMask))
        }
        return .failure(SMCWriteError(message: "Fan mode SMC key not supported on this Mac"))
    }

    private func writeTargetRPM(fanIndex: Int, rpm: Double) -> Result<Void, SMCWriteError> {
        let (minRPM, maxRPM) = fanBounds(index: fanIndex)
        let clamped = min(maxRPM, max(minRPM, rpm))
        return smc.write("F\(fanIndex)Tg", clamped)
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
        if case .failure(let e) = smc.open() { return .failure(e) }
        let count = fanCount()
        guard (0..<count).contains(fanIndex) else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        return applyManual(count: count, indices: fanIndex..<(fanIndex + 1)) { _ in targetRPM }
    }

    public func setAllPercent(_ percent: Double) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = smc.open() { return .failure(e) }
        let count = fanCount()
        let ratio = min(1.0, max(0.0, percent / 100.0))
        return applyManual(count: count, indices: 0..<count) { index in
            let (minRPM, maxRPM) = fanBounds(index: index)
            return minRPM + (maxRPM - minRPM) * ratio
        }
    }

    public func setAllManualRPMs(_ rpms: [Double]) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = smc.open() { return .failure(e) }
        let count = fanCount()
        return applyManual(count: count, indices: 0..<min(count, rpms.count)) { rpms[$0] }
    }

    private func applyManual(
        count: Int, indices: Range<Int>, target: (Int) -> Double
    ) -> Result<Void, SMCWriteError> {
        guard !indices.isEmpty else {
            return .failure(SMCWriteError(message: "No fans selected for manual control"))
        }
        let hasUnlock = smc.hasKey("Ftst")
        let didUnlock = hasUnlock && smc.read("Ftst") != 1
        if didUnlock, case .failure(let error) = smc.write("Ftst", 1) {
            return .failure(error)
        }

        func recover(_ error: SMCWriteError, changed: Range<Int>) -> Result<Void, SMCWriteError> {
            let cleanup = restore(count: count, indices: changed, reason: .rollback(didUnlock: didUnlock))
            if case .failure(let failure) = cleanup {
                return .failure(SMCWriteError(message: "\(error.message). Failed to restore fan control: \(failure.message)"))
            }
            return .failure(error)
        }

        // 系统温控让出控制权可能需要数秒。仅对模式写入的 0x82 等待，所有风扇共用一次等待预算。
        var retries = hasUnlock ? 60 : 0
        for i in indices {
            var result = setMode(fanIndex: i, manual: true)
            while case .failure(let error) = result, error.smcResult == 0x82, retries > 0 {
                retries -= 1
                sleep(0.1)
                result = setMode(fanIndex: i, manual: true)
            }
            if case .failure(let error) = result {
                return recover(error, changed: indices.lowerBound..<i)
            }
            if case .failure(let error) = writeTargetRPM(fanIndex: i, rpm: target(i)) {
                return recover(error, changed: indices.lowerBound..<(i + 1))
            }
        }
        return .success(())
    }

    public func setAuto(fanIndex: Int) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = smc.open() { return .failure(e) }
        let count = fanCount()
        guard (0..<count).contains(fanIndex) else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        return restore(count: count, indices: fanIndex..<(fanIndex + 1))
    }

    public func setAllAuto() -> Result<Void, SMCWriteError> {
        if case .failure(let e) = smc.open() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "Cannot determine the number of fans to restore"))
        }
        return restore(count: count, indices: 0..<count)
    }

    private func readState(count: Int) -> (modes: [Double?], mask: Double?) {
        let modes = (0..<count).map { smc.read("F\($0)Md") }
        return (modes, smc.read("FS! "))
    }

    private enum RestoreReason {
        case userRequest
        case rollback(didUnlock: Bool)
    }

    private func restore(
        count: Int, indices: Range<Int>, reason: RestoreReason = .userRequest
    ) -> Result<Void, SMCWriteError> {
        let (modes, mask) = readState(count: count)
        var firstError: SMCWriteError?
        for i in indices {
            // 恢复时跳过系统已接管的风扇。回滚时读数可能滞后，须主动撤销已接受的写入。
            if case .userRequest = reason, Self.manualMode(index: i, mode: modes[i], mask: mask) == false {
                continue
            }
            if case .failure(let error) = setMode(fanIndex: i, manual: false) {
                // 读写之间系统也可能接管。只有明确读到 3 才处理该拒绝，稍后仍需校验全部目标。
                if error.smcResult == 0x82, smc.read("F\(i)Md") == 3 { continue }
                firstError = firstError ?? error
            }
        }

        // 新开启的全局标志即使读数滞后或不可用也要撤销。已有标志由最后一只手动风扇释放。
        let release: Bool
        if case .rollback(didUnlock: true) = reason {
            release = true
        } else {
            release = !indices.isEmpty && (0..<count).allSatisfy {
                indices.contains($0) || Self.manualMode(index: $0, mode: modes[$0], mask: mask) == false
            } && smc.hasKey("Ftst") && smc.read("Ftst") != 0
        }
        if release, case .failure(let error) = smc.write("Ftst", 0) {
            if let firstError {
                return .failure(SMCWriteError(message: "\(firstError.message). \(error.message)"))
            }
            return .failure(error)
        }
        if let firstError { return .failure(firstError) }
        return Self.verifyRestore(
            count: count, indices: indices,
            readState: { self.readState(count: count) }, sleep: sleep
        ).map { _ in () }
    }

    /// 写入后等待 SMC 异步回读，自动模式和系统接管都表示已交还控制权。
    public static func verifyRestore(
        count: Int,
        restoring index: Int?,
        maxAttempts: Int = 30,
        pollInterval: TimeInterval = 0.05,
        readState: () -> (modes: [Double?], mask: Double?),
        sleep: (TimeInterval) -> Void
    ) -> Result<Bool, SMCWriteError> {
        guard (1...FanHelperProtocol.maxFanCount).contains(count),
              index.map({ (0..<count).contains($0) }) ?? true else {
            return .failure(SMCWriteError(message: "Invalid fan selection"))
        }
        return verifyRestore(count: count, indices: index.map { $0..<($0 + 1) } ?? (0..<count),
                             maxAttempts: maxAttempts, pollInterval: pollInterval, readState: readState, sleep: sleep)
    }

    private static func verifyRestore(
        count: Int, indices: Range<Int>,
        maxAttempts: Int = 30, pollInterval: TimeInterval = 0.05,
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
                    if indices.contains(i) {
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
        if let mode {
            // 3 表示系统温控已接管，可能停转或拒绝再次写入模式。2 为旧机型强制模式。
            switch mode {
            case 0, 3: return false
            case 1, 2: return true
            default: return nil
            }
        }
        guard let mask, let bits = UInt16(exactly: mask) else { return nil }
        return bits & (1 << index) != 0
    }
}
