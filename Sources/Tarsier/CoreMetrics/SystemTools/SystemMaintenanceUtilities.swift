import Foundation
import AppKit
import IOKit.pwr_mgt
import Darwin
import TarsierFanCore

/// 新增免密实用工具执行器：外接磁盘推出、休眠阻止项与唤醒日志、Quick Look 重置、应用隔离属性检查与移除。
extension SystemMaintenanceExecutor {

    // MARK: - 4. External Volumes Discovery & Ejection

    private static let externalVolumeCollector = DiskVolumeCollector(importantCapacityReader: { _ in nil })

    static func listExternalVolumes() -> [ExternalVolumeSummary] {
        externalVolumeCollector
            .collectVolumes()
            .filter(\.canEject)
            .map { vol in
                ExternalVolumeSummary(
                    name: vol.name,
                    mountPath: vol.mountPath,
                    fileSystemType: vol.fileSystemType,
                    totalBytes: vol.totalBytes,
                    isNetworkVolume: vol.isNetworkVolume
                )
            }
    }

    static func classifyEjectError(_ error: Error) -> (isBusy: Bool, message: String) {
        let nsError = error as NSError
        let msg = nsError.localizedDescription
        let isBusy = nsError.code == Int(EBUSY)
            || msg.localizedCaseInsensitiveContains("in use")
            || msg.localizedCaseInsensitiveContains("busy")
            || msg.contains("正在使用")
        return (isBusy, msg)
    }

    private static func defaultEjectOne(mountPath: String) -> Result<Void, Error> {
        let norm = StorageActionService.normalizedPath(mountPath)
        guard !norm.isEmpty, norm != "/" else {
            return .failure(NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(EPERM),
                userInfo: [NSLocalizedDescriptionKey: "The root system volume cannot be ejected"]
            ))
        }
        let url = URL(fileURLWithPath: norm)
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    static func ejectVolumes(
        _ volumes: [ExternalVolumeSummary],
        ejectOne: (String) -> Result<Void, Error> = defaultEjectOne
    ) -> EjectAllVolumesReport {
        var ejectedNames: [String] = []
        var failures: [EjectVolumeFailure] = []

        for vol in volumes {
            switch ejectOne(vol.mountPath) {
            case .success:
                ejectedNames.append(vol.name)
            case .failure(let error):
                let classified = classifyEjectError(error)
                failures.append(
                    EjectVolumeFailure(
                        name: vol.name,
                        mountPath: vol.mountPath,
                        isBusy: classified.isBusy,
                        message: classified.message
                    )
                )
            }
        }

        return EjectAllVolumesReport(
            attemptedCount: volumes.count,
            ejectedNames: ejectedNames,
            failures: failures,
            timestamp: Date()
        )
    }

    static func outcomeForEjectReport(_ report: EjectAllVolumesReport) -> SystemToolExecutionOutcome {
        guard report.attemptedCount > 0 else {
            return .succeeded(
                messageZh: "当前没有可推出的外接磁盘或镜像",
                messageEn: "No ejectable external drives mounted"
            )
        }
        if report.failures.isEmpty {
            let count = report.ejectedNames.count
            return .succeeded(
                messageZh: "已安全推出 \(count) 个外接磁盘",
                messageEn: "Safely ejected \(count) external \(count == 1 ? "volume" : "volumes")"
            )
        }

        let failedNamesZh = report.failures.map(\.name).joined(separator: "、")
        let failedNamesEn = report.failures.map(\.name).joined(separator: ", ")
        let hasBusy = report.failures.contains(where: \.isBusy)
        let busyHintZh = hasBusy ? "（可能正被占用，可点击查看占用进程）" : ""
        let busyHintEn = hasBusy ? " (in use — open File Locks to inspect)" : ""

        if report.ejectedNames.isEmpty {
            return .failed(
                messageZh: "未能推出：\(failedNamesZh)\(busyHintZh)",
                messageEn: "Failed to eject: \(failedNamesEn)\(busyHintEn)"
            )
        }
        return .failed(
            messageZh: "已推出 \(report.ejectedNames.count) 个，\(report.failures.count) 个失败：\(failedNamesZh)\(busyHintZh)",
            messageEn: "Ejected \(report.ejectedNames.count), \(report.failures.count) failed: \(failedNamesEn)\(busyHintEn)"
        )
    }

