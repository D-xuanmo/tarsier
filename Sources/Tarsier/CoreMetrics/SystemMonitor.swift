import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers

enum MainNavTab: String, CaseIterable, Identifiable {
    case processes = "进程"
    case performance = "性能"
    case connections = "端口"
    case fileLocks = "文件占用"
    case history = "历史回放"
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
        case .history: return L10n.t("历史回放", "History")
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
    static let shared = SystemMonitor()

    // MARK: - Low-Frequency Sub-Stores
    // 将导航、端口、文件锁、启动项与历史回放拆分为独立 ObservableObject，
    // 避免非实时页面被每秒一次的 CPU/内存高频采样唤醒重绘。

    @MainActor
    final class NavigationState: ObservableObject {
        @Published var activeNav: MainNavTab = .processes
        @Published var activePerfTab: PerformanceSubTab = .cpu
        @Published var toastMessage: String? = nil
    }

    @MainActor
    final class ConnectionsState: ObservableObject {
        @Published var connections: [PortConnection] = []
        @Published var listenPortCount: Int = 0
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

    @MainActor
    final class HistoryState: ObservableObject {
        @Published var historySamples: [HistorySample] = []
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

    let navigation = NavigationState()
    let connectionsState = ConnectionsState()
    let fileLocksState = FileLocksState()
    let startupState = StartupState()
    let historyState = HistoryState()
    let appEnergyState = AppEnergyState()

    // Live Metrics (高频采样字段：每次 tick 合并发送一次 objectWillChange，避免逐字段重复广播)
    var cpu = CPUMetrics()
    var memory = MemoryMetrics()
    var disk = DiskMetrics()
    var network = NetworkMetrics()
    var gpu = GPUMetrics()
    var battery = BatteryMetrics()
    var thermal = ThermalMetrics()
    var isUpdatingFanControl: Bool = false

    // Ring buffers (60 points for smooth rolling charts)
    let ringCapacity = 60
    var cpuHistory: [Double] = Array(repeating: 0, count: 60)
    var cpuSysHistory: [Double] = Array(repeating: 0, count: 60)
    var pCoreHistory: [Double] = Array(repeating: 0, count: 60)
    var eCoreHistory: [Double] = Array(repeating: 0, count: 60)
    var clusterHistories: [String: [Double]] = [:]
    var coreHistories: [[Double]] = []
    var memHistory: [Double] = Array(repeating: 0, count: 60)
    var netDownHistory: [Double] = Array(repeating: 0, count: 60) // MB/s
    var netUpHistory: [Double] = Array(repeating: 0, count: 60)   // MB/s
    var diskReadHistory: [Double] = Array(repeating: 0, count: 60) // MB/s
    var diskWriteHistory: [Double] = Array(repeating: 0, count: 60) // MB/s
    var diskIOPSHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuRendererHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuTilerHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuMemoryGBHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuPowerHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuFreqHistory: [Double] = Array(repeating: 0, count: 60)
    var batteryPowerHistory: [Double] = Array(repeating: 0, count: 60)
    var fanSpeedHistory: [Double] = Array(repeating: 0, count: 60)
    var fanHistories: [[Double]] = []
    var cpuTempHistory: [Double] = Array(repeating: 0, count: 60)
    var gpuTempHistory: [Double] = Array(repeating: 0, count: 60)
    var systemPowerHistory: [Double] = Array(repeating: 0, count: 60)

    // Live Process Snapshot
    var processes: [ProcessItem] = []
    var appGroups: [AppProcessGroup] = []
    var runningAppCount: Int = 0
    var selectedProcessConnections: [PortConnection] = []
    var selectedPid: Int32? = nil {
        willSet {
            if selectedPid != newValue {
                objectWillChange.send()
            }
        }
    }

