import Foundation

/// 持久化特权风扇助手的公共协议、路径与常量定义。
/// 由主应用 `Tarsier` 与独立特权二进制 `TarsierFanHelper` 共享。
public enum FanHelperProtocol {
    public static let label = "com.tarsier.fanhelper"
    /// 仅当 Helper 协议或 SMC 写入逻辑有不兼容变更时递增；主程序常规版本更新不会触发重新授权。
    public static let helperVersion = 2
    public static let bundledHelperName = "TarsierFanHelper"

    public static let installedHelperDir = "/Library/PrivilegedHelperTools"
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/com.tarsier.fanhelper"
    public static let launchDaemonsDir = "/Library/LaunchDaemons"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.tarsier.fanhelper.plist"
    public static let socketPath = "/var/run/com.tarsier.fanhelper.sock"
    public static let logPath = "/var/log/com.tarsier.fanhelper.log"
    public static let socketListenerKey = "Listeners"
    public static let socketMode: mode_t = 0o600
    public static let unauthorizedClient = "Unauthorized client UID"

    /// 单条协议命令最大字节数（防止恶意或异常超长输入）。
    public static let maxLineBytes = 256
    public static let maxFanCount = 8

    /// 仅接受由系统服务配置指定的账户，旧版不带 UID 的启动参数必须重新授权。
    public static func daemonUID(arguments: [String]) -> uid_t? {
        guard arguments.count == 2, arguments[0] == "--daemon",
              let uid = uid_t(arguments[1]), uid > 0, uid != uid_t.max else { return nil }
        return uid
    }

    /// 生成 `launchd` 按需 Socket 唤醒的 LaunchDaemon plist。
    /// - Note: 不设置 `RunAtLoad`，平时无常驻后台进程；连接 Socket 时由 `launchd` 瞬时拉起并在空闲后自动退出。
    public static func launchDaemonPlistXML(
        authorizedUID: uid_t,
        label: String = Self.label,
        helperPath: String = Self.installedHelperPath,
        socketPath: String = Self.socketPath,
        logPath: String = Self.logPath
    ) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(xmlEscape(label))</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(xmlEscape(helperPath))</string>
                <string>--daemon</string>
                <string>\(authorizedUID)</string>
            </array>
            <key>Sockets</key>
            <dict>
                <key>\(socketListenerKey)</key>
                <dict>
                    <key>SockPathName</key>
                    <string>\(xmlEscape(socketPath))</string>
                    <key>SockPathOwner</key>
                    <integer>\(authorizedUID)</integer>
                    <key>SockPathMode</key>
                    <integer>\(socketMode)</integer>
                </dict>
            </dict>
            <key>StandardErrorPath</key>
            <string>\(xmlEscape(logPath))</string>
        </dict>
        </plist>
        """
    }

    private static func xmlEscape(_ str: String) -> String {
        str
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// 严格白名单的风扇控制指令集（不接受任意 SMC key 或 shell 命令）。
public enum FanHelperCommand: Sendable, Equatable {
    case ping
    case autoAll
    case autoFan(index: Int)
    case setAllPercent(Double)
    case setFanRPM(index: Int, rpm: Double)
    case setAllFanRPMs([Double])

    /// 转换为 CLI 参数数组（兼容独立 CLI 模式与回退模式）。
    public var cliArguments: [String] {
        switch self {
        case .ping:
            return ["ping"]
        case .autoAll:
            return ["auto"]
        case .autoFan(let index):
            return ["auto", "\(index)"]
        case .setAllPercent(let percent):
            let clamped = min(100, max(0, Int(round(percent))))
            return ["set-percent", "\(clamped)"]
        case .setFanRPM(let index, let rpm):
            let rounded = Int(round(max(0, rpm)))
            return ["set-rpm", "\(index)", "\(rounded)"]
        case .setAllFanRPMs(let rpms):
            let list = rpms.prefix(FanHelperProtocol.maxFanCount)
                .map { "\(Int(round(max(0, $0))))" }
                .joined(separator: ",")
            return ["set-all-rpm", list]
        }
    }

    /// 编码为单行 Socket 协议指令（不含尾部换行）。
    public func encodeLine() -> String {
        cliArguments.joined(separator: " ")
    }

    /// 从单行文本或 CLI 参数数组严格解析指令。
    public static func decode(line: String) -> FanHelperCommand? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= FanHelperProtocol.maxLineBytes else {
            return nil
        }
        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        return decode(arguments: tokens)
    }

    public static func decode(arguments: [String]) -> FanHelperCommand? {
        guard let action = arguments.first else { return nil }
        switch action {
        case "ping":
            guard arguments.count == 1 else { return nil }
            return .ping
        case "auto":
            if arguments.count == 1 {
                return .autoAll
            }
            guard arguments.count == 2,
                  let fanIndex = Int(arguments[1]),
                  (0..<FanHelperProtocol.maxFanCount).contains(fanIndex) else {
                return nil
            }
            return .autoFan(index: fanIndex)
        case "set-percent":
            guard arguments.count == 2,
                  let pct = Double(arguments[1]),
                  pct.isFinite,
                  pct >= 0, pct <= 100 else {
                return nil
            }
            return .setAllPercent(pct)
        case "set-rpm":
            guard arguments.count == 3,
                  let fanIndex = Int(arguments[1]),
                  (0..<FanHelperProtocol.maxFanCount).contains(fanIndex),
                  let rpm = Double(arguments[2]),
                  rpm.isFinite,
                  rpm >= 0, rpm <= 20000 else {
                return nil
            }
            return .setFanRPM(index: fanIndex, rpm: rpm)
        case "set-all-rpm":
            guard arguments.count == 2 else { return nil }
            let parts = arguments[1].split(separator: ",")
            guard !parts.isEmpty, parts.count <= FanHelperProtocol.maxFanCount else { return nil }
            var rpms: [Double] = []
            rpms.reserveCapacity(parts.count)
            for part in parts {
                guard let v = Double(part), v.isFinite, v >= 0, v <= 20000 else { return nil }
                rpms.append(v)
            }
            return .setAllFanRPMs(rpms)
        default:
            return nil
        }
    }
}

/// Helper 响应报文格式：`OK <version>` 或 `ERR <message>`。
public enum FanHelperResponse: Sendable, Equatable {
    case ok(version: Int)
    case error(String)

    public func encodeLine() -> String {
        switch self {
        case .ok(let version):
            return "OK \(version)"
        case .error(let message):
            let sanitized = message
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return "ERR \(sanitized.isEmpty ? "Unknown error" : sanitized)"
        }
    }

    public static func decode(line: String) -> FanHelperResponse? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "OK" {
            return .ok(version: 0)
        }
        if trimmed.hasPrefix("OK ") {
            let suffix = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
            guard let ver = Int(suffix), ver >= 0 else { return nil }
            return .ok(version: ver)
        }
        if trimmed == "ERR" {
            return .error("Helper error")
        }
        if trimmed.hasPrefix("ERR ") {
            let msg = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return .error(msg.isEmpty ? "Helper error" : msg)
        }
        return nil
    }
}
