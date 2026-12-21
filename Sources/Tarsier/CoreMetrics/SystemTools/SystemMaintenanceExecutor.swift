import Foundation
import TarsierFanCore

/// 网络、系统服务修复与访达效率开关底层执行器（无 UI 依赖，纯函数解析器便于单元测试）
enum SystemMaintenanceExecutor {

    // MARK: - 1. Network Tools

    static func flushDNSCache(installPrompt: String, adminPrompt: String) -> SystemToolExecutionOutcome {
        let res = FanControlService.executeMaintenanceSync(
            .flushDNS,
            installPrompt: installPrompt,
            fallbackPrompt: adminPrompt
        )
        switch res {
        case .success:
            return .succeeded(
                messageZh: "已刷新 macOS DNS 解析缓存",
                messageEn: "Flushed macOS DNS cache"
            )
        case .cancelled:
            return .cancelled
        case .failure(let message):
            return .failed(
                messageZh: "刷新 DNS 缓存失败：\(message)",
                messageEn: "Failed to flush DNS cache: \(message)"
            )
        }
    }

    /// 枚举当前启用的网络服务并查询 HTTP / HTTPS / SOCKS / PAC 系统代理状态（零权限）
    enum ProxyReadError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self { case .failed(let reason): return reason }
        }
    }

    static func inspectSystemProxies(
        read: ([String]) throws -> String = { arguments in
            let result = SystemToolCommandRunner.run("/usr/sbin/networksetup", arguments: arguments)
            guard result.exitCode == 0 else {
                throw ProxyReadError.failed(result.stderr.isEmpty ? "networksetup failed (\(result.exitCode))" : result.stderr)
            }
            return result.stdout
        }
    ) throws -> [SystemProxySnapshot] {
        let services = parseNetworkServices(try read(["-listallnetworkservices"]))
        guard !services.isEmpty else { throw ProxyReadError.failed("No network services found") }
        var snapshots: [SystemProxySnapshot] = []
        for service in services {
            func standard(_ flag: String) throws -> (enabled: Bool, endpoint: String?) {
                let text = try read([flag, service])
                guard let result = parseStandardProxyOutput(text) else { throw ProxyReadError.failed("Invalid proxy status for \(service)") }
                return result
            }
            let http = try standard("-getwebproxy")
            let https = try standard("-getsecurewebproxy")
            let socks = try standard("-getsocksfirewallproxy")
            guard let pac = parseAutoProxyOutput(try read(["-getautoproxyurl", service])) else {
                throw ProxyReadError.failed("Invalid PAC status for \(service)")
            }

            var snap = SystemProxySnapshot(serviceName: service)
            snap.httpEnabled = http.enabled
            snap.httpEndpoint = http.endpoint
            snap.httpsEnabled = https.enabled
            snap.httpsEndpoint = https.endpoint
            snap.socksEnabled = socks.enabled
            snap.socksEndpoint = socks.endpoint
            snap.autoProxyEnabled = pac.enabled
            snap.autoProxyURL = pac.url
            snapshots.append(snap)
        }

        // 存在活跃代理的服务排前面，其次 Wi-Fi 优先
        snapshots.sort { a, b in
            if a.hasAnyActiveProxy != b.hasAnyActiveProxy { return a.hasAnyActiveProxy }
            if (a.serviceName == "Wi-Fi") != (b.serviceName == "Wi-Fi") { return a.serviceName == "Wi-Fi" }
            return a.serviceName.localizedCaseInsensitiveCompare(b.serviceName) == .orderedAscending
        }
        return snapshots
    }

    /// 一键关闭所有存在活跃系统代理的服务（执行前重新读取有效配置）
    static func clearSystemProxies(
        snapshots: [SystemProxySnapshot],
        installPrompt: String,
        adminPrompt: String
    ) -> SystemToolExecutionOutcome {
        let targets = snapshots.filter(\.hasAnyActiveProxy)
        guard !targets.isEmpty else {
            return .succeeded(
                messageZh: "当前未检测到开启的系统代理，无需清理",
                messageEn: "No active system proxies detected"
            )
        }

        for snap in targets {
            let res = FanControlService.executeMaintenanceSync(
                .clearProxy(serviceName: snap.serviceName),
                installPrompt: installPrompt,
                fallbackPrompt: adminPrompt
            )
            switch res {
            case .success:
                continue
            case .cancelled:
                return .cancelled
            case .failure(let message):
                return .failed(
                    messageZh: "关闭 \(snap.serviceName) 代理失败：\(message)",
                    messageEn: "Failed to clear proxy on \(snap.serviceName): \(message)"
                )
            }
        }

        return .succeeded(
            messageZh: "已关闭 \(targets.count) 个网络服务的系统代理",
            messageEn: "Cleared system proxies on \(targets.count) network \(targets.count == 1 ? "service" : "services")"
        )
    }

    /// 关闭单个网络服务的系统代理（HTTP / HTTPS / SOCKS / PAC）
    static func clearSystemProxy(
        serviceName: String,
        installPrompt: String,
        adminPrompt: String
    ) -> SystemToolExecutionOutcome {
        let res = FanControlService.executeMaintenanceSync(
            .clearProxy(serviceName: serviceName),
            installPrompt: installPrompt,
            fallbackPrompt: adminPrompt
        )
        switch res {
        case .success:
            return .succeeded(
                messageZh: "已关闭 \(serviceName) 的系统代理",
                messageEn: "Cleared system proxies on \(serviceName)"
            )
        case .cancelled:
            return .cancelled
        case .failure(let message):
            return .failed(
                messageZh: "关闭 \(serviceName) 代理失败：\(message)",
                messageEn: "Failed to clear proxy on \(serviceName): \(message)"
            )
        }
    }

    /// 重启 Wi-Fi 网卡（先关再开，自动重新建立无线连接与 DHCP 租约）
    static func restartWiFi() -> SystemToolExecutionOutcome {
        let portsRes = SystemToolCommandRunner.run("/usr/sbin/networksetup", arguments: ["-listallhardwareports"])
        let device = parseWiFiDevice(from: portsRes.stdout) ?? "en0"

        let offRes = SystemToolCommandRunner.run("/usr/sbin/networksetup", arguments: ["-setairportpower", device, "off"])
        guard offRes.exitCode == 0 else {
            let msg = offRes.stderr.isEmpty ? offRes.stdout : offRes.stderr
            return .failed(
                messageZh: "关闭 Wi-Fi (\(device)) 失败：\(msg)",
                messageEn: "Failed to turn off Wi-Fi (\(device)): \(msg)"
            )
        }

        Thread.sleep(forTimeInterval: 0.9)

        let onRes = SystemToolCommandRunner.run("/usr/sbin/networksetup", arguments: ["-setairportpower", device, "on"])
        if onRes.exitCode == 0 {
            return .succeeded(
                messageZh: "已重启 Wi-Fi (\(device))，正在重新连接网络",
                messageEn: "Restarted Wi-Fi (\(device)) — reconnecting"
            )
        }
        let msg = onRes.stderr.isEmpty ? onRes.stdout : onRes.stderr
        return .failed(
            messageZh: "重新开启 Wi-Fi (\(device)) 失败：\(msg)",
            messageEn: "Failed to turn Wi-Fi (\(device)) back on: \(msg)"
        )
    }

    // MARK: - 2. System Service Recovery

    static func restartFinder() -> SystemToolExecutionOutcome {
        let res = SystemToolCommandRunner.run("/usr/bin/killall", arguments: ["Finder"])
        if res.exitCode == 0 {
            return .succeeded(messageZh: "已重启访达 (Finder)", messageEn: "Finder restarted")
        }
        return .failed(
            messageZh: "重启访达失败：\(res.stderr.isEmpty ? res.stdout : res.stderr)",
            messageEn: "Failed to restart Finder: \(res.stderr.isEmpty ? res.stdout : res.stderr)"
        )
    }

    static func restartDock() -> SystemToolExecutionOutcome {
        let res = SystemToolCommandRunner.run("/usr/bin/killall", arguments: ["Dock"])
        if res.exitCode == 0 {
            return .succeeded(messageZh: "已重启程序坞 (Dock)", messageEn: "Dock restarted")
        }
        return .failed(
            messageZh: "重启程序坞失败：\(res.stderr.isEmpty ? res.stdout : res.stderr)",
            messageEn: "Failed to restart Dock: \(res.stderr.isEmpty ? res.stdout : res.stderr)"
        )
    }

    static func restartCoreAudio(installPrompt: String, adminPrompt: String) -> SystemToolExecutionOutcome {
        let res = FanControlService.executeMaintenanceSync(
            .restartCoreAudio,
            installPrompt: installPrompt,
            fallbackPrompt: adminPrompt
        )
        switch res {
        case .success:
            return .succeeded(
                messageZh: "已重启音频服务 (CoreAudio)",
                messageEn: "CoreAudio service restarted"
            )
        case .cancelled:
            return .cancelled
        case .failure(let message):
            return .failed(
                messageZh: "重启音频服务失败：\(message)",
                messageEn: "Failed to restart CoreAudio: \(message)"
            )
        }
    }

    static func restartBluetooth(installPrompt: String, adminPrompt: String) -> SystemToolExecutionOutcome {
        let res = FanControlService.executeMaintenanceSync(
            .restartBluetooth,
            installPrompt: installPrompt,
            fallbackPrompt: adminPrompt
        )
        switch res {
        case .success:
            return .succeeded(
                messageZh: "已重启系统蓝牙守护进程",
                messageEn: "Bluetooth daemon restarted"
            )
        case .cancelled:
            return .cancelled
        case .failure(let message):
            return .failed(
                messageZh: "重启蓝牙服务失败：\(message)",
                messageEn: "Failed to restart Bluetooth: \(message)"
            )
        }
    }

    static func rebuildLaunchServices(
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> SystemToolExecutionOutcome {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        guard isExecutable(lsregister) else {
            return .failed(
                messageZh: "未找到系统 lsregister 工具",
                messageEn: "System lsregister utility not found"
            )
        }

        // Apple removed `-kill` in modern macOS; use `-gc` + domain rescan instead.
        let gcRes = run(lsregister, ["-gc"], 30)
        guard gcRes.exitCode == 0 else {
            let msg = gcRes.stderr.isEmpty ? gcRes.stdout : gcRes.stderr
            return .failed(
                messageZh: "清理 LaunchServices 过期条目失败：\(msg)",
                messageEn: "Failed to garbage-collect LaunchServices: \(msg)"
            )
        }

        var rescanRes = run(lsregister, ["-r", "-all", "local,system,user"], 45)
        if rescanRes.exitCode != 0 {
            let errText = rescanRes.stderr.isEmpty ? rescanRes.stdout : rescanRes.stderr
            let lower = errText.lowercased()
            if lower.contains("unknown option") || lower.contains("unrecognized option") || lower.contains("invalid option") {
                rescanRes = run(lsregister, ["-r", "-domain", "local", "-domain", "system", "-domain", "user"], 45)
            }
        }

        if rescanRes.exitCode == 0 {
            _ = run("/usr/bin/killall", ["Finder"], 10)
            return .succeeded(
                messageZh: "已清理并重建「打开方式」数据库，已刷新访达",
                messageEn: "LaunchServices cleaned, rescanned, and Finder refreshed"
            )
        }
        let msg = rescanRes.stderr.isEmpty ? rescanRes.stdout : rescanRes.stderr
        return .failed(
            messageZh: "重建 LaunchServices 失败：\(msg)",
            messageEn: "Failed to rebuild LaunchServices: \(msg)"
        )
    }

    // MARK: - 3. Finder Tweaks (Defaults Read / Write)

    static func readIsDesktopIconsHidden() -> Bool {
        let res = SystemToolCommandRunner.run("/usr/bin/defaults", arguments: ["read", "com.apple.finder", "CreateDesktop"])
        guard res.exitCode == 0 else { return false }
        return parseDefaultsBool(res.stdout) == false
    }

    static func setDesktopIconsHidden(_ hidden: Bool) -> SystemToolExecutionOutcome {
        let createDesktopVal = hidden ? "false" : "true"
        let res = SystemToolCommandRunner.run(
            "/usr/bin/defaults",
            arguments: ["write", "com.apple.finder", "CreateDesktop", "-bool", createDesktopVal]
        )
        guard res.exitCode == 0 else {
            return .failed(
                messageZh: "更新桌面显示偏好失败：\(res.stderr)",
                messageEn: "Failed to update desktop icon preference: \(res.stderr)"
            )
        }
        _ = SystemToolCommandRunner.run("/usr/bin/killall", arguments: ["Finder"])
        return hidden
            ? .succeeded(messageZh: "已隐藏桌面图标（演示模式）", messageEn: "Desktop icons hidden")
            : .succeeded(messageZh: "已恢复显示桌面图标", messageEn: "Desktop icons restored")
    }

    static func readShowHiddenFiles() -> Bool {
        let res = SystemToolCommandRunner.run("/usr/bin/defaults", arguments: ["read", "com.apple.finder", "AppleShowAllFiles"])
        guard res.exitCode == 0 else { return false }
        return parseDefaultsBool(res.stdout) == true
    }

    static func setShowHiddenFiles(_ show: Bool) -> SystemToolExecutionOutcome {
        let val = show ? "true" : "false"
        let res = SystemToolCommandRunner.run(
            "/usr/bin/defaults",
            arguments: ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", val]
        )
        guard res.exitCode == 0 else {
            return .failed(
                messageZh: "更新隐藏文件显示偏好失败：\(res.stderr)",
                messageEn: "Failed to update hidden files preference: \(res.stderr)"
            )
        }
        _ = SystemToolCommandRunner.run("/usr/bin/killall", arguments: ["Finder"])
        return show
            ? .succeeded(messageZh: "已在访达中显示隐藏文件", messageEn: "Hidden files are now visible in Finder")
            : .succeeded(messageZh: "已恢复隐藏系统/点开头文件", messageEn: "Hidden files are now hidden in Finder")
    }

    // MARK: - Pure Output Parsers (Testable)

    static func parseNetworkServices(_ output: String) -> [String] {
        output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && !line.hasPrefix("An asterisk")
                    && !line.hasPrefix("*")
            }
    }

    private static func proxyEnabled(_ output: String) -> Bool? {
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("Enabled:") else { continue }
            switch line.dropFirst("Enabled:".count).trimmingCharacters(in: .whitespaces).lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    static func parseStandardProxyOutput(_ output: String) -> (enabled: Bool, endpoint: String?)? {
        guard let enabled = proxyEnabled(output) else { return nil }
        var server = ""
        var port = ""

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Server:") {
                server = line.dropFirst("Server:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.hasPrefix("Port:") {
                port = line.dropFirst("Port:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let endpoint: String?
        if !server.isEmpty && !port.isEmpty && port != "0" {
            endpoint = "\(server):\(port)"
        } else if !server.isEmpty {
            endpoint = server
        } else {
            endpoint = nil
        }
        return (enabled, endpoint)
    }

    static func parseAutoProxyOutput(_ output: String) -> (enabled: Bool, url: String?)? {
        guard let enabled = proxyEnabled(output) else { return nil }
        var url: String? = nil

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("URL:") {
                let raw = line.dropFirst("URL:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty && raw != "(null)" {
                    url = raw
                }
            }
        }
        return (enabled, url)
    }

    static func parseWiFiDevice(from hardwarePortsOutput: String) -> String? {
        let lines = hardwarePortsOutput.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var inWiFiBlock = false
        for line in lines {
            if line.hasPrefix("Hardware Port:") {
                let lower = line.lowercased()
                inWiFiBlock = lower.contains("wi-fi") || lower.contains("airport")
            } else if inWiFiBlock, let range = line.range(of: "Device:") {
                let dev = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !dev.isEmpty { return dev }
            }
        }
        return nil
    }

    static func parseDefaultsBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return nil
        }
    }
}
