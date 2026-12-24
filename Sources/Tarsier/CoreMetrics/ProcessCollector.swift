import Foundation
import Darwin
import AppKit

final class ProcessCollector {
    private struct PrevSample {
        let startSec: Int
        let startUsec: Int32
        let cpuTimeNs: UInt64
        let diskRead: UInt64
        let diskWrite: UInt64
        let totalEnergyNj: UInt64
        let interruptWakeups: UInt64
        let timestamp: TimeInterval
    }

    private struct StaticMeta {
        let startSec: Int
        let startUsec: Int32
        let name: String
        let execPath: String
        let bundlePath: String?
        let appName: String
        let architecture: ProcessArchitecture
        let user: String
        let isMainAppProcess: Bool

        func matches(_ process: kinfo_proc) -> Bool {
            let start = process.kp_proc.p_starttime
            return startSec == start.tv_sec && startUsec == start.tv_usec
        }
    }

    struct RunningAppInfo: Sendable {
        let architecture: ProcessArchitecture
        let bundlePath: String?
        let name: String?
        let isDirectOuter: Bool

        init(_ app: NSRunningApplication) {
            architecture = app.executableArchitecture == NSBundleExecutableArchitectureX86_64 ? .rosetta : .apple
            let rawPath = app.bundleURL?.path
            bundlePath = rawPath.map { ProcessCollector.outermostAppBundlePath(from: $0) ?? $0 }
            isDirectOuter = rawPath != nil && rawPath == bundlePath
            name = app.localizedName ?? bundlePath.map(ProcessCollector.appName(fromBundlePath:))
        }

        init(architecture: ProcessArchitecture, bundlePath: String?, name: String?, isDirectOuter: Bool) {
            self.architecture = architecture
            self.bundlePath = bundlePath
            self.name = name
            self.isDirectOuter = isDirectOuter
        }
    }

    private let runningAppsProvider: @Sendable () -> [Int32: RunningAppInfo]
    private var prevSamples: [Int32: PrevSample] = [:]
    private var metaCache: [Int32: StaticMeta] = [:]
    private var uidNameCache: [UInt32: String] = [:]
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    final class RunningApplicationCache: @unchecked Sendable {
        static let shared = RunningApplicationCache()

        private let lock = NSLock()
        private let bootstrap: @Sendable () -> [Int32: RunningAppInfo]
        private let registerWorkspaceObservers: Bool
        private var didBootstrap = false
        private var appsByPid: [Int32: RunningAppInfo] = [:]
        private var observers: [NSObjectProtocol] = []

        init(
            bootstrap: @escaping @Sendable () -> [Int32: RunningAppInfo] = { ProcessCollector.fetchAllRunningApps() },
            registerWorkspaceObservers: Bool = true
        ) {
            self.bootstrap = bootstrap
            self.registerWorkspaceObservers = registerWorkspaceObservers
        }

        deinit {
            let center = NSWorkspace.shared.notificationCenter
            for observer in observers {
                center.removeObserver(observer)
            }
        }

        func snapshot() -> [Int32: RunningAppInfo] {
            lock.lock()
            if didBootstrap {
                let current = appsByPid
                lock.unlock()
                return current
            }
            lock.unlock()

            let initial = bootstrap()
            var shouldRegister = false

            lock.lock()
            if !didBootstrap {
                appsByPid = initial.merging(appsByPid) { _, eventEntry in eventEntry }
                didBootstrap = true
                shouldRegister = registerWorkspaceObservers
            }
            let current = appsByPid
            lock.unlock()

            if shouldRegister {
                let center = NSWorkspace.shared.notificationCenter
                let launchObserver = center.addObserver(
                    forName: NSWorkspace.didLaunchApplicationNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] notification in
                    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    self?.recordLaunch(pid: app.processIdentifier, info: RunningAppInfo(app))
                }
                let terminateObserver = center.addObserver(
                    forName: NSWorkspace.didTerminateApplicationNotification,
                    object: nil,
                    queue: nil
                ) { [weak self] notification in
                    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    self?.recordTermination(pid: app.processIdentifier)
                }
                lock.lock()
                observers.append(contentsOf: [launchObserver, terminateObserver])
                lock.unlock()
            }
            return current
        }

        func recordLaunch(pid: Int32, info: RunningAppInfo) {
            guard pid > 0 else { return }
            lock.lock()
            appsByPid[pid] = info
            lock.unlock()
        }

