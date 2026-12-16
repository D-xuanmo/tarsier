import Foundation

enum PlistPreviewResult: Sendable {
    case content(String)
    case unreadable(String)
    case unparseable

    @MainActor
    var localizedText: String {
        switch self {
        case .content(let str): return str
        case .unreadable(let path): return L10n.t("无法读取文件：\(path)", "Unable to read file: \(path)")
        case .unparseable: return L10n.t("无法解析配置内容", "Unable to parse plist contents")
        }
    }
}

enum StartupActionResult: Sendable, Equatable {
    case requiresAdmin
    case started(String)
    case stopped(String)
    case stoppedMultiple(Int)
    case cancelled
    case commandFailed(String)
    case launchError(String)

    @MainActor
    var localizedMessage: String {
        switch self {
        case .requiresAdmin:
            return L10n.t(
                "修改系统级服务需要管理员权限，当前暂不支持直接操作",
                "Modifying system-level services requires administrator privileges and is not supported directly"
            )
        case .started(let name):
            return L10n.t("已启动 \(name)", "Started \(name)")
        case .stopped(let name):
            return L10n.t("已停用 \(name)", "Stopped \(name)")
        case .stoppedMultiple(let count):
            return L10n.t(
                "已停用 \(count) 个守护服务",
                "Stopped \(count) managed \(count == 1 ? "service" : "services")"
            )
        case .cancelled:
            return ""
        case .commandFailed(let err):
            return L10n.t("操作失败：\(err)", "Operation failed: \(err)")
        case .launchError(let err):
            return err
        }
    }
}

final class StartupManager: Sendable {
    private static let genericExecutablePaths: Set<String> = [
        "/bin/sh",
        "/bin/bash",
        "/bin/zsh",
        "/bin/dash",
        "/usr/bin/env",
        "/usr/bin/open",
        "/usr/bin/osascript",
        "/usr/bin/python",
        "/usr/bin/python3",
        "/usr/bin/perl",
        "/usr/bin/ruby"
    ]

    static func normalizedPath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func enclosingAppBundlePath(for executablePath: String) -> String? {
        let normalized = normalizedPath(executablePath)
        guard let range = normalized.range(of: ".app/") else { return nil }
        return String(normalized[..<range.upperBound].dropLast())
    }

    static func isGenericExecutable(_ path: String) -> Bool {
        genericExecutablePaths.contains(normalizedPath(path))
    }

