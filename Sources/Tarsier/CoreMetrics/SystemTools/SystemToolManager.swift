import Foundation
import Combine
import TarsierFanCore

/// 实用工具箱独立低频状态中心（完全脱离高频监控刷新循环）
@MainActor
final class SystemToolManager: ObservableObject {
    static let shared = SystemToolManager()

    private static let pinnedDefaultsKey = "tarsier_toolbox_pinned_ids"

    private let keepAwakeService = KeepAwakeService()
    private let keyboardLockService = KeyboardCleaningLockService()
    private let chargeLimitService = BatteryChargeLimitService()
    private let executionQueue = DispatchQueue(label: "com.tarsier.systemtools.exec", qos: .userInitiated)

    // MARK: - Stateful Tool States

    @Published var isChargeLimitEnabled: Bool = false
    @Published var chargeLimitPercent: Int = 80
    @Published var chargeLimitHysteresis: Int = 5
    @Published var isChargeLimitTopUpActive: Bool = false
    @Published var chargeLimitThermalPauseEnabled: Bool = false
    @Published var chargeLimitThermalPauseThresholdC: Double = 40.0
    @Published var chargeLimitRestoreOnQuit: Bool = true
    @Published var chargeLimitCapability: SMCBatteryCapability = .unsupported
    @Published var chargeLimitPhase: ChargeLimitPhase = .disabled
    @Published var chargeLimitConflicts: [String] = []
    @Published var isChargeLimitBusy: Bool = false
    @Published var chargeLimitLastError: String? = nil

    @Published var isKeyboardLocked: Bool = false
    @Published var keyboardBlockedKeys: Int = 0
    @Published var keyboardRemainingSeconds: Int? = nil
    @Published var keyboardLockDuration: KeyboardLockDuration = .seconds60

    @Published var isKeepAwakeActive: Bool = false
    @Published var keepAwakeMode: KeepAwakeMode = .systemAndDisplay
    @Published var keepAwakeDuration: KeepAwakeDuration = .hour1
    @Published var keepAwakeRemainingSeconds: Int? = nil

    @Published var isDesktopIconsHidden: Bool = false
    @Published var isShowHiddenFilesEnabled: Bool = false

    // MARK: - Proxy Inspector & Running States

    @Published var proxySnapshots: [SystemProxySnapshot] = []
    @Published private(set) var proxyReadError: String?
    @Published var isInspectingProxies: Bool = false
    @Published var clearingProxyServiceName: String? = nil
    @Published var runningToolIDs: Set<SystemToolID> = []
    @Published var lastFeedbackByTool: [SystemToolID: (message: String, isError: Bool)] = [:]
    @Published var pinnedToolIDs: Set<SystemToolID> = []

    var onToast: ((String) -> Void)?

    /// 当前持续生效的工具数量（用于侧边栏徽章与顶栏状态胶囊）
    var activeStatefulCount: Int {
        var count = 0
        if isChargeLimitEnabled { count += 1 }
        if isKeyboardLocked { count += 1 }
        if isKeepAwakeActive { count += 1 }
        if isDesktopIconsHidden { count += 1 }
        return count
    }

    var activeProxyCount: Int {
        proxySnapshots.filter(\.hasAnyActiveProxy).count
    }

    private init() {
        loadPinnedTools()

        keepAwakeService.onStateChange = { [weak self] in
            self?.syncKeepAwakeState()
        }
        keyboardLockService.onStateChange = { [weak self] in
            self?.syncKeyboardLockState()
        }
        keyboardLockService.onAsyncOutcome = { [weak self] outcome in
            self?.syncKeyboardLockState()
            self?.handleOutcome(outcome, for: .keyboardLock)
        }
        chargeLimitService.onStateChange = { [weak self] in
            self?.syncChargeLimitState()
        }
        chargeLimitService.onFeedback = { [weak self] outcome in
            self?.handleOutcome(outcome, for: .chargeLimit)
        }
        syncChargeLimitState()
    }

    // MARK: - Sync & Refresh

    func bootstrapChargeLimit() {
        chargeLimitService.probeAndRefresh(autoResumeIfReady: true)
    }

    func updateBatteryTelemetry(_ metrics: BatteryMetrics) {
        chargeLimitService.updateTelemetry(metrics)
    }

    func refreshAllStates() {
        SystemPermissionCenter.shared.refreshAll()
        FanHelperManager.shared.refreshStatus()
        chargeLimitService.probeAndRefresh(autoResumeIfReady: false)
        syncChargeLimitState()
        syncKeepAwakeState()
        syncKeyboardLockState()
        refreshFinderTweaks()
        refreshProxySnapshots()
    }