    // Convenience forwarding properties to low-frequency sub-stores
    var connections: [PortConnection] {
        get { connectionsState.connections }
        set { connectionsState.connections = newValue }
    }
    var listenPortCount: Int {
        get { connectionsState.listenPortCount }
        set { connectionsState.listenPortCount = newValue }
    }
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
    var historySamples: [HistorySample] {
        get { historyState.historySamples }
        set { historyState.historySamples = newValue }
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
    private var isPopoverShowingPorts: Bool = false

    // Collectors (accessed exclusively on workerQueue)
    private let workerQueue = DispatchQueue(label: "com.tarsier.metrics.worker", qos: .utility)
    private let iconLoaderQueue = DispatchQueue(label: "com.tarsier.icon.loader", qos: .userInitiated)
    private let cpuMemCollector = CPUAndMemoryCollector()
    private let processCollector = ProcessCollector()
    private let netDiskCollector = NetworkAndDiskCollector()
    private let sensorCollector = HardwareSensorsCollector()
    private let portLockScanner = PortAndFileLockScanner()
    private let startupManager = StartupManager()
    let historyStore = HistoryStore()

    // Cached snapshots & timestamps (accessed exclusively on workerQueue)
    nonisolated(unsafe) private var lastThermalSnap = ThermalMetrics()
    nonisolated(unsafe) private var lastDiskSnap = DiskMetrics()
    nonisolated(unsafe) private var lastGPUSnap = GPUMetrics()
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
    private var tickCounter: Int = 0
    private var isSampling: Bool = false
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

    private init() {}

    func start() {
        stop()
        // 启动时做一次完整轻扫初始化各项基础读数，不扫描全机端口/启动项/历史（按需懒加载）
        sampleNow(includeConnections: false, forceAll: true)
        scheduleTimer()
    }

    func restartTimer() {
        scheduleTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Visibility & Tab Lifecycle

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        if visible {
            let needPorts = (activeNav == .connections)
            sampleNow(includeConnections: needPorts, forceAll: true)
            refreshSelectedProcessConnections()
        }
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if !visible {
            isPopoverShowingPorts = false
        } else {
            sampleNow(includeConnections: isPopoverShowingPorts, forceAll: true)
        }
    }

    func setPopoverShowingPorts(_ showing: Bool) {
        guard isPopoverShowingPorts != showing else { return }
        isPopoverShowingPorts = showing
        if showing && isPopoverVisible {
            refreshConnectionsNow()
        }
    }

    func selectNav(_ tab: MainNavTab) {
        guard activeNav != tab else { return }
        activeNav = tab
        switch tab {
        case .processes:
            sampleNow(includeConnections: false, forceAll: true)
            refreshSelectedProcessConnections()
        case .performance:
            sampleNow(includeConnections: false, forceAll: true)
        case .connections:
            refreshConnectionsNow()
        case .startup:
            if startupItems.isEmpty { refreshStartupItems() }
        case .history:
            if historySamples.isEmpty { loadHistory(hours: 24) }
        default:
            break
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = max(0.5, AppSettings.shared.refreshInterval)
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.tickCounter += 1
                self.sampleNow(includeConnections: false, forceAll: false)
            }
        }
        // 允许系统合并定时器唤醒，降低功耗与 CPU 唤醒次数
        t.tolerance = min(0.35, interval * 0.25)
        timer = t
    }

