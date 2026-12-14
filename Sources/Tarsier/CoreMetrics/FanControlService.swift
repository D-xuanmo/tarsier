import Foundation
import TarsierFanCore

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

/// 持久化风扇调速助手的安装与运行状态。
enum FanHelperStatus: Sendable, Equatable {
    /// 尚未安装系统级调速助手
    case notInstalled
    /// 已安装且按需 Socket 正常响应（跨重启免密）
    case installed(version: Int)
    /// 已安装但协议版本较旧，建议更新
    case needsUpdate(installedVersion: Int)
    /// 当前账户无权使用已安装的助手。
    case accessDenied
    /// 文件存在但后台服务未加载或 Socket 不可达（如被用户在系统登录项中禁用）
    case needsRepair

    var isReady: Bool {
        if case .installed = self { return true }
        return false
    }

    @MainActor
    var adjustmentHint: String {
        switch self {
        case .installed:
            return L10n.t("当前账户已启用免密调速。", "Passwordless fan control is enabled for this account.")
        case .accessDenied:
            return L10n.t("当前账户每次调速都需要管理员授权。", "This account requires administrator approval for each adjustment.")
        case .needsUpdate(let installedVersion):
            if installedVersion < 2 {
                return L10n.t("旧版助手未限制账户，请更新助手或将其移除。", "The old helper allows other accounts to adjust fans. Update or remove it.")
            }
            return L10n.t("有新版调速助手可用，请更新以应用最新修复。", "A newer fan helper is available. Update it to apply the latest fixes.")
        case .needsRepair:
            return L10n.t("调速助手未响应，请重新授权或移除助手。", "The fan helper is not responding. Repair or remove it.")
        case .notInstalled:
            return L10n.t("首次调速需要管理员授权安装助手。", "The first adjustment requires administrator approval to install the helper.")
        }
    }
}

/// 负责风扇转速写入与持久化免密助手管理：
/// 1. 已安装 `com.tarsier.fanhelper` 按需 LaunchDaemon 时，直接通过本地 Unix Socket 毫秒级无感写入 AppleSMC（跨重启免密）；
/// 2. 首次调节时通过一次原生管理员授权自动安装极简独立 Helper，后续调节与退出恢复自动不再弹窗；
/// 3. 保留 `--smc-fan-control` 自身 CLI 模式作为兜底（如开发态缺失 Helper 二进制或退出时未安装助手的场景）。
enum FanControlService {
    static let cliFlag = "--smc-fan-control"

    // MARK: - CLI Fallback Entry Point

    /// 若命令行包含 `--smc-fan-control`，执行完写入逻辑后返回退出码；否则返回 `nil` 走正常 GUI 启动流程。
    static func handleCLIIfNeeded(arguments: [String] = CommandLine.arguments) -> Int32? {
        guard let idx = arguments.firstIndex(of: cliFlag) else { return nil }
        let subArgs = Array(arguments[(idx + 1)...])
        guard let command = FanHelperCommand.decode(arguments: subArgs) else {
            fputs("Invalid fan control arguments.\n", stderr)
            return 2
        }
        if command == .ping {
            print("OK \(FanHelperProtocol.helperVersion)")
            return 0
        }
        let writer = SMCFanWriter()
        switch writer.execute(command) {
        case .success:
            return 0
        case .failure(let err):
            fputs("\(err.message)\n", stderr)
            return 1
        }
    }

    // MARK: - Helper Status & Discovery

