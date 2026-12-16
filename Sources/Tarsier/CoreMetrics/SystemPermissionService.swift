import Foundation
import AppKit
import ApplicationServices
import Combine
import Darwin
import TarsierFanCore

enum SystemPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case fullDiskAccess
    case accessibility
    case inputMonitoring

    var id: String { rawValue }

    /// 对应 `tccutil reset <service>` 需要清理的 TCC 服务名列表
    var tccResetServiceNames: [String] {
        switch self {
        case .fullDiskAccess:
            return ["SystemPolicyAllFiles"]
        case .accessibility:
            return ["Accessibility", "ListenEvent"]
        case .inputMonitoring:
            return ["ListenEvent"]
        }
    }

    /// 授权后 macOS 是否通常要求彻底退出并重新打开应用才会对当前进程生效
    var requiresAppRelaunchAfterGrant: Bool {
        switch self {
        case .fullDiskAccess, .inputMonitoring:
            return true
        case .accessibility:
            return false
        }
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .fullDiskAccess:
            return L10n.t("完全磁盘访问权限", "Full Disk Access")
        case .accessibility:
            return L10n.t("辅助功能权限", "Accessibility")
        case .inputMonitoring:
            return L10n.t("输入监控权限", "Input Monitoring")
        }
    }

    @MainActor
    var localizedDescription: String {
        switch self {
        case .fullDiskAccess:
            return L10n.t(
                "用于存储空间全盘目录穿透时读取受保护的系统与用户数据目录（如邮件、Safari 与部分 Library 子目录）",
                "Allows Storage analysis to inspect protected user and system folders (e.g. Mail, Safari, and protected Library directories)"
            )
        case .accessibility:
            return L10n.t(
                "用于实用工具箱中的「清洁键盘锁」临时拦截键盘输入",
                "Required by the Keyboard Cleaning Lock tool to temporarily intercept keyboard input"
            )
        case .inputMonitoring:
            return L10n.t(
                "部分 macOS 版本在拦截键盘与媒体键时需要同时勾选输入监控权限",
                "Required on some macOS versions alongside Accessibility when intercepting keyboard and media keys"
            )
        }
    }

    @MainActor
    var localizedTroubleshootingHint: String {
        switch self {
        case .fullDiskAccess:
            return L10n.t(
                "授权后需彻底重启 Tarsier 生效；本地重编后若开关已开仍无效，可点「已开启仍无效？」重置旧记录",
                "Relaunch Tarsier after granting; if already ON after a rebuild, use \"Already enabled?\" to reset stale TCC records"
            )
        case .accessibility:
            return L10n.t(
                "由独立的「Tarsier 键盘锁」持有，一次授权后更新 Tarsier 主程序无需重新勾选；若已开启仍无效可点重置旧记录",
                "Held by the standalone Tarsier KeyLock helper so future Tarsier updates don't require re-authorization"
            )
        case .inputMonitoring:
            return L10n.t(
                "由独立的「Tarsier 键盘锁」持有，部分系统拦截媒体键时需要勾选，更新主程序后自动保留",
                "Held by the standalone Tarsier KeyLock helper for media key interception and preserved across updates"
            )
        }
    }

    @MainActor
    var localizedResetAdminPrompt: String {
        switch self {
        case .fullDiskAccess:
            return L10n.t(
                "Tarsier 需要管理员权限以清理旧版本残留的「完全磁盘访问权限」签名记录（清理后重新添加并重启 Tarsier 即可生效）。",
                "Tarsier needs administrator privileges to reset stale Full Disk Access records from previous builds."
            )
        case .accessibility:
            return L10n.t(
                "Tarsier 需要管理员权限以清理旧版本残留的「辅助功能」签名记录（清理后重新勾选一次即可生效）。",
                "Tarsier needs administrator privileges to reset stale Accessibility permission records from previous builds."
            )
        case .inputMonitoring:
            return L10n.t(
                "Tarsier 需要管理员权限以清理旧版本残留的「输入监控」签名记录（清理后重新勾选并重启即可生效）。",
                "Tarsier needs administrator privileges to reset stale Input Monitoring permission records from previous builds."
            )
        }
    }

    @MainActor
    var localizedResetSuccessMessage: String {
        switch self {
        case .fullDiskAccess:
            return L10n.t(
                "已清理旧签名记录，请在系统设置「完全磁盘访问权限」中重新添加 Tarsier 并重启应用",
                "Cleared stale TCC record — re-add Tarsier in Full Disk Access and relaunch"
            )
        case .accessibility:
            return L10n.t(
                "已清理旧签名记录，请在系统设置「辅助功能」中重新添加并勾选「Tarsier 键盘锁」",
                "Cleared stale TCC record — re-add and enable Tarsier KeyLock in Accessibility"
            )
        case .inputMonitoring:
            return L10n.t(
                "已清理旧签名记录，请在系统设置「输入监控」中重新添加并勾选「Tarsier 键盘锁」",
                "Cleared stale TCC record — re-add and enable Tarsier KeyLock in Input Monitoring"
            )
        }
    }

    @MainActor
    var localizedResetFallbackMessage: String {
        let target = usesKeyLockHelper ? L10n.t(KeyLockProtocol.displayNameZh, KeyLockProtocol.displayNameEn) : "Tarsier"
        return L10n.t(
            "未能完成自动重置，请在系统设置中移除并重新添加「\(target)」",
            "Reset incomplete. Remove and re-add \(target) in System Settings."
        )
    }

    @MainActor
    var usesKeyLockHelper: Bool {
        (self == .accessibility || self == .inputMonitoring) && KeyLockHelperManager.shared.isHelperAvailable
    }

    var systemSettingsURL: URL? {
        switch self {
        case .fullDiskAccess:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .inputMonitoring:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        }
    }
}

