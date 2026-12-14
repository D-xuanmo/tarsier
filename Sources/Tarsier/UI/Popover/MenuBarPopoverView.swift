import SwiftUI
import UniformTypeIdentifiers

enum PopoverTab: String, CaseIterable {
    case procs = "Top 进程"
    case ports = "监听端口"
    case locks = "文件查占用"
    case thermal = "温控"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .procs: return L10n.t("Top 进程", "Processes")
        case .ports: return L10n.t("监听端口", "Ports")
        case .locks: return L10n.t("文件查占用", "Locks")
        case .thermal: return L10n.t("温控", "Thermals")
        }
    }
}

enum PopoverProcSort: String, CaseIterable {
    case cpu = "CPU"
    case mem = "内存"

    @MainActor
    var localizedTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .mem: return L10n.t("内存", "Mem")
        }
    }
}

struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var advisor: EfficiencyAdvisor
    @ObservedObject var navigation: SystemMonitor.NavigationState
    @ObservedObject var connectionsState: SystemMonitor.ConnectionsState
    @ObservedObject var fileLocksState: SystemMonitor.FileLocksState
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updateManager = AppUpdateManager.shared
    var isPinned: Bool
    var onTogglePin: () -> Void
    var onOpenMainWindow: (MainNavTab, PerformanceSubTab?) -> Void

    init(
        monitor: SystemMonitor,
        settings: AppSettings,
        isPinned: Bool,
        onTogglePin: @escaping () -> Void,
        onOpenMainWindow: @escaping (MainNavTab, PerformanceSubTab?) -> Void
    ) {
        self.monitor = monitor
        self.advisor = monitor.advisor
        self.navigation = monitor.navigation
        self.connectionsState = monitor.connectionsState
        self.fileLocksState = monitor.fileLocksState
        self.settings = settings
        self.isPinned = isPinned
        self.onTogglePin = onTogglePin
        self.onOpenMainWindow = onOpenMainWindow
    }

    @State private var searchText: String = ""
    @State private var selectedTab: PopoverTab = .procs
    @State private var procSort: PopoverProcSort = .cpu
    @State private var isDropTargeted: Bool = false
    @State private var hoveredCard: PerformanceSubTab? = nil
    @State private var awaitingManualUpdateCheck: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.45)
            hardwareGrid
            Divider().opacity(0.45)
            lowerSection
            Divider().opacity(0.45)
            footerBar
        }
        .frame(width: 416, height: 742)
        .background(TarsierPalette.popoverBackdropScrim.ignoresSafeArea())
        .environment(\.locale, settings.locale)
        .onAppear {
            monitor.setPopoverVisible(true)
            monitor.setPopoverTab(selectedTab)
        }
        .onChangeCompat(of: selectedTab) { newTab in
            monitor.setPopoverTab(newTab)
        }
        .onChangeCompat(of: updateManager.status) { newStatus in
            if case .installFailed(let release, let error) = newStatus {
                awaitingManualUpdateCheck = false
                monitor.showToast(L10n.t(
                    "更新 v\(release.version) 失败：\(error.localizedMessage)",
                    "Update v\(release.version) failed: \(error.localizedMessage)"
                ))
                return
            }
            guard awaitingManualUpdateCheck else { return }
            switch newStatus {
            case .upToDate(let latest, _, let note):
                awaitingManualUpdateCheck = false
                if let note {
                    monitor.showToast(L10n.t(
                        "已是最新版本 v\(updateManager.currentVersion)（\(note.localizedText)）",
                        "Up to date: v\(updateManager.currentVersion) (\(note.localizedText))"
                    ))
                } else {
                    monitor.showToast(L10n.t("已是最新版本 v\(latest)", "Up to date: v\(latest)"))
                }
            case .updateAvailable(let release, _):
                awaitingManualUpdateCheck = false
                monitor.showToast(L10n.t(
                    "发现新版本 v\(release.version)，再点更新图标开始下载",
                    "Update v\(release.version) available — click again to download"
                ))
            case .readyToInstall(let staged):
                awaitingManualUpdateCheck = false
                monitor.showToast(L10n.t(
                    "新版本 v\(staged.release.version) 已下载就绪，点击更新图标重启",
                    "v\(staged.release.version) ready — click update icon to restart"
                ))
            case .failed(let error, _):
                awaitingManualUpdateCheck = false
                monitor.showToast(L10n.t(
                    "检查更新失败：\(error.localizedMessage)",
                    "Update check failed: \(error.localizedMessage)"
                ))
            case .idle, .checking, .downloading, .preparing, .installing, .installFailed:
                break
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("搜进程、PID 或 :端口", "Search process, PID, or :port"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onChangeCompat(of: searchText) { newValue in
                        if newValue.trimmingCharacters(in: .whitespaces).hasPrefix(":") {
                            selectedTab = .ports
                        }
                    }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button(action: onTogglePin) {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(isPinned ? Color.white : Color.secondary)
                    .background(
                        isPinned ? TarsierPalette.accentSolid : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(isPinned ? L10n.t("取消置顶", "Unpin Popover") : L10n.t("置顶浮窗", "Pin Popover"))

            Button {
                onOpenMainWindow(.processes, nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(.secondary)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.t("展开完整主窗口", "Open Main Window"))

            Button {
                handleUpdateButtonTap()
            } label: {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if case .downloading(_, let progress, _, _) = updateManager.status, let progress {
                            ZStack {
                                Circle()
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 2)
                                Circle()
                                    .trim(from: 0, to: max(0.06, progress))
                                    .stroke(TarsierPalette.update, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 13, height: 13)
                        } else if updateManager.isChecking || updateManager.isUpdating {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: updateManager.isReadyToInstall ? "arrow.clockwise.circle" : "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .frame(width: 26, height: 26)
                    .foregroundStyle(updateManager.hasUpdateAvailable ? Color.primary : Color.secondary)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    if updateManager.shouldShowUpdateDot {
                        Circle()
                            .fill(TarsierPalette.update)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), lineWidth: 0.5)
                            )
                            .offset(x: 3.5, y: -3.5)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(updateButtonTooltip)

            Button {
                onOpenMainWindow(.settings, nil)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(.secondary)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.t("偏好设置", "Settings"))

            Button {
                TarsierLinks.openRepository()
            } label: {
                GitHubMarkIcon(size: 13)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.t("打开 GitHub 仓库", "Open GitHub Repository"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - 2x3 Hardware Grid + Compact Thermal Bar

    private var hardwareGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return VStack(spacing: 8) {
            LazyVGrid(columns: cols, spacing: 8) {
            // 1. CPU
            miniCard(tab: .cpu) {
                HStack {
                    Label("CPU", systemImage: "cpu")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.1f%%", monitor.cpu.totalUsage))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                }
                SmoothWaveChart(
                    primary: monitor.cpuHistory,
                    secondary: monitor.cpuSysHistory,
                    primaryColor: TarsierPalette.cpu,
                    secondaryColor: TarsierPalette.cpuSystem,
                    maxValue: 100
                )
                .frame(height: 28)
                Text(cpuSubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 2. Memory
            miniCard(tab: .memory) {
                HStack {
                    Label(L10n.t("内存", "Memory"), systemImage: "memorychip")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(ByteFormat.memoryCompact(monitor.memory.usedBytes))/\(ByteFormat.memoryCompact(monitor.memory.totalBytes))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                memoryBar
                    .frame(height: 8)
                    .padding(.vertical, 10)
                HStack {
                    Text(L10n.t("压力\(monitor.memory.pressure.localizedTitle)", monitor.memory.pressure.localizedTitle))
                        .foregroundStyle(pressureColor)
                    Spacer()
                    Text("Swap \(ByteFormat.memoryCompact(monitor.memory.swapUsedBytes))")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11).monospacedDigit())
            }

            // 3. Network
            miniCard(tab: .network) {
                HStack {
                    Label(L10n.t("网络", "Network"), systemImage: "wifi")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("↓ \(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(TarsierPalette.network)
                }
                SmoothWaveChart(
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
                    primaryColor: TarsierPalette.network,
                    secondaryColor: TarsierPalette.cpu,
                    maxValue: 0
                )
                .frame(height: 28)
                Text("↑ \(ByteFormat.speed(monitor.network.upBytesPerSec)) · \(monitor.network.localizedPrimaryInterface)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 4. Disk
            miniCard(tab: .disk) {
                HStack {
                    Label(L10n.t("磁盘", "Disk"), systemImage: "internaldrive")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteFormat.speed(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                SmoothWaveChart(
                    primary: monitor.diskReadHistory,
                    secondary: monitor.diskWriteHistory,
                    primaryColor: TarsierPalette.memory,
                    secondaryColor: TarsierPalette.disk,
                    maxValue: 0
                )
                .frame(height: 28)
                Text(L10n.t(
                    "可用 \(ByteFormat.memoryCompact(monitor.disk.availableSpaceBytes)) · \(monitor.disk.volumeName)",
                    "\(ByteFormat.memoryCompact(monitor.disk.availableSpaceBytes)) free · \(monitor.disk.volumeName)"
                ))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 5. GPU
            miniCard(tab: .gpu) {
                HStack {
                    Label("GPU", systemImage: "display")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.0f%%", monitor.gpu.utilizationPercent))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(TarsierPalette.gpu)
                        .scaleEffect(x: min(1, max(0, monitor.gpu.utilizationPercent / 100.0)), y: 1, anchor: .leading)
                }
                .frame(height: 7)
                .padding(.vertical, 6)
                Text(gpuSubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 6. Battery
            miniCard(tab: .battery) {
                HStack {
                    Label(
                        L10n.t("电池", "Battery"),
                        systemImage: monitor.battery.isCharging
                            ? TarsierSymbols.batteryCharging
                            : (monitor.battery.isPassthrough ? "powerplug" : TarsierSymbols.batteryLevel)
                    )
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(monitor.battery.isPresent ? "\(monitor.battery.percentage)%" : L10n.t("交流电", "AC Power"))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .foregroundStyle(monitor.battery.isPresent && monitor.battery.percentage <= 20 ? TarsierPalette.danger : TarsierPalette.battery)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(monitor.battery.isPresent && monitor.battery.percentage <= 20 ? TarsierPalette.danger : TarsierPalette.battery)
                        .scaleEffect(x: CGFloat(monitor.battery.isPresent ? monitor.battery.percentage : 100) / 100.0, y: 1, anchor: .leading)
                }
                .frame(height: 7)
                .padding(.vertical, 6)
                Text(batterySubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .help(
                monitor.battery.isPresent
                    ? monitor.battery.powerTooltipText
                    : L10n.t("交流电供电（无内置电池）", "AC powered (no internal battery)")
            )
            }

            popoverThermalStrip
        }
        .padding(12)
    }

    private var popoverThermalStrip: some View {
        let thermal = monitor.thermal
        let fans = thermal.fans
        let hasFans = !fans.isEmpty
        let hasManual = thermal.hasManualFanMode
        let anyRunning = fans.contains { $0.currentRPM >= 50 }
        let isHovered = hoveredCard == .thermal
        let fillColor: Color = colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.085 : 0.055)
            : Color.white.opacity(isHovered ? 0.85 : 0.62)
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.16 : 0.09)
            : Color.black.opacity(isHovered ? 0.11 : 0.065)

        let tempSummary: String = {
            var parts: [String] = []
            if let cpuT = thermal.cpuTemperatureC {
                parts.append(String(format: "CPU %.0f°C", cpuT))
            }
            if let gpuT = thermal.gpuTemperatureC {
                parts.append(String(format: "GPU %.0f°C", gpuT))
            }
            if let sysW = thermal.systemPowerWatts {
                parts.append(String(format: "%.1fW", sysW))
            }
            if parts.isEmpty {
                return thermal.thermalPressure.localizedTitle
            }
            return parts.joined(separator: " · ")
        }()

        let fanSummary: String = {
            if fans.count >= 2 {
                return "\(Int(round(max(0, fans[0].currentRPM)))) / \(Int(round(max(0, fans[1].currentRPM)))) RPM"
            }
            if let first = fans.first {
                return "\(Int(round(max(0, first.currentRPM)))) RPM"
            }
            return L10n.t("被动散热", "Fanless")
        }()

        return Button {
            onOpenMainWindow(.performance, .thermal)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: anyRunning ? "fanblades.fill" : "fanblades")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hasManual ? TarsierPalette.warning : (anyRunning ? TarsierPalette.thermal : .secondary))

                Text(L10n.t("散热", "Thermal"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(verbatim: tempSummary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if hasManual {
                    Text(L10n.t("手动", "Manual"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(TarsierPalette.warning)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(TarsierPalette.warning.opacity(0.14), in: Capsule())
                }

                Text(verbatim: fanSummary)
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(hasManual ? TarsierPalette.warning : (hasFans && anyRunning ? TarsierPalette.thermal : .secondary))
                    .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fillColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredCard = hovering ? .thermal : (hoveredCard == .thermal ? nil : hoveredCard)
        }
        .help(L10n.t("点击打开散热与传感器面板", "Click to open Thermal & Sensors"))
    }

    private func miniCard<Content: View>(tab: PerformanceSubTab, @ViewBuilder content: () -> Content) -> some View {
        let isHovered = hoveredCard == tab
        let fillColor: Color = colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.085 : 0.055)
            : Color.white.opacity(isHovered ? 0.85 : 0.62)
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(isHovered ? 0.16 : 0.09)
            : Color.black.opacity(isHovered ? 0.11 : 0.065)

        return Button {
            onOpenMainWindow(.performance, tab)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                content()
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fillColor, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredCard = hovering ? tab : (hoveredCard == tab ? nil : hoveredCard)
        }
    }

    private var memoryBar: some View {
        GeometryReader { geo in
            let total = max(1.0, Double(monitor.memory.totalBytes))
            let appW = geo.size.width * (Double(monitor.memory.appBytes) / total)
            let wiredW = geo.size.width * (Double(monitor.memory.wiredBytes) / total)
            let compW = geo.size.width * (Double(monitor.memory.compressedBytes) / total)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                HStack(spacing: 0) {
                    TarsierPalette.cpu.frame(width: max(0, appW))
                    TarsierPalette.memory.frame(width: max(0, wiredW))
                    TarsierPalette.disk.frame(width: max(0, compW))
                }
                .clipShape(Capsule())
            }
        }
    }

    // MARK: - Lower Tab Section

    private var lowerSection: some View {
        VStack(spacing: 0) {
            HStack {
                TarsierSegmentedControl(
                    options: PopoverTab.allCases,
                    selection: $selectedTab,
                    title: \.localizedTitle,
                    size: .compact,
                    surface: .popover
                )

                Spacer()

                if selectedTab == .procs {
                    TarsierSegmentedControl(
                        options: PopoverProcSort.allCases,
                        selection: $procSort,
                        title: \.localizedTitle,
                        size: .compact,
                        surface: .popover
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ScrollView {
                VStack(spacing: 4) {
                    switch selectedTab {
                    case .procs:
                        if searchText.isEmpty {
                            EfficiencyCards(items: advisor.suggestions, accept: advisor.accept, ignore: advisor.ignore)
                        }
                        popoverProcessList
                    case .ports:
                        LazyVStack(spacing: 4) {
                            popoverPortsList
                        }
                    case .locks:
                        popoverFileLocksPane
                    case .thermal:
                        popoverThermalPane
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var popoverProcessList: some View {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = monitor.processes.filter { p in
            if q.isEmpty || q.hasPrefix(":") { return true }
            return p.name.lowercased().contains(q) || "\(p.pid)".contains(q) || p.appName.lowercased().contains(q)
        }
        let sorted = filtered.sorted { a, b in
            if procSort == .cpu {
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
            } else {
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
            }
            return a.pid < b.pid
        }
        let top = Array(sorted.prefix(12))

        return Group {
            if top.isEmpty {
                if !monitor.hasCompletedInitialSample && q.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.t("正在采集系统数据…", "Collecting system metrics…"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 28)
                } else {
                    Text(L10n.t("未找到匹配进程", "No matching processes"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 28)
                }
            } else {
                ForEach(top) { proc in
                    let ratio = procSort == .cpu
                        ? min(1.0, proc.cpuPercent / 100.0)
                        : min(1.0, Double(proc.memoryBytes) / max(1.0, Double(monitor.memory.totalBytes) * 0.25))
                    HStack(spacing: 8) {
                        PopoverAsyncProcessIcon(
                            monitor: monitor,
                            bundlePath: proc.bundlePath,
                            executablePath: proc.executablePath
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(proc.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(verbatim: "PID \(proc.pid) · \(proc.architecture.localizedTitle)")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(procSort == .cpu ? String(format: "%.1f%%", proc.cpuPercent) : ByteFormat.memoryCompact(proc.memoryBytes))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        Button {
                            monitor.terminateProcess(pid: proc.pid, name: proc.name, force: false)
                        } label: {
                            Text(L10n.t("结束", "Quit"))
                                .font(.system(size: 11))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background {
                        if ratio > 0.01 {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill((procSort == .cpu ? TarsierPalette.cpu : TarsierPalette.memory).opacity(colorScheme == .dark ? 0.18 : 0.12))
                                .scaleEffect(x: ratio, y: 1, anchor: .leading)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        monitor.selectedPid = proc.pid
                        onOpenMainWindow(.processes, nil)
                    }
                }
            }
        }
    }

    private var popoverPortsList: some View {
        let scan = connectionsState.scan
        let listening = scan.filtered(searchText, listeningOnly: true)
        return Group {
            if let warning = scan.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
            if listening.isEmpty && (scan.warning == nil || !scan.connections.isEmpty) {
                Text(L10n.t("当前没有匹配的监听端口", "No matching listening ports"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 28)
            } else {
                ForEach(listening) { conn in
                    HStack(spacing: 8) {
                        Text(verbatim: ":\(conn.localPort)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(TarsierPalette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(TarsierPalette.accentPillFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(TarsierPalette.accentPillBorder, lineWidth: 0.75)
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(conn.processName)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(verbatim: "\(conn.proto) · \(conn.localAddress) · PID \(conn.pid)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        PortReleaseAction(connection: conn, monitor: monitor)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        colorScheme == .dark ? Color.white.opacity(0.055) : Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }
            }
        }
    }

    private var popoverFileLocksPane: some View {
        VStack(spacing: 8) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 18))
                    .foregroundStyle(TarsierPalette.accent)
                Text(L10n.t("把文件、文件夹或外接硬盘拖到这里", "Drop a file, folder, or external drive here"))
                    .font(.system(size: 12, weight: .medium))
                TarsierActionButton(
                    L10n.t("选择文件 / 目录扫描", "Choose File / Folder"),
                    systemImage: "folder",
                    variant: .primary(accent: TarsierPalette.accentSolid),
                    size: .compact
                ) {
                    chooseFileToScan()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? TarsierPalette.accent : Color.primary.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isDropTargeted ? TarsierPalette.accentPillFill : Color.primary.opacity(0.03))
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            if !fileLocksState.fileLockTargetPath.isEmpty {
                HStack {
                    Text(fileLocksState.fileLockTargetPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(L10n.t("\(fileLocksState.fileLocks.count) 个占用", "\(fileLocksState.fileLocks.count) \(fileLocksState.fileLocks.count == 1 ? "lock" : "locks")"))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)

                if fileLocksState.isScanningFileLocks {
                    ProgressView().controlSize(.small).padding(10)
                } else if fileLocksState.fileLocks.isEmpty {
                    if let diag = fileLocksState.scanDiagnostics, diag.hasIncompleteCoverage {
                        Text(L10n.t(
                            "⚠ 未发现可读取的占用（\(diag.skippedOwnUserProcesses) 个用户进程 / \(diag.failedVnodeFds) 个句柄读取受限）",
                            "⚠ No accessible locks found (\(diag.skippedOwnUserProcesses) user procs / \(diag.failedVnodeFds) FDs unreadable)"
                        ))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TarsierPalette.warning)
                        .padding(.vertical, 8)
                    } else {
                        Text(L10n.t("✓ 当前没有进程占用该路径", "✓ No processes are using this path"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(TarsierPalette.success)
                            .padding(.vertical, 8)
                    }
                } else {
                    ForEach(fileLocksState.fileLocks) { lock in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: "\(lock.processName) (PID \(lock.pid))")
                                    .font(.system(size: 12, weight: .medium))
                                Text("\(lock.accessMode.localizedTitle) · \((lock.path as NSString).lastPathComponent)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            TarsierActionButton(L10n.t("结束", "Quit"), variant: .destructive, size: .compact) {
                                monitor.terminateProcess(pid: lock.pid, name: lock.processName, force: false)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var popoverThermalPane: some View {
        let thermal = monitor.thermal
        let fans = thermal.fans
        let hasManual = thermal.hasManualFanMode

        return VStack(spacing: 7) {
            MacThermalChassisView(
                thermal: thermal,
                isLaptop: monitor.battery.isPresent,
                compact: true
            )

            if !fans.isEmpty {
                Divider().opacity(0.45)

                HStack(spacing: 5) {
                    Text(L10n.t("风扇", "Fan"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    ForEach(FanControlPreset.allCases) { preset in
                        let isSelected: Bool = {
                            if preset == .auto { return !hasManual }
                            guard hasManual,
                                  let targetPct = preset.speedPercent,
                                  let manualFan = fans.first(where: \.isManualMode),
                                  let target = manualFan.targetRPM else { return false }
                            let mn = max(500.0, manualFan.minRPM ?? 1200.0)
                            let mx = max(mn + 1.0, manualFan.maxRPM ?? 6000.0)
                            let pct = ((target - mn) / (mx - mn)) * 100.0
                            return abs(pct - targetPct) <= 4.5
                        }()
                        let activeTint: Color = (preset == .auto) ? TarsierPalette.battery : TarsierPalette.thermal
                        Button {
                            if preset == .auto && !hasManual { return }
                            monitor.applyFanPreset(preset)
                        } label: {
                            Text(preset.localizedTitle)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    isSelected
                                        ? activeTint
                                        : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)),
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isUpdatingFanControl)
                    }

                    if monitor.isUpdatingFanControl {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.66),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065),
                    lineWidth: 0.75
                )
        )
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if let toast = navigation.toastMessage {
                Text(toast)
                    .font(.system(size: 11))
                    .foregroundStyle(TarsierPalette.accent)
                    .lineLimit(1)
            } else {
                Text(verbatim: L10n.t(
                    "\(monitor.runningAppCount) 个应用 · \(monitor.processes.count) 个进程",
                    "\(monitor.runningAppCount) apps · \(monitor.processes.count) processes"
                ))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.t("查看历史分析 →", "History Analysis →")) {
                onOpenMainWindow(.history, nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(TarsierPalette.accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func handleUpdateButtonTap() {
        switch updateManager.status {
        case .readyToInstall:
            updateManager.presentRestartConfirmation()
        case .updateAvailable(let release, _), .installFailed(let release, _):
            if release.supportsInAppUpdate {
                monitor.showToast(L10n.t("正在下载新版本 v\(release.version)...", "Downloading v\(release.version)..."))
                updateManager.startUpdate(for: release)
            } else {
                updateManager.openReleasePage(for: release)
            }
        case .downloading, .preparing, .installing:
            onOpenMainWindow(.settings, nil)
        case .checking:
            break
        default:
            awaitingManualUpdateCheck = true
            monitor.showToast(L10n.t("正在检查更新...", "Checking for updates..."))
            updateManager.checkForUpdates(userInitiated: true)
        }
    }

    private var updateButtonTooltip: String {
        switch updateManager.status {
        case .checking:
            return L10n.t("正在检查更新...", "Checking for updates...")
        case .downloading(let release, let progress, _, _):
            if let progress {
                let pct = Int((progress * 100).rounded())
                return L10n.t("正在下载 v\(release.version) (\(pct)%)，点击查看进度", "Downloading v\(release.version) (\(pct)%) — click to view")
            }
            return L10n.t("正在下载 v\(release.version)...", "Downloading v\(release.version)...")
        case .preparing(let release):
            return L10n.t("正在校验并解压 v\(release.version)...", "Verifying and extracting v\(release.version)...")
        case .readyToInstall(let staged):
            return L10n.t("新版本 v\(staged.release.version) 已下载完成，点击重启更新", "v\(staged.release.version) ready — click to restart & update")
        case .installing(let release):
            return L10n.t("正在安装 v\(release.version) 并重启...", "Installing v\(release.version) & restarting...")
        case .updateAvailable(let release, _):
            if release.supportsInAppUpdate {
                return L10n.t("发现新版本 v\(release.version)，点击自动下载并更新", "Update v\(release.version) available — click to download & update")
            }
            return L10n.t("发现新版本 v\(release.version)，点击查看发布页", "Update v\(release.version) available — click to view release")
        case .installFailed(let release, _):
            return L10n.t("v\(release.version) 更新失败，点击重试", "v\(release.version) update failed — click to retry")
        default:
            return L10n.t("检查更新", "Check for Updates")
        }
    }

    private var cpuSubtitle: String {
        let tempPart = monitor.cpu.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
        if let clusterSummary = monitor.cpu.popoverClusterUsageSummary {
            return "\(clusterSummary)\(tempPart)"
        }
        return L10n.format(
            "用户 %.0f%% · 系统 %.0f%%%@",
            "User %.0f%% · Sys %.0f%%%@",
            monitor.cpu.userUsage,
            monitor.cpu.systemUsage,
            tempPart
        )
    }

    private var gpuSubtitle: String {
        let mem = L10n.t(
            "显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))",
            "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"
        )
        if let temp = monitor.gpu.temperatureC {
            return "\(mem) · \(String(format: "%.0f°C", temp))"
        }
        return "\(monitor.gpu.modelName) · \(mem)"
    }

    private var pressureColor: Color {
        switch monitor.memory.pressure {
        case .normal: return TarsierPalette.success
        case .warning: return TarsierPalette.warning
        case .critical: return TarsierPalette.danger
        }
    }

    private var batterySubtitle: String {
        guard monitor.battery.isPresent else {
            return L10n.t("台式 Mac · 持续供电", "Desktop Mac · AC Power")
        }
        let pwr = monitor.battery.compactPowerText
        return L10n.t(
            "\(pwr) · 健康 \(monitor.battery.healthPercentage)% · \(monitor.battery.cycleCount)次",
            "\(pwr) · Health \(monitor.battery.healthPercentage)% · \(monitor.battery.cycleCount) cyc"
        )
    }

    private func chooseFileToScan() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            monitor.scanFileLocks(for: url.path)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                Task { @MainActor in
                    monitor.scanFileLocks(for: url.path)
                }
            } else if let url = item as? URL {
                Task { @MainActor in
                    monitor.scanFileLocks(for: url.path)
                }
            }
        }
        return true
    }
}

struct EfficiencyCards: View {
    let items: [EfficiencySuggestion]
    let accept: (EfficiencySuggestion) -> Void
    let ignore: (String, Bool) -> Void

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.t("能效建议", "Efficiency Suggestions"), systemImage: "leaf.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TarsierPalette.success)
                ForEach(items) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help("\(item.name) · PID \(item.process.pid)")
                            Text(item.detail)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Menu {
                            Button(L10n.t("忽略本次", "Ignore Once")) { ignore(item.key, false) }
                            Button(L10n.t("不再提醒此应用", "Mute This App")) { ignore(item.key, true) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel(L10n.t("提醒选项", "Suggestion Options"))
                        Button(L10n.t("开启能效模式", "Enable Efficiency Mode")) { accept(item) }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
            .padding(10)
            .background(TarsierPalette.success.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

private struct PopoverAsyncProcessIcon: View {
    let monitor: SystemMonitor
    let bundlePath: String?
    let executablePath: String
    var size: CGFloat = 16

    @State private var loadedKey: String = ""
    @State private var asyncImage: NSImage? = nil

    private var cacheKey: String {
        bundlePath ?? executablePath
    }

    var body: some View {
        let key = cacheKey
        let resolved = monitor.cachedIcon(for: bundlePath, executablePath: executablePath)
            ?? (loadedKey == key ? asyncImage : nil)
            ?? monitor.placeholderExecutableIcon

        Image(nsImage: resolved)
            .resizable()
            .frame(width: size, height: size)
            .task(id: key) {
                if monitor.cachedIcon(for: bundlePath, executablePath: executablePath) != nil {
                    asyncImage = nil
                    loadedKey = key
                    return
                }
                let expectedKey = key
                monitor.loadIconAsync(for: bundlePath, executablePath: executablePath) { img in
                    guard expectedKey == cacheKey else { return }
                    loadedKey = expectedKey
                    asyncImage = img
                }
            }
    }
}
