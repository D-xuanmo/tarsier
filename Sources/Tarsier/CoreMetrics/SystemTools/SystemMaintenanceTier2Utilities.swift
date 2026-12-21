import Foundation
import AppKit
import Darwin
import TarsierFanCore

/// 第二梯队免密实用工具执行器：.DS_Store 防生成与清理、本机网络速查与分段连通性自检、深浅色外观切换、剪贴板清理与立即息屏。
extension SystemMaintenanceExecutor {

    // MARK: - 8. .DS_Store Preferences & Directory Cleaner

    static let dsStoreUSBKey = "DSDontWriteUSBStores"
    static let dsStoreNetworkKey = "DSDontWriteNetworkStores"

    static func readDSStorePreferences(
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> DSStorePreferences {
        let usbRes = run("/usr/bin/defaults", ["read", "com.apple.desktopservices", dsStoreUSBKey], 5)
        let netRes = run("/usr/bin/defaults", ["read", "com.apple.desktopservices", dsStoreNetworkKey], 5)
        let usb = usbRes.exitCode == 0 ? (parseDefaultsBool(usbRes.stdout) ?? false) : false
        let net = netRes.exitCode == 0 ? (parseDefaultsBool(netRes.stdout) ?? false) : false
        return DSStorePreferences(dontWriteUSBStores: usb, dontWriteNetworkStores: net)
    }

    static func setDSStorePreference(
        key: String,
        enabled: Bool,
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> SystemToolExecutionOutcome {
        guard key == dsStoreUSBKey || key == dsStoreNetworkKey else {
            return .failed(messageZh: "不支持的偏好键名", messageEn: "Unsupported preference key")
        }
        let val = enabled ? "true" : "false"
        let res = run("/usr/bin/defaults", ["write", "com.apple.desktopservices", key, "-bool", val], 5)
        guard res.exitCode == 0 else {
            let err = res.stderr.isEmpty ? res.stdout : res.stderr
            return .failed(
                messageZh: "更新 .DS_Store 偏好失败：\(err)",
                messageEn: "Failed to update .DS_Store preference: \(err)"
            )
        }
        if key == dsStoreUSBKey {
            return enabled
                ? .succeeded(messageZh: "已禁止在 U 盘 / 外接卷生成 .DS_Store", messageEn: "Disabled .DS_Store on USB/external volumes")
                : .succeeded(messageZh: "已恢复在 U 盘 / 外接卷生成 .DS_Store", messageEn: "Re-enabled .DS_Store on USB/external volumes")
        }
        return enabled
            ? .succeeded(messageZh: "已禁止在网络卷生成 .DS_Store", messageEn: "Disabled .DS_Store on network volumes")
            : .succeeded(messageZh: "已恢复在网络卷生成 .DS_Store", messageEn: "Re-enabled .DS_Store on network volumes")
    }

    static func scanDSStores(in rawPath: String) -> DSStoreScanResult? {
        let norm = StorageActionService.normalizedPath(rawPath)
        guard !norm.isEmpty else { return nil }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: norm, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let displayName = (norm as NSString).lastPathComponent
        if isProtectedQuarantineTarget(norm) {
            return DSStoreScanResult(
                directoryPath: norm,
                displayName: displayName,
                filePaths: [],
                totalBytes: 0,
                isProtectedSystemPath: true
            )
        }

        let rootURL = URL(fileURLWithPath: norm, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return nil
        }

        var matchedPaths: [String] = []
        var totalBytes: UInt64 = 0

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)) else {
                continue
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true && fileURL.lastPathComponent == ".DS_Store" {
                matchedPaths.append(fileURL.path)
                totalBytes &+= UInt64(max(0, values.fileSize ?? 0))
            }
        }

        matchedPaths.sort()
        return DSStoreScanResult(
            directoryPath: norm,
            displayName: displayName,
            filePaths: matchedPaths,
            totalBytes: totalBytes,
            isProtectedSystemPath: false
        )
    }