enum SystemPermissionStatus: Equatable, Sendable {
    case granted
    case notGranted
    case unknown

    @MainActor
    var localizedTitle: String {
        switch self {
        case .granted: return L10n.t("已授权", "Granted")
        case .notGranted: return L10n.t("未授权", "Not Granted")
        case .unknown: return L10n.t("未知", "Unknown")
        }
    }
}

/// 跨模块统一系统权限检测、TCC 重置与设置跳转底层服务（只读无弹窗探测，绝不触发桌面/文稿 TCC 弹窗）
enum SystemPermissionService {
    struct FullDiskAccessProbeTarget: Equatable, Sendable {
        let path: String
        let isDirectory: Bool
    }

    enum ProbeOutcome: Equatable, Sendable {
        case accessible
        case permissionDenied
        case unavailable
    }

    /// 不会触发桌面/文稿/相册等系统隐私弹窗的受 FDA 保护探测目标列表
    static func defaultFullDiskAccessProbeTargets(homeDirectory: String = NSHomeDirectory()) -> [FullDiskAccessProbeTarget] {
        let home = homeDirectory as NSString
        return [
            FullDiskAccessProbeTarget(path: "/Library/Application Support/com.apple.TCC/TCC.db", isDirectory: false),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"), isDirectory: false),
            FullDiskAccessProbeTarget(path: "/Library/Preferences/com.apple.TimeMachine.plist", isDirectory: false),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Safari/Bookmarks.plist"), isDirectory: false),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Safari/CloudTabs.db"), isDirectory: false),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Safari"), isDirectory: true),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Mail"), isDirectory: true),
            FullDiskAccessProbeTarget(path: home.appendingPathComponent("Library/Messages"), isDirectory: true)
        ]
    }

    /// 以实际只读 `open(O_RDONLY)` / `opendir` 探测目标，直接走内核 TCC 校验（比 `access(R_OK)` 更准确）
    static func probeFullDiskAccessTarget(_ target: FullDiskAccessProbeTarget) -> ProbeOutcome {
        if target.isDirectory {
            if let dir = opendir(target.path) {
                closedir(dir)
                return .accessible
            }
            let err = errno
            return (err == EPERM || err == EACCES) ? .permissionDenied : .unavailable
        } else {
            let fd = open(target.path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return .accessible
            }
            let err = errno
            return (err == EPERM || err == EACCES) ? .permissionDenied : .unavailable
        }
    }

    /// 聚合多个受 FDA 保护路径的探测结果：任一可读即判定已授权；否则只要命中 `EPERM`/`EACCES` 即未授权
    static func evaluateFullDiskAccess(
        targets: [FullDiskAccessProbeTarget],
        probe: (FullDiskAccessProbeTarget) -> ProbeOutcome
    ) -> SystemPermissionStatus {
        var sawPermissionDenied = false
        for target in targets {
            switch probe(target) {
            case .accessible:
                return .granted
            case .permissionDenied:
                sawPermissionDenied = true
            case .unavailable:
                continue
            }
        }
        return sawPermissionDenied ? .notGranted : .unknown
    }

    /// 探测完全磁盘访问权限（FDA）：
    /// 仅以只读方式探测 TCC 数据库或受 FDA 保护路径，不会触发桌面/文稿 TCC 弹窗。
    static func checkFullDiskAccess() -> SystemPermissionStatus {
        evaluateFullDiskAccess(
            targets: defaultFullDiskAccessProbeTargets(),
            probe: probeFullDiskAccessTarget
        )
    }

    /// 探测辅助功能权限（不弹出系统提示框）
    static func checkAccessibility() -> SystemPermissionStatus {
        AXIsProcessTrusted() ? .granted : .notGranted
    }

    /// 探测输入监控权限（不弹出系统提示框）
    static func checkInputMonitoring() -> SystemPermissionStatus {
        CGPreflightListenEventAccess() ? .granted : .notGranted
    }

    /// 触发系统原生辅助功能登记提示，将当前二进制注册到系统设置列表
    @discardableResult
    static func requestAccessibilityWithPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// 触发系统原生输入监控授权登记
    @discardableResult
    static func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    /// 生成统一的 `tccutil reset` 命令（用于清理本地 ad-hoc 重编后残留的旧签名记录）
    static func buildResetCommand(
        for kind: SystemPermissionKind,
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.tarsier.monitor"
    ) -> String {
        let quotedID = SystemToolCommandRunner.shellQuote(bundleIdentifier)
        return kind.tccResetServiceNames
            .map { "/usr/bin/tccutil reset \($0) \(quotedID)" }
            .joined(separator: " && ")
    }

    static func buildKeyLockResetCommand(
        for kind: SystemPermissionKind,
        mainID: String = Bundle.main.bundleIdentifier ?? "com.tarsier.monitor"
    ) -> String {
        let helper = buildResetCommand(for: kind, bundleIdentifier: KeyLockProtocol.bundleIdentifier)
        let main = buildResetCommand(for: kind, bundleIdentifier: mainID)
        return "\(helper) && \(main)"
    }

    /// 统一清理指定 TCC 权限的旧签名记录，并在完成后打开对应系统设置页
    @MainActor
    static func resetRecordAndPrompt(
        for kind: SystemPermissionKind,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let useKeyLockHelper = kind.usesKeyLockHelper
        if useKeyLockHelper, KeyLockHelperManager.shared.ensureInstalled() == nil {
            openSystemSettings(for: kind)
            completion(false)
            return
        }
        let cmd = useKeyLockHelper ? buildKeyLockResetCommand(for: kind) : buildResetCommand(for: kind)
        let prompt = kind.localizedResetAdminPrompt

        DispatchQueue.global(qos: .userInitiated).async {
            let res = SystemToolCommandRunner.runAdministratorShell(cmd, prompt: prompt)
            Task { @MainActor in
                let succeeded = (res.exitCode == 0)
                if succeeded, kind == .accessibility {
                    if useKeyLockHelper {
                        KeyLockHelperManager.shared.requestAccessibilityPrompt()
                    } else {
                        _ = requestAccessibilityWithPrompt()
                    }
                } else if succeeded, kind == .inputMonitoring {
                    if useKeyLockHelper {
                        KeyLockHelperManager.shared.requestInputMonitoringPrompt()
                    } else {
                        _ = requestInputMonitoring()
                    }
                }
                openSystemSettings(for: kind)
                completion(succeeded)
            }
        }
    }

    /// 兼容旧调用入口
    @MainActor
    static func resetAccessibilityRecordAndPrompt(completion: @escaping @MainActor (Bool) -> Void) {
        resetRecordAndPrompt(for: .accessibility, completion: completion)
    }

    static func status(for kind: SystemPermissionKind) -> SystemPermissionStatus {
        switch kind {
        case .fullDiskAccess:
            return checkFullDiskAccess()
        case .accessibility:
            return checkAccessibility()
        case .inputMonitoring:
            return checkInputMonitoring()
        }
    }

    @MainActor
    static func openSystemSettings(for kind: SystemPermissionKind) {
        if let url = kind.systemSettingsURL, NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }

    /// 启动独立短生命周期脚本：等待当前 PID 退出后重新拉起当前 `.app` Bundle
    static func spawnDetachedRelaunch(oldPID: Int32, targetAppURL: URL) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-perm-relaunch-\(UUID().uuidString).sh")

        let script = """
        #!/bin/sh
        OLD_PID="$1"
        TARGET_APP="$2"
        SELF_SCRIPT="$0"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        sleep 0.3

        /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || /usr/bin/open "$TARGET_APP" >/dev/null 2>&1
        rm -f "$SELF_SCRIPT"
        exit 0
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path, String(oldPID), targetAppURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }
}

/// 全局唯一系统权限状态中心：
/// 统一持有三类 TCC 权限状态、应用激活自动刷新、设置跳转、旧 TCC 记录重置与重启生效流程，
/// 供设置页、存储空间与实用工具箱共享同一份状态与交互。
@MainActor
final class SystemPermissionCenter: ObservableObject {
    static let shared = SystemPermissionCenter()

    @Published private(set) var fullDiskAccessStatus: SystemPermissionStatus = .unknown
    @Published private(set) var accessibilityStatus: SystemPermissionStatus = .unknown
    @Published private(set) var inputMonitoringStatus: SystemPermissionStatus = .unknown
    /// 记录本次运行中已跳转过系统设置、授权后通常需要重启生效的权限
    @Published private(set) var pendingRelaunchKinds: Set<SystemPermissionKind> = []
    /// 正在执行 TCC 清理的权限集合（防止重复触发管理员弹窗）
    @Published private(set) var resettingKinds: Set<SystemPermissionKind> = []
    /// 当前是否正在由权限中心发起重启（用于避免退出时重复弹温控确认框）
    private(set) var isRelaunching: Bool = false

    private var activationObserver: NSObjectProtocol?

    private init() {
        refreshAll()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    func status(for kind: SystemPermissionKind) -> SystemPermissionStatus {
        switch kind {
        case .fullDiskAccess: return fullDiskAccessStatus
        case .accessibility: return accessibilityStatus
        case .inputMonitoring: return inputMonitoringStatus
        }
    }

    func isResetting(_ kind: SystemPermissionKind) -> Bool {
        resettingKinds.contains(kind)
    }

    func applyKeyLockHelperState(_ state: KeyLockStatePayload) {
        let ax: SystemPermissionStatus = state.accessibilityGranted ? .granted : .notGranted
        let im: SystemPermissionStatus = state.inputMonitoringGranted ? .granted : .notGranted
        if accessibilityStatus != ax { accessibilityStatus = ax }
        if inputMonitoringStatus != im { inputMonitoringStatus = im }
        if ax == .granted { pendingRelaunchKinds.remove(.accessibility) }
        if im == .granted { pendingRelaunchKinds.remove(.inputMonitoring) }
    }

    func refresh(_ kind: SystemPermissionKind) {
        if kind.usesKeyLockHelper {
            if let cached = KeyLockHelperManager.shared.readLatestState() {
                applyKeyLockHelperState(cached)
            } else {
                if kind == .accessibility && accessibilityStatus == .unknown {
                    accessibilityStatus = .notGranted
                } else if kind == .inputMonitoring && inputMonitoringStatus == .unknown {
                    inputMonitoringStatus = .notGranted
                }
            }
            KeyLockHelperManager.shared.requestProbe()
            return
        }

        let latest = SystemPermissionService.status(for: kind)
        switch kind {
        case .fullDiskAccess:
            if fullDiskAccessStatus != latest { fullDiskAccessStatus = latest }
        case .accessibility:
            if accessibilityStatus != latest { accessibilityStatus = latest }
        case .inputMonitoring:
            if inputMonitoringStatus != latest { inputMonitoringStatus = latest }
        }
        if latest == .granted {
            pendingRelaunchKinds.remove(kind)
        }
    }

    func refreshAll() {
        for kind in SystemPermissionKind.allCases {
            refresh(kind)
        }
    }

    /// 统一打开对应权限的系统设置页，并按需弹出贴合系统设置底部的拖拽授权引导浮层
    func openSystemSettings(
        for kind: SystemPermissionKind,
        promptIfSupported: Bool = true,
        showDragGuide: Bool? = nil
    ) {
        let useHelper = (kind == .accessibility || kind == .inputMonitoring)
            && KeyLockHelperManager.shared.ensureInstalled() != nil
        if promptIfSupported {
            switch kind {
            case .accessibility:
                if useHelper {
                    KeyLockHelperManager.shared.requestAccessibilityPrompt()
                } else {
                    _ = SystemPermissionService.requestAccessibilityWithPrompt()
                }
            case .inputMonitoring:
                if useHelper {
                    KeyLockHelperManager.shared.requestInputMonitoringPrompt()
                } else {
                    _ = SystemPermissionService.requestInputMonitoring()
                }
            case .fullDiskAccess:
                break
            }
        }
        let notGranted = status(for: kind) != .granted
        if kind.requiresAppRelaunchAfterGrant && !useHelper && notGranted {
            pendingRelaunchKinds.insert(kind)
        }
        SystemPermissionService.openSystemSettings(for: kind)
        if showDragGuide ?? notGranted {
            PermissionDragGuideWindowController.shared.show(for: kind)
        }
    }

    /// 统一重置指定 TCC 权限的旧签名记录并打开系统设置页（默认同时弹出拖拽引导浮层方便立即重新拖入）
    func resetRecord(
        for kind: SystemPermissionKind,
        showGuide: Bool = true,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        guard !resettingKinds.contains(kind) else { return }
        resettingKinds.insert(kind)

        SystemPermissionService.resetRecordAndPrompt(for: kind) { [weak self] succeeded in
            guard let self else {
                completion?(succeeded)
                return
            }
            self.resettingKinds.remove(kind)
            if succeeded && kind.requiresAppRelaunchAfterGrant && !kind.usesKeyLockHelper {
                self.pendingRelaunchKinds.insert(kind)
            }
            self.refreshAll()
            if showGuide {
                PermissionDragGuideWindowController.shared.show(for: kind)
            }
            completion?(succeeded)
        }
    }

    /// 安全重启当前 `.app` Bundle（先经过温控退出确认，再拉起新实例并终止当前进程）
    @discardableResult
    func relaunchApplication() -> Bool {
        guard !isRelaunching, !AppUpdateManager.shared.isInstalling else { return false }
        let appURL = Bundle.main.bundleURL.standardizedFileURL
        guard appURL.pathExtension == "app" else { return false }
        guard TarsierAppDelegate.confirmFanControlBeforeQuit() == .terminateNow else { return false }

        do {
            try SystemPermissionService.spawnDetachedRelaunch(
                oldPID: ProcessInfo.processInfo.processIdentifier,
                targetAppURL: appURL
            )
            PermissionDragGuideWindowController.shared.close()
            isRelaunching = true
            NSApp.terminate(nil)
            return true
        } catch {
            isRelaunching = false
            return false
        }
    }
}