    func sampleNow(includeConnections: Bool = false, forceAll: Bool = false) {
        guard !isSampling else { return }
        isSampling = true

        let settings = AppSettings.shared
        let rules = settings.automationRules.filter(\.isEnabled)
        let retentionDays = settings.historyRetentionDays

        let mainVisible = isMainWindowVisible
        let popVisible = isPopoverVisible
        let anyVisible = mainVisible || popVisible
        let nav = activeNav
        let perfTab = activePerfTab
        let viewingProcesses = popVisible || (mainVisible && nav == .processes)
        let viewingBatteryPerf = mainVisible && nav == .performance && perfTab == .battery
        let viewingThermalPerf = mainVisible && nav == .performance && perfTab == .thermal
        let viewingPerfOrProcs = popVisible || (mainVisible && (nav == .processes || nav == .performance))
        let viewingPorts = (mainVisible && nav == .connections) || (popVisible && isPopoverShowingPorts)
        let wantTemp = anyVisible || settings.showMenuBarTemp || settings.showMenuBarFan || forceAll
        let wantNet = anyVisible || settings.showMenuBarNetwork || forceAll
        let wantBattery = popVisible || (mainVisible && nav == .performance) || settings.showMenuBarBattery || forceAll
        let currentSelectedPid = (mainVisible && nav == .processes) ? selectedPid : nil
        let existingProcs = processes
        let existingEnergyEmpty = appEnergyState.isEmpty

        workerQueue.async { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSinceReferenceDate

            let shouldRecordHistory = (self.lastHistoryRecordTime == 0) || ((now - self.lastHistoryRecordTime) >= 10.0)
            let tempInterval: TimeInterval = viewingThermalPerf ? 0.9 : 2.0
            let shouldScanTemp = wantTemp && (forceAll || self.lastTempSampleTime == 0 || (now - self.lastTempSampleTime) >= tempInterval)
            let batteryInterval: TimeInterval = viewingBatteryPerf ? 2.0 : 5.0
            let shouldScanBattery = (wantBattery || shouldRecordHistory) && (forceAll || self.lastBatterySampleTime == 0 || (now - self.lastBatterySampleTime) >= batteryInterval)
            let shouldScanEnergy = viewingBatteryPerf && (forceAll || existingEnergyEmpty || self.lastEnergySampleTime == 0 || (now - self.lastEnergySampleTime) >= 2.0)
            let shouldScanDisk = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanGPU = viewingPerfOrProcs || shouldRecordHistory || forceAll
            let shouldScanNet = wantNet || shouldRecordHistory

            let shouldScanConnections = includeConnections || (viewingPorts && (self.lastConnectionsScanTime == 0 || (now - self.lastConnectionsScanTime) >= 3.0))
            let shouldScanRules = !rules.isEmpty && (self.lastRuleProcessScanTime == 0 || (now - self.lastRuleProcessScanTime) >= 3.0)
            let shouldScanProcesses = viewingProcesses || shouldScanEnergy || shouldScanConnections || shouldRecordHistory || shouldScanRules || forceAll

            // 1. 始终采集的轻量核心指标（CPU + 内存，< 0.1ms）
            var cpuSnap = self.cpuMemCollector.collectCPU()
            let memSnap = self.cpuMemCollector.collectMemory()

            // 2. 按需采集温度（每 2 秒，带 HID 缓存）
            if shouldScanTemp {
                self.lastThermalSnap = self.sensorCollector.collectTemperatures()
                self.lastTempSampleTime = now
            }
            cpuSnap.temperatureC = self.lastThermalSnap.cpuTemperatureC

            // 3. 按需采集网络
            let netSnap: NetworkMetrics? = shouldScanNet ? self.netDiskCollector.collectNetwork() : nil

            // 4. 按需采集磁盘（仅窗口可见或写历史时）
            var diskSnap: DiskMetrics? = nil
            if shouldScanDisk {
                var d = self.netDiskCollector.collectDisk()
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
                self.lastGPUSnap = g
                gpuSnap = g
            }

            // 6. 按需采集电池（每 5 秒）
            var batSnap: BatteryMetrics? = nil
            if shouldScanBattery {
                var b = self.sensorCollector.collectBattery()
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
                let collected = self.processCollector.collectProcesses()
                procList = collected
                if viewingProcesses || forceAll {
                    groups = Self.buildAppGroups(from: collected)
                }
                let shouldBuildEnergyList = shouldScanEnergy || forceAll || existingEnergyEmpty
                energySnap = self.updateAndBuildAppEnergy(from: collected, buildList: shouldBuildEnergyList)
                if shouldBuildEnergyList {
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
                                    ok = ProcessCollector.setEfficiencyMode(pid: p.pid, enabled: true)
                                case .lowPriority:
                                    ok = ProcessCollector.setNiceValue(pid: p.pid, nice: 15)
                                case .highPriority:
                                    ok = ProcessCollector.setNiceValue(pid: p.pid, nice: -5)
                                }
                                if ok {
                                    self.processCollector.invalidatePriorityCache(for: p.pid)
                                    self.appliedRuleKeys.insert(key)
                                    triggeredRuleIDs.append(rule.id)
                                }
                            }
                        }
                    }
                }
            }

