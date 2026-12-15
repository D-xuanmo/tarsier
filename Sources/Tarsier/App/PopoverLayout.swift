import Foundation
import CoreGraphics

/// 悬浮面板小组件 4 大分类
enum PopoverWidgetCategory: String, CaseIterable, Identifiable, Sendable {
    case charts   // 图表监控卡（6 / 12）
    case status   // 轻量状态卡（4 / 6 / 12）
    case tools    // 快捷工具与开关（2 / 3 / 4 / 6 / 12，2 为纯图标）
    case panels   // 列表与交互面板（固定 12）

    var id: String { rawValue }

    var supportsIconMode: Bool {
        self == .tools
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .charts: return L10n.t("图表监控", "Charts")
        case .status: return L10n.t("轻量状态", "Status")
        case .tools: return L10n.t("快捷工具", "Quick Tools")
        case .panels: return L10n.t("列表面板", "Panels")
        }
    }

    @MainActor
    var localizedShortTitle: String {
        switch self {
        case .charts: return L10n.t("图表", "Charts")
        case .status: return L10n.t("状态", "Status")
        case .tools: return L10n.t("工具", "Tools")
        case .panels: return L10n.t("面板", "Panels")
        }
    }
}

/// 悬浮面板可摆放的所有模块种类（12 列 Bento 栅格）
enum PopoverWidgetKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    // 1. 图表监控卡（不可缩为图标：6 / 12）
    case cpu
    case memory
    case network
    case disk

    // 2. 轻量状态卡（可 3 列紧凑，不可缩为纯图标：4 / 6 / 12）
    case gpu
    case battery
    case thermal

    // 3. 快捷工具与开关（唯一支持 2/12 纯图标：2 / 3 / 4 / 6 / 12）
    case toolKeepAwake
    case toolChargeLimit
    case toolKeyboardLock
    case toolHideDesktopIcons
    case toolShowHiddenFiles
    case toolFlushDNS
    case toolSystemProxyReset
    case toolRestartWiFi
    case toolRestartFinder
    case toolRestartDock
    case toolRestartCoreAudio
    case toolRestartBluetooth
    case toolRebuildLaunchServices

    // 4. 列表与交互面板（固定 12 通栏）
    case tabGroup
    case procList
    case portList
    case fileLocks
    case thermalPanel
    case efficiency

    var id: String { rawValue }

    var category: PopoverWidgetCategory {
        switch self {
        case .cpu, .memory, .network, .disk:
            return .charts
        case .gpu, .battery, .thermal:
            return .status
        case .toolKeepAwake, .toolChargeLimit, .toolKeyboardLock,
             .toolHideDesktopIcons, .toolShowHiddenFiles,
             .toolFlushDNS, .toolSystemProxyReset, .toolRestartWiFi,
             .toolRestartFinder, .toolRestartDock, .toolRestartCoreAudio,
             .toolRestartBluetooth, .toolRebuildLaunchServices:
            return .tools
        case .tabGroup, .procList, .portList, .fileLocks, .thermalPanel, .efficiency:
            return .panels
        }
    }

    var systemToolID: SystemToolID? {
        switch self {
        case .toolKeepAwake: return .keepAwake
        case .toolChargeLimit: return .chargeLimit
        case .toolKeyboardLock: return .keyboardLock
        case .toolHideDesktopIcons: return .hideDesktopIcons
        case .toolShowHiddenFiles: return .showHiddenFiles
        case .toolFlushDNS: return .flushDNS
        case .toolSystemProxyReset: return .systemProxyReset
        case .toolRestartWiFi: return .restartWiFi
        case .toolRestartFinder: return .restartFinder
        case .toolRestartDock: return .restartDock
        case .toolRestartCoreAudio: return .restartCoreAudio
        case .toolRestartBluetooth: return .restartBluetooth
        case .toolRebuildLaunchServices: return .rebuildLaunchServices
        default: return nil
        }
    }

    /// 12 列制允许的合法跨度
    var allowedSpans: [Int] {
        switch category {
        case .charts:
            return [6, 12]
        case .status:
            return [4, 6, 12]
        case .tools:
            return [2, 3, 4, 6, 12]
        case .panels:
            return [12]
        }
    }

    var defaultSpan: Int {
        switch self {
        case .cpu, .memory, .network, .disk, .gpu, .battery:
            return 6
        case .thermal:
            return 12
        case .toolKeepAwake, .toolChargeLimit, .toolKeyboardLock,
             .toolHideDesktopIcons, .toolShowHiddenFiles,
             .toolFlushDNS, .toolSystemProxyReset, .toolRestartWiFi,
             .toolRestartFinder, .toolRestartDock, .toolRestartCoreAudio,
             .toolRestartBluetooth, .toolRebuildLaunchServices:
            return 3
        case .tabGroup, .procList, .portList, .fileLocks, .thermalPanel, .efficiency:
            return 12
        }
    }

    var supportsIconMode: Bool {
        allowedSpans.contains(2)
    }

    var isResizable: Bool {
        allowedSpans.count > 1
    }

    /// 将任意跨度校正为当前模块最接近的合法跨度
    func clampedSpan(_ rawSpan: Int) -> Int {
        if allowedSpans.contains(rawSpan) { return rawSpan }
        return nearestAllowedSpan(to: Double(rawSpan))
    }

    /// 拖动时根据连续目标列数吸附到最近的合法跨度
    func nearestAllowedSpan(to targetColumns: Double) -> Int {
        var best = allowedSpans[0]
        var bestDistance = abs(Double(best) - targetColumns)
        for candidate in allowedSpans.dropFirst() {
            let dist = abs(Double(candidate) - targetColumns)
            if dist < bestDistance {
                best = candidate
                bestDistance = dist
            }
        }
        return best
    }

    var symbolName: String {
        if let toolID = systemToolID {
            if toolID == .chargeLimit {
                return TarsierSymbols.batteryLevel
            }
            return SystemToolRegistry.descriptor(for: toolID).symbolName
        }
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .network: return "wifi"
        case .disk: return "internaldrive"
        case .gpu: return "display"
        case .battery: return TarsierSymbols.batteryLevel
        case .thermal: return "fanblades"
        case .tabGroup: return "rectangle.topthird.inset.filled"
        case .procList: return "list.bullet.rectangle"
        case .portList: return "network"
        case .fileLocks: return "lock.doc"
        case .thermalPanel: return "thermometer.medium"
        case .efficiency: return "leaf.fill"
        default: return "square.grid.2x2"
        }
    }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return L10n.t("内存", "Memory")
        case .network: return L10n.t("网络", "Network")
        case .disk: return L10n.t("磁盘", "Disk")
        case .gpu: return "GPU"
        case .battery: return L10n.t("电池", "Battery")
        case .thermal: return L10n.t("散热与风扇", "Thermal & Fans")
        case .toolKeepAwake: return L10n.t("防休眠", "Keep Awake")
        case .toolChargeLimit: return L10n.t("充电上限保护", "Charge Limit")
        case .toolKeyboardLock: return L10n.t("清洁键盘锁", "Keyboard Lock")
        case .toolHideDesktopIcons: return L10n.t("隐藏桌面图标", "Hide Desktop")
        case .toolShowHiddenFiles: return L10n.t("显示隐藏文件", "Hidden Files")
        case .toolFlushDNS: return L10n.t("刷新 DNS", "Flush DNS")
        case .toolSystemProxyReset: return L10n.t("重置系统代理", "Reset Proxy")
        case .toolRestartWiFi: return L10n.t("重启 Wi-Fi", "Restart Wi-Fi")
        case .toolRestartFinder: return L10n.t("重启访达", "Restart Finder")
        case .toolRestartDock: return L10n.t("重启程序坞", "Restart Dock")
        case .toolRestartCoreAudio: return L10n.t("重启音频服务", "Restart Audio")
        case .toolRestartBluetooth: return L10n.t("重启蓝牙服务", "Restart Bluetooth")
        case .toolRebuildLaunchServices: return L10n.t("重建打开方式", "Rebuild Open With")
        case .tabGroup: return L10n.t("聚合功能区", "Tabbed Hub")
        case .procList: return L10n.t("Top 进程", "Top Processes")
        case .portList: return L10n.t("监听端口", "Listening Ports")
        case .fileLocks: return L10n.t("文件查占用", "File Locks")
        case .thermalPanel: return L10n.t("温控调速面板", "Thermal Control")
        case .efficiency: return L10n.t("能效建议", "Efficiency Tips")
        }
    }

    /// 3/12 紧凑宽度使用的精简短名
    @MainActor
    var localizedShortTitle: String {
        switch self {
        case .thermal: return L10n.t("散热", "Thermal")
        case .toolKeepAwake: return L10n.t("防休眠", "Awake")
        case .toolChargeLimit: return L10n.t("限充", "Limit")
        case .toolKeyboardLock: return L10n.t("键盘锁", "KeyLock")
        case .toolHideDesktopIcons: return L10n.t("隐桌面", "Desktop")
        case .toolShowHiddenFiles: return L10n.t("隐藏项", "Dotfiles")
        case .toolFlushDNS: return L10n.t("清 DNS", "DNS")
        case .toolSystemProxyReset: return L10n.t("清代理", "Proxy")
        case .toolRestartWiFi: return "Wi-Fi"
        case .toolRestartFinder: return L10n.t("访达", "Finder")
        case .toolRestartDock: return L10n.t("程序坞", "Dock")
        case .toolRestartCoreAudio: return L10n.t("音频", "Audio")
        case .toolRestartBluetooth: return L10n.t("蓝牙", "BT")
        case .toolRebuildLaunchServices: return L10n.t("打开方式", "OpenWith")
        default: return localizedTitle
        }
    }

    /// 仅对非直白或有权限前提的模块提供 `?` 说明文案；直白模块返回 nil 保持界面极简
    @MainActor
    var localizedHelpText: String? {
        switch self {
        case .toolChargeLimit:
            return L10n.t(
                "限制电池充电上限并切入电源直通，长期插电办公保护电池健康（需特权助手或管理员权限）。",
                "Caps battery charge and switches to AC direct power to protect battery health (requires Privileged Helper or admin)."
            )
        case .toolKeyboardLock:
            return L10n.t(
                "临时屏蔽所有键盘按键方便擦拭，仅支持鼠标长按解锁并附自动倒计时兜底（需辅助功能权限）。",
                "Temporarily blocks all key presses for cleaning; unlock with mouse long-press or auto-timer (requires Accessibility)."
            )
        case .toolSystemProxyReset:
            return L10n.t(
                "一键清除残留的 HTTP / HTTPS / SOCKS / PAC 系统代理设置以恢复直连（需管理员或特权助手）。",
                "Clears stale HTTP / HTTPS / SOCKS / PAC system proxies to restore direct connections (requires Helper or admin)."
            )
        case .toolRebuildLaunchServices:
            return L10n.t(
                "重建系统 LaunchServices 数据库，清理访达右键「打开方式」中的重复旧条目。",
                "Rebuilds macOS LaunchServices database to clear duplicate entries in Finder's Open With menu."
            )
        case .toolFlushDNS, .toolRestartCoreAudio, .toolRestartBluetooth:
            return L10n.t(
                "通过持久化特权助手免密执行，未安装助手时将请求管理员授权。",
                "Runs passwordlessly via the Privileged Helper, or prompts for administrator approval if not installed."
            )
        case .tabGroup:
            return L10n.t(
                "将 Top 进程、监听端口、文件查占用与温控整合在一个标签面板内，节省浮窗纵向高度；可在右侧自由勾选要显示的标签。",
                "Combines Top Processes, Listening Ports, File Locks, and Thermals into one tabbed card to save vertical space."
            )
        case .efficiency:
            return L10n.t(
                "检测到高耗电后台进程时出现，一键切换能效核心运行；无建议时在浮窗中自动隐藏不占空间。",
                "Appears when high-energy background processes are detected; automatically hides when there are no active suggestions."
            )
        default:
            return nil
        }
    }

    /// 工具类模块在 12/12 通栏模式下的单行简述
    @MainActor
    var localizedFullRowCaption: String? {
        guard let toolID = systemToolID else { return nil }
        return SystemToolRegistry.descriptor(for: toolID).localizedSubtitle
    }

    /// 跨度对应的可读形态标签（供编辑态提示）
    @MainActor
    func localizedSpanTag(for span: Int) -> String {
        switch (category, span) {
        case (.tools, 2): return L10n.t("纯图标", "Icon")
        case (.tools, 3): return L10n.t("1/4 宽", "1/4")
        case (.tools, 4): return L10n.t("1/3 宽", "1/3")
        case (.status, 4): return L10n.t("1/3 宽", "1/3")
        case (_, 6): return L10n.t("半宽", "Half")
        case (_, 12): return L10n.t("通栏", "Full")
        default: return "\(span)/12"
        }
    }
}

