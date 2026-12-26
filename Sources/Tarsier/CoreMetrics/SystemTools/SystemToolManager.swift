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
    private let screenTestController = ScreenTestOverlayController()
    private let screenBlackoutController = ScreenCleaningBlackoutOverlayController()
    private let executionQueue = DispatchQueue(label: "com.tarsier.systemtools.exec", qos: .userInitiated)
    private var pendingBlackoutWithKeyboardLock: Bool = false
    private var blackoutKeyboardLockDegraded: Bool = false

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
    @Published var isScreenCleaningBlackoutActive: Bool = false
    @Published var keyboardBlockedKeys: Int = 0
    @Published var keyboardRemainingSeconds: Int? = nil
    @Published var keyboardLockDuration: KeyboardLockDuration = .seconds60

    @Published var isKeepAwakeActive: Bool = false
    @Published var keepAwakeMode: KeepAwakeMode = .systemAndDisplay
    @Published var keepAwakeDuration: KeepAwakeDuration = .hour1
    @Published var keepAwakeRemainingSeconds: Int? = nil

    @Published var isDesktopIconsHidden: Bool = false
    @Published var isShowHiddenFilesEnabled: Bool = false
    @Published var isSystemDarkMode: Bool = false
    @Published var isScreenTestActive: Bool = false

    // MARK: - Proxy Inspector & Running States

    @Published var proxySnapshots: [SystemProxySnapshot] = []
    @Published private(set) var proxyReadError: String?
    @Published var isInspectingProxies: Bool = false
    @Published var clearingProxyServiceName: String? = nil

    // MARK: - External Volumes, Sleep Diagnostics & Quarantine States

    @Published var externalVolumes: [ExternalVolumeSummary] = []
    @Published var isRefreshingExternalVolumes: Bool = false
    @Published var ejectingVolumePath: String? = nil
    @Published var lastEjectReport: EjectAllVolumesReport? = nil

    @Published var sleepAssertions: [SleepAssertionItem] = []
    @Published var isInspectingSleepAssertions: Bool = false
    @Published var recentWakeEvents: [WakeLogEvent] = []
    @Published var isLoadingWakeEvents: Bool = false
    @Published var wakeLogLoadedOnce: Bool = false

    @Published var quarantineInspection: QuarantineInspectionResult? = nil
    @Published var isInspectingQuarantine: Bool = false

    @Published var dsStorePrefs: DSStorePreferences = DSStorePreferences(dontWriteUSBStores: false, dontWriteNetworkStores: false)
    @Published var dsStoreScanResult: DSStoreScanResult? = nil
    @Published var isScanningDSStores: Bool = false

    @Published var networkSnapshot: NetworkSnapshot? = nil
    @Published var isRefreshingNetworkSnapshot: Bool = false
    @Published var connectivityReport: ConnectivityProbeReport? = nil
    @Published var isProbingConnectivity: Bool = false

    @Published var pendingInspectorTool: SystemToolID? = nil

    @Published var runningToolIDs: Set<SystemToolID> = []
    @Published var lastFeedbackByTool: [SystemToolID: (message: String, isError: Bool)] = [:]
    @Published var pinnedToolIDs: Set<SystemToolID> = []

    var onToast: ((String) -> Void)?
    var onWillStartScreenTest: (() -> Void)?

    /// 当前持续生效的工具数量（用于侧边栏徽章与顶栏状态胶囊）
    var activeStatefulCount: Int {
        var count = 0
        if isChargeLimitEnabled { count += 1 }
        if isKeyboardLocked || isScreenCleaningBlackoutActive { count += 1 }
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
            guard let self else { return }
            self.syncKeyboardLockState()
            if self.pendingBlackoutWithKeyboardLock {
                self.pendingBlackoutWithKeyboardLock = false
                if outcome.isSuccess {
                    self.blackoutKeyboardLockDegraded = false
                    self.syncBlackoutOverlay()
                    let msg = L10n.t(
                        "已开启黑屏擦屏并锁定键盘（移动鼠标可唤出解锁条）",
                        "Black screen & keyboard lock active (move mouse to unlock)"
                    )
                    self.lastFeedbackByTool[.keyboardLock] = (msg, false)
                    self.onToast?(msg)
                } else {
                    // 辅助功能未实际生效时，不在纯黑幕布后弹系统设置，平滑降级为纯黑屏擦屏模式
                    SystemPermissionCenter.shared.refreshAll()
                    self.blackoutKeyboardLockDegraded = true
                    self.syncBlackoutOverlay()
                    let fallbackMsg = L10n.t(
                        "辅助功能未生效，已保持纯黑屏擦屏模式（按 ESC 或点击退出）",
                        "Accessibility inactive — continuing in black-screen-only mode (ESC or click to exit)"
                    )
                    self.lastFeedbackByTool[.keyboardLock] = (fallbackMsg, false)
                    self.onToast?(fallbackMsg)
                }
                return
            }
            self.handleOutcome(outcome, for: .keyboardLock)
        }
        chargeLimitService.onStateChange = { [weak self] in
            self?.syncChargeLimitState()
        }
        chargeLimitService.onFeedback = { [weak self] outcome in
            self?.handleOutcome(outcome, for: .chargeLimit)
        }
        screenTestController.onStateChange = { [weak self] in
            self?.isScreenTestActive = self?.screenTestController.isActive ?? false
        }
        screenBlackoutController.onStateChange = { [weak self] in
            guard let self else { return }
            self.isScreenCleaningBlackoutActive = self.screenBlackoutController.isActive
            if !self.isScreenCleaningBlackoutActive {
                self.blackoutKeyboardLockDegraded = false
            }
        }
        screenBlackoutController.onExitBlackoutOnly = { [weak self] in
            self?.stopScreenCleaningBlackout(notifyToast: true)
        }
        screenBlackoutController.onUnlockAll = { [weak self] in
            self?.unlockAllCleaningModes()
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
        refreshExternalVolumes()
        refreshSleepAssertions()
        refreshNetworkSnapshot()
    }

    func refreshPermissions() {
        SystemPermissionCenter.shared.refreshAll()
    }

    func refreshFinderTweaks() {
        executionQueue.async { [weak self] in
            let hiddenDesktop = SystemMaintenanceExecutor.readIsDesktopIconsHidden()
            let showHidden = SystemMaintenanceExecutor.readShowHiddenFiles()
            let darkMode = SystemMaintenanceExecutor.readIsSystemDarkMode()
            let dsPrefs = SystemMaintenanceExecutor.readDSStorePreferences()
            Task { @MainActor in
                self?.isDesktopIconsHidden = hiddenDesktop
                self?.isShowHiddenFilesEnabled = showHidden
                self?.isSystemDarkMode = darkMode
                self?.dsStorePrefs = dsPrefs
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

    // MARK: - External Volumes, Sleep Diagnostics & Quarantine Actions

    func refreshExternalVolumes() {
        guard !isRefreshingExternalVolumes else { return }
        isRefreshingExternalVolumes = true
        executionQueue.async { [weak self] in
            let volumes = SystemMaintenanceExecutor.listExternalVolumes()
            Task { @MainActor in
                guard let self else { return }
                self.isRefreshingExternalVolumes = false
                self.externalVolumes = volumes
            }
        }
    }

    func ejectExternalVolume(mountPath: String) {
        guard !runningToolIDs.contains(.ejectAllVolumes) else { return }
        let matched = externalVolumes.first(where: { $0.mountPath == mountPath })
            ?? ExternalVolumeSummary(
                name: (mountPath as NSString).lastPathComponent,
                mountPath: mountPath,
                fileSystemType: "",
                totalBytes: 0,
                isNetworkVolume: false
            )
        runningToolIDs.insert(.ejectAllVolumes)
        ejectingVolumePath = mountPath

        executionQueue.async { [weak self] in
            let report = SystemMaintenanceExecutor.ejectVolumes([matched])
            let outcome = SystemMaintenanceExecutor.outcomeForEjectReport(report)
            let freshVolumes = SystemMaintenanceExecutor.listExternalVolumes()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.ejectAllVolumes)
                self.ejectingVolumePath = nil
                self.lastEjectReport = report
                self.externalVolumes = freshVolumes
                SystemMonitor.shared.refreshStorageVolumes()
                self.handleOutcome(outcome, for: .ejectAllVolumes)
            }
        }
    }

    func refreshSleepAssertions() {
        guard !isInspectingSleepAssertions else { return }
        isInspectingSleepAssertions = true
        executionQueue.async { [weak self] in
            let items = SystemMaintenanceExecutor.inspectSleepAssertions()
            Task { @MainActor in
                guard let self else { return }
                self.isInspectingSleepAssertions = false
                self.sleepAssertions = items
            }
        }
    }

    func refreshWakeEvents() {
        guard !isLoadingWakeEvents else { return }
        isLoadingWakeEvents = true
        executionQueue.async { [weak self] in
            let events = SystemMaintenanceExecutor.readRecentWakeEvents(limit: 8)
            Task { @MainActor in
                guard let self else { return }
                self.isLoadingWakeEvents = false
                self.wakeLogLoadedOnce = true
                self.recentWakeEvents = events
            }
        }
    }

    func inspectQuarantine(at path: String) {
        isInspectingQuarantine = true
        executionQueue.async { [weak self] in
            let result = SystemMaintenanceExecutor.inspectQuarantine(at: path)
            Task { @MainActor in
                guard let self else { return }
                self.isInspectingQuarantine = false
                self.quarantineInspection = result
                if result == nil {
                    self.onToast?(L10n.t("目标路径不存在或无法读取", "Target path does not exist or cannot be read"))
                }
            }
        }
    }

    func clearQuarantine(at path: String) {
        guard !runningToolIDs.contains(.clearQuarantine) else { return }
        runningToolIDs.insert(.clearQuarantine)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.clearQuarantine(at: path)
            let updatedInspection = SystemMaintenanceExecutor.inspectQuarantine(at: path)
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.clearQuarantine)
                self.quarantineInspection = updatedInspection
                self.handleOutcome(outcome, for: .clearQuarantine)
            }
        }
    }

    func clearQuarantineForCurrentTarget() {
        guard let path = quarantineInspection?.path else { return }
        clearQuarantine(at: path)
    }

    func requestOpenInspector(_ id: SystemToolID) {
        pendingInspectorTool = id
    }

    // MARK: - Tier 2 Actions (Appearance, .DS_Store, Network Diagnostics, Clipboard)

    func toggleSystemAppearance() {
        guard !runningToolIDs.contains(.toggleAppearance) else { return }
        let targetDark = !isSystemDarkMode
        runningToolIDs.insert(.toggleAppearance)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.setSystemDarkMode(targetDark)
            let fresh = SystemMaintenanceExecutor.readIsSystemDarkMode()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.toggleAppearance)
                self.isSystemDarkMode = fresh
                self.handleOutcome(outcome, for: .toggleAppearance)
            }
        }
    }

    func setDSStoreUSBDisabled(_ enabled: Bool) {
        guard !runningToolIDs.contains(.dsStoreManager) else { return }
        runningToolIDs.insert(.dsStoreManager)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.setDSStorePreference(
                key: SystemMaintenanceExecutor.dsStoreUSBKey,
                enabled: enabled
            )
            let freshPrefs = SystemMaintenanceExecutor.readDSStorePreferences()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.dsStoreManager)
                self.dsStorePrefs = freshPrefs
                self.handleOutcome(outcome, for: .dsStoreManager)
            }
        }
    }

    func setDSStoreNetworkDisabled(_ enabled: Bool) {
        guard !runningToolIDs.contains(.dsStoreManager) else { return }
        runningToolIDs.insert(.dsStoreManager)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.setDSStorePreference(
                key: SystemMaintenanceExecutor.dsStoreNetworkKey,
                enabled: enabled
            )
            let freshPrefs = SystemMaintenanceExecutor.readDSStorePreferences()
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.dsStoreManager)
                self.dsStorePrefs = freshPrefs
                self.handleOutcome(outcome, for: .dsStoreManager)
            }
        }
    }

    func scanDSStores(in path: String) {
        guard !isScanningDSStores else { return }
        isScanningDSStores = true
        executionQueue.async { [weak self] in
            let result = SystemMaintenanceExecutor.scanDSStores(in: path)
            Task { @MainActor in
                guard let self else { return }
                self.isScanningDSStores = false
                self.dsStoreScanResult = result
                if result == nil {
                    self.onToast?(L10n.t("请选择有效的文件夹路径", "Please choose a valid folder"))
                }
            }
        }
    }

    func cleanScannedDSStores() {
        guard let scan = dsStoreScanResult, !runningToolIDs.contains(.dsStoreManager) else { return }
        runningToolIDs.insert(.dsStoreManager)
        executionQueue.async { [weak self] in
            let outcome = SystemMaintenanceExecutor.cleanDSStores(
                paths: scan.filePaths,
                directoryPath: scan.directoryPath
            )
            let rescanned = SystemMaintenanceExecutor.scanDSStores(in: scan.directoryPath)
            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(.dsStoreManager)
                self.dsStoreScanResult = rescanned
                self.handleOutcome(outcome, for: .dsStoreManager)
            }
        }
    }

    func refreshNetworkSnapshot() {
        guard !isRefreshingNetworkSnapshot else { return }
        isRefreshingNetworkSnapshot = true
        executionQueue.async { [weak self] in
            let snap = SystemMaintenanceExecutor.inspectLocalNetworkSnapshot()
            Task { @MainActor in
                guard let self else { return }
                self.isRefreshingNetworkSnapshot = false
                self.networkSnapshot = snap
            }
        }
    }

    func runConnectivityProbe() {
        guard !isProbingConnectivity else { return }
        isProbingConnectivity = true
        let cachedSnap = networkSnapshot
        executionQueue.async { [weak self] in
            let snap = cachedSnap ?? SystemMaintenanceExecutor.inspectLocalNetworkSnapshot()
            let report = SystemMaintenanceExecutor.runConnectivityProbe(snapshot: snap)
            Task { @MainActor in
                guard let self else { return }
                self.isProbingConnectivity = false
                self.networkSnapshot = snap
                self.connectivityReport = report
            }
        }
    }

    func stripClipboardFormatting() {
        let outcome = SystemMaintenanceExecutor.stripClipboardFormatting()
        handleOutcome(outcome, for: .clipboardClean)
    }

    func toggleScreenTest() {
        if screenTestController.isActive {
            screenTestController.close()
        } else {
            if isScreenCleaningBlackoutActive {
                stopScreenCleaningBlackout(notifyToast: false)
            }
            onWillStartScreenTest?()
            screenTestController.show()
        }
        isScreenTestActive = screenTestController.isActive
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

    func toggleScreenCleaningBlackout() {
        let action = ScreenCleaningBlackoutPolicy.launchAction(
            isBlackoutActive: isScreenCleaningBlackoutActive,
            isKeyboardLocked: isKeyboardLocked,
            accessibilityStatus: SystemPermissionCenter.shared.accessibilityStatus
        )

        switch action {
        case .stopBlackout:
            stopScreenCleaningBlackout(notifyToast: true)

        case .showBlackoutKeepingExistingLock:
            if screenTestController.isActive {
                screenTestController.close()
            }
            onWillStartScreenTest?()
            blackoutKeyboardLockDegraded = false
            screenBlackoutController.show(
                isKeyboardLocked: true,
                isLockingKeyboard: false,
                keyboardLockFallbackHint: false,
                blockedCount: keyboardBlockedKeys,
                remainingSeconds: keyboardRemainingSeconds
            )
            isScreenCleaningBlackoutActive = screenBlackoutController.isActive
            guard isScreenCleaningBlackoutActive else { return }
            let msg = L10n.t("已开启黑屏擦屏（键盘保持锁定）", "Black screen cleaning active (keyboard stays locked)")
            lastFeedbackByTool[.keyboardLock] = (msg, false)
            onToast?(msg)

        case .startKeyboardLockAndShowBlackout:
            if screenTestController.isActive {
                screenTestController.close()
            }
            onWillStartScreenTest?()
            blackoutKeyboardLockDegraded = false
            pendingBlackoutWithKeyboardLock = true
            screenBlackoutController.show(
                isKeyboardLocked: false,
                isLockingKeyboard: true,
                keyboardLockFallbackHint: false,
                blockedCount: 0,
                remainingSeconds: keyboardLockDuration.seconds.map { Int($0.rounded()) }
            )
            isScreenCleaningBlackoutActive = screenBlackoutController.isActive
            guard isScreenCleaningBlackoutActive else {
                pendingBlackoutWithKeyboardLock = false
                return
            }

            if let syncOutcome = keyboardLockService.start(
                duration: keyboardLockDuration,
                promptIfMissingPermission: false
            ) {
                pendingBlackoutWithKeyboardLock = false
                syncKeyboardLockState()
                if syncOutcome.isSuccess {
                    syncBlackoutOverlay()
                    let msg = L10n.t(
                        "已开启黑屏擦屏并锁定键盘（移动鼠标可唤出解锁条）",
                        "Black screen & keyboard lock active (move mouse to unlock)"
                    )
                    lastFeedbackByTool[.keyboardLock] = (msg, false)
                    onToast?(msg)
                } else {
                    SystemPermissionCenter.shared.refreshAll()
                    blackoutKeyboardLockDegraded = true
                    syncBlackoutOverlay()
                    let msg = L10n.t(
                        "辅助功能未生效，已保持纯黑屏擦屏模式（按 ESC 或点击退出）",
                        "Accessibility inactive — continuing in black-screen-only mode (ESC or click to exit)"
                    )
                    lastFeedbackByTool[.keyboardLock] = (msg, false)
                    onToast?(msg)
                }
            }

        case .showBlackoutOnlyWithoutKeyboardLock:
            if screenTestController.isActive {
                screenTestController.close()
            }
            onWillStartScreenTest?()
            blackoutKeyboardLockDegraded = false
            screenBlackoutController.show(
                isKeyboardLocked: false,
                isLockingKeyboard: false,
                keyboardLockFallbackHint: false,
                blockedCount: 0,
                remainingSeconds: nil
            )
            isScreenCleaningBlackoutActive = screenBlackoutController.isActive
            guard isScreenCleaningBlackoutActive else { return }
            let msg = L10n.t(
                "已开启纯黑屏擦屏（未授辅助功能，按 ESC 或移动鼠标退出）",
                "Black screen cleaning active (keyboard unlocked — ESC or move mouse to exit)"
            )
            lastFeedbackByTool[.keyboardLock] = (msg, false)
            onToast?(msg)
        }
    }

    func stopScreenCleaningBlackout(notifyToast: Bool = false) {
        let wasActive = isScreenCleaningBlackoutActive || screenBlackoutController.isActive
        let hadPendingLock = pendingBlackoutWithKeyboardLock
        pendingBlackoutWithKeyboardLock = false
        blackoutKeyboardLockDegraded = false

        if hadPendingLock {
            keyboardLockService.stop(notify: false)
            syncKeyboardLockState()
        }

        screenBlackoutController.close()
        isScreenCleaningBlackoutActive = false

        if notifyToast && wasActive {
            let msg = isKeyboardLocked
                ? L10n.t("已退出黑屏（键盘保持锁定）", "Exited black screen (keyboard stays locked)")
                : L10n.t("已退出黑屏擦屏", "Black screen cleaning ended")
            lastFeedbackByTool[.keyboardLock] = (msg, false)
            onToast?(msg)
        }
    }

    func unlockAllCleaningModes() {
        let shouldStopKeyboard = isKeyboardLocked || pendingBlackoutWithKeyboardLock
        pendingBlackoutWithKeyboardLock = false
        blackoutKeyboardLockDegraded = false
        screenBlackoutController.close()
        isScreenCleaningBlackoutActive = false
        if shouldStopKeyboard {
            stopKeyboardLock()
        } else {
            let msg = L10n.t("已退出黑屏擦屏", "Black screen cleaning ended")
            lastFeedbackByTool[.keyboardLock] = (msg, false)
            onToast?(msg)
        }
    }

    func stopKeyboardLock() {
        pendingBlackoutWithKeyboardLock = false
        blackoutKeyboardLockDegraded = false
        if screenBlackoutController.isActive {
            screenBlackoutController.close()
            isScreenCleaningBlackoutActive = false
        }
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
        case .toggleAppearance:
            toggleSystemAppearance()
            return
        case .clipboardClean:
            let outcome = SystemMaintenanceExecutor.clearClipboard()
            handleOutcome(outcome, for: .clipboardClean)
            return
        case .screenTest:
            toggleScreenTest()
            return
        case .sleepAssertions:
            refreshSleepAssertions()
            requestOpenInspector(.sleepAssertions)
            return
        case .clearQuarantine:
            requestOpenInspector(.clearQuarantine)
            return
        case .networkDiagnostics:
            refreshNetworkSnapshot()
            requestOpenInspector(.networkDiagnostics)
            return
        case .dsStoreManager:
            refreshFinderTweaks()
            requestOpenInspector(.dsStoreManager)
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
            var ejectReportToPublish: EjectAllVolumesReport? = nil
            var freshVolumesToPublish: [ExternalVolumeSummary]? = nil
            switch id {
            case .ejectAllVolumes:
                let targets = SystemMaintenanceExecutor.listExternalVolumes()
                let report = SystemMaintenanceExecutor.ejectVolumes(targets)
                ejectReportToPublish = report
                freshVolumesToPublish = SystemMaintenanceExecutor.listExternalVolumes()
                outcome = SystemMaintenanceExecutor.outcomeForEjectReport(report)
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
            case .resetQuickLook:
                outcome = SystemMaintenanceExecutor.resetQuickLook()
            case .displaySleepNow:
                outcome = SystemMaintenanceExecutor.sleepDisplayNow()
            case .lockScreen:
                outcome = SystemMaintenanceExecutor.lockScreenNow()
            case .chargeLimit, .keyboardLock, .keepAwake, .sleepAssertions, .screenTest,
                 .networkDiagnostics, .hideDesktopIcons, .showHiddenFiles,
                 .toggleAppearance, .clipboardClean, .clearQuarantine, .dsStoreManager:
                outcome = .cancelled
            }

            Task { @MainActor in
                guard let self else { return }
                self.runningToolIDs.remove(id)
                if let ejectReportToPublish {
                    self.lastEjectReport = ejectReportToPublish
                }
                if let freshVolumesToPublish {
                    self.externalVolumes = freshVolumesToPublish
                    SystemMonitor.shared.refreshStorageVolumes()
                }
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
        screenTestController.close()
        isScreenTestActive = false
        pendingBlackoutWithKeyboardLock = false
        blackoutKeyboardLockDegraded = false
        screenBlackoutController.close()
        isScreenCleaningBlackoutActive = false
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
        let wasLocked = isKeyboardLocked
        isKeyboardLocked = keyboardLockService.isLocked
        keyboardBlockedKeys = keyboardLockService.blockedKeyCount
        keyboardRemainingSeconds = keyboardLockService.remainingSeconds
        keyboardLockService.syncOverlay()

        if wasLocked && !isKeyboardLocked && isScreenCleaningBlackoutActive {
            pendingBlackoutWithKeyboardLock = false
            blackoutKeyboardLockDegraded = false
            screenBlackoutController.close()
            isScreenCleaningBlackoutActive = false
        } else {
            syncBlackoutOverlay()
        }
    }

    private func syncBlackoutOverlay() {
        guard isScreenCleaningBlackoutActive else { return }
        screenBlackoutController.update(
            isKeyboardLocked: isKeyboardLocked,
            isLockingKeyboard: pendingBlackoutWithKeyboardLock,
            keyboardLockFallbackHint: blackoutKeyboardLockDegraded,
            blockedCount: keyboardBlockedKeys,
            remainingSeconds: keyboardRemainingSeconds
        )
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
