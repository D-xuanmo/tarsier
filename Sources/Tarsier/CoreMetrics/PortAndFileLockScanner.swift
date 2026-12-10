import Foundation
import Darwin

final class PortAndFileLockScanner {

    /// 仅扫描单个指定进程的 TCP / UDP 端口和连接（供进程详情抽屉轻量查询）
    func scanConnections(forPid pid: Int32, processName: String) -> [PortConnection] {
        var results: [PortConnection] = []
        let sockStructSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        scanSocketsForProcess(pid: pid, processName: processName, sockStructSize: sockStructSize, into: &results)
        var seen = Set<String>()
        let unique = results.filter { seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if (a.state == "LISTEN") != (b.state == "LISTEN") { return a.state == "LISTEN" }
            return a.localPort < b.localPort
        }
    }

    /// 扫描当前用户（或权限允许范围）下所有 TCP / UDP 端口和连接
    func scanConnections(processes: [ProcessItem]) -> [PortConnection] {
        var results: [PortConnection] = []
        let sockStructSize = Int32(MemoryLayout<socket_fdinfo>.stride)

        for p in processes {
            scanSocketsForProcess(pid: p.pid, processName: p.name, sockStructSize: sockStructSize, into: &results)
        }

        // 去重并排序（LISTEN 优先，再按端口升序）
        var seen = Set<String>()
        let unique = results.filter { seen.insert($0.id).inserted }
        return unique.sorted { a, b in
            if (a.state == "LISTEN") != (b.state == "LISTEN") { return a.state == "LISTEN" }
            if a.localPort != b.localPort { return a.localPort < b.localPort }
            return a.pid < b.pid
        }
    }

    private func scanSocketsForProcess(
        pid: Int32,
        processName: String,
        sockStructSize: Int32,
        into results: inout [PortConnection]
    ) {
        let bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufSize > 0 else { return }

        let fdCount = Int(bufSize) / MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
        let actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bufSize)
        guard actual > 0 else { return }
        let actualCount = Int(actual) / MemoryLayout<proc_fdinfo>.stride

        for i in 0..<actualCount {
            if fds[i].proc_fdtype != PROX_FDTYPE_SOCKET { continue }
            var sockInfo = socket_fdinfo()
            let ret = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockStructSize)
            guard ret == sockStructSize else { continue }

            let family = sockInfo.psi.soi_family
            guard family == AF_INET || family == AF_INET6 else { continue }
            let kind = sockInfo.psi.soi_kind