            // 8. 仅当用户正在看端口页面或手动刷新时，才扫描全机 Socket 端口
            var conns: [PortConnection]? = nil
            if shouldScanConnections {
                let sourceProcs = procList ?? existingProcs
                conns = self.portLockScanner.scanConnections(processes: sourceProcs)
                self.lastConnectionsScanTime = now
            }

            // 9. 进程页右侧详情：仅针对当前选中的单个 PID 扫端口（开销降数百倍）
            var selectedPorts: [PortConnection]? = nil
            if let selPid = currentSelectedPid,
               (forceAll || self.lastSelectedPidPortScanTime == 0 || (now - self.lastSelectedPidPortScanTime) >= 2.0) {
                let sourceProcs = procList ?? existingProcs
                let procName = sourceProcs.first(where: { $0.pid == selPid })?.name ?? "PID \(selPid)"
                selectedPorts = self.portLockScanner.scanConnections(forPid: selPid, processName: procName)
                self.lastSelectedPidPortScanTime = now
            }

            // 10. 每 10 秒写一次本地历史记录
            if shouldRecordHistory {
                self.lastHistoryRecordTime = now
                let sourceProcs = procList ?? existingProcs
                let top = sourceProcs
                    .sorted { $0.cpuPercent > $1.cpuPercent }
                    .prefix(5)
                    .map { HistoryTopProcess(pid: $0.pid, name: $0.name, cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes) }
                let d = diskSnap ?? self.lastDiskSnap
                let g = gpuSnap ?? self.lastGPUSnap
                let b = batSnap ?? self.lastBatterySnap
                let netDown = (netSnap?.downBytesPerSec ?? 0) / 1_048_576.0
                self.historyStore.record(
                    cpu: cpuSnap.totalUsage,
                    mem: memSnap.usedPercentage,
                    diskMBs: (d.readBytesPerSec + d.writeBytesPerSec) / 1_048_576.0,
                    netDownMBs: netDown,
                    gpu: g.utilizationPercent,
                    batteryWatts: abs(b.powerWatts),
                    topProcesses: Array(top)
                )
                if self.lastPruneTime == 0 || (now - self.lastPruneTime) >= 300.0 {
                    self.lastPruneTime = now
                    self.historyStore.pruneOlderThan(days: retentionDays)
                }
            }