        func recordTermination(pid: Int32) {
            lock.lock()
            appsByPid.removeValue(forKey: pid)
            lock.unlock()
        }
    }

    init(runningAppsProvider: @escaping @Sendable () -> [Int32: RunningAppInfo] = { ProcessCollector.defaultRunningApps() }) {
        self.runningAppsProvider = runningAppsProvider
    }

    private static func fetchAllRunningApps() -> [Int32: RunningAppInfo] {
        var result: [Int32: RunningAppInfo] = [:]
        let apps = NSWorkspace.shared.runningApplications
        result.reserveCapacity(apps.count)
        for app in apps {
            result[app.processIdentifier] = RunningAppInfo(app)
        }
        return result
    }

    private static func defaultRunningApps() -> [Int32: RunningAppInfo] {
        RunningApplicationCache.shared.snapshot()
    }

    private static func listKernelProcesses() -> ([kinfo_proc], Int) {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        let stride = MemoryLayout<kinfo_proc>.stride
        for attempt in 0..<4 {
            var bufSize: Int = 0
            guard sysctl(&mib, 3, nil, &bufSize, nil, 0) == 0, bufSize > 0 else { return ([], 0) }
            let capacity = (bufSize / stride) + (128 << attempt)
            var kprocs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var actualSize = capacity * stride
            errno = 0
            if sysctl(&mib, 3, &kprocs, &actualSize, nil, 0) == 0 {
                guard actualSize > 0 else { return ([], 0) }
                return (kprocs, actualSize / stride)
            }
            if errno != ENOMEM { return ([], 0) }
        }
        return ([], 0)
    }

    /// 轻量枚举全机存活进程 PID 与名称，供端口扫描脱离完整 rusage/能耗采集运行。
    static func listProcessTargets(
        knownNames: [Int32: (startTimeKey: UInt64, name: String)] = [:]
    ) -> [(pid: Int32, name: String)] {
        let (kprocs, procCount) = Self.listKernelProcesses()
        guard procCount > 0 else { return [] }

        var targets: [(pid: Int32, name: String)] = []
        targets.reserveCapacity(procCount)

        let pathBufferSize = Int(MAXPATHLEN) * 4
        var pathBuffer: [CChar]? = nil

        for kp in kprocs.prefix(procCount) {
            let pid = kp.kp_proc.p_pid
            if pid <= 0 { continue }

            let startKey = Self.startTimeKey(sec: kp.kp_proc.p_starttime.tv_sec, usec: kp.kp_proc.p_starttime.tv_usec)
            if let known = knownNames[pid], known.startTimeKey == startKey {
                targets.append((pid: pid, name: known.name))
                continue
            }

            if pathBuffer == nil {
                pathBuffer = [CChar](repeating: 0, count: pathBufferSize)
            }
            var resolvedName: String? = nil
            let pathLen = pathBuffer!.withUnsafeMutableBufferPointer { buf in
                proc_pidpath(pid, buf.baseAddress, UInt32(pathBufferSize))
            }
            if pathLen > 0, let buf = pathBuffer {
                let execPath = String(cString: buf)
                if let slashIdx = execPath.lastIndex(of: "/") {
                    let tail = String(execPath[execPath.index(after: slashIdx)...])
                    if !tail.isEmpty {
                        resolvedName = tail
                    }
                } else if !execPath.isEmpty {
                    resolvedName = execPath
                }
            }

            let name = resolvedName ?? Self.extractCString(from: kp.kp_proc.p_comm) ?? "PID \(pid)"
            targets.append((pid: pid, name: name))
        }
        return targets
    }

    static func nanoseconds(_ ticks: UInt64) -> UInt64 {
        ticks * UInt64(timebase.numer) / max(1, UInt64(timebase.denom))
    }

    func collectProcesses(includeInspectorDetails: Bool = true) -> [ProcessItem] {
        // 使用 sysctl(KERN_PROC_ALL) 一次性获取全机全部进程（含系统/root 进程、启动时间、Rosetta 标志），
        // 避免 proc_listallpids 误把返回个数当字节数导致丢失大量进程的问题，并在 ENOMEM 时动态扩容重试。
        let (kprocs, procCount) = Self.listKernelProcesses()
        guard procCount > 0 else { return [] }

        var nextSamples: [Int32: PrevSample] = [:]
        nextSamples.reserveCapacity(procCount)
        var nextMetaCache: [Int32: StaticMeta] = [:]
        nextMetaCache.reserveCapacity(procCount)
        var results: [ProcessItem] = []
        results.reserveCapacity(procCount)

        // 若存在未缓存或启动时间变化的新进程，最多向 LaunchServices 批量查询一次 runningApplications，
        // 避免在进程频繁创建/销毁时逐 PID 同步 IPC 造成采集卡死。
        // 先收集宿主名称，以便排在宿主前面的 Helper 也能使用同一个本地化名称。
        var localizedNameByBundlePath: [String: String] = [:]
        var hasUncachedProcess = metaCache.isEmpty
        if !metaCache.isEmpty {
            for process in kprocs.prefix(procCount) {
                let pid = process.kp_proc.p_pid
                if let cached = metaCache[pid], cached.matches(process) {
                    if cached.isMainAppProcess, let bundle = cached.bundlePath {
                        localizedNameByBundlePath[bundle] = cached.appName
                    }
                } else if pid > 0 {
                    hasUncachedProcess = true
                }
            }
        }
        let runningAppByPid = hasUncachedProcess ? runningAppsProvider() : [:]
        for info in runningAppByPid.values where info.isDirectOuter {
            if let bundle = info.bundlePath, let name = info.name {
                localizedNameByBundlePath[bundle] = name
            }
        }

        let pathBufferSize = Int(MAXPATHLEN) * 4 // PROC_PIDPATHINFO_MAXSIZE = 4096
        var pathBuffer: [CChar]? = nil
        let taskAllSize = Int32(MemoryLayout<proc_taskallinfo>.stride)

        for i in 0..<procCount {
            let kp = kprocs[i]
            let pid = kp.kp_proc.p_pid
            if pid <= 0 { continue }

            let startSec = kp.kp_proc.p_starttime.tv_sec
            let startUsec = kp.kp_proc.p_starttime.tv_usec
            let uid = kp.kp_eproc.e_ucred.cr_uid
            let ppid = kp.kp_eproc.e_ppid
            let kpNice = Int32(kp.kp_proc.p_nice)
            let isRosettaFlag = (kp.kp_proc.p_flag & 0x00020000) != 0

            var rusage = rusage_info_v6()
            let rusageRet = Self.readUsage(pid: pid, into: &rusage)

            let cached = metaCache[pid].flatMap { $0.matches(kp) ? $0 : nil }
            // 历史和耗电统计只用 rusage。新进程、物理内存缺失或权限受限时仍取 task 信息。
            let needTask = includeInspectorDetails || cached == nil || rusageRet != 0 || rusage.ri_phys_footprint == 0
            var taskAll = proc_taskallinfo()
            let hasTaskAll = needTask && proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, taskAllSize) == taskAllSize
            let sampleTime = Date().timeIntervalSinceReferenceDate

            // 静态元数据按 (pid, startTime) 缓存，避免每秒重复 proc_pidpath / 字符串解析
            let meta: StaticMeta
            if let cached {
                meta = cached
            } else {
                if pathBuffer == nil {
                    pathBuffer = [CChar](repeating: 0, count: pathBufferSize)
                }
                var execPath = ""
                let pathLen = pathBuffer!.withUnsafeMutableBufferPointer { buf in
                    proc_pidpath(pid, buf.baseAddress, UInt32(pathBufferSize))
                }
                if pathLen > 0, let buf = pathBuffer {
                    execPath = String(cString: buf)
                }

                // 进程名优先取完整可执行文件名（避免 pbi_name 32 字节 / p_comm 16 字节截断）
                let fallbackComm = (hasTaskAll ? Self.extractCString(from: taskAll.pbsd.pbi_name) : nil)
                    ?? Self.extractCString(from: kp.kp_proc.p_comm)
                    ?? "PID \(pid)"
                let execBasename: String?
                if !execPath.isEmpty, let slashIdx = execPath.lastIndex(of: "/") {
                    let tail = String(execPath[execPath.index(after: slashIdx)...])
                    execBasename = tail.isEmpty ? nil : tail
                } else {
                    execBasename = nil
                }

                // 统一按最外层 .app 归组（避免 Chrome Helper.app / Electron Helper.app 被拆成独立应用）
                let outerFromExec = Self.outermostAppBundlePath(from: execPath)
                let runningInfo = runningAppByPid[pid]
                let bundlePath = outerFromExec ?? runningInfo?.bundlePath

                let isMainApp: Bool
                if let bundle = bundlePath {
                    if runningInfo?.isDirectOuter == true {
                        isMainApp = true
                    } else {
                        let expectedPrefix = bundle + "/Contents/MacOS/"
                        isMainApp = execPath.hasPrefix(expectedPrefix)
                    }
                } else {
                    isMainApp = false
                }

                let appName: String
                if let bundle = bundlePath {
                    appName = localizedNameByBundlePath[bundle] ?? Self.appName(fromBundlePath: bundle)
                } else {
                    appName = execBasename ?? fallbackComm
                }

                let displayName: String
                if isMainApp, let loc = runningInfo?.name, !loc.isEmpty {
                    displayName = loc
                } else {
                    displayName = execBasename ?? fallbackComm
                }

                let arch: ProcessArchitecture
                if let known = runningInfo?.architecture {
                    arch = known
                } else {
                    arch = isRosettaFlag ? .rosetta : .apple
                }

                let userName = resolveUserName(uid: uid)
                meta = StaticMeta(
                    startSec: startSec,
                    startUsec: startUsec,
                    name: displayName,
                    execPath: execPath.isEmpty ? displayName : execPath,
                    bundlePath: bundlePath,
                    appName: appName,
                    architecture: arch,
                    user: userName,
                    isMainAppProcess: isMainApp
                )
            }
            nextMetaCache[pid] = meta

            let isRestricted = !hasTaskAll && (rusageRet != 0)
            let memBytes: UInt64
            let diskRead: UInt64
            let diskWrite: UInt64
            let cpuTimeNs: UInt64
            let totalEnergyNj: UInt64
            let pCoreEnergyNj: UInt64
            let interruptWakeups: UInt64

            if rusageRet == 0 {
                let fallbackRes = hasTaskAll ? taskAll.ptinfo.pti_resident_size : 0
                memBytes = rusage.ri_phys_footprint > 0 ? rusage.ri_phys_footprint : fallbackRes
                diskRead = rusage.ri_diskio_bytesread
                diskWrite = rusage.ri_diskio_byteswritten
                let rawMach = rusage.ri_user_time + rusage.ri_system_time
                cpuTimeNs = Self.nanoseconds(rawMach)
                totalEnergyNj = rusage.ri_energy_nj &+ rusage.ri_billed_energy
                pCoreEnergyNj = rusage.ri_penergy_nj
                interruptWakeups = rusage.ri_interrupt_wkups
            } else if hasTaskAll {
                memBytes = taskAll.ptinfo.pti_resident_size
                diskRead = 0
                diskWrite = 0
                let rawMach = taskAll.ptinfo.pti_total_user + taskAll.ptinfo.pti_total_system
                cpuTimeNs = Self.nanoseconds(rawMach)
                totalEnergyNj = 0
                pCoreEnergyNj = 0
                interruptWakeups = 0
            } else {
                memBytes = 0
                diskRead = 0
                diskWrite = 0
                cpuTimeNs = 0
                totalEnergyNj = 0
                pCoreEnergyNj = 0
                interruptWakeups = 0
            }

            var cpuPct = 0.0
            var diskReadRate = 0.0
            var diskWriteRate = 0.0
            var energyPowerWatts = 0.0
            var energyDeltaNj: UInt64 = 0
            var wakeupsPerSec = 0.0
            if !isRestricted {
                if let prev = prevSamples[pid], prev.startSec == startSec && prev.startUsec == startUsec {
                    let dt = max(0.1, sampleTime - prev.timestamp)
                    if cpuTimeNs >= prev.cpuTimeNs {
                        let deltaNs = Double(cpuTimeNs - prev.cpuTimeNs)
                        cpuPct = (deltaNs / (dt * 1_000_000_000.0)) * 100.0
                    }
                    if diskRead >= prev.diskRead {
                        diskReadRate = Double(diskRead - prev.diskRead) / dt
                    }
                    if diskWrite >= prev.diskWrite {
                        diskWriteRate = Double(diskWrite - prev.diskWrite) / dt
                    }
                    if totalEnergyNj >= prev.totalEnergyNj {
                        energyDeltaNj = totalEnergyNj - prev.totalEnergyNj
                        energyPowerWatts = Double(energyDeltaNj) / (dt * 1_000_000_000.0)
                    }
                    if interruptWakeups >= prev.interruptWakeups {
                        wakeupsPerSec = Double(interruptWakeups - prev.interruptWakeups) / dt
                    }
                }
                nextSamples[pid] = PrevSample(
                    startSec: startSec,
                    startUsec: startUsec,
                    cpuTimeNs: cpuTimeNs,
                    diskRead: diskRead,
                    diskWrite: diskWrite,
                    totalEnergyNj: totalEnergyNj,
                    interruptWakeups: interruptWakeups,
                    timestamp: sampleTime
                )
            }

            let nice = hasTaskAll ? taskAll.pbsd.pbi_nice : kpNice
            // 只标记外部施加的后台策略。Nice 和进程自己的后台策略均独立。
            let isEfficiency = hasTaskAll && taskAll.pbsd.pbi_flags & UInt32(PROC_FLAG_EXT_DARWINBG) != 0
            let times = rusageRet == 0 ? ProcessCPUTimes(
                total: Double(cpuTimeNs) / 1e9,
                performance: Double(Self.nanoseconds(rusage.ri_user_ptime + rusage.ri_system_ptime)) / 1e9
            ) : nil

            // 直接复用 taskAll.pbsd.pbi_nfiles（准确且零额外锁表开销）
            let handleCount: Int32 = hasTaskAll ? Int32(max(0, taskAll.pbsd.pbi_nfiles)) : 0
            let threadCount: Int32 = hasTaskAll ? taskAll.ptinfo.pti_threadnum : 0

            let startTimeKey = Self.startTimeKey(sec: startSec, usec: startUsec)

            results.append(ProcessItem(
                pid: pid,
                ppid: ppid,
                uid: uid,
                user: meta.user,
                name: meta.name,
                appName: meta.appName,
                bundlePath: meta.bundlePath,
                executablePath: meta.execPath,
                cpuPercent: cpuPct,
                memoryBytes: memBytes,
                diskReadBytesPerSec: diskReadRate,
                diskWriteBytesPerSec: diskWriteRate,
                totalDiskReadBytes: diskRead,
                totalDiskWriteBytes: diskWrite,
                architecture: meta.architecture,
                isEfficiencyMode: isEfficiency,
                cpuTimes: times,
                niceValue: nice,
                threadCount: threadCount,
                handleCount: handleCount,
                isMainAppProcess: meta.isMainAppProcess,
                isSystemRestricted: isRestricted,
                startTimeKey: startTimeKey,
                energyPowerWatts: energyPowerWatts,
                energyDeltaNanojoules: energyDeltaNj,
                cumulativeEnergyNanojoules: totalEnergyNj,
                pCoreEnergyNanojoules: pCoreEnergyNj,
                wakeupsPerSec: wakeupsPerSec
            ))
        }

        prevSamples = nextSamples
        metaCache = nextMetaCache
        return results
    }

    // MARK: - Process Controls

    enum DirectTerminationOutcome: Sendable, Equatable {
        case succeeded
        case permissionDenied
        case notFound
        case failed(Int32)
    }

    struct ProcessIdentity: Sendable, Equatable {
        let pid: Int32
        let startTimeKey: UInt64
        let name: String
        let executablePath: String

        init(pid: Int32, startTimeKey: UInt64, name: String = "", executablePath: String = "") {
            self.pid = pid
            self.startTimeKey = startTimeKey
            self.name = name
            self.executablePath = executablePath
        }
    }

    struct RespawnedProcessMatch: Sendable, Equatable {
        let previousPid: Int32
        let newPid: Int32
        let newPpid: Int32
        let newStartTimeKey: UInt64
        let name: String
        let executablePath: String
    }

    /// 检测刚结束的目标进程是否被 `launchd` 或看门狗以新 PID 重新拉起。
    /// 通过 `baselinePids`（发起结束时已存在的全部 PID 集合）过滤掉原本就并存的同路径多实例（如浏览器 Helper），避免误报。
    static func detectRespawnedProcesses(
        exitedTargets: [ProcessIdentity],
        baselinePids: Set<Int32>,
        currentProcesses: [ProcessItem]
    ) -> [RespawnedProcessMatch] {
        guard !exitedTargets.isEmpty, !currentProcesses.isEmpty else { return [] }

        var newProcsByExec: [String: [ProcessItem]] = [:]
        var newProcsByNameLaunchd: [String: [ProcessItem]] = [:]

        for proc in currentProcesses where proc.pid > 1 {
            // 仅考虑发起结束操作之后新出现的 PID（或 PID 被复用但 startTimeKey 变化）
            let isNewPid = !baselinePids.contains(proc.pid)
            let exec = StartupManager.normalizedPath(proc.executablePath)
            if isNewPid {
                if !exec.isEmpty && !StartupManager.isGenericExecutable(exec) {
                    newProcsByExec[exec, default: []].append(proc)
                }
                if proc.ppid == 1 && !proc.name.isEmpty {
                    newProcsByNameLaunchd[proc.name, default: []].append(proc)
                }
            }
        }

        var matches: [RespawnedProcessMatch] = []
        var matchedNewPids: Set<Int32> = []

        for target in exitedTargets {
            let targetExec = StartupManager.normalizedPath(target.executablePath)
            var candidate: ProcessItem?

            if !targetExec.isEmpty && !StartupManager.isGenericExecutable(targetExec),
               let byExec = newProcsByExec[targetExec] {
                let available = byExec.filter { !matchedNewPids.contains($0.pid) }
                candidate = available.first(where: { $0.ppid == 1 }) ?? available.first
            }

            if candidate == nil && !target.name.isEmpty,
               let byName = newProcsByNameLaunchd[target.name] {
                candidate = byName.first(where: { !matchedNewPids.contains($0.pid) })
            }

            // 兼容极端情况：原 PID 被立即复用（startTimeKey 变化且同路径）
            if candidate == nil && target.startTimeKey != 0 && !targetExec.isEmpty && !StartupManager.isGenericExecutable(targetExec) {
                candidate = currentProcesses.first(where: { proc in
                    proc.pid == target.pid
                        && proc.startTimeKey != 0
                        && proc.startTimeKey != target.startTimeKey
                        && !matchedNewPids.contains(proc.pid)
                        && StartupManager.normalizedPath(proc.executablePath) == targetExec
                })
            }

            if let respawned = candidate {
                matchedNewPids.insert(respawned.pid)
                matches.append(RespawnedProcessMatch(
                    previousPid: target.pid,
                    newPid: respawned.pid,
                    newPpid: respawned.ppid,
                    newStartTimeKey: respawned.startTimeKey,
                    name: respawned.name.isEmpty ? target.name : respawned.name,
                    executablePath: respawned.executablePath.isEmpty ? target.executablePath : respawned.executablePath
                ))
            }
        }

        return matches
    }

    struct BatchDirectTerminationResult: Sendable, Equatable {
        let killedCount: Int
        let signaledPids: [Int32]
        let permissionDeniedPids: [Int32]
        let notFoundCount: Int
        let failedCount: Int
    }

    /// 轻量无状态采集：仅针对 `baselinePids` 之外新出现的进程（或 PID 复用且启动时间变化的进程）读取可执行文件路径，
    /// 不干扰 `ProcessCollector` 的 CPU 差分采样缓存。
    static func detectRespawnedProcessesLive(
        exitedTargets: [ProcessIdentity],
        baselinePids: Set<Int32>
    ) -> [RespawnedProcessMatch] {
        guard !exitedTargets.isEmpty else { return [] }
        let (kprocs, procCount) = Self.listKernelProcesses()
        guard procCount > 0 else { return [] }

        let exitedStartKeysByPid: [Int32: UInt64] = Dictionary(
            uniqueKeysWithValues: exitedTargets.map { ($0.pid, $0.startTimeKey) }
        )
        let pathBufferSize = Int(MAXPATHLEN) * 4
        var pathBuffer = [CChar](repeating: 0, count: pathBufferSize)
        var candidates: [ProcessItem] = []

        for idx in 0..<procCount {
            let kp = kprocs[idx]
            let pid = kp.kp_proc.p_pid
            guard pid > 1, kp.kp_proc.p_stat != Int8(SZOMB) else { continue }
            let start = kp.kp_proc.p_starttime
            let key = startTimeKey(sec: start.tv_sec, usec: start.tv_usec)

            let isNewPid = !baselinePids.contains(pid)
            let isReusedPid: Bool = {
                guard let oldKey = exitedStartKeysByPid[pid], oldKey != 0, key != 0 else { return false }
                return oldKey != key
            }()
            guard isNewPid || isReusedPid else { continue }

            let execPath: String = pathBuffer.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return "" }
                let len = proc_pidpath(pid, base, UInt32(pathBufferSize))
                guard len > 0 else { return "" }
                return String(cString: base)
            }
            var comm = kp.kp_proc.p_comm
            let commSize = MemoryLayout.size(ofValue: comm)
            let rawName = withUnsafePointer(to: &comm) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: commSize) {
                    String(cString: $0)
                }
            }
            let name = execPath.isEmpty ? rawName : URL(fileURLWithPath: execPath).lastPathComponent
            let ppid = kp.kp_eproc.e_ppid
            let uid = kp.kp_eproc.e_ucred.cr_uid

            candidates.append(ProcessItem(
                pid: pid,
                ppid: ppid,
                uid: uid,
                user: uid == 0 ? "root" : "",
                name: name,
                appName: name,
                bundlePath: StartupManager.enclosingAppBundlePath(for: execPath),
                executablePath: execPath,
                cpuPercent: 0,
                memoryBytes: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                architecture: .apple,
                isEfficiencyMode: false,
                niceValue: 0,
                threadCount: 0,
                handleCount: 0,
                startTimeKey: key
            ))
        }

        return detectRespawnedProcesses(
            exitedTargets: exitedTargets,
            baselinePids: baselinePids,
            currentProcesses: candidates
        )
    }

    static func startTimeKey(sec: Int, usec: Int32) -> UInt64 {
        (UInt64(bitPattern: Int64(sec)) << 20) ^ UInt64(max(0, usec))
    }

    /// 通过 sysctl(KERN_PROC_PID) 查询进程是否仍存活（排除僵尸态 SZOMB）并返回启动时间键，
    /// 适用于所有用户进程（含 root），用于优雅退出后的存活核验并防止 PID 复用误判。
    static func processStartTimeKey(pid: Int32) -> UInt64? {
        guard pid > 1 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.stride,
              kp.kp_proc.p_pid == pid,
              kp.kp_proc.p_stat != Int8(SZOMB) else {
            return nil
        }
        let start = kp.kp_proc.p_starttime
        return startTimeKey(sec: start.tv_sec, usec: start.tv_usec)
    }

    static func isProcessAlive(pid: Int32, expectedStartTimeKey: UInt64? = nil) -> Bool {
        guard let currentKey = processStartTimeKey(pid: pid) else { return false }
        if let expected = expectedStartTimeKey, expected != 0 {
            return currentKey == expected
        }
        return true
    }

    static func liveSurvivors(from targets: [ProcessIdentity]) -> [ProcessIdentity] {
        var result: [ProcessIdentity] = []
        var seen: Set<Int32> = []
        for target in targets where seen.insert(target.pid).inserted {
            guard let currentKey = processStartTimeKey(pid: target.pid) else { continue }
            if target.startTimeKey == 0 || currentKey == target.startTimeKey {
                result.append(ProcessIdentity(pid: target.pid, startTimeKey: currentKey))
            }
        }
        return result
    }

    struct PrivilegedTerminationStats: Sendable, Equatable {
        let killedCount: Int
        let deniedCount: Int
        let missingCount: Int
    }

    enum PrivilegedTerminationResult: Sendable, Equatable {
        case completed(PrivilegedTerminationStats)
        case cancelled
        case failure(String)
    }

    static func sendSignal(pid: Int32, force: Bool) -> DirectTerminationOutcome {
        // 严格拒绝 pid <= 1（0 会波及整个进程组，-1 会波及全部进程，1 为 launchd）
        guard pid > 1 else { return .failed(EINVAL) }
        let sig = force ? SIGKILL : SIGTERM
        if kill(pid, sig) == 0 {
            return .succeeded
        }
        let err = errno
        switch err {
        case EPERM:
            return .permissionDenied
        case ESRCH:
            return .notFound
        default:
            return .failed(err)
        }
    }

    static func terminateProcess(pid: Int32, force: Bool) -> Bool {
        sendSignal(pid: pid, force: force) == .succeeded
    }

    static func collectProcessTreePids(rootPid: Int32, allProcesses: [ProcessItem]) -> [Int32] {
        guard rootPid > 1 else { return [] }
        var childrenMap: [Int32: [Int32]] = [:]
        for p in allProcesses {
            childrenMap[p.ppid, default: []].append(p.pid)
        }
        var toKill: [Int32] = []
        var stack: [Int32] = [rootPid]
        var visited: Set<Int32> = []
        while let cur = stack.popLast() {
            if visited.contains(cur) { continue }
            visited.insert(cur)
            if cur > 1 {
                toKill.append(cur)
            }
            for child in childrenMap[cur] ?? [] {
                stack.append(child)
            }
        }
        // 先杀子进程再杀父进程
        return Array(toKill.reversed())
    }

    static func terminateProcessesDirectly(pids: [Int32], force: Bool) -> BatchDirectTerminationResult {
        var killed = 0
        var signaled: [Int32] = []
        var denied: [Int32] = []
        var notFound = 0
        var failed = 0
        var seen: Set<Int32> = []

        for pid in pids {
            guard seen.insert(pid).inserted else { continue }
            switch sendSignal(pid: pid, force: force) {
            case .succeeded:
                killed += 1
                signaled.append(pid)
            case .permissionDenied:
                denied.append(pid)
            case .notFound:
                notFound += 1
            case .failed:
                failed += 1
            }
        }

        return BatchDirectTerminationResult(
            killedCount: killed,
            signaledPids: signaled,
            permissionDeniedPids: denied,
            notFoundCount: notFound,
            failedCount: failed
        )
    }

    static func terminateProcessTreeDetailed(
        rootPid: Int32,
        allProcesses: [ProcessItem],
        force: Bool
    ) -> BatchDirectTerminationResult {
        let pids = collectProcessTreePids(rootPid: rootPid, allProcesses: allProcesses)
        guard !pids.isEmpty else {
            return BatchDirectTerminationResult(killedCount: 0, signaledPids: [], permissionDeniedPids: [], notFoundCount: 0, failedCount: 1)
        }
        return terminateProcessesDirectly(pids: pids, force: force)
    }

    static func terminateProcessTree(rootPid: Int32, allProcesses: [ProcessItem], force: Bool) -> Int {
        terminateProcessTreeDetailed(rootPid: rootPid, allProcesses: allProcesses, force: force).killedCount
    }

    static func sanitizedPrivilegedPids(_ pids: [Int32]) -> [Int32] {
        var seen: Set<Int32> = []
        var result: [Int32] = []
        result.reserveCapacity(pids.count)
        for pid in pids where pid > 1 {
            if seen.insert(pid).inserted {
                result.append(pid)
            }
        }
        return result
    }

    static func buildPrivilegedKillShellCommand(pids: [Int32], force: Bool) -> String? {
        let validPids = sanitizedPrivilegedPids(pids)
        guard !validPids.isEmpty else { return nil }
        let signalFlag = force ? "-KILL" : "-TERM"
        let pidList = validPids.map(String.init).joined(separator: " ")
        return "killed=0; denied=0; missing=0; for p in \(pidList); do err=$(LC_ALL=C /bin/kill \(signalFlag) \"$p\" 2>&1); rc=$?; if [ \"$rc\" -eq 0 ]; then killed=$((killed + 1)); else case \"$err\" in *\"No such process\"*|*\"no such process\"*) missing=$((missing + 1)) ;; *) denied=$((denied + 1)) ;; esac; fi; done; echo \"KILLED=$killed DENIED=$denied MISSING=$missing\""
    }

    static func escapeAppleScript(_ str: String) -> String {
        str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    static func buildPrivilegedKillAppleScript(shellCommand: String, prompt: String) -> String {
        "do shell script \"\(escapeAppleScript(shellCommand))\" with prompt \"\(escapeAppleScript(prompt))\" with administrator privileges"
    }

    static func parsePrivilegedKillOutput(_ output: String) -> PrivilegedTerminationStats? {
        var killed: Int?
        var denied: Int?
        var missing: Int?
        for token in output.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            if token.hasPrefix("KILLED="), let value = Int(token.dropFirst("KILLED=".count)), value >= 0 {
                killed = value
            } else if token.hasPrefix("DENIED="), let value = Int(token.dropFirst("DENIED=".count)), value >= 0 {
                denied = value
            } else if token.hasPrefix("MISSING="), let value = Int(token.dropFirst("MISSING=".count)), value >= 0 {
                missing = value
            }
        }
        guard let killed, let denied, let missing else { return nil }
        return PrivilegedTerminationStats(killedCount: killed, deniedCount: denied, missingCount: missing)
    }

    static func terminateProcessesPrivileged(
        pids: [Int32],
        force: Bool,
        prompt: String
    ) async -> PrivilegedTerminationResult {
        guard let shellCmd = buildPrivilegedKillShellCommand(pids: pids, force: force) else {
            return .failure("No valid target PIDs")
        }
        let appleScript = buildPrivilegedKillAppleScript(shellCommand: shellCmd, prompt: prompt)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runPrivilegedKillAppleScriptSync(appleScript)
                continuation.resume(returning: result)
            }
        }
    }

    static func isAppleScriptUserCancelledError(_ errText: String) -> Bool {
        errText.contains("(-128)")
            || errText.localizedCaseInsensitiveContains("User canceled")
            || errText.contains("用户已取消")
    }

    private static func runPrivilegedKillAppleScriptSync(
        _ appleScript: String,
        timeoutSeconds: TimeInterval = 120
    ) -> PrivilegedTerminationResult {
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

        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
            return .failure("Authorization timed out")
        }
        group.wait()

        if proc.terminationStatus == 0 {
            let outText = String(data: outData, encoding: .utf8) ?? ""
            if let stats = parsePrivilegedKillOutput(outText) {
                return .completed(stats)
            }
            return .failure("Unexpected privileged termination output")
        }

        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isAppleScriptUserCancelledError(errText) {
            return .cancelled
        }
        return .failure(errText.isEmpty ? "Privileged command failed (exit \(proc.terminationStatus))" : errText)
    }

    static func readUsage(pid: Int32, into usage: inout rusage_info_v6) -> Int32 {
        withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
    }

    static func verifiedInfo(for item: ProcessItem) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard item.pid > 0, item.startTimeKey != 0,
              proc_pidinfo(item.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == item.uid,
              (info.pbi_start_tvsec << 20) ^ info.pbi_start_tvusec == item.startTimeKey else { return nil }
        return info
    }

    static func backgroundFlags(for item: ProcessItem) -> UInt32? {
        guard item.pid > 1, item.uid == getuid(), let info = verifiedInfo(for: item) else { return nil }
        return info.pbi_flags & UInt32(PROC_FLAG_DARWINBG | PROC_FLAG_EXT_DARWINBG)
    }

    static func setEfficiencyMode(for item: ProcessItem, enabled: Bool) -> Bool {
        guard let flags = backgroundFlags(for: item) else { return false }
        if (flags & UInt32(PROC_FLAG_EXT_DARWINBG) != 0) == enabled { return true }
        return setpriority(PRIO_DARWIN_PROCESS, id_t(item.pid), enabled ? PRIO_DARWIN_BG : 0) == 0
    }

    static func setNiceValue(pid: Int32, nice: Int32) -> Bool {
        return setpriority(PRIO_PROCESS, id_t(pid), nice) == 0
    }

    static func commandLine(for pid: Int32) -> String {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return "" }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return "" }

        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var idx = MemoryLayout<Int32>.size
        // 跳过 exec_path 和尾部 NUL
        while idx < size && buf[idx] != 0 { idx += 1 }
        while idx < size && buf[idx] == 0 { idx += 1 }

        var args: [String] = []
        for _ in 0..<max(0, min(argc, 64)) {
            if idx >= size { break }
            let start = idx
            while idx < size && buf[idx] != 0 { idx += 1 }
            if let s = String(bytes: buf[start..<idx], encoding: .utf8) {
                args.append(s)
            }
            idx += 1
        }
        return args.joined(separator: " ")
    }

    // MARK: - Helpers

    private func resolveUserName(uid: UInt32) -> String {
        if let cached = uidNameCache[uid] { return cached }
        if let pw = getpwuid(uid), let cName = pw.pointee.pw_name {
            let name = String(cString: cName)
            uidNameCache[uid] = name
            return name
        }
        let fallback = "\(uid)"
        uidNameCache[uid] = fallback
        return fallback
    }

    private static func outermostAppBundlePath(from path: String) -> String? {
        guard !path.isEmpty else { return nil }
        if let range = path.range(of: ".app/") {
            return String(path[..<range.upperBound].dropLast())
        }
        if path.hasSuffix(".app") {
            return path
        }
        return nil
    }

    private static func appName(fromBundlePath bundlePath: String) -> String {
        let base: String
        if let slashIdx = bundlePath.lastIndex(of: "/") {
            base = String(bundlePath[bundlePath.index(after: slashIdx)...])
        } else {
            base = bundlePath
        }
        return base.hasSuffix(".app") ? String(base.dropLast(4)) : base
    }

    private static func extractCString<T>(from tuple: T) -> String? {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
                let s = String(cString: cPtr)
                return s.isEmpty ? nil : s
            }
        }
    }
}