    static func cleanDSStores(paths: [String], directoryPath: String) -> SystemToolExecutionOutcome {
        let normDir = StorageActionService.normalizedPath(directoryPath)
        guard !normDir.isEmpty, !isProtectedQuarantineTarget(normDir) else {
            return .failed(
                messageZh: "受系统保护的目录，已拒绝清理 .DS_Store",
                messageEn: "System-protected directory — cleanup refused"
            )
        }

        guard !paths.isEmpty else {
            return .succeeded(
                messageZh: "未发现需要清理的 .DS_Store 文件",
                messageEn: "No .DS_Store files to remove"
            )
        }

        var removedCount = 0
        var failedCount = 0
        let fm = FileManager.default

        for raw in paths {
            let normFile = StorageActionService.normalizedPath(raw)
            guard normFile.hasSuffix("/.DS_Store"),
                  !isProtectedQuarantineTarget(normFile),
                  normFile.hasPrefix(normDir + "/") else {
                failedCount += 1
                continue
            }
            do {
                try fm.removeItem(atPath: normFile)
                removedCount += 1
            } catch {
                failedCount += 1
            }
        }

        if failedCount == 0 {
            return .succeeded(
                messageZh: "已清理 \(removedCount) 个 .DS_Store 文件",
                messageEn: "Removed \(removedCount) .DS_Store \(removedCount == 1 ? "file" : "files")"
            )
        }
        if removedCount == 0 {
            return .failed(
                messageZh: "未能删除 .DS_Store 文件（\(failedCount) 个失败，请检查目录写入权限）",
                messageEn: "Failed to remove .DS_Store files (\(failedCount) failed — check write permissions)"
            )
        }
        return .failed(
            messageZh: "已清理 \(removedCount) 个 .DS_Store，另有 \(failedCount) 个删除失败",
            messageEn: "Removed \(removedCount) .DS_Store files; \(failedCount) failed"
        )
    }

    // MARK: - 9. Local Network Snapshot & Manual Connectivity Probe

