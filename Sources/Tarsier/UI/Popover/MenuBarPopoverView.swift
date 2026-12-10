import SwiftUI
import UniformTypeIdentifiers

enum PopoverTab: String, CaseIterable {
    case procs = "Top 进程"
    case ports = "监听端口"
    case locks = "文件查占用"
}

enum PopoverProcSort: String, CaseIterable {
    case cpu = "CPU"
    case mem = "内存"
}

struct MenuBarPopoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var monitor: SystemMonitor
    @Bindable var settings: AppSettings
    private let updateManager = AppUpdateManager.shared
    var isPinned: Bool
    var onTogglePin: () -> Void
    var onOpenMainWindow: (MainNavTab, PerformanceSubTab?) -> Void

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
        .frame(width: 416, height: 610)
        .onAppear {
            monitor.setPopoverShowingPorts(selectedTab == .ports)
        }
        .onChange(of: selectedTab) { _, newTab in
            monitor.setPopoverShowingPorts(newTab == .ports)
        }
        .onChange(of: updateManager.status) { _, newStatus in
            guard awaitingManualUpdateCheck else { return }
            switch newStatus {
            case .upToDate(let latest, _, let note):
                awaitingManualUpdateCheck = false
                if let note, !note.isEmpty {
                    monitor.showToast("已是最新版本 v\(updateManager.currentVersion)（\(note)）")
                } else {
                    monitor.showToast("已是最新版本 v\(latest)")
                }
            case .updateAvailable(let release, _):
                awaitingManualUpdateCheck = false
                monitor.showToast("发现新版本 v\(release.version)，再点更新图标前往下载")
            case .failed(let message, _):
                awaitingManualUpdateCheck = false
                monitor.showToast("检查更新失败：\(message)")
            case .idle, .checking:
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
                TextField("搜进程、PID 或 :端口", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onChange(of: searchText) { _, newValue in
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
                        isPinned ? Color.accentColor : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(isPinned ? "取消置顶" : "置顶浮窗")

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
            .help("展开完整主窗口")

            Button {
                if updateManager.hasUpdateAvailable {
                    onOpenMainWindow(.settings, nil)
                } else if !updateManager.isChecking {
                    awaitingManualUpdateCheck = true
                    monitor.showToast("正在检查更新...")
                    updateManager.checkForUpdates(userInitiated: true)
                }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if updateManager.isChecking {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .frame(width: 26, height: 26)
                    .foregroundStyle(updateManager.hasUpdateAvailable ? Color.primary : Color.secondary)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    if updateManager.hasUpdateAvailable {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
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
            .help("偏好设置")

            Button {
                TarsierLinks.openRepository()
            } label: {
                GitHubMarkIcon(size: 13)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("打开 GitHub 仓库")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - 2x3 Hardware Grid

    private var hardwareGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return LazyVGrid(columns: cols, spacing: 8) {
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
                    primaryColor: .blue,
                    secondaryColor: .orange,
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
                    Label("内存", systemImage: "memorychip")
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
                    Text("压力\(monitor.memory.pressure.rawValue)")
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
                    Label("网络", systemImage: "wifi")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("↓ \(ByteFormat.speedCompact(monitor.network.downBytesPerSec))")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(.green)
                }
                SmoothWaveChart(
                    primary: monitor.netDownHistory,
                    secondary: monitor.netUpHistory,
                    primaryColor: .green,
                    secondaryColor: .blue,
                    maxValue: 0
                )
                .frame(height: 28)
                Text("↑ \(ByteFormat.speed(monitor.network.upBytesPerSec)) · \(monitor.network.primaryInterface)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // 4. Disk
            miniCard(tab: .disk) {
                HStack {
                    Label("磁盘", systemImage: "internaldrive")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(ByteFormat.speed(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                }
                SmoothWaveChart(
                    primary: monitor.diskReadHistory,
                    secondary: monitor.diskWriteHistory,
                    primaryColor: .purple,
                    secondaryColor: .orange,
                    maxValue: 0
                )
                .frame(height: 28)
                Text("可用 \(ByteFormat.memoryCompact(monitor.disk.availableSpaceBytes)) · \(monitor.disk.volumeName)")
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
                        .fill(Color.pink)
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
                    Label("电池", systemImage: monitor.battery.isCharging ? "battery.100percent.bolt" : "battery.75percent")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(monitor.battery.isPresent ? "\(monitor.battery.percentage)%" : "交流电")
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .foregroundStyle(.green)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(monitor.battery.percentage <= 20 ? Color.red : Color.green)
                        .scaleEffect(x: CGFloat(monitor.battery.isPresent ? monitor.battery.percentage : 100) / 100.0, y: 1, anchor: .leading)
                }
                .frame(height: 7)
                .padding(.vertical, 6)
                Text(batterySubtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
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
                    Color.blue.frame(width: max(0, appW))
                    Color.purple.frame(width: max(0, wiredW))
                    Color.orange.frame(width: max(0, compW))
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
                    title: \.rawValue,
                    size: .compact,
                    surface: .popover
                )

                Spacer()

                if selectedTab == .procs {
                    TarsierSegmentedControl(
                        options: PopoverProcSort.allCases,
                        selection: $procSort,
                        title: \.rawValue,
                        size: .compact,
                        surface: .popover
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ScrollView {
                LazyVStack(spacing: 4) {
                    switch selectedTab {
                    case .procs:
                        popoverProcessList
                    case .ports:
                        popoverPortsList
                    case .locks:
                        popoverFileLocksPane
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
            procSort == .cpu ? a.cpuPercent > b.cpuPercent : a.memoryBytes > b.memoryBytes
        }
        let top = Array(sorted.prefix(12))

        return Group {
            if top.isEmpty {
                Text("未找到匹配进程")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 28)
            } else {
                ForEach(top) { proc in
                    let ratio = procSort == .cpu
                        ? min(1.0, proc.cpuPercent / 100.0)
                        : min(1.0, Double(proc.memoryBytes) / max(1.0, Double(monitor.memory.totalBytes) * 0.25))
                    HStack(spacing: 8) {
                        Image(nsImage: monitor.icon(for: proc.bundlePath, executablePath: proc.executablePath))
                            .resizable()
                            .frame(width: 16, height: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(proc.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(verbatim: "PID \(proc.pid) · \(proc.architecture.rawValue)")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(procSort == .cpu ? String(format: "%.1f%%", proc.cpuPercent) : ByteFormat.memoryCompact(proc.memoryBytes))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        Button {
                            monitor.terminateProcess(pid: proc.pid, name: proc.name, force: false)
                        } label: {
                            Text("结束")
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
                                .fill((procSort == .cpu ? Color.blue : Color.purple).opacity(0.12))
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
        let q = searchText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ":", with: "").lowercased()
        let listening = monitor.connections.filter { conn in
            guard conn.state == "LISTEN" else { return false }
            if q.isEmpty { return true }
            return "\(conn.localPort)".contains(q) || conn.processName.lowercased().contains(q)
        }
        return Group {
            if listening.isEmpty {
                Text("当前没有匹配的监听端口")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 28)
            } else {
                ForEach(Array(listening.prefix(15))) { conn in
                    HStack(spacing: 8) {
                        Text(verbatim: ":\(conn.localPort)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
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
                        Button {
                            monitor.terminateProcess(pid: conn.pid, name: conn.processName, force: false)
                        } label: {
                            Text("释放")
                                .font(.system(size: 11))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var popoverFileLocksPane: some View {
        VStack(spacing: 8) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.accentColor)
                Text("把文件、文件夹或外接硬盘拖到这里")
                    .font(.system(size: 12, weight: .medium))
                TarsierActionButton(
                    "选择文件 / 目录扫描",
                    systemImage: "folder",
                    variant: .primary(accent: TarsierPalette.cpu),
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
                        isDropTargeted ? Color.accentColor : Color.primary.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            if !monitor.fileLockTargetPath.isEmpty {
                HStack {
                    Text(monitor.fileLockTargetPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(monitor.fileLocks.count) 个占用")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)

                if monitor.isScanningFileLocks {
                    ProgressView().controlSize(.small).padding(10)
                } else if monitor.fileLocks.isEmpty {
                    Text("✓ 当前没有进程占用该路径")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)
                        .padding(.vertical, 8)
                } else {
                    ForEach(monitor.fileLocks) { lock in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: "\(lock.processName) (PID \(lock.pid))")
                                    .font(.system(size: 12, weight: .medium))
                                Text("\(lock.accessMode) · \((lock.path as NSString).lastPathComponent)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            TarsierActionButton("结束", variant: .destructive, size: .compact) {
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

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if let toast = monitor.toastMessage {
                Text(toast)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                Text(verbatim: "\(monitor.runningAppCount) 个应用 · \(monitor.processes.count) 个进程")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("查看历史回放 →") {
                onOpenMainWindow(.history, nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private var updateButtonTooltip: String {
        if updateManager.isChecking {
            return "正在检查更新..."
        }
        if let release = updateManager.availableRelease {
            return "发现新版本 v\(release.version)，点击查看更新"
        }
        return "检查更新"
    }

    private var cpuSubtitle: String {
        let tempPart = monitor.cpu.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
        if monitor.cpu.efficiencyCoreCount > 0 {
            return String(format: "P核 %.0f%% · E核 %.0f%%%@", monitor.cpu.pCoreAverage, monitor.cpu.eCoreAverage, tempPart)
        }
        return String(format: "用户 %.0f%% · 系统 %.0f%%%@", monitor.cpu.userUsage, monitor.cpu.systemUsage, tempPart)
    }

    private var gpuSubtitle: String {
        let mem = "显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"
        if let temp = monitor.gpu.temperatureC {
            return "\(mem) · \(String(format: "%.0f°C", temp))"
        }
        return "\(monitor.gpu.modelName) · \(mem)"
    }

    private var pressureColor: Color {
        switch monitor.memory.pressure {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private var batterySubtitle: String {
        guard monitor.battery.isPresent else { return "台式 Mac · 持续供电" }
        let pwr = String(format: "%.1fW", monitor.battery.powerWatts)
        return "\(pwr) · 健康 \(monitor.battery.healthPercentage)% · \(monitor.battery.cycleCount)次"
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
