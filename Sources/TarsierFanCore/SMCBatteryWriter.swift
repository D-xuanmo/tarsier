import Foundation
import IOKit

/// 当前 Mac 支持的底层电池充电控制后端。
public enum SMCBatteryBackend: String, Sendable, Equatable, Codable {
    /// macOS 原生受管充电上限（PowerUI / MCL，macOS 26/27+ Apple Silicon 原生支持，无需管理员密码）。
    case nativeMCL
    /// Apple Silicon 新版固件（Sequoia 15.5+ / Tahoe）：4 字节 `CHTE` 禁充开关。
    case chte
    /// Apple Silicon 经典固件：`CH0B` / `CH0C` 1 字节禁充开关。
    case ch0bCh0c
    /// Intel Mac 固件：`BCLM` 1 字节硬件电量上限（50–100）。
    case bclm
    /// 当前机型或系统固件未暴露可用的电池充电控制接口。
    case unsupported

    public var displayTag: String {
        switch self {
        case .nativeMCL: return "macOS Native MCL"
        case .chte: return "SMC: CHTE"
        case .ch0bCh0c: return "SMC: CH0B/CH0C"
        case .bclm: return "SMC: BCLM"
        case .unsupported: return "Unsupported"
        }
    }
}

/// 运行时探测到的电池充电控制能力快照（只读探测，无需 root）。
public struct SMCBatteryCapability: Sendable, Equatable {
    public let backend: SMCBatteryBackend
    public let hasCHTE: Bool
    public let hasCH0B: Bool
    public let hasCH0C: Bool
    public let hasBCLM: Bool
    /// 原生 MCL 后端支持的可选上限档位（如 `[80, 85, 90, 95]`）；SMC 后端为空表示支持 50–95 自由步进。
    public let availableLimits: [Int]

    public init(
        backend: SMCBatteryBackend,
        hasCHTE: Bool = false,
        hasCH0B: Bool = false,
        hasCH0C: Bool = false,
        hasBCLM: Bool = false,
        availableLimits: [Int] = []
    ) {
        self.backend = backend
        self.hasCHTE = hasCHTE
        self.hasCH0B = hasCH0B
        self.hasCH0C = hasCH0C
        self.hasBCLM = hasBCLM
        self.availableLimits = availableLimits
    }

    public var isSupported: Bool {
        backend != .unsupported
    }

    public var isNativeMCL: Bool {
        backend == .nativeMCL
    }

    public var requiresPrivilegedHelper: Bool {
        backend != .nativeMCL && backend != .unsupported
    }

    public var usesHardwarePercentageLimit: Bool {
        backend == .bclm || backend == .nativeMCL
    }

    /// 将目标上限对齐到当前后端支持的有效百分比。
    public func nearestSupportedLimit(for desired: Int) -> Int {
        if !availableLimits.isEmpty {
            if availableLimits.contains(desired) { return desired }
            return availableLimits.min(by: { abs($0 - desired) < abs($1 - desired) }) ?? availableLimits[0]
        }
        return min(95, max(50, desired))
    }

    public static let unsupported = SMCBatteryCapability(backend: .unsupported)
}

/// 从 SMC 回读的当前硬件充电控制状态。
public struct SMCBatteryReadState: Sendable, Equatable {
    public let capability: SMCBatteryCapability
    public let isChargingInhibited: Bool?
    public let hardwareLimitPercent: Int?

    public init(
        capability: SMCBatteryCapability,
        isChargingInhibited: Bool? = nil,
        hardwareLimitPercent: Int? = nil
    ) {
        self.capability = capability
        self.isChargingInhibited = isChargingInhibited
        self.hardwareLimitPercent = hardwareLimitPercent
    }
}

struct SMCBatteryKeyInfo: Sendable, Equatable {
    let size: UInt32
    let type: String
}

protocol BatterySMC {
    func open() -> Result<Void, SMCWriteError>
    func close()
    func keyInfo(_ key: String) -> SMCBatteryKeyInfo?
    func readBytes(_ key: String) -> [UInt8]?
    func writeBytes(_ key: String, _ bytes: [UInt8]) -> Result<Void, SMCWriteError>
}

