import Foundation
import IOKit

enum FanControlPreset: String, CaseIterable, Identifiable {
    case auto = "auto"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case max = "max"

    var id: String { rawValue }

    var speedPercent: Double? {
        switch self {
        case .auto: return nil
        case .low: return 25
        case .medium: return 50
        case .high: return 75
        case .max: return 100
        }
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .auto: return L10n.t("系统自动", "Auto")
        case .low: return L10n.t("低速", "Low")
        case .medium: return L10n.t("中速", "Medium")
        case .high: return L10n.t("高速", "High")
        case .max: return L10n.t("全速", "Max")
        }
    }
}

enum FanControlResult: Sendable, Equatable {
    case success
    case cancelled
    case failure(String)
}

/// 负责风扇转速写入：
/// 1. 进程入口若带 `--smc-fan-control` 参数，直接以无界面 CLI 模式执行 AppleSMC 写入后退出；
/// 2. 主应用界面通过 macOS 原生管理员授权弹窗按需调用自身 CLI 模式，无需常驻后台 root 守护进程。
enum FanControlService {
    static let cliFlag = "--smc-fan-control"

    // MARK: - CLI Entry Point (Runs as root via administrator privileges)

    /// 若命令行包含 `--smc-fan-control`，执行完写入逻辑后返回退出码；否则返回 `nil` 走正常 GUI 启动流程。
    static func handleCLIIfNeeded(arguments: [String] = CommandLine.arguments) -> Int32? {
        guard let idx = arguments.firstIndex(of: cliFlag) else { return nil }
        let subArgs = Array(arguments[(idx + 1)...])
        guard let action = subArgs.first else {
            fputs("Missing fan control subcommand.\n", stderr)
            return 2
        }

        let writer = SMCFanWriter()
        let result: Result<Void, SMCWriteError>
        switch action {
        case "auto":
            if subArgs.count >= 2, let fanIndex = Int(subArgs[1]) {
                result = writer.setAuto(fanIndex: fanIndex)
            } else {
                result = writer.setAllAuto()
            }
        case "set-percent":
            guard subArgs.count >= 2, let pct = Double(subArgs[1]), pct.isFinite else {
                fputs("Invalid percent argument.\n", stderr)
                return 2
            }
            result = writer.setAllPercent(pct)
        case "set-rpm":
            guard subArgs.count >= 3,
                  let fanIndex = Int(subArgs[1]),
                  let rpm = Double(subArgs[2]),
                  rpm.isFinite else {
                fputs("Invalid set-rpm arguments.\n", stderr)
                return 2
            }
            result = writer.setManualRPM(fanIndex: fanIndex, targetRPM: rpm)
        case "set-all-rpm":
            guard subArgs.count >= 2 else {
                fputs("Missing rpm list argument.\n", stderr)
                return 2
            }
            let rpms = subArgs[1].split(separator: ",").compactMap { Double($0) }
            guard !rpms.isEmpty else {
                fputs("Invalid rpm list.\n", stderr)
                return 2
            }
            result = writer.setAllManualRPMs(rpms)
        default:
            fputs("Unknown subcommand: \(action)\n", stderr)
            return 2
        }

        switch result {
        case .success:
            return 0
        case .failure(let err):
            fputs("\(err.message)\n", stderr)
            return 1
        }
    }

    // MARK: - GUI Privileged Invoker

