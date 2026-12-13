import Darwin
import Foundation

struct ProcessDiagnosis: Sendable {
    static let seconds = 5

    enum Failure: Error { case identity, usage }

    struct Usage: Identifiable, Sendable {
        var id: Int32 { item.pid }
        let item: ProcessItem
        let cpu: Double
        let memory: UInt64
        let initialMemory: UInt64
        let read: Double
        let write: Double
        let wakeups: Double

        init?(item: ProcessItem, start: rusage_info_v6, end: rusage_info_v6, elapsed: Double) {
            guard elapsed > 0, start.ri_proc_start_abstime == end.ri_proc_start_abstime,
                  end.ri_user_time >= start.ri_user_time, end.ri_system_time >= start.ri_system_time,
                  end.ri_diskio_bytesread >= start.ri_diskio_bytesread,
                  end.ri_diskio_byteswritten >= start.ri_diskio_byteswritten,
                  end.ri_interrupt_wkups >= start.ri_interrupt_wkups else { return nil }
            self.item = item
            let ticks = (end.ri_user_time - start.ri_user_time) + (end.ri_system_time - start.ri_system_time)
            cpu = Double(ProcessCollector.nanoseconds(ticks)) / 1e9 / elapsed * 100
            initialMemory = start.ri_phys_footprint
            memory = end.ri_phys_footprint
            read = Double(end.ri_diskio_bytesread - start.ri_diskio_bytesread) / elapsed
            write = Double(end.ri_diskio_byteswritten - start.ri_diskio_byteswritten) / elapsed
            wakeups = Double(end.ri_interrupt_wkups - start.ri_interrupt_wkups) / elapsed
        }
    }

    let target: Usage
    let members: [Usage]
    let skipped: Int
    let elapsed: Double
    let threads: [ThreadActivity]
    let threadsIncomplete: Bool
    let files: [FileActivity]
    let filesIncomplete: Bool
    let stacks: Result<[StackHotspot], DiagnosisToolError>
    let memoryRegions: Result<[MemoryRegion], DiagnosisToolError>
    let network: Result<SystemConnectionTable.Snapshot, DiagnosisToolError>

    // 非应用进程按名称归组可能混入无关任务（如多个 python），仅对同用户、同应用包做排行。
    static func members(of item: ProcessItem, groups: [AppProcessGroup]) -> [ProcessItem] {
        guard let bundle = item.bundlePath,
              let group = groups.first(where: { $0.bundlePath == bundle }) else { return [item] }
        return [item] + group.processes.filter { $0.pid != item.pid && $0.uid == item.uid }
    }

    private static func counters(_ item: ProcessItem) throws -> rusage_info_v6 {
        guard ProcessCollector.verifiedInfo(for: item) != nil else { throw Failure.identity }
        var usage = rusage_info_v6()
        guard ProcessCollector.readUsage(pid: item.pid, into: &usage) == 0 else { throw Failure.usage }
        return usage
    }

    static func collect(target: ProcessItem, groups: [AppProcessGroup]) async throws -> Self {
        try Task.checkCancellation()
        let participants = members(of: target, groups: groups)
        let start = try counters(target)
        let began = ProcessInfo.processInfo.systemUptime
        let others = participants.dropFirst().compactMap { item in
            (try? counters(item)).map { (item, $0) }
        }
        let firstThreads = ThreadActivity.snapshot(pid: target.pid)
        var files = FileActivity.Tracker()
        files.observe(pid: target.pid)
        async let stacks = DiagnosisTools.stacks(pid: target.pid, seconds: seconds)
        async let network = DiagnosisTools.network(target, seconds: seconds)
        for _ in 0..<seconds {
            try await Task.sleep(for: .seconds(1))
            guard ProcessCollector.verifiedInfo(for: target) != nil else { throw Failure.identity }
            files.observe(pid: target.pid)
        }
        let lastThreads = ThreadActivity.snapshot(pid: target.pid)
        let end = try counters(target)
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        guard let selected = Usage(item: target, start: start, end: end, elapsed: elapsed) else { throw Failure.usage }
        let members = [selected] + others.compactMap { item, initial -> Usage? in
            guard let final = try? counters(item) else { return nil }
            return Usage(item: item, start: initial, end: final, elapsed: elapsed)
        }
        // 读完资源计数再查内存分布，避免 vmmap 干扰 CPU 和文件活动的测量。
        async let memory = DiagnosisTools.memory(pid: target.pid)
        let results = await (stacks, network, memory)
        try Task.checkCancellation()
        guard ProcessCollector.verifiedInfo(for: target) != nil else { throw Failure.identity }
        return Self(target: selected, members: members, skipped: participants.count - members.count,
                    elapsed: elapsed, threads: ThreadActivity.compare(firstThreads, lastThreads, elapsed: elapsed),
                    threadsIncomplete: firstThreads.incomplete || lastThreads.incomplete,
                    files: files.ranked, filesIncomplete: files.incomplete, stacks: results.0,
                    memoryRegions: results.2, network: results.1)
    }
}

