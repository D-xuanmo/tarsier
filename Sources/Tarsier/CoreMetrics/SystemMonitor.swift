import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

enum MainNavTab: String, CaseIterable, Identifiable {
    case processes = "进程"
    case performance = "性能"
    case connections = "端口"
    case fileLocks = "文件占用"
    case storage = "存储空间"
    case uninstaller = "应用卸载"
    case history = "历史分析"
    case startup = "启动项与服务"
    case rules = "自动化规则"
    case toolbox = "实用工具"
    case settings = "设置"

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .processes: return L10n.t("进程", "Processes")
        case .performance: return L10n.t("性能", "Performance")
        case .connections: return L10n.t("端口", "Ports")
        case .fileLocks: return L10n.t("文件占用", "File Locks")
        case .storage: return L10n.t("存储空间", "Storage")
        case .uninstaller: return L10n.t("应用卸载", "Uninstaller")
        case .history: return L10n.t("历史分析", "History Analysis")
        case .startup: return L10n.t("启动项与服务", "Startup Items")
        case .rules: return L10n.t("自动化规则", "Automation")
        case .toolbox: return L10n.t("实用工具", "Toolbox")
        case .settings: return L10n.t("设置", "Settings")
        }
    }

    var symbolName: String {
        switch self {
        case .processes: return "square.grid.2x2"
        case .performance: return "waveform.path.ecg"
        case .connections: return "network"
        case .fileLocks: return "lock.doc"
        case .storage: return "internaldrive"
        case .uninstaller: return "app.badge"
        case .history: return "clock.arrow.circlepath"
        case .startup: return "power"
        case .rules: return TarsierSymbols.automationRule
        case .toolbox: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        }
    }
}

