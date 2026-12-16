import Foundation
import TarsierFanCore

// MARK: - Tool Registry Metadata

enum SystemToolCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case peripherals
    case network
    case recovery
    case finder

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .all: return L10n.t("全部", "All")
        case .peripherals: return L10n.t("外设与电源", "Peripherals & Power")
        case .network: return L10n.t("网络代理", "Network")
        case .recovery: return L10n.t("系统修复", "Recovery")
        case .finder: return L10n.t("访达效率", "Finder")
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .peripherals: return "keyboard"
        case .network: return "network"
        case .recovery: return "wrench.and.screwdriver"
        case .finder: return "macwindow"
        }
    }
}

enum SystemToolID: String, CaseIterable, Identifiable, Codable, Sendable {
    // Peripherals & Power
    case chargeLimit
    case keyboardLock
    case keepAwake

    // Network & Proxy
    case flushDNS
    case systemProxyReset
    case restartWiFi

    // System Service Recovery
    case restartFinder
    case restartDock
    case restartCoreAudio
    case restartBluetooth
    case rebuildLaunchServices

    // Finder & Tweaks
    case hideDesktopIcons
    case showHiddenFiles

    var id: String { rawValue }
}

enum SystemToolKind: Sendable, Equatable {
    case action
    case stateful
}

enum SystemToolRequirement: Sendable, Equatable {
    case none
    case administrator
    case accessibility

    @MainActor
    var localizedBadge: String? {
        switch self {
        case .none: return nil
        case .administrator: return L10n.t("需管理员", "Admin")
        case .accessibility: return L10n.t("需辅助功能", "Accessibility")
        }
    }
}

enum SystemToolAccent: Sendable, Equatable {
    case disk
    case cpu
    case memory
    case network
    case battery
    case thermal
    case gpu
}

struct SystemToolDescriptor: Identifiable, Sendable, Equatable {
    let id: SystemToolID
    let category: SystemToolCategory
    let kind: SystemToolKind
    let requirement: SystemToolRequirement
    let titleZh: String
    let titleEn: String
    let subtitleZh: String
    let subtitleEn: String
    let symbolName: String
    let accent: SystemToolAccent

    @MainActor
    var localizedTitle: String { L10n.t(titleZh, titleEn) }

    @MainActor
    var localizedSubtitle: String { L10n.t(subtitleZh, subtitleEn) }
}

enum SystemToolExecutionOutcome: Sendable, Equatable {
    case succeeded(messageZh: String, messageEn: String)
    case cancelled
    case needsPermission(SystemPermissionKind)
    case failed(messageZh: String, messageEn: String)

    var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }

    @MainActor
    var localizedMessage: String {
        switch self {
        case .succeeded(let zh, let en): return L10n.t(zh, en)
        case .cancelled: return L10n.t("已取消操作", "Operation cancelled")
        case .needsPermission(let kind):
            return L10n.t("需要先授予「\(kind.localizedTitle)」", "Requires \(kind.localizedTitle) permission")
        case .failed(let zh, let en): return L10n.t(zh, en)
        }
    }
}

// MARK: - Stateful Tool Options

enum KeepAwakeMode: String, CaseIterable, Identifiable, Sendable {
    case systemAndDisplay
    case systemOnly

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .systemAndDisplay: return L10n.t("防休眠+常亮", "Display + System")
        case .systemOnly: return L10n.t("仅防休眠", "System Only")
        }
    }
}

enum KeepAwakeDuration: Int, CaseIterable, Identifiable, Sendable {
    case minutes30 = 30
    case hour1 = 60
    case hours2 = 120
    case indefinite = 0

    var id: Int { rawValue }

    var seconds: TimeInterval? {
        rawValue > 0 ? TimeInterval(rawValue * 60) : nil
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .minutes30: return L10n.t("30 分钟", "30m")
        case .hour1: return L10n.t("1 小时", "1h")
        case .hours2: return L10n.t("2 小时", "2h")
        case .indefinite: return L10n.t("一直保持", "Indefinite")
        }
    }
}

enum KeyboardLockDuration: Int, CaseIterable, Identifiable, Sendable {
    case seconds60 = 60
    case minutes3 = 180
    case minutes5 = 300
    case manual = 0

    var id: Int { rawValue }

    var seconds: TimeInterval? {
        rawValue > 0 ? TimeInterval(rawValue) : nil
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .seconds60: return L10n.t("60 秒", "60s")
        case .minutes3: return L10n.t("3 分钟", "3m")
        case .minutes5: return L10n.t("5 分钟", "5m")
        case .manual: return L10n.t("手动解锁", "Manual")
        }
    }
}

// MARK: - System Proxy Snapshot

struct SystemProxySnapshot: Identifiable, Sendable, Equatable {
    struct Entry: Identifiable, Sendable, Equatable {
        let protocolLabel: String
        let value: String

        var id: String { "\(protocolLabel):\(value)" }
    }