private final class AppleBatterySMC: BatterySMC {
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

    private struct RawKeySpec {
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

    private func rawKeySpec(_ keyStr: String) -> RawKeySpec? {
        var inp = SMCKeyData()
        inp.key = Self.fourCC(keyStr)
        inp.data8 = 9 // kSMCGetKeyInfo
        let (kr, out) = callSMC(inp)
        // 明确过滤 dataSize == 0 的占位 Key（新版锁定固件常见）
        guard kr == KERN_SUCCESS, out.result == 0, out.dataSize > 0, out.dataSize <= 32 else {
            return nil
        }
        return RawKeySpec(
            key: inp.key,
            size: out.dataSize,
            typeCode: out.dataType,
            type: Self.fourCCStr(out.dataType)
        )
    }

    func keyInfo(_ key: String) -> SMCBatteryKeyInfo? {
        rawKeySpec(key).map { SMCBatteryKeyInfo(size: $0.size, type: $0.type) }
    }

    func readBytes(_ key: String) -> [UInt8]? {
        guard let spec = rawKeySpec(key) else { return nil }
        var inp = SMCKeyData()
        inp.key = spec.key
        inp.dataSize = spec.size
        inp.data8 = 5 // kSMCReadKey
        let (kr, out) = callSMC(inp)
        guard kr == KERN_SUCCESS, out.result == 0 else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(spec.size))) }
    }

    func writeBytes(_ key: String, _ payload: [UInt8]) -> Result<Void, SMCWriteError> {
        guard let spec = rawKeySpec(key) else {
            return .failure(SMCWriteError(message: "\(key) key not found"))
        }
        guard payload.count == Int(spec.size) else {
            return .failure(SMCWriteError(
                message: "Payload size mismatch for \(key): expected \(spec.size), got \(payload.count)"
            ))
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
                message: "SMC write \(key) failed (kr=\(kr), result=\(out.result))",
                smcResult: kr == KERN_SUCCESS ? out.result : nil
            ))
        }
        return .success(())
    }
}

/// 原生 AppleSMC 电池充电限制控制器：
/// - 优先探测新版 Apple Silicon `CHTE`（4 字节），其次 `CH0B`/`CH0C`（1 字节），最后 Intel `BCLM`（1 字节百分比）；
/// - 所有写入均执行回读校验，确保固件真正接受指令，避免静默失效；
/// - 由主程序只读探测能力与特权助手执行写入共用同一套实现。
public final class SMCBatteryWriter {
    public static let minHardwareLimit = 50
    public static let maxHardwareLimit = 100

    private static let chteInhibitPayload: [UInt8] = [0x01, 0x00, 0x00, 0x00]
    private static let chteAllowPayload: [UInt8] = [0x00, 0x00, 0x00, 0x00]
    private static let ch0InhibitPayload: [UInt8] = [0x02]
    private static let ch0AllowPayload: [UInt8] = [0x00]

    private let smc: any BatterySMC

    public convenience init() {
        self.init(smc: AppleBatterySMC())
    }

    init(smc: any BatterySMC) {
        self.smc = smc
    }

    deinit { close() }

    public func close() { smc.close() }

    /// 探测当前 Mac 支持的电池充电控制后端（只读操作，主进程非 root 也可调用）。
    public func probeCapability() -> SMCBatteryCapability {
        guard case .success = smc.open() else {
            return .unsupported
        }
        return probeOpenedCapability()
    }

    /// 读取当前电池硬件限充能力与实时 SMC 状态。
    public func readState() -> SMCBatteryReadState {
        guard case .success = smc.open() else {
            return SMCBatteryReadState(capability: .unsupported)
        }
        let cap = probeOpenedCapability()
        switch cap.backend {
        case .chte:
            let inhibited = smc.readBytes("CHTE").map { bytes in
                bytes.contains(where: { $0 != 0 })
            }
            return SMCBatteryReadState(capability: cap, isChargingInhibited: inhibited)
        case .ch0bCh0c:
            let ch0b = smc.readBytes("CH0B")?.first
            let ch0c = smc.readBytes("CH0C")?.first
            let inhibited: Bool?
            if ch0b != nil || ch0c != nil {
                inhibited = (ch0b ?? 0) != 0 || (ch0c ?? 0) != 0
            } else {
                inhibited = nil
            }
            return SMCBatteryReadState(capability: cap, isChargingInhibited: inhibited)
        case .bclm:
            let limit = smc.readBytes("BCLM")?.first.map { Int($0) }
            return SMCBatteryReadState(capability: cap, hardwareLimitPercent: limit)
        case .nativeMCL, .unsupported:
            return SMCBatteryReadState(capability: cap)
        }
    }