/// 单个已放入画布的模块实例
struct PopoverWidgetItem: Codable, Identifiable, Equatable, Sendable {
    var id: String { kind.rawValue }
    let kind: PopoverWidgetKind
    var span: Int

    init(kind: PopoverWidgetKind, span: Int? = nil) {
        self.kind = kind
        self.span = kind.clampedSpan(span ?? kind.defaultSpan)
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case span
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(PopoverWidgetKind.self, forKey: .kind)
        let rawSpan = try container.decodeIfPresent(Int.self, forKey: .span) ?? kind.defaultSpan
        self.kind = kind
        self.span = kind.clampedSpan(rawSpan)
    }
}

/// 打包后的单行条目
struct PopoverLayoutRowItem: Identifiable, Equatable, Sendable {
    var id: String { widget.id }
    let widget: PopoverWidgetItem
    let flatIndex: Int
    /// 实际占用的列数（编辑态严格按 widget.span，运行态单卡落单行可自动撑满）
    let renderSpan: Int
}

/// 12 列流式打包后的单行结构
struct PopoverLayoutRow: Identifiable, Equatable, Sendable {
    let id: String
    let items: [PopoverLayoutRowItem]
    let usedColumns: Int

    var remainingColumns: Int {
        max(0, 12 - usedColumns)
    }
}