enum PerformanceSubTab: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case memory = "内存"
    case disk = "磁盘"
    case network = "网络"
    case gpu = "GPU"
    case battery = "电池"
    case thermal = "散热"

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L10n.t("内存", "Memory")
        case .disk: return L10n.t("磁盘", "Disk")
        case .network: return L10n.t("网络", "Network")
        case .gpu: return "GPU"
        case .battery: return L10n.t("电池", "Battery")
        case .thermal: return L10n.t("散热传感", "Sensors")
        }
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "wifi"
        case .gpu: return "display"
        case .battery: return TarsierSymbols.batteryLevel
        case .thermal: return "fanblades"
        }
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor(historyStore: HistoryStore())

    // MARK: - Low-Frequency Sub-Stores
    // 将导航、端口、文件锁与启动项拆分为独立 ObservableObject，
    // 避免非实时页面被每秒一次的 CPU/内存高频采样唤醒重绘。

    @MainActor
    final class NavigationState: ObservableObject {
        @Published var activeNav: MainNavTab = .processes
        @Published var activePerfTab: PerformanceSubTab = .cpu
        @Published var toastMessage: String? = nil
    }

    @MainActor
    final class ConnectionsState: ObservableObject {
        @Published var scan = PortScanResult()
        @Published var isScanning: Bool = false
        @Published var hasCompletedInitialScan: Bool = false
        var listenPortCount: Int { scan.listenPortCount }
    }

    @MainActor
    final class FileLocksState: ObservableObject {
        @Published var fileLocks: [FileLockItem] = []
        @Published var fileLockTargetPath: String = ""
        @Published var isScanningFileLocks: Bool = false
        @Published var scanDiagnostics: FileLockScanDiagnostics? = nil
    }

    @MainActor
    final class StartupState: ObservableObject {
        @Published var startupItems: [StartupItem] = []
        @Published var pendingSearchQuery: String? = nil
        @Published var isPerformingAction: Bool = false
    }

    /// 「存储空间」大面板独立低频子状态：
    /// 脱离每秒监控刷新循环，并支持主窗口关闭后延迟释放大目录树缓存。
    @MainActor
    final class StorageState: ObservableObject {
        @Published var volumes: [DiskVolumeInfo] = []
        @Published var scanTargetPath: String = ""
        @Published var currentPath: String = ""
        @Published var isScanning: Bool = false
        @Published var isRescanningSubtree: Bool = false
        @Published var isScanningAsAdmin: Bool = false
        @Published var progress: DiskScanProgress? = nil
        @Published var result: DiskScanResult? = nil
        @Published var treeRevision: Int = 0
        @Published var lastLockedErrorPath: String? = nil
        @Published var lastActionError: String? = nil
        // M4 空间清理子状态
        @Published var cleanupResult: StorageCleanupScanResult? = nil
        @Published var isScanningCleanup: Bool = false
        @Published var isExecutingCleanup: Bool = false
        @Published var isEmptyingTrashQuick: Bool = false
        @Published var lastCleanupReport: StorageCleanupExecutionReport? = nil
    }

    /// 「应用卸载」独立低频子状态：
    /// 隔离高频系统采样，支持 App 列表、关联残留计划与孤儿残留扫描。
    @MainActor
    final class UninstallerState: ObservableObject {
        @Published var apps: [InstalledAppInfo] = []
        @Published var isLoadingApps: Bool = false
        @Published var selectedAppPath: String? = nil
        @Published var currentPlan: AppUninstallPlan? = nil
        @Published var isLoadingPlan: Bool = false
        @Published var orphanGroups: [OrphanRemnantGroup] = []
        @Published var isScanningOrphans: Bool = false
        @Published var trashingOrphanGroupIDs: Set<String> = []
        @Published var lastOrphanReport: OrphanTrashReport? = nil
        @Published var isExecutingUninstall: Bool = false
        @Published var lastReport: UninstallExecutionReport? = nil
    }

    /// 电池页「应用耗电排行」独立低频子状态：
    /// 后台已完成过滤与排序，避免被主 monitor 高频 0.5–1s 采样唤醒整张排行榜重绘。
    @MainActor
    final class AppEnergyState: ObservableObject {
        var liveItems: [AppEnergyItem] = []
        var cumulativeItems: [AppEnergyItem] = []
        var hasHardware: Bool = false
        var totalLiveWatts: Double = 0
        var totalCumulativeWh: Double = 0
        var sinceDate: Date? = nil

        var isEmpty: Bool {
            liveItems.isEmpty && cumulativeItems.isEmpty
        }

        func apply(
            liveItems: [AppEnergyItem],
            cumulativeItems: [AppEnergyItem],
            hasHardware: Bool,
            totalLiveWatts: Double,
            totalCumulativeWh: Double,
            sinceDate: Date?
        ) {
            objectWillChange.send()
            self.liveItems = liveItems
            self.cumulativeItems = cumulativeItems
            self.hasHardware = hasHardware
            self.totalLiveWatts = totalLiveWatts
            self.totalCumulativeWh = totalCumulativeWh
            self.sinceDate = sinceDate
        }
    }

    /// 进程退出后的未响应、复活与提权追踪子状态（低频更新，仅在进程未响应 SIGTERM、被守护服务重启或退出清理时广播）。
    @MainActor
    final class TerminationState: ObservableObject {
        struct RespawnNotice: Equatable {
            let previousPid: Int32
            let newPid: Int32
            let newPpid: Int32
            let name: String
            let executablePath: String
        }

        @Published private(set) var unresponsivePids: [Int32: UInt64] = [:]
        @Published private(set) var respawnedByExecPath: [String: RespawnNotice] = [:]
        @Published var isAuthorizingPrivilegedAction: Bool = false

        func isUnresponsive(pid: Int32, startTimeKey: UInt64? = nil) -> Bool {
            guard let recorded = unresponsivePids[pid] else { return false }
            if let key = startTimeKey, key != 0, recorded != 0 {
                return recorded == key
            }
            return true
        }

        func hasAnyUnresponsive(pids: [Int32]) -> Bool {
            pids.contains { unresponsivePids[$0] != nil }
        }

        func respawnNotice(for executablePath: String) -> RespawnNotice? {
            let key = StartupManager.normalizedPath(executablePath)
            guard !key.isEmpty else { return nil }
            return respawnedByExecPath[key]
        }

        func markUnresponsive(_ survivors: [ProcessCollector.ProcessIdentity]) {
            guard !survivors.isEmpty else { return }
            var updated = unresponsivePids
            for item in survivors {
                updated[item.pid] = item.startTimeKey
            }
            if updated != unresponsivePids {
                unresponsivePids = updated
            }
        }

        func markRespawned(_ matches: [ProcessCollector.RespawnedProcessMatch]) {
            guard !matches.isEmpty else { return }
            var updated = respawnedByExecPath
            for m in matches {
                let key = StartupManager.normalizedPath(m.executablePath)
                guard !key.isEmpty else { continue }
                updated[key] = RespawnNotice(
                    previousPid: m.previousPid,
                    newPid: m.newPid,
                    newPpid: m.newPpid,
                    name: m.name,
                    executablePath: m.executablePath
                )
            }
            if updated != respawnedByExecPath {
                respawnedByExecPath = updated
            }
        }

        func clearRespawned(executablePaths: [String]) {
            guard !respawnedByExecPath.isEmpty, !executablePaths.isEmpty else { return }
            var updated = respawnedByExecPath
            for path in executablePaths {
                let key = StartupManager.normalizedPath(path)
                if !key.isEmpty {
                    updated.removeValue(forKey: key)
                }
            }
            if updated != respawnedByExecPath {
                respawnedByExecPath = updated
            }
        }

        func clear(pids: [Int32]) {
            guard !unresponsivePids.isEmpty, !pids.isEmpty else { return }
            var updated = unresponsivePids
            for pid in pids {
                updated.removeValue(forKey: pid)
            }
            if updated != unresponsivePids {
                unresponsivePids = updated
            }
        }

        func prune(liveProcesses: [ProcessItem]) {
            if !unresponsivePids.isEmpty {
                var liveByPid: [Int32: UInt64] = [:]
                liveByPid.reserveCapacity(liveProcesses.count)
                for proc in liveProcesses {
                    liveByPid[proc.pid] = proc.startTimeKey
                }
                var updated = unresponsivePids
                for (pid, recordedKey) in unresponsivePids {
                    guard let liveKey = liveByPid[pid] else {
                        updated.removeValue(forKey: pid)
                        continue
                    }
                    if recordedKey != 0, liveKey != 0, recordedKey != liveKey {
                        updated.removeValue(forKey: pid)
                    }
                }
                if updated != unresponsivePids {
                    unresponsivePids = updated
                }
            }
            if !respawnedByExecPath.isEmpty {
                var liveExecSet: Set<String> = []
                liveExecSet.reserveCapacity(liveProcesses.count)
                for proc in liveProcesses {
                    let key = StartupManager.normalizedPath(proc.executablePath)
                    if !key.isEmpty {
                        liveExecSet.insert(key)
                    }
                }
                let updated = respawnedByExecPath.filter { liveExecSet.contains($0.key) }
                if updated != respawnedByExecPath {
                    respawnedByExecPath = updated
                }
            }
        }
    }

    /// 进程列表轻量变更信号：
    /// 隔离 0.5–1s 的 CPU/内存图表采样刷新，仅在进程快照、选中 PID 实际变更时通知进程表重算。
    @MainActor
    final class ProcessListSignal: ObservableObject {
        @Published private(set) var revision: UInt64 = 0
        @Published fileprivate(set) var selectedPid: Int32? = nil

        func bumpRevision() {
            revision &+= 1
        }
    }

    let navigation = NavigationState()
    let connectionsState = ConnectionsState()
    let fileLocksState = FileLocksState()
    let startupState = StartupState()
    let storageState = StorageState()
    let uninstallerState = UninstallerState()
    let appEnergyState = AppEnergyState()
    let terminationState = TerminationState()
    let processListSignal = ProcessListSignal()

    // Live Metrics (高频采样字段：每次 tick 合并发送一次 objectWillChange，避免逐字段重复广播)
    var cpu = CPUMetrics()
    var memory = MemoryMetrics()
    var disk = DiskMetrics()
    var network = NetworkMetrics()
    var gpu = GPUMetrics()
    var battery = BatteryMetrics()
    var thermal = ThermalMetrics()
    private var fanControlInFlight = false
    var isUpdatingFanControl: Bool {
        fanControlInFlight || AppUpdateManager.shared.isInstalling
    }
    private var isPrivilegedTerminationInFlight: Bool = false

    private(set) var performanceHistory = PerformanceHistory()
    private var performanceHistoryRequest: UInt64 = 0

    // 进程页及浮窗仍使用最近 60 个读数，随每次采样刷新缓存，避免视图 body 反复扫描历史数组。
    private(set) var cpuHistory: [Double] = []
    private(set) var cpuSysHistory: [Double] = []
    private(set) var memHistory: [Double] = []
    private(set) var netDownHistory: [Double] = []
    private(set) var netUpHistory: [Double] = []
    private(set) var diskReadHistory: [Double] = []
    private(set) var diskWriteHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []

    // Live Process Snapshot
    var processes: [ProcessItem] = []
    var appGroups: [AppProcessGroup] = []
    var runningAppCount: Int = 0
    private(set) var highLoadProcessCount: Int = 0
    private(set) var hasCompletedInitialSample: Bool = false
    private(set) var selectedProcessPorts = PortScanResult()
    var selectedPid: Int32? = nil {
        willSet {
            if selectedPid != newValue {
                objectWillChange.send()
                selectedProcessPorts = PortScanResult()
            }
        }
        didSet {
            if processListSignal.selectedPid != selectedPid {
                processListSignal.selectedPid = selectedPid
            }
        }
    }

    // Convenience forwarding properties to low-frequency sub-stores
    var fileLocks: [FileLockItem] {
        get { fileLocksState.fileLocks }
        set { fileLocksState.fileLocks = newValue }
    }
    var fileLockTargetPath: String {
        get { fileLocksState.fileLockTargetPath }
        set { fileLocksState.fileLockTargetPath = newValue }
    }
    var isScanningFileLocks: Bool {
        get { fileLocksState.isScanningFileLocks }
        set { fileLocksState.isScanningFileLocks = newValue }
    }
    var startupItems: [StartupItem] {
        get { startupState.startupItems }
        set { startupState.startupItems = newValue }
    }
    var activeNav: MainNavTab {
        get { navigation.activeNav }
        set { navigation.activeNav = newValue }
    }
    var activePerfTab: PerformanceSubTab {
        get { navigation.activePerfTab }
        set { navigation.activePerfTab = newValue }
    }
    var toastMessage: String? {
        get { navigation.toastMessage }
        set { navigation.toastMessage = newValue }
    }

    // Visibility state (used to throttle/skip off-screen heavy collectors)
    @Published private(set) var isMainWindowVisible = false
    private var isPopoverVisible: Bool = false
    private var popoverTab: PopoverTab = .procs

    // Collectors (metrics on workerQueue, process polling on processQueue, port polling on connectionsQueue, one-off scans on auxiliaryQueue)
    private let workerQueue = DispatchQueue(label: "com.tarsier.metrics.worker", qos: .default)
    private let processQueue = DispatchQueue(label: "com.tarsier.process.worker", qos: .default)
    private let connectionsQueue = DispatchQueue(label: "com.tarsier.connections.worker", qos: .userInitiated)
    private let auxiliaryQueue = DispatchQueue(label: "com.tarsier.auxiliary.worker", qos: .userInitiated)
    private let connectionsScanner = PortAndFileLockScanner()

    private final class ConnectionsScanControl: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var cancelActiveTask: (@Sendable () -> Void)?

        func bumpGeneration() -> UInt64 {
            let cancelToRun: (@Sendable () -> Void)?
            let next: UInt64
            lock.lock()
            generation &+= 1
            next = generation
            cancelToRun = cancelActiveTask
            cancelActiveTask = nil
            lock.unlock()
            cancelToRun?()
            return next
        }

        func isCurrent(_ gen: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return generation == gen
        }

        func registerCancel(_ handler: (@escaping @Sendable () -> Void), for gen: UInt64) -> Bool {
            lock.lock()
            guard generation == gen else {
                lock.unlock()
                return false
            }
            cancelActiveTask = handler
            lock.unlock()
            return true
        }

        func clearCancel(for gen: UInt64) {
            lock.lock()
            if generation == gen {
                cancelActiveTask = nil
            }
            lock.unlock()
        }
    }
    private let connectionsScanControl = ConnectionsScanControl()
    private let storageScanQueue = DispatchQueue(label: "com.tarsier.storage.scan", qos: .utility)
    private let trashActionQueue = DispatchQueue(label: "com.tarsier.storage.trash", qos: .userInitiated)
    private let trashDialogController = TarsierModalDialogWindowController()
    private let iconLoaderQueue = DispatchQueue(label: "com.tarsier.icon.loader", qos: .userInitiated)
    /// 轻量系统指标采集器的可变状态只在 workerQueue 读写。
    private final class MetricsSamplingState: @unchecked Sendable {
        let cpuMemCollector = CPUAndMemoryCollector()
        let netDiskCollector = NetworkAndDiskCollector()
        let sensorCollector = HardwareSensorsCollector()
    }
    /// 进程、端口与规则执行记录的可变状态只在 processQueue 读写，避免拖慢基础曲线采集。
    private final class ProcessSamplingState: @unchecked Sendable {
        let processCollector: ProcessCollector
        let portLockScanner = PortAndFileLockScanner()
        var appliedRuleKeys: Set<String> = []
        var lastProcesses: [ProcessItem] = []
        var lastProcessSampleTime: TimeInterval = 0

        init(processCollector: ProcessCollector) {
            self.processCollector = processCollector
        }
    }
    private let metricsSamplingState = MetricsSamplingState()
    private let processSamplingState: ProcessSamplingState
    private nonisolated var metricsSampling: MetricsSamplingState {
        dispatchPrecondition(condition: .onQueue(workerQueue))
        return metricsSamplingState
    }
    private nonisolated var processSampling: ProcessSamplingState {
        dispatchPrecondition(condition: .onQueue(processQueue))
        return processSamplingState
    }
    private let startupManager = StartupManager()
    private var isLoadingStartupItems = false
    private let diskScanEngine = DiskScanEngine()
    private let uninstallerService = AppUninstallerService()
    private var appSizeTask: Task<Void, Never>?
    private var uninstallPlanTask: Task<Void, Never>?
    private var pendingAppPath: String?
    private let storageCleanupService = StorageCleanupService()
    private var activeStorageScanToken: DiskScanEngine.CancellationToken? = nil
    private var activeStorageScanID: UUID? = nil
    private var storageCacheEvictionTask: Task<Void, Never>? = nil
    let historyStore: HistoryStore
    let advisor = EfficiencyAdvisor()

    // Cached snapshots & timestamps (metrics exclusively on workerQueue)
    nonisolated(unsafe) private var lastThermalSnap = ThermalMetrics()
    nonisolated(unsafe) private var lastDiskSnap = DiskMetrics()
    nonisolated(unsafe) private var lastBatterySnap = BatteryMetrics()
    nonisolated(unsafe) private var lastTempSampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastBatterySampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastHistoryRecordTime: TimeInterval = 0
    nonisolated(unsafe) private var lastPruneTime: TimeInterval = 0

    // Process/energy timestamps (exclusively on processQueue)
    nonisolated(unsafe) private var lastEnergySampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastRuleProcessScanTime: TimeInterval = 0
    nonisolated(unsafe) private var lastSelectedPidPortScanTime: TimeInterval = 0

    // Per-app energy accumulator state (accessed exclusively on processQueue)
    private struct PidEnergyKey: Hashable {
        let pid: Int32
        let startTimeKey: UInt64
    }
    private struct AppEnergyMeta {
        var appName: String
        var bundlePath: String?
        var executablePath: String
        var primaryPid: Int32
        var isRosetta: Bool
    }
    private struct AppEnergySnapshot: Sendable {
        let liveItems: [AppEnergyItem]
        let cumulativeItems: [AppEnergyItem]
        let hasHardware: Bool
        let totalLiveWatts: Double
        let totalCumulativeWh: Double
        let sinceDate: Date?
    }
    nonisolated(unsafe) private var seenEnergyPids: Set<PidEnergyKey> = []
    nonisolated(unsafe) private var appEnergyTotalNj: [String: UInt64] = [:]
    nonisolated(unsafe) private var appEnergySmoothedWatts: [String: Double] = [:]
    nonisolated(unsafe) private var appEnergyMeta: [String: AppEnergyMeta] = [:]
    nonisolated(unsafe) private var energyAccumulatorSinceDate: Date? = nil

    private var timer: Timer?
    private var samplingActivity: NSObjectProtocol?
    private var isSamplingMetrics: Bool = false
    private var pendingMetricsForceAll: Bool = false
    private var isSamplingProcesses: Bool = false
    private var pendingProcessForceAll: Bool = false
    private var isSamplingConnections: Bool = false
    private var pendingConnectionsForce: Bool = false
    private var lastConnectionsScanTime: TimeInterval = 0
    private var hasCompletedInitialMetrics: Bool = false
    private var hasCompletedInitialProcesses: Bool = false
    private var deferredChangeWorkItem: DispatchWorkItem?
    private var iconCache: [String: NSImage] = [:]
    private var iconCacheOrder: [String] = []
    private var pendingIconCallbacks: [String: [@MainActor (NSImage) -> Void]] = [:]
    private lazy var genericExecutableIcon: NSImage = {
        let src = NSWorkspace.shared.icon(for: .unixExecutable)
        return Self.rasterizedIcon(from: src, pointSize: 32, scale: 2)
    }()
    private lazy var selfAppIcon: NSImage = {
        let src = NSApp.applicationIconImage ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        return Self.rasterizedIcon(from: src, pointSize: 32, scale: 2)
    }()

    var onMenuBarUpdate: (() -> Void)?
    var onMenuBarLayoutChange: (() -> Void)?
    var onOpenMainWindowTab: ((MainNavTab) -> Void)?
    var onInitialSampleComplete: (() -> Void)?

    init(historyStore: HistoryStore, processCollector: ProcessCollector = ProcessCollector()) {
        self.historyStore = historyStore
        self.processSamplingState = ProcessSamplingState(processCollector: processCollector)
        self.metricsSamplingState.netDiskCollector.onVolumeCapacityUpdated = { [weak self] in
            guard let self else { return }
            self.workerQueue.async { [weak self] in
                guard let self else { return }
                let volumes = self.metricsSampling.netDiskCollector.recollectVolumesFromCache()
                Task { @MainActor [weak self] in
                    self?.applyVolumeSnapshot(volumes)
                }
            }
        }
    }

    func start() {
        stop()
        // 允许系统正常空闲休眠，但禁止 App Nap 节流后台定时器与采样队列
        samplingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled],
            reason: "Continuous system telemetry and history sampling"
        )
        // 启动时做一次完整轻扫初始化各项基础读数，不扫描全机端口/启动项/历史（按需懒加载）
        sampleNow(includeConnections: false, forceAll: true)
        FanHelperManager.shared.refreshStatus()
        scheduleTimer()
    }

    func restartTimer() {
        scheduleTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let samplingActivity {
            ProcessInfo.processInfo.endActivity(samplingActivity)
            self.samplingActivity = nil
        }
        pendingMetricsForceAll = false
        pendingProcessForceAll = false
        pendingConnectionsForce = false
        _ = connectionsScanControl.bumpGeneration()
        connectionsState.isScanning = false
        deferredChangeWorkItem?.cancel()
        deferredChangeWorkItem = nil
    }

    private func refreshRecentHistoryCaches(menuBarOnly: Bool = false) {
        cpuHistory = performanceHistory.recentValues { $0.cpu }
        // 后台只有菜单栏 CPU 波形使用这些缓存，重新显示窗口时再补齐其余曲线。
        guard !menuBarOnly else { return }
        cpuSysHistory = performanceHistory.recentValues { $0.details?.cpuSystem }
        memHistory = performanceHistory.recentValues { $0.memory }
        netDownHistory = performanceHistory.recentValues { $0.netDown }
        netUpHistory = performanceHistory.recentValues { $0.details?.netUp }
        diskReadHistory = performanceHistory.recentValues { $0.details?.diskRead }
        diskWriteHistory = performanceHistory.recentValues { $0.details?.diskWrite }
        gpuHistory = performanceHistory.recentValues { $0.gpu }
    }

    private func publishUIUpdate(deferIfProcessesInFlight: Bool = false) {
        guard isMainWindowVisible || isPopoverVisible else { return }
        if deferIfProcessesInFlight && isSamplingProcesses && hasCompletedInitialSample {
            guard deferredChangeWorkItem == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.deferredChangeWorkItem = nil
                if self.isMainWindowVisible || self.isPopoverVisible {
                    self.objectWillChange.send()
                }
            }
            deferredChangeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: item)
            return
        }
        deferredChangeWorkItem?.cancel()
        deferredChangeWorkItem = nil
        objectWillChange.send()
    }

    // MARK: - Visibility & Tab Lifecycle

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        if timer != nil { scheduleTimer() }
        if visible {
            refreshRecentHistoryCaches()
            storageCacheEvictionTask?.cancel()
            storageCacheEvictionTask = nil
            sampleNow(includeConnections: activeNav == .connections, forceAll: true)
            if activeNav == .storage {
                refreshStorageVolumes()
                ensureDefaultStorageTargetSelected()
            }
        } else {
            releaseLongRangeHistory()
            // 主窗口关闭后延迟 5 分钟自动释放大目录树缓存，保持后台常驻轻量化
            storageCacheEvictionTask?.cancel()
            storageCacheEvictionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                guard !Task.isCancelled, let self, !self.isMainWindowVisible else { return }
                self.storageCacheEvictionTask = nil
                self.releaseHiddenStorageIfExpired()
            }
        }
    }

    private func releaseHiddenStorageIfExpired() {
        guard !isMainWindowVisible, storageCacheEvictionTask == nil, activeStorageScanID == nil else { return }
        let previous = storageState.result
        storageState.result = nil
        storageState.progress = nil
        // 大目录树的最后一次释放移出主线程。
        if let previous { storageScanQueue.async { withExtendedLifetime(previous) {} } }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if timer != nil { scheduleTimer() }
        let layout = AppSettings.shared.popoverLayout
        if !visible {
            popoverTab = layout.enabledGroupTabs.first ?? .procs
        } else {
            refreshRecentHistoryCaches()
            let includePorts = layout.needsPortsRefresh(activeGroupTab: popoverTab)
            sampleNow(includeConnections: includePorts, forceAll: true)
            refreshStorageVolumes()
            if layout.contains(.toolHideDesktopIcons)
                || layout.contains(.toolShowHiddenFiles)
                || layout.contains(.toolToggleAppearance)
                || layout.contains(.toolDSStoreManager) {
                SystemToolManager.shared.refreshFinderTweaks()
            }
            if layout.contains(.toolSystemProxyReset) {
                SystemToolManager.shared.refreshProxySnapshots()
            }
            if layout.contains(.toolEjectAllVolumes) {
                SystemToolManager.shared.refreshExternalVolumes()
            }
            if layout.contains(.toolSleepAssertions) {
                SystemToolManager.shared.refreshSleepAssertions()
            }
            if layout.contains(.toolNetworkDiagnostics) {
                SystemToolManager.shared.refreshNetworkSnapshot()
            }
        }
    }

    func setPopoverTab(_ tab: PopoverTab) {
        guard popoverTab != tab else { return }
        popoverTab = tab
        guard isPopoverVisible else { return }
        if tab == .ports { refreshConnectionsNow() }
        if tab == .procs { sampleNow(forceAll: true) }
    }

    func selectNav(_ tab: MainNavTab) {
        guard activeNav != tab else { return }
        if activeNav == .performance { releaseLongRangeHistory() }
        activeNav = tab
        switch tab {
        case .processes, .performance:
            if isMainWindowVisible { sampleNow(forceAll: true) }
        case .connections:
            if isMainWindowVisible { refreshConnectionsNow() }
        case .startup:
            if startupItems.isEmpty { refreshStartupItems() }
        case .storage:
            refreshStorageVolumes()
        case .uninstaller:
            if uninstallerState.apps.isEmpty { refreshInstalledApps() }
        default:
            break
        }
    }

    nonisolated static func samplingInterval(requested: TimeInterval, visible: Bool, battery: BatteryMetrics) -> TimeInterval {
        let onBattery = battery.isPresent && !battery.isPluggedIn && !battery.isCharging
        return max(!visible && onBattery ? 2 : 0.5, requested)
    }

    private func scheduleTimer() {
        let interval = Self.samplingInterval(
            requested: AppSettings.shared.refreshInterval,
            visible: isMainWindowVisible || isPopoverVisible, battery: battery
        )
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleNow()
            }
        }
        // 允许系统合并定时器唤醒，降低功耗与 CPU 唤醒次数；加入 .common 模式避免滚动/交互期间停刷
        t.tolerance = min(0.35, interval * 0.25)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func sampleNow(includeConnections: Bool = false, forceAll: Bool = false) {
        sampleMetricsNow(forceAll: forceAll)
        sampleProcessesNow(forceAll: forceAll)
        sampleConnectionsNow(force: includeConnections)
    }

    private func completeInitialSampleIfReady() {
        guard !hasCompletedInitialSample, hasCompletedInitialMetrics, hasCompletedInitialProcesses else { return }
        hasCompletedInitialSample = true
        let callback = onInitialSampleComplete
        onInitialSampleComplete = nil
        callback?()
    }

    private func sampleMetricsNow(forceAll: Bool) {
        guard !isSamplingMetrics else {
            if forceAll {
                pendingMetricsForceAll = true
            }
            return
        }
        isSamplingMetrics = true

        let settings = AppSettings.shared
        let retentionDays = settings.historyRetentionDays

        let mainVisible = isMainWindowVisible
        let popVisible = isPopoverVisible
        let anyVisible = mainVisible || popVisible
        let nav = activeNav
        let perfTab = activePerfTab
        let viewingBatteryPerf = mainVisible && nav == .performance && perfTab == .battery
        let viewingThermalPerf = mainVisible && nav == .performance && perfTab == .thermal
        let viewingPerfOrProcs = popVisible || (mainVisible && (nav == .processes || nav == .performance))
        let wantPower = settings.showMenuBarPower
        let wantCPUHeat = anyVisible || settings.showMenuBarTemp || settings.effectiveShowMenuBarIcon(
            hasTemperature: cpu.temperatureC != nil,
            hasBattery: battery.isPresent,
            hasFans: thermal.hasFans,
            hasPower: thermal.effectiveSystemPowerWatts != nil
        )
        let wantFans = settings.showMenuBarFan
        let wantTemp = wantCPUHeat || wantFans || wantPower || forceAll || thermal.needsFanControlCheck
        let wantNet = viewingPerfOrProcs || (mainVisible && nav == .settings) || settings.showMenuBarNetwork || forceAll
        let wantBattery = popVisible || (mainVisible && (nav == .performance || nav == .toolbox)) || settings.showMenuBarBattery || SystemToolManager.shared.isChargeLimitEnabled || forceAll
        let isFirstSample = !hasCompletedInitialMetrics

        let qos: DispatchQoS = (isFirstSample || anyVisible || forceAll) ? .userInitiated : .default
        workerQueue.async(qos: qos) { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate

            let shouldRecordHistory = (self.lastHistoryRecordTime == 0) || ((now - self.lastHistoryRecordTime) >= 10.0)
            let tempInterval: TimeInterval = viewingThermalPerf ? 0.9 : 2.0
            let shouldScanTemp = shouldRecordHistory || (wantTemp && (forceAll || self.lastTempSampleTime == 0 || (now - self.lastTempSampleTime) >= tempInterval))
            let batteryInterval: TimeInterval = viewingBatteryPerf ? 2.0 : 5.0
            let shouldScanBattery = shouldRecordHistory || (wantBattery && (forceAll || self.lastBatterySampleTime == 0 || (now - self.lastBatterySampleTime) >= batteryInterval))
            let shouldScanDisk = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanGPU = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanNet = wantNet || shouldRecordHistory

            // 1. 始终采集的轻量核心指标（CPU + 内存，< 0.1ms）
            var cpuSnap = self.metricsSampling.cpuMemCollector.collectCPU()
            let memSnap = self.metricsSampling.cpuMemCollector.collectMemory()

            // 首次冷启动快速发布：先采集极速指标（网络 / 磁盘 / 电池，< 10ms），不等 SMC 探测与全机进程扫描即可先行点亮界面
            var earlyNetSnap: NetworkMetrics? = nil
            var earlyDiskSnap: DiskMetrics? = nil
            var earlyBatSnap: BatteryMetrics? = nil
            if isFirstSample {
                if shouldScanNet { earlyNetSnap = self.metricsSampling.netDiskCollector.collectNetwork() }
                if shouldScanDisk {
                    let d = self.metricsSampling.netDiskCollector.collectDisk()
                    self.lastDiskSnap = d
                    earlyDiskSnap = d
                }
                if shouldScanBattery {
                    let b = self.metricsSampling.sensorCollector.collectBattery()
                    self.lastBatterySnap = b
                    self.lastBatterySampleTime = now
                    earlyBatSnap = b
                }
                let quickCPU = cpuSnap
                let quickMem = memSnap
                let quickNet = earlyNetSnap
                let quickDisk = earlyDiskSnap
                let quickBat = earlyBatSnap
                Task { @MainActor in
                    guard !self.hasCompletedInitialMetrics else { return }
                    if self.isMainWindowVisible || self.isPopoverVisible { self.objectWillChange.send() }
                    self.cpu = quickCPU
                    self.memory = quickMem
                    if let quickNet { self.network = quickNet }
                    if let quickDisk { self.disk = quickDisk }
                    if let quickBat {
                        self.battery = quickBat
                        SystemToolManager.shared.updateBatteryTelemetry(quickBat)
                    }
                    self.onMenuBarUpdate?()
                }
            }

            // 2. 菜单栏只读取所需传感器。历史、窗口、手动风扇和强制刷新使用完整读数。
            var sampledThermal: ThermalMetrics?
            if shouldScanTemp {
                let full = anyVisible || shouldRecordHistory || forceAll || self.lastThermalSnap.needsFanControlCheck
                let scope: HardwareSensorsCollector.ThermalScope = full ? .full : .menuBar(cpu: wantCPUHeat, fans: wantFans, power: wantPower)
                let reading = self.metricsSampling.sensorCollector.collectTemperatures(scope: scope)
                sampledThermal = reading
                if full {
                    self.lastThermalSnap = reading
                } else {
                    if wantCPUHeat { self.lastThermalSnap.cpuTemperatureC = reading.cpuTemperatureC }
                    if wantFans { self.lastThermalSnap.fans = reading.fans }
                    if wantPower {
                        self.lastThermalSnap.systemPowerWatts = reading.systemPowerWatts
                        self.lastThermalSnap.dcInPowerWatts = reading.dcInPowerWatts
                        self.lastThermalSnap.dcInVoltageV = reading.dcInVoltageV
                        self.lastThermalSnap.dcInCurrentA = reading.dcInCurrentA
                    }
                }
                self.lastTempSampleTime = now
            }
            cpuSnap.temperatureC = self.lastThermalSnap.cpuTemperatureC

            // 3. 按需采集网络（首采已在快速阶段采集时直接复用）
            let netSnap: NetworkMetrics? = earlyNetSnap ?? (shouldScanNet ? self.metricsSampling.netDiskCollector.collectNetwork() : nil)

            // 4. 按需采集磁盘（仅窗口可见或写历史时；首采复用快速阶段快照并补齐 SMC 温度）
            var diskSnap: DiskMetrics? = nil
            if shouldScanDisk {
                var d = earlyDiskSnap ?? self.metricsSampling.netDiskCollector.collectDisk(refreshDetails: anyVisible || forceAll)
                if d.smartTemperatureC == nil {
                    d.smartTemperatureC = self.lastThermalSnap.nandTemperatureC
                }
                self.lastDiskSnap = d
                diskSnap = d
            }

            // 5. 按需采集 GPU（仅窗口可见或写历史时）
            var gpuSnap: GPUMetrics? = nil
            if shouldScanGPU {
                var g = self.metricsSampling.sensorCollector.collectGPU()
                g.temperatureC = self.lastThermalSnap.gpuTemperatureC
                g.zoneTemperatures = self.lastThermalSnap.gpuZoneTemperatures
                gpuSnap = g
            }

            // 6. 按需采集电池（每 5 秒；首采复用快速阶段快照并补齐 SMC 温度）
            var batSnap: BatteryMetrics? = nil
            if shouldScanBattery {
                var b = earlyBatSnap ?? self.metricsSampling.sensorCollector.collectBattery()
                if b.temperatureC == nil {
                    b.temperatureC = self.lastThermalSnap.batteryTemperatureC
                }
                self.lastBatterySnap = b
                self.lastBatterySampleTime = now
                batSnap = b
            }

            // 合并 IOKit 电池 / NVMe 温度到统一传感器视图，避免 SMC 未暴露时缺失
            var thermalSnap = self.lastThermalSnap
            if thermalSnap.batteryTemperatureC == nil, let batTemp = (batSnap ?? self.lastBatterySnap).temperatureC {
                thermalSnap.batteryTemperatureC = batTemp
                if !thermalSnap.temperatureSensors.contains(where: { $0.id == "battery" }) {
                    thermalSnap.temperatureSensors.append(TemperatureSensorItem(
                        id: "battery", category: .battery, nameZh: "电池模组", nameEn: "Battery Pack", temperatureC: batTemp, source: "AppleSmartBattery"
                    ))
                }
            }
            if thermalSnap.nandTemperatureC == nil, let ssdTemp = (diskSnap ?? self.lastDiskSnap).smartTemperatureC {
                thermalSnap.nandTemperatureC = ssdTemp
                if !thermalSnap.temperatureSensors.contains(where: { $0.id == "nand" }) {
                    thermalSnap.temperatureSensors.append(TemperatureSensorItem(
                        id: "nand", category: .nand, nameZh: "SSD / NAND", nameEn: "SSD / NAND", temperatureC: ssdTemp, source: "NVMe SMART"
                    ))
                }
            }

            // 实时曲线与本地快照共用采样时间及单位，未采集的指标留空。
            let sample = PerformanceSample(
                timestamp: now + Date.timeIntervalBetween1970AndReferenceDate,
                cpu: cpuSnap, memory: memSnap, disk: diskSnap, network: netSnap, gpu: gpuSnap,
                battery: batSnap, thermal: sampledThermal
            )
            // 7. 每 10 秒将历史落盘与 Top 进程收集派发到 processQueue，绝不阻塞基础指标采集
            if shouldRecordHistory {
                self.lastHistoryRecordTime = now
                self.enqueueHistoryRecord(
                    sample: sample,
                    totalMemoryBytes: memSnap.totalBytes,
                    includeInspectorDetails: anyVisible,
                    qos: qos
                )
                if self.lastPruneTime == 0 || (now - self.lastPruneTime) >= 300.0 {
                    self.lastPruneTime = now
                    self.historyStore.pruneOlderThan(days: retentionDays)
                }
            }

            Task { @MainActor in
                // 同轮采样中进程即将返回时合并为一次 objectWillChange，减少整页重复重绘。
                self.publishUIUpdate(deferIfProcessesInFlight: true)
                self.cpu = cpuSnap
                self.memory = memSnap
                self.performanceHistory.append(sample, isSnapshot: shouldRecordHistory)
                self.refreshRecentHistoryCaches(menuBarOnly: !self.isMainWindowVisible && !self.isPopoverVisible)
                if let netSnap { self.network = netSnap }
                if let diskSnap { self.disk = diskSnap }
                if let gpuSnap { self.gpu = gpuSnap }
                if let batSnap {
                    self.battery = batSnap
                    SystemToolManager.shared.updateBatteryTelemetry(batSnap)
                    if self.timer != nil { self.scheduleTimer() }
                }
                self.thermal = thermalSnap

                self.isSamplingMetrics = false
                if !self.hasCompletedInitialMetrics {
                    self.hasCompletedInitialMetrics = true
                }
                self.completeInitialSampleIfReady()
                self.onMenuBarUpdate?()
                if self.pendingMetricsForceAll {
                    self.pendingMetricsForceAll = false
                    self.sampleMetricsNow(forceAll: true)
                }
            }
        }
    }

    private func sampleConnectionsNow(force: Bool) {
        let viewingPorts = (isMainWindowVisible && activeNav == .connections)
            || (isPopoverVisible && AppSettings.shared.popoverLayout.needsPortsRefresh(activeGroupTab: popoverTab))
        guard force || viewingPorts else { return }

        let now = Date().timeIntervalSinceReferenceDate
        if !force, lastConnectionsScanTime != 0, (now - lastConnectionsScanTime) < 3.0 {
            return
        }

        if isSamplingConnections {
            if force {
                pendingConnectionsForce = true
                _ = connectionsScanControl.bumpGeneration()
            }
            return
        }

        isSamplingConnections = true
        if force || !connectionsState.hasCompletedInitialScan {
            connectionsState.isScanning = true
        }
        let emitProgressivePartial = !connectionsState.hasCompletedInitialScan
        let generation = connectionsScanControl.bumpGeneration()
        let control = connectionsScanControl
        let scanner = connectionsScanner

        var knownSnapshot: [Int32: (startTimeKey: UInt64, name: String)] = [:]
        knownSnapshot.reserveCapacity(processes.count)
        for proc in processes {
            knownSnapshot[proc.pid] = (startTimeKey: proc.startTimeKey, name: proc.name)
        }

        connectionsQueue.async(qos: .userInitiated) { [weak self] in
            let targets = ProcessCollector.listProcessTargets(knownNames: knownSnapshot)
            let onPartial: ((PortScanResult) -> Void)? = emitProgressivePartial ? { partial in
                guard control.isCurrent(generation) else { return }
                Task { @MainActor [weak self] in
                    guard let self, control.isCurrent(generation) else { return }
                    self.connectionsState.scan = partial
                    self.connectionsState.hasCompletedInitialScan = true
                }
            } : nil

            let finalScan = scanner.scanConnections(
                targets: targets,
                onlyPID: nil,
                allowSystemTableFallback: true,
                shouldCancel: { !control.isCurrent(generation) },
                registerCancel: { handler in control.registerCancel(handler, for: generation) },
                onPartialResult: onPartial
            )
            control.clearCancel(for: generation)
            let completedAt = Date().timeIntervalSinceReferenceDate

            Task { @MainActor [weak self] in
                guard let self else { return }
                if control.isCurrent(generation) {
                    self.connectionsState.scan = finalScan
                    self.connectionsState.hasCompletedInitialScan = true
                    self.lastConnectionsScanTime = completedAt
                }
                self.isSamplingConnections = false
                if self.pendingConnectionsForce {
                    self.pendingConnectionsForce = false
                    self.sampleConnectionsNow(force: true)
                } else {
                    self.connectionsState.isScanning = false
                }
            }
        }
    }

    private func sampleProcessesNow(forceAll: Bool) {
        let settings = AppSettings.shared
        let rules = settings.automationRules.filter(\.isEnabled)
        let mainVisible = isMainWindowVisible
        let popVisible = isPopoverVisible
        let anyVisible = mainVisible || popVisible
        let nav = activeNav
        let perfTab = activePerfTab
        let popoverLayout = settings.popoverLayout
        let processPage = mainVisible && nav == .processes
        let viewingProcesses = (popVisible && (popoverLayout.contains(.procList) || (popoverLayout.contains(.tabGroup) && popoverTab == .procs))) || processPage
        let viewingBatteryPerf = mainVisible && nav == .performance && perfTab == .battery
        let currentSelectedPid = processPage ? selectedPid : nil
        let needsInitialProcesses = processes.isEmpty
        let existingEnergyEmpty = appEnergyState.isEmpty
        let isFirstProcessSample = !hasCompletedInitialProcesses
        let totalMemoryBytes = memory.totalBytes

        guard viewingProcesses || viewingBatteryPerf || !rules.isEmpty || forceAll || needsInitialProcesses || currentSelectedPid != nil else {
            return
        }

        guard !isSamplingProcesses else {
            if forceAll {
                pendingProcessForceAll = true
            }
            return
        }
        isSamplingProcesses = true

        let qos: DispatchQoS = (isFirstProcessSample || anyVisible || forceAll) ? .userInitiated : .default
        processQueue.async(qos: qos) { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate

            let shouldScanEnergy = viewingBatteryPerf && (forceAll || existingEnergyEmpty || self.lastEnergySampleTime == 0 || (now - self.lastEnergySampleTime) >= 2.0)
            let shouldScanRules = !rules.isEmpty && (self.lastRuleProcessScanTime == 0 || (now - self.lastRuleProcessScanTime) >= 3.0)
            let shouldScanSelectedPorts = currentSelectedPid != nil && (forceAll || self.lastSelectedPidPortScanTime == 0 || (now - self.lastSelectedPidPortScanTime) >= 2.0)
            let shouldScanProcesses = viewingProcesses || shouldScanEnergy || shouldScanRules || forceAll || needsInitialProcesses
            let publishProcesses = viewingProcesses || forceAll || needsInitialProcesses

            var procList: [ProcessItem]? = nil
            var groups: [AppProcessGroup]? = nil
            var highLoadCount: Int? = nil
            var energySnap: AppEnergySnapshot? = nil
            var triggeredRuleIDs: [UUID] = []

            if shouldScanProcesses {
                let collected = self.processSampling.processCollector.collectProcesses(includeInspectorDetails: publishProcesses)
                procList = collected
                self.processSampling.lastProcesses = collected
                self.processSampling.lastProcessSampleTime = Date().timeIntervalSinceReferenceDate
                if publishProcesses {
                    groups = Self.buildAppGroups(from: collected)
                    highLoadCount = collected.reduce(0) {
                        $0 + (ProcessItem.isHighLoad(cpu: $1.cpuPercent, memory: $1.memoryBytes, totalMemory: totalMemoryBytes) ? 1 : 0)
                    }
                }
                let energy = self.updateAndBuildAppEnergy(from: collected, buildList: shouldScanEnergy)
                if shouldScanEnergy {
                    energySnap = energy
                    self.lastEnergySampleTime = now
                }

                // 自动化规则检查
                if !rules.isEmpty {
                    self.lastRuleProcessScanTime = now
                    for p in collected {
                        for rule in rules {
                            let key = "\(rule.id.uuidString)-\(p.pid)"
                            if self.processSampling.appliedRuleKeys.contains(key) { continue }
                            let pattern = rule.matchPattern.lowercased()
                            guard !pattern.isEmpty else { continue }
                            if p.name.lowercased().contains(pattern) || p.executablePath.lowercased().contains(pattern) {
                                let ok: Bool
                                switch rule.action {
                                case .efficiencyMode:
                                    ok = ProcessCollector.setEfficiencyMode(for: p, enabled: true)
                                case .lowPriority:
                                    ok = ProcessCollector.setNiceValue(pid: p.pid, nice: 15)
                                case .highPriority:
                                    ok = ProcessCollector.setNiceValue(pid: p.pid, nice: -5)
                                }
                                if ok {
                                    self.processSampling.appliedRuleKeys.insert(key)
                                    triggeredRuleIDs.append(rule.id)
                                }
                            }
                        }
                    }
                }
            }

            // 进程页右侧详情：仅针对当前选中的单个 PID 扫端口；受限进程降频，已退出进程不拉起 nettop。
            var selectedPorts: PortScanResult?
            if let selPid = currentSelectedPid, shouldScanSelectedPorts {
                let source = procList ?? self.processSampling.lastProcesses
                if let selectedProc = source.first(where: { $0.pid == selPid }) {
                    let isRestricted = selectedProc.isSystemRestricted
                    let restrictedDue = forceAll || self.lastSelectedPidPortScanTime == 0 || (now - self.lastSelectedPidPortScanTime) >= 10.0
                    if !isRestricted || restrictedDue {
                        selectedPorts = self.processSampling.portLockScanner.scanConnections(
                            forPid: selPid,
                            processName: selectedProc.name,
                            allowSystemTableFallback: isRestricted ? restrictedDue : forceAll
                        )
                        self.lastSelectedPidPortScanTime = now
                    }
                }
            }

            Task { @MainActor in
                self.publishUIUpdate(deferIfProcessesInFlight: false)
                if let energySnap {
                    self.appEnergyState.apply(
                        liveItems: energySnap.liveItems,
                        cumulativeItems: energySnap.cumulativeItems,
                        hasHardware: energySnap.hasHardware,
                        totalLiveWatts: energySnap.totalLiveWatts,
                        totalCumulativeWh: energySnap.totalCumulativeWh,
                        sinceDate: energySnap.sinceDate
                    )
                }
                if let procList {
                    self.advisor.update(processes: procList, cpu: self.cpu, battery: self.battery, thermal: self.thermal,
                                        sampledAt: now, popoverOpen: self.isPopoverVisible)
                }
                if let procList, let groups {
                    self.processes = procList
                    self.appGroups = groups
                    if let highLoadCount {
                        self.highLoadProcessCount = highLoadCount
                    }
                    self.terminationState.prune(liveProcesses: procList)
                    self.runningAppCount = groups.reduce(0) { $0 + ($1.bundlePath != nil ? 1 : 0) }
                    if self.selectedPid == nil {
                        self.selectedPid = procList.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid
                    }
                    self.processListSignal.bumpRevision()
                }
                if let selectedPorts, self.selectedPid == currentSelectedPid {
                    self.selectedProcessPorts = selectedPorts
                }

                if !triggeredRuleIDs.isEmpty {
                    for id in triggeredRuleIDs {
                        if let idx = AppSettings.shared.automationRules.firstIndex(where: { $0.id == id }) {
                            AppSettings.shared.automationRules[idx].hitCount += 1
                            AppSettings.shared.automationRules[idx].lastHitDate = Date()
                        }
                    }
                }

                self.isSamplingProcesses = false
                if procList != nil {
                    if !self.hasCompletedInitialProcesses {
                        self.hasCompletedInitialProcesses = true
                    }
                    self.completeInitialSampleIfReady()
                }
                if self.pendingProcessForceAll {
                    self.pendingProcessForceAll = false
                    self.sampleProcessesNow(forceAll: true)
                }
            }
        }
    }

    nonisolated private func enqueueHistoryRecord(
        sample: PerformanceSample,
        totalMemoryBytes: UInt64,
        includeInspectorDetails: Bool,
        qos: DispatchQoS
    ) {
        processQueue.async(qos: qos) { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate
            let reused = !self.processSampling.lastProcesses.isEmpty && (now - self.processSampling.lastProcessSampleTime) < 2.0
            let procList: [ProcessItem]
            var groups: [AppProcessGroup]? = nil
            var highLoadCount: Int? = nil
            if reused {
                procList = self.processSampling.lastProcesses
            } else {
                let collected = self.processSampling.processCollector.collectProcesses(includeInspectorDetails: includeInspectorDetails)
                self.processSampling.lastProcesses = collected
                self.processSampling.lastProcessSampleTime = Date().timeIntervalSinceReferenceDate
                _ = self.updateAndBuildAppEnergy(from: collected, buildList: false)
                if includeInspectorDetails {
                    groups = Self.buildAppGroups(from: collected)
                    highLoadCount = collected.reduce(0) {
                        $0 + (ProcessItem.isHighLoad(cpu: $1.cpuPercent, memory: $1.memoryBytes, totalMemory: totalMemoryBytes) ? 1 : 0)
                    }
                }
                procList = collected
            }
            let top = HistoryTopProcess.capture(procList, totalMemory: totalMemoryBytes)
            self.historyStore.record(sample, topProcesses: top) { [weak self] error in
                Task { @MainActor in
                    self?.showToast(L10n.t("历史记录写入失败", "History write failed") + " · " + error.localizedDescription)
                }
            }
            guard !reused else { return }
            Task { @MainActor in
                self.advisor.update(processes: procList, cpu: self.cpu, battery: self.battery, thermal: self.thermal,
                                    sampledAt: now, popoverOpen: self.isPopoverVisible)
                if includeInspectorDetails, let groups,
                   ((self.isMainWindowVisible || self.isPopoverVisible) && !(self.isMainWindowVisible && self.activeNav == .processes)) || self.processes.isEmpty {
                    self.publishUIUpdate(deferIfProcessesInFlight: false)
                    self.processes = procList
                    self.appGroups = groups
                    if let highLoadCount {
                        self.highLoadProcessCount = highLoadCount
                    }
                    self.terminationState.prune(liveProcesses: procList)
                    self.runningAppCount = groups.reduce(0) { $0 + ($1.bundlePath != nil ? 1 : 0) }
                    if self.selectedPid == nil {
                        self.selectedPid = procList.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid
                    }
                    self.processListSignal.bumpRevision()
                }
            }
        }
    }

    func refreshSelectedProcessConnections() {
        guard let pid = selectedPid else { return }
        let procName = processes.first(where: { $0.pid == pid })?.name ?? "PID \(pid)"
        processQueue.async(qos: .userInitiated) { [weak self] in
            guard let self else { return }
            let found = self.processSampling.portLockScanner.scanConnections(forPid: pid, processName: procName, allowSystemTableFallback: true)
            self.lastSelectedPidPortScanTime = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in
                if self.selectedPid == pid {
                    self.objectWillChange.send()
                    self.selectedProcessPorts = found
                }
            }
        }
    }

    private func releaseLongRangeHistory() {
        performanceHistoryRequest &+= 1
        performanceHistory.trimSnapshots(to: .tenMinutes)
    }

    func loadPerformanceHistory(for range: PerformanceRange = .oneDay) async {
        guard !Task.isCancelled else { return }
        // 短时段共用十分钟的缓存，包含本次启动前的快照。
        let requested: PerformanceRange = range.duration < PerformanceRange.tenMinutes.duration ? .tenMinutes : range
        performanceHistoryRequest &+= 1
        let request = performanceHistoryRequest
        performanceHistory.trimSnapshots(to: requested)
        guard performanceHistory.loadedRange != requested else { return }
        do {
            let stored = try await historyStore.fetchPerformance(through: Date().timeIntervalSince1970, range: requested)
            guard !Task.isCancelled, request == performanceHistoryRequest else { return }
            objectWillChange.send()
            performanceHistory.prepend(stored, for: requested)
        } catch {
            guard !Task.isCancelled, request == performanceHistoryRequest else { return }
            showToast(L10n.t("性能历史读取失败", "Performance history unavailable") + " · " + error.localizedDescription)
        }
    }

    func clearHistory() async throws {
        try await historyStore.clearAll()
        performanceHistoryRequest &+= 1
        objectWillChange.send()
        performanceHistory = PerformanceHistory()
        refreshRecentHistoryCaches()
        onMenuBarUpdate?()
    }

    // MARK: - Actions

    func openFileLocksForPath(_ path: String) {
        onOpenMainWindowTab?(.fileLocks)
        selectNav(.fileLocks)
        scanFileLocks(for: path)
    }

    // MARK: - App Uninstaller Actions

    func openAppUninstaller(forBundlePath path: String) {
        let norm = StorageActionService.normalizedPath(path)
        if let existing = uninstallerState.apps.first(where: { $0.bundlePath == norm }) {
            selectAppForUninstall(existing)
        } else {
            pendingAppPath = norm
            refreshInstalledApps()
        }
        selectNav(.uninstaller)
    }

    func refreshInstalledApps() {
        guard !uninstallerState.isLoadingApps, !uninstallerState.isExecutingUninstall else { return }
        appSizeTask?.cancel()
        uninstallPlanTask?.cancel()
        uninstallerState.isLoadingApps = true
        uninstallerState.isLoadingPlan = false
        uninstallerState.currentPlan = nil
        Task.detached(priority: .userInitiated) { [weak self, uninstallerService] in
            let apps = uninstallerService.discoverInstalledApps()
            await self?.publishInstalledApps(apps)
        }
    }

    private func publishInstalledApps(_ apps: [InstalledAppInfo]) {
        uninstallerState.apps = apps
        uninstallerState.isLoadingApps = false
        let target = pendingAppPath ?? uninstallerState.selectedAppPath
        let explicitSelection = pendingAppPath != nil
        pendingAppPath = nil
        if let target, let matched = apps.first(where: { $0.bundlePath == target }) {
            selectAppForUninstall(matched)
        } else if !explicitSelection, let first = apps.first {
            selectAppForUninstall(first)
        } else {
            uninstallerState.selectedAppPath = nil
            uninstallerState.currentPlan = nil
            if explicitSelection {
                showToast(L10n.t("未找到指定应用，请检查路径", "The selected application was not found"))
            }
        }
        let selectedPath = uninstallerState.selectedAppPath
        appSizeTask = Task.detached(priority: .utility) { [weak self] in
            let paths = apps.map(\.bundlePath)
            for path in paths.filter({ $0 == selectedPath }) + paths.filter({ $0 != selectedPath }) {
                guard !Task.isCancelled else { return }
                let size = AppUninstallerService.calculateAllocatedSize(atPath: path)
                await self?.publishAppSize(size, path: path)
            }
        }
    }

    private func publishAppSize(_ size: UInt64, path: String) {
        guard !Task.isCancelled, let i = uninstallerState.apps.firstIndex(where: { $0.bundlePath == path }) else { return }
        var app = uninstallerState.apps[i]
        app.bundleSizeBytes = size
        app.hasMeasuredSize = true
        uninstallerState.apps[i] = app
        if var plan = uninstallerState.currentPlan, plan.app.bundlePath == path {
            plan.updateAppSize(from: app)
            uninstallerState.currentPlan = plan
        }
    }

    func selectAppForUninstall(_ app: InstalledAppInfo, clearReport: Bool = true) {
        guard !uninstallerState.isExecutingUninstall else { return }
        if uninstallerState.isLoadingApps {
            pendingAppPath = app.bundlePath
            return
        }
        uninstallPlanTask?.cancel()
        if clearReport && uninstallerState.selectedAppPath != app.bundlePath {
            uninstallerState.lastReport = nil
        }
        uninstallerState.selectedAppPath = app.bundlePath
        uninstallerState.currentPlan = nil
        uninstallerState.isLoadingPlan = true
        let apps = uninstallerState.apps
        let cachedStartups = startupItems
        uninstallPlanTask = Task.detached(priority: .userInitiated) { [weak self, uninstallerService] in
            let startups = cachedStartups.isEmpty ? StartupManager().scanStartupItems() : cachedStartups
            guard !Task.isCancelled else { return }
            let plan = uninstallerService.buildUninstallPlan(
                for: app, installedApps: apps,
                processes: ProcessCollector().collectProcesses(includeInspectorDetails: false),
                startupItems: startups
            )
            guard !Task.isCancelled else { return }
            await self?.publishUninstallPlan(plan, startups: startups)
        }
    }

    private func publishUninstallPlan(_ result: AppUninstallPlan, startups: [StartupItem]) {
        guard !Task.isCancelled, uninstallerState.selectedAppPath == result.app.bundlePath else { return }
        var plan = result
        if let app = uninstallerState.apps.first(where: { $0.bundlePath == plan.app.bundlePath }) {
            plan.updateAppSize(from: app)
        }
        uninstallerState.currentPlan = plan
        uninstallerState.isLoadingPlan = false
        if startupItems.isEmpty && !startups.isEmpty { startupItems = startups }
    }

    func toggleUninstallRemnantSelection(path: String) {
        guard var plan = uninstallerState.currentPlan else { return }
        guard let idx = plan.remnants.firstIndex(where: { $0.path == path }) else { return }
        plan.remnants[idx].isSelected.toggle()
        uninstallerState.currentPlan = plan
    }

    func setAllUninstallRemnantsSelected(_ selected: Bool) {
        guard var plan = uninstallerState.currentPlan else { return }
        for idx in plan.remnants.indices {
            if selected && plan.remnants[idx].needsReview {
                continue
            }
            plan.remnants[idx].isSelected = selected
        }
        uninstallerState.currentPlan = plan
    }

    func executeUninstallCurrentPlan(
        quitRunningProcesses: Bool = true,
        orderedVisiblePaths: [String]? = nil
    ) {
        guard let plan = uninstallerState.currentPlan, plan.app.canUninstall, plan.app.hasMeasuredSize,
              plan.app.bundlePath == uninstallerState.selectedAppPath, !uninstallerState.isLoadingApps else { return }
        guard !uninstallerState.isExecutingUninstall else { return }

        let selectedItems = plan.remnants.filter(\.isSelected)
        guard !selectedItems.isEmpty else { return }

        uninstallerState.isExecutingUninstall = true
        uninstallerState.lastReport = nil

        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)
        storageScanQueue.async { [weak self] in
            guard let self else { return }
            func stop(_ zh: String, _ en: String) {
                Task { @MainActor in
                    let reason = L10n.t(zh, en)
                    self.uninstallerState.isExecutingUninstall = false
                    self.uninstallerState.lastReport = UninstallExecutionReport(
                        removedCount: 0,
                        freedBytes: 0,
                        lockedPaths: [],
                        failedItems: [(plan.app.bundlePath, reason)],
                        appName: plan.app.name
                    )
                    self.showToast(L10n.t("卸载已停止，请刷新后重试", "Uninstall stopped. Refresh and retry.") + " · " + reason)
                }
            }
            guard let current = self.uninstallerService.inspectAppBundle(at: plan.app.bundlePath),
                  current.canUninstall, current.bundleIdentifier == plan.app.bundleIdentifier,
                  current.lastModifiedDate == plan.app.lastModifiedDate else {
                return stop("应用已变更", "Application changed")
            }
            func running() -> [ProcessCollector.ProcessIdentity]? {
                let processes = ProcessCollector().collectProcesses(includeInspectorDetails: false)
                guard !processes.isEmpty else { return nil }
                return AppUninstallerService.runningProcesses(for: plan.app, in: processes)
            }
            guard let live = running(), AppUninstallerService.canQuit(live, confirmed: plan.runningProcesses),
                  live.isEmpty || quitRunningProcesses else { return stop("关联进程已变更", "Running processes changed") }
            for process in live {
                guard ProcessCollector.isProcessAlive(pid: process.pid, expectedStartTimeKey: process.startTimeKey) else { continue }
                if let app = NSRunningApplication(processIdentifier: process.pid) {
                    guard ProcessCollector.isProcessAlive(pid: process.pid, expectedStartTimeKey: process.startTimeKey),
                          app.terminate() else { return stop("应用拒绝退出", "Quit request refused") }
                } else if Darwin.kill(process.pid, SIGTERM) != 0 && errno != ESRCH {
                    let reason = String(cString: strerror(errno))
                    return stop(reason, reason)
                }
            }
            if !live.isEmpty {
                let deadline = Date().addingTimeInterval(1.2)
                while !ProcessCollector.liveSurvivors(from: live).isEmpty {
                    guard Date() < deadline else { return stop("应用仍在运行", "Application still running") }
                    Thread.sleep(forTimeInterval: 0.08)
                }
            }
            var stoppedStartupPaths = Set<String>()
            let selectedPathSet = Set(selectedItems.map(\.path))
            for item in plan.relatedStartupItems where item.scope == .userAgent && item.isEnabled {
                let normPlist = StorageActionService.normalizedPath(item.plistPath)
                if selectedPathSet.contains(normPlist) {
                    let result = self.startupManager.setUserAgentEnabled(item: item, enabled: false)
                    guard case .stopped = result else { return stop("无法停用 \(item.label)", "Could not stop \(item.label)") }
                    stoppedStartupPaths.insert(normPlist)
                }
            }
            guard running()?.isEmpty == true else { return stop("无法确认应用已退出", "Could not confirm application exit") }

            // 3. 统一经 StorageActionService 安全移至废纸篓
            var outcomes: [String: StorageActionOutcome] = [:]
            for item in selectedItems {
                outcomes[item.path] = StorageActionService.moveToTrash(path: item.path, volumeMountPaths: mountPaths)
            }

            Task { @MainActor in
                self.uninstallerState.isExecutingUninstall = false

                let applied = AppUninstallerService.applyUninstallOutcomes(
                    plan: plan,
                    in: self.uninstallerState.apps,
                    outcomes: outcomes,
                    stoppedStartupPaths: stoppedStartupPaths,
                    orderedVisiblePaths: orderedVisiblePaths
                )
                let report = applied.report
                self.uninstallerState.lastReport = report

                if report.failedItems.isEmpty {
                    if applied.appBundleRemoved {
                        self.showToast(L10n.t(
                            "已将「\(plan.app.name)」移至废纸篓（共 \(report.removedCount) 项，释放 \(ByteFormat.storageDecimal(report.freedBytes))）",
                            "Moved \"\(plan.app.name)\" (\(report.removedCount) items, \(ByteFormat.storageDecimal(report.freedBytes))) to Trash"
                        ))
                    } else {
                        self.showToast(L10n.t(
                            "已将「\(plan.app.name)」的 \(report.removedCount) 项关联文件移至废纸篓（释放 \(ByteFormat.storageDecimal(report.freedBytes))）",
                            "Moved \(report.removedCount) associated item(s) of \"\(plan.app.name)\" to Trash (\(ByteFormat.storageDecimal(report.freedBytes)))"
                        ))
                    }
                } else {
                    self.showToast(L10n.t(
                        "已移除 \(report.removedCount) 项，另有 \(report.failedItems.count) 项未能移至废纸篓",
                        "Removed \(report.removedCount) items; \(report.failedItems.count) could not be moved to Trash"
                    ))
                }

                if applied.appBundleRemoved {
                    self.uninstallerState.apps = applied.updatedApps
                    if let nextPath = applied.nextSelectedAppPath,
                       let nextApp = applied.updatedApps.first(where: { $0.bundlePath == nextPath }) {
                        self.selectAppForUninstall(nextApp, clearReport: report.failedItems.isEmpty)
                    } else {
                        self.uninstallPlanTask?.cancel()
                        self.uninstallerState.selectedAppPath = nil
                        self.uninstallerState.currentPlan = nil
                        self.uninstallerState.isLoadingPlan = false
                    }
                } else {
                    self.uninstallerState.currentPlan = applied.updatedPlan
                }

                if report.removedCount > 0 {
                    self.invalidateStaleCleanupSnapshot()
                    self.refreshStorageVolumes()
                }
                if report.removedCount > 0 || !stoppedStartupPaths.isEmpty {
                    self.refreshStartupItems()
                }
            }
        }
    }

    func scanOrphanAppRemnants() {
        guard !uninstallerState.isScanningOrphans else { return }
        uninstallerState.isScanningOrphans = true
        uninstallerState.lastOrphanReport = nil
        SystemPermissionCenter.shared.refresh(.fullDiskAccess)
        let knownApps = uninstallerState.apps
        let currentProcs = processes
        let cachedStartups = startupItems

        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let apps = knownApps.isEmpty ? self.uninstallerService.discoverInstalledApps() : knownApps
            let startups = cachedStartups.isEmpty ? self.startupManager.scanStartupItems() : cachedStartups
            let orphans = self.uninstallerService.scanOrphanRemnants(
                installedApps: apps,
                processes: currentProcs,
                startupItems: startups
            )
            Task { @MainActor in
                if self.uninstallerState.apps.isEmpty && !self.uninstallerState.isLoadingApps {
                    self.publishInstalledApps(apps)
                }
                if self.startupItems.isEmpty && !startups.isEmpty {
                    self.startupItems = startups
                }
                self.uninstallerState.orphanGroups = orphans
                self.uninstallerState.isScanningOrphans = false
                self.showToast(L10n.t(
                    "孤儿残留扫描完成：发现 \(orphans.count) 组疑似已卸载应用数据",
                    "Orphan scan complete: found \(orphans.count) leftover app groups"
                ))
            }
        }
    }

    func trashOrphanGroup(_ group: OrphanRemnantGroup) {
        guard !uninstallerState.trashingOrphanGroupIDs.contains(group.id) else { return }
        uninstallerState.trashingOrphanGroupIDs.insert(group.id)
        if uninstallerState.lastOrphanReport?.groupID == group.id {
            uninstallerState.lastOrphanReport = nil
        }

        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)
        let targetItems = group.items

        Task { [weak self] in
            var outcomes: [String: StorageActionOutcome] = [:]
            for item in targetItems {
                outcomes[item.path] = await StorageActionService.moveToTrashResilient(
                    path: item.path,
                    volumeMountPaths: mountPaths
                )
            }

            guard let self else { return }
            self.uninstallerState.trashingOrphanGroupIDs.remove(group.id)

            let (updatedGroups, report) = AppUninstallerService.applyOrphanTrashOutcomes(
                groupID: group.id,
                in: self.uninstallerState.orphanGroups,
                outcomes: outcomes
            )
            self.uninstallerState.orphanGroups = updatedGroups

            guard let report else { return }
            if report.failedItems.isEmpty {
                if self.uninstallerState.lastOrphanReport?.groupID == group.id {
                    self.uninstallerState.lastOrphanReport = nil
                }
                self.showToast(L10n.t(
                    "已清理「\(report.groupDisplayName)」残留（\(report.removedCount) 项 · \(ByteFormat.storageDecimal(report.freedBytes))）",
                    "Cleaned \"\(report.groupDisplayName)\" leftovers (\(report.removedCount) items · \(ByteFormat.storageDecimal(report.freedBytes)))"
                ))
            } else {
                if report.hasPermissionFailure {
                    SystemPermissionCenter.shared.refresh(.fullDiskAccess)
                }
                self.uninstallerState.lastOrphanReport = report
                let hasFDA = SystemPermissionCenter.shared.fullDiskAccessStatus == .granted
                if report.hasContainerPermissionFailure && !hasFDA {
                    self.showToast(L10n.t(
                        "「\(report.groupDisplayName)」沙盒容器受系统保护，请授予「完全磁盘访问权限」或前往访达移除",
                        "\"\(report.groupDisplayName)\" container is protected: grant Full Disk Access or remove in Finder"
                    ))
                } else if !report.lockedPaths.isEmpty {
                    self.showToast(L10n.t(
                        "「\(report.groupDisplayName)」有 \(report.lockedPaths.count) 项正被进程占用，无法移至废纸篓",
                        "\"\(report.groupDisplayName)\" has \(report.lockedPaths.count) item(s) in use"
                    ))
                } else if report.removedCount > 0 {
                    self.showToast(L10n.t(
                        "已移除 \(report.removedCount) 项，另有 \(report.failedItems.count) 项未能移至废纸篓",
                        "Removed \(report.removedCount) items; \(report.failedItems.count) could not be moved to Trash"
                    ))
                } else {
                    let detail = report.failedItems.first?.localizedDetail ?? ""
                    self.showToast(L10n.t(
                        "未能移至废纸篓（\(report.groupDisplayName)）\(detail.isEmpty ? "" : "：\(detail)")",
                        "Could not move \"\(report.groupDisplayName)\" to Trash\(detail.isEmpty ? "" : ": \(detail)")"
                    ))
                }
            }

            if report.removedCount > 0 {
                self.invalidateStaleCleanupSnapshot()
                self.refreshStorageVolumes()
            }
        }
    }

    // MARK: - Storage Analysis & Volume Actions

    func refreshStorageVolumes() {
        SystemPermissionCenter.shared.refresh(.fullDiskAccess)
        workerQueue.async(qos: .userInitiated) { [weak self] in
            guard let self else { return }
            let volumes = self.metricsSampling.netDiskCollector.refreshVolumesNow(forceImportant: true)
            Task { @MainActor [weak self] in
                self?.applyVolumeSnapshot(volumes)
            }
        }
    }

    /// 统一将最新卷容量同步到 `storageState.volumes` 与 `disk` 主指标并广播视图更新，
    /// 避免删除文件 / 清空废纸篓后浮窗与顶部百分比卡片仍停留在旧值。
    func applyVolumeSnapshot(_ volumes: [DiskVolumeInfo]) {
        storageState.volumes = volumes
        guard !volumes.isEmpty else { return }
        if isMainWindowVisible || isPopoverVisible {
            objectWillChange.send()
        }
        disk.volumes = volumes
        if let root = volumes.first(where: \.isRootVolume) ?? volumes.first {
            disk.volumeName = root.name
            disk.fileSystemType = root.fileSystemType
            disk.totalSpaceBytes = root.totalBytes
            disk.availableSpaceBytes = root.availableBytes
            disk.purgeableSpaceBytes = root.purgeableBytes
            disk.usedSpaceBytes = root.usedBytes
        }
    }

    /// 悬浮面板磁盘卡片一键清空废纸篓入口：轻量枚举并弹出二次确认，确认后直接按条目身份执行永久删除并局部刷新废纸篓状态
    func promptAndEmptyTrashFromPopover() {
        guard !storageState.isEmptyingTrashQuick, !storageState.isExecutingCleanup else { return }
        storageState.isEmptyingTrashQuick = true

        let initialMountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)
        trashActionQueue.async { [weak self] in
            guard let self else { return }
            let inspection = self.storageCleanupService.inspectTrashQuick(volumeMountPaths: initialMountPaths)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch inspection {
                case .empty:
                    self.storageState.isEmptyingTrashQuick = false
                    self.showToast(L10n.t("废纸篓已空", "Trash is already empty"))

                case .permissionDenied:
                    self.storageState.isEmptyingTrashQuick = false
                    self.trashDialogController.show(TarsierDialogSpec(
                        icon: "lock.shield.fill",
                        iconTone: .accent,
                        title: L10n.t("需要完全磁盘访问权限", "Full Disk Access Required"),
                        message: L10n.t(
                            "macOS 会保护废纸篓目录（~/.Trash）。授予 Tarsier「完全磁盘访问权限」后即可在此直接清空废纸篓。",
                            "macOS protects the Trash folder (~/.Trash). Grant Tarsier Full Disk Access to empty Trash directly from here."
                        ),
                        footerNote: TarsierDialogFooterNote(
                            icon: "lock.shield.fill",
                            text: L10n.t("仅用于读取与清空废纸篓", "Used only to inspect & empty Trash"),
                            tone: .accent
                        ),
                        actions: [
                            TarsierDialogAction(
                                title: L10n.t("取消", "Cancel"),
                                variant: .secondary,
                                isCancel: true
                            ) {},
                            TarsierDialogAction(
                                title: L10n.t("前往授权", "Grant Access"),
                                variant: .primary(),
                                isDefault: true
                            ) {
                                SystemPermissionCenter.shared.openSystemSettings(for: .fullDiskAccess, showDragGuide: true)
                            }
                        ]
                    ))

                case .unavailable(let reasonZh, let reasonEn):
                    self.storageState.isEmptyingTrashQuick = false
                    self.showToast(L10n.t(reasonZh, reasonEn))

                case .ready(let plan):
                    let count = plan.items.count
                    let sizeText = ByteFormat.storageDecimal(plan.totalBytes)
                    var badges: [TarsierDialogBadge] = [
                        TarsierDialogBadge(text: L10n.t("\(count) 项", "\(count) \(count == 1 ? "item" : "items")"))
                    ]
                    if !plan.isSizeApproximate {
                        badges.append(TarsierDialogBadge(text: L10n.t("约 \(sizeText)", sizeText), tone: .accent))
                    } else if plan.totalBytes > 0 {
                        badges.append(TarsierDialogBadge(text: L10n.t("至少 \(sizeText)", "At least \(sizeText)"), tone: .warning))
                    }
                    let callout: TarsierDialogCallout? = plan.isSizeApproximate
                        ? TarsierDialogCallout(
                            icon: "info.circle.fill",
                            text: L10n.t(
                                "含大量子文件，已跳过完整体积统计以加快响应。",
                                "Contains many nested files; skipped full size calculation for speed."
                            ),
                            tone: .warning
                        )
                        : nil
                    self.trashDialogController.show(TarsierDialogSpec(
                        icon: "trash.fill",
                        iconTone: .danger,
                        title: L10n.t("确认清空废纸篓？", "Empty Trash?"),
                        badges: badges,
                        message: L10n.t(
                            "请确认是否立即永久清空当前废纸篓中的所有项目。",
                            "Confirm permanently emptying all items currently in Trash."
                        ),
                        callout: callout,
                        footerNote: TarsierDialogFooterNote(
                            icon: "exclamationmark.shield.fill",
                            text: L10n.t("永久删除且无法还原", "Permanent & irreversible"),
                            tone: .danger
                        ),
                        actions: [
                            TarsierDialogAction(
                                title: L10n.t("取消", "Cancel"),
                                variant: .secondary,
                                isCancel: true
                            ) { [weak self] in
                                self?.storageState.isEmptyingTrashQuick = false
                            },
                            TarsierDialogAction(
                                title: L10n.t("清空废纸篓", "Empty Trash"),
                                variant: .destructiveProminent,
                                isDefault: true
                            ) { [weak self] in
                                self?.executeConfirmedQuickTrash(plan: plan)
                            }
                        ],
                        onDismissWithoutAction: { [weak self] in
                            self?.storageState.isEmptyingTrashQuick = false
                        }
                    ))
                }
            }
        }
    }

    @MainActor
    private func executeConfirmedQuickTrash(plan: StorageCleanupService.QuickTrashPlan) {
        let count = plan.items.count
        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)
        let shouldRefreshCleanup = storageState.cleanupResult != nil
        trashActionQueue.async { [weak self] in
            guard let self else { return }
            let report = self.storageCleanupService.executeQuickTrashEmpty(
                plan: plan,
                volumeMountPaths: mountPaths
            )
            let failureAnalysis: StorageCleanupService.TrashFailureAnalysis? = report.failedTargets.isEmpty
                ? nil
                : self.storageCleanupService.analyzeTrashRemovalFailures(failedTargets: report.failedTargets)
            let refreshedTrash = shouldRefreshCleanup
                ? self.storageCleanupService.inspectTrash(volumeMountPaths: mountPaths)
                : nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.storageState.isEmptyingTrashQuick = false
                if let refreshedTrash {
                    self.applyRefreshedTrashToCleanupResult(refreshedTrash)
                }
                if let firstLocked = failureAnalysis?.primaryLockedPath ?? report.lockedPaths.first {
                    self.storageState.lastLockedErrorPath = firstLocked
                }
                self.refreshStorageVolumes()

                if let failureAnalysis {
                    self.presentTrashFailureResolutionAlert(
                        analysis: failureAnalysis,
                        mountPaths: mountPaths,
                        shouldRefreshCleanup: shouldRefreshCleanup,
                        presentNonLockFallback: true
                    )
                } else if plan.isSizeApproximate {
                    if report.permanentlyFreedBytes > 0 {
                        self.showToast(L10n.t(
                            "已清空废纸篓（\(count) 项，至少释放 \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))）",
                            "Emptied Trash (\(count) \(count == 1 ? "item" : "items"), freed at least \(ByteFormat.storageDecimal(report.permanentlyFreedBytes)))"
                        ))
                    } else {
                        self.showToast(L10n.t(
                            "已清空废纸篓（\(count) 项）",
                            "Emptied Trash (\(count) \(count == 1 ? "item" : "items"))"
                        ))
                    }
                } else if report.permanentlyFreedBytes > 0 {
                    self.showToast(L10n.t(
                        "已清空废纸篓，释放 \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))",
                        "Emptied Trash and freed \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))"
                    ))
                } else {
                    self.showToast(L10n.t("已清空废纸篓", "Trash emptied"))
                }
            }
        }
    }

    @MainActor
    private func presentTrashFailureResolutionAlert(
        analysis: StorageCleanupService.TrashFailureAnalysis,
        mountPaths: [String],
        shouldRefreshCleanup: Bool,
        presentNonLockFallback: Bool
    ) {
        guard let first = analysis.failedItems.first else { return }

        if !analysis.lockingProcesses.isEmpty {
            let title = analysis.failedItems.count == 1
                ? L10n.t("「\(first.name)」正被进程占用，无法清空", "\"\(first.name)\" Is in Use")
                : L10n.t("有 \(analysis.failedItems.count) 项废纸篓项目正被进程占用", "\(analysis.failedItems.count) Trash Items Are in Use")
            let rows = analysis.lockingProcesses.map { proc in
                TarsierDialogListRow(
                    id: "\(proc.pid)-\(proc.startTimeKey)",
                    title: proc.name,
                    badge: "PID \(proc.pid)",
                    tooltip: proc.executablePath.isEmpty ? nil : proc.executablePath
                )
            }
            let targetPath = analysis.primaryLockedPath ?? first.path
            trashDialogController.show(TarsierDialogSpec(
                icon: "exclamationmark.triangle.fill",
                iconTone: .warning,
                title: title,
                badges: [
                    TarsierDialogBadge(
                        text: L10n.t("\(analysis.lockingProcesses.count) 个占用进程", "\(analysis.lockingProcesses.count) locking"),
                        tone: .warning
                    )
                ],
                message: L10n.t(
                    "结束这些进程后可立即重试清空废纸篓。",
                    "Quit these processes to retry emptying Trash."
                ),
                listSection: TarsierDialogListSection(
                    icon: "cpu",
                    title: L10n.t("占用进程", "Locking Processes"),
                    countText: L10n.t("共 \(analysis.lockingProcesses.count) 个", "\(analysis.lockingProcesses.count) total"),
                    rows: rows
                ),
                footerNote: TarsierDialogFooterNote(
                    icon: "shield.lefthalf.filled",
                    text: L10n.t("先发 SIGTERM 优雅退出", "Graceful SIGTERM first"),
                    tone: .accent
                ),
                actions: [
                    TarsierDialogAction(
                        title: L10n.t("取消", "Cancel"),
                        variant: .secondary,
                        isCancel: true
                    ) {},
                    TarsierDialogAction(
                        title: L10n.t("查看文件占用", "Inspect File Locks"),
                        variant: .secondary
                    ) { [weak self] in
                        self?.openFileLocksForPath(targetPath)
                    },
                    TarsierDialogAction(
                        title: L10n.t("结束进程并重试清空", "Quit Processes & Retry"),
                        variant: .destructiveProminent,
                        isDefault: true
                    ) { [weak self] in
                        self?.retryEmptyFailedTrashItems(
                            analysis: analysis,
                            mountPaths: mountPaths,
                            shouldRefreshCleanup: shouldRefreshCleanup
                        )
                    }
                ]
            ))
            return
        }

        guard presentNonLockFallback else { return }

        let callout: TarsierDialogCallout? = analysis.hasPermissionOrRootOwnedFailure
            ? TarsierDialogCallout(
                icon: "lock.fill",
                text: L10n.t(
                    "「\(first.name)」包含管理员（root）属主或受系统保护的文件，普通权限无法直接永久删除。你可以在访达中查看或直接通过访达清倒废纸篓。",
                    "\"\(first.name)\" contains root-owned or system-protected files that cannot be deleted without elevated privileges. Reveal it in Finder or empty Trash from Finder."
                ),
                tone: .warning
            )
            : nil
        let message = analysis.hasPermissionOrRootOwnedFailure
            ? L10n.t("未检测到占用进程，但文件系统拒绝删除该项目。", "No locking process was found, but the filesystem refused removal.")
            : L10n.t("「\(first.name)」未能删除：\(first.reason)", "\"\(first.name)\" could not be removed: \(first.reason)")

        trashDialogController.show(TarsierDialogSpec(
            icon: "exclamationmark.triangle.fill",
            iconTone: .warning,
            title: L10n.t(
                "部分废纸篓项目未能清空（\(analysis.failedItems.count) 项）",
                "Could Not Empty \(analysis.failedItems.count) Trash \(analysis.failedItems.count == 1 ? "Item" : "Items")"
            ),
            message: message,
            callout: callout,
            footerNote: TarsierDialogFooterNote(
                icon: "folder.badge.questionmark",
                text: L10n.t("可在访达中核查", "Inspect in Finder")
            ),
            actions: [
                TarsierDialogAction(
                    title: L10n.t("查看文件占用", "Inspect File Locks"),
                    variant: .secondary
                ) { [weak self] in
                    self?.openFileLocksForPath(first.path)
                },
                TarsierDialogAction(
                    title: L10n.t("在访达中显示", "Reveal in Finder"),
                    variant: .primary(),
                    isDefault: true
                ) {
                    StorageActionService.revealInFinder(path: first.path)
                }
            ]
        ))
    }

    @MainActor
    private func retryEmptyFailedTrashItems(
        analysis: StorageCleanupService.TrashFailureAnalysis,
        mountPaths: [String],
        shouldRefreshCleanup: Bool
    ) {
        guard !storageState.isEmptyingTrashQuick, !storageState.isExecutingCleanup else { return }
        storageState.isEmptyingTrashQuick = true

        let failedPathSet = Set(analysis.failedItems.map { StorageActionService.normalizedPath($0.path) })
        let fallbackPath = analysis.primaryLockedPath ?? analysis.failedItems.first?.path ?? ""

        trashActionQueue.async { [weak self] in
            guard let self else { return }
            let release = StorageCleanupService.releaseLockingProcesses(
                analysis.lockingProcesses,
                timeoutSeconds: 2.0
            )
            let inspection = self.storageCleanupService.inspectTrashQuick(
                volumeMountPaths: mountPaths,
                sizeTimeBudget: 0
            )
            let retryReport: StorageCleanupExecutionReport
            switch inspection {
            case .ready(let plan):
                let filteredItems = plan.items.filter {
                    failedPathSet.contains(StorageActionService.normalizedPath($0.path))
                }
                if filteredItems.isEmpty {
                    retryReport = StorageCleanupExecutionReport(
                        cleanedTargetCount: 1,
                        movedToTrashBytes: 0,
                        permanentlyFreedBytes: 0,
                        lockedPaths: [],
                        failedTargets: []
                    )
                } else {
                    let filteredPlan = StorageCleanupService.QuickTrashPlan(
                        directories: plan.directories,
                        items: filteredItems,
                        totalBytes: filteredItems.reduce(0) { $0 &+ $1.allocatedBytes },
                        isSizeApproximate: true
                    )
                    retryReport = self.storageCleanupService.executeQuickTrashEmpty(
                        plan: filteredPlan,
                        volumeMountPaths: mountPaths
                    )
                }
            case .empty:
                retryReport = StorageCleanupExecutionReport(
                    cleanedTargetCount: 1,
                    movedToTrashBytes: 0,
                    permanentlyFreedBytes: 0,
                    lockedPaths: [],
                    failedTargets: []
                )
            case .permissionDenied:
                retryReport = StorageCleanupExecutionReport(
                    cleanedTargetCount: 0,
                    movedToTrashBytes: 0,
                    permanentlyFreedBytes: 0,
                    lockedPaths: [],
                    failedTargets: [(analysis.failedItems.first?.name ?? "Trash", fallbackPath, "Permission denied")]
                )
            case .unavailable(_, let reasonEn):
                retryReport = StorageCleanupExecutionReport(
                    cleanedTargetCount: 0,
                    movedToTrashBytes: 0,
                    permanentlyFreedBytes: 0,
                    lockedPaths: [],
                    failedTargets: [(analysis.failedItems.first?.name ?? "Trash", fallbackPath, reasonEn)]
                )
            }

            let refreshedTrash = shouldRefreshCleanup
                ? self.storageCleanupService.inspectTrash(volumeMountPaths: mountPaths)
                : nil

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.storageState.isEmptyingTrashQuick = false
                if let refreshedTrash {
                    self.applyRefreshedTrashToCleanupResult(refreshedTrash)
                }
                self.refreshStorageVolumes()

                if retryReport.failedTargets.isEmpty {
                    self.storageState.lastLockedErrorPath = nil
                    self.showToast(L10n.t(
                        "已结束占用进程并清空废纸篓",
                        "Quit locking processes and emptied Trash"
                    ))
                } else if !release.remainingProcesses.isEmpty {
                    self.storageState.lastLockedErrorPath = fallbackPath.isEmpty ? nil : fallbackPath
                    let rows = release.remainingProcesses.map { proc in
                        TarsierDialogListRow(
                            id: "\(proc.pid)-\(proc.startTimeKey)",
                            title: proc.name,
                            badge: "PID \(proc.pid)",
                            tooltip: proc.executablePath.isEmpty ? nil : proc.executablePath
                        )
                    }
                    self.trashDialogController.show(TarsierDialogSpec(
                        icon: "exclamationmark.octagon.fill",
                        iconTone: .danger,
                        title: L10n.t("部分占用进程未响应优雅退出", "Some Locking Processes Did Not Quit"),
                        badges: [
                            TarsierDialogBadge(
                                text: L10n.t("\(release.remainingProcesses.count) 个未退出", "\(release.remainingProcesses.count) still running"),
                                tone: .danger
                            )
                        ],
                        message: L10n.t(
                            "请前往「文件占用」页面查看并手动强制结束这些进程。",
                            "Open File Locks to inspect and force quit these processes."
                        ),
                        listSection: TarsierDialogListSection(
                            icon: "cpu",
                            title: L10n.t("未退出的进程", "Remaining Processes"),
                            countText: L10n.t("共 \(release.remainingProcesses.count) 个", "\(release.remainingProcesses.count) total"),
                            rows: rows
                        ),
                        actions: [
                            TarsierDialogAction(
                                title: L10n.t("前往文件占用处理", "Open File Locks"),
                                variant: .primary(accent: TarsierPalette.disk),
                                isDefault: true
                            ) { [weak self] in
                                guard !fallbackPath.isEmpty else { return }
                                self?.openFileLocksForPath(fallbackPath)
                            }
                        ]
                    ))
                } else {
                    let firstFailed = retryReport.failedTargets.first
                    self.storageState.lastLockedErrorPath = firstFailed?.path ?? (fallbackPath.isEmpty ? nil : fallbackPath)
                    let detail = firstFailed.map { "\($0.name)：\($0.reason)" } ?? ""
                    self.showToast(L10n.t(
                        "重试清空失败\(detail.isEmpty ? "" : " · \(detail)")",
                        "Retry failed\(detail.isEmpty ? "" : " · \(detail)")"
                    ))
                }
            }
        }
    }

    private func applyRefreshedTrashToCleanupResult(_ inspection: StorageCleanupService.TrashInspectionResult) {
        guard var current = storageState.cleanupResult else { return }
        current.targets.removeAll(where: \.isPermanentTrashEmpty)
        if case .ready(var freshTrash) = inspection {
            freshTrash.isSelected = false
            current.targets.append(freshTrash)
        }
        current.targets.sort { a, b in
            if a.sizeBytes != b.sizeBytes { return a.sizeBytes > b.sizeBytes }
            return a.nameEn.localizedCaseInsensitiveCompare(b.nameEn) == .orderedAscending
        }
        storageState.cleanupResult = current
    }

    /// 返回默认的磁盘扫描目标（优先系统根卷，其次首个挂载卷，兜底 `/`）
    func defaultStorageScanTarget() -> (path: String, displayName: String) {
        let volumes = storageState.volumes.isEmpty ? disk.volumes : storageState.volumes
        if let root = volumes.first(where: \.isRootVolume) ?? volumes.first {
            return (root.mountPath, root.name)
        }
        let fallbackName = disk.volumeName.isEmpty ? "Macintosh HD" : disk.volumeName
        return ("/", fallbackName)
    }

    /// 进入存储空间时预选默认系统盘，但不自动发起磁盘扫描（等用户点击「开始扫描」再执行）
    func ensureDefaultStorageTargetSelected() {
        if storageState.scanTargetPath.isEmpty {
            storageState.scanTargetPath = defaultStorageScanTarget().path
        }
    }

    /// 切换待扫描目标路径（仅更新选中态，等待用户点击扫描）
    func selectStorageScanTarget(path rawPath: String) {
        let normPath = StorageActionService.normalizedPath(rawPath)
        guard !normPath.isEmpty else { return }
        storageState.scanTargetPath = normPath
    }

    func openStorageAnalysis(for path: String, displayName: String? = nil, autoStartScan: Bool = true) {
        selectNav(.storage)
        let norm = StorageActionService.normalizedPath(path)
        if autoStartScan {
            startStorageScan(path: norm, displayName: displayName)
        } else {
            storageState.scanTargetPath = norm
            refreshStorageVolumes()
        }
    }

    func startStorageScan(path rawPath: String, displayName: String? = nil) {
        guard !storageState.isScanningAsAdmin else { return }
        let normPath = StorageActionService.normalizedPath(rawPath)
        guard !normPath.isEmpty else { return }

        // 取消前一次尚未结束的扫描
        activeStorageScanToken?.cancel()
        let token = DiskScanEngine.CancellationToken()
        let scanID = UUID()
        activeStorageScanToken = token
        activeStorageScanID = scanID

        storageState.scanTargetPath = normPath
        storageState.isScanning = true
        storageState.isRescanningSubtree = false
        storageState.lastLockedErrorPath = nil
        storageState.lastActionError = nil
        SystemPermissionCenter.shared.refresh(.fullDiskAccess)
        storageState.progress = DiskScanProgress(
            rootPath: normPath,
            scannedBytes: 0,
            scannedFiles: 0,
            scannedDirectories: 0,
            skippedProtectedDirs: 0,
            currentPath: normPath,
            elapsedSeconds: 0
        )

        let resolvedName: String? = displayName
            ?? storageState.volumes.first(where: { $0.mountPath == normPath })?.name

        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let result = self.diskScanEngine.scan(
                rootPath: normPath,
                displayName: resolvedName,
                token: token
            ) { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.activeStorageScanID == scanID else { return }
                    self.storageState.progress = progress
                }
            }

            Task { @MainActor in
                guard self.activeStorageScanID == scanID else { return }
                self.activeStorageScanToken = nil
                self.activeStorageScanID = nil
                defer { self.releaseHiddenStorageIfExpired() }
                self.storageState.isScanning = false
                self.storageState.progress = nil

                if result.wasCancelled {
                    self.showToast(L10n.t("已取消空间扫描", "Storage scan cancelled"))
                } else {
                    self.storageState.result = result
                    self.storageState.currentPath = result.rootPath
                    self.storageState.treeRevision &+= 1
                    self.refreshStorageVolumes()
                }
            }
        }
    }

    /// 局部刷新当前浏览目录：若已在某子目录内，只重扫该子目录并增量更新内存树
    func rescanCurrentStorageDirectory() {
        guard !storageState.isScanning, !storageState.isRescanningSubtree, !storageState.isScanningAsAdmin else { return }
        guard let existingResult = storageState.result else {
            if !storageState.scanTargetPath.isEmpty {
                startStorageScan(path: storageState.scanTargetPath)
            }
            return
        }

        let targetPath = storageState.currentPath.isEmpty ? existingResult.rootPath : storageState.currentPath
        if targetPath == existingResult.rootPath {
            startStorageScan(path: targetPath)
            return
        }

        let token = DiskScanEngine.CancellationToken()
        let scanID = UUID()
        activeStorageScanToken = token
        activeStorageScanID = scanID
        storageState.isRescanningSubtree = true
        storageState.lastLockedErrorPath = nil
        storageState.lastActionError = nil

        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let subResult = self.diskScanEngine.scan(rootPath: targetPath, token: token)
            Task { @MainActor in
                guard self.activeStorageScanID == scanID else { return }
                self.activeStorageScanToken = nil
                self.activeStorageScanID = nil
                defer { self.releaseHiddenStorageIfExpired() }
                self.storageState.isRescanningSubtree = false
                guard !subResult.wasCancelled, let currentResult = self.storageState.result else { return }

                currentResult.index.replaceSubtree(atPath: targetPath, with: subResult.index)
                if let rootSummary = currentResult.index.summary(atPath: currentResult.rootPath) {
                    var updated = currentResult
                    updated.totalAllocatedBytes = rootSummary.allocatedBytes
                    updated.totalFiles = rootSummary.fileCount
                    updated.totalDirectories = rootSummary.directoryCount
                    updated.completedAt = Date()
                    self.storageState.result = updated
                }
                self.storageState.treeRevision &+= 1
                self.refreshStorageVolumes()
                self.showToast(L10n.t("已刷新当前目录", "Current directory refreshed"))
            }
        }
    }

    /// 以管理员（root）只读权限补扫当前结果中因权限受限而跳过的目录子树，并增量合并回当前内存树
    func scanRestrictedDirectoriesAsAdmin() {
        guard !storageState.isScanning, !storageState.isRescanningSubtree, !storageState.isScanningAsAdmin else { return }
        guard let existingResult = storageState.result else { return }

        let scanID = UUID()
        activeStorageScanID = scanID
        storageState.isScanningAsAdmin = true
        storageState.lastLockedErrorPath = nil
        storageState.lastActionError = nil

        let rootPath = existingResult.rootPath
        let targetIndex = existingResult.index
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，以只读方式补扫受 POSIX / root 权限限制的系统目录并汇总空间占用。",
            "Tarsier needs administrator privileges to perform a read-only scan of root-restricted directories and merge their disk usage."
        )

        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let deniedPaths = targetIndex.accessDeniedDirectoryPaths()
            guard !deniedPaths.isEmpty else {
                Task { @MainActor in
                    guard self.activeStorageScanID == scanID else { return }
                    self.activeStorageScanID = nil
                    self.storageState.isScanningAsAdmin = false
                    defer { self.releaseHiddenStorageIfExpired() }
                    self.showToast(L10n.t("当前扫描结果中没有可补扫的受限目录", "No restricted directories to scan"))
                }
                return
            }

            let outcome = DiskPrivilegedScanService.scanRestrictedDirectories(
                scanRootPath: rootPath,
                targetPaths: deniedPaths,
                prompt: prompt
            )

            Task { @MainActor in
                guard self.activeStorageScanID == scanID else { return }
                self.activeStorageScanID = nil
                self.storageState.isScanningAsAdmin = false
                defer { self.releaseHiddenStorageIfExpired() }

                switch outcome {
                case .cancelled:
                    self.showToast(L10n.t("已取消管理员补扫", "Admin scan cancelled"))
                case .failed(let message):
                    self.storageState.lastActionError = message
                    self.showToast(L10n.t("管理员补扫失败：\(message)", "Admin scan failed: \(message)"))
                case .succeeded(let response):
                    guard let currentResult = self.storageState.result, currentResult.index === targetIndex else {
                        return
                    }
                    let merged = DiskPrivilegedScanService.applyPrivilegedResponse(response, to: currentResult)
                    self.storageState.result = merged.updatedResult
                    self.storageState.treeRevision &+= 1
                    self.refreshStorageVolumes()

                    let unlocked = merged.unlockedCount
                    let remaining = merged.updatedResult.skippedProtectedDirs
                    if unlocked > 0 {
                        let addedText = ByteFormat.storageDecimal(merged.addedBytes)
                        if remaining > 0 {
                            self.showToast(L10n.t(
                                "管理员补扫完成：已解锁 \(unlocked) 个目录（新增 \(addedText)），剩余 \(remaining) 个受 SIP 保护",
                                "Admin scan done: unlocked \(unlocked) folders (+\(addedText)), \(remaining) SIP-locked remaining"
                            ))
                        } else {
                            self.showToast(L10n.t(
                                "管理员补扫完成：已解锁全部 \(unlocked) 个受限目录（新增 \(addedText)）",
                                "Admin scan done: unlocked all \(unlocked) folders (+\(addedText))"
                            ))
                        }
                    } else if remaining > 0 {
                        self.showToast(L10n.t(
                            "管理员补扫完成：剩余 \(remaining) 个目录受 macOS SIP / DataVault 保护，无法读取",
                            "Admin scan done: \(remaining) remaining folders are locked by macOS SIP / DataVault"
                        ))
                    } else {
                        self.showToast(L10n.t("管理员补扫完成", "Admin scan completed"))
                    }
                }
            }
        }
    }

    func cancelStorageScan() {
        activeStorageScanToken?.cancel()
        if storageState.isScanning || storageState.isRescanningSubtree {
            storageState.isScanning = false
            storageState.isRescanningSubtree = false
            storageState.progress = nil
        }
    }

    func trashStorageItem(at path: String) {
        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)
        let outcome = StorageActionService.moveToTrash(path: path, volumeMountPaths: mountPaths)
        switch outcome {
        case .succeeded:
            storageState.lastLockedErrorPath = nil
            storageState.lastActionError = nil
            if var currentResult = storageState.result {
                currentResult.index.removeNode(atPath: path)
                if let rootSummary = currentResult.index.summary(atPath: currentResult.rootPath) {
                    currentResult.totalAllocatedBytes = rootSummary.allocatedBytes
                    currentResult.totalFiles = rootSummary.fileCount
                    currentResult.totalDirectories = rootSummary.directoryCount
                }
                storageState.result = currentResult
                // 若被删除的是当前正停留的目录本身，自动回到上级目录
                if StorageActionService.normalizedPath(path) == StorageActionService.normalizedPath(storageState.currentPath) {
                    let parent = (storageState.currentPath as NSString).deletingLastPathComponent
                    storageState.currentPath = parent.isEmpty ? currentResult.rootPath : parent
                }
                storageState.treeRevision &+= 1
            }
            invalidateStaleCleanupSnapshot()
            refreshStorageVolumes()
            showToast(outcome.localizedMessage)
        case .busyOrLocked(let lockedPath, _):
            storageState.lastLockedErrorPath = lockedPath
            storageState.lastActionError = outcome.localizedMessage
            showToast(outcome.localizedMessage)
        case .protectedPath, .permissionDenied, .notFound, .failed:
            storageState.lastLockedErrorPath = nil
            storageState.lastActionError = outcome.localizedMessage
            showToast(outcome.localizedMessage)
        }
    }

    // MARK: - Storage Cleanup Actions (M4)

    /// 当应用卸载/孤儿清理/目录浏览将文件移至废纸篓后，使已缓存的空间清理快照失效，避免切换过去点击「清空废纸篓」命中陈旧快照。
    func invalidateStaleCleanupSnapshot() {
        if storageState.cleanupResult != nil && !storageState.isScanningCleanup && !storageState.isExecutingCleanup {
            storageState.cleanupResult = nil
        }
    }

    func scanStorageCleanup() {
        guard !storageState.isScanningCleanup, !storageState.isExecutingCleanup else { return }
        storageState.isScanningCleanup = true
        storageState.lastCleanupReport = nil
        SystemPermissionCenter.shared.refresh(.fullDiskAccess)
        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)

        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let result = self.storageCleanupService.scan(volumeMountPaths: mountPaths)
            Task { @MainActor in
                self.storageState.cleanupResult = result
                self.storageState.isScanningCleanup = false
                self.showToast(L10n.t(
                    "空间清理扫描完成：发现 \(result.targets.count) 项，可回收 \(ByteFormat.storageDecimal(result.totalReclaimableBytes))",
                    "Cleanup scan complete: \(result.targets.count) items (\(ByteFormat.storageDecimal(result.totalReclaimableBytes)))"
                ))
            }
        }
    }

    func toggleCleanupTargetSelection(path: String) {
        guard var result = storageState.cleanupResult else { return }
        result.toggleSelection(path: path)
        storageState.cleanupResult = result
    }

    func selectSafeCleanupTargetsOnly() {
        guard var result = storageState.cleanupResult else { return }
        for idx in result.targets.indices {
            result.targets[idx].isSelected = (result.targets[idx].riskLevel == .safe)
        }
        storageState.cleanupResult = result
    }

    func clearCleanupTargetSelection() {
        guard var result = storageState.cleanupResult else { return }
        for idx in result.targets.indices {
            result.targets[idx].isSelected = false
        }
        storageState.cleanupResult = result
    }

    func executeStorageCleanup() {
        guard let current = storageState.cleanupResult,
              !storageState.isExecutingCleanup,
              !storageState.isScanningCleanup,
              !storageState.isEmptyingTrashQuick else { return }
        let selected = current.targets.filter(\.isSelected)
        guard !selected.isEmpty else { return }

        storageState.isExecutingCleanup = true
        storageState.lastCleanupReport = nil
        storageState.lastLockedErrorPath = nil
        let mountPaths = (storageState.volumes.isEmpty ? disk.volumes : storageState.volumes).map(\.mountPath)

        let wasTrashSelected = selected.contains(where: \.isPermanentTrashEmpty)
        storageScanQueue.async { [weak self] in
            guard let self else { return }
            let report = self.storageCleanupService.execute(
                selectedTargets: selected,
                volumeMountPaths: mountPaths
            )
            let trashFailureAnalysis: StorageCleanupService.TrashFailureAnalysis? = (wasTrashSelected && !report.failedTargets.isEmpty)
                ? self.storageCleanupService.analyzeTrashRemovalFailures(failedTargets: report.failedTargets)
                : nil
            let refreshedTrash: StorageCleanupService.TrashInspectionResult? = wasTrashSelected
                ? self.storageCleanupService.inspectTrash(volumeMountPaths: mountPaths)
                : nil
            let refreshedFull: StorageCleanupScanResult? = wasTrashSelected
                ? nil
                : self.storageCleanupService.scan(volumeMountPaths: mountPaths)
            Task { @MainActor in
                self.storageState.isExecutingCleanup = false
                self.storageState.lastCleanupReport = report
                if let refreshedTrash {
                    self.applyRefreshedTrashToCleanupResult(refreshedTrash)
                } else if let refreshedFull {
                    self.storageState.cleanupResult = refreshedFull
                }
                if let firstLocked = trashFailureAnalysis?.primaryLockedPath ?? report.lockedPaths.first {
                    self.storageState.lastLockedErrorPath = firstLocked
                }
                self.refreshStorageVolumes()

                if !report.failedTargets.isEmpty {
                    let detail = report.failedTargets.first.map { "\($0.name)：\($0.reason)" } ?? ""
                    self.showToast(L10n.t(
                        "\(report.failedTargets.count) 项未清理\(detail.isEmpty ? "，请检查权限或重新确认扫描结果" : " · \(detail)")",
                        "\(report.failedTargets.count) failed\(detail.isEmpty ? ". Check permissions or review the refreshed scan." : " · \(detail)")"
                    ))
                    if let trashFailureAnalysis, !trashFailureAnalysis.lockingProcesses.isEmpty {
                        self.presentTrashFailureResolutionAlert(
                            analysis: trashFailureAnalysis,
                            mountPaths: mountPaths,
                            shouldRefreshCleanup: true,
                            presentNonLockFallback: false
                        )
                    }
                } else if wasTrashSelected {
                    if report.permanentlyFreedBytes > 0 {
                        self.showToast(L10n.t(
                            "已清空废纸篓，释放 \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))",
                            "Emptied Trash and freed \(ByteFormat.storageDecimal(report.permanentlyFreedBytes))"
                        ))
                    } else {
                        self.showToast(L10n.t("已清空废纸篓", "Trash emptied"))
                    }
                } else if report.movedToTrashBytes > 0 {
                    self.showToast(L10n.t(
                        "已将 \(ByteFormat.storageDecimal(report.movedToTrashBytes)) 清理项移至废纸篓（清空废纸篓可立即释放容量）",
                        "Moved \(ByteFormat.storageDecimal(report.movedToTrashBytes)) to Trash (empty Trash to reclaim space immediately)"
                    ))
                }
            }
        }
    }

    @discardableResult
    func ejectDiskVolume(_ volume: DiskVolumeInfo) -> StorageActionOutcome {
        let outcome = StorageActionService.ejectVolume(at: volume.mountPath)
        switch outcome {
        case .succeeded:
            invalidateStaleCleanupSnapshot()
            refreshStorageVolumes()
            showToast(outcome.localizedMessage)
        case .busyOrLocked:
            showToast(L10n.t(
                "卷「\(volume.name)」正被进程占用，可前往「文件占用」排查",
                "Volume \"\(volume.name)\" is in use — inspect with File Locks"
            ))
        default:
            showToast(outcome.localizedMessage)
        }
        return outcome
    }

    func scanFileLocks(for path: String) {
        fileLockTargetPath = path
        isScanningFileLocks = true
        fileLocksState.scanDiagnostics = nil
        auxiliaryQueue.async { [weak self] in
            guard let self else { return }
            // 使用独立扫描实例，避免文件占用扫描阻塞核心指标或进程实时刷新
            let freshProcs = ProcessCollector().collectProcesses(includeInspectorDetails: false)
            let scanResult = PortAndFileLockScanner().scanFileLocks(targetPath: path, processes: freshProcs)
            Task { @MainActor in
                self.fileLocks = scanResult.locks
                self.fileLocksState.scanDiagnostics = scanResult.diagnostics
                self.isScanningFileLocks = false
                if scanResult.locks.isEmpty && scanResult.diagnostics.hasIncompleteCoverage {
                    self.showToast(L10n.t(
                        "扫描完成：未发现可读取的占用，但有部分进程/句柄读取受限",
                        "Scan complete: no accessible locks found, but some processes/FDs could not be inspected"
                    ))
                } else {
                    self.showToast(L10n.t(
                        "扫描完成：发现 \(scanResult.locks.count) 个进程占用该路径",
                        "Scan complete: \(scanResult.locks.count) \(scanResult.locks.count == 1 ? "process" : "processes") using this path"
                    ))
                }
            }
        }
    }

    func refreshConnectionsNow() {
        sampleConnectionsNow(force: true)
    }

    func refreshStartupItems() {
        let liveSnapshot = processes
        isLoadingStartupItems = true
        auxiliaryQueue.async { [weak self] in
            guard let self else { return }
            let items = self.startupManager.scanStartupItems(liveProcesses: liveSnapshot)
            Task { @MainActor in
                self.startupItems = items
                self.isLoadingStartupItems = false
            }
        }
    }

    func ensureStartupItemsLoaded() {
        guard startupItems.isEmpty, !isLoadingStartupItems else { return }
        refreshStartupItems()
    }

    func openStartupServices(searchQuery: String) {
        startupState.pendingSearchQuery = searchQuery
        selectNav(.startup)
        refreshStartupItems()
    }

    func matchingStartupServices(
        for process: ProcessItem,
        includeSiblingBundleItems: Bool = true
    ) -> [StartupItem] {
        StartupManager.matchingStartupItems(
            for: process,
            in: startupItems,
            includeSiblingBundleItems: includeSiblingBundleItems
        )
    }

    func matchingStartupServices(for processes: [ProcessItem]) -> [StartupItem] {
        StartupManager.matchingStartupItems(
            for: processes,
            in: startupItems,
            includeSiblingBundleItems: true
        )
    }

    func plistPreview(for item: StartupItem) -> String {
        startupManager.readPlistPreview(path: item.plistPath).localizedText
    }

    func toggleStartupItem(_ item: StartupItem) {
        guard !startupState.isPerformingAction else {
            showToast(L10n.t("正在执行服务操作，请稍候", "A service action is already in progress"))
            return
        }
        let targetEnabled = !item.isRunning
        let prompt = targetEnabled
            ? L10n.t(
                "Tarsier 需要管理员权限，以启动系统服务 \(item.label)。",
                "Tarsier needs administrator privileges to start system service \(item.label)."
            )
            : L10n.t(
                "Tarsier 需要管理员权限，以停用系统服务 \(item.label) 并阻止自动重启。",
                "Tarsier needs administrator privileges to stop system service \(item.label) and prevent auto-restart."
            )

        startupState.isPerformingAction = true
        if item.scope == .systemDaemon {
            showToast(L10n.t("正在请求管理员授权…", "Requesting administrator privileges…"))
        }

        let manager = self.startupManager
        let liveSnapshot = self.processes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = manager.setServiceEnabled(item: item, enabled: targetEnabled, prompt: prompt)
            let updated = manager.scanStartupItems(liveProcesses: liveSnapshot)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.startupState.isPerformingAction = false
                self.startupItems = updated
                if res != .cancelled {
                    self.showToast(res.localizedMessage)
                }
                if res.didStopAll {
                    self.terminationState.clearRespawned(executablePaths: [item.program])
                }
                self.schedulePostTerminationRefresh(includeFileLocks: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    self?.refreshStartupItems()
                }
            }
        }
    }

    func stopManagedServices(for process: ProcessItem) {
        stopManagedServices(for: [process], displayName: process.appName.isEmpty ? process.name : process.appName)
    }

    func stopManagedServices(for targetProcesses: [ProcessItem], displayName: String) {
        guard !startupState.isPerformingAction else {
            showToast(L10n.t("正在执行服务操作，请稍候", "A service action is already in progress"))
            return
        }

        startupState.isPerformingAction = true
        let manager = self.startupManager
        let liveSnapshot = self.processes
        let existingItems = self.startupItems
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，以停用 \(displayName) 关联的系统守护服务并阻止自动重启。",
            "Tarsier needs administrator privileges to stop managed services for \(displayName) and prevent auto-restart."
        )

        if existingItems.isEmpty || StartupManager.matchingStartupItems(for: targetProcesses, in: existingItems, includeSiblingBundleItems: true).contains(where: { $0.scope == .systemDaemon }) {
            showToast(L10n.t("正在请求管理员授权以停用守护服务…", "Requesting administrator privileges to stop services…"))
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let items = existingItems.isEmpty ? manager.scanStartupItems(liveProcesses: liveSnapshot) : existingItems
            let matched = StartupManager.matchingStartupItems(
                for: targetProcesses,
                in: items,
                includeSiblingBundleItems: true
            )
            guard !matched.isEmpty else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.startupState.isPerformingAction = false
                    self.startupItems = items
                    self.showToast(L10n.t(
                        "未找到 \(displayName) 对应的 LaunchDaemon/Agent 配置文件",
                        "No LaunchDaemon/Agent plist found for \(displayName)"
                    ))
                }
                return
            }

            let res = manager.stopServices(matched, prompt: prompt)
            let updated = manager.scanStartupItems(liveProcesses: liveSnapshot)
            let clearedPaths = targetProcesses.map(\.executablePath) + matched.map(\.program)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.startupState.isPerformingAction = false
                self.startupItems = updated
                if res.didStopAll {
                    self.terminationState.clearRespawned(executablePaths: clearedPaths)
                }
                if res != .cancelled {
                    self.showToast(res.localizedMessage)
                }
                self.schedulePostTerminationRefresh(includeFileLocks: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.refreshStartupItems()
                }
            }
        }
    }

    private func schedulePostTerminationRefresh(includeFileLocks: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.sampleNow(includeConnections: true)
            if includeFileLocks && !self.fileLockTargetPath.isEmpty {
                self.scanFileLocks(for: self.fileLockTargetPath)
            }
        }
    }

    private enum GracefulQuitScope {
        case single(name: String)
        case batch
        case tree(name: String)
    }

    private func captureProcessIdentities(for pids: [Int32]) -> [ProcessCollector.ProcessIdentity] {
        var knownByPid: [Int32: ProcessItem] = [:]
        knownByPid.reserveCapacity(processes.count)
        for proc in processes {
            knownByPid[proc.pid] = proc
        }
        var seen: Set<Int32> = []
        var result: [ProcessCollector.ProcessIdentity] = []
        result.reserveCapacity(pids.count)
        for pid in pids where pid > 1 && seen.insert(pid).inserted {
            let known = knownByPid[pid]
            let key = known?.startTimeKey ?? ProcessCollector.processStartTimeKey(pid: pid) ?? 0
            result.append(ProcessCollector.ProcessIdentity(
                pid: pid,
                startTimeKey: key,
                name: known?.name ?? "",
                executablePath: known?.executablePath ?? ""
            ))
        }
        return result
    }

    private func schedulePostTerminationVerification(
        targets: [ProcessCollector.ProcessIdentity],
        baselinePids: Set<Int32>,
        force: Bool,
        scope: GracefulQuitScope,
        includeFileLocks: Bool
    ) {
        guard !targets.isEmpty else { return }
        let delay: TimeInterval = force ? 1.25 : 1.5
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.auxiliaryQueue.async { [weak self] in
                guard let self else { return }
                let survivors = ProcessCollector.liveSurvivors(from: targets)
                let survivorPidSet = Set(survivors.map(\.pid))
                let exitedTargets = targets.filter { !survivorPidSet.contains($0.pid) }
                let respawned = ProcessCollector.detectRespawnedProcessesLive(
                    exitedTargets: exitedTargets,
                    baselinePids: baselinePids
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let exitedPids = exitedTargets.map(\.pid)
                    self.terminationState.clear(pids: exitedPids)

                    if !respawned.isEmpty {
                        self.terminationState.markRespawned(respawned)
                        self.ensureStartupItemsLoaded()
                        // 若当前选中的进程刚被守护服务复活，自动跟随到新 PID 方便用户直接停用守护服务
                        if let curSelected = self.selectedPid,
                           let match = respawned.first(where: { $0.previousPid == curSelected }) {
                            self.selectedPid = match.newPid
                        }
                        if respawned.count == 1, let first = respawned.first {
                            let label = first.name.isEmpty ? "PID \(first.newPid)" : first.name
                            self.showToast(L10n.t(
                                "\(label) 已终止，但被系统守护服务自动重启（新 PID \(first.newPid)），可在右侧停用守护服务",
                                "\(label) exited but was auto-restarted by a system daemon (new PID \(first.newPid))"
                            ))
                        } else {
                            self.showToast(L10n.t(
                                "有 \(respawned.count) 个进程终止后被系统守护服务自动重启，请停用对应守护服务",
                                "\(respawned.count) processes were auto-restarted by system daemons — stop their services instead"
                            ))
                        }
                        self.sampleNow(includeConnections: includeFileLocks)
                        return
                    }

                    guard !force, !survivors.isEmpty else { return }
                    self.terminationState.markUnresponsive(survivors)
                    switch scope {
                    case .single(let name):
                        self.showToast(L10n.t(
                            "\(name) 未响应退出，可改用「强制结束」",
                            "\(name) didn't quit — use Force Quit"
                        ))
                    case .tree(let name):
                        self.showToast(L10n.t(
                            "\(name) 进程树仍有 \(survivors.count) 个未退出，可改用「强杀进程树」",
                            "\(survivors.count) in \(name)'s tree still running — use Force Tree"
                        ))
                    case .batch:
                        self.showToast(L10n.t(
                            "仍有 \(survivors.count) 个进程未响应退出，可改用强制结束",
                            "\(survivors.count) still running — use Force Quit"
                        ))
                    }
                    self.sampleNow(includeConnections: includeFileLocks)
                    if includeFileLocks && !self.fileLockTargetPath.isEmpty {
                        self.scanFileLocks(for: self.fileLockTargetPath)
                    }
                }
            }
        }
    }

    func terminateProcess(pid: Int32, name: String, force: Bool) {
        let baselinePids = Set(processes.map(\.pid))
        let identity = captureProcessIdentities(for: [pid])
        if force {
            terminationState.clear(pids: [pid])
        }
        switch ProcessCollector.sendSignal(pid: pid, force: force) {
        case .succeeded:
            showToast(force
                ? L10n.t("已强制结束 \(name)", "Force quit \(name)")
                : L10n.t("已请求退出 \(name)", "Requested quit for \(name)"))
            schedulePostTerminationRefresh(includeFileLocks: true)
            schedulePostTerminationVerification(
                targets: identity,
                baselinePids: baselinePids,
                force: force,
                scope: .single(name: name),
                includeFileLocks: true
            )
        case .notFound:
            terminationState.clear(pids: [pid])
            showToast(L10n.t(
                "\(name) (PID \(pid)) 已退出或不存在",
                "\(name) (PID \(pid)) has already exited"
            ))
            schedulePostTerminationRefresh(includeFileLocks: true)
        case .failed:
            if pid <= 1 {
                showToast(L10n.t(
                    "无法结束受系统保护的关键进程 \(name) (PID \(pid))",
                    "Cannot terminate critical system process \(name) (PID \(pid))"
                ))
            } else {
                showToast(L10n.t(
                    "无法结束 \(name) (PID \(pid))",
                    "Failed to terminate \(name) (PID \(pid))"
                ))
            }
        case .permissionDenied:
            guard !isPrivilegedTerminationInFlight else {
                showToast(L10n.t(
                    "正在等待管理员授权，请先完成当前授权窗口",
                    "Waiting for administrator authorization"
                ))
                return
            }
            let prompt = force
                ? L10n.t(
                    "Tarsier 需要管理员权限，以强制结束进程 \(name) (PID \(pid))。",
                    "Tarsier needs administrator privileges to force quit \(name) (PID \(pid))."
                )
                : L10n.t(
                    "Tarsier 需要管理员权限，以请求退出进程 \(name) (PID \(pid))。",
                    "Tarsier needs administrator privileges to quit \(name) (PID \(pid))."
                )
            isPrivilegedTerminationInFlight = true
            terminationState.isAuthorizingPrivilegedAction = true
            showToast(L10n.t("正在请求管理员授权…", "Requesting administrator privileges…"))
            Task { @MainActor [weak self] in
                defer {
                    self?.isPrivilegedTerminationInFlight = false
                    self?.terminationState.isAuthorizingPrivilegedAction = false
                }
                let result = await ProcessCollector.terminateProcessesPrivileged(
                    pids: [pid],
                    force: force,
                    prompt: prompt
                )
                guard let self else { return }
                switch result {
                case .completed(let stats):
                    if stats.killedCount > 0 {
                        self.showToast(force
                            ? L10n.t("已通过管理员权限强制结束 \(name)", "Force quit \(name) with administrator privileges")
                            : L10n.t("已通过管理员权限请求退出 \(name)", "Requested quit for \(name) with administrator privileges"))
                        self.schedulePostTerminationRefresh(includeFileLocks: true)
                        self.schedulePostTerminationVerification(
                            targets: identity,
                            baselinePids: baselinePids,
                            force: force,
                            scope: .single(name: name),
                            includeFileLocks: true
                        )
                    } else if stats.missingCount > 0 && stats.deniedCount == 0 {
                        self.terminationState.clear(pids: [pid])
                        self.showToast(L10n.t(
                            "\(name) (PID \(pid)) 已退出或不存在",
                            "\(name) (PID \(pid)) has already exited"
                        ))
                        self.schedulePostTerminationRefresh(includeFileLocks: true)
                    } else {
                        self.showToast(L10n.t(
                            "无法结束 \(name) (PID \(pid))，进程可能受 macOS 系统保护",
                            "Failed to terminate \(name) (PID \(pid)); process may be protected by macOS"
                        ))
                    }
                case .cancelled:
                    break
                case .failure(let msg):
                    self.showToast(L10n.t(
                        "提权结束 \(name) 失败：\(msg)",
                        "Privileged termination failed for \(name): \(msg)"
                    ))
                }
            }
        }
    }

    func terminateProcesses(_ targets: [(pid: Int32, name: String)], force: Bool) {
        var uniqueTargets: [(pid: Int32, name: String)] = []
        var seen: Set<Int32> = []
        for target in targets where seen.insert(target.pid).inserted {
            uniqueTargets.append(target)
        }
        guard !uniqueTargets.isEmpty else { return }
        if uniqueTargets.count == 1, let single = uniqueTargets.first {
            terminateProcess(pid: single.pid, name: single.name, force: force)
            return
        }

        let baselinePids = Set(processes.map(\.pid))
        let targetPids = uniqueTargets.map(\.pid)
        let capturedByPid = Dictionary(
            uniqueKeysWithValues: captureProcessIdentities(for: targetPids).map { ($0.pid, $0) }
        )
        if force {
            terminationState.clear(pids: targetPids)
        }

        let direct = ProcessCollector.terminateProcessesDirectly(
            pids: targetPids,
            force: force
        )
        let directIdentities = direct.signaledPids.compactMap { capturedByPid[$0] }
        if direct.permissionDeniedPids.isEmpty {
            if direct.killedCount > 0 {
                showToast(force
                    ? L10n.t("已强制结束 \(direct.killedCount) 个进程", "Force quit \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes")")
                    : L10n.t("已请求退出 \(direct.killedCount) 个进程", "Requested quit for \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes")"))
                schedulePostTerminationRefresh(includeFileLocks: true)
                schedulePostTerminationVerification(
                    targets: directIdentities,
                    baselinePids: baselinePids,
                    force: force,
                    scope: .batch,
                    includeFileLocks: true
                )
            } else if direct.notFoundCount > 0 && direct.failedCount == 0 {
                terminationState.clear(pids: targetPids)
                showToast(L10n.t("目标进程均已退出或不存在", "All target processes have already exited"))
                schedulePostTerminationRefresh(includeFileLocks: true)
            } else {
                showToast(L10n.t("无法结束选中的进程", "Failed to terminate selected processes"))
            }
            return
        }

        guard !isPrivilegedTerminationInFlight else {
            showToast(L10n.t(
                "正在等待管理员授权，请先完成当前授权窗口",
                "Waiting for administrator authorization"
            ))
            return
        }
        let deniedCount = direct.permissionDeniedPids.count
        let prompt = force
            ? L10n.t(
                "Tarsier 需要管理员权限，以强制结束 \(deniedCount) 个受限进程。",
                "Tarsier needs administrator privileges to force quit \(deniedCount) restricted \(deniedCount == 1 ? "process" : "processes")."
            )
            : L10n.t(
                "Tarsier 需要管理员权限，以请求退出 \(deniedCount) 个受限进程。",
                "Tarsier needs administrator privileges to quit \(deniedCount) restricted \(deniedCount == 1 ? "process" : "processes")."
            )
        let deniedIdentities = direct.permissionDeniedPids.compactMap { capturedByPid[$0] }
        isPrivilegedTerminationInFlight = true
        terminationState.isAuthorizingPrivilegedAction = true
        showToast(L10n.t("正在请求管理员授权…", "Requesting administrator privileges…"))
        Task { @MainActor [weak self] in
            defer {
                self?.isPrivilegedTerminationInFlight = false
                self?.terminationState.isAuthorizingPrivilegedAction = false
            }
            let result = await ProcessCollector.terminateProcessesPrivileged(
                pids: direct.permissionDeniedPids,
                force: force,
                prompt: prompt
            )
            guard let self else { return }
            switch result {
            case .completed(let stats):
                let totalKilled = direct.killedCount + stats.killedCount
                if totalKilled > 0 && stats.deniedCount == 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已通过管理员权限强制结束 \(totalKilled) 个进程",
                            "Force quit \(totalKilled) \(totalKilled == 1 ? "process" : "processes") with administrator privileges"
                        )
                        : L10n.t(
                            "已通过管理员权限请求退出 \(totalKilled) 个进程",
                            "Requested quit for \(totalKilled) \(totalKilled == 1 ? "process" : "processes") with administrator privileges"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: true)
                    let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                    self.schedulePostTerminationVerification(
                        targets: verifyTargets,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .batch,
                        includeFileLocks: true
                    )
                } else if totalKilled > 0 && stats.deniedCount > 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已强制结束 \(totalKilled) 个进程，另有 \(stats.deniedCount) 个受系统保护无法结束",
                            "Force quit \(totalKilled) \(totalKilled == 1 ? "process" : "processes"); \(stats.deniedCount) protected by macOS"
                        )
                        : L10n.t(
                            "已请求退出 \(totalKilled) 个进程，另有 \(stats.deniedCount) 个受系统保护无法结束",
                            "Requested quit for \(totalKilled) \(totalKilled == 1 ? "process" : "processes"); \(stats.deniedCount) protected by macOS"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: true)
                    let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                    self.schedulePostTerminationVerification(
                        targets: verifyTargets,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .batch,
                        includeFileLocks: true
                    )
                } else if stats.missingCount > 0 && stats.deniedCount == 0 {
                    self.terminationState.clear(pids: targetPids)
                    self.showToast(L10n.t("目标进程均已退出或不存在", "All target processes have already exited"))
                    self.schedulePostTerminationRefresh(includeFileLocks: true)
                } else {
                    self.showToast(L10n.t(
                        "无法结束受限进程，进程可能受 macOS 系统保护",
                        "Failed to terminate restricted processes; they may be protected by macOS"
                    ))
                }
            case .cancelled:
                if direct.killedCount > 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已强制结束 \(direct.killedCount) 个进程，其余进程已取消管理员授权",
                            "Force quit \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"); authorization cancelled for remaining"
                        )
                        : L10n.t(
                            "已请求退出 \(direct.killedCount) 个进程，其余进程已取消管理员授权",
                            "Requested quit for \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"); authorization cancelled for remaining"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: true)
                    self.schedulePostTerminationVerification(
                        targets: directIdentities,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .batch,
                        includeFileLocks: true
                    )
                }
            case .failure(let msg):
                self.showToast(L10n.t(
                    "提权结束进程失败：\(msg)",
                    "Privileged termination failed: \(msg)"
                ))
            }
        }
    }

    func terminateProcessTree(pid: Int32, name: String, force: Bool) {
        let baselinePids = Set(processes.map(\.pid))
        let treePids = ProcessCollector.collectProcessTreePids(rootPid: pid, allProcesses: processes)
        let capturedByPid = Dictionary(
            uniqueKeysWithValues: captureProcessIdentities(for: treePids).map { ($0.pid, $0) }
        )
        if force {
            terminationState.clear(pids: treePids)
        }

        let direct = ProcessCollector.terminateProcessTreeDetailed(
            rootPid: pid,
            allProcesses: processes,
            force: force
        )
        let directIdentities = direct.signaledPids.compactMap { capturedByPid[$0] }
        if direct.permissionDeniedPids.isEmpty {
            if direct.killedCount > 0 {
                showToast(force
                    ? L10n.t(
                        "已强制结束 \(name) 进程树（共 \(direct.killedCount) 个进程）",
                        "Force quit \(name) process tree (\(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"))"
                    )
                    : L10n.t(
                        "已请求退出 \(name) 进程树（共 \(direct.killedCount) 个进程）",
                        "Requested quit for \(name) process tree (\(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"))"
                    ))
                schedulePostTerminationRefresh(includeFileLocks: false)
                schedulePostTerminationVerification(
                    targets: directIdentities,
                    baselinePids: baselinePids,
                    force: force,
                    scope: .tree(name: name),
                    includeFileLocks: false
                )
            } else if direct.notFoundCount > 0 && direct.failedCount == 0 {
                terminationState.clear(pids: treePids)
                showToast(L10n.t(
                    "\(name) 进程树已退出或不存在",
                    "\(name) process tree has already exited"
                ))
                schedulePostTerminationRefresh(includeFileLocks: false)
            } else {
                showToast(L10n.t(
                    "无法结束 \(name) 进程树",
                    "Failed to terminate \(name) process tree"
                ))
            }
            return
        }

        guard !isPrivilegedTerminationInFlight else {
            showToast(L10n.t(
                "正在等待管理员授权，请先完成当前授权窗口",
                "Waiting for administrator authorization"
            ))
            return
        }
        let deniedCount = direct.permissionDeniedPids.count
        let prompt = force
            ? L10n.t(
                "Tarsier 需要管理员权限，以强制结束 \(name) 进程树中的 \(deniedCount) 个受限进程。",
                "Tarsier needs administrator privileges to force quit \(deniedCount) restricted \(deniedCount == 1 ? "process" : "processes") in \(name)'s process tree."
            )
            : L10n.t(
                "Tarsier 需要管理员权限，以请求退出 \(name) 进程树中的 \(deniedCount) 个受限进程。",
                "Tarsier needs administrator privileges to quit \(deniedCount) restricted \(deniedCount == 1 ? "process" : "processes") in \(name)'s process tree."
            )
        let deniedIdentities = direct.permissionDeniedPids.compactMap { capturedByPid[$0] }
        isPrivilegedTerminationInFlight = true
        terminationState.isAuthorizingPrivilegedAction = true
        showToast(L10n.t("正在请求管理员授权…", "Requesting administrator privileges…"))
        Task { @MainActor [weak self] in
            defer {
                self?.isPrivilegedTerminationInFlight = false
                self?.terminationState.isAuthorizingPrivilegedAction = false
            }
            let result = await ProcessCollector.terminateProcessesPrivileged(
                pids: direct.permissionDeniedPids,
                force: force,
                prompt: prompt
            )
            guard let self else { return }
            switch result {
            case .completed(let stats):
                let totalKilled = direct.killedCount + stats.killedCount
                if totalKilled > 0 && stats.deniedCount == 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已通过管理员权限强制结束 \(name) 进程树（共 \(totalKilled) 个进程）",
                            "Force quit \(name) process tree with administrator privileges (\(totalKilled) \(totalKilled == 1 ? "process" : "processes"))"
                        )
                        : L10n.t(
                            "已通过管理员权限请求退出 \(name) 进程树（共 \(totalKilled) 个进程）",
                            "Requested quit for \(name) process tree with administrator privileges (\(totalKilled) \(totalKilled == 1 ? "process" : "processes"))"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: false)
                    let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                    self.schedulePostTerminationVerification(
                        targets: verifyTargets,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .tree(name: name),
                        includeFileLocks: false
                    )
                } else if totalKilled > 0 && stats.deniedCount > 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已强制结束 \(name) 进程树中的 \(totalKilled) 个进程，另有 \(stats.deniedCount) 个受系统保护无法结束",
                            "Force quit \(totalKilled) \(totalKilled == 1 ? "process" : "processes") in \(name)'s tree; \(stats.deniedCount) protected by macOS"
                        )
                        : L10n.t(
                            "已请求退出 \(name) 进程树中的 \(totalKilled) 个进程，另有 \(stats.deniedCount) 个受系统保护无法结束",
                            "Requested quit for \(totalKilled) \(totalKilled == 1 ? "process" : "processes") in \(name)'s tree; \(stats.deniedCount) protected by macOS"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: false)
                    let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                    self.schedulePostTerminationVerification(
                        targets: verifyTargets,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .tree(name: name),
                        includeFileLocks: false
                    )
                } else if stats.missingCount > 0 && stats.deniedCount == 0 {
                    self.terminationState.clear(pids: treePids)
                    self.showToast(L10n.t(
                        "\(name) 进程树已退出或不存在",
                        "\(name) process tree has already exited"
                    ))
                    self.schedulePostTerminationRefresh(includeFileLocks: false)
                } else {
                    self.showToast(L10n.t(
                        "无法结束 \(name) 进程树，进程可能受 macOS 系统保护",
                        "Failed to terminate \(name) process tree; processes may be protected by macOS"
                    ))
                }
            case .cancelled:
                if direct.killedCount > 0 {
                    self.showToast(force
                        ? L10n.t(
                            "已强制结束 \(direct.killedCount) 个进程，其余进程已取消管理员授权",
                            "Force quit \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"); authorization cancelled for remaining"
                        )
                        : L10n.t(
                            "已请求退出 \(direct.killedCount) 个进程，其余进程已取消管理员授权",
                            "Requested quit for \(direct.killedCount) \(direct.killedCount == 1 ? "process" : "processes"); authorization cancelled for remaining"
                        ))
                    self.schedulePostTerminationRefresh(includeFileLocks: false)
                    self.schedulePostTerminationVerification(
                        targets: directIdentities,
                        baselinePids: baselinePids,
                        force: force,
                        scope: .tree(name: name),
                        includeFileLocks: false
                    )
                }
            case .failure(let msg):
                self.showToast(L10n.t(
                    "提权结束进程树失败：\(msg)",
                    "Privileged process tree termination failed: \(msg)"
                ))
            }
        }
    }

    func toggleEfficiencyMode(for item: ProcessItem) {
        let target = !item.isEfficiencyMode
        let ok = ProcessCollector.setEfficiencyMode(for: item, enabled: target)
        if ok {
            showToast(target
                ? L10n.t("\(item.name) 已开启后台能效模式", "Enabled Efficiency Mode for \(item.name)")
                : L10n.t("\(item.name) 已关闭后台能效模式", "Disabled Efficiency Mode for \(item.name)"))
            advisor.manualChange(item)
            sampleNow(forceAll: true)
        } else {
            showToast(L10n.t(
                "切换 \(item.name) 能效模式失败（仅支持当前用户进程）",
                "Failed to toggle Efficiency Mode for \(item.name) (current user processes only)"
            ))
        }
    }

    private func resolveAppIconPath(bundlePath: String?, executablePath: String) -> String? {
        if let bundlePath, !bundlePath.isEmpty {
            return bundlePath
        }
        if let range = executablePath.range(of: ".app/") {
            return String(executablePath[..<range.upperBound].dropLast())
        }
        if executablePath.hasSuffix(".app") || executablePath.hasSuffix(".appex") {
            return executablePath
        }
        return nil
    }

    private func isSelfProcessPath(bundlePath: String?, executablePath: String) -> Bool {
        let selfBundlePath = Bundle.main.bundlePath
        let selfExecPath = Bundle.main.executablePath
        return (bundlePath == selfBundlePath)
            || (selfExecPath != nil && executablePath == selfExecPath)
            || executablePath.hasPrefix(selfBundlePath + "/")
    }

    private func storeCachedIcon(_ image: NSImage, forKey key: String) {
        if iconCache[key] == nil {
            if iconCache.count >= 512 {
                // 淘汰最早一半条目，避免整池清空引发缓存雪崩
                let evictCount = iconCacheOrder.count / 2
                if evictCount > 0 {
                    for oldKey in iconCacheOrder.prefix(evictCount) {
                        iconCache.removeValue(forKey: oldKey)
                    }
                    iconCacheOrder.removeFirst(evictCount)
                }
            }
            iconCacheOrder.append(key)
        }
        iconCache[key] = image
    }

    /// 优先零开销返回已缓存图标或通用可执行图标；仅对未缓存的 .app 包返回 nil（供异步加载）
    func cachedIcon(for bundlePath: String?, executablePath: String) -> NSImage? {
        if isSelfProcessPath(bundlePath: bundlePath, executablePath: executablePath) {
            return selfAppIcon
        }
        guard let resolvedPath = resolveAppIconPath(bundlePath: bundlePath, executablePath: executablePath) else {
            return genericExecutableIcon
        }
        return iconCache[resolvedPath]
    }

    /// 占位通用可执行图标（零 I/O）
    var placeholderExecutableIcon: NSImage {
        genericExecutableIcon
    }

    /// 异步加载并光栅化 .app 图标，彻底避免展开长列表或快速滚动时阻塞主线程
    func loadIconAsync(
        for bundlePath: String?,
        executablePath: String,
        completion: @escaping @MainActor (NSImage) -> Void
    ) {
        if let immediate = cachedIcon(for: bundlePath, executablePath: executablePath) {
            completion(immediate)
            return
        }
        guard let resolvedPath = resolveAppIconPath(bundlePath: bundlePath, executablePath: executablePath) else {
            completion(genericExecutableIcon)
            return
        }
        if pendingIconCallbacks[resolvedPath] != nil {
            pendingIconCallbacks[resolvedPath]?.append(completion)
            return
        }
        pendingIconCallbacks[resolvedPath] = [completion]

        iconLoaderQueue.async { [weak self] in
            let source = NSWorkspace.shared.icon(forFile: resolvedPath)
            let offThreadRendered = Self.rasterizedIconFromCGImage(from: source, pointSize: 32, scale: 2)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let finalImage = offThreadRendered ?? Self.rasterizedIcon(from: source, pointSize: 32, scale: 2)
                self.storeCachedIcon(finalImage, forKey: resolvedPath)
                let callbacks = self.pendingIconCallbacks.removeValue(forKey: resolvedPath) ?? []
                for cb in callbacks {
                    cb(finalImage)
                }
            }
        }
    }

    func icon(for bundlePath: String?, executablePath: String) -> NSImage {
        if isSelfProcessPath(bundlePath: bundlePath, executablePath: executablePath) {
            return selfAppIcon
        }
        guard let resolvedPath = resolveAppIconPath(bundlePath: bundlePath, executablePath: executablePath) else {
            return genericExecutableIcon
        }
        if let cached = iconCache[resolvedPath] { return cached }

        let source = NSWorkspace.shared.icon(forFile: resolvedPath)
        // 光栅化为独立的 64x64 sRGB 位图，避免将 NSISIconImageRep 动态显存代理直接交给 SwiftUI 导致花屏
        let rendered = Self.rasterizedIcon(from: source, pointSize: 32, scale: 2)
        storeCachedIcon(rendered, forKey: resolvedPath)
        return rendered
    }

    nonisolated private static func rasterizedIconFromCGImage(from source: NSImage, pointSize: CGFloat, scale: CGFloat) -> NSImage? {
        let pixelSize = Int(pointSize * scale)
        var proposed = NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
        guard let srcCG = source.cgImage(forProposedRect: &proposed, context: nil, hints: [
            .ctm: AffineTransform(scale: scale)
        ]) else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cgContext = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        cgContext.interpolationQuality = .high
        cgContext.draw(srcCG, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        guard let cgImage = cgContext.makeImage() else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }

    private static func rasterizedIcon(from source: NSImage, pointSize: CGFloat, scale: CGFloat) -> NSImage {
        let pixelSize = Int(pointSize * scale)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let cgContext = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return source
        }

        cgContext.interpolationQuality = .high
        cgContext.scaleBy(x: scale, y: scale)

        NSGraphicsContext.saveGraphicsState()
        let nsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
        nsContext.imageInterpolation = .high
        NSGraphicsContext.current = nsContext
        source.draw(
            in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = cgContext.makeImage() else {
            return source
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }

    func showToast(_ message: String) {
        toastMessage = message
        let current = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.toastMessage == current {
                self?.toastMessage = nil
            }
        }
    }

    func refreshBatteryEnergyNow() {
        processQueue.async { [weak self] in
            self?.lastEnergySampleTime = 0
        }
        sampleNow(includeConnections: false, forceAll: false)
    }

    func refreshThermalNow() {
        workerQueue.async { [weak self] in
            self?.lastTempSampleTime = 0
        }
        sampleNow(includeConnections: false, forceAll: true)
    }

    var isHighTempManualFanWarning: Bool {
        guard thermal.hasManualFanMode else { return false }
        let maxCore = max(thermal.cpuTemperatureC ?? 0, thermal.gpuTemperatureC ?? 0)
        guard maxCore >= 88.0 else { return false }
        // 若全部手动风扇均已处于高转速 (>=80%)，则已全速散热，无需反复告警
        let anyLowSpeed = thermal.fans.contains { $0.isManualMode && $0.speedRatio < 0.80 }
        return anyLowSpeed
    }

    func applyFanPreset(_ preset: FanControlPreset) {
        guard !isUpdatingFanControl else { return }
        objectWillChange.send()
        fanControlInFlight = true
        Task { @MainActor in
            let res: FanControlResult
            if let pct = preset.speedPercent {
                res = await FanControlService.setAllPercent(pct)
            } else {
                res = await FanControlService.restoreAllAuto()
            }
            self.objectWillChange.send()
            self.fanControlInFlight = false
            self.handleFanControlResult(
                res,
                successMessage: preset == .auto
                    ? L10n.t("已恢复 macOS 系统自动温控", "Restored macOS automatic fan control")
                    : L10n.t("已切换风扇至「\(preset.localizedTitle)」档位", "Fan speed set to \(preset.localizedTitle)")
            )
        }
    }

    func applyAllFanPercent(_ percent: Double) {
        guard !isUpdatingFanControl else { return }
        let clamped = min(100, max(0, Int(round(percent))))
        objectWillChange.send()
        fanControlInFlight = true
        Task { @MainActor in
            let res = await FanControlService.setAllPercent(Double(clamped))
            self.objectWillChange.send()
            self.fanControlInFlight = false
            self.handleFanControlResult(
                res,
                successMessage: L10n.t("已将全部风扇设为 \(clamped)% 转速", "All fans set to \(clamped)% speed")
            )
        }
    }

    func applyFanRPM(index: Int, rpm: Double) {
        guard !isUpdatingFanControl else { return }
        let rounded = Int(round(rpm))
        objectWillChange.send()
        fanControlInFlight = true
        Task { @MainActor in
            let res = await FanControlService.setFanRPM(index: index, rpm: rpm)
            self.objectWillChange.send()
            self.fanControlInFlight = false
            self.handleFanControlResult(
                res,
                successMessage: L10n.t("风扇 \(index + 1) 目标转速已设为 \(rounded) RPM", "Fan \(index + 1) target set to \(rounded) RPM")
            )
        }
    }

    func restoreFanAuto(index: Int) {
        guard !isUpdatingFanControl else { return }
        objectWillChange.send()
        fanControlInFlight = true
        Task { @MainActor in
            let res = await FanControlService.restoreFanAuto(index: index)
            self.objectWillChange.send()
            self.fanControlInFlight = false
            self.handleFanControlResult(
                res,
                successMessage: L10n.t("风扇 \(index + 1) 已恢复系统自动温控", "Fan \(index + 1) restored to automatic control")
            )
        }
    }

    private func handleFanControlResult(_ result: FanControlResult, successMessage: String) {
        FanHelperManager.shared.refreshStatus()
        switch result {
        case .success:
            showToast(successMessage)
            refreshThermalNow()
            // 风扇物理加减速需 1–2 秒响应，补一次延迟刷新让曲线与读数更快同步
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.refreshThermalNow()
            }
        case .cancelled:
            break
        case .failure(let msg):
            showToast(L10n.t("风扇调速失败：\(msg)", "Fan control failed: \(msg)"))
            refreshThermalNow()
        }
    }

    func resetAppEnergyStats() {
        let resetDate = Date()
        processQueue.async(qos: .userInitiated) { [weak self] in
            guard let self else { return }
            // 先推进一次基线采样，确保所有当前存活进程都已登记进 seenEnergyPids
            let baseline = self.processSampling.processCollector.collectProcesses(includeInspectorDetails: false)
            self.appEnergyTotalNj.removeAll()
            self.appEnergySmoothedWatts.removeAll()
            self.appEnergyMeta.removeAll()
            self.energyAccumulatorSinceDate = resetDate

            let snap = self.updateAndBuildAppEnergy(from: baseline, buildList: true, skipAccumulation: true)
            self.lastEnergySampleTime = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in
                self.appEnergyState.apply(
                    liveItems: snap.liveItems,
                    cumulativeItems: snap.cumulativeItems,
                    hasHardware: snap.hasHardware,
                    totalLiveWatts: snap.totalLiveWatts,
                    totalCumulativeWh: snap.totalCumulativeWh,
                    sinceDate: snap.sinceDate
                )
                self.showToast(L10n.t("已重置应用耗电累计统计", "App energy statistics reset"))
            }
        }
    }

    nonisolated private func updateAndBuildAppEnergy(
        from list: [ProcessItem],
        buildList: Bool,
        skipAccumulation: Bool = false
    ) -> AppEnergySnapshot {
        var liveBuckets: [String: [ProcessItem]] = [:]
        var currentPids: Set<PidEnergyKey> = []
        currentPids.reserveCapacity(list.count)

        for p in list where !p.isSystemRestricted {
            let groupKey = p.bundlePath ?? "proc::\(p.appName)"
            liveBuckets[groupKey, default: []].append(p)

            let pidKey = PidEnergyKey(pid: p.pid, startTimeKey: p.startTimeKey)
            currentPids.insert(pidKey)

            if !skipAccumulation {
                if seenEnergyPids.contains(pidKey) {
                    if p.energyDeltaNanojoules > 0 {
                        appEnergyTotalNj[groupKey, default: 0] &+= p.energyDeltaNanojoules
                    }
                } else {
                    if p.cumulativeEnergyNanojoules > 0 {
                        appEnergyTotalNj[groupKey, default: 0] &+= p.cumulativeEnergyNanojoules
                    }
                }
            }
        }
        seenEnergyPids = currentPids

        // 更新所有活跃应用的元数据与实时平滑功耗
        var liveRawStats: [String: (watts: Double, wakeups: Double, cpu: Double, impact: Double, pCoreRatio: Double, count: Int)] = [:]

        for (key, procs) in liveBuckets {
            let primary = Self.primaryProcess(in: procs)

            appEnergyMeta[key] = AppEnergyMeta(
                appName: primary.appName,
                bundlePath: primary.bundlePath,
                executablePath: primary.executablePath,
                primaryPid: primary.pid,
                isRosetta: procs.contains { $0.architecture == .rosetta }
            )

            let rawWatts = procs.reduce(0.0) { $0 + $1.energyPowerWatts }
            let smoothed: Double
            if let prev = appEnergySmoothedWatts[key] {
                let s = 0.45 * rawWatts + 0.55 * prev
                smoothed = s < 0.0005 ? 0 : s
            } else {
                smoothed = rawWatts
            }
            appEnergySmoothedWatts[key] = smoothed

            guard buildList else { continue }
            let wakeups = procs.reduce(0.0) { $0 + $1.wakeupsPerSec }
            let cpu = procs.reduce(0.0) { $0 + $1.cpuPercent }
            let diskMBs = procs.reduce(0.0) { $0 + $1.diskReadBytesPerSec + $1.diskWriteBytesPerSec } / 1_048_576.0
            let impact = cpu + wakeups * 0.12 + diskMBs * 0.5
            let liveCumNj = procs.reduce(UInt64(0)) { $0 &+ $1.cumulativeEnergyNanojoules }
            let livePCoreNj = procs.reduce(UInt64(0)) { $0 &+ $1.pCoreEnergyNanojoules }
            let pCoreRatio = liveCumNj > 0 ? min(1.0, Double(livePCoreNj) / Double(liveCumNj)) : 0

            liveRawStats[key] = (smoothed, wakeups, cpu, impact, pCoreRatio, procs.count)
        }

        // 已退出应用将实时功耗清零（但保留累计能耗记录）
        for key in Array(appEnergySmoothedWatts.keys) where liveBuckets[key] == nil {
            appEnergySmoothedWatts.removeValue(forKey: key)
        }

        guard buildList else {
            return AppEnergySnapshot(
                liveItems: [],
                cumulativeItems: [],
                hasHardware: false,
                totalLiveWatts: 0,
                totalCumulativeWh: 0,
                sinceDate: energyAccumulatorSinceDate
            )
        }

        let allKeys = Set(liveBuckets.keys).union(appEnergyTotalNj.keys)
        var hasHardware = false
        var totalLiveWatts = 0.0
        var totalLiveImpact = 0.0
        var totalCumulativeWh = 0.0

        struct DraftItem {
            let key: String
            let meta: AppEnergyMeta
            let processCount: Int
            let liveWatts: Double
            let liveImpact: Double
            let totalWh: Double
            let wakeups: Double
            let cpu: Double
            let pCoreRatio: Double
        }

        var drafts: [DraftItem] = []
        drafts.reserveCapacity(allKeys.count)

        for key in allKeys {
            guard let meta = appEnergyMeta[key] else { continue }
            let stats = liveRawStats[key]
            let liveWatts = stats?.watts ?? 0
            let liveImpact = stats?.impact ?? 0
            let wakeups = stats?.wakeups ?? 0
            let cpu = stats?.cpu ?? 0
            let pCoreRatio = stats?.pCoreRatio ?? 0
            let procCount = stats?.count ?? 0
            let totalNj = appEnergyTotalNj[key] ?? 0
            let totalWh = Double(totalNj) / 3_600_000_000_000.0

            if totalNj > 0 || liveWatts > 0 {
                hasHardware = true
            }

            // 过滤完全静默且几乎零能耗的条目
            if liveWatts < 0.0005 && totalWh < 0.0005 && cpu < 0.1 && wakeups < 0.5 {
                continue
            }

            totalLiveWatts += liveWatts
            totalLiveImpact += liveImpact
            totalCumulativeWh += totalWh

            drafts.append(DraftItem(
                key: key,
                meta: meta,
                processCount: procCount,
                liveWatts: liveWatts,
                liveImpact: liveImpact,
                totalWh: totalWh,
                wakeups: wakeups,
                cpu: cpu,
                pCoreRatio: pCoreRatio
            ))
        }

        let items = drafts.map { d -> AppEnergyItem in
            let liveShare: Double
            if hasHardware {
                liveShare = totalLiveWatts > 0 ? min(1.0, d.liveWatts / totalLiveWatts) : 0
            } else {
                liveShare = totalLiveImpact > 0 ? min(1.0, d.liveImpact / totalLiveImpact) : 0
            }
            let totalShare = totalCumulativeWh > 0 ? min(1.0, d.totalWh / totalCumulativeWh) : 0
            return AppEnergyItem(
                groupKey: d.key,
                appName: d.meta.appName,
                bundlePath: d.meta.bundlePath,
                executablePath: d.meta.executablePath,
                primaryPid: d.meta.primaryPid,
                processCount: d.processCount,
                isRosetta: d.meta.isRosetta,
                livePowerWatts: d.liveWatts,
                liveEnergyImpact: d.liveImpact,
                totalEnergyWh: d.totalWh,
                liveShare: liveShare,
                totalShare: totalShare,
                wakeupsPerSec: d.wakeups,
                cpuPercent: d.cpu,
                pCoreRatio: d.pCoreRatio
            )
        }

        let liveItems = items
            .filter { $0.processCount > 0 }
            .sorted { a, b in
                if hasHardware {
                    if a.livePowerWatts != b.livePowerWatts { return a.livePowerWatts > b.livePowerWatts }
                } else {
                    if a.liveEnergyImpact != b.liveEnergyImpact { return a.liveEnergyImpact > b.liveEnergyImpact }
                }
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                if a.totalEnergyWh != b.totalEnergyWh { return a.totalEnergyWh > b.totalEnergyWh }
                return a.groupKey < b.groupKey
            }

        let cumulativeItems = items
            .filter { $0.totalEnergyWh >= 0.0005 || $0.livePowerWatts >= 0.0005 }
            .sorted { a, b in
                if a.totalEnergyWh != b.totalEnergyWh { return a.totalEnergyWh > b.totalEnergyWh }
                if a.livePowerWatts != b.livePowerWatts { return a.livePowerWatts > b.livePowerWatts }
                return a.groupKey < b.groupKey
            }

        return AppEnergySnapshot(
            liveItems: liveItems,
            cumulativeItems: cumulativeItems,
            hasHardware: hasHardware,
            totalLiveWatts: totalLiveWatts,
            totalCumulativeWh: totalCumulativeWh,
            sinceDate: energyAccumulatorSinceDate
        )
    }

    // MARK: - Grouping & Tree Builders

    // 分组由实际进程生成，至少有一个成员。单进程应用无需再建 PID 集合或筛选子进程。
    nonisolated private static func primaryProcess(in procs: [ProcessItem]) -> ProcessItem {
        if procs.count == 1 { return procs[0] }
        if let main = procs.lazy.filter(\.isMainAppProcess).min(by: { $0.pid < $1.pid }) {
            return main
        }
        let pidSet = Set(procs.map(\.pid))
        return procs.lazy.filter { !pidSet.contains($0.ppid) }.min(by: { $0.pid < $1.pid })
            ?? procs.min(by: { $0.pid < $1.pid })!
    }

    nonisolated private static func buildAppGroups(from list: [ProcessItem]) -> [AppProcessGroup] {
        var buckets: [String: [ProcessItem]] = [:]
        for p in list {
            let key = p.bundlePath ?? "proc::\(p.appName)"
            buckets[key, default: []].append(p)
        }
        return buckets.map { key, procs in
            let primary = primaryProcess(in: procs)

            let sorted = procs.sorted { a, b in
                if a.pid == primary.pid { return true }
                if b.pid == primary.pid { return false }
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
                let nameCmp = a.name.localizedCaseInsensitiveCompare(b.name)
                if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
                return a.pid < b.pid
            }
            let totalRead = procs.reduce(0) { $0 + $1.diskReadBytesPerSec }
            let totalWrite = procs.reduce(0) { $0 + $1.diskWriteBytesPerSec }
            return AppProcessGroup(
                groupKey: key,
                appName: primary.appName,
                bundlePath: primary.bundlePath,
                primaryPid: primary.pid,
                totalCPU: procs.reduce(0) { $0 + $1.cpuPercent },
                totalMemoryBytes: procs.reduce(0) { $0 + $1.memoryBytes },
                totalDiskReadBytesPerSec: totalRead,
                totalDiskWriteBytesPerSec: totalWrite,
                totalDiskBytesPerSec: totalRead + totalWrite,
                totalThreads: procs.reduce(0) { $0 + $1.threadCount },
                totalHandles: procs.reduce(0) { $0 + $1.handleCount },
                processes: sorted
            )
        }.sorted { a, b in
            if a.totalCPU != b.totalCPU { return a.totalCPU > b.totalCPU }
            if a.totalMemoryBytes != b.totalMemoryBytes { return a.totalMemoryBytes > b.totalMemoryBytes }
            let nameCmp = a.appName.localizedCaseInsensitiveCompare(b.appName)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            if a.primaryPid != b.primaryPid { return a.primaryPid < b.primaryPid }
            return a.groupKey < b.groupKey
        }
    }

    nonisolated private static func treeProcessOrder(_ a: ProcessItem, _ b: ProcessItem) -> Bool {
        if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
        if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
        let nameCmp = a.name.localizedCaseInsensitiveCompare(b.name)
        if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
        return a.pid < b.pid
    }

    func buildProcessTree(filtered: [ProcessItem]) -> [ProcessTreeNode] {
        let pidSet = Set(filtered.map(\.pid))
        var childrenMap: [Int32: [ProcessItem]] = [:]
        var roots: [ProcessItem] = []

        for p in filtered {
            if pidSet.contains(p.ppid) && p.ppid != p.pid {
                childrenMap[p.ppid, default: []].append(p)
            } else {
                roots.append(p)
            }
        }

        roots.sort(by: Self.treeProcessOrder)
        var out: [ProcessTreeNode] = []
        var visited: Set<Int32> = []

        func walk(_ proc: ProcessItem, depth: Int) {
            if visited.contains(proc.pid) { return }
            visited.insert(proc.pid)
            let kids = (childrenMap[proc.pid] ?? []).sorted(by: Self.treeProcessOrder)
            out.append(ProcessTreeNode(process: proc, depth: min(depth, 6), hasChildren: !kids.isEmpty))
            for k in kids {
                walk(k, depth: depth + 1)
            }
        }

        for r in roots { walk(r, depth: 0) }
        return out
    }
}
