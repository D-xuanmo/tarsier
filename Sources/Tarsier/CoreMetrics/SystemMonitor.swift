import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

enum MainNavTab: String, CaseIterable, Identifiable {
    case processes = "进程"
    case performance = "性能"
    case connections = "端口"
    case fileLocks = "文件占用"
    case history = "历史分析"
    case startup = "启动项与服务"
    case rules = "自动化规则"
    case settings = "设置"

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .processes: return L10n.t("进程", "Processes")
        case .performance: return L10n.t("性能", "Performance")
        case .connections: return L10n.t("端口", "Ports")
        case .fileLocks: return L10n.t("文件占用", "File Locks")
        case .history: return L10n.t("历史分析", "History Analysis")
        case .startup: return L10n.t("启动项与服务", "Startup Items")
        case .rules: return L10n.t("自动化规则", "Automation")
        case .settings: return L10n.t("设置", "Settings")
        }
    }

    var symbolName: String {
        switch self {
        case .processes: return "square.grid.2x2"
        case .performance: return "waveform.path.ecg"
        case .connections: return "network"
        case .fileLocks: return "lock.doc"
        case .history: return "clock.arrow.circlepath"
        case .startup: return "power"
        case .rules: return TarsierSymbols.automationRule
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

    /// 进程优雅退出后的未响应追踪子状态（低频更新，仅在进程未响应 SIGTERM 或退出清理时广播）。
    @MainActor
    final class TerminationState: ObservableObject {
        @Published private(set) var unresponsivePids: [Int32: UInt64] = [:]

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
            guard !unresponsivePids.isEmpty else { return }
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
    }

    let navigation = NavigationState()
    let connectionsState = ConnectionsState()
    let fileLocksState = FileLocksState()
    let startupState = StartupState()
    let appEnergyState = AppEnergyState()
    let terminationState = TerminationState()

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
    private var didLoadPerformanceHistory = false

    // 进程页及浮窗仍使用最近 60 个读数，不随性能页的时间范围变化。
    var cpuHistory: [Double] { performanceHistory.recentValues { $0.cpu } }
    var cpuSysHistory: [Double] { performanceHistory.recentValues { $0.details?.cpuSystem } }
    var memHistory: [Double] { performanceHistory.recentValues { $0.memory } }
    var netDownHistory: [Double] { performanceHistory.recentValues { $0.netDown } }
    var netUpHistory: [Double] { performanceHistory.recentValues { $0.details?.netUp } }
    var diskReadHistory: [Double] { performanceHistory.recentValues { $0.details?.diskRead } }
    var diskWriteHistory: [Double] { performanceHistory.recentValues { $0.details?.diskWrite } }
    var gpuHistory: [Double] { performanceHistory.recentValues { $0.gpu } }

    // Live Process Snapshot
    var processes: [ProcessItem] = []
    var appGroups: [AppProcessGroup] = []
    var runningAppCount: Int = 0
    private(set) var hasCompletedInitialSample: Bool = false
    private(set) var selectedProcessPorts = PortScanResult()
    var selectedPid: Int32? = nil {
        willSet {
            if selectedPid != newValue {
                objectWillChange.send()
                selectedProcessPorts = PortScanResult()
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
    private var isMainWindowVisible: Bool = false
    private var isPopoverVisible: Bool = false
    private var popoverTab: PopoverTab = .procs

    // Collectors (accessed exclusively on workerQueue)
    private let workerQueue = DispatchQueue(label: "com.tarsier.metrics.worker", qos: .utility)
    private let iconLoaderQueue = DispatchQueue(label: "com.tarsier.icon.loader", qos: .userInitiated)
    private let cpuMemCollector = CPUAndMemoryCollector()
    private let processCollector = ProcessCollector()
    private let netDiskCollector = NetworkAndDiskCollector()
    private let sensorCollector = HardwareSensorsCollector()
    private let portLockScanner = PortAndFileLockScanner()
    private let startupManager = StartupManager()
    let historyStore: HistoryStore
    let advisor = EfficiencyAdvisor()

    // Cached snapshots & timestamps (accessed exclusively on workerQueue)
    nonisolated(unsafe) private var lastThermalSnap = ThermalMetrics()
    nonisolated(unsafe) private var lastDiskSnap = DiskMetrics()
    nonisolated(unsafe) private var lastBatterySnap = BatteryMetrics()
    nonisolated(unsafe) private var lastTempSampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastBatterySampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastEnergySampleTime: TimeInterval = 0
    nonisolated(unsafe) private var lastHistoryRecordTime: TimeInterval = 0
    nonisolated(unsafe) private var lastRuleProcessScanTime: TimeInterval = 0
    nonisolated(unsafe) private var lastConnectionsScanTime: TimeInterval = 0
    nonisolated(unsafe) private var lastSelectedPidPortScanTime: TimeInterval = 0
    nonisolated(unsafe) private var lastPruneTime: TimeInterval = 0

    // Per-app energy accumulator state (accessed exclusively on workerQueue)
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
    private var isSampling: Bool = false
    private var didCaptureInitialRunningApps: Bool = false
    private var pendingRefresh: (connections: Bool, forceAll: Bool)?
    private var appliedRuleKeys: Set<String> = []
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
    var onInitialSampleComplete: (() -> Void)?

    init(historyStore: HistoryStore) {
        self.historyStore = historyStore
    }

    func start() {
        stop()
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
        pendingRefresh = nil
    }

    // MARK: - Visibility & Tab Lifecycle

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        if timer != nil { scheduleTimer() }
        if visible {
            sampleNow(includeConnections: activeNav == .connections, forceAll: true)
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if timer != nil { scheduleTimer() }
        if !visible {
            popoverTab = .procs
        } else {
            sampleNow(includeConnections: popoverTab == .ports, forceAll: true)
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
        activeNav = tab
        switch tab {
        case .processes, .performance:
            if isMainWindowVisible { sampleNow(forceAll: true) }
        case .connections:
            if isMainWindowVisible { refreshConnectionsNow() }
        case .startup:
            if startupItems.isEmpty { refreshStartupItems() }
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
        guard !isSampling else {
            // 定时刷新直接跳过。打开窗口或手动刷新时，合并为一次补采，避免停留在精简快照。
            if forceAll || includeConnections {
                pendingRefresh = (includeConnections || pendingRefresh?.connections == true,
                                  forceAll || pendingRefresh?.forceAll == true)
            }
            return
        }
        isSampling = true

        let settings = AppSettings.shared
        let rules = settings.automationRules.filter(\.isEnabled)
        let retentionDays = settings.historyRetentionDays

        let mainVisible = isMainWindowVisible
        let popVisible = isPopoverVisible
        let anyVisible = mainVisible || popVisible
        let nav = activeNav
        let perfTab = activePerfTab
        let processPage = mainVisible && nav == .processes
        let viewingProcesses = (popVisible && popoverTab == .procs) || processPage
        let viewingBatteryPerf = mainVisible && nav == .performance && perfTab == .battery
        let viewingThermalPerf = mainVisible && nav == .performance && perfTab == .thermal
        let viewingPerfOrProcs = popVisible || (mainVisible && (nav == .processes || nav == .performance))
        let viewingPorts = (mainVisible && nav == .connections) || (popVisible && popoverTab == .ports)
        let wantPower = settings.showMenuBarPower
        let wantCPUHeat = anyVisible || settings.showMenuBarTemp || settings.effectiveShowMenuBarIcon(
            hasTemperature: cpu.temperatureC != nil,
            hasBattery: battery.isPresent,
            hasFans: thermal.hasFans,
            hasPower: thermal.effectiveSystemPowerWatts != nil
        )
        let wantFans = settings.showMenuBarFan
        let wantTemp = wantCPUHeat || wantFans || wantPower || forceAll || thermal.hasManualFanMode
        let wantNet = viewingPerfOrProcs || (mainVisible && nav == .settings) || settings.showMenuBarNetwork || forceAll
        let wantBattery = popVisible || (mainVisible && nav == .performance) || settings.showMenuBarBattery || forceAll
        let currentSelectedPid = processPage ? selectedPid : nil
        let needsInitialProcesses = processes.isEmpty
        let existingEnergyEmpty = appEnergyState.isEmpty
        let isFirstSample = !hasCompletedInitialSample
        let initialRunningApps: [Int32: ProcessCollector.RunningAppInfo]?
        if !didCaptureInitialRunningApps {
            didCaptureInitialRunningApps = true
            initialRunningApps = ProcessCollector.snapshotRunningApps()
        } else {
            initialRunningApps = nil
        }

        let qos: DispatchQoS = (isFirstSample || anyVisible || forceAll) ? .userInitiated : .utility
        workerQueue.async(qos: qos) { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate

            let shouldRecordHistory = (self.lastHistoryRecordTime == 0) || ((now - self.lastHistoryRecordTime) >= 10.0)
            let tempInterval: TimeInterval = viewingThermalPerf ? 0.9 : 2.0
            let shouldScanTemp = shouldRecordHistory || (wantTemp && (forceAll || self.lastTempSampleTime == 0 || (now - self.lastTempSampleTime) >= tempInterval))
            let batteryInterval: TimeInterval = viewingBatteryPerf ? 2.0 : 5.0
            let shouldScanBattery = shouldRecordHistory || (wantBattery && (forceAll || self.lastBatterySampleTime == 0 || (now - self.lastBatterySampleTime) >= batteryInterval))
            let shouldScanEnergy = viewingBatteryPerf && (forceAll || existingEnergyEmpty || self.lastEnergySampleTime == 0 || (now - self.lastEnergySampleTime) >= 2.0)
            let shouldScanDisk = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanGPU = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanNet = wantNet || shouldRecordHistory

            let shouldScanConnections = includeConnections || (viewingPorts && (self.lastConnectionsScanTime == 0 || (now - self.lastConnectionsScanTime) >= 3.0))
            let shouldScanRules = !rules.isEmpty && (self.lastRuleProcessScanTime == 0 || (now - self.lastRuleProcessScanTime) >= 3.0)
            let shouldScanProcesses = viewingProcesses || shouldScanEnergy || shouldScanConnections || shouldRecordHistory || shouldScanRules || forceAll
            // 浮窗底栏、侧栏计数和性能页的进程统计复用历史采样，不单独触发进程扫描。
            let publishProcesses = viewingProcesses || forceAll || needsInitialProcesses || (anyVisible && shouldRecordHistory)

            // 1. 始终采集的轻量核心指标（CPU + 内存，< 0.1ms）
            var cpuSnap = self.cpuMemCollector.collectCPU()
            let memSnap = self.cpuMemCollector.collectMemory()

            // 首次冷启动快速发布：先采集极速指标（网络 / 磁盘 / 电池，< 10ms），不等 SMC 探测与全机进程扫描即可先行点亮界面
            var earlyNetSnap: NetworkMetrics? = nil
            var earlyDiskSnap: DiskMetrics? = nil
            var earlyBatSnap: BatteryMetrics? = nil
            if isFirstSample {
                if shouldScanNet { earlyNetSnap = self.netDiskCollector.collectNetwork() }
                if shouldScanDisk {
                    let d = self.netDiskCollector.collectDisk()
                    self.lastDiskSnap = d
                    earlyDiskSnap = d
                }
                if shouldScanBattery {
                    let b = self.sensorCollector.collectBattery()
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
                    guard !self.hasCompletedInitialSample else { return }
                    if self.isMainWindowVisible || self.isPopoverVisible { self.objectWillChange.send() }
                    self.cpu = quickCPU
                    self.memory = quickMem
                    if let quickNet { self.network = quickNet }
                    if let quickDisk { self.disk = quickDisk }
                    if let quickBat { self.battery = quickBat }
                    self.onMenuBarUpdate?()
                }
            }

            // 2. 菜单栏只读取所需传感器。历史、窗口、手动风扇和强制刷新使用完整读数。
            var sampledThermal: ThermalMetrics?
            if shouldScanTemp {
                let full = anyVisible || shouldRecordHistory || forceAll || self.lastThermalSnap.hasManualFanMode
                let scope: HardwareSensorsCollector.ThermalScope = full ? .full : .menuBar(cpu: wantCPUHeat, fans: wantFans, power: wantPower)
                let reading = self.sensorCollector.collectTemperatures(scope: scope)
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
            let netSnap: NetworkMetrics? = earlyNetSnap ?? (shouldScanNet ? self.netDiskCollector.collectNetwork() : nil)

            // 4. 按需采集磁盘（仅窗口可见或写历史时；首采复用快速阶段快照并补齐 SMC 温度）
            var diskSnap: DiskMetrics? = nil
            if shouldScanDisk {
                var d = earlyDiskSnap ?? self.netDiskCollector.collectDisk()
                if d.smartTemperatureC == nil {
                    d.smartTemperatureC = self.lastThermalSnap.nandTemperatureC
                }
                self.lastDiskSnap = d
                diskSnap = d
            }

            // 5. 按需采集 GPU（仅窗口可见或写历史时）
            var gpuSnap: GPUMetrics? = nil
            if shouldScanGPU {
                var g = self.sensorCollector.collectGPU()
                g.temperatureC = self.lastThermalSnap.gpuTemperatureC
                g.zoneTemperatures = self.lastThermalSnap.gpuZoneTemperatures
                gpuSnap = g
            }

            // 6. 按需采集电池（每 5 秒；首采复用快速阶段快照并补齐 SMC 温度）
            var batSnap: BatteryMetrics? = nil
            if shouldScanBattery {
                var b = earlyBatSnap ?? self.sensorCollector.collectBattery()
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

            // 7. 按需采集进程列表（仅窗口在进程/电池页/浮窗、或每 10 秒写历史、或每 3 秒规则检查、或扫端口时）
            var procList: [ProcessItem]? = nil
            var groups: [AppProcessGroup]? = nil
            var energySnap: AppEnergySnapshot? = nil
            var triggeredRuleIDs: [UUID] = []

            if shouldScanProcesses {
                let collected = self.processCollector.collectProcesses(
                    includeInspectorDetails: publishProcesses,
                    initialRunningApps: initialRunningApps
                )
                procList = collected
                if publishProcesses {
                    groups = Self.buildAppGroups(from: collected)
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
                            if self.appliedRuleKeys.contains(key) { continue }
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
                                    self.appliedRuleKeys.insert(key)
                                    triggeredRuleIDs.append(rule.id)
                                }
                            }
                        }
                    }
                }
            }

            // 8. 仅当用户正在看端口页面或手动刷新时，才扫描全机 Socket 端口
            var portScan: PortScanResult?
            if shouldScanConnections, let procList {
                portScan = self.portLockScanner.scanConnections(processes: procList)
                self.lastConnectionsScanTime = now
            }

            // 9. 进程页右侧详情：仅针对当前选中的单个 PID 扫端口。
            var selectedPorts: PortScanResult?
            if let selPid = currentSelectedPid,
               (forceAll || self.lastSelectedPidPortScanTime == 0 || (now - self.lastSelectedPidPortScanTime) >= 2.0) {
                let procName = procList?.first(where: { $0.pid == selPid })?.name ?? "PID \(selPid)"
                selectedPorts = self.portLockScanner.scanConnections(forPid: selPid, processName: procName)
                self.lastSelectedPidPortScanTime = now
            }

            // 实时曲线与本地快照共用采样时间及单位，未采集的指标留空。
            let sample = PerformanceSample(
                timestamp: now + Date.timeIntervalBetween1970AndReferenceDate,
                cpu: cpuSnap, memory: memSnap, disk: diskSnap, network: netSnap, gpu: gpuSnap,
                battery: batSnap, thermal: sampledThermal
            )
            // 10. 每 10 秒写一次本地历史记录
            if shouldRecordHistory {
                self.lastHistoryRecordTime = now
                let top = HistoryTopProcess.capture(procList ?? [], totalMemory: memSnap.totalBytes)
                self.historyStore.record(sample, topProcesses: top) { [weak self] error in
                    Task { @MainActor in
                        self?.showToast(L10n.t("历史记录写入失败", "History write failed") + " · " + error.localizedDescription)
                    }
                }
                if self.lastPruneTime == 0 || (now - self.lastPruneTime) >= 300.0 {
                    self.lastPruneTime = now
                    self.historyStore.pruneOlderThan(days: retentionDays)
                }
            }

            Task { @MainActor in
                // 单次采样合并触发一次 objectWillChange，替代逐字段 @Published 的数十次广播
                if self.isMainWindowVisible || self.isPopoverVisible { self.objectWillChange.send() }
                self.cpu = cpuSnap
                self.memory = memSnap
                self.performanceHistory.append(sample, isSnapshot: shouldRecordHistory)
                if let netSnap { self.network = netSnap }
                if let diskSnap { self.disk = diskSnap }
                if let gpuSnap { self.gpu = gpuSnap }
                if let batSnap {
                    self.battery = batSnap
                    if self.timer != nil { self.scheduleTimer() }
                }
                self.thermal = thermalSnap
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
                    self.advisor.update(processes: procList, cpu: cpuSnap, battery: self.battery, thermal: thermalSnap,
                                        sampledAt: now, popoverOpen: self.isPopoverVisible)
                }
                if let procList, let groups {
                    self.processes = procList
                    self.appGroups = groups
                    self.terminationState.prune(liveProcesses: procList)
                    self.runningAppCount = groups.reduce(0) { $0 + ($1.bundlePath != nil ? 1 : 0) }
                    if self.selectedPid == nil {
                        self.selectedPid = procList.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid
                    }
                }
                if let portScan {
                    self.connectionsState.scan = portScan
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

                self.isSampling = false
                let finishedFirstSample = !self.hasCompletedInitialSample
                if finishedFirstSample {
                    self.hasCompletedInitialSample = true
                }
                self.onMenuBarUpdate?()
                if finishedFirstSample {
                    let callback = self.onInitialSampleComplete
                    self.onInitialSampleComplete = nil
                    callback?()
                }
                if let pending = self.pendingRefresh {
                    self.pendingRefresh = nil
                    self.sampleNow(includeConnections: pending.connections, forceAll: pending.forceAll)
                }
            }
        }
    }

    func refreshSelectedProcessConnections() {
        guard let pid = selectedPid else { return }
        let procName = processes.first(where: { $0.pid == pid })?.name ?? "PID \(pid)"
        workerQueue.async { [weak self] in
            guard let self else { return }
            let found = self.portLockScanner.scanConnections(forPid: pid, processName: procName)
            self.lastSelectedPidPortScanTime = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in
                if self.selectedPid == pid {
                    self.objectWillChange.send()
                    self.selectedProcessPorts = found
                }
            }
        }
    }

    func loadPerformanceHistory() async {
        guard !didLoadPerformanceHistory else { return }
        do {
            let stored = try await historyStore.fetchPerformance(through: Date().timeIntervalSince1970)
            guard !Task.isCancelled else { return }
            objectWillChange.send()
            performanceHistory.prepend(stored)
            didLoadPerformanceHistory = true
        } catch {
            showToast(L10n.t("性能历史读取失败", "Performance history unavailable") + " · " + error.localizedDescription)
        }
    }

    func clearHistory() async throws {
        try await historyStore.clearAll()
        objectWillChange.send()
        performanceHistory = PerformanceHistory()
        onMenuBarUpdate?()
    }

    // MARK: - Actions

    func scanFileLocks(for path: String) {
        fileLockTargetPath = path
        isScanningFileLocks = true
        fileLocksState.scanDiagnostics = nil
        workerQueue.async { [weak self] in
            guard let self else { return }
            // 每次文件占用扫描都实时采集最新进程列表，避免停留在文件占用页时遗漏新启动的进程
            let freshProcs = self.processCollector.collectProcesses(includeInspectorDetails: false)
            let scanResult = self.portLockScanner.scanFileLocks(targetPath: path, processes: freshProcs)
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
        workerQueue.async { [weak self] in
            guard let self else { return }
            // 进程页隐藏期间不会持续发布 processes，手动刷新必须重新枚举。
            let procs = self.processCollector.collectProcesses(includeInspectorDetails: false)
            let scan = self.portLockScanner.scanConnections(processes: procs)
            self.lastConnectionsScanTime = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in
                self.connectionsState.scan = scan
            }
        }
    }

    func refreshStartupItems() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            let items = self.startupManager.scanStartupItems()
            Task { @MainActor in
                self.startupItems = items
            }
        }
    }

    func plistPreview(for item: StartupItem) -> String {
        startupManager.readPlistPreview(path: item.plistPath).localizedText
    }

    func toggleStartupItem(_ item: StartupItem) {
        let targetEnabled = !item.isRunning
        workerQueue.async { [weak self] in
            guard let self else { return }
            let res = self.startupManager.setUserAgentEnabled(item: item, enabled: targetEnabled)
            let updated = self.startupManager.scanStartupItems()
            Task { @MainActor in
                self.startupItems = updated
                self.showToast(res.localizedMessage)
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
        var knownStartKeys: [Int32: UInt64] = [:]
        for proc in processes {
            knownStartKeys[proc.pid] = proc.startTimeKey
        }
        var seen: Set<Int32> = []
        var result: [ProcessCollector.ProcessIdentity] = []
        result.reserveCapacity(pids.count)
        for pid in pids where pid > 1 && seen.insert(pid).inserted {
            let key = knownStartKeys[pid] ?? ProcessCollector.processStartTimeKey(pid: pid) ?? 0
            result.append(ProcessCollector.ProcessIdentity(pid: pid, startTimeKey: key))
        }
        return result
    }

    private func scheduleGracefulQuitVerification(
        targets: [ProcessCollector.ProcessIdentity],
        scope: GracefulQuitScope,
        includeFileLocks: Bool
    ) {
        guard !targets.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.workerQueue.async { [weak self] in
                let survivors = ProcessCollector.liveSurvivors(from: targets)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let survivorPidSet = Set(survivors.map(\.pid))
                    let exitedPids = targets.map(\.pid).filter { !survivorPidSet.contains($0) }
                    self.terminationState.clear(pids: exitedPids)
                    guard !survivors.isEmpty else { return }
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
            if !force {
                scheduleGracefulQuitVerification(targets: identity, scope: .single(name: name), includeFileLocks: true)
            }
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
            Task { @MainActor [weak self] in
                defer { self?.isPrivilegedTerminationInFlight = false }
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
                        if !force {
                            self.scheduleGracefulQuitVerification(targets: identity, scope: .single(name: name), includeFileLocks: true)
                        }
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
                if !force {
                    scheduleGracefulQuitVerification(targets: directIdentities, scope: .batch, includeFileLocks: true)
                }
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
        Task { @MainActor [weak self] in
            defer { self?.isPrivilegedTerminationInFlight = false }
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
                    if !force {
                        let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                        self.scheduleGracefulQuitVerification(targets: verifyTargets, scope: .batch, includeFileLocks: true)
                    }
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
                    if !force {
                        let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                        self.scheduleGracefulQuitVerification(targets: verifyTargets, scope: .batch, includeFileLocks: true)
                    }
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
                    if !force {
                        self.scheduleGracefulQuitVerification(targets: directIdentities, scope: .batch, includeFileLocks: true)
                    }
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
                if !force {
                    scheduleGracefulQuitVerification(targets: directIdentities, scope: .tree(name: name), includeFileLocks: false)
                }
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
        Task { @MainActor [weak self] in
            defer { self?.isPrivilegedTerminationInFlight = false }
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
                    if !force {
                        let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                        self.scheduleGracefulQuitVerification(targets: verifyTargets, scope: .tree(name: name), includeFileLocks: false)
                    }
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
                    if !force {
                        let verifyTargets = stats.killedCount > 0 ? (directIdentities + deniedIdentities) : directIdentities
                        self.scheduleGracefulQuitVerification(targets: verifyTargets, scope: .tree(name: name), includeFileLocks: false)
                    }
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
                    if !force {
                        self.scheduleGracefulQuitVerification(targets: directIdentities, scope: .tree(name: name), includeFileLocks: false)
                    }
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
        workerQueue.async { [weak self] in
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
        workerQueue.async { [weak self] in
            guard let self else { return }
            // 先推进一次基线采样，确保所有当前存活进程都已登记进 seenEnergyPids
            let baseline = self.processCollector.collectProcesses(includeInspectorDetails: false)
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
                return a.memoryBytes > b.memoryBytes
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
        }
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

        roots.sort { $0.cpuPercent > $1.cpuPercent }
        var out: [ProcessTreeNode] = []
        var visited: Set<Int32> = []

        func walk(_ proc: ProcessItem, depth: Int) {
            if visited.contains(proc.pid) { return }
            visited.insert(proc.pid)
            let kids = (childrenMap[proc.pid] ?? []).sorted { $0.cpuPercent > $1.cpuPercent }
            out.append(ProcessTreeNode(process: proc, depth: min(depth, 6), hasChildren: !kids.isEmpty))
            for k in kids {
                walk(k, depth: depth + 1)
            }
        }

        for r in roots { walk(r, depth: 0) }
        return out
    }
}