/// 悬浮面板预设方案
enum PopoverLayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case classic
    case iconDeck
    case minimalHardware
    case devOps

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .classic: return L10n.t("默认全览", "Default")
        case .iconDeck: return L10n.t("纯图标工具排", "Icon Deck")
        case .minimalHardware: return L10n.t("极简硬件看板", "Minimal Monitor")
        case .devOps: return L10n.t("开发运维", "DevOps")
        }
    }

    var config: PopoverLayoutConfig {
        switch self {
        case .classic:
            return .defaultConfig
        case .iconDeck:
            return PopoverLayoutConfig(
                widgets: [
                    PopoverWidgetItem(kind: .toolKeepAwake, span: 2),
                    PopoverWidgetItem(kind: .toolChargeLimit, span: 2),
                    PopoverWidgetItem(kind: .toolKeyboardLock, span: 2),
                    PopoverWidgetItem(kind: .toolHideDesktopIcons, span: 2),
                    PopoverWidgetItem(kind: .toolFlushDNS, span: 2),
                    PopoverWidgetItem(kind: .toolRestartFinder, span: 2),
                    PopoverWidgetItem(kind: .cpu, span: 6),
                    PopoverWidgetItem(kind: .memory, span: 6),
                    PopoverWidgetItem(kind: .network, span: 6),
                    PopoverWidgetItem(kind: .disk, span: 6),
                    PopoverWidgetItem(kind: .gpu, span: 4),
                    PopoverWidgetItem(kind: .battery, span: 4),
                    PopoverWidgetItem(kind: .thermal, span: 4),
                    PopoverWidgetItem(kind: .procList, span: 12)
                ],
                enabledGroupTabs: PopoverTab.allCases
            )
        case .minimalHardware:
            return PopoverLayoutConfig(
                widgets: [
                    PopoverWidgetItem(kind: .cpu, span: 12),
                    PopoverWidgetItem(kind: .memory, span: 6),
                    PopoverWidgetItem(kind: .network, span: 6),
                    PopoverWidgetItem(kind: .gpu, span: 4),
                    PopoverWidgetItem(kind: .battery, span: 4),
                    PopoverWidgetItem(kind: .thermal, span: 4)
                ],
                enabledGroupTabs: PopoverTab.allCases
            )
        case .devOps:
            return PopoverLayoutConfig(
                widgets: [
                    PopoverWidgetItem(kind: .toolKeepAwake, span: 3),
                    PopoverWidgetItem(kind: .toolFlushDNS, span: 3),
                    PopoverWidgetItem(kind: .toolSystemProxyReset, span: 3),
                    PopoverWidgetItem(kind: .toolRestartFinder, span: 3),
                    PopoverWidgetItem(kind: .cpu, span: 6),
                    PopoverWidgetItem(kind: .memory, span: 6),
                    PopoverWidgetItem(kind: .thermal, span: 12),
                    PopoverWidgetItem(kind: .portList, span: 12),
                    PopoverWidgetItem(kind: .procList, span: 12)
                ],
                enabledGroupTabs: [.ports, .procs, .locks, .thermal]
            )
        }
    }
}