            if kind == SOCKINFO_TCP {
                let tcp = sockInfo.psi.soi_proto.pri_tcp
                let ini = tcp.tcpsi_ini
                let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                let fport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
                if lport == 0 && fport == 0 { continue }

                let localAddr = Self.formatAddress(family: family, addr: ini.insi_laddr)
                let remoteAddr = fport == 0 ? "*" : Self.formatAddress(family: family, addr: ini.insi_faddr)
                let stateStr = Self.tcpStateName(tcp.tcpsi_state)

                results.append(PortConnection(
                    proto: "TCP",
                    localAddress: localAddr,
                    localPort: lport,
                    remoteAddress: remoteAddr,
                    remotePort: fport,
                    state: stateStr,
                    pid: pid,
                    processName: processName
                ))
            } else if kind == SOCKINFO_IN {
                let ini = sockInfo.psi.soi_proto.pri_in
                let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                let fport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
                if lport == 0 { continue }

                let localAddr = Self.formatAddress(family: family, addr: ini.insi_laddr)
                let remoteAddr = fport == 0 ? "*" : Self.formatAddress(family: family, addr: ini.insi_faddr)
                results.append(PortConnection(
                    proto: "UDP",
                    localAddress: localAddr,
                    localPort: lport,
                    remoteAddress: remoteAddr,
                    remotePort: fport,
                    state: fport == 0 ? "LISTEN" : "ACTIVE",
                    pid: pid,
                    processName: processName
                ))
            }
        }
    }

    /// 扫描占用目标文件、目录或外接卷标路径的全部进程（FD + CWD）
    func scanFileLocks(targetPath: String, processes: [ProcessItem]) -> [FileLockItem] {
        let normalizedTarget = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        guard !normalizedTarget.isEmpty else { return [] }

        var locks: [FileLockItem] = []
        let vnodeInfoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        let cwdInfoSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)

        for p in processes {
            let pid = p.pid

            // 1. 检查当前工作目录 CWD
            var cwdInfo = proc_vnodepathinfo()
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwdInfo, cwdInfoSize) == cwdInfoSize {
                let cwdPath = Self.extractPath(from: cwdInfo.pvi_cdir.vip_path)
                if Self.pathMatches(candidate: cwdPath, target: normalizedTarget) {
                    locks.append(FileLockItem(
                        pid: pid,
                        processName: p.name,
                        fd: "cwd",
                        accessMode: .workingDirectory,
                        path: cwdPath,
                        executablePath: p.executablePath
                    ))
                }
            }

            // 2. 检查所有打开的 VNODE 文件描述符
            let bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bufSize > 0 else { continue }
            let fdCount = Int(bufSize) / MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
            let actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bufSize)
            guard actual > 0 else { continue }
            let actualCount = Int(actual) / MemoryLayout<proc_fdinfo>.stride

            for i in 0..<actualCount {
                if fds[i].proc_fdtype != PROX_FDTYPE_VNODE { continue }
                var vnodeInfo = vnode_fdinfowithpath()
                let ret = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, vnodeInfoSize)
                guard ret == vnodeInfoSize else { continue }

                let openPath = Self.extractPath(from: vnodeInfo.pvip.vip_path)
                if Self.pathMatches(candidate: openPath, target: normalizedTarget) {
                    let flags = Int32(bitPattern: vnodeInfo.pfi.fi_openflags)
                    let mode: FileLockAccessMode
                    if (flags & FWRITE) != 0 && (flags & FREAD) != 0 { mode = .readWrite }
                    else if (flags & FWRITE) != 0 { mode = .writeOnly }
                    else { mode = .readOnly }

                    locks.append(FileLockItem(
                        pid: pid,
                        processName: p.name,
                        fd: "\(fds[i].proc_fd)",
                        accessMode: mode,
                        path: openPath,
                        executablePath: p.executablePath
                    ))
                }
            }
        }

        var seen = Set<String>()
        return locks.filter { seen.insert("\($0.pid)-\($0.path)").inserted }
    }

    private static func pathMatches(candidate: String, target: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if candidate == target { return true }
        let prefix = target.hasSuffix("/") ? target : target + "/"
        return candidate.hasPrefix(prefix)
    }

    private static func extractPath<T>(from tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
                String(cString: cPtr)
            }
        }
    }

    private static func formatAddress(family: Int32, addr: in_sockinfo.__Unnamed_union_insi_laddr) -> String {
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if family == AF_INET {
            var v4 = addr.ina_46.i46a_addr4
            if inet_ntop(AF_INET, &v4, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return String(cString: buf)
            }
            return "0.0.0.0"
        } else {
            var v6 = addr.ina_6
            if inet_ntop(AF_INET6, &v6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                let s = String(cString: buf)
                return s == "::" ? "*" : s
            }
            return "::"
        }
    }

    private static func formatAddress(family: Int32, addr: in_sockinfo.__Unnamed_union_insi_faddr) -> String {
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if family == AF_INET {
            var v4 = addr.ina_46.i46a_addr4
            if inet_ntop(AF_INET, &v4, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return String(cString: buf)
            }
            return "*"
        } else {
            var v6 = addr.ina_6
            if inet_ntop(AF_INET6, &v6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return String(cString: buf)
            }
            return "*"
        }
    }

    private static func tcpStateName(_ state: Int32) -> String {
        switch state {
        case TSI_S_CLOSED: return "CLOSED"
        case TSI_S_LISTEN: return "LISTEN"
        case TSI_S_SYN_SENT: return "SYN_SENT"
        case TSI_S_SYN_RECEIVED: return "SYN_RCVD"
        case TSI_S_ESTABLISHED: return "ESTABLISHED"
        case TSI_S__CLOSE_WAIT: return "CLOSE_WAIT"
        case TSI_S_FIN_WAIT_1: return "FIN_WAIT_1"
        case TSI_S_CLOSING: return "CLOSING"
        case TSI_S_LAST_ACK: return "LAST_ACK"
        case TSI_S_FIN_WAIT_2: return "FIN_WAIT_2"
        case TSI_S_TIME_WAIT: return "TIME_WAIT"
        default: return "UNKNOWN"
        }
    }
}
