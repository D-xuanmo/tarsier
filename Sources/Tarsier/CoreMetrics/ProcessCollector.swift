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

    private struct PriorityCacheEntry {
        let isEfficiency: Bool
        let timestamp: TimeInterval
    }

    private struct RunningAppInfo {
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
    }

    private var prevSamples: [Int32: PrevSample] = [:]
    private var metaCache: [Int32: StaticMeta] = [:]
    private var priorityCache: [Int32: PriorityCacheEntry] = [:]
    private var uidNameCache: [UInt32: String] = [:]
    private let currentUID: UInt32 = getuid()
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(info.numer)
        self.timebaseDenom = max(1, UInt64(info.denom))
    }

    func invalidatePriorityCache(for pid: Int32) {
        priorityCache.removeValue(forKey: pid)
    }

    func collectProcesses(includeInspectorDetails: Bool = true) -> [ProcessItem] {
        let now = Date().timeIntervalSinceReferenceDate

        // 使用 sysctl(KERN_PROC_ALL) 一次性获取全机全部进程（含系统/root 进程、启动时间、Rosetta 标志），
        // 避免 proc_listallpids 误把返回个数当字节数导致丢失大量进程的问题。
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var bufSize: Int = 0
        guard sysctl(&mib, 3, nil, &bufSize, nil, 0) == 0, bufSize > 0 else { return [] }

        let stride = MemoryLayout<kinfo_proc>.stride
        let capacity = (bufSize / stride) + 64
        var kprocs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * stride
        guard sysctl(&mib, 3, &kprocs, &actualSize, nil, 0) == 0, actualSize > 0 else { return [] }
        let procCount = actualSize / stride

        var nextSamples: [Int32: PrevSample] = [:]
        nextSamples.reserveCapacity(procCount)
        var nextMetaCache: [Int32: StaticMeta] = [:]
        nextMetaCache.reserveCapacity(procCount)
        var nextPriorityCache: [Int32: PriorityCacheEntry] = [:]
        nextPriorityCache.reserveCapacity(procCount)
        var results: [ProcessItem] = []
        results.reserveCapacity(procCount)

        // 首次采集批量读取，之后只向 LaunchServices 查询新增或复用的 PID。
        // 先收集宿主名称，以便排在宿主前面的 Helper 也能使用同一个本地化名称。
        var runningAppByPid: [Int32: RunningAppInfo] = [:]
        var localizedNameByBundlePath: [String: String] = [:]
        if metaCache.isEmpty {
            for app in NSWorkspace.shared.runningApplications {
                runningAppByPid[app.processIdentifier] = RunningAppInfo(app)
            }
        } else {
            for process in kprocs.prefix(procCount) {
                let pid = process.kp_proc.p_pid
                if let cached = metaCache[pid], cached.matches(process) {
                    if cached.isMainAppProcess, let bundle = cached.bundlePath {
                        localizedNameByBundlePath[bundle] = cached.appName
                    }
                } else if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
                    runningAppByPid[pid] = RunningAppInfo(app)
                }
            }
        }
        for info in runningAppByPid.values where info.isDirectOuter {
            if let bundle = info.bundlePath { localizedNameByBundlePath[bundle] = info.name }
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
            let rusageRet = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { raw in
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, raw)
                }
            }

            let cached = metaCache[pid].flatMap { $0.matches(kp) ? $0 : nil }
            // 历史和耗电统计只用 rusage。新进程、物理内存缺失或权限受限时仍取 task 信息。
            let needTask = includeInspectorDetails || cached == nil || rusageRet != 0 || rusage.ri_phys_footprint == 0
            var taskAll = proc_taskallinfo()
            let hasTaskAll = needTask && proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &taskAll, taskAllSize) == taskAllSize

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
                cpuTimeNs = (rawMach * timebaseNumer) / timebaseDenom
                totalEnergyNj = rusage.ri_energy_nj &+ rusage.ri_billed_energy
                pCoreEnergyNj = rusage.ri_penergy_nj
                interruptWakeups = rusage.ri_interrupt_wkups
            } else if hasTaskAll {
                memBytes = taskAll.ptinfo.pti_resident_size
                diskRead = 0
                diskWrite = 0
                let rawMach = taskAll.ptinfo.pti_total_user + taskAll.ptinfo.pti_total_system
                cpuTimeNs = (rawMach * timebaseNumer) / timebaseDenom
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
                    let dt = max(0.1, now - prev.timestamp)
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
                    timestamp: now
                )
            }

            let nice = hasTaskAll ? taskAll.pbsd.pbi_nice : kpNice
            let isEfficiency: Bool
            if nice >= 10 {
                isEfficiency = true
            } else if includeInspectorDetails && uid == currentUID {
                // 对当前用户进程缓存 5 秒能效模式检测，避免每轮几百次 getpriority 系统调用
                if cached != nil, let cachedPrio = priorityCache[pid], (now - cachedPrio.timestamp) < 5.0 {
                    isEfficiency = cachedPrio.isEfficiency
                    nextPriorityCache[pid] = cachedPrio
                } else {
                    let bgPrio = getpriority(PRIO_DARWIN_PROCESS, id_t(pid))
                    let eff = (bgPrio == PRIO_DARWIN_BG)
                    isEfficiency = eff
                    nextPriorityCache[pid] = PriorityCacheEntry(isEfficiency: eff, timestamp: now)
                }
            } else {
                isEfficiency = false
            }

            // 直接复用 taskAll.pbsd.pbi_nfiles（准确且零额外锁表开销）
            let handleCount: Int32 = hasTaskAll ? Int32(max(0, taskAll.pbsd.pbi_nfiles)) : 0
            let threadCount: Int32 = hasTaskAll ? taskAll.ptinfo.pti_threadnum : 0

            let startTimeKey = (UInt64(bitPattern: Int64(startSec)) << 20) ^ UInt64(max(0, startUsec))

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
                architecture: meta.architecture,
                isEfficiencyMode: isEfficiency,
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
        priorityCache = nextPriorityCache
        return results
    }

    // MARK: - Process Controls

    static func terminateProcess(pid: Int32, force: Bool) -> Bool {
        let sig = force ? SIGKILL : SIGTERM
        return kill(pid, sig) == 0
    }

    static func terminateProcessTree(rootPid: Int32, allProcesses: [ProcessItem], force: Bool) -> Int {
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
            toKill.append(cur)
            for child in childrenMap[cur] ?? [] {
                stack.append(child)
            }
        }
        // 先杀子进程再杀父进程
        var killed = 0
        for pid in toKill.reversed() {
            if terminateProcess(pid: pid, force: force) {
                killed += 1
            }
        }
        return killed
    }

    static func setEfficiencyMode(pid: Int32, enabled: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/taskpolicy")
        proc.arguments = enabled ? ["-b", "-p", "\(pid)"] : ["-B", "-p", "\(pid)"]
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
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