struct ThreadActivity: Sendable {
    let name: String
    let cpu: Double

    struct Snapshot {
        var times: [UInt64: (name: String, ns: UInt64)] = [:]
        var incomplete = false
    }

    static func snapshot(pid: Int32) -> Snapshot {
        var ids = [UInt64](repeating: 0, count: 1024)
        let size = Int32(ids.count * MemoryLayout<UInt64>.stride)
        let read = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &ids, size)
        guard read > 0 else { return Snapshot(incomplete: true) }
        var result = Snapshot(incomplete: read == size)
        for (index, id) in ids.prefix(Int(read) / MemoryLayout<UInt64>.stride).enumerated() {
            var info = proc_threadinfo()
            let bytes = Int32(MemoryLayout<proc_threadinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, id, &info, bytes) == bytes else {
                result.incomplete = true
                continue
            }
            let name = withUnsafeBytes(of: info.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            // PROC_PIDLISTTHREADS 返回线程句柄，不能用它冒充 sample 里的 Thread ID。线程时间已经是纳秒。
            result.times[id] = (name.isEmpty ? "#\(index + 1)" : name, info.pth_user_time + info.pth_system_time)
        }
        return result
    }

    static func compare(_ start: Snapshot, _ end: Snapshot, elapsed: Double) -> [Self] {
        end.times.compactMap { id, current -> Self? in
            guard let previous = start.times[id], elapsed > 0, current.ns > previous.ns else { return nil }
            return Self(name: current.name, cpu: Double(current.ns - previous.ns) / 1e9 / elapsed * 100)
        }.sorted { $0.cpu > $1.cpu }
    }
}

struct FileActivity: Sendable {
    struct Key: Hashable {
        let fd: Int32
        let device: UInt32
        let inode: UInt64
        let path: String
    }

    let path: String
    let mode: FileLockAccessMode
    var movements = 0

    struct Tracker {
        private var last: [Key: Int64] = [:]
        private var seen: [Key: FileActivity] = [:]
        private(set) var incomplete = false

        mutating func observe(pid: Int32) {
            var offsets: [Key: Int64] = [:]
            let coverage = PortAndFileLockScanner.visitFiles(pid: pid, limit: 1024) { fd, vnode, path, mode in
                let stat = vnode.pvip.vip_vi.vi_stat
                guard stat.vst_mode & S_IFMT == S_IFREG, !path.isEmpty else { return }
                let key = Key(fd: fd, device: stat.vst_dev, inode: stat.vst_ino, path: path)
                let offset = vnode.pfi.fi_offset
                offsets[key] = offset
                var entry = seen[key] ?? FileActivity(path: path, mode: mode)
                if let previous = last[key], offset != previous { entry.movements += 1 }
                seen[key] = entry
            }
            last = offsets
            if coverage == nil || coverage?.truncated == true || (coverage?.failed ?? 0) > 0 { incomplete = true }
        }

        var ranked: [FileActivity] {
            var paths = Set<String>()
            return seen.values.sorted {
                $0.movements == $1.movements ? $0.path < $1.path : $0.movements > $1.movements
            }.filter { paths.insert($0.path).inserted }
        }
    }
}