/// 悬浮面板完整持久化配置（固定宽度 416pt，高度按内容自适应）
struct PopoverLayoutConfig: Codable, Equatable, Sendable {
    static let fixedPanelWidth: CGFloat = 416
    static let canvasHorizontalPadding: CGFloat = 12
    static let gridColumnCount: Int = 12
    static let gridSpacing: CGFloat = 8
    static let minPanelHeight: CGFloat = 230
    static let defaultMaxPanelHeight: CGFloat = 742

    var widgets: [PopoverWidgetItem]
    var enabledGroupTabs: [PopoverTab]

    init(
        widgets: [PopoverWidgetItem],
        enabledGroupTabs: [PopoverTab] = PopoverTab.allCases
    ) {
        self.widgets = widgets
        self.enabledGroupTabs = enabledGroupTabs
    }

    static var defaultConfig: PopoverLayoutConfig {
        PopoverLayoutConfig(
            widgets: [
                PopoverWidgetItem(kind: .cpu, span: 6),
                PopoverWidgetItem(kind: .memory, span: 6),
                PopoverWidgetItem(kind: .network, span: 6),
                PopoverWidgetItem(kind: .disk, span: 6),
                PopoverWidgetItem(kind: .gpu, span: 6),
                PopoverWidgetItem(kind: .battery, span: 6),
                PopoverWidgetItem(kind: .thermal, span: 12),
                PopoverWidgetItem(kind: .tabGroup, span: 12)
            ],
            enabledGroupTabs: PopoverTab.allCases
        )
    }

