import Foundation
import Darwin

final class PortAndFileLockScanner: Sendable {

    func scanConnections(forPid pid: Int32, processName: String, allowSystemTableFallback: Bool = true) -> PortScanResult {
        scanConnections(targets: [(pid, processName)], onlyPID: pid, allowSystemTableFallback: allowSystemTableFallback)
    }

    func scanConnections(processes: [ProcessItem]) -> PortScanResult {
        scanConnections(targets: processes.map { ($0.pid, $0.name) }, onlyPID: nil, allowSystemTableFallback: true)
    }

    func scanConnections(
        targets: [(pid: Int32, name: String)],
        onlyPID: Int32? = nil,
        allowSystemTableFallback: Bool = true,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        registerCancel: ((@escaping @Sendable () -> Void) -> Bool)? = nil,
        onPartialResult: ((PortScanResult) -> Void)? = nil
    ) -> PortScanResult {
        var results: [PortConnection] = []
        var incomplete: [Int32: String] = [:]
        for target in targets {
            if !scanSocketsForProcess(pid: target.pid, processName: target.name, into: &results) {
                incomplete[target.pid] = target.name
            }
        }

        // 可完整读取的进程无需二次采样，尤其避免每次打开普通进程详情都启动 nettop。
        var tableUnavailable = false
        if allowSystemTableFallback && (!incomplete.isEmpty || targets.isEmpty) {
            if shouldCancel?() == true {
                return PortScanResult(connections: results, processListUnavailable: targets.isEmpty,
                                      systemTableUnavailable: true)
            }
            if let onPartialResult, !results.isEmpty {
                onPartialResult(PortScanResult(connections: results, processListUnavailable: targets.isEmpty,
                                               systemTableUnavailable: false))
            }
            do {
                let table = try SystemConnectionTable.read(
                    processNames: incomplete,
                    onlyPID: onlyPID,
                    shouldCancel: shouldCancel,
                    registerCancel: registerCancel
                )
                results += table.connections
                tableUnavailable = table.incomplete
            } catch is CancellationError {
                tableUnavailable = true
            } catch {
                tableUnavailable = true
            }
        }
        return PortScanResult(connections: results, processListUnavailable: targets.isEmpty,
                              systemTableUnavailable: tableUnavailable)
    }