    func refreshPermissions() {
        SystemPermissionCenter.shared.refreshAll()
    }

    func refreshFinderTweaks() {
        executionQueue.async { [weak self] in
            let hiddenDesktop = SystemMaintenanceExecutor.readIsDesktopIconsHidden()
            let showHidden = SystemMaintenanceExecutor.readShowHiddenFiles()
            Task { @MainActor in
                self?.isDesktopIconsHidden = hiddenDesktop
                self?.isShowHiddenFilesEnabled = showHidden
            }
        }
    }

    func refreshProxySnapshots() {
        guard !isInspectingProxies else { return }
        isInspectingProxies = true
        executionQueue.async { [weak self] in
            let result = Result { try SystemMaintenanceExecutor.inspectSystemProxies() }
            Task { @MainActor in
                guard let self else { return }
                self.isInspectingProxies = false
                switch result {
                case .success(let snaps):
                    self.proxySnapshots = snaps
                    self.proxyReadError = nil
                case .failure(let error):
                    self.proxySnapshots = []
                    self.proxyReadError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Pin / Unpin

    func togglePin(_ id: SystemToolID) {
        if pinnedToolIDs.contains(id) {
            pinnedToolIDs.remove(id)
        } else {
            pinnedToolIDs.insert(id)
        }
        savePinnedTools()
    }

    func isPinned(_ id: SystemToolID) -> Bool {
        pinnedToolIDs.contains(id)
    }

    private func loadPinnedTools() {
        guard let raw = UserDefaults.standard.array(forKey: Self.pinnedDefaultsKey) as? [String] else {
            return
        }
        pinnedToolIDs = Set(raw.compactMap(SystemToolID.init(rawValue:)))
    }

    private func savePinnedTools() {
        UserDefaults.standard.set(pinnedToolIDs.map(\.rawValue), forKey: Self.pinnedDefaultsKey)
    }

    // MARK: - Stateful Controls

    func toggleChargeLimit() {
        chargeLimitService.setEnabled(!isChargeLimitEnabled)
    }

    func setChargeLimitEnabled(_ enabled: Bool) {
        chargeLimitService.setEnabled(enabled)
    }

    func setChargeLimitPercent(_ percent: Int) {
        chargeLimitService.setLimitPercent(percent)
    }

    func setChargeLimitHysteresis(_ hysteresis: Int) {
        chargeLimitService.setHysteresisPercent(hysteresis)
    }

    func toggleChargeLimitTopUp() {
        chargeLimitService.toggleTopUpToFull()
    }

    func setChargeLimitThermalPauseEnabled(_ enabled: Bool) {
        chargeLimitService.setThermalPauseEnabled(enabled)
    }

    func setChargeLimitThermalPauseThreshold(_ tempC: Double) {
        chargeLimitService.setThermalPauseThreshold(tempC)
    }

    func setChargeLimitRestoreOnQuit(_ restore: Bool) {
        chargeLimitService.setRestoreOnQuit(restore)
    }

    func toggleKeyboardLock() {
        if isKeyboardLocked {
            stopKeyboardLock()
            return
        }

        if let outcome = keyboardLockService.start(duration: keyboardLockDuration) {
            syncKeyboardLockState()
            handleOutcome(outcome, for: .keyboardLock)
        }
    }

    func stopKeyboardLock() {
        keyboardLockService.stop(notify: true)
        syncKeyboardLockState()
        let msg = L10n.t("已解除清洁键盘锁", "Keyboard Cleaning Lock disabled")
        lastFeedbackByTool[.keyboardLock] = (msg, false)
        onToast?(msg)
    }

    func toggleKeepAwake() {
        if isKeepAwakeActive {
            stopKeepAwake()
            return
        }
        let ok = keepAwakeService.start(mode: keepAwakeMode, duration: keepAwakeDuration)
        syncKeepAwakeState()
        if ok {
            let msg = L10n.t("已开启防休眠（\(keepAwakeMode.localizedTitle)）", "Keep Awake enabled (\(keepAwakeMode.localizedTitle))")
            lastFeedbackByTool[.keepAwake] = (msg, false)
            onToast?(msg)
        } else {
            let msg = L10n.t("创建系统防休眠声明失败", "Failed to create IOKit power assertion")
            lastFeedbackByTool[.keepAwake] = (msg, true)
            onToast?(msg)
        }
    }

    func restartKeepAwakeIfActive() {
        guard isKeepAwakeActive else { return }
        _ = keepAwakeService.start(mode: keepAwakeMode, duration: keepAwakeDuration)
        syncKeepAwakeState()
    }

    func stopKeepAwake() {
        keepAwakeService.stop(notify: true)
        syncKeepAwakeState()
        let msg = L10n.t("已关闭防休眠", "Keep Awake disabled")
        lastFeedbackByTool[.keepAwake] = (msg, false)
        onToast?(msg)
    }

    func toggleDesktopIconsHidden() {
        guard !runningToolIDs.contains(.hideDesktopIcons) else { return }
        let targetHidden = !isDesktopIconsHidden
        runningToolIDs.insert(.hideDesktopIcons)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.setDesktopIconsHidden(targetHidden)
            let fresh = SystemMaintenanceExecutor.readIsDesktopIconsHidden()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.hideDesktopIcons)
                self.isDesktopIconsHidden = fresh
                self.handleOutcome(outcome, for: .hideDesktopIcons)
            }
        }
    }

    func toggleShowHiddenFiles() {
        guard !runningToolIDs.contains(.showHiddenFiles) else { return }
        let targetShow = !isShowHiddenFilesEnabled
        runningToolIDs.insert(.showHiddenFiles)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.setShowHiddenFiles(targetShow)
            let fresh = SystemMaintenanceExecutor.readShowHiddenFiles()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.showHiddenFiles)
                self.isShowHiddenFilesEnabled = fresh
                self.handleOutcome(outcome, for: .showHiddenFiles)
            }
        }
    }

    // MARK: - One-Shot Actions

    func runAction(_ id: SystemToolID) {
        guard !runningToolIDs.contains(id) else { return }

        switch id {
        case .chargeLimit:
            toggleChargeLimit()
            return
        case .keyboardLock:
            toggleKeyboardLock()
            return
        case .keepAwake:
            toggleKeepAwake()
            return
        case .hideDesktopIcons:
            toggleDesktopIconsHidden()
            return
        case .showHiddenFiles:
            toggleShowHiddenFiles()
            return
        default:
            break
        }

        let adminPrompt = localizedAdminPrompt(for: id)
        let installPrompt = FanControlService.maintenanceInstallPrompt()
        let isPrivilegedAction = (id == .flushDNS || id == .systemProxyReset || id == .restartCoreAudio || id == .restartBluetooth)
        runningToolIDs.insert(id)

        executionQueue.async { [weak self] in
            let outcome: SystemToolExecutionOutcome
            switch id {
            case .flushDNS:
                outcome = SystemMaintenanceExecutor.flushDNSCache(installPrompt: installPrompt, adminPrompt: adminPrompt)
            case .systemProxyReset:
                do {
                    outcome = SystemMaintenanceExecutor.clearSystemProxies(
                        snapshots: try SystemMaintenanceExecutor.inspectSystemProxies(),
                        installPrompt: installPrompt,
                        adminPrompt: adminPrompt
                    )
                } catch {
                    outcome = .failed(messageZh: "无法读取代理设置，已停止操作。\(error.localizedDescription)",
                                      messageEn: "Could not read proxy settings. \(error.localizedDescription)")
                }
            case .restartWiFi:
                outcome = SystemMaintenanceExecutor.restartWiFi()
            case .restartFinder:
                outcome = SystemMaintenanceExecutor.restartFinder()
            case .restartDock:
                outcome = SystemMaintenanceExecutor.restartDock()
            case .restartCoreAudio:
                outcome = SystemMaintenanceExecutor.restartCoreAudio(installPrompt: installPrompt, adminPrompt: adminPrompt)
            case .restartBluetooth:
                outcome = SystemMaintenanceExecutor.restartBluetooth(installPrompt: installPrompt, adminPrompt: adminPrompt)
            case .rebuildLaunchServices:
                outcome = SystemMaintenanceExecutor.rebuildLaunchServices()
            case .chargeLimit, .keyboardLock, .keepAwake, .hideDesktopIcons, .showHiddenFiles:
                outcome = .cancelled
            }

            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(id)
                self.handleOutcome(outcome, for: id)
                if isPrivilegedAction {
                    FanHelperManager.shared.refreshStatus()
                }
                if id == .systemProxyReset {
                    self.refreshProxySnapshots()
                }
            }
        }
    }

    /// 单独关闭指定网络接口的系统代理（供详情弹窗按接口清理使用）
    func clearSystemProxy(serviceName: String) {
        guard !runningToolIDs.contains(.systemProxyReset) else { return }

        let adminPrompt = localizedAdminPrompt(for: .systemProxyReset)
        let installPrompt = FanControlService.maintenanceInstallPrompt()
        runningToolIDs.insert(.systemProxyReset)
        clearingProxyServiceName = serviceName

        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.clearSystemProxy(
                serviceName: serviceName,
                installPrompt: installPrompt,
                adminPrompt: adminPrompt
            )
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.systemProxyReset)
                self.clearingProxyServiceName = nil
                self.handleOutcome(outcome, for: .systemProxyReset)
                FanHelperManager.shared.refreshStatus()
                self.refreshProxySnapshots()
            }
        }
    }

    /// 退出 App 时强制释放键盘锁与防休眠声明，并按策略恢复正常充电，杜绝残留
    func cleanupOnAppTerminate() {
        chargeLimitService.restoreOnAppTerminateIfNeeded()
        keyboardLockService.stop(notify: false)
        keepAwakeService.stop(notify: false)
        isKeyboardLocked = false
        isKeepAwakeActive = false
    }

    // MARK: - Helpers

    private func syncChargeLimitState() {
        let cfg = chargeLimitService.config
        isChargeLimitEnabled = cfg.isEnabled
        chargeLimitPercent = cfg.clampedLimitPercent
        chargeLimitHysteresis = cfg.hysteresisPercent
        isChargeLimitTopUpActive = cfg.isTopUpActive
        chargeLimitThermalPauseEnabled = cfg.thermalPauseEnabled
        chargeLimitThermalPauseThresholdC = cfg.thermalPauseThresholdC
        chargeLimitRestoreOnQuit = cfg.restoreOnQuit
        chargeLimitCapability = chargeLimitService.capability
        chargeLimitPhase = chargeLimitService.phase
        chargeLimitConflicts = chargeLimitService.conflicts
        isChargeLimitBusy = chargeLimitService.isBusy
        chargeLimitLastError = chargeLimitService.lastError
    }

    private func syncKeepAwakeState() {
        isKeepAwakeActive = keepAwakeService.isActive
        keepAwakeRemainingSeconds = keepAwakeService.remainingSeconds
    }

    private func syncKeyboardLockState() {
        isKeyboardLocked = keyboardLockService.isLocked
        keyboardBlockedKeys = keyboardLockService.blockedKeyCount
        keyboardRemainingSeconds = keyboardLockService.remainingSeconds
        keyboardLockService.syncOverlay()
    }

    private func handleOutcome(_ outcome: SystemToolExecutionOutcome, for id: SystemToolID) {
        let text = outcome.localizedMessage
        switch outcome {
        case .succeeded:
            if id == .keyboardLock {
                SystemPermissionCenter.shared.refresh(.accessibility)
                SystemPermissionCenter.shared.refresh(.inputMonitoring)
            }
            lastFeedbackByTool[id] = (text, false)
            onToast?(text)
        case .cancelled:
            onToast?(text)
        case .needsPermission(let kind):
            SystemPermissionCenter.shared.refreshAll()
            let hint: String = kind == .accessibility
                ? L10n.t(
                    "需要「辅助功能权限」；若系统设置里已开启仍无效，请点「重置旧记录」刷新记录",
                    "Requires Accessibility permission; if already enabled after rebuild, click \"Reset TCC\" to refresh"
                )
                : text
            lastFeedbackByTool[id] = (hint, true)
            onToast?(hint)
            SystemPermissionCenter.shared.openSystemSettings(for: kind, promptIfSupported: false)
        case .failed:
            lastFeedbackByTool[id] = (text, true)
            onToast?(text)
        }
    }

    private func localizedAdminPrompt(for id: SystemToolID) -> String {
        switch id {
        case .flushDNS:
            return L10n.t("Tarsier 需要管理员权限以刷新系统 DNS 解析缓存。", "Tarsier needs administrator privileges to flush the macOS DNS cache.")
        case .systemProxyReset:
            return L10n.t("Tarsier 需要管理员权限以关闭系统网络代理设置。", "Tarsier needs administrator privileges to clear system network proxy settings.")
        case .restartCoreAudio:
            return L10n.t("Tarsier 需要管理员权限以重启系统音频服务 (coreaudiod)。", "Tarsier needs administrator privileges to restart macOS CoreAudio.")
        case .restartBluetooth:
            return L10n.t("Tarsier 需要管理员权限以重启系统蓝牙守护进程 (bluetoothd)。", "Tarsier needs administrator privileges to restart the Bluetooth daemon.")
        default:
            return L10n.t("Tarsier 需要管理员权限执行该系统维护操作。", "Tarsier needs administrator privileges to perform this maintenance action.")
        }
    }
}