    /// 清洗去重并校正合法跨度与标签列表
    func sanitized() -> PopoverLayoutConfig {
        var seen = Set<PopoverWidgetKind>()
        var cleanWidgets: [PopoverWidgetItem] = []
        for item in widgets {
            guard !seen.contains(item.kind) else { continue }
            seen.insert(item.kind)
            cleanWidgets.append(PopoverWidgetItem(kind: item.kind, span: item.kind.clampedSpan(item.span)))
        }

        var seenTabs = Set<PopoverTab>()
        var cleanTabs: [PopoverTab] = []
        for tab in enabledGroupTabs {
            guard !seenTabs.contains(tab) else { continue }
            seenTabs.insert(tab)
            cleanTabs.append(tab)
        }
        if cleanTabs.isEmpty {
            cleanTabs = [.procs]
        }

        return PopoverLayoutConfig(widgets: cleanWidgets, enabledGroupTabs: cleanTabs)
    }

    // MARK: - Query Helpers

    func contains(_ kind: PopoverWidgetKind) -> Bool {
        widgets.contains { $0.kind == kind }
    }

    var containsSearchablePanel: Bool {
        contains(.tabGroup) || contains(.procList) || contains(.portList)
    }

    func needsPortsRefresh(activeGroupTab: PopoverTab) -> Bool {
        if contains(.portList) { return true }
        if contains(.tabGroup) && activeGroupTab == .ports && enabledGroupTabs.contains(.ports) {
            return true
        }
        return false
    }