    static func parseDefaultRoute(_ output: String) -> (interface: String?, gateway: String?) {
        var iface: String? = nil
        var gateway: String? = nil

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("interface:") {
                let val = line.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { iface = val }
            } else if line.hasPrefix("gateway:") {
                let val = line.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { gateway = val }
            }
        }
        return (iface, gateway)
    }

    static func parseScutilDNS(_ output: String) -> [String] {
        var primaryServers: [String] = []
        var fallbackServers: [String] = []
        var inResolver1 = false

        func appendUnique(_ server: String, to list: inout [String]) {
            if !list.contains(server) {
                list.append(server)
            }
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("resolver #") {
                inResolver1 = (line == "resolver #1" || line.hasPrefix("resolver #1 "))
                continue
            }
            if line.hasPrefix("nameserver["), let colonRange = line.range(of: ":") {
                let ip = line[colonRange.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !ip.isEmpty else { continue }
                if inResolver1 {
                    appendUnique(ip, to: &primaryServers)
                } else {
                    appendUnique(ip, to: &fallbackServers)
                }
            }
        }

        return primaryServers.isEmpty ? fallbackServers : primaryServers
    }

    static func parsePingLatencyMs(_ output: String) -> Int? {
        guard let range = output.range(of: "time=") else { return nil }
        let tail = output[range.upperBound...]
        let numberPart = tail.prefix { $0.isNumber || $0 == "." }
        guard let ms = Double(numberPart) else { return nil }
        return max(1, Int(round(ms)))
    }

    static func inspectLocalNetworkSnapshot() -> NetworkSnapshot {
        let routeRes = SystemToolCommandRunner.run("/sbin/route", arguments: ["-n", "get", "default"], timeout: 3)
        let route: (interface: String?, gateway: String?) = routeRes.exitCode == 0 ? parseDefaultRoute(routeRes.stdout) : (interface: nil, gateway: nil)

        var ipv4Map: [String: String] = [:]
        var ipv6Map: [String: String] = [:]
        var vpnInterfaces: [String] = []

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            defer { freeifaddrs(ifaddrPtr) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let addr = cursor {
                let name = String(cString: addr.pointee.ifa_name)
                let flags = Int32(addr.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0

                if isUp && !isLoopback, let sa = addr.pointee.ifa_addr {
                    let family = sa.pointee.sa_family
                    if family == UInt8(AF_INET) {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(cString: host)
                            ipv4Map[name] = ip
                            if name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("ipsec") {
                                if !vpnInterfaces.contains(name) {
                                    vpnInterfaces.append(name)
                                }
                            }
                        }
                    } else if family == UInt8(AF_INET6) {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip6 = String(cString: host)
                            if ipv6Map[name] == nil || (!ip6.hasPrefix("fe80:") && (ipv6Map[name]?.hasPrefix("fe80:") ?? false)) {
                                ipv6Map[name] = ip6.components(separatedBy: "%").first ?? ip6
                            }
                        }
                    }
                }
                cursor = addr.pointee.ifa_next
            }
        }

        let chosenInterface: String? = {
            if let routeIface = route.interface, !routeIface.isEmpty {
                return routeIface
            }
            return ipv4Map.keys.filter { $0.hasPrefix("en") }.sorted().first
        }()

        let dnsRes = SystemToolCommandRunner.run("/usr/sbin/scutil", arguments: ["--dns"], timeout: 3)
        let dnsServers = dnsRes.exitCode == 0 ? parseScutilDNS(dnsRes.stdout) : []
        vpnInterfaces.sort()

        return NetworkSnapshot(
            primaryInterface: chosenInterface,
            localIPv4: chosenInterface.flatMap { ipv4Map[$0] },
            localIPv6: chosenInterface.flatMap { ipv6Map[$0] },
            gateway: route.gateway,
            dnsServers: dnsServers,
            vpnInterfaces: vpnInterfaces,
            capturedAt: Date()
        )
    }

    static func runConnectivityProbe(snapshot: NetworkSnapshot) -> ConnectivityProbeReport {
        var stages: [ConnectivityStageResult] = []

        // Stage 1: Default Gateway Ping
        if let gw = snapshot.gateway, !gw.isEmpty {
            let pingRes = SystemToolCommandRunner.run("/sbin/ping", arguments: ["-c", "1", "-t", "2", gw], timeout: 3)
            if pingRes.exitCode == 0 {
                let latency = parsePingLatencyMs(pingRes.stdout)
                stages.append(
                    ConnectivityStageResult(
                        id: "gateway",
                        titleZh: "局域网网关",
                        titleEn: "Gateway",
                        status: .passed,
                        latencyMs: latency,
                        detailZh: "已连通 \(gw)",
                        detailEn: "Reachable \(gw)"
                    )
                )
            } else {
                stages.append(
                    ConnectivityStageResult(
                        id: "gateway",
                        titleZh: "局域网网关",
                        titleEn: "Gateway",
                        status: .failed,
                        latencyMs: nil,
                        detailZh: "无法 ping 通 \(gw)（部分路由器可能禁用了 ICMP）",
                        detailEn: "No reply from \(gw) (some routers block ICMP)"
                    )
                )
            }
        } else {
            stages.append(
                ConnectivityStageResult(
                    id: "gateway",
                    titleZh: "局域网网关",
                    titleEn: "Gateway",
                    status: .failed,
                    latencyMs: nil,
                    detailZh: "未检测到默认网关",
                    detailEn: "No default gateway detected"
                )
            )
        }

        // Stage 2: DNS Resolution (apple.com)
        var resolvedAddress: String? = nil
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var resultList: UnsafeMutablePointer<addrinfo>?
        let dnsStart = CFAbsoluteTimeGetCurrent()
        let gaiStatus = getaddrinfo("apple.com", "443", &hints, &resultList)
        let dnsLatency = max(1, Int(round((CFAbsoluteTimeGetCurrent() - dnsStart) * 1000.0)))

        if gaiStatus == 0, let firstInfo = resultList {
            defer { freeaddrinfo(resultList) }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(firstInfo.pointee.ai_addr, firstInfo.pointee.ai_addrlen, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                resolvedAddress = String(cString: hostBuf)
            }
            stages.append(
                ConnectivityStageResult(
                    id: "dns",
                    titleZh: "DNS 域名解析",
                    titleEn: "DNS Lookup",
                    status: .passed,
                    latencyMs: dnsLatency,
                    detailZh: resolvedAddress.map { "apple.com → \($0)" } ?? "apple.com 解析成功",
                    detailEn: resolvedAddress.map { "apple.com → \($0)" } ?? "Resolved apple.com"
                )
            )

            // Stage 3: External TCP 443 Handshake
            let tcpResult = probeTCPHandshake(info: firstInfo.pointee, timeoutMs: 3000)
            if tcpResult.connected {
                stages.append(
                    ConnectivityStageResult(
                        id: "external",
                        titleZh: "外网 TCP 443",
                        titleEn: "External TCP 443",
                        status: .passed,
                        latencyMs: tcpResult.latencyMs,
                        detailZh: "HTTPS 端口握手成功",
                        detailEn: "TCP handshake succeeded on port 443"
                    )
                )
            } else {
                stages.append(
                    ConnectivityStageResult(
                        id: "external",
                        titleZh: "外网 TCP 443",
                        titleEn: "External TCP 443",
                        status: .failed,
                        latencyMs: nil,
                        detailZh: tcpResult.errorMessage ?? "连接超时或被拒绝",
                        detailEn: tcpResult.errorMessage ?? "Connection timed out or refused"
                    )
                )
            }
        } else {
            let errText = String(cString: gai_strerror(gaiStatus))
            stages.append(
                ConnectivityStageResult(
                    id: "dns",
                    titleZh: "DNS 域名解析",
                    titleEn: "DNS Lookup",
                    status: .failed,
                    latencyMs: dnsLatency,
                    detailZh: "解析 apple.com 失败（\(errText)）",
                    detailEn: "Failed to resolve apple.com (\(errText))"
                )
            )
            stages.append(
                ConnectivityStageResult(
                    id: "external",
                    titleZh: "外网 TCP 443",
                    titleEn: "External TCP 443",
                    status: .skipped,
                    latencyMs: nil,
                    detailZh: "DNS 解析失败，已跳过 TCP 握手",
                    detailEn: "Skipped because DNS lookup failed"
                )
            )
        }

        let summary = summarizeConnectivityProbe(stages: stages)
        return ConnectivityProbeReport(
            stages: stages,
            summaryZh: summary.summaryZh,
            summaryEn: summary.summaryEn,
            allPassed: summary.allPassed,
            timestamp: Date()
        )
    }

    static func summarizeConnectivityProbe(
        stages: [ConnectivityStageResult]
    ) -> (summaryZh: String, summaryEn: String, allPassed: Bool) {
        let gwPassed = stages.first(where: { $0.id == "gateway" })?.status == .passed
        let dnsPassed = stages.first(where: { $0.id == "dns" })?.status == .passed
        let extPassed = stages.first(where: { $0.id == "external" })?.status == .passed

        if gwPassed && dnsPassed && extPassed {
            return (
                "网关、DNS 与外网 HTTPS 连通均正常。",
                "Gateway, DNS, and external HTTPS connectivity all passed.",
                true
            )
        }
        if dnsPassed && extPassed && !gwPassed {
            return (
                "外网访问正常（网关可能禁用了 ping 响应）。",
                "External connectivity works (gateway may block ICMP ping).",
                false
            )
        }
        if !gwPassed && !dnsPassed {
            return (
                "局域网网关与 DNS 均不通，建议检查 Wi-Fi 连接或尝试「重启 Wi-Fi」。",
                "Gateway and DNS are unreachable — check Wi-Fi or try Restart Wi-Fi.",
                false
            )
        }
        if !dnsPassed {
            return (
                "DNS 解析失败，建议尝试「刷新 DNS 缓存」或检查系统代理与 DNS 设置。",
                "DNS resolution failed — try Flush DNS or check proxy/DNS settings.",
                false
            )
        }
        return (
            "DNS 正常但外网 443 握手失败，建议排查代理软件残留或防火墙拦截。",
            "DNS works, but external TCP 443 failed — check stale proxies or firewall rules.",
            false
        )
    }

    private static func probeTCPHandshake(
        info: addrinfo,
        timeoutMs: Int32
    ) -> (connected: Bool, latencyMs: Int?, errorMessage: String?) {
        let fd = Darwin.socket(info.ai_family, info.ai_socktype, info.ai_protocol)
        guard fd >= 0 else {
            return (false, nil, "socket() failed")
        }
        defer { Darwin.close(fd) }

        let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let start = CFAbsoluteTimeGetCurrent()
        let rc = Darwin.connect(fd, info.ai_addr, info.ai_addrlen)
        if rc == 0 {
            let ms = max(1, Int(round((CFAbsoluteTimeGetCurrent() - start) * 1000.0)))
            return (true, ms, nil)
        }
        guard errno == EINPROGRESS else {
            return (false, nil, String(cString: strerror(errno)))
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRc = Darwin.poll(&pfd, 1, timeoutMs)
        let elapsedMs = max(1, Int(round((CFAbsoluteTimeGetCurrent() - start) * 1000.0)))
        if pollRc == 0 {
            return (false, nil, "Timed out after \(timeoutMs / 1000)s")
        }
        if pollRc < 0 {
            return (false, nil, String(cString: strerror(errno)))
        }

        var sockErr: Int32 = 0
        var sockErrLen = socklen_t(MemoryLayout<Int32>.size)
        if Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &sockErrLen) != 0 {
            return (false, nil, String(cString: strerror(errno)))
        }
        if sockErr != 0 {
            return (false, nil, String(cString: strerror(sockErr)))
        }
        return (true, elapsedMs, nil)
    }

    // MARK: - 10. Dark / Light Appearance Toggle

    static func parseSystemDarkModeOutput(exitCode: Int32, stdout: String) -> Bool {
        guard exitCode == 0 else { return false }
        return stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dark"
    }

    static func readIsSystemDarkMode(
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> Bool {
        let res = run("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"], 5)
        return parseSystemDarkModeOutput(exitCode: res.exitCode, stdout: res.stdout)
    }

    static func setSystemDarkMode(
        _ dark: Bool,
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> SystemToolExecutionOutcome {
        let value = dark ? "true" : "false"
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
        let res = run("/usr/bin/osascript", ["-e", script], 10)
        if res.exitCode == 0 {
            return dark
                ? .succeeded(messageZh: "已切换至深色外观", messageEn: "Switched to Dark Mode")
                : .succeeded(messageZh: "已切换至浅色外观", messageEn: "Switched to Light Mode")
        }

        let errMsg = res.stderr.isEmpty ? res.stdout : res.stderr
        if errMsg.contains("-1743") || errMsg.localizedCaseInsensitiveContains("Not authorized") {
            return .failed(
                messageZh: "需要在「系统设置 → 隐私与安全性 → 自动化」中允许 Tarsier 控制「系统事件」",
                messageEn: "Allow Tarsier to control System Events in System Settings → Privacy & Security → Automation"
            )
        }
        return .failed(
            messageZh: "切换外观失败：\(errMsg)",
            messageEn: "Failed to switch appearance: \(errMsg)"
        )
    }

    // MARK: - 11. Clipboard Clean & Plain Text Strip

    @MainActor
    static func clearClipboard() -> SystemToolExecutionOutcome {
        NSPasteboard.general.clearContents()
        return .succeeded(
            messageZh: "已清空剪贴板",
            messageEn: "Clipboard cleared"
        )
    }

    @MainActor
    static func stripClipboardFormatting() -> SystemToolExecutionOutcome {
        let pasteboard = NSPasteboard.general
        guard let plainText = pasteboard.string(forType: .string), !plainText.isEmpty else {
            return .failed(
                messageZh: "当前剪贴板中没有文本内容",
                messageEn: "No text found in clipboard"
            )
        }
        pasteboard.clearContents()
        pasteboard.setString(plainText, forType: .string)
        return .succeeded(
            messageZh: "已清除富文本格式，仅保留纯文本",
            messageEn: "Clipboard converted to plain text"
        )
    }

    // MARK: - 12. Display Sleep Now

    static func sleepDisplayNow(
        delaySeconds: TimeInterval = 0.35,
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> SystemToolExecutionOutcome {
        if delaySeconds > 0 {
            Thread.sleep(forTimeInterval: delaySeconds)
        }
        let res = run("/usr/bin/pmset", ["displaysleepnow"], 5)
        if res.exitCode == 0 {
            return .succeeded(
                messageZh: "已关闭显示器（系统继续运行）",
                messageEn: "Display put to sleep (system stays awake)"
            )
        }
        let err = res.stderr.isEmpty ? res.stdout : res.stderr
        return .failed(
            messageZh: "关闭显示器失败：\(err)",
            messageEn: "Failed to sleep display: \(err)"
        )
    }

    // MARK: - 13. Lock Screen Now

    private static func defaultLockScreenImmediate() -> Bool {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else {
            return false
        }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "SACLockScreenImmediate") else {
            return false
        }
        typealias LockFunc = @convention(c) () -> Void
        let lock = unsafeBitCast(sym, to: LockFunc.self)
        lock()
        return true
    }

    static func lockScreenNow(
        invokeLock: () -> Bool = defaultLockScreenImmediate,
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> SystemToolExecutionOutcome {
        if invokeLock() {
            return .succeeded(messageZh: "已立即锁屏", messageEn: "Screen locked")
        }

        let script = "tell application \"System Events\" to keystroke \"q\" using {control down, command down}"
        let res = run("/usr/bin/osascript", ["-e", script], 5)
        if res.exitCode == 0 {
            return .succeeded(messageZh: "已立即锁屏", messageEn: "Screen locked")
        }
        let err = res.stderr.isEmpty ? res.stdout : res.stderr
        return .failed(
            messageZh: "立即锁屏失败：\(err)",
            messageEn: "Failed to lock screen: \(err)"
        )
    }
}