    /// 返回是否完整读取了该进程。扫描时退出的进程和已关闭的描述符无需补查。
    private func scanSocketsForProcess(
        pid: Int32,
        processName: String,
        into results: inout [PortConnection]
    ) -> Bool {
        let sockStructSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        let stride = MemoryLayout<proc_fdinfo>.stride
        errno = 0
        let bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufSize > 0 else { return errno == ESRCH || (bufSize == 0 && errno == 0) }

        // 两次 proc_pidinfo 之间可能新增文件描述符。
        let fdCount = Int(bufSize) / stride + 16
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
        errno = 0
        let actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fdCount * stride))
        guard actual > 0 else { return errno == ESRCH || (actual == 0 && errno == 0) }
        let actualCount = Int(actual) / stride
        var complete = actualCount < fdCount

        for i in 0..<actualCount {
            if fds[i].proc_fdtype != PROX_FDTYPE_SOCKET { continue }
            var sockInfo = socket_fdinfo()
            errno = 0
            let ret = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockStructSize)
            guard ret == sockStructSize else {
                if errno != EBADF && errno != ESRCH && errno != ENOENT { complete = false }
                continue
            }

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
            } else if kind == SOCKINFO_IN && sockInfo.psi.soi_protocol == IPPROTO_UDP {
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
        return complete
    }

    /// 扫描占用目标文件、目录或外接卷标路径的全部进程（FD + CWD），并返回覆盖率诊断信息
    func scanFileLocks(targetPath: String, processes: [ProcessItem]) -> FileLockScanResult {
        let targets = Self.normalizedTargetPaths(for: targetPath)
        guard !targets.isEmpty else {
            return FileLockScanResult(locks: [], diagnostics: FileLockScanDiagnostics())
        }

        // 获取目标的 (st_dev, st_ino) 用于硬链接、firmlink、符号链接或大小写差异下的精确匹配
        var targetStat = stat()
        let statPath = targets.first ?? targetPath
        let hasTargetStat = (stat(statPath, &targetStat) == 0)
        let targetIsDirectory = hasTargetStat && ((targetStat.st_mode & S_IFMT) == S_IFDIR)
        let targetDev = hasTargetStat ? UInt32(bitPattern: targetStat.st_dev) : 0
        let targetIno = hasTargetStat ? targetStat.st_ino : 0

        let currentUID = getuid()
        var locks: [FileLockItem] = []
        var diagnostics = FileLockScanDiagnostics(totalProcesses: processes.count)

        let cwdInfoSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let minCwdInfoSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)

        for p in processes {
            let pid = p.pid

            // 1. 检查当前工作目录 CWD
            var cwdInfo = proc_vnodepathinfo()
            let cwdRet = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwdInfo, cwdInfoSize)
            if cwdRet >= minCwdInfoSize {
                let cwdPath = Self.extractPath(from: cwdInfo.pvi_cdir.vip_path)
                let inodeMatch = hasTargetStat && targetIsDirectory
                    && cwdInfo.pvi_cdir.vip_vi.vi_stat.vst_dev == targetDev
                    && cwdInfo.pvi_cdir.vip_vi.vi_stat.vst_ino == targetIno
                if inodeMatch || Self.pathMatchesAny(candidate: cwdPath, targets: targets) {
                    locks.append(FileLockItem(
                        pid: pid,
                        processName: p.name,
                        fd: "cwd",
                        accessMode: .workingDirectory,
                        path: cwdPath.isEmpty ? statPath : cwdPath,
                        executablePath: p.executablePath
                    ))
                }
            }

            // 2. 检查所有打开的 VNODE 文件描述符
            let coverage = Self.visitFiles(pid: pid) { fd, vnode, openPath, mode in
                let inodeMatch = hasTargetStat && !targetIsDirectory
                    && vnode.pvip.vip_vi.vi_stat.vst_dev == targetDev
                    && vnode.pvip.vip_vi.vi_stat.vst_ino == targetIno
                if inodeMatch || Self.pathMatchesAny(candidate: openPath, targets: targets) {
                    locks.append(FileLockItem(
                        pid: pid, processName: p.name, fd: String(fd), accessMode: mode,
                        path: openPath.isEmpty ? statPath : openPath, executablePath: p.executablePath
                    ))
                }
            }
            if let coverage {
                diagnostics.inspectedProcesses += 1
                diagnostics.inspectedVnodeFds += coverage.inspected
                diagnostics.failedVnodeFds += coverage.failed
            } else if errno != ESRCH {
                if p.uid == currentUID {
                    diagnostics.skippedOwnUserProcesses += 1
                } else {
                    diagnostics.skippedOtherUserProcesses += 1
                }
            }

            // 3. 检查进程自身可执行文件路径（防止从废纸篓或待删目录直接启动的程序漏报）
            if !p.executablePath.isEmpty && Self.pathMatchesAny(candidate: p.executablePath, targets: targets) {
                locks.append(FileLockItem(
                    pid: pid,
                    processName: p.name,
                    fd: "exe",
                    accessMode: .readOnly,
                    path: p.executablePath,
                    executablePath: p.executablePath
                ))
            }
        }

        var seen = Set<String>()
        let uniqueLocks = locks.filter { seen.insert("\($0.pid)-\($0.path)").inserted }
        return FileLockScanResult(locks: uniqueLocks, diagnostics: diagnostics)
    }

    /// 文件占用排查遍历整个表。单进程短时取样限制每轮开销，并明确返回截断状态。
    static func visitFiles(
        pid: Int32, limit: Int = .max,
        visit: (Int32, vnode_fdinfowithpath, String, FileLockAccessMode) -> Void
    ) -> (inspected: Int, failed: Int, truncated: Bool)? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        errno = 0
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return size == 0 && errno == 0 ? (0, 0, false) : nil }
        let count = min(Int(size) / stride + 16, limit)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        errno = 0
        let actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(count * stride))
        guard actual > 0 else { return actual == 0 && errno == 0 ? (0, 0, false) : nil }
        var inspected = 0, failed = 0
        for fd in fds.prefix(Int(actual) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var vnode = vnode_fdinfowithpath()
            errno = 0
            let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode,
                                     Int32(MemoryLayout<vnode_fdinfowithpath>.stride))
            guard ret >= MemoryLayout<vnode_fdinfowithpath>.size else {
                if errno != EBADF && errno != ESRCH && errno != ENOENT { failed += 1 }
                continue
            }
            inspected += 1
            let flags = Int32(bitPattern: vnode.pfi.fi_openflags)
            let mode: FileLockAccessMode
            if flags & FWRITE == 0 { mode = .readOnly }
            else { mode = flags & FREAD == 0 ? .writeOnly : .readWrite }
            visit(fd.proc_fd, vnode, extractPath(from: vnode.pvip.vip_path), mode)
        }
        return (inspected, failed, Int(actual) / stride == count)
    }

    private static func normalizedTargetPaths(for rawPath: String) -> [String] {
        var result: [String] = []
        func appendUnique(_ path: String) {
            let trimmed = stripTrailingSlash(path)
            guard !trimmed.isEmpty else { return }
            if !result.contains(trimmed) {
                result.append(trimmed)
            }
        }

        // 1. 优先用 POSIX realpath(3) 解析 /tmp -> /private/tmp、/var -> /private/var 及各类符号链接
        if let resolved = resolveRealPath(rawPath) {
            appendUnique(resolved)
        } else {
            // 若目标本身暂不可 realpath，尝试解析父目录再拼文件名
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            let parent = url.deletingLastPathComponent().path
            if let resolvedParent = resolveRealPath(parent) {
                let joined = URL(fileURLWithPath: resolvedParent).appendingPathComponent(url.lastPathComponent).path
                appendUnique(joined)
            }
        }

        // 2. 同时保留 standardized 路径作为兼容匹配项
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        appendUnique(standardized)

        // 3. 兼容 APFS firmlink 前缀 (/System/Volumes/Data)
        let firmlinkPrefix = "/System/Volumes/Data"
        for existing in result {
            if existing.hasPrefix(firmlinkPrefix + "/") {
                appendUnique(String(existing.dropFirst(firmlinkPrefix.count)))
            } else if existing.hasPrefix("/") {
                appendUnique(firmlinkPrefix + existing)
            }
        }
        return result
    }

    private static func resolveRealPath(_ path: String) -> String? {
        guard let cPtr = realpath(path, nil) else { return nil }
        defer { free(cPtr) }
        return String(cString: cPtr)
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var s = path
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    private static func pathMatchesAny(candidate: String, targets: [String]) -> Bool {
        let normalizedCandidate = stripTrailingSlash(candidate)
        guard !normalizedCandidate.isEmpty else { return false }
        for target in targets {
            if pathMatches(candidate: normalizedCandidate, target: target) {
                return true
            }
        }
        return false
    }

    private static func pathMatches(candidate: String, target: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if candidate == target { return true }
        let prefix = target == "/" ? "/" : (target + "/")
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