    @MainActor
    static func restoreAllAuto() async -> FanControlResult {
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇恢复为 macOS 系统自动温控。",
            "Tarsier needs administrator privileges to restore automatic macOS fan control."
        )
        return await runPrivileged(cliArgs: ["auto"], prompt: prompt)
    }

    @MainActor
    static func restoreFanAuto(index: Int) async -> FanControlResult {
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇 \(index + 1) 恢复为系统自动温控。",
            "Tarsier needs administrator privileges to restore Fan \(index + 1) to automatic control."
        )
        return await runPrivileged(cliArgs: ["auto", "\(index)"], prompt: prompt)
    }

    @MainActor
    static func setAllPercent(_ percent: Double) async -> FanControlResult {
        let clamped = min(100, max(0, Int(round(percent))))
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇转速调整至 \(clamped)% 档位。",
            "Tarsier needs administrator privileges to set fan speed to \(clamped)%."
        )
        return await runPrivileged(cliArgs: ["set-percent", "\(clamped)"], prompt: prompt)
    }

    @MainActor
    static func setFanRPM(index: Int, rpm: Double) async -> FanControlResult {
        let rounded = Int(round(max(0, rpm)))
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇 \(index + 1) 目标转速设为 \(rounded) RPM。",
            "Tarsier needs administrator privileges to set Fan \(index + 1) target speed to \(rounded) RPM."
        )
        return await runPrivileged(cliArgs: ["set-rpm", "\(index)", "\(rounded)"], prompt: prompt)
    }

    @MainActor
    static func setAllFanRPMs(_ rpms: [Double]) async -> FanControlResult {
        let list = rpms.map { "\(Int(round(max(0, $0))))" }.joined(separator: ",")
        let prompt = L10n.t(
            "Tarsier 需要管理员权限以应用自定义风扇转速。",
            "Tarsier needs administrator privileges to apply custom fan speeds."
        )
        return await runPrivileged(cliArgs: ["set-all-rpm", list], prompt: prompt)
    }

    /// 退出应用时同步调用（供 `applicationShouldTerminate` 使用）
    static func restoreAllAutoBlocking(prompt: String) -> FanControlResult {
        runPrivilegedSync(cliArgs: ["auto"], prompt: prompt)
    }

    private static func runPrivileged(cliArgs: [String], prompt: String) async -> FanControlResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = runPrivilegedSync(cliArgs: cliArgs, prompt: prompt)
                continuation.resume(returning: res)
            }
        }
    }

    private static func runPrivilegedSync(cliArgs: [String], prompt: String) -> FanControlResult {
        let exePath = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        guard !exePath.isEmpty, FileManager.default.isExecutableFile(atPath: exePath) else {
            return .failure("Executable path unavailable")
        }

        let shellParts = ([exePath, cliFlag] + cliArgs).map(shellQuote)
        let shellCmd = shellParts.joined(separator: " ")
        let appleScript = "do shell script \"\(escapeAppleScript(shellCmd))\" with prompt \"\(escapeAppleScript(prompt))\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return .failure(error.localizedDescription)
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if proc.terminationStatus == 0 {
            return .success
        }

        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if errText.contains("-128") || errText.localizedCaseInsensitiveContains("User canceled") || errText.contains("用户已取消") {
            return .cancelled
        }
        return .failure(errText.isEmpty ? "SMC write failed (exit \(proc.terminationStatus))" : errText)
    }

    private static func shellQuote(_ arg: String) -> String {
        "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapeAppleScript(_ str: String) -> String {
        str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Low-Level AppleSMC Fan Writer (Used Exclusively in Root CLI Mode)

private struct SMCWriteError: Error {
    let message: String
}

private final class SMCFanWriter {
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

    deinit {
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
        guard let spec = getKeyInfo("FNum"), let v = decodeNumeric(spec) else { return 0 }
        return min(8, max(0, Int(round(v))))
    }

    private func fanBounds(index: Int) -> (minRPM: Double, maxRPM: Double) {
        let minVal = getKeyInfo("F\(index)Mn").flatMap(decodeNumeric) ?? 1000.0
        let maxVal = getKeyInfo("F\(index)Mx").flatMap(decodeNumeric) ?? 6000.0
        let safeMin = max(500.0, minVal)
        let safeMax = max(safeMin, min(12000.0, maxVal))
        return (safeMin, safeMax)
    }

    private func setThermalUnlockIfPresent(_ unlocked: Bool) {
        guard let ftstSpec = getKeyInfo("Ftst"),
              let payload = encodeNumeric(unlocked ? 1.0 : 0.0, spec: ftstSpec) else {
            return
        }
        _ = writeBytes(ftstSpec, payload: payload)
    }

    private func setMode(fanIndex: Int, manual: Bool) -> Result<Void, SMCWriteError> {
        if let mdSpec = getKeyInfo("F\(fanIndex)Md") {
            guard let payload = encodeNumeric(manual ? 1.0 : 0.0, spec: mdSpec) else {
                return .failure(SMCWriteError(message: "Unsupported F\(fanIndex)Md type: \(mdSpec.type)"))
            }
            return writeBytes(mdSpec, payload: payload)
        }
        if let fsSpec = getKeyInfo("FS! ") {
            let currentMask = Int(round(decodeNumeric(fsSpec) ?? 0))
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

    func setManualRPM(fanIndex: Int, targetRPM: Double) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard fanIndex >= 0, fanIndex < count else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        setThermalUnlockIfPresent(true)
        if case .failure(let e) = setMode(fanIndex: fanIndex, manual: true) { return .failure(e) }
        return writeTargetRPM(fanIndex: fanIndex, rpm: targetRPM)
    }

    func setAllPercent(_ percent: Double) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "No physical fans detected"))
        }
        let ratio = min(1.0, max(0.0, percent / 100.0))
        setThermalUnlockIfPresent(true)
        for idx in 0..<count {
            let (minRPM, maxRPM) = fanBounds(index: idx)
            let target = minRPM + (maxRPM - minRPM) * ratio
            if case .failure(let e) = setMode(fanIndex: idx, manual: true) { return .failure(e) }
            if case .failure(let e) = writeTargetRPM(fanIndex: idx, rpm: target) { return .failure(e) }
        }
        return .success(())
    }

    func setAllManualRPMs(_ rpms: [Double]) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else {
            return .failure(SMCWriteError(message: "No physical fans detected"))
        }
        setThermalUnlockIfPresent(true)
        for idx in 0..<min(count, rpms.count) {
            if case .failure(let e) = setMode(fanIndex: idx, manual: true) { return .failure(e) }
            if case .failure(let e) = writeTargetRPM(fanIndex: idx, rpm: rpms[idx]) { return .failure(e) }
        }
        return .success(())
    }

    func setAuto(fanIndex: Int) -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard fanIndex >= 0, fanIndex < count else {
            return .failure(SMCWriteError(message: "Fan index \(fanIndex) out of range (count=\(count))"))
        }
        if case .failure(let e) = setMode(fanIndex: fanIndex, manual: false) { return .failure(e) }
        // 若所有风扇均已恢复自动，则释放 Ftst 锁
        let anyManual = (0..<count).contains { idx in
            if let mdSpec = getKeyInfo("F\(idx)Md"), let v = decodeNumeric(mdSpec) {
                return Int(round(v)) != 0
            }
            return false
        }
        if !anyManual {
            setThermalUnlockIfPresent(false)
        }
        return .success(())
    }

    func setAllAuto() -> Result<Void, SMCWriteError> {
        if case .failure(let e) = openSMC() { return .failure(e) }
        let count = fanCount()
        guard count > 0 else { return .success(()) }
        for idx in 0..<count {
            if case .failure(let e) = setMode(fanIndex: idx, manual: false) { return .failure(e) }
        }
        setThermalUnlockIfPresent(false)
        return .success(())
    }
}
