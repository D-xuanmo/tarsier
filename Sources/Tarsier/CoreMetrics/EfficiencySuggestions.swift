import Foundation
import Darwin

struct ProcessCPUTimes: Sendable {
    let total: Double
    let performance: Double
}

extension ProcessItem {
    var suggestionKey: String { bundlePath ?? executablePath }
}

struct EfficiencySuggestion: Identifiable {
    let process: ProcessItem
    let cpu: Double
    let performanceShare: Double
    var id: String { "\(process.pid)-\(process.startTimeKey)" }
    var key: String { process.suggestionKey }
    var name: String { process.name }
    @MainActor var detail: String {
        let load = Int(cpu.rounded()), share = Int(performanceShare.rounded())
        return L10n.t("CPU \(load)% · 性能核占比 \(share)%", "CPU \(load)% · P-core share \(share)%")
    }
}

/// 复用进程快照的累计时间。浮窗打开与关闭时的采样间隔不同，不能平均每次的百分比。
struct EfficiencyTracker {
    private struct Observation {
        let time: TimeInterval
        let counters: ProcessCPUTimes
    }
    private struct History {
        let start: UInt64
        let key: String
        let since: TimeInterval
        var samples: [Observation] = []
    }
    private var history: [Int32: History] = [:]
    private var lastScan: TimeInterval?

    mutating func activated(pid: Int32, path: String?) {
        history = history.filter { $0.key != pid && $0.value.key != path }
    }

    static func excluded(processes: [ProcessItem], roots: Set<Int32>) -> Set<Int32> {
        var result = roots
        var pending = Array(roots)
        let children = Dictionary(grouping: processes, by: \.ppid)
        while let pid = pending.popLast() {
            for child in children[pid] ?? [] where result.insert(child.pid).inserted {
                pending.append(child.pid)
            }
        }
        return result
    }

    mutating func sample(_ processes: [ProcessItem], at now: TimeInterval, frontPID: Int32,
                         frontPath: String?, pressure: Bool) -> [EfficiencySuggestion] {
        if let lastScan, now < lastScan || now - lastScan > 20 { history.removeAll() }
        lastScan = now
        let excluded = Self.excluded(processes: processes, roots: [frontPID, getpid()])
        let uid = getuid()
        var seen: Set<Int32> = []
        var result: [EfficiencySuggestion] = []
        for p in processes {
            guard p.uid == uid, p.pid > 1, !excluded.contains(p.pid), !p.isSystemRestricted,
                  p.suggestionKey != frontPath, p.executablePath.hasPrefix("/"),
                  !p.executablePath.hasPrefix("/System/Library/CoreServices/"),
                  !p.isEfficiencyMode, let times = p.cpuTimes, times.performance <= times.total else { continue }
            seen.insert(p.pid)
            var h = history[p.pid] ?? History(start: p.startTimeKey, key: p.suggestionKey, since: now)
            if h.start != p.startTimeKey || h.key != p.suggestionKey ||
                times.total < (h.samples.last?.counters.total ?? 0) ||
                times.performance < (h.samples.last?.counters.performance ?? 0) {
                h = History(start: p.startTimeKey, key: p.suggestionKey, since: now)
            }
            while h.samples.count > 1, h.samples[1].time <= now - 30 { h.samples.removeFirst() }
            if now > (h.samples.last?.time ?? -.infinity) {
                h.samples.append(Observation(time: now, counters: times))
            }
            history[p.pid] = h
            guard pressure, now - h.since >= 60, let base = h.samples.first, now - base.time >= 30,
                  let recent = h.samples.last(where: { $0.time <= now - 3 }) else { continue }
            let total = times.total - base.counters.total
            let perf = times.performance - base.counters.performance
            let cpu = 100 * total / (now - base.time)
            // 已经空闲或已转到能效核的任务不再提示，防止用户点击过期建议。
            guard cpu >= 80, perf >= total * 0.5, perf <= total,
                  times.performance - recent.counters.performance >= (now - recent.time) * 0.2 else { continue }
            result.append(EfficiencySuggestion(process: p, cpu: cpu, performanceShare: 100 * perf / total))
        }
        history = history.filter { seen.contains($0.key) }
        return result.sorted { $0.cpu > $1.cpu }
    }
}
