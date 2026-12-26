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
    case ejectAllVolumes
    case sleepAssertions
    case displaySleepNow
    case lockScreen
    case screenTest

    // Network & Proxy
    case flushDNS
    case systemProxyReset
    case restartWiFi
    case networkDiagnostics

    // System Service Recovery
    case restartFinder
    case restartDock
    case restartCoreAudio
    case restartBluetooth
    case rebuildLaunchServices
    case resetQuickLook

    // Finder & Tweaks
    case hideDesktopIcons
    case showHiddenFiles
    case toggleAppearance
    case clipboardClean
    case clearQuarantine
    case dsStoreManager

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

// MARK: - External Volumes Ejection Models

struct ExternalVolumeSummary: Identifiable, Sendable, Equatable {
    var id: String { mountPath }
    let name: String
    let mountPath: String
    let fileSystemType: String
    let totalBytes: UInt64
    let isNetworkVolume: Bool
}

struct EjectVolumeFailure: Identifiable, Sendable, Equatable {
    var id: String { mountPath }
    let name: String
    let mountPath: String
    let isBusy: Bool
    let message: String
}

struct EjectAllVolumesReport: Sendable, Equatable {
    let attemptedCount: Int
    let ejectedNames: [String]
    let failures: [EjectVolumeFailure]
    let timestamp: Date
}

// MARK: - Sleep Blockers & Wake Log Models

struct SleepAssertionItem: Identifiable, Sendable, Equatable {
    let id: String
    let pid: Int32
    let processName: String
    let assertionType: String
    let reason: String
    let blocksDisplaySleep: Bool
    let blocksSystemSleep: Bool
}

struct WakeLogEvent: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable, Equatable {
        case wake
        case darkWake
        case sleep
    }

    let id: String
    let timestampText: String
    let kind: Kind
    let reason: String
}

// MARK: - Quarantine Inspection Model

struct QuarantineInspectionResult: Sendable, Equatable {
    let path: String
    let displayName: String
    let isAppBundle: Bool
    let hasQuarantine: Bool
    let quarantineRawValue: String?
    let quarantineAgent: String?
    let quarantineTimestamp: Date?
    let codeSignSummary: String
    let isProtectedSystemPath: Bool
}

// MARK: - Tier 2 Tool Models (.DS_Store & Network Diagnostics)

struct DSStorePreferences: Sendable, Equatable {
    let dontWriteUSBStores: Bool
    let dontWriteNetworkStores: Bool
}

struct DSStoreScanResult: Sendable, Equatable {
    let directoryPath: String
    let displayName: String
    let filePaths: [String]
    let totalBytes: UInt64
    let isProtectedSystemPath: Bool
}

struct NetworkSnapshot: Sendable, Equatable {
    let primaryInterface: String?
    let localIPv4: String?
    let localIPv6: String?
    let gateway: String?
    let dnsServers: [String]
    let vpnInterfaces: [String]
    let capturedAt: Date
}

struct ConnectivityStageResult: Identifiable, Sendable, Equatable {
    enum Status: String, Sendable, Equatable {
        case passed
        case failed
        case skipped
    }

    let id: String
    let titleZh: String
    let titleEn: String
    let status: Status
    let latencyMs: Int?
    let detailZh: String
    let detailEn: String
}

struct ConnectivityProbeReport: Sendable, Equatable {
    let stages: [ConnectivityStageResult]
    let summaryZh: String
    let summaryEn: String
    let allPassed: Bool
    let timestamp: Date
}

// MARK: - Screen & Pixel Test Patterns

enum ScreenTestPattern: Int, CaseIterable, Identifiable, Equatable, Sendable {
    case pureRed = 0
    case pureGreen = 1
    case pureBlue = 2
    case pureWhite = 3
    case pureBlack = 4
    case midGray50 = 5
    case grayscaleGradient = 6
    case rgbGradientBars = 7
    case pixelGrid = 8

    var id: Int { rawValue }

    func next() -> ScreenTestPattern {
        let all = Self.allCases
        let nextIndex = (rawValue + 1) % all.count
        return all[nextIndex]
    }