    static func bundledHelperPath(
        bundleURL: URL = Bundle.main.bundleURL,
        executablePath: String? = Bundle.main.executablePath ?? CommandLine.arguments.first
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = [
            bundleURL
                .appendingPathComponent("Contents/Helpers/\(FanHelperProtocol.bundledHelperName)")
                .path
        ]
        if let exe = executablePath, !exe.isEmpty {
            let sibling = URL(fileURLWithPath: exe)
                .deletingLastPathComponent()
                .appendingPathComponent(FanHelperProtocol.bundledHelperName)
                .path
            candidates.append(sibling)
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    static func checkHelperStatusSync(
        helperPath: String = FanHelperProtocol.installedHelperPath,
        plistPath: String = FanHelperProtocol.launchDaemonPlistPath,
        socketPath: String = FanHelperProtocol.socketPath,
        timeoutSeconds: Double = 2.5
    ) -> FanHelperStatus {
        let fm = FileManager.default
        let hasBinary = fm.fileExists(atPath: helperPath)
        let hasPlist = fm.fileExists(atPath: plistPath)
        guard hasBinary || hasPlist else {
            return .notInstalled
        }
        guard hasBinary, hasPlist else {
            return .needsRepair
        }
        switch FanHelperSocketClient.send(.ping, socketPath: socketPath, timeoutSeconds: timeoutSeconds) {
        case .success(.ok(let version)):
            if version >= FanHelperProtocol.helperVersion {
                return .installed(version: version)
            }
            return .needsUpdate(installedVersion: version)
        case .failure(.socketUnavailable(let code)) where code == EACCES || code == EPERM:
            return .accessDenied
        case .success(.error(FanHelperProtocol.unauthorizedClient)):
            return .accessDenied
        case .success(.error), .failure:
            return .needsRepair
        }
    }

    static func queryHelperStatus() async -> FanHelperStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: checkHelperStatusSync())
            }
        }
    }

    // MARK: - GUI Fan Control Actions

    @MainActor
    static func restoreAllAuto() async -> FanControlResult {
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇恢复为 macOS 系统自动温控。",
            "Tarsier needs administrator privileges to restore automatic macOS fan control."
        )
        let installPrompt = installPromptForFirstUse()
        return await runCommand(.autoAll, installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
    }

    @MainActor
    static func restoreFanAuto(index: Int) async -> FanControlResult {
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇 \(index + 1) 恢复为系统自动温控。",
            "Tarsier needs administrator privileges to restore Fan \(index + 1) to automatic control."
        )
        let installPrompt = installPromptForFirstUse()
        return await runCommand(.autoFan(index: index), installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
    }

    @MainActor
    static func setAllPercent(_ percent: Double) async -> FanControlResult {
        let clamped = min(100, max(0, Int(round(percent))))
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇转速调整至 \(clamped)% 档位。",
            "Tarsier needs administrator privileges to set fan speed to \(clamped)%."
        )
        let installPrompt = installPromptForFirstUse()
        return await runCommand(.setAllPercent(Double(clamped)), installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
    }

    @MainActor
    static func setFanRPM(index: Int, rpm: Double) async -> FanControlResult {
        let rounded = Int(round(max(0, rpm)))
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限，将风扇 \(index + 1) 目标转速设为 \(rounded) RPM。",
            "Tarsier needs administrator privileges to set Fan \(index + 1) target speed to \(rounded) RPM."
        )
        let installPrompt = installPromptForFirstUse()
        return await runCommand(.setFanRPM(index: index, rpm: Double(rounded)), installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
    }

    @MainActor
    static func setAllFanRPMs(_ rpms: [Double]) async -> FanControlResult {
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限以应用自定义风扇转速。",
            "Tarsier needs administrator privileges to apply custom fan speeds."
        )
        let installPrompt = installPromptForFirstUse()
        return await runCommand(.setAllFanRPMs(rpms), installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
    }

    /// 退出应用时同步调用（供 `applicationShouldTerminate` 使用）：
    /// 若已安装免密助手，则直接通过 Socket 静默恢复系统自动温控，不弹密码框；
    /// 若尚未安装助手，则走单次提权恢复（不在退出流程中静默安装系统服务）。
    static func restoreAllAutoBlocking(prompt: String) -> FanControlResult {
        executeCommandSync(.autoAll, installPrompt: nil, fallbackPrompt: prompt)
    }

    // MARK: - Explicit Install / Uninstall (Settings)

    @MainActor
    static func installPersistentHelper() async -> FanControlResult {
        let prompt = installPromptForFirstUse()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = installHelperSync(prompt: prompt)
                continuation.resume(returning: res)
            }
        }
    }

    @MainActor
    static func uninstallPersistentHelper() async -> FanControlResult {
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，撤销并移除免密风扇调速助手。",
            "Tarsier needs administrator privileges to revoke and remove the fan control helper."
        )
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = uninstallHelperSync(prompt: prompt)
                continuation.resume(returning: res)
            }
        }
    }

    // MARK: - Internal Execution Pipeline

    @MainActor
    private static func installPromptForFirstUse() -> String {
        L10n.t(
            "Tarsier 需要管理员权限来安装或更新风扇调速助手。仅当前账户可免密调速，原有账户的授权将被替换。",
            "Tarsier needs administrator privileges to install or update the fan helper. Passwordless control will be limited to this account, replacing any previous authorization."
        )
    }

    private static func runCommand(
        _ command: FanHelperCommand,
        installPrompt: String,
        fallbackPrompt: String
    ) async -> FanControlResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = executeCommandSync(command, installPrompt: installPrompt, fallbackPrompt: fallbackPrompt)
                continuation.resume(returning: res)
            }
        }
    }

    private static func executeCommandSync(
        _ command: FanHelperCommand,
        installPrompt: String?,
        fallbackPrompt: String
    ) -> FanControlResult {
        // 旧助手收到写指令后才报告版本。先探测，防止在更新前把写指令交给旧助手。
        let status = checkHelperStatusSync()
        if !status.isReady {
            // 退出、其他账户已授权或开发环境缺少助手时，只申请本次操作的权限。
            guard let installPrompt, status != .accessDenied, bundledHelperPath() != nil else {
                return runOneShotPrivilegedSync(command: command, prompt: fallbackPrompt)
            }
            let installation = installHelperSync(prompt: installPrompt)
            guard installation == .success else { return installation }
        }

        switch FanHelperSocketClient.send(command, timeoutSeconds: 4.0) {
        case .success(.ok):
            return .success
        case .success(.error(let msg)):
            return .failure(msg)
        case .failure(let error):
            return .failure(error.message)
        }
    }

    static func buildInstallShellCommand(
        bundledHelperPath: String,
        tempPlistPath: String
    ) -> String {
        let label = FanHelperProtocol.label
        let helperDir = FanHelperProtocol.installedHelperDir
        let helperDst = FanHelperProtocol.installedHelperPath
        let daemonDir = FanHelperProtocol.launchDaemonsDir
        let plistDst = FanHelperProtocol.launchDaemonPlistPath
        let sockPath = FanHelperProtocol.socketPath

        let statements: [String] = [
            "set -e",
            "/bin/mkdir -p \(shellQuote(helperDir)) \(shellQuote(daemonDir))",
            "if /bin/launchctl print system/\(label) >/dev/null 2>&1; then /bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true; i=0; while /bin/launchctl print system/\(label) >/dev/null 2>&1 && [ $i -lt 20 ]; do /bin/sleep 0.1; i=$((i+1)); done; fi",
            "/bin/rm -f \(shellQuote(sockPath))",
            "/usr/bin/install -o root -g wheel -m 755 \(shellQuote(bundledHelperPath)) \(shellQuote(helperDst))",
            "(/usr/bin/xattr -d com.apple.quarantine \(shellQuote(helperDst)) >/dev/null 2>&1 || true)",
            "/usr/bin/install -o root -g wheel -m 644 \(shellQuote(tempPlistPath)) \(shellQuote(plistDst))",
            "(/bin/launchctl enable system/\(label) >/dev/null 2>&1 || true)",
            "(/bin/launchctl bootstrap system \(shellQuote(plistDst)) || (/bin/sleep 0.3 && /bin/launchctl bootstrap system \(shellQuote(plistDst))))"
        ]

        return statements.joined(separator: "; ")
    }

    static func buildUninstallShellCommand() -> String {
        let label = FanHelperProtocol.label
        let statements: [String] = [
            "(/bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true)",
            "/bin/rm -f \(shellQuote(FanHelperProtocol.launchDaemonPlistPath)) \(shellQuote(FanHelperProtocol.installedHelperPath)) \(shellQuote(FanHelperProtocol.socketPath)) \(shellQuote(FanHelperProtocol.logPath))"
        ]
        return statements.joined(separator: "; ")
    }

    private static func installHelperSync(prompt: String) -> FanControlResult {
        guard let helperSrc = bundledHelperPath() else {
            return .failure("Bundled \(FanHelperProtocol.bundledHelperName) binary not found")
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-fanhelper-install-\(UUID().uuidString)", isDirectory: true)
        let stagedHelperURL = stagingDir.appendingPathComponent(FanHelperProtocol.bundledHelperName)
        let stagedPlistURL = stagingDir.appendingPathComponent("com.tarsier.fanhelper.plist")
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            // 先由主进程复制到非 TCC 受限的临时目录，避免应用位于桌面/下载目录时 root 提权脚本读取 bundle 触发权限拦截
            try FileManager.default.copyItem(at: URL(fileURLWithPath: helperSrc), to: stagedHelperURL)
            // 提权前记录发起授权的账户，不能使用安装脚本的 root 身份。
            try FanHelperProtocol.launchDaemonPlistXML(authorizedUID: geteuid())
                .write(to: stagedPlistURL, atomically: true, encoding: .utf8)
        } catch {
            return .failure("Failed to stage fan helper files: \(error.localizedDescription)")
        }

        let shellCmd = buildInstallShellCommand(
            bundledHelperPath: stagedHelperURL.path,
            tempPlistPath: stagedPlistURL.path
        )
        let installResult = runPrivilegedShellSync(shellCmd, prompt: prompt)
        guard installResult == .success else {
            return installResult
        }

        // 首次调速与设置页安装都需确认当前账户能连接新版助手。
        // 新安装的 ad-hoc 签名二进制首次被 launchd 拉起时，syspolicyd 扫描可能耗时 1~2 秒，需留足超时与重试窗口。
        var lastStatus: FanHelperStatus = .needsRepair
        for attempt in 0..<20 {
            let status = checkHelperStatusSync(timeoutSeconds: 3.0)
            lastStatus = status
            switch status {
            case .installed:
                return .success
            case .accessDenied:
                return .failure("The current account cannot access the installed fan helper.")
            case .needsUpdate:
                if attempt >= 10 {
                    return .failure("The previous fan helper is still active. Please update it in Settings.")
                }
                Thread.sleep(forTimeInterval: 0.1)
            case .notInstalled, .needsRepair:
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        if case .needsUpdate = lastStatus {
            return .failure("The previous fan helper is still active. Please update it in Settings.")
        }
        return .failure("Helper installed, but background daemon socket did not respond. Please allow Tarsier in System Settings → Login Items.")
    }

    private static func uninstallHelperSync(prompt: String) -> FanControlResult {
        runPrivilegedShellSync(buildUninstallShellCommand(), prompt: prompt)
    }

    private static func runOneShotPrivilegedSync(command: FanHelperCommand, prompt: String) -> FanControlResult {
        let exePath = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        guard !exePath.isEmpty, FileManager.default.isExecutableFile(atPath: exePath) else {
            return .failure("Executable path unavailable")
        }
        let shellParts = ([exePath, cliFlag] + command.cliArguments).map(shellQuote)
        let shellCmd = shellParts.joined(separator: " ")
        return runPrivilegedShellSync(shellCmd, prompt: prompt)
    }

    private static func runPrivilegedShellSync(_ shellCmd: String, prompt: String) -> FanControlResult {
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
        return .failure(errText.isEmpty ? "Privileged command failed (exit \(proc.terminationStatus))" : errText)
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

/// 独立可观察的风扇免密助手状态管理器（供设置页与风扇卡片订阅，避免触发高频采样重绘）。
@MainActor
final class FanHelperManager: ObservableObject {
    static let shared = FanHelperManager()

    @Published private(set) var status: FanHelperStatus = .notInstalled
    @Published private(set) var isBusy: Bool = false

    private init() {}

    func refreshStatus() {
        Task { @MainActor in
            let next = await FanControlService.queryHelperStatus()
            if self.status != next {
                self.status = next
            }
        }
    }

    func installOrRepair(feedback: (@MainActor (String) -> Void)? = nil) {
        guard !isBusy else { return }
        isBusy = true
        Task { @MainActor in
            let result = await FanControlService.installPersistentHelper()
            let updatedStatus = await FanControlService.queryHelperStatus()
            self.status = updatedStatus
            self.isBusy = false
            switch result {
            case .success:
                feedback?(L10n.t("已启用免密风扇调速，后续调节无需再输密码", "Passwordless fan control enabled"))
            case .cancelled:
                break
            case .failure(let msg):
                feedback?(L10n.t("授权安装失败：\(msg)", "Helper setup failed: \(msg)"))
            }
        }
    }

    func uninstall(feedback: (@MainActor (String) -> Void)? = nil) {
        guard !isBusy else { return }
        isBusy = true
        Task { @MainActor in
            let result = await FanControlService.uninstallPersistentHelper()
            let updatedStatus = await FanControlService.queryHelperStatus()
            self.status = updatedStatus
            self.isBusy = false
            switch result {
            case .success:
                feedback?(L10n.t("已撤销并移除风扇调速助手", "Fan control helper revoked and removed"))
            case .cancelled:
                break
            case .failure(let msg):
                feedback?(L10n.t("移除失败：\(msg)", "Helper removal failed: \(msg)"))
            }
        }
    }
}
