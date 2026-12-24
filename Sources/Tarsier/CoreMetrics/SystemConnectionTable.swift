import Darwin
import Foundation

/// nettop 按进程分组提供系统连接快照。仅补充 libproc 读不到的记录，不能据此结束进程。
enum SystemConnectionTable {
    struct Traffic: Sendable, Equatable {
        let received: UInt64
        let sent: UInt64

        func change(since start: Traffic) -> Traffic? {
            guard received >= start.received, sent >= start.sent else { return nil }
            return Traffic(received: received - start.received, sent: sent - start.sent)
        }
    }

    struct Snapshot: Sendable {
        var connections: [PortConnection] = []
        var incomplete = false
        // 仅在单进程诊断请求流量列时记录。没有进程行的快照不能当作零流量。
        var counters: [Traffic?] = []

        var transfer: Traffic? {
            guard counters.count == 2, let start = counters[0] else { return nil }
            return counters[1]?.change(since: start)
        }
    }

    // 进程名可能含空格、点或逗号。先从右侧剥离流量列及可选的空 state 列，再取最后一个 .PID。
    static func processRow(_ line: Substring, traffic: Bool) -> (pid: Int32, name: String, counters: Traffic?)? {
        guard line.last == ",", !line.contains("<->") else { return nil }
        var label = line.dropLast()
        var counters: Traffic?
        if traffic {
            guard let sent = label.lastIndex(of: ","),
                  let received = label[..<sent].lastIndex(of: ",") else { return nil }
            if let down = UInt64(label[label.index(after: received)..<sent]),
               let up = UInt64(label[label.index(after: sent)...]) {
                counters = Traffic(received: down, sent: up)
            }
            label = label[..<received]
        }
        if label.last == "," { label = label.dropLast() }
        guard let dot = label.lastIndex(of: "."),
              let pid = Int32(label[label.index(after: dot)...]), pid >= 0 else { return nil }
        let name = String(label[..<dot])
        return (pid, name.isEmpty ? "PID \(pid)" : name, counters)
    }

    static func read(
        processNames: [Int32: String],
        onlyPID: Int32?,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        registerCancel: ((@escaping @Sendable () -> Void) -> Bool)? = nil
    ) throws -> Snapshot {
        if shouldCancel?() == true {
            throw CancellationError()
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        var arguments = ["-n", "-L", "1", "-J", "state"]
        if let onlyPID { arguments += ["-p", String(onlyPID)] }
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let terminateTask: @Sendable () -> Void = { [weak task] in
            guard let task, task.isRunning else { return }
            let pid = task.processIdentifier
            task.terminate()
            if pid > 0 {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) { [weak task] in
                    guard let task, task.isRunning, task.processIdentifier == pid else { return }
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }
        }
        if let registerCancel, !registerCancel(terminateTask) {
            terminateTask()
            task.waitUntilExit()
            throw CancellationError()
        }
        // 采样队列还负责其余系统指标，高负载下也须以较高 QoS 触发超时避免阻塞。
        let timeout = DispatchWorkItem(block: terminateTask)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2, execute: timeout)
        defer { timeout.cancel() }
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        if shouldCancel?() == true {
            throw CancellationError()
        }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        return parse(String(decoding: data, as: UTF8.self), processNames: processNames, onlyPID: onlyPID)
    }

    static func parse(_ output: String, processNames: [Int32: String], onlyPID: Int32? = nil) -> Snapshot {
        var snapshot = Snapshot()
        var owner: (pid: Int32, name: String)?
        var sawHeader = false
        var sawProcess = false
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.drop(while: { $0.isWhitespace })
            let traffic = line == ",state,bytes_in,bytes_out," || line == ",state,bytes_in,bytes_out"
            if line == ",state," || line == ",state" || traffic {
                if traffic { snapshot.counters.append(nil) }
                sawHeader = true
                owner = nil
                continue
            }
            guard sawHeader else {
                snapshot.incomplete = true
                continue
            }
            let kind = line.prefix(while: { !$0.isWhitespace })
            let unknownFamilySocket = kind == "tcp?" || kind == "udp?" || kind == "quic?"
            let ipv6 = kind == "tcp6" || kind == "udp6" || kind == "quic6"
            let ipv4 = kind == "tcp4" || kind == "udp4" || kind == "quic4"
            guard (ipv4 || ipv6 || unknownFamilySocket) && line.contains("<->") else {
                owner = nil
                guard let (pid, parsedName, counters) = processRow(line, traffic: !snapshot.counters.isEmpty) else {
                    snapshot.incomplete = true
                    continue
                }
                sawProcess = true
                if let onlyPID, pid != onlyPID { continue }
                if onlyPID != nil, !snapshot.counters.isEmpty {
                    snapshot.counters[snapshot.counters.count - 1] = counters
                }
                if let name = processNames[pid] {
                    owner = (pid, name)
                } else if processNames.isEmpty {
                    owner = (pid, parsedName)
                }
                continue
            }
            guard let owner else {
                if !sawProcess { snapshot.incomplete = true }
                continue
            }
            if unknownFamilySocket { continue }
            let fields = line.dropFirst(kind.count).split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 2 else {
                snapshot.incomplete = true
                continue
            }
            let pair = fields[0].trimmingCharacters(in: .whitespaces).components(separatedBy: "<->")
            guard pair.count == 2,
                  let local = endpoint(pair[0], ipv6: ipv6), let remote = endpoint(pair[1], ipv6: ipv6) else {
                snapshot.incomplete = true
                continue
            }
            guard local.port != 0 else { continue }
            let tcp = kind.hasPrefix("tcp")
            let state = tcp ? tcpState(fields[1]) : (remote.port == 0 ? "LISTEN" : "ACTIVE")
            snapshot.connections.append(PortConnection(
                proto: tcp ? "TCP" : "UDP", localAddress: local.address, localPort: local.port,
                remoteAddress: remote.port == 0 ? "*" : remote.address, remotePort: remote.port,
                state: state, pid: owner.pid, processName: owner.name, isSystemReported: true
            ))
        }
        // 单个 PID 可以没有连接。全机只返回表头时不能据此判定没有端口。
        if !sawHeader || (!sawProcess && onlyPID == nil) { snapshot.incomplete = true }
        return snapshot
    }

    // nettop 使用 127.0.0.1:端口 和 ::1.端口，IPv6 地址可能含接口作用域。
    private static func endpoint(_ text: String, ipv6: Bool) -> (address: String, port: UInt16)? {
        guard let separator = text.lastIndex(of: ipv6 ? "." : ":"), separator != text.startIndex else { return nil }
        let port = text[text.index(after: separator)...]
        guard let number = port == "*" ? 0 : UInt16(port) else { return nil }
        let address = String(text[..<separator])
        return (address == "*" && !ipv6 ? "0.0.0.0" : address, number)
    }

    private static func tcpState(_ name: Substring) -> String {
        switch name {
        case "SynSent": return "SYN_SENT"
        case "SynReceived", "SynRcvd": return "SYN_RCVD"
        case "CloseWait": return "CLOSE_WAIT"
        case "FinWait1": return "FIN_WAIT_1"
        case "FinWait2": return "FIN_WAIT_2"
        case "LastAck": return "LAST_ACK"
        case "TimeWait": return "TIME_WAIT"
        case "": return "UNKNOWN"
        default: return name.uppercased()
        }
    }
}