    public func execute(_ command: FanHelperCommand) -> Result<Void, SMCWriteError> {
        switch command {
        case .setBatteryChargeInhibit(let inhibit):
            return setChargingInhibited(inhibit)
        case .setBatteryHardwareLimit(let percent):
            return setHardwareLimit(percent)
        case .restoreBatteryCharging:
            return restoreNormalCharging()
        default:
            return .failure(SMCWriteError(message: "Unsupported battery command"))
        }
    }

    /// 暂停或恢复电池充电（适用于 Apple Silicon `CHTE` 与 `CH0B`/`CH0C` 机型）。
    public func setChargingInhibited(_ inhibit: Bool) -> Result<Void, SMCWriteError> {
        if case .failure(let err) = smc.open() { return .failure(err) }
        let cap = probeOpenedCapability()

        switch cap.backend {
        case .chte:
            let primary = writeCHTE(inhibit: inhibit)
            if case .success = primary { return .success(()) }
            // 若固件对 CHTE 返回拒绝但仍保留 CH0B/CH0C，自动尝试回退
            if cap.hasCH0B || cap.hasCH0C {
                let fallback = writeCH0BCH0C(inhibit: inhibit, hasCH0B: cap.hasCH0B, hasCH0C: cap.hasCH0C)
                if case .success = fallback { return .success(()) }
            }
            return primary
        case .ch0bCh0c:
            return writeCH0BCH0C(inhibit: inhibit, hasCH0B: cap.hasCH0B, hasCH0C: cap.hasCH0C)
        case .bclm:
            if !inhibit {
                return writeBCLM(percent: Self.maxHardwareLimit)
            }
            return .failure(SMCWriteError(
                message: "This Mac uses BCLM hardware limit; set target percentage via battery-limit instead."
            ))
        case .nativeMCL:
            return .failure(SMCWriteError(
                message: "This Mac uses macOS native PowerUI charge limit rather than raw SMC inhibit."
            ))
        case .unsupported:
            return .failure(SMCWriteError(
                message: "Battery charge limit SMC keys are not supported on this Mac or macOS firmware."
            ))
        }
    }

    /// 设置 Intel Mac `BCLM` 硬件充电上限（50–100）。
    public func setHardwareLimit(_ percent: Int) -> Result<Void, SMCWriteError> {
        if case .failure(let err) = smc.open() { return .failure(err) }
        let cap = probeOpenedCapability()
        guard cap.hasBCLM else {
            return .failure(SMCWriteError(message: "BCLM key is not supported on this Mac."))
        }
        let clamped = min(Self.maxHardwareLimit, max(Self.minHardwareLimit, percent))
        return writeBCLM(percent: clamped)
    }

    /// 无条件将当前机型存在的所有电池限充 Key 恢复为 macOS 正常充电状态（跳过已是正常状态的 Key）。
    public func restoreNormalCharging() -> Result<Void, SMCWriteError> {
        if case .failure(let err) = smc.open() { return .failure(err) }
        let cap = probeOpenedCapability()
        guard cap.isSupported else {
            return .success(())
        }

        var firstError: SMCWriteError?

        if cap.hasCHTE {
            let currentlyInhibited = smc.readBytes("CHTE")?.contains(where: { $0 != 0 }) ?? true
            if currentlyInhibited, case .failure(let err) = writeCHTE(inhibit: false) {
                firstError = firstError ?? err
            }
        }
        if cap.hasCH0B || cap.hasCH0C {
            let bNonZero = cap.hasCH0B && ((smc.readBytes("CH0B")?.first ?? 1) != 0)
            let cNonZero = cap.hasCH0C && ((smc.readBytes("CH0C")?.first ?? 1) != 0)
            if bNonZero || cNonZero {
                if case .failure(let err) = writeCH0BCH0C(inhibit: false, hasCH0B: cap.hasCH0B, hasCH0C: cap.hasCH0C) {
                    firstError = firstError ?? err
                }
            }
        }
        if cap.hasBCLM {
            let currentLimit = smc.readBytes("BCLM")?.first.map(Int.init)
            if currentLimit != Self.maxHardwareLimit,
               case .failure(let err) = writeBCLM(percent: Self.maxHardwareLimit) {
                firstError = firstError ?? err
            }
        }

        if let firstError {
            return .failure(firstError)
        }
        return .success(())
    }