    var id: String { serviceName }
    var serviceName: String
    var httpEnabled: Bool = false
    var httpEndpoint: String? = nil
    var httpsEnabled: Bool = false
    var httpsEndpoint: String? = nil
    var socksEnabled: Bool = false
    var socksEndpoint: String? = nil
    var autoProxyEnabled: Bool = false
    var autoProxyURL: String? = nil

    var hasAnyActiveProxy: Bool {
        httpEnabled || httpsEnabled || socksEnabled || autoProxyEnabled
    }

    var activeEntries: [Entry] {
        var list: [Entry] = []
        if httpEnabled {
            list.append(Entry(protocolLabel: "HTTP", value: httpEndpoint ?? "ON"))
        }
        if httpsEnabled {
            list.append(Entry(protocolLabel: "HTTPS", value: httpsEndpoint ?? "ON"))
        }
        if socksEnabled {
            list.append(Entry(protocolLabel: "SOCKS", value: socksEndpoint ?? "ON"))
        }
        if autoProxyEnabled {
            list.append(Entry(protocolLabel: "PAC", value: autoProxyURL ?? "ON"))
        }
        return list
    }

    var activeSummaries: [String] {
        activeEntries.map { "\($0.protocolLabel) \($0.value)" }
    }
}

// MARK: - Built-in Tool Registry

enum SystemToolRegistry {
    static let allTools: [SystemToolDescriptor] = [
        SystemToolDescriptor(
            id: .chargeLimit,
            category: .peripherals,
            kind: .stateful,
            requirement: .administrator,
            titleZh: "充电上限保护",
            titleEn: "Charge Limit",
            subtitleZh: "长期插电办公时限制充电上限并切入电源直通，支持滞回保护、临时充满 100% 与高温暂停充电",
            subtitleEn: "Caps battery charge and switches to AC direct power while plugged in, with hysteresis, 100% top-up, and thermal pause",
            symbolName: "battery.75percent",
            accent: .battery
        ),
        SystemToolDescriptor(
            id: .keyboardLock,
            category: .peripherals,
            kind: .stateful,
            requirement: .accessibility,
            titleZh: "清洁键盘锁",
            titleEn: "Keyboard Cleaning Lock",
            subtitleZh: "临时屏蔽全部键盘按键与快捷键，仅支持鼠标长按解锁，附自动倒计时兜底防锁死",
            subtitleEn: "Blocks all keyboard keys and shortcuts while cleaning; unlock by mouse long-press or auto-timer",
            symbolName: "keyboard",
            accent: .disk
        ),
        SystemToolDescriptor(
            id: .keepAwake,
            category: .peripherals,
            kind: .stateful,
            requirement: .none,
            titleZh: "防休眠",
            titleEn: "Keep Awake",
            subtitleZh: "编译、下载或演示时阻止 Mac 自动休眠或息屏，基于原生 IOKit 电源声明零副作用",
            subtitleEn: "Prevent Mac sleep or display dimming during builds, downloads, or presentations via IOKit",
            symbolName: "cup.and.saucer.fill",
            accent: .battery
        ),
        SystemToolDescriptor(
            id: .flushDNS,
            category: .network,
            kind: .action,
            requirement: .administrator,
            titleZh: "刷新 DNS 缓存",
            titleEn: "Flush DNS Cache",
            subtitleZh: "清空 macOS 本地 DNS 解析缓存并通知 mDNSResponder 立即重载，改 hosts 或切代理后立竿见影",
            subtitleEn: "Clears local DNS cache and reloads mDNSResponder immediately after hosts or proxy changes",
            symbolName: "globe",
            accent: .network
        ),
        SystemToolDescriptor(
            id: .systemProxyReset,
            category: .network,
            kind: .action,
            requirement: .administrator,
            titleZh: "系统代理速查与重置",
            titleEn: "System Proxy Inspector",
            subtitleZh: "检查当前网络服务是否残留 HTTP / HTTPS / SOCKS / PAC 系统代理，并支持一键关闭恢复直连",
            subtitleEn: "Inspects active HTTP/HTTPS/SOCKS/PAC system proxies and clears stale proxy settings in one click",
            symbolName: "network.badge.shield.half.filled",
            accent: .cpu
        ),
        SystemToolDescriptor(
            id: .restartWiFi,
            category: .network,
            kind: .action,
            requirement: .none,
            titleZh: "重启 Wi-Fi 与刷新 DHCP",
            titleEn: "Restart Wi-Fi & DHCP",
            subtitleZh: "Wi-Fi 假死或连上无网时快速开关无线网卡并重连，恢复网络栈状态",
            subtitleEn: "Cycles the Wi-Fi interface to recover stalled connections and renew network state",
            symbolName: "wifi.circle",
            accent: .network
        ),
        SystemToolDescriptor(
            id: .restartFinder,
            category: .recovery,
            kind: .action,
            requirement: .none,
            titleZh: "重启访达 (Finder)",
            titleEn: "Restart Finder",
            subtitleZh: "访达卡顿、外接盘图标不刷新或文件预览异常时立即重启访达进程",
            subtitleEn: "Relaunches Finder when windows freeze, icons stall, or Quick Look stops responding",
            symbolName: "folder.badge.gearshape",
            accent: .cpu
        ),
        SystemToolDescriptor(
            id: .restartDock,
            category: .recovery,
            kind: .action,
            requirement: .none,
            titleZh: "重启程序坞 (Dock)",
            titleEn: "Restart Dock",
            subtitleZh: "程序坞消失、卡死或调度中心 (Mission Control) 手势失灵时快速拉起",
            subtitleEn: "Relaunches Dock to fix frozen Mission Control, Spaces, or missing dock bar",
            symbolName: "dock.rectangle",
            accent: .memory
        ),
        SystemToolDescriptor(
            id: .restartCoreAudio,
            category: .recovery,
            kind: .action,
            requirement: .administrator,
            titleZh: "重启音频服务 (CoreAudio)",
            titleEn: "Restart CoreAudio",
            subtitleZh: "解决蓝牙耳机无声、外接显示器音频切换失灵或麦克风卡死问题",
            subtitleEn: "Restarts macOS coreaudiod to fix silent Bluetooth headphones or stuck audio routing",
            symbolName: "speaker.wave.2.fill",
            accent: .gpu
        ),
        SystemToolDescriptor(
            id: .restartBluetooth,
            category: .recovery,
            kind: .action,
            requirement: .administrator,
            titleZh: "重启蓝牙服务",
            titleEn: "Restart Bluetooth",
            subtitleZh: "AirPods、蓝牙键盘或鼠标反复断连重连不上时重启系统蓝牙守护进程",
            subtitleEn: "Restarts bluetoothd when AirPods or Bluetooth peripherals refuse to reconnect",
            symbolName: "dot.radiowaves.left.and.right",
            accent: .thermal
        ),
        SystemToolDescriptor(
            id: .rebuildLaunchServices,
            category: .recovery,
            kind: .action,
            requirement: .none,
            titleZh: "重建「打开方式」菜单",
            titleEn: "Rebuild Open With Menu",
            subtitleZh: "清理文件右键「打开方式」中重复或残留的旧版本应用条目",
            subtitleEn: "Rebuilds the LaunchServices database to remove duplicate entries in Finder's Open With menu",
            symbolName: "arrow.up.forward.app",
            accent: .memory
        ),
        SystemToolDescriptor(
            id: .hideDesktopIcons,
            category: .finder,
            kind: .stateful,
            requirement: .none,
            titleZh: "隐藏桌面图标（演示模式）",
            titleEn: "Hide Desktop Icons",
            subtitleZh: "开会共享屏幕或录屏时一键藏起桌面文件，结束后随时一键恢复显示",
            subtitleEn: "Hides cluttered desktop icons during screen sharing or recording; toggle off anytime to restore",
            symbolName: "eye.slash.fill",
            accent: .disk
        ),
        SystemToolDescriptor(
            id: .showHiddenFiles,
            category: .finder,
            kind: .stateful,
            requirement: .none,
            titleZh: "显示隐藏文件",
            titleEn: "Show Hidden Files",
            subtitleZh: "在访达中持久化显示 .env、.git、.zshrc 等点开头系统/开发隐藏文件",
            subtitleEn: "Toggles Finder visibility of dotfiles such as .env, .git, and .zshrc",
            symbolName: "doc.viewfinder",
            accent: .thermal
        )
    ]