    // MARK: - 12 列流式打包引擎

    /// 将一维模块列表打包成 12 列的行。
    /// - Parameter autoExpandSingleOrphan: 运行态下如果某行仅 1 张卡片且未满 12 列（且该卡片支持 12 列），自动撑满整行避免留白；编辑态设为 false 保留真实跨度与空槽提示。
    func packRows(autoExpandSingleOrphan: Bool, hideEmptyEfficiency: Bool = false) -> [PopoverLayoutRow] {
        var rows: [PopoverLayoutRow] = []
        var currentItems: [(widget: PopoverWidgetItem, index: Int)] = []
        var usedCols = 0

        func flushRow() {
            guard !currentItems.isEmpty else { return }
            let rowItems: [PopoverLayoutRowItem]
            let finalUsed: Int
            if autoExpandSingleOrphan,
               currentItems.count == 1,
               usedCols < Self.gridColumnCount,
               currentItems[0].widget.kind.allowedSpans.contains(Self.gridColumnCount) {
                let only = currentItems[0]
                rowItems = [PopoverLayoutRowItem(widget: only.widget, flatIndex: only.index, renderSpan: Self.gridColumnCount)]
                finalUsed = Self.gridColumnCount
            } else {
                rowItems = currentItems.map {
                    PopoverLayoutRowItem(widget: $0.widget, flatIndex: $0.index, renderSpan: $0.widget.span)
                }
                finalUsed = usedCols
            }
            let rowID = rowItems.map(\.id).joined(separator: "+")
            rows.append(PopoverLayoutRow(id: rowID, items: rowItems, usedColumns: finalUsed))
            currentItems = []
            usedCols = 0
        }

        for (idx, widget) in widgets.enumerated() {
            if hideEmptyEfficiency && widget.kind == .efficiency {
                continue
            }
            let span = widget.kind.clampedSpan(widget.span)
            if usedCols + span > Self.gridColumnCount && !currentItems.isEmpty {
                flushRow()
            }
            currentItems.append((PopoverWidgetItem(kind: widget.kind, span: span), idx))
            usedCols += span
        }
        flushRow()
        return rows
    }

    // MARK: - 动态高度估算（供 FloatingPanelController 自适应高度）

