import Foundation

/// 同一次 nettop 会话内的两次进程汇总。只保留本轮发生收发的进程，不保存地址或历史。
struct AppNetworkTraffic: Sendable {
    struct Member: Identifiable, Sendable {
        let id: Int32
        let name: String
        let down: Double
        let up: Double
    }

    struct App: Identifiable, Sendable {
        let id: String
        let name: String
        let bundlePath: String?
        let executablePath: String
        let members: [Member]
        var down: Double { members.reduce(0) { $0 + $1.down } }
        var up: Double { members.reduce(0) { $0 + $1.up } }
    }

    enum Sort { case download, upload }
    let apps: [App]
    let incomplete: Bool

    func ranked(by sort: Sort) -> [App] {
        let key = sort == .download ? \App.down : \App.up
        return apps.sorted { a, b in
            let lhs = a[keyPath: key], rhs = b[keyPath: key]
            return lhs == rhs ? a.id < b.id : lhs > rhs
        }
    }

    static func collect(groups: [AppProcessGroup], seconds: Int) async throws -> Self {
        var start = timeval()
        gettimeofday(&start, nil)
        let startKey = ProcessCollector.startTimeKey(sec: start.tv_sec, usec: start.tv_usec)
        let output = try await DiagnosisTools.run(
            "/usr/bin/nettop", ["-n", "-P", "-x", "-L", "2", "-s", String(seconds), "-J", "bytes_in,bytes_out"],
            timeout: seconds + 3
        )
        try Task.checkCancellation()
        return try parse(output, groups: groups, seconds: seconds, startKey: startKey,
                         processStart: ProcessCollector.processStartTimeKey)
    }

    static func parse(_ output: String, groups: [AppProcessGroup], seconds: Int, startKey: UInt64,
                      processStart: (Int32) -> UInt64?) throws -> Self {
        typealias Counter = (name: String, bytes: SystemConnectionTable.Traffic)
        var snapshots: [[Int32: Counter]] = []
        var incomplete = false
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.drop(while: \.isWhitespace)
            if line == ",bytes_in,bytes_out," || line == ",bytes_in,bytes_out" {
                guard snapshots.count < 2 else { throw DiagnosisToolError.invalidOutput }
                snapshots.append([:])
                continue
            }
            guard !snapshots.isEmpty, let row = SystemConnectionTable.processRow(line, traffic: true),
                  let bytes = row.counters else {
                incomplete = true
                continue
            }
            let index = snapshots.count - 1
            guard snapshots[index][row.pid] == nil else { throw DiagnosisToolError.invalidOutput }
            snapshots[index][row.pid] = (row.name, bytes)
        }
        guard seconds > 0, snapshots.count == 2, snapshots.allSatisfy({ !$0.isEmpty }) else {
            throw DiagnosisToolError.invalidOutput
        }

        // 复用进程页的应用归属。两次系统进程扫描之间新启动的程序暂以 nettop 的进程名列出。
        var active: [Int32: (member: Member, start: UInt64)] = [:]
        var comparable = false
        for (pid, end) in snapshots[1] {
            guard let start = snapshots[0][pid], start.name == end.name,
                  let delta = end.bytes.change(since: start.bytes) else { continue }
            comparable = true
            guard delta.received > 0 || delta.sent > 0 else { continue }
            // 采样期间 PID 已复用或进程已退出时，不把旧计数记在新进程名下。
            let key = pid <= 1 ? 0 : processStart(pid)
            guard let key, key <= startKey else { incomplete = true; continue }
            let member = Member(id: pid, name: end.name, down: Double(delta.received) / Double(seconds),
                                up: Double(delta.sent) / Double(seconds))
            active[pid] = (member, key)
        }
        var apps: [App] = []
        for group in groups where !active.isEmpty {
            var members: [Member] = []
            for process in group.processes {
                guard let entry = active[process.pid], entry.start == process.startTimeKey else { continue }
                active.removeValue(forKey: process.pid)
                members.append(Member(id: process.pid, name: process.name, down: entry.member.down, up: entry.member.up))
            }
            guard !members.isEmpty else { continue }
            apps.append(App(id: group.id, name: group.appName, bundlePath: group.bundlePath,
                            executablePath: group.processes.first?.executablePath ?? "", members: members))
        }
        for (pid, entry) in active {
            apps.append(App(id: "pid:\(pid):\(entry.start)", name: entry.member.name, bundlePath: nil,
                            executablePath: "", members: [entry.member]))
        }
        return Self(apps: apps, incomplete: incomplete || !comparable)
    }
}