            Task { @MainActor in
                // 单次采样合并触发一次 objectWillChange，替代逐字段 @Published 的数十次广播
                self.objectWillChange.send()
                self.cpu = cpuSnap
                self.memory = memSnap
                self.pushRing(&self.cpuHistory, cpuSnap.totalUsage)
                self.pushRing(&self.cpuSysHistory, cpuSnap.systemUsage)
                self.pushRing(&self.pCoreHistory, cpuSnap.pCoreAverage)
                self.pushRing(&self.eCoreHistory, cpuSnap.eCoreAverage)
                for cluster in cpuSnap.clusters {
                    var history = self.clusterHistories[cluster.id] ?? Array(repeating: 0, count: self.ringCapacity)
                    self.pushRing(&history, cluster.averageUsage)
                    self.clusterHistories[cluster.id] = history
                }
                if !cpuSnap.coreUsages.isEmpty {
                    if self.coreHistories.count != cpuSnap.coreUsages.count {
                        self.coreHistories = Array(
                            repeating: Array(repeating: 0, count: self.ringCapacity),
                            count: cpuSnap.coreUsages.count
                        )
                    }
                    for idx in 0..<cpuSnap.coreUsages.count {
                        self.pushRing(&self.coreHistories[idx], cpuSnap.coreUsages[idx])
                    }
                }
                self.pushRing(&self.memHistory, memSnap.usedPercentage)

                if let netSnap {
                    self.network = netSnap
                    self.pushRing(&self.netDownHistory, netSnap.downBytesPerSec / 1_048_576.0)
                    self.pushRing(&self.netUpHistory, netSnap.upBytesPerSec / 1_048_576.0)
                }
                if let diskSnap {
                    self.disk = diskSnap
                    self.pushRing(&self.diskReadHistory, diskSnap.readBytesPerSec / 1_048_576.0)
                    self.pushRing(&self.diskWriteHistory, diskSnap.writeBytesPerSec / 1_048_576.0)
                    self.pushRing(&self.diskIOPSHistory, diskSnap.readIOPS + diskSnap.writeIOPS)
                }
                if let gpuSnap {
                    self.gpu = gpuSnap
                    self.pushRing(&self.gpuHistory, gpuSnap.utilizationPercent)
                    self.pushRing(&self.gpuRendererHistory, gpuSnap.rendererPercent)
                    self.pushRing(&self.gpuTilerHistory, gpuSnap.tilerPercent)
                    self.pushRing(&self.gpuMemoryGBHistory, Double(gpuSnap.inUseMemoryBytes) / 1_073_741_824.0)
                    self.pushRing(&self.gpuPowerHistory, gpuSnap.powerWatts ?? 0)
                    self.pushRing(&self.gpuFreqHistory, gpuSnap.frequencyMHz ?? 0)
                }
                if let batSnap {
                    self.battery = batSnap
                    self.pushRing(&self.batteryPowerHistory, abs(batSnap.powerWatts))
                }
                self.thermal = thermalSnap
                self.pushRing(&self.fanSpeedHistory, thermalSnap.maxFanRPM)
                if !thermalSnap.fans.isEmpty {
                    if self.fanHistories.count != thermalSnap.fans.count {
                        self.fanHistories = Array(
                            repeating: Array(repeating: 0, count: self.ringCapacity),
                            count: thermalSnap.fans.count
                        )
                    }
                    for idx in 0..<thermalSnap.fans.count {
                        self.pushRing(&self.fanHistories[idx], thermalSnap.fans[idx].currentRPM)
                    }
                } else if !self.fanHistories.isEmpty {
                    self.fanHistories = []
                }
                if let cpuTemp = thermalSnap.cpuTemperatureC {
                    self.pushRing(&self.cpuTempHistory, cpuTemp)
                } else {
                    self.pushRing(&self.cpuTempHistory, 0)
                }
                if let gpuTemp = thermalSnap.gpuTemperatureC {
                    self.pushRing(&self.gpuTempHistory, gpuTemp)
                } else {
                    self.pushRing(&self.gpuTempHistory, 0)
                }
                if let sysPower = thermalSnap.systemPowerWatts {
                    self.pushRing(&self.systemPowerHistory, sysPower)
                } else if let dcPower = thermalSnap.dcInPowerWatts {
                    self.pushRing(&self.systemPowerHistory, dcPower)
                } else {
                    self.pushRing(&self.systemPowerHistory, 0)
                }
                if let energySnap, (shouldScanEnergy || forceAll || existingEnergyEmpty) {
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
                    // 仅当界面可见进程视图或尚无数据时发布到 Observable，避免后台纯写历史时唤醒无关视图
                    if viewingProcesses || forceAll || self.processes.isEmpty {
                        self.processes = procList
                        if let groups {
                            self.appGroups = groups
                            self.runningAppCount = groups.reduce(0) { $0 + ($1.bundlePath != nil ? 1 : 0) }
                        }
                        if self.selectedPid == nil {
                            self.selectedPid = procList.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid
                        }
                    }
                }
                if let conns {
                    self.connections = conns
                    self.listenPortCount = conns.reduce(0) { $0 + ($1.state == "LISTEN" ? 1 : 0) }
                }
                if let selectedPorts {
                    self.selectedProcessConnections = selectedPorts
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
                self.onMenuBarUpdate?()
            }
        }
    }

    func refreshSelectedProcessConnections() {
        guard let pid = selectedPid else {
            if !selectedProcessConnections.isEmpty {
                objectWillChange.send()
                selectedProcessConnections = []
            }
            return
        }
        let procName = processes.first(where: { $0.pid == pid })?.name ?? "PID \(pid)"
        workerQueue.async { [weak self] in
            guard let self else { return }
            let found = self.portLockScanner.scanConnections(forPid: pid, processName: procName)
            self.lastSelectedPidPortScanTime = Date().timeIntervalSinceReferenceDate
            Task { @MainActor in
                if self.selectedPid == pid {
                    self.objectWillChange.send()
                    self.selectedProcessConnections = found
                }
            }
        }
    }

    func clusterHistory(for clusterId: String) -> [Double] {
        clusterHistories[clusterId] ?? Array(repeating: 0, count: ringCapacity)
    }

    private func pushRing(_ arr: inout [Double], _ val: Double) {
        if arr.count >= ringCapacity { arr.removeFirst() }
        arr.append(val)
    }

    // MARK: - Actions

    func scanFileLocks(for path: String) {
        fileLockTargetPath = path
        isScanningFileLocks = true
        fileLocksState.scanDiagnostics = nil
        workerQueue.async { [weak self] in
            guard let self else { return }
            // 每次文件占用扫描都实时采集最新进程列表，避免停留在文件占用页时遗漏新启动的进程
            let freshProcs = self.processCollector.collectProcesses()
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
        let currentProcs = processes
        workerQueue.async { [weak self] in
            guard let self else { return }
            let procs = currentProcs.isEmpty ? self.processCollector.collectProcesses() : currentProcs
            let conns = self.portLockScanner.scanConnections(processes: procs)
            self.lastConnectionsScanTime = Date().timeIntervalSinceReferenceDate
            let listenCount = conns.reduce(0) { $0 + ($1.state == "LISTEN" ? 1 : 0) }
            Task { @MainActor in
                self.connections = conns
                self.listenPortCount = listenCount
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

    func loadHistory(hours: Double) {
        workerQueue.async { [weak self] in
            guard let self else { return }
            let samples = self.historyStore.fetchSamples(lastHours: hours)
            Task { @MainActor in
                self.historySamples = samples
            }
        }
    }

    func terminateProcess(pid: Int32, name: String, force: Bool) {
        let ok = ProcessCollector.terminateProcess(pid: pid, force: force)
        if ok {
            showToast(force
                ? L10n.t("已强制结束 \(name)", "Force quit \(name)")
                : L10n.t("已请求退出 \(name)", "Requested quit for \(name)"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.sampleNow(includeConnections: true)
                if !self.fileLockTargetPath.isEmpty {
                    self.scanFileLocks(for: self.fileLockTargetPath)
                }
            }
        } else {
            showToast(L10n.t(
                "无法结束 \(name) (PID \(pid))，可能需要更高权限",
                "Failed to terminate \(name) (PID \(pid)); elevated privileges may be required"
            ))
        }
    }

    func terminateProcessTree(pid: Int32, name: String, force: Bool) {
        let count = ProcessCollector.terminateProcessTree(rootPid: pid, allProcesses: processes, force: force)
        showToast(count > 0
            ? L10n.t("已结束 \(name) 进程树（共 \(count) 个进程）", "Terminated \(name) process tree (\(count) \(count == 1 ? "process" : "processes"))")
            : L10n.t("无法结束进程树，可能需要更高权限", "Failed to terminate process tree; elevated privileges may be required"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.sampleNow(includeConnections: true)
        }
    }

    func toggleEfficiencyMode(for item: ProcessItem) {
        let target = !item.isEfficiencyMode
        let pid = item.pid
        let ok = ProcessCollector.setEfficiencyMode(pid: pid, enabled: target)
        if ok {
            showToast(target
                ? L10n.t("\(item.name) 已开启后台能效模式", "Enabled Efficiency Mode for \(item.name)")
                : L10n.t("\(item.name) 已关闭后台能效模式", "Disabled Efficiency Mode for \(item.name)"))
            workerQueue.async { [weak self] in
                self?.processCollector.invalidatePriorityCache(for: pid)
            }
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
        isUpdatingFanControl = true
        Task { @MainActor in
            let res: FanControlResult
            if let pct = preset.speedPercent {
                res = await FanControlService.setAllPercent(pct)
            } else {
                res = await FanControlService.restoreAllAuto()
            }
            self.objectWillChange.send()
            self.isUpdatingFanControl = false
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
        isUpdatingFanControl = true
        Task { @MainActor in
            let res = await FanControlService.setAllPercent(Double(clamped))
            self.objectWillChange.send()
            self.isUpdatingFanControl = false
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
        isUpdatingFanControl = true
        Task { @MainActor in
            let res = await FanControlService.setFanRPM(index: index, rpm: rpm)
            self.objectWillChange.send()
            self.isUpdatingFanControl = false
            self.handleFanControlResult(
                res,
                successMessage: L10n.t("风扇 \(index + 1) 目标转速已设为 \(rounded) RPM", "Fan \(index + 1) target set to \(rounded) RPM")
            )
        }
    }

    func restoreFanAuto(index: Int) {
        guard !isUpdatingFanControl else { return }
        objectWillChange.send()
        isUpdatingFanControl = true
        Task { @MainActor in
            let res = await FanControlService.restoreFanAuto(index: index)
            self.objectWillChange.send()
            self.isUpdatingFanControl = false
            self.handleFanControlResult(
                res,
                successMessage: L10n.t("风扇 \(index + 1) 已恢复系统自动温控", "Fan \(index + 1) restored to automatic control")
            )
        }
    }

    private func handleFanControlResult(_ result: FanControlResult, successMessage: String) {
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
        }
    }

    func resetAppEnergyStats() {
        let resetDate = Date()
        workerQueue.async { [weak self] in
            guard let self else { return }
            // 先推进一次基线采样，确保所有当前存活进程都已登记进 seenEnergyPids
            let baseline = self.processCollector.collectProcesses()
            var currentPids: Set<PidEnergyKey> = []
            currentPids.reserveCapacity(baseline.count)
            for p in baseline where !p.isSystemRestricted {
                currentPids.insert(PidEnergyKey(pid: p.pid, startTimeKey: p.startTimeKey))
            }
            self.seenEnergyPids = currentPids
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
                    seenEnergyPids.insert(pidKey)
                }
            }
        }
        seenEnergyPids = seenEnergyPids.intersection(currentPids)

        // 更新所有活跃应用的元数据与实时平滑功耗
        var livePrimaryMap: [String: ProcessItem] = [:]
        var liveRawStats: [String: (watts: Double, wakeups: Double, cpu: Double, impact: Double, pCoreRatio: Double, count: Int)] = [:]

        for (key, procs) in liveBuckets {
            let pidSet = Set(procs.map(\.pid))
            let primary = procs
                .filter(\.isMainAppProcess)
                .min(by: { $0.pid < $1.pid })
                ?? procs.filter { !pidSet.contains($0.ppid) }.min(by: { $0.pid < $1.pid })
                ?? procs.min(by: { $0.pid < $1.pid })!
            livePrimaryMap[key] = primary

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

    nonisolated private static func buildAppGroups(from list: [ProcessItem]) -> [AppProcessGroup] {
        var buckets: [String: [ProcessItem]] = [:]
        for p in list {
            let key = p.bundlePath ?? "proc::\(p.appName)"
            buckets[key, default: []].append(p)
        }
        return buckets.map { key, procs in
            let pidSet = Set(procs.map(\.pid))
            // 稳定选择宿主主进程（不再按 CPU 最高子进程随机跳动）
            let primary = procs
                .filter(\.isMainAppProcess)
                .min(by: { $0.pid < $1.pid })
                ?? procs.filter { !pidSet.contains($0.ppid) }.min(by: { $0.pid < $1.pid })
                ?? procs.min(by: { $0.pid < $1.pid })!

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