    static func descriptor(for id: SystemToolID) -> SystemToolDescriptor {
        allTools.first(where: { $0.id == id })!
    }
}

// MARK: - Subprocess & Controlled Admin Runner

typealias SystemToolCommandRunner = ToolProcess

extension SystemToolCommandRunner {
    /// 严格 POSIX 单引号转义，杜绝任何参数注入
    static func shellQuote(_ arg: String) -> String {
        "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript 字符串转义
    static func appleScriptEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 复用 Tarsier 现有的受控 `/usr/bin/osascript` 管理员提权方式执行固定系统命令
    static func runAdministratorShell(
        _ command: String,
        prompt: String,
        timeout: TimeInterval = 60
    ) -> (exitCode: Int32, output: String, cancelled: Bool) {
        let escapedCmd = appleScriptEscape(command)
        let escapedPrompt = appleScriptEscape(prompt)
        let script = "do shell script \"\(escapedCmd)\" with prompt \"\(escapedPrompt)\" with administrator privileges"
        let res = run("/usr/bin/osascript", arguments: ["-e", script], timeout: timeout)
        if res.exitCode == 0 {
            return (0, res.stdout, false)
        }
        let combined = res.stderr.isEmpty ? res.stdout : res.stderr
        let isCancelled = combined.contains("-128") || combined.localizedCaseInsensitiveContains("User canceled")
        return (res.exitCode, combined, isCancelled)
    }
}