    static func isSafeLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.utf8.count <= 256 else { return false }
        return !label.contains(where: { ch in
            ch == "/" || ch == "\0" || ch == "\n" || ch == "\r" || ch.isWhitespace
        })
    }

    static func isSafePlistPath(
        _ path: String,
        scope: StartupScope,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Bool {
        guard path.hasSuffix(".plist"),
              !path.contains("\0"),
              !path.contains("\n"),
              !path.contains("\r") else {
            return false
        }
        let components = URL(fileURLWithPath: path).pathComponents
        guard !components.contains("..") else { return false }
        let normalized = normalizedPath(path)
        let allowedDir: String
        switch scope {
        case .userAgent:
            allowedDir = normalizedPath("\(homeDirectory)/Library/LaunchAgents") + "/"
        case .systemAgent:
            allowedDir = "/Library/LaunchAgents/"
        case .systemDaemon:
            allowedDir = "/Library/LaunchDaemons/"
        case .all:
            return false
        }
        return normalized.hasPrefix(allowedDir)
    }

    static func shellQuote(_ arg: String) -> String {
        "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func matchingStartupItems(
        for process: ProcessItem,
        in items: [StartupItem],
        includeSiblingBundleItems: Bool = false
    ) -> [StartupItem] {
        let procExec = normalizedPath(process.executablePath)
        let procHasSpecificExec = !procExec.isEmpty && !isGenericExecutable(procExec)
        let bundleRoot: String? = {
            if let bp = process.bundlePath, !bp.isEmpty {
                return normalizedPath(bp)
            }
            return enclosingAppBundlePath(for: procExec)
        }()
        let bundlePrefix = bundleRoot.map { $0 + "/" }

        var matched: [StartupItem] = []
        var seen: Set<String> = []

        for item in items {
            let itemProg = normalizedPath(item.program)
            let isDirectPid = (item.pid == process.pid)
            let isDirectExec = procHasSpecificExec && !itemProg.isEmpty && !isGenericExecutable(itemProg) && itemProg == procExec
            let isSameBundle = includeSiblingBundleItems && bundlePrefix.map { itemProg.hasPrefix($0) } == true
            if isDirectPid || isDirectExec || isSameBundle {
                if seen.insert(item.plistPath).inserted {
                    matched.append(item)
                }
            }
        }
        return matched
    }

    static func matchingStartupItems(
        for processes: [ProcessItem],
        in items: [StartupItem],
        includeSiblingBundleItems: Bool = true
    ) -> [StartupItem] {
        var matched: [StartupItem] = []
        var seen: Set<String> = []
        for proc in processes {
            for item in matchingStartupItems(for: proc, in: items, includeSiblingBundleItems: includeSiblingBundleItems) {
                if seen.insert(item.plistPath).inserted {
                    matched.append(item)
                }
            }
        }
        return matched
    }

    func scanStartupItems(liveProcesses: [ProcessItem] = []) -> [StartupItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let runningMap = fetchLaunchctlRunningMap()
        let liveByExec = Self.indexLiveProcessesByExecutable(liveProcesses)

        let dirs: [(path: String, scope: StartupScope)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .systemAgent),
            ("/Library/LaunchDaemons", .systemDaemon)
        ]

        var items: [StartupItem] = []

        for dir in dirs {
            guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for file in files where file.hasSuffix(".plist") {
                let fullPath = "\(dir.path)/\(file)"
                guard let data = fm.contents(atPath: fullPath),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                    continue
                }
                let label = (plist["Label"] as? String) ?? file.replacingOccurrences(of: ".plist", with: "")
                let program: String
                if let p = plist["Program"] as? String {
                    program = p
                } else if let args = plist["ProgramArguments"] as? [String], let first = args.first {
                    program = first
                } else {
                    program = fullPath
                }

                let disabledFlag = (plist["Disabled"] as? Bool) ?? false
                let runAtLoad = (plist["RunAtLoad"] as? Bool) ?? false
                let keepAlive: Bool
                if let boolVal = plist["KeepAlive"] as? Bool {
                    keepAlive = boolVal
                } else if let dictVal = plist["KeepAlive"] as? [String: Any] {
                    keepAlive = !dictVal.isEmpty
                } else {
                    keepAlive = false
                }
                let startInterval = plist["StartInterval"] as? Int

                var runningPid = runningMap[label]
                if runningPid == nil {
                    runningPid = Self.matchRunningPid(program: program, scope: dir.scope, liveByExec: liveByExec)
                }
                let display = label.components(separatedBy: ".").last ?? label

                items.append(StartupItem(
                    label: label,
                    displayName: display,
                    program: program,
                    plistPath: fullPath,
                    scope: dir.scope,
                    isEnabled: !disabledFlag,
                    isRunning: runningPid != nil,
                    pid: runningPid,
                    runAtLoad: runAtLoad,
                    keepAlive: keepAlive,
                    startInterval: startInterval
                ))
            }
        }

        return items.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    private static func indexLiveProcessesByExecutable(_ processes: [ProcessItem]) -> [String: [ProcessItem]] {
        var map: [String: [ProcessItem]] = [:]
        map.reserveCapacity(processes.count)
        for proc in processes {
            let path = normalizedPath(proc.executablePath)
            guard !path.isEmpty, !isGenericExecutable(path) else { continue }
            map[path, default: []].append(proc)
        }
        return map
    }

    private static func matchRunningPid(
        program: String,
        scope: StartupScope,
        liveByExec: [String: [ProcessItem]]
    ) -> Int32? {
        let normalized = normalizedPath(program)
        guard !normalized.isEmpty,
              !isGenericExecutable(normalized),
              let candidates = liveByExec[normalized],
              !candidates.isEmpty else {
            return nil
        }
        if scope == .systemDaemon {
            if let rootLaunchdChild = candidates.first(where: { $0.ppid == 1 && $0.uid == 0 }) {
                return rootLaunchdChild.pid
            }
            if let launchdChild = candidates.first(where: { $0.ppid == 1 }) {
                return launchdChild.pid
            }
            if let rootProc = candidates.first(where: { $0.uid == 0 }) {
                return rootProc.pid
            }
        } else {
            if let launchdChild = candidates.first(where: { $0.ppid == 1 }) {
                return launchdChild.pid
            }
        }
        return candidates.first?.pid
    }

    func readPlistPreview(path: String) -> PlistPreviewResult {
        guard let data = FileManager.default.contents(atPath: path) else {
            return .unreadable(path)
        }
        if let str = String(data: data, encoding: .utf8), str.contains("<plist") {
            return .content(str)
        }
        // 二进制 plist 转 XML 展示
        if let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let xmlData = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0),
           let xmlStr = String(data: xmlData, encoding: .utf8) {
            return .content(xmlStr)
        }
        return .unparseable
    }

    /// 对用户级 LaunchAgent 执行启停（供卸载器等非交互流程调用，不触发管理员授权弹窗）
    func setUserAgentEnabled(item: StartupItem, enabled: Bool) -> StartupActionResult {
        guard item.scope == .userAgent else {
            return .requiresAdmin
        }
        return runDirectLaunchctl(item: item, enabled: enabled, uid: getuid())
    }

    /// 对任意作用域的启动项/守护服务执行启停；系统级 LaunchDaemons/LaunchAgents 在需要时通过管理员授权执行。
    func setServiceEnabled(item: StartupItem, enabled: Bool, prompt: String) -> StartupActionResult {
        let uid = getuid()
        guard Self.isSafeLabel(item.label), Self.isSafePlistPath(item.plistPath, scope: item.scope) else {
            return .commandFailed("Invalid service label or plist path")
        }

        switch item.scope {
        case .userAgent:
            return runDirectLaunchctl(item: item, enabled: enabled, uid: uid)
        case .systemAgent:
            // 系统级 LaunchAgent 运行在当前用户的 gui/<uid> 域中，先尝试直接操作；权限不足再走管理员提权
            let direct = runDirectLaunchctl(item: item, enabled: enabled, uid: uid)
            if case .started = direct { return direct }
            if case .stopped = direct { return direct }
            return runPrivilegedToggle(item: item, enabled: enabled, uid: uid, prompt: prompt)
        case .systemDaemon:
            return runPrivilegedToggle(item: item, enabled: enabled, uid: uid, prompt: prompt)
        case .all:
            return .commandFailed("Unsupported service scope")
        }
    }

    /// 批量停用一组关联的启动项/守护服务（用户级先直接停，系统级合并为一次管理员授权）。
    func stopServices(_ items: [StartupItem], prompt: String) -> StartupActionResult {
        let uid = getuid()
        var uniqueItems: [StartupItem] = []
        var seen: Set<String> = []
        for item in items where Self.isSafeLabel(item.label) && Self.isSafePlistPath(item.plistPath, scope: item.scope) {
            if seen.insert(item.plistPath).inserted {
                uniqueItems.append(item)
            }
        }
        guard !uniqueItems.isEmpty else {
            return .commandFailed("No valid startup services to stop")
        }

        var stoppedCount = 0
        var privilegedItems: [StartupItem] = []

        for item in uniqueItems {
            switch item.scope {
            case .userAgent:
                if case .stopped = runDirectLaunchctl(item: item, enabled: false, uid: uid) {
                    stoppedCount += 1
                }
            case .systemAgent:
                if case .stopped = runDirectLaunchctl(item: item, enabled: false, uid: uid) {
                    stoppedCount += 1
                } else {
                    privilegedItems.append(item)
                }
            case .systemDaemon:
                privilegedItems.append(item)
            case .all:
                break
            }
        }

        if privilegedItems.isEmpty {
            if stoppedCount == 1, let only = uniqueItems.first {
                return .stopped(only.displayName)
            }
            return stoppedCount > 0 ? .stoppedMultiple(stoppedCount) : .commandFailed("Failed to stop services")
        }

        guard let shellCmd = Self.buildPrivilegedBatchStopShellCommand(items: privilegedItems, uid: uid) else {
            return stoppedCount > 0 ? .stoppedMultiple(stoppedCount) : .commandFailed("No valid privileged services")
        }

        let res = Self.runPrivilegedAppleScriptSync(shellCommand: shellCmd, prompt: prompt)
        switch res {
        case .success(let output):
            let parsed = Self.parseBatchStopOutput(output)
            let totalStopped = stoppedCount + (parsed?.stopped ?? 0)
            if totalStopped > 0 {
                if totalStopped == 1, uniqueItems.count == 1, let only = uniqueItems.first {
                    return .stopped(only.displayName)
                }
                return .stoppedMultiple(totalStopped)
            }
            return .commandFailed(output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Service could not be unloaded"
                : output.trimmingCharacters(in: .whitespacesAndNewlines))
        case .cancelled:
            return stoppedCount > 0 ? .stoppedMultiple(stoppedCount) : .cancelled
        case .failure(let msg):
            return stoppedCount > 0 ? .stoppedMultiple(stoppedCount) : .commandFailed(msg)
        }
    }

    static func buildPrivilegedToggleShellCommand(item: StartupItem, enabled: Bool, uid: uid_t) -> String? {
        guard isSafeLabel(item.label), isSafePlistPath(item.plistPath, scope: item.scope) else { return nil }
        let domain = item.scope == .systemDaemon ? "system" : "gui/\(uid)"
        let target = shellQuote("\(domain)/\(item.label)")
        let plist = shellQuote(item.plistPath)
        let domainQuoted = shellQuote(domain)

        if enabled {
            return [
                "(/bin/launchctl enable \(target) >/dev/null 2>&1 || true)",
                "(/bin/launchctl bootstrap \(domainQuoted) \(plist) || (/bin/launchctl print \(target) >/dev/null 2>&1 && /bin/launchctl kickstart -k \(target)))"
            ].joined(separator: "; ")
        } else {
            return [
                "(/bin/launchctl bootout \(target) >/dev/null 2>&1 || /bin/launchctl bootout \(domainQuoted) \(plist) >/dev/null 2>&1 || true)",
                "(/bin/launchctl disable \(target) >/dev/null 2>&1 || true)",
                "i=0; while /bin/launchctl print \(target) >/dev/null 2>&1 && [ $i -lt 15 ]; do /bin/sleep 0.1; i=$((i + 1)); done",
                "if /bin/launchctl print \(target) >/dev/null 2>&1; then echo \"Still loaded: \(item.label)\" >&2; exit 1; fi"
            ].joined(separator: "; ")
        }
    }

    static func buildPrivilegedBatchStopShellCommand(items: [StartupItem], uid: uid_t) -> String? {
        var valid: [StartupItem] = []
        var seen: Set<String> = []
        for item in items where isSafeLabel(item.label) && isSafePlistPath(item.plistPath, scope: item.scope) {
            if seen.insert(item.plistPath).inserted {
                valid.append(item)
            }
        }
        guard !valid.isEmpty else { return nil }

        var parts: [String] = ["stopped=0; failed=0"]
        for item in valid {
            let domain = item.scope == .systemDaemon ? "system" : "gui/\(uid)"
            let target = shellQuote("\(domain)/\(item.label)")
            let plist = shellQuote(item.plistPath)
            let domainQuoted = shellQuote(domain)
            parts.append(
                "(/bin/launchctl bootout \(target) >/dev/null 2>&1 || /bin/launchctl bootout \(domainQuoted) \(plist) >/dev/null 2>&1 || true); " +
                "(/bin/launchctl disable \(target) >/dev/null 2>&1 || true); " +
                "i=0; while /bin/launchctl print \(target) >/dev/null 2>&1 && [ $i -lt 12 ]; do /bin/sleep 0.1; i=$((i + 1)); done; " +
                "if /bin/launchctl print \(target) >/dev/null 2>&1; then failed=$((failed + 1)); else stopped=$((stopped + 1)); fi"
            )
        }
        parts.append("echo \"STOPPED=$stopped FAILED=$failed\"")
        return parts.joined(separator: "; ")
    }

    static func parseBatchStopOutput(_ output: String) -> (stopped: Int, failed: Int)? {
        var stopped: Int?
        var failed: Int?
        for token in output.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            if token.hasPrefix("STOPPED="), let v = Int(token.dropFirst("STOPPED=".count)), v >= 0 {
                stopped = v
            } else if token.hasPrefix("FAILED="), let v = Int(token.dropFirst("FAILED=".count)), v >= 0 {
                failed = v
            }
        }
        guard let stopped, let failed else { return nil }
        return (stopped, failed)
    }

    private func runDirectLaunchctl(item: StartupItem, enabled: Bool, uid: uid_t) -> StartupActionResult {
        let domain = "gui/\(uid)"
        let target = "\(domain)/\(item.label)"

        if enabled {
            _ = runLaunchctlSync(["enable", target])
            let boot = runLaunchctlSync(["bootstrap", domain, item.plistPath])
            if boot.status == 0 {
                return .started(item.displayName)
            }
            // 若已处于加载状态则尝试 kickstart
            let kick = runLaunchctlSync(["kickstart", "-k", target])
            if kick.status == 0 {
                return .started(item.displayName)
            }
            return .commandFailed(boot.stderr.isEmpty ? "launchctl exit \(boot.status)" : boot.stderr)
        } else {
            let bootoutTarget = runLaunchctlSync(["bootout", target])
            if bootoutTarget.status == 0 {
                _ = runLaunchctlSync(["disable", target])
                return .stopped(item.displayName)
            }
            let bootoutPlist = runLaunchctlSync(["bootout", domain, item.plistPath])
            if bootoutPlist.status == 0 {
                _ = runLaunchctlSync(["disable", target])
                return .stopped(item.displayName)
            }
            // 若服务本身已经未加载，视为已停用并禁用自动拉起
            let check = runLaunchctlSync(["print", target])
            if check.status != 0 {
                _ = runLaunchctlSync(["disable", target])
                return .stopped(item.displayName)
            }
            let err = bootoutTarget.stderr.isEmpty ? bootoutPlist.stderr : bootoutTarget.stderr
            return .commandFailed(err.isEmpty ? "launchctl exit \(bootoutTarget.status)" : err)
        }
    }

    private func runLaunchctlSync(_ arguments: [String]) -> (status: Int32, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let err = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus, err)
    }

    private func runPrivilegedToggle(item: StartupItem, enabled: Bool, uid: uid_t, prompt: String) -> StartupActionResult {
        guard let shellCmd = Self.buildPrivilegedToggleShellCommand(item: item, enabled: enabled, uid: uid) else {
            return .commandFailed("Invalid service configuration")
        }
        switch Self.runPrivilegedAppleScriptSync(shellCommand: shellCmd, prompt: prompt) {
        case .success:
            return enabled ? .started(item.displayName) : .stopped(item.displayName)
        case .cancelled:
            return .cancelled
        case .failure(let msg):
            return .commandFailed(msg)
        }
    }

    private enum PrivilegedScriptOutcome {
        case success(String)
        case cancelled
        case failure(String)
    }

    private static func runPrivilegedAppleScriptSync(
        shellCommand: String,
        prompt: String,
        timeoutSeconds: TimeInterval = 120
    ) -> PrivilegedScriptOutcome {
        let appleScript = ProcessCollector.buildPrivilegedKillAppleScript(shellCommand: shellCommand, prompt: prompt)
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
            return .success(outText)
        }

        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if ProcessCollector.isAppleScriptUserCancelledError(errText) {
            return .cancelled
        }
        return .failure(errText.isEmpty ? "Privileged command failed (exit \(proc.terminationStatus))" : errText)
    }

    private func fetchLaunchctlRunningMap() -> [String: Int32] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["list"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        var map: [String: Int32] = [:]
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return map }
            for line in text.split(separator: "\n").dropFirst() {
                let cols = line.split(separator: "\t")
                if cols.count >= 3, let pid = Int32(cols[0]), pid > 0 {
                    map[String(cols[2])] = pid
                }
            }
        } catch {
            return map
        }
        return map
    }
}