    // MARK: - 5. Sleep Blockers & Wake Log

    static func classifySleepAssertionType(_ type: String) -> (blocksDisplay: Bool, blocksSystem: Bool) {
        switch type {
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
            return (true, true)
        case "PreventUserIdleSystemSleep",
             "PreventSystemSleep",
             "NoIdleSleepAssertion",
             "PreventDiskIdle",
             "ExternalMedia",
             "BackgroundTask":
            return (false, true)
        default:
            return (false, false)
        }
    }

    static func inspectSleepAssertions() -> [SleepAssertionItem] {
        var unmanagedValue: Unmanaged<CFDictionary>?
        if IOPMCopyAssertionsByProcess(&unmanagedValue) == kIOReturnSuccess, let unmanagedValue {
            let dict = unmanagedValue.takeRetainedValue() as NSDictionary
            var items: [SleepAssertionItem] = []
            var seen = Set<String>()

            for (rawKey, rawValue) in dict {
                guard let pid = (rawKey as? NSNumber)?.int32Value,
                      let entries = rawValue as? [[String: Any]] else {
                    continue
                }
                for entry in entries {
                    let level = (entry["AssertLevel"] as? NSNumber)?.intValue ?? 1
                    guard level != 0 else { continue }
                    guard let type = entry["AssertType"] as? String else { continue }
                    let classification = classifySleepAssertionType(type)
                    guard classification.blocksDisplay || classification.blocksSystem else { continue }

                    let rawProcName = (entry["Process Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let processName = rawProcName.isEmpty ? resolveProcessName(pid: pid) : rawProcName
                    let rawReason = (entry["AssertName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let reason = rawReason.isEmpty ? type : rawReason

                    let dedupeKey = "\(pid)|\(type)|\(reason)"
                    guard seen.insert(dedupeKey).inserted else { continue }

                    items.append(
                        SleepAssertionItem(
                            id: dedupeKey,
                            pid: pid,
                            processName: processName,
                            assertionType: type,
                            reason: reason,
                            blocksDisplaySleep: classification.blocksDisplay,
                            blocksSystemSleep: classification.blocksSystem
                        )
                    )
                }
            }

            return sortSleepAssertions(items)
        }

        let res = SystemToolCommandRunner.run("/usr/bin/pmset", arguments: ["-g", "assertions"], timeout: 5)
        guard res.exitCode == 0 else { return [] }
        return parsePmsetAssertionsOutput(res.stdout)
    }

    static func parsePmsetAssertionsOutput(_ output: String) -> [SleepAssertionItem] {
        var items: [SleepAssertionItem] = []
        var seen = Set<String>()

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("pid ") else { continue }

            // Example: pid 412(WindowServer): [0x0000123400098765] 00:05:12 PreventUserIdleDisplaySleep named: "com.apple.windowserver"
            guard let openParen = line.firstIndex(of: "("),
                  let closeParen = line.firstIndex(of: ")"),
                  let closeBracket = line.firstIndex(of: "]"),
                  openParen < closeParen,
                  closeParen < closeBracket else {
                continue
            }

            let pidSlice = line[line.index(line.startIndex, offsetBy: 4)..<openParen]
            guard let pid = Int32(pidSlice.trimmingCharacters(in: .whitespaces)) else { continue }
            let procName = String(line[line.index(after: openParen)..<closeParen]).trimmingCharacters(in: .whitespaces)

            let afterBracket = line[line.index(after: closeBracket)...].trimmingCharacters(in: .whitespaces)
            let tokens = afterBracket.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard tokens.count >= 2 else { continue }

            let type = String(tokens[1])
            let classification = classifySleepAssertionType(type)
            guard classification.blocksDisplay || classification.blocksSystem else { continue }

            var reason = type
            if let namedRange = afterBracket.range(of: "named: \"") {
                let tail = afterBracket[namedRange.upperBound...]
                if let endQuote = tail.firstIndex(of: "\"") {
                    let extracted = String(tail[..<endQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !extracted.isEmpty {
                        reason = extracted
                    }
                }
            }

            let dedupeKey = "\(pid)|\(type)|\(reason)"
            guard seen.insert(dedupeKey).inserted else { continue }

            items.append(
                SleepAssertionItem(
                    id: dedupeKey,
                    pid: pid,
                    processName: procName.isEmpty ? "PID \(pid)" : procName,
                    assertionType: type,
                    reason: reason,
                    blocksDisplaySleep: classification.blocksDisplay,
                    blocksSystemSleep: classification.blocksSystem
                )
            )
        }

        return sortSleepAssertions(items)
    }

    private static func sortSleepAssertions(_ items: [SleepAssertionItem]) -> [SleepAssertionItem] {
        items.sorted { a, b in
            if a.blocksDisplaySleep != b.blocksDisplaySleep { return a.blocksDisplaySleep }
            if a.blocksSystemSleep != b.blocksSystemSleep { return a.blocksSystemSleep }
            let cmp = a.processName.localizedCaseInsensitiveCompare(b.processName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.pid < b.pid
        }
    }

    private static func resolveProcessName(pid: Int32) -> String {
        guard pid > 0 else { return "Kernel" }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = proc_name(pid, &buf, UInt32(buf.count))
        if len > 0 {
            let name = String(cString: buf)
            if !name.isEmpty { return name }
        }
        return "PID \(pid)"
    }

    static func readRecentWakeEvents(limit: Int = 8) -> [WakeLogEvent] {
        let res = SystemToolCommandRunner.run("/usr/bin/pmset", arguments: ["-g", "log"], timeout: 5)
        guard !res.stdout.isEmpty else { return [] }
        return parsePmsetWakeLog(res.stdout, limit: limit)
    }

    static func parsePmsetWakeLog(_ output: String, limit: Int = 8) -> [WakeLogEvent] {
        guard limit > 0 else { return [] }
        var events: [WakeLogEvent] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 26 else { continue }

            // Standard pmset log timestamp prefix: "YYYY-MM-DD HH:MM:SS +ZZZZ "
            let chars = Array(line)
            guard chars[4] == "-", chars[7] == "-", chars[10] == " ", chars[13] == ":", chars[16] == ":" else {
                continue
            }

            let prefixEnd = line.index(line.startIndex, offsetBy: 19)
            let timestamp = String(line[..<prefixEnd])

            guard let restStart = line.range(of: " ", range: prefixEnd..<line.endIndex)?.upperBound else {
                continue
            }
            // Skip timezone token (e.g. "+0800")
            guard let tzSpace = line.range(of: " ", range: restStart..<line.endIndex)?.upperBound else {
                continue
            }
            let body = line[tzSpace...].trimmingCharacters(in: .whitespaces)

            let kind: WakeLogEvent.Kind
            let details: String
            if body.hasPrefix("DarkWake") {
                let after = body.dropFirst("DarkWake".count)
                guard after.first?.isWhitespace == true else { continue }
                kind = .darkWake
                details = after.trimmingCharacters(in: .whitespaces)
            } else if body.hasPrefix("Wake") {
                let after = body.dropFirst("Wake".count)
                guard after.first?.isWhitespace == true else { continue }
                kind = .wake
                details = after.trimmingCharacters(in: .whitespaces)
            } else if body.hasPrefix("Sleep") {
                let after = body.dropFirst("Sleep".count)
                guard after.first?.isWhitespace == true else { continue }
                kind = .sleep
                details = after.trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }

            // Skip header/summary noise lines such as "Sleep/Wakes since boot"
            if details.isEmpty || details.hasPrefix("since boot") || details.hasPrefix("Time") {
                continue
            }

            let conciseReason = details
                .components(separatedBy: "\t")
                .first?
                .trimmingCharacters(in: .whitespaces) ?? details

            events.append(
                WakeLogEvent(
                    id: "\(events.count)-\(timestamp)-\(kind.rawValue)",
                    timestampText: timestamp,
                    kind: kind,
                    reason: conciseReason
                )
            )
        }

        return Array(events.suffix(limit).reversed())
    }

    // MARK: - 6. Reset Quick Look

    static func resetQuickLook(
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run
    ) -> SystemToolExecutionOutcome {
        let qlmanagePath = "/usr/bin/qlmanage"
        let resetServer = run(qlmanagePath, ["-r"], 15)
        guard resetServer.exitCode == 0 else {
            let msg = resetServer.stderr.isEmpty ? resetServer.stdout : resetServer.stderr
            return .failed(
                messageZh: "重置快速查看服务失败：\(msg)",
                messageEn: "Failed to reset Quick Look server: \(msg)"
            )
        }

        let resetCache = run(qlmanagePath, ["-r", "cache"], 15)
        guard resetCache.exitCode == 0 else {
            let msg = resetCache.stderr.isEmpty ? resetCache.stdout : resetCache.stderr
            return .failed(
                messageZh: "清空快速查看缩略图缓存失败：\(msg)",
                messageEn: "Failed to reset Quick Look thumbnail cache: \(msg)"
            )
        }

        return .succeeded(
            messageZh: "已重置快速查看服务与缩略图缓存",
            messageEn: "Quick Look server and thumbnail cache reset"
        )
    }

    // MARK: - 7. App Quarantine Inspection & Removal

    static func isProtectedQuarantineTarget(_ rawPath: String) -> Bool {
        let norm = StorageActionService.normalizedPath(rawPath)
        guard !norm.isEmpty else { return true }
        if norm == "/" { return true }
        let protectedPrefixes = [
            "/System",
            "/bin",
            "/sbin",
            "/usr/bin",
            "/usr/sbin",
            "/Library/Apple"
        ]
        for prefix in protectedPrefixes {
            if norm == prefix || norm.hasPrefix(prefix + "/") {
                return true
            }
        }
        return false
    }

    static func parseQuarantineValue(_ raw: String) -> (agent: String?, timestamp: Date?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        // Handle recursive xattr output prefix "subpath: flags;hexEpoch;agent;uuid"
        let valuePart: String
        if let sep = trimmed.range(of: ": "), !trimmed.hasPrefix(";") {
            let candidate = String(trimmed[sep.upperBound...])
            valuePart = candidate.contains(";") ? candidate : trimmed
        } else {
            valuePart = trimmed
        }

        let parts = valuePart.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return (nil, nil) }

        let hexTime = parts[1].trimmingCharacters(in: .whitespaces)
        let timestamp: Date?
        if let seconds = UInt64(hexTime, radix: 16), seconds > 0 {
            timestamp = Date(timeIntervalSince1970: TimeInterval(seconds))
        } else {
            timestamp = nil
        }

        let agent: String?
        if parts.count >= 3 {
            let rawAgent = parts[2].trimmingCharacters(in: .whitespaces)
            agent = rawAgent.isEmpty ? nil : rawAgent
        } else {
            agent = nil
        }

        return (agent, timestamp)
    }

    static func parseCodeSignSummary(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("code object is not signed at all") {
            return "Unsigned (未签名)"
        }
        if lower.contains("signature=adhoc") {
            return "Ad-hoc (临时签名)"
        }
        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Authority=") {
                let auth = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !auth.isEmpty { return auth }
            }
        }
        if lower.contains("identifier=") {
            return "Signed"
        }
        return "Unknown"
    }

    static func inspectQuarantine(at rawPath: String) -> QuarantineInspectionResult? {
        let norm = StorageActionService.normalizedPath(rawPath)
        guard !norm.isEmpty else { return nil }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: norm, isDirectory: &isDir) else {
            return nil
        }

        let displayName = (norm as NSString).lastPathComponent
        let isAppBundle = norm.lowercased().hasSuffix(".app")
        let isProtected = isProtectedQuarantineTarget(norm)

        var rawQuarantine: String? = nil
        let directRead = SystemToolCommandRunner.run(
            "/usr/bin/xattr",
            arguments: ["-p", "com.apple.quarantine", norm],
            timeout: 5
        )
        if directRead.exitCode == 0, !directRead.stdout.isEmpty {
            rawQuarantine = directRead.stdout
        } else if isDir.boolValue {
            let recursiveRead = SystemToolCommandRunner.run(
                "/usr/bin/xattr",
                arguments: ["-r", "-p", "com.apple.quarantine", norm],
                timeout: 5
            )
            if recursiveRead.exitCode == 0 {
                if let firstLine = recursiveRead.stdout.split(whereSeparator: \.isNewline).first {
                    let line = String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty {
                        rawQuarantine = line
                    }
                }
            }
        }

        let parsedMeta = rawQuarantine.map { parseQuarantineValue($0) }

        let signRes = SystemToolCommandRunner.run("/usr/bin/codesign", arguments: ["-dv", norm], timeout: 5)
        let combinedSignOutput = [signRes.stderr, signRes.stdout]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let signSummary = parseCodeSignSummary(combinedSignOutput)

        return QuarantineInspectionResult(
            path: norm,
            displayName: displayName,
            isAppBundle: isAppBundle,
            hasQuarantine: rawQuarantine != nil,
            quarantineRawValue: rawQuarantine,
            quarantineAgent: parsedMeta?.agent,
            quarantineTimestamp: parsedMeta?.timestamp,
            codeSignSummary: signSummary,
            isProtectedSystemPath: isProtected
        )
    }

    static func clearQuarantine(
        at rawPath: String,
        run: (String, [String], TimeInterval) -> ToolProcess.CommandOutput = SystemToolCommandRunner.run,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> SystemToolExecutionOutcome {
        let norm = StorageActionService.normalizedPath(rawPath)
        guard !norm.isEmpty else {
            return .failed(messageZh: "无效的文件路径", messageEn: "Invalid file path")
        }
        if isProtectedQuarantineTarget(norm) {
            return .failed(
                messageZh: "受系统保护的路径，已拒绝修改隔离属性",
                messageEn: "System-protected path — quarantine removal refused"
            )
        }
        guard fileExists(norm) else {
            return .failed(
                messageZh: "目标路径已不存在",
                messageEn: "Target path no longer exists"
            )
        }

        let name = (norm as NSString).lastPathComponent
        let res = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", norm], 20)
        if res.exitCode == 0 {
            return .succeeded(
                messageZh: "已移除隔离标记：\(name)",
                messageEn: "Cleared quarantine attribute: \(name)"
            )
        }

        let errMsg = res.stderr.isEmpty ? res.stdout : res.stderr
        if errMsg.localizedCaseInsensitiveContains("Operation not permitted")
            || errMsg.localizedCaseInsensitiveContains("Permission denied") {
            return .failed(
                messageZh: "权限不足，无法移除 \(name) 的隔离标记（请确认文件所属权限或尝试在访达中移至可写目录）",
                messageEn: "Permission denied while clearing quarantine on \(name). Check file permissions or move it to a writable folder."
            )
        }
        return .failed(
            messageZh: "移除隔离标记失败：\(errMsg)",
            messageEn: "Failed to clear quarantine attribute: \(errMsg)"
        )
    }
}