    // MARK: - Internal SMC Key Helpers

    private func probeOpenedCapability() -> SMCBatteryCapability {
        let chteInfo = smc.keyInfo("CHTE")
        let hasCHTE = (chteInfo?.size == 4)
        let hasCH0B = (smc.keyInfo("CH0B")?.size == 1)
        let hasCH0C = (smc.keyInfo("CH0C")?.size == 1)
        let hasBCLM = (smc.keyInfo("BCLM")?.size == 1)

        let backend: SMCBatteryBackend
        if hasCHTE {
            backend = .chte
        } else if hasCH0B || hasCH0C {
            backend = .ch0bCh0c
        } else if hasBCLM {
            backend = .bclm
        } else {
            backend = .unsupported
        }

        return SMCBatteryCapability(
            backend: backend,
            hasCHTE: hasCHTE,
            hasCH0B: hasCH0B,
            hasCH0C: hasCH0C,
            hasBCLM: hasBCLM
        )
    }

    private func writeCHTE(inhibit: Bool) -> Result<Void, SMCWriteError> {
        let payload = inhibit ? Self.chteInhibitPayload : Self.chteAllowPayload
        if case .failure(let err) = smc.writeBytes("CHTE", payload) {
            return .failure(err)
        }
        guard let readBack = smc.readBytes("CHTE"), readBack.count == 4 else {
            return .failure(SMCWriteError(message: "Unable to verify CHTE state after write"))
        }
        let observedInhibit = readBack.contains(where: { $0 != 0 })
        guard observedInhibit == inhibit else {
            return .failure(SMCWriteError(
                message: "Firmware rejected CHTE write (expected inhibit=\(inhibit), read \(readBack))"
            ))
        }
        return .success(())
    }

    private func writeCH0BCH0C(inhibit: Bool, hasCH0B: Bool, hasCH0C: Bool) -> Result<Void, SMCWriteError> {
        let payload = inhibit ? Self.ch0InhibitPayload : Self.ch0AllowPayload
        var wroteAny = false

        if hasCH0B {
            if case .failure(let err) = smc.writeBytes("CH0B", payload) {
                return .failure(err)
            }
            wroteAny = true
        }
        if hasCH0C {
            if case .failure(let err) = smc.writeBytes("CH0C", payload) {
                return .failure(err)
            }
            wroteAny = true
        }
        guard wroteAny else {
            return .failure(SMCWriteError(message: "Neither CH0B nor CH0C is available"))
        }

        if hasCH0B, let b = smc.readBytes("CH0B")?.first {
            guard (b != 0) == inhibit else {
                return .failure(SMCWriteError(message: "Firmware rejected CH0B write (read \(b))"))
            }
        }
        if hasCH0C, let c = smc.readBytes("CH0C")?.first {
            guard (c != 0) == inhibit else {
                return .failure(SMCWriteError(message: "Firmware rejected CH0C write (read \(c))"))
            }
        }
        return .success(())
    }

    private func writeBCLM(percent: Int) -> Result<Void, SMCWriteError> {
        let target = UInt8(min(Self.maxHardwareLimit, max(Self.minHardwareLimit, percent)))
        if case .failure(let err) = smc.writeBytes("BCLM", [target]) {
            return .failure(err)
        }
        guard let observed = smc.readBytes("BCLM")?.first, observed == target else {
            return .failure(SMCWriteError(message: "Firmware rejected BCLM write for \(target)%"))
        }
        return .success(())
    }
}
