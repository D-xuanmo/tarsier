import Foundation

final class StartupManager {

    func scanStartupItems() -> [StartupItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let runningMap = fetchLaunchctlRunningMap()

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
                let keepAlive = plist["KeepAlive"] != nil
                let startInterval = plist["StartInterval"] as? Int

                var triggers: [String] = []
                if runAtLoad { triggers.append("登录时启动") }
                if keepAlive { triggers.append("常驻后台") }
                if let sec = startInterval { triggers.append("每 \(sec) 秒") }
                if triggers.isEmpty { triggers.append("按需触发") }

                let runningPid = runningMap[label]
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
                    triggerDescription: triggers.joined(separator: " · ")
                ))
            }
        }

        return items.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    func readPlistPreview(path: String) -> String {
        guard let data = FileManager.default.contents(atPath: path) else {
            return "无法读取文件：\(path)"
        }
        if let str = String(data: data, encoding: .utf8), str.contains("<plist") {
            return str
        }
        // 二进制 plist 转 XML 展示
        if let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
           let xmlData = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0),
           let xmlStr = String(data: xmlData, encoding: .utf8) {
            return xmlStr
        }
        return "无法解析配置内容"
    }

    /// 对用户级 LaunchAgent 执行启停（系统级 LaunchDaemons 提示需要管理员授权）
    func setUserAgentEnabled(item: StartupItem, enabled: Bool) -> (ok: Bool, message: String) {
        guard item.scope == .userAgent else {
            return (false, "修改系统级服务需要管理员权限，当前暂不支持直接操作")
        }
        let uid = getuid()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = enabled
            ? ["bootstrap", "gui/\(uid)", item.plistPath]
            : ["bootout", "gui/\(uid)/\(item.label)"]
        let pipe = Pipe()
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, enabled ? "已启动 \(item.displayName)" : "已停止 \(item.displayName)")
            } else {
                let err = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (false, "操作失败：\(err.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        } catch {
            return (false, error.localizedDescription)
        }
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