    /// 根据当前画布行内容估算理想浮窗高度（夹在 minPanelHeight...maxHeight 之间）
    func estimatedPanelHeight(
        hasEfficiencySuggestions: Bool,
        maxHeight: CGFloat = defaultMaxPanelHeight
    ) -> CGFloat {
        let topBarHeight: CGFloat = 46
        let footerBarHeight: CGFloat = 34
        let dividersHeight: CGFloat = 2
        let verticalPadding: CGFloat = 24

        let rows = packRows(
            autoExpandSingleOrphan: true,
            hideEmptyEfficiency: !hasEfficiencySuggestions
        )

        if rows.isEmpty {
            return min(maxHeight, max(Self.minPanelHeight, topBarHeight + footerBarHeight + 150))
        }

        var contentHeight: CGFloat = 0
        for (idx, row) in rows.enumerated() {
            if idx > 0 { contentHeight += Self.gridSpacing }
            contentHeight += Self.estimatedRowHeight(for: row)
        }

        let total = topBarHeight + footerBarHeight + dividersHeight + verticalPadding + contentHeight
        return min(maxHeight, max(Self.minPanelHeight, ceil(total)))
    }

    static func estimatedRowHeight(for row: PopoverLayoutRow) -> CGFloat {
        var maxH: CGFloat = 44
        for item in row.items {
            let h: CGFloat
            switch item.widget.kind.category {
            case .charts:
                h = item.renderSpan >= 12 ? 96 : 86
            case .status:
                if item.widget.kind == .thermal && item.renderSpan >= 12 {
                    h = 34
                } else if item.renderSpan <= 4 {
                    h = 68
                } else if item.renderSpan >= 12 {
                    h = 74
                } else {
                    h = 76
                }
            case .tools:
                switch item.renderSpan {
                case 2: h = 42
                case 3, 4: h = 42
                case 6: h = 48
                default: h = 52
                }
            case .panels:
                switch item.widget.kind {
                case .tabGroup: h = 340
                case .procList: h = 236
                case .portList: h = 200
                case .fileLocks: h = 152
                case .thermalPanel: h = 212
                case .efficiency: h = 74
                default: h = 120
                }
            }
            if h > maxH { maxH = h }
        }
        return maxH
    }

    // MARK: - 纯函数编辑操作

    mutating func addWidget(_ kind: PopoverWidgetKind, at index: Int? = nil) {
        guard !contains(kind) else { return }
        let newItem = PopoverWidgetItem(kind: kind, span: kind.defaultSpan)
        if let index {
            let clamped = max(0, min(index, widgets.count))
            widgets.insert(newItem, at: clamped)
        } else {
            widgets.append(newItem)
        }
    }

    mutating func removeWidget(_ kind: PopoverWidgetKind) {
        widgets.removeAll { $0.kind == kind }
    }

    mutating func moveWidget(from sourceIndex: Int, to destinationIndex: Int) {
        guard widgets.indices.contains(sourceIndex),
              widgets.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let item = widgets.remove(at: sourceIndex)
        widgets.insert(item, at: destinationIndex)
    }

    mutating func setSpan(_ span: Int, for kind: PopoverWidgetKind) {
        guard let idx = widgets.firstIndex(where: { $0.kind == kind }) else { return }
        widgets[idx].span = kind.clampedSpan(span)
    }

    mutating func cycleSpan(for kind: PopoverWidgetKind) {
        guard let idx = widgets.firstIndex(where: { $0.kind == kind }) else { return }
        let allowed = kind.allowedSpans
        guard allowed.count > 1 else { return }
        let current = widgets[idx].span
        if let pos = allowed.firstIndex(of: current) {
            widgets[idx].span = allowed[(pos + 1) % allowed.count]
        } else {
            widgets[idx].span = allowed[0]
        }
    }

    mutating func toggleGroupTab(_ tab: PopoverTab) {
        if let idx = enabledGroupTabs.firstIndex(of: tab) {
            guard enabledGroupTabs.count > 1 else { return }
            enabledGroupTabs.remove(at: idx)
        } else {
            enabledGroupTabs.append(tab)
        }
    }

    mutating func moveGroupTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard enabledGroupTabs.indices.contains(sourceIndex),
              enabledGroupTabs.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let tab = enabledGroupTabs.remove(at: sourceIndex)
        enabledGroupTabs.insert(tab, at: destinationIndex)
    }
}