    func previous() -> ScreenTestPattern {
        let all = Self.allCases
        let prevIndex = (rawValue - 1 + all.count) % all.count
        return all[prevIndex]
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .pureRed: return L10n.t("纯红 · 坏点检测", "Pure Red")
        case .pureGreen: return L10n.t("纯绿 · 坏点检测", "Pure Green")
        case .pureBlue: return L10n.t("纯蓝 · 坏点检测", "Pure Blue")
        case .pureWhite: return L10n.t("纯白 · 亮点与偏色", "Pure White")
        case .pureBlack: return L10n.t("纯黑 · 漏光与暗点", "Pure Black")
        case .midGray50: return L10n.t("50% 灰 · 烧屏与均匀度", "50% Gray")
        case .grayscaleGradient: return L10n.t("灰阶渐变 · 断层检测", "Grayscale Gradient")
        case .rgbGradientBars: return L10n.t("RGB 彩条 · 色彩过渡", "RGB Color Bars")
        case .pixelGrid: return L10n.t("网格棋盘 · 锐度对齐", "Pixel Grid")
        }
    }

    @MainActor
    var localizedHint: String {
        switch self {
        case .pureRed, .pureGreen, .pureBlue:
            return L10n.t("检查子像素坏点、常亮或常暗像素", "Check for dead or stuck subpixels")
        case .pureWhite:
            return L10n.t("检查黑点、灰尘阴影、阴阳屏或亮度不均", "Check for dark spots, dust, or color tint")
        case .pureBlack:
            return L10n.t("检查亮点及屏幕边缘背光漏光（建议调高亮度）", "Check for bright pixels and backlight bleed")
        case .midGray50:
            return L10n.t("最易发现 OLED 烧屏残影、脏屏效应与局部发暗", "Best for spotting burn-in, banding, and DSE")
        case .grayscaleGradient:
            return L10n.t("观察明暗过渡是否顺滑，有无明显色带断层", "Verify smooth tonal transitions without banding")
        case .rgbGradientBars:
            return L10n.t("检查红/绿/蓝/白四通道渐变与色彩饱和度", "Check R/G/B/W channel gradients and saturation")
        case .pixelGrid:
            return L10n.t("检查清晰度、字体/边缘畸变与几何对齐", "Inspect sharpness, alignment, and uniformity")
        }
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
            subtitleZh: "临时屏蔽全部按键与快捷键，支持全屏纯黑幕布擦拭屏幕，仅支持鼠标长按解锁",
            subtitleEn: "Blocks all keyboard keys while cleaning, with a full-screen pure-black mode for wiping your display",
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
            id: .ejectAllVolumes,
            category: .peripherals,
            kind: .action,
            requirement: .none,
            titleZh: "推出全部外接磁盘",
            titleEn: "Eject External Volumes",
            subtitleZh: "安全推出所有外接硬盘、U 盘与磁盘镜像；遇到占用失败时可直接联动排查占用进程",
            subtitleEn: "Safely eject all mounted external drives, USB disks, and DMGs, with direct File Locks diagnosis on busy volumes",
            symbolName: "eject.circle",
            accent: .disk
        ),
        SystemToolDescriptor(
            id: .sleepAssertions,
            category: .peripherals,
            kind: .action,
            requirement: .none,
            titleZh: "休眠阻止项与唤醒速查",
            titleEn: "Sleep Blockers & Wake Log",
            subtitleZh: "查看当前阻止 Mac 休眠或息屏的进程断言，并查阅最近的休眠与唤醒原因记录",
            subtitleEn: "Inspect processes holding active sleep assertions and review recent sleep/wake log entries",
            symbolName: "moon.zzz",
            accent: .battery
        ),
        SystemToolDescriptor(
            id: .displaySleepNow,
            category: .peripherals,
            kind: .action,
            requirement: .none,
            titleZh: "立即关闭显示器",
            titleEn: "Sleep Display",
            subtitleZh: "仅关闭屏幕背光而不让 Mac 进入系统休眠，适合挂机编译或下载时省电防窥",
            subtitleEn: "Turns off the display immediately without sleeping the system — ideal during builds or downloads",
            symbolName: "powersleep",
            accent: .battery
        ),
        SystemToolDescriptor(
            id: .lockScreen,
            category: .peripherals,
            kind: .action,
            requirement: .none,
            titleZh: "立即锁屏",
            titleEn: "Lock Screen",
            subtitleZh: "立即锁定当前桌面并显示锁屏界面，离开座位时快速保护隐私（免密调用系统原生锁屏）",
            subtitleEn: "Immediately locks the Mac screen to protect your session when stepping away",
            symbolName: "lock.desktopcomputer",
            accent: .battery
        ),
        SystemToolDescriptor(
            id: .screenTest,
            category: .peripherals,
            kind: .action,
            requirement: .none,
            titleZh: "屏幕坏点与色彩检测",
            titleEn: "Screen & Pixel Test",
            subtitleZh: "覆盖全部显示器的全屏纯色/50% 灰/渐变/棋盘格检测，快速排查坏点、漏光与烧屏残影",
            subtitleEn: "Multi-display full-screen color, 50% gray, gradient, and grid test for dead pixels, bleed, and burn-in",
            symbolName: "checkerboard.rectangle",
            accent: .gpu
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
            id: .networkDiagnostics,
            category: .network,
            kind: .action,
            requirement: .none,
            titleZh: "本机网络速查与自检",
            titleEn: "Network Diagnostics",
            subtitleZh: "速查局域网 IP、默认网关、生效 DNS 与 VPN 接口，支持手动触发分段连通性自检",
            subtitleEn: "Inspect local IP, gateway, active DNS, and VPN interfaces with an on-demand connectivity probe",
            symbolName: "antenna.radiowaves.left.and.right",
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
            id: .resetQuickLook,
            category: .recovery,
            kind: .action,
            requirement: .none,
            titleZh: "重置快速查看 (Quick Look)",
            titleEn: "Reset Quick Look",
            subtitleZh: "重启 Quick Look 预览服务并清空缩略图缓存，修复空格预览卡死或缩略图错乱",
            subtitleEn: "Resets the Quick Look server and clears thumbnail caches to fix stuck previews or broken thumbnails",
            symbolName: "doc.text.magnifyingglass",
            accent: .cpu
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
        ),
        SystemToolDescriptor(
            id: .toggleAppearance,
            category: .finder,
            kind: .stateful,
            requirement: .none,
            titleZh: "深浅色外观切换",
            titleEn: "Dark / Light Mode",
            subtitleZh: "在浅色与深色系统外观之间一键切换，适合强光办公或演示录屏",
            subtitleEn: "Switches macOS between Light and Dark appearance in one click",
            symbolName: "circle.lefthalf.filled",
            accent: .memory
        ),
        SystemToolDescriptor(
            id: .clipboardClean,
            category: .finder,
            kind: .action,
            requirement: .none,
            titleZh: "剪贴板清理 / 转纯文本",
            titleEn: "Clear Clipboard",
            subtitleZh: "一键清空剪贴板敏感内容，或剥离网页富文本格式仅保留纯文本",
            subtitleEn: "Clear sensitive clipboard contents or strip rich formatting down to plain text",
            symbolName: "doc.on.clipboard",
            accent: .thermal
        ),
        SystemToolDescriptor(
            id: .clearQuarantine,
            category: .finder,
            kind: .action,
            requirement: .none,
            titleZh: "解除应用隔离属性",
            titleEn: "Clear App Quarantine",
            subtitleZh: "检查应用或文件的隔离标记与签名状态，确认后安全移除 com.apple.quarantine 属性",
            subtitleEn: "Inspects quarantine metadata and code signature status, then safely removes com.apple.quarantine",
            symbolName: "checkmark.shield",
            accent: .gpu
        ),
        SystemToolDescriptor(
            id: .dsStoreManager,
            category: .finder,
            kind: .action,
            requirement: .none,
            titleZh: ".DS_Store 防生成与清理",
            titleEn: ".DS_Store Manager",
            subtitleZh: "禁止在 U 盘或网络卷生成 .DS_Store，并支持拖入目录递归扫描与安全清理",
            subtitleEn: "Prevent .DS_Store creation on USB/network drives and recursively clean a chosen folder",
            symbolName: "folder.badge.minus",
            accent: .disk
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
