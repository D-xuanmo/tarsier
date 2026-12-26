import SwiftUI
import AppKit

/// 「实用工具」大面板工作台：
/// 采用「顶部焦点状态卡（充电上限保护通栏卡 + 清洁键盘锁 / 防休眠双卡）+ 下方左右均衡分组清单卡（网络代理 / 访达开关 / 系统服务修复）」
/// 两层秩序布局，避免多张异形卡片参差杂乱，实现一屏清晰浏览与一键操作。
struct ToolboxView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var toolManager: SystemToolManager
    @ObservedObject private var fanHelper = FanHelperManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permissions = SystemPermissionCenter.shared

    @State private var selectedCategory: SystemToolCategory = .all
    @State private var searchText: String = ""
    @State private var showChargeLimitAdvanced: Bool = false
    @State private var showProxyInspectorPopover: Bool = false
    @State private var showExternalVolumesPopover: Bool = false
    @State private var showSleepInspectorPopover: Bool = false
    @State private var showQuarantineSheet: Bool = false
    @State private var showNetworkDiagnosticsPopover: Bool = false
    @State private var showDSStoreSheet: Bool = false

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matchesFilter(_ id: SystemToolID) -> Bool {
        let tool = SystemToolRegistry.descriptor(for: id)
        if selectedCategory != .all && tool.category != selectedCategory {
            return false
        }
        guard !normalizedQuery.isEmpty else { return true }
        return tool.titleZh.lowercased().contains(normalizedQuery)
            || tool.titleEn.lowercased().contains(normalizedQuery)
            || tool.subtitleZh.lowercased().contains(normalizedQuery)
            || tool.subtitleEn.lowercased().contains(normalizedQuery)
    }

    private var showChargeLimitCard: Bool { monitor.battery.isPresent && matchesFilter(.chargeLimit) }
    private var showKeyboardCard: Bool { matchesFilter(.keyboardLock) }
    private var showKeepAwakeCard: Bool { matchesFilter(.keepAwake) }

    private var visiblePeripheralListTools: [SystemToolID] {
        ([.ejectAllVolumes, .sleepAssertions, .displaySleepNow, .lockScreen, .screenTest] as [SystemToolID]).filter(matchesFilter)
    }

    private var visibleNetworkTools: [SystemToolID] {
        ([.flushDNS, .systemProxyReset, .restartWiFi, .networkDiagnostics] as [SystemToolID]).filter(matchesFilter)
    }

    private var visibleFinderTools: [SystemToolID] {
        ([.hideDesktopIcons, .showHiddenFiles, .toggleAppearance, .clipboardClean, .clearQuarantine, .dsStoreManager] as [SystemToolID]).filter(matchesFilter)
    }

    private var visibleRecoveryTools: [SystemToolID] {
        ([.restartFinder, .restartDock, .restartCoreAudio, .restartBluetooth, .rebuildLaunchServices, .resetQuickLook] as [SystemToolID]).filter(matchesFilter)
    }

    private var hasAnyVisibleTool: Bool {
        showChargeLimitCard || showKeyboardCard || showKeepAwakeCard
            || !visiblePeripheralListTools.isEmpty
            || !visibleNetworkTools.isEmpty
            || !visibleFinderTools.isEmpty
            || !visibleRecoveryTools.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            topFilterBar
            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !hasAnyVisibleTool {
                        emptySearchView
                    } else {
                        // 第一排：电池充电上限保护通栏焦点卡（仅带内置电池的笔记本显示，桌面 Mac 自动隐藏）
                        if showChargeLimitCard {
                            chargeLimitHeroCard
                        }

                        // 第二排：核心状态焦点卡（清洁键盘锁 | 防休眠），2 列严格等高对称
                        if showKeyboardCard || showKeepAwakeCard {
                            AdaptiveCardGridLayout(minCardWidth: 380, spacing: 12) {
                                if showKeyboardCard {
                                    keyboardLockHeroCard
                                }
                                if showKeepAwakeCard {
                                    keepAwakeHeroCard
                                }
                            }
                        }

                        // 第三排：左右均衡分组清单卡（左：网络代理 3 项 + 访达开关与隔离 3 项；右：外设与休眠 2 项 + 系统修复 6 项）
                        let hasLeftColumn = !visibleNetworkTools.isEmpty || !visibleFinderTools.isEmpty
                        let hasRightColumn = !visiblePeripheralListTools.isEmpty || !visibleRecoveryTools.isEmpty

                        if hasLeftColumn && hasRightColumn {
                            AdaptiveCardGridLayout(minCardWidth: 420, spacing: 12) {
                                VStack(spacing: 12) {
                                    if !visibleNetworkTools.isEmpty {
                                        groupedListCard(
                                            title: L10n.t("网络与代理", "Network & Proxy"),
                                            icon: "network",
                                            accent: TarsierPalette.network,
                                            ids: visibleNetworkTools
                                        )
                                    }
                                    if !visibleFinderTools.isEmpty {
                                        groupedListCard(
                                            title: L10n.t("访达与演示开关", "Finder & Presentation"),
                                            icon: "macwindow",
                                            accent: TarsierPalette.accent,
                                            ids: visibleFinderTools
                                        )
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                                VStack(spacing: 12) {
                                    if !visiblePeripheralListTools.isEmpty {
                                        groupedListCard(
                                            title: L10n.t("外设与休眠工具", "Peripherals & Sleep"),
                                            icon: "externaldrive",
                                            accent: TarsierPalette.disk,
                                            ids: visiblePeripheralListTools
                                        )
                                    }
                                    if !visibleRecoveryTools.isEmpty {
                                        groupedListCard(
                                            title: L10n.t("系统服务快速修复", "System Service Recovery"),
                                            icon: "wrench.and.screwdriver",
                                            accent: TarsierPalette.accent,
                                            ids: visibleRecoveryTools
                                        )
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                        } else {
                            if !visiblePeripheralListTools.isEmpty {
                                groupedListCard(
                                    title: L10n.t("外设与休眠工具", "Peripherals & Sleep"),
                                    icon: "externaldrive",
                                    accent: TarsierPalette.disk,
                                    ids: visiblePeripheralListTools
                                )
                            }
                            if !visibleNetworkTools.isEmpty {
                                groupedListCard(
                                    title: L10n.t("网络与代理", "Network & Proxy"),
                                    icon: "network",
                                    accent: TarsierPalette.network,
                                    ids: visibleNetworkTools
                                )
                            }
                            if !visibleFinderTools.isEmpty {
                                groupedListCard(
                                    title: L10n.t("访达与演示开关", "Finder & Presentation"),
                                    icon: "macwindow",
                                    accent: TarsierPalette.accent,
                                    ids: visibleFinderTools
                                )
                            }
                            if !visibleRecoveryTools.isEmpty {
                                groupedListCard(
                                    title: L10n.t("系统服务快速修复", "System Service Recovery"),
                                    icon: "wrench.and.screwdriver",
                                    accent: TarsierPalette.accent,
                                    ids: visibleRecoveryTools
                                )
                            }
                        }
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            toolManager.refreshAllStates()
            consumePendingInspector()
        }
        .onChangeCompat(of: toolManager.pendingInspectorTool) { _ in
            consumePendingInspector()
        }
        .onChangeCompat(of: toolManager.lastEjectReport?.timestamp) { _ in
            if let report = toolManager.lastEjectReport, !report.failures.isEmpty {
                showExternalVolumesPopover = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fanHelper.refreshStatus()
        }
        .sheet(isPresented: $showQuarantineSheet) {
            QuarantineInspectorSheet(toolManager: toolManager)
        }
        .sheet(isPresented: $showDSStoreSheet) {
            DSStoreManagerSheet(toolManager: toolManager)
        }
    }

    // MARK: - Top Filter Bar (Consolidated Helper Pill)

    private var topFilterBar: some View {
        HStack(spacing: 10) {
            TarsierSegmentedControl(
                options: SystemToolCategory.allCases,
                selection: $selectedCategory,
                title: \.localizedTitle,
                size: .compact
            )

            Spacer(minLength: 8)

            privilegedHelperPill

            TarsierSearchField(
                placeholder: L10n.t("搜索工具...", "Search tools..."),
                text: $searchText
            )

            TarsierIconButton(systemImage: "arrow.clockwise", size: 28) {
                toolManager.refreshAllStates()
                monitor.showToast(L10n.t("已刷新工具状态与权限", "Tool states refreshed"))
            }
            .help(L10n.t("刷新系统代理、访达状态与权限", "Refresh proxy, Finder, and permission states"))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var privilegedHelperPill: some View {
        if fanHelper.status.isReady {
            HStack(spacing: 5) {
                Circle()
                    .fill(TarsierPalette.success)
                    .frame(width: 6, height: 6)
                Text(L10n.t("免密助手已就绪", "Helper Ready"))
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(TarsierPalette.success)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(TarsierPalette.success.opacity(0.11), in: Capsule())
            .help(L10n.t("充电上限保护、DNS 刷新、音频/蓝牙重启、系统代理关闭均已免密就绪", "Admin tools run without password prompts"))
        } else {
            Button {
                monitor.selectNav(.settings)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(L10n.t("免密助手未启用", "Helper Not Enabled"))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(TarsierPalette.subtleSurface, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help(L10n.t("首次使用带锁工具需管理员授权，更换应用构建后需重新授权", "Locked tools require administrator approval for each app build"))
        }
    }

    // MARK: - Hero Status Cards (Charge Limit, Keyboard Cleaning Lock & Keep Awake)

    private var chargeLimitHeroCard: some View {
        let isEnabled = toolManager.isChargeLimitEnabled
        let capability = toolManager.chargeLimitCapability
        let isSupported = capability.isSupported
        let isNativeMCL = capability.isNativeMCL
        let isTopUp = toolManager.isChargeLimitTopUpActive
        let isThermalPaused: Bool = {
            if case .thermalPaused = toolManager.chargeLimitPhase { return true }
            return false
        }()
        let accent: Color = {
            if isThermalPaused { return TarsierPalette.warning }
            if isTopUp { return TarsierPalette.accent }
            return TarsierPalette.battery
        }()
        let showAdminLock = capability.requiresPrivilegedHelper && !fanHelper.status.isReady
        let battery = monitor.battery
        let presetValues: [Int] = isNativeMCL
            ? capability.availableLimits
            : ChargeLimitPreset.allCases.map(\.rawValue)

        let subtitleText: String = {
            if !isSupported {
                return L10n.t(
                    "当前机型或 macOS 固件未开放充电上限控制接口",
                    "Battery charge limit controls are unavailable on this Mac or macOS version"
                )
            }
            if isEnabled {
                var parts: [String] = [
                    L10n.t("当前电量 \(battery.percentage)%", "Battery \(battery.percentage)%"),
                    battery.detailedPowerBadgeText
                ]
                if let temp = battery.temperatureC {
                    parts.append(String(format: "%.1f°C", temp))
                }
                if isNativeMCL {
                    parts.append(L10n.t("macOS 原生固件控电", "macOS Native MCL"))
                } else if !capability.usesHardwarePercentageLimit {
                    let resume = max(20, toolManager.chargeLimitPercent - toolManager.chargeLimitHysteresis)
                    parts.append(L10n.t("低于 \(resume)% 复充", "Resume ≤\(resume)%"))
                }
                return parts.joined(separator: " · ")
            }
            if isNativeMCL {
                return L10n.t(
                    "基于 macOS 原生受管充电上限（免密生效），长期插电自动限制电量并切入电源直通",
                    "Uses macOS native Managed Charge Limit (no password needed) to cap charge and switch to AC direct"
                )
            }
            return L10n.t(
                "长期插电办公时限制充电上限并切入电源直通，减少锂电池满电老化",
                "Caps charge and switches to AC direct power while plugged in to extend battery lifespan"
            )
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isEnabled ? accent : accent.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: isTopUp ? "bolt.fill" : "battery.75percent")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isEnabled ? Color.white : accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("充电上限保护", "Charge Limit"))
                            .font(.system(size: 14, weight: .bold))

                        if showAdminLock && isSupported {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .help(L10n.t("首次开启需管理员授权安装免密助手，之后免密", "Requires one-time admin approval to enable passwordless helper"))
                        }

                        if !isSupported {
                            statusPill(L10n.t("固件暂不支持", "Unsupported"), color: .secondary)
                        } else if isEnabled {
                            statusPill(toolManager.chargeLimitPhase.localizedBadgeText, color: accent)
                        }
                    }

                    Text(subtitleText)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(isEnabled ? accent : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if toolManager.isChargeLimitBusy {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.horizontal, 8)
                } else {
                    HStack(spacing: 8) {
                        if isEnabled {
                            TarsierActionButton(
                                isTopUp ? L10n.t("恢复限充", "Resume Cap") : L10n.t("临时充满 100%", "Top Up 100%"),
                                systemImage: isTopUp ? "arrow.uturn.backward" : "bolt.fill",
                                variant: isTopUp ? .primary(accent: TarsierPalette.accent) : .secondary,
                                size: .compact
                            ) {
                                toolManager.toggleChargeLimitTopUp()
                            }
                            .help(L10n.t("临时解除上限充至 100%，充满或拔电后自动恢复原上限", "Temporarily charges to 100%, then auto-resumes limit once full or unplugged"))
                        }

                        TarsierActionButton(
                            isEnabled ? L10n.t("关闭", "Disable") : L10n.t("开启保护", "Enable"),
                            systemImage: isEnabled ? "stop.fill" : "shield.lefthalf.filled",
                            variant: isEnabled ? .secondary : .primary(accent: accent),
                            size: .compact
                        ) {
                            toolManager.toggleChargeLimit()
                        }
                        .disabled(!isSupported)
                    }
                }
            }

            Rectangle().fill(TarsierPalette.hairline.opacity(0.75)).frame(height: 1)

            // 充电上限选择 + 高级选项折叠入口
            HStack(spacing: 10) {
                Text(L10n.t("充电上限", "Limit"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                HStack(spacing: 4) {
                    ForEach(presetValues, id: \.self) { value in
                        let selected = toolManager.chargeLimitPercent == value
                        Button {
                            toolManager.setChargeLimitPercent(value)
                        } label: {
                            Text("\(value)%")
                                .font(.system(size: 11, weight: selected ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(selected ? Color.white : .primary.opacity(0.8))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? accent : TarsierPalette.subtleSurface,
                                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!isSupported || toolManager.isChargeLimitBusy)
                    }
                }

                if !isNativeMCL {
                    HStack(spacing: 3) {
                        Button {
                            toolManager.setChargeLimitPercent(toolManager.chargeLimitPercent - 5)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 9.5, weight: .bold))
                                .frame(width: 22, height: 22)
                                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isSupported || toolManager.isChargeLimitBusy || toolManager.chargeLimitPercent <= 50)

                        Text("\(toolManager.chargeLimitPercent)%")
                            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .frame(minWidth: 36, alignment: .center)

                        Button {
                            toolManager.setChargeLimitPercent(toolManager.chargeLimitPercent + 5)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                                .frame(width: 22, height: 22)
                                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!isSupported || toolManager.isChargeLimitBusy || toolManager.chargeLimitPercent >= 95)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showChargeLimitAdvanced.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.t("高级设置", "Advanced"))
                            .font(.system(size: 11, weight: .medium))
                        Image(systemName: showChargeLimitAdvanced ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if showChargeLimitAdvanced {
                VStack(alignment: .leading, spacing: 9) {
                    Rectangle().fill(TarsierPalette.hairline.opacity(0.65)).frame(height: 1)

                    // 1. 复充滞回区间
                    if !toolManager.chargeLimitCapability.usesHardwarePercentageLimit {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(L10n.t("复充滞回区间", "Recharge Hysteresis"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                let resumePct = max(20, toolManager.chargeLimitPercent - toolManager.chargeLimitHysteresis)
                                Text(L10n.t(
                                    "到达 \(toolManager.chargeLimitPercent)% 停充后，电量降至 \(resumePct)% 以下再恢复充电，避免反复微充",
                                    "After stopping at \(toolManager.chargeLimitPercent)%, waits until ≤\(resumePct)% before recharging"
                                ))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            TarsierSegmentedControl(
                                options: ChargeLimitHysteresis.allCases,
                                selection: Binding(
                                    get: { ChargeLimitHysteresis(rawValue: toolManager.chargeLimitHysteresis) ?? .five },
                                    set: { toolManager.setChargeLimitHysteresis($0.rawValue) }
                                ),
                                title: \.localizedTitle,
                                size: .compact
                            )
                        }
                    }

                    // 2. 电池高温暂停充电（仅 SMC 禁充机型支持实时暂停）
                    if !isNativeMCL {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.t("电池高温暂停充电", "Thermal Charging Pause"))
                                .font(.system(size: 11.5, weight: .semibold))
                            let t = Int(round(toolManager.chargeLimitThermalPauseThresholdC))
                            Text(L10n.t(
                                "电池温度达到 \(t)°C 时自动暂停充电，降温至 \(t - 4)°C 后恢复",
                                "Pauses charging at \(t)°C and resumes once cooled to \(t - 4)°C"
                            ))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)

                        if toolManager.chargeLimitThermalPauseEnabled {
                            HStack(spacing: 3) {
                                Button {
                                    toolManager.setChargeLimitThermalPauseThreshold(toolManager.chargeLimitThermalPauseThresholdC - 2)
                                } label: {
                                    Image(systemName: "minus")
                                        .font(.system(size: 9, weight: .bold))
                                        .frame(width: 20, height: 20)
                                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(toolManager.chargeLimitThermalPauseThresholdC <= 36)

                                Text("\(Int(round(toolManager.chargeLimitThermalPauseThresholdC)))°C")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .frame(minWidth: 34)

                                Button {
                                    toolManager.setChargeLimitThermalPauseThreshold(toolManager.chargeLimitThermalPauseThresholdC + 2)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 9, weight: .bold))
                                        .frame(width: 20, height: 20)
                                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(toolManager.chargeLimitThermalPauseThresholdC >= 48)
                            }
                        }

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { toolManager.chargeLimitThermalPauseEnabled },
                                set: { toolManager.setChargeLimitThermalPauseEnabled($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    }

                    // 3. 退出时策略
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(isNativeMCL ? L10n.t("退出时还原原有限充设置", "Restore Previous Charge Limit on Quit")
                                 : L10n.t("退出 Tarsier 时恢复正常充电", "Restore Normal Charging on Quit"))
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(
                                isNativeMCL
                                    ? L10n.t(
                                        "仅还原本次由 Tarsier 修改的限充设置。关闭后保留当前上限。",
                                        "Only changes made by Tarsier this session are restored. Turn off to keep the current limit."
                                    )
                                    : L10n.t(
                                        "推荐保持开启，防止关闭 Tarsier 后误以为无法充电；下次启动 Tarsier 会自动恢复限充",
                                        "Recommended to prevent confusion after quitting; Charge Limit auto-resumes on next launch"
                                    )
                            )
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { toolManager.chargeLimitRestoreOnQuit },
                                set: { toolManager.setChargeLimitRestoreOnQuit($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    // 系统优化电池充电轻提示 + 后端信息
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                        Text(
                            isNativeMCL
                                ? L10n.t(
                                    "当前使用 macOS 原生 PowerUI 受管充电上限，休眠与重启期间由系统固件原生保持，无需管理员密码。",
                                    "Powered by macOS native PowerUI Managed Charge Limit — persists across sleep/reboot without root."
                                )
                                : L10n.t(
                                    "建议在「系统设置 → 电池」中关闭“优化电池充电”，避免与硬件限充互相干扰。",
                                    "Tip: Disable \"Optimized Battery Charging\" in System Settings → Battery to avoid conflicts."
                                )
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(capability.backend.displayTag)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.top, 2)
                }
            }

            if !toolManager.chargeLimitConflicts.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.warning)
                    Text(L10n.t(
                        "检测到系统同时存在其他限充工具（\(toolManager.chargeLimitConflicts.joined(separator: "、"))），请勿同时启用，以免互相抢占 SMC 导致充电异常。",
                        "Detected another charge limiter (\(toolManager.chargeLimitConflicts.joined(separator: ", "))). Avoid running both simultaneously."
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let err = toolManager.chargeLimitLastError, !err.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.danger)
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.danger)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(TarsierPalette.dangerPillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12, interactive: isEnabled)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isEnabled ? accent.opacity(0.5) : Color.clear, lineWidth: 1.2)
        )
    }

    private var keyboardLockHeroCard: some View {
        let isLocked = toolManager.isKeyboardLocked
        let isBlackout = toolManager.isScreenCleaningBlackoutActive
        let isActive = isLocked || isBlackout
        let accent = TarsierPalette.disk
        let needsAccess = permissions.accessibilityStatus != .granted

        let subtitleText: String = {
            if isBlackout && isLocked {
                return L10n.t(
                    "黑屏擦屏中 · 已拦截 \(toolManager.keyboardBlockedKeys) 次按键 · 移动鼠标显示解锁条",
                    "Black screen active · Blocked \(toolManager.keyboardBlockedKeys) keys · Move mouse to unlock"
                )
            }
            if isBlackout {
                return L10n.t(
                    "纯黑屏擦屏中（未锁键盘）· 移动鼠标或按 ESC 退出",
                    "Black screen active (keys unlocked) · Move mouse or press ESC to exit"
                )
            }
            if isLocked {
                return L10n.t(
                    "已拦截 \(toolManager.keyboardBlockedKeys) 次按键 · 长按浮窗解锁，或点左侧黑屏擦屏",
                    "Blocked \(toolManager.keyboardBlockedKeys) keys · Hold overlay to unlock or start Black Screen"
                )
            }
            return L10n.t(
                "擦拭键盘或屏幕时屏蔽按键，支持全屏纯黑幕布方便看清灰尘指纹",
                "Block keys while cleaning, with pure-black screen mode for wiping"
            )
        }()

        let statusBadgeText: String? = {
            if isBlackout && isLocked {
                return toolManager.keyboardRemainingSeconds.map {
                    L10n.t("黑屏锁定 \(formatTimer($0))", "Blackout \(formatTimer($0))")
                } ?? L10n.t("黑屏锁定", "Blackout")
            }
            if isBlackout {
                return L10n.t("黑屏擦屏", "Black Screen")
            }
            if isLocked {
                return toolManager.keyboardRemainingSeconds.map {
                    L10n.t("已锁定 \(formatTimer($0))", "Locked \(formatTimer($0))")
                } ?? L10n.t("已锁定", "Locked")
            }
            return nil
        }()

        let blackoutHelpText: String = {
            if isBlackout {
                return L10n.t("退出全屏纯黑幕布", "Exit pure-black screen overlay")
            }
            if isLocked {
                return L10n.t("覆盖全屏纯黑幕布便于擦拭屏幕（保持键盘锁定）", "Cover displays in pure black for wiping (keeps keyboard locked)")
            }
            if needsAccess {
                return L10n.t("全屏纯黑便于擦拭屏幕（未授辅助功能，仅纯黑屏不锁键盘）", "Pure-black screen for wiping (Accessibility not granted; screen only)")
            }
            return L10n.t("全屏纯黑并同步锁定键盘，便于一起擦拭屏幕与键盘", "Pure-black screen + keyboard lock together for cleaning")
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? accent : accent.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: (isBlackout && !isLocked) ? "display" : "keyboard.badge.ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("清洁键盘锁", "Keyboard Cleaning Lock"))
                            .font(.system(size: 14, weight: .bold))
                            .lineLimit(1)
                        if let statusBadgeText {
                            statusPill(statusBadgeText, color: accent)
                        }
                    }
                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isActive ? accent : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    TarsierActionButton(
                        isBlackout ? L10n.t("退出黑屏", "Exit Black") : L10n.t("黑屏擦屏", "Black Screen"),
                        systemImage: isBlackout ? "xmark" : "display",
                        variant: isBlackout ? .destructive : .secondary,
                        size: .compact
                    ) {
                        toolManager.toggleScreenCleaningBlackout()
                    }
                    .help(blackoutHelpText)

                    TarsierActionButton(
                        isLocked ? L10n.t("解除锁定", "Unlock") : L10n.t("锁定键盘", "Lock"),
                        systemImage: isLocked ? "lock.open.fill" : "lock.fill",
                        variant: isLocked ? .destructive : .primary(accent: accent),
                        size: .compact
                    ) {
                        toolManager.toggleKeyboardLock()
                    }
                }
                .fixedSize()
            }

            Rectangle().fill(TarsierPalette.hairline.opacity(0.75)).frame(height: 1)

            HStack(spacing: 8) {
                Text(L10n.t("自动解锁", "Auto-Unlock"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Spacer(minLength: 4)

                TarsierSegmentedControl(
                    options: KeyboardLockDuration.allCases,
                    selection: $toolManager.keyboardLockDuration,
                    title: \.localizedTitle,
                    size: .compact
                )
                .disabled(isLocked)
            }

            if needsAccess {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.warning)

                    Text(L10n.t(
                        "锁键盘需为「Tarsier 键盘锁」授权辅助功能（仅需一次，主程序更新自动保留）；纯黑屏擦屏无需权限",
                        "Locking keys needs Accessibility for Tarsier KeyLock (preserved across updates); Black Screen works without permission"
                    ))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                    Spacer(minLength: 4)

                    Button(L10n.t("打开设置", "Settings")) {
                        permissions.openSystemSettings(for: .accessibility)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TarsierPalette.warning)
                    .fixedSize()

                    Button(permissions.isResetting(.accessibility) ? L10n.t("重置中...", "Resetting...") : L10n.t("重置旧记录", "Reset TCC")) {
                        permissions.resetRecord(for: .accessibility) { ok in
                            monitor.showToast(
                                ok
                                    ? SystemPermissionKind.accessibility.localizedResetSuccessMessage
                                    : SystemPermissionKind.accessibility.localizedResetFallbackMessage
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TarsierPalette.accent)
                    .disabled(permissions.isResetting(.accessibility))
                    .fixedSize()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(TarsierPalette.warningPillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12, interactive: isActive)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isActive ? accent.opacity(0.5) : Color.clear, lineWidth: 1.2)
        )
    }

    private var keepAwakeHeroCard: some View {
        let isActive = toolManager.isKeepAwakeActive
        let accent = TarsierPalette.battery

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? accent : accent.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("防休眠", "Keep Awake"))
                            .font(.system(size: 14, weight: .bold))
                        if isActive {
                            statusPill(
                                toolManager.keepAwakeRemainingSeconds.map { L10n.t("剩余 \(formatTimer($0))", "\($0 > 0 ? formatTimer($0) : "0:00") left") }
                                    ?? L10n.t("常驻生效", "Active"),
                                color: accent
                            )
                        }
                    }
                    Text(L10n.t("构建、下载或演示期间防止 Mac 自动休眠或息屏", "Prevent Mac sleep or display dimming via native IOKit"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                TarsierActionButton(
                    isActive ? L10n.t("停止", "Stop") : L10n.t("开启", "Enable"),
                    systemImage: isActive ? "stop.fill" : "play.fill",
                    variant: isActive ? .secondary : .primary(accent: accent),
                    size: .compact
                ) {
                    toolManager.toggleKeepAwake()
                }
            }

            Rectangle().fill(TarsierPalette.hairline.opacity(0.75)).frame(height: 1)

            HStack(spacing: 8) {
                TarsierSegmentedControl(
                    options: KeepAwakeMode.allCases,
                    selection: Binding(
                        get: { toolManager.keepAwakeMode },
                        set: { newMode in
                            toolManager.keepAwakeMode = newMode
                            toolManager.restartKeepAwakeIfActive()
                        }
                    ),
                    title: \.localizedTitle,
                    size: .compact
                )

                Spacer(minLength: 4)

                TarsierSegmentedControl(
                    options: KeepAwakeDuration.allCases,
                    selection: Binding(
                        get: { toolManager.keepAwakeDuration },
                        set: { newDur in
                            toolManager.keepAwakeDuration = newDur
                            toolManager.restartKeepAwakeIfActive()
                        }
                    ),
                    title: \.localizedTitle,
                    size: .compact
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12, interactive: isActive)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isActive ? accent.opacity(0.5) : Color.clear, lineWidth: 1.2)
        )
    }

    // MARK: - Grouped List Card (Clean Settings-Style Rows)

    private func groupedListCard(
        title: String,
        icon: String,
        accent: Color,
        ids: [SystemToolID]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(ids.enumerated()), id: \.element) { idx, id in
                    if idx > 0 {
                        Rectangle()
                            .fill(TarsierPalette.hairline.opacity(0.7))
                            .frame(height: 1)
                            .padding(.leading, 52)
                    }
                    toolListRow(for: id, groupAccent: accent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .tarsierGlassCard(cornerRadius: 12)
    }

    private func toolListRow(for id: SystemToolID, groupAccent: Color) -> some View {
        let tool = SystemToolRegistry.descriptor(for: id)
        let isRunning = toolManager.runningToolIDs.contains(id)
        let showAdminLock = tool.requirement == .administrator && !fanHelper.status.isReady

        return HStack(spacing: 11) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(groupAccent.opacity(0.11))
                        .frame(width: 28, height: 28)
                    Image(systemName: tool.symbolName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(groupAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(tool.localizedTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        if showAdminLock {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .help(L10n.t("首次执行需管理员授权安装免密助手，之后免密", "Requires one-time admin approval to enable passwordless helper"))
                        }

                        if tool.id == .systemProxyReset {
                            Button {
                                openProxyInspectorPopover()
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(showProxyInspectorPopover ? TarsierPalette.accent : Color.secondary.opacity(0.72))
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("查看系统代理说明与各网络接口详情", "View system proxy explanation and interface details"))
                        }
                    }

                    rowSubtitle(for: tool)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                switch tool.id {
                case .systemProxyReset:
                    openProxyInspectorPopover()
                case .ejectAllVolumes:
                    openExternalVolumesPopover()
                case .sleepAssertions:
                    openSleepInspectorPopover()
                case .clearQuarantine:
                    showQuarantineSheet = true
                case .networkDiagnostics:
                    openNetworkDiagnosticsPopover()
                case .dsStoreManager:
                    showDSStoreSheet = true
                case .screenTest:
                    toolManager.runAction(.screenTest)
                default:
                    break
                }
            }

            rowTrailingControl(for: tool, isRunning: isRunning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func rowSubtitle(for tool: SystemToolDescriptor) -> some View {
        if tool.id == .systemProxyReset {
            if toolManager.isInspectingProxies && toolManager.proxySnapshots.isEmpty {
                Text(L10n.t("正在检测网络代理状态...", "Checking network proxy status..."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let error = toolManager.proxyReadError {
                HStack(spacing: 4) {
                    Circle()
                        .fill(TarsierPalette.warning)
                        .frame(width: 5.5, height: 5.5)
                    Text(L10n.t("代理状态读取失败，点击查看详情", "Proxy status unavailable — click for details"))
                        .font(.system(size: 11))
                        .foregroundStyle(TarsierPalette.warning)
                        .lineLimit(1)
                }
                .help(error)
            } else {
                let active = toolManager.proxySnapshots.filter(\.hasAnyActiveProxy)
                if active.isEmpty {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(TarsierPalette.success)
                            .frame(width: 5.5, height: 5.5)
                        Text(L10n.t("当前直连 · 排查代理软件残留导致断网时使用", "Direct connection · clear stale proxies if apps lose network"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .help(tool.localizedSubtitle)
                } else {
                    let fullDetail = active
                        .map { "\($0.serviceName): \($0.activeSummaries.joined(separator: ", "))" }
                        .joined(separator: "\n")
                    let summaryText: String = {
                        if active.count == 1, let only = active.first {
                            let protos = only.activeEntries.map(\.protocolLabel).joined(separator: " / ")
                            return L10n.t(
                                "\(only.serviceName) 已开启 \(protos) 代理 · 点击查看详情",
                                "\(only.serviceName): \(protos) active · click to inspect"
                            )
                        } else {
                            let names = active.prefix(2).map(\.serviceName).joined(separator: "、")
                            let suffixZh = active.count > 2 ? "等" : ""
                            let suffixEn = active.count > 2 ? "..." : ""
                            return L10n.t(
                                "\(active.count) 个网络服务已开启代理（\(names)\(suffixZh)）· 点击查看详情",
                                "\(active.count) services have active proxies (\(names)\(suffixEn)) · click to inspect"
                            )
                        }
                    }()
                    HStack(spacing: 4) {
                        Circle()
                            .fill(TarsierPalette.warning)
                            .frame(width: 5.5, height: 5.5)
                        Text(summaryText)
                            .font(.system(size: 11))
                            .foregroundStyle(TarsierPalette.warning)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .help(fullDetail)
                }
            }
        } else if tool.id == .ejectAllVolumes {
            let count = toolManager.externalVolumes.count
            let hasFailure = (toolManager.lastEjectReport?.failures.isEmpty == false)
                && !toolManager.externalVolumes.isEmpty
            HStack(spacing: 4) {
                Circle()
                    .fill(hasFailure ? TarsierPalette.warning : (count > 0 ? TarsierPalette.disk : TarsierPalette.success))
                    .frame(width: 5.5, height: 5.5)
                Text(
                    count == 0
                        ? L10n.t("当前无外接磁盘或镜像", "No ejectable external drives mounted")
                        : (hasFailure
                            ? L10n.t("部分磁盘未能推出 · 点击排查占用进程", "Some drives busy · click to inspect locks")
                            : L10n.t("已挂载 \(count) 个外接卷 · 点击查看或全部推出", "\(count) mounted · click to inspect or eject all"))
                )
                .font(.system(size: 11))
                .foregroundStyle(hasFailure ? TarsierPalette.warning : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        } else if tool.id == .sleepAssertions {
            let count = toolManager.sleepAssertions.count
            HStack(spacing: 4) {
                Circle()
                    .fill(count > 0 ? TarsierPalette.warning : TarsierPalette.success)
                    .frame(width: 5.5, height: 5.5)
                Text(
                    count == 0
                        ? L10n.t("当前可正常休眠 · 点击查看最近唤醒记录", "No active blockers · click to view wake log")
                        : L10n.t("\(count) 项阻止休眠或息屏 · 点击查看详情", "\(count) active sleep \(count == 1 ? "blocker" : "blockers") · click to inspect")
                )
                .font(.system(size: 11))
                .foregroundStyle(count > 0 ? TarsierPalette.warning : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        } else if tool.id == .networkDiagnostics {
            let snap = toolManager.networkSnapshot
            HStack(spacing: 4) {
                Circle()
                    .fill(snap?.localIPv4 != nil ? TarsierPalette.success : TarsierPalette.warning)
                    .frame(width: 5.5, height: 5.5)
                Text(
                    snap?.localIPv4.map { ip in
                        let iface = snap?.primaryInterface ?? "LAN"
                        return L10n.t("\(iface) · \(ip) · 点击查看 DNS 与自检", "\(iface) · \(ip) · click for DNS & probe")
                    } ?? L10n.t("点击速查本机 IP、网关、DNS 与连通性自检", "Inspect local IP, gateway, DNS & connectivity probe")
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        } else if tool.id == .toggleAppearance {
            Text(
                toolManager.isSystemDarkMode
                    ? L10n.t("当前为深色外观 · 切换为浅色", "Currently Dark · toggle to switch to Light")
                    : L10n.t("当前为浅色外观 · 切换为深色", "Currently Light · toggle to switch to Dark")
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        } else if tool.id == .dsStoreManager {
            let usb = toolManager.dsStorePrefs.dontWriteUSBStores
            let net = toolManager.dsStorePrefs.dontWriteNetworkStores
            let desc: String = {
                if usb && net {
                    return L10n.t("已禁止外接卷与网络卷生成 · 点击清理目录", "Blocked on USB & network drives · click to clean folders")
                } else if usb {
                    return L10n.t("已禁止外接卷生成 · 点击管理与清理", "Blocked on USB drives · click to manage & clean")
                } else if net {
                    return L10n.t("已禁止网络卷生成 · 点击管理与清理", "Blocked on network drives · click to manage & clean")
                }
                return L10n.t("禁止外接盘/网络盘生成，或按目录清理", "Prevent on USB/network drives or clean a folder")
            }()
            HStack(spacing: 4) {
                if usb || net {
                    Circle()
                        .fill(TarsierPalette.success)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            Text(shortSubtitle(for: tool.id))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private func rowTrailingControl(for tool: SystemToolDescriptor, isRunning: Bool) -> some View {
        if tool.id == .systemProxyReset {
            HStack(spacing: 6) {
                TarsierIconButton(systemImage: "arrow.clockwise", size: 24) {
                    toolManager.refreshProxySnapshots()
                }
                .disabled(toolManager.isInspectingProxies || isRunning)
                .help(L10n.t("重新检查系统代理", "Recheck system proxies"))

                TarsierActionButton(
                    isRunning ? L10n.t("处理中...", "Working...") : L10n.t("查看", "Inspect"),
                    variant: .secondary,
                    size: .compact
                ) {
                    openProxyInspectorPopover()
                }
                .popover(isPresented: $showProxyInspectorPopover, arrowEdge: .bottom) {
                    systemProxyInspectorPopover
                }
            }
        } else if tool.id == .ejectAllVolumes {
            HStack(spacing: 6) {
                TarsierIconButton(systemImage: "arrow.clockwise", size: 24) {
                    toolManager.refreshExternalVolumes()
                }
                .disabled(toolManager.isRefreshingExternalVolumes || isRunning)
                .help(L10n.t("重新检测外接磁盘", "Refresh external volumes"))

                TarsierActionButton(
                    isRunning ? L10n.t("推出中...", "Ejecting...") : L10n.t("查看", "Inspect"),
                    variant: .secondary,
                    size: .compact
                ) {
                    openExternalVolumesPopover()
                }
                .popover(isPresented: $showExternalVolumesPopover, arrowEdge: .bottom) {
                    ExternalVolumesInspectorPopover(toolManager: toolManager) { path in
                        showExternalVolumesPopover = false
                        monitor.openFileLocksForPath(path)
                    }
                }
            }
        } else if tool.id == .sleepAssertions {
            TarsierActionButton(
                L10n.t("查看", "Inspect"),
                variant: .secondary,
                size: .compact
            ) {
                openSleepInspectorPopover()
            }
            .popover(isPresented: $showSleepInspectorPopover, arrowEdge: .bottom) {
                SleepAssertionsInspectorPopover(toolManager: toolManager) { pid in
                    showSleepInspectorPopover = false
                    monitor.selectedPid = pid
                    monitor.selectNav(.processes)
                }
            }
        } else if tool.id == .clearQuarantine {
            TarsierActionButton(
                L10n.t("检查", "Inspect"),
                variant: .secondary,
                size: .compact
            ) {
                showQuarantineSheet = true
            }
        } else if tool.id == .networkDiagnostics {
            HStack(spacing: 6) {
                TarsierIconButton(systemImage: "arrow.clockwise", size: 24) {
                    toolManager.refreshNetworkSnapshot()
                }
                .disabled(toolManager.isRefreshingNetworkSnapshot || toolManager.isProbingConnectivity)
                .help(L10n.t("刷新本地网络信息", "Refresh local network snapshot"))

                TarsierActionButton(
                    L10n.t("查看", "Inspect"),
                    variant: .secondary,
                    size: .compact
                ) {
                    openNetworkDiagnosticsPopover()
                }
                .popover(isPresented: $showNetworkDiagnosticsPopover, arrowEdge: .bottom) {
                    NetworkDiagnosticsInspectorPopover(toolManager: toolManager) { _, label in
                        monitor.showToast(label)
                    }
                }
            }
        } else if tool.id == .dsStoreManager {
            TarsierActionButton(
                L10n.t("管理", "Manage"),
                variant: .secondary,
                size: .compact
            ) {
                showDSStoreSheet = true
            }
        } else if tool.id == .clipboardClean {
            HStack(spacing: 6) {
                TarsierActionButton(
                    L10n.t("洗纯文本", "Plain Text"),
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.stripClipboardFormatting()
                }
                .help(L10n.t("去除网页或文档富文本格式，仅保留纯文本", "Strip rich formatting and keep plain text"))

                TarsierActionButton(
                    L10n.t("清空", "Clear"),
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.runAction(.clipboardClean)
                }
            }
        } else if tool.id == .displaySleepNow {
            TarsierActionButton(
                L10n.t("息屏", "Sleep"),
                variant: .secondary,
                size: .compact
            ) {
                toolManager.runAction(.displaySleepNow)
            }
        } else if tool.id == .lockScreen {
            TarsierActionButton(
                L10n.t("锁屏", "Lock"),
                variant: .secondary,
                size: .compact
            ) {
                toolManager.runAction(.lockScreen)
            }
        } else if tool.id == .screenTest {
            TarsierActionButton(
                toolManager.isScreenTestActive ? L10n.t("退出", "Exit") : L10n.t("开始检测", "Start"),
                variant: toolManager.isScreenTestActive ? .primary(accent: TarsierPalette.gpu) : .secondary,
                size: .compact
            ) {
                toolManager.runAction(.screenTest)
            }
        } else if isRunning {
            ProgressView()
                .controlSize(.small)
                .frame(width: 64, alignment: .trailing)
        } else {
            switch tool.id {
            case .hideDesktopIcons:
                Toggle(
                    "",
                    isOn: Binding(
                        get: { toolManager.isDesktopIconsHidden },
                        set: { _ in toolManager.toggleDesktopIconsHidden() }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

            case .showHiddenFiles:
                Toggle(
                    "",
                    isOn: Binding(
                        get: { toolManager.isShowHiddenFilesEnabled },
                        set: { _ in toolManager.toggleShowHiddenFiles() }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

            case .toggleAppearance:
                Toggle(
                    "",
                    isOn: Binding(
                        get: { toolManager.isSystemDarkMode },
                        set: { _ in toolManager.toggleSystemAppearance() }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

            default:
                TarsierActionButton(
                    L10n.t("执行", "Run"),
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.runAction(tool.id)
                }
            }
        }
    }

    // MARK: - System Proxy Inspector Popover

    private func openProxyInspectorPopover() {
        showProxyInspectorPopover = true
        if toolManager.proxySnapshots.isEmpty && !toolManager.isInspectingProxies {
            toolManager.refreshProxySnapshots()
        }
    }

    private func openExternalVolumesPopover() {
        showExternalVolumesPopover = true
        if !toolManager.isRefreshingExternalVolumes {
            toolManager.refreshExternalVolumes()
        }
    }

    private func openSleepInspectorPopover() {
        showSleepInspectorPopover = true
        toolManager.refreshSleepAssertions()
        if !toolManager.wakeLogLoadedOnce && !toolManager.isLoadingWakeEvents {
            toolManager.refreshWakeEvents()
        }
    }

    private func openNetworkDiagnosticsPopover() {
        showNetworkDiagnosticsPopover = true
        if !toolManager.isRefreshingNetworkSnapshot {
            toolManager.refreshNetworkSnapshot()
        }
    }

    private func consumePendingInspector() {
        guard let target = toolManager.pendingInspectorTool else { return }
        toolManager.pendingInspectorTool = nil
        switch target {
        case .sleepAssertions:
            selectedCategory = .all
            openSleepInspectorPopover()
        case .clearQuarantine:
            selectedCategory = .all
            showQuarantineSheet = true
        case .ejectAllVolumes:
            selectedCategory = .all
            openExternalVolumesPopover()
        case .networkDiagnostics:
            selectedCategory = .all
            openNetworkDiagnosticsPopover()
        case .dsStoreManager:
            selectedCategory = .all
            showDSStoreSheet = true
        default:
            break
        }
    }

    private func openNetworkSystemSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.Network-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.network"
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private var systemProxyInspectorPopover: some View {
        let activeSnapshots = toolManager.proxySnapshots.filter(\.hasAnyActiveProxy)
        let directSnapshots = toolManager.proxySnapshots.filter { !$0.hasAnyActiveProxy }
        let isClearing = toolManager.runningToolIDs.contains(.systemProxyReset)
        let showAdminLock = !fanHelper.status.isReady

        return VStack(alignment: .leading, spacing: 11) {
            // 顶部标题与状态徽章
            HStack(spacing: 8) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(activeSnapshots.isEmpty ? TarsierPalette.network : TarsierPalette.warning)

                Text(L10n.t("系统代理速查与重置", "System Proxy Inspector"))
                    .font(.system(size: 13, weight: .semibold))

                Spacer(minLength: 4)

                if toolManager.isInspectingProxies {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(L10n.t("检测中", "Checking"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(TarsierPalette.subtleSurface, in: Capsule())
                } else if toolManager.proxyReadError != nil {
                    statusPill(L10n.t("读取失败", "Error"), color: TarsierPalette.warning)
                } else if activeSnapshots.isEmpty {
                    statusPill(L10n.t("当前直连", "Direct"), color: TarsierPalette.success)
                } else {
                    statusPill(
                        L10n.t("\(activeSnapshots.count) 个接口已开启", "\(activeSnapshots.count) Active"),
                        color: TarsierPalette.warning
                    )
                }
            }

            // 用途说明
            Text(
                L10n.t(
                    "查看 macOS 各网络服务是否配置了 HTTP / HTTPS / SOCKS / PAC 系统代理。当代理或抓包软件异常退出后残留无效配置导致断网时，可在此快速排查并一键恢复直连。",
                    "Inspects active HTTP, HTTPS, SOCKS, and PAC proxies across macOS network services. Useful for clearing stale proxy settings left behind when a proxy or capture app exits unexpectedly."
                )
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)

            // 正在使用代理时的防误关提示
            if !activeSnapshots.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TarsierPalette.warning)
                        .padding(.top, 1.5)
                    Text(
                        L10n.t(
                            "如果你当前正在正常使用代理或抓包软件，无需关闭；关闭后将立即中断对应接口的系统代理连接。",
                            "If you are actively using a proxy or debugging tool, keep it enabled — clearing will disconnect proxied traffic on that interface."
                        )
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.warningPillFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(TarsierPalette.warningPillBorder, lineWidth: 0.7)
                        )
                )
            }

            // 网络服务代理详情列表
            if toolManager.isInspectingProxies && toolManager.proxySnapshots.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.t("正在读取 macOS 网络服务代理配置...", "Reading macOS network proxy settings..."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 18)
            } else if let error = toolManager.proxyReadError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("无法读取系统代理配置", "Unable to read system proxy settings"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TarsierPalette.warning)
                    Text(error)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TarsierPalette.subtleSurface)
                )
            } else if toolManager.proxySnapshots.isEmpty {
                Text(L10n.t("未检测到启用的网络服务", "No active network services found"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                let needsScroll = activeSnapshots.count > 2 || toolManager.proxySnapshots.count > 5
                let servicesContent = VStack(alignment: .leading, spacing: 8) {
                    if !activeSnapshots.isEmpty {
                        Text(L10n.t("已开启系统代理的接口", "Interfaces with Active Proxy"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        ForEach(activeSnapshots) { snap in
                            activeProxyServiceCard(snap, isClearing: isClearing)
                        }
                    }

                    if !directSnapshots.isEmpty {
                        Text(
                            activeSnapshots.isEmpty
                                ? L10n.t("已检测的网络接口（均为直连）", "Checked Interfaces (All Direct)")
                                : L10n.t("其他直连接口（未开启代理）", "Other Direct Interfaces")
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, activeSnapshots.isEmpty ? 0 : 4)

                        VStack(spacing: 0) {
                            ForEach(Array(directSnapshots.enumerated()), id: \.element.id) { idx, snap in
                                if idx > 0 {
                                    Rectangle()
                                        .fill(TarsierPalette.hairline.opacity(0.6))
                                        .frame(height: 1)
                                }
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(TarsierPalette.success)
                                        .frame(width: 5.5, height: 5.5)
                                    Text(snap.serviceName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.primary.opacity(0.86))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(L10n.t("直连", "Direct"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(TarsierPalette.subtleSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(TarsierPalette.hairline, lineWidth: 0.6)
                                )
                        )
                    }
                }

                if needsScroll {
                    ScrollView {
                        servicesContent
                    }
                    .frame(height: 240)
                } else {
                    servicesContent
                }
            }

            if !activeSnapshots.isEmpty && showAdminLock {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5))
                    Text(L10n.t("首次关闭代理需管理员授权安装免密助手，之后自动免密", "First-time clear requires admin approval to install the helper; passwordless afterwards"))
                        .font(.system(size: 10.5))
                }
                .foregroundStyle(.secondary)
            }

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            // 底部操作栏
            HStack(spacing: 8) {
                TarsierActionButton(
                    L10n.t("重新检测", "Recheck"),
                    systemImage: "arrow.clockwise",
                    variant: .secondary,
                    size: .compact
                ) {
                    toolManager.refreshProxySnapshots()
                }
                .disabled(toolManager.isInspectingProxies || isClearing)

                TarsierActionButton(
                    L10n.t("网络设置", "Network"),
                    systemImage: "gearshape",
                    variant: .secondary,
                    size: .compact
                ) {
                    openNetworkSystemSettings()
                }
                .help(L10n.t("打开 macOS「系统设置 → 网络」", "Open macOS System Settings → Network"))

                Spacer(minLength: 4)

                if !activeSnapshots.isEmpty {
                    TarsierActionButton(
                        isClearing
                            ? L10n.t("正在关闭...", "Clearing...")
                            : (activeSnapshots.count == 1
                                ? L10n.t("关闭代理", "Clear Proxy")
                                : L10n.t("全部关闭", "Clear All")),
                        variant: .destructiveProminent,
                        size: .compact
                    ) {
                        toolManager.runAction(.systemProxyReset)
                    }
                    .disabled(isClearing)
                }
            }
        }
        .padding(14)
        .frame(width: 390)
    }

    private func activeProxyServiceCard(_ snap: SystemProxySnapshot, isClearing: Bool) -> some View {
        let isClearingThis = toolManager.clearingProxyServiceName == snap.serviceName

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(TarsierPalette.warning)
                    .frame(width: 6, height: 6)

                Text(snap.serviceName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if isClearingThis {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 44, alignment: .trailing)
                } else {
                    TarsierActionButton(
                        L10n.t("关闭此项", "Clear"),
                        variant: .destructive,
                        size: .compact
                    ) {
                        toolManager.clearSystemProxy(serviceName: snap.serviceName)
                    }
                    .disabled(isClearing)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(snap.activeEntries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(entry.protocolLabel)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TarsierPalette.warning)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .frame(minWidth: 44, alignment: .center)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(TarsierPalette.warning.opacity(0.14))
                            )

                        Text(entry.value)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.9))
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(entry.value)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(TarsierPalette.subtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(TarsierPalette.warning.opacity(0.28), lineWidth: 0.75)
                )
        )
    }

    // MARK: - Concise Single-Line Subtitles

    private func shortSubtitle(for id: SystemToolID) -> String {
        switch id {
        case .flushDNS:
            return L10n.t("清空本地 DNS 解析并重载 mDNSResponder", "Clear local DNS cache and reload mDNSResponder")
        case .restartWiFi:
            return L10n.t("重启无线网卡以恢复假死连接与 DHCP", "Cycle Wi-Fi interface to recover stalled connections")
        case .restartFinder:
            return L10n.t("修复访达卡顿、外接盘图标不刷新或预览异常", "Fix frozen Finder windows or stalled icons")
        case .restartDock:
            return L10n.t("修复程序坞卡死或调度中心手势无响应", "Fix unresponsive Dock or Mission Control")
        case .restartCoreAudio:
            return L10n.t("修复蓝牙耳机无声或外接音频切换失灵", "Fix silent Bluetooth audio or stuck sound routing")
        case .restartBluetooth:
            return L10n.t("重启蓝牙守护进程解决外设反复断连", "Restart bluetoothd when peripherals fail to reconnect")
        case .rebuildLaunchServices:
            return L10n.t("清理文件右键「打开方式」中重复的旧版应用", "Remove duplicate entries in Finder's Open With menu")
        case .resetQuickLook:
            return L10n.t("重启预览服务并清空缩略图缓存，修复空格预览卡死", "Reset Quick Look server and clear thumbnail caches")
        case .hideDesktopIcons:
            return L10n.t("共享屏幕或录屏时隐藏桌面全部文件图标", "Hide desktop icons while presenting or recording")
        case .showHiddenFiles:
            return L10n.t("在访达中显示 .env、.git 等隐藏文件", "Show dotfiles like .env and .git in Finder")
        case .clearQuarantine:
            return L10n.t("拖入应用或文件检查来源与签名，安全移除隔离标记", "Inspect quarantine origin and signature before clearing")
        case .displaySleepNow:
            return L10n.t("仅关闭屏幕背光，系统保持运行（挂机下载/编译）", "Turn off display without sleeping the Mac")
        case .lockScreen:
            return L10n.t("立即锁定桌面并显示锁屏界面，离开时快速保护隐私", "Immediately lock your Mac session")
        case .screenTest:
            return L10n.t("全屏纯色 / 50% 灰 / 渐变 / 棋盘格检测坏点、漏光与烧屏", "Full-screen test for dead pixels, bleed, and burn-in")
        case .clipboardClean:
            return L10n.t("清空敏感剪贴板内容，或剥离网页富文本格式", "Clear sensitive clipboard contents or convert to plain text")
        default:
            return SystemToolRegistry.descriptor(for: id).localizedSubtitle
        }
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 1.5)
        .background(color.opacity(0.14), in: Capsule())
    }

    private var emptySearchView: some View {
        VStack(spacing: 8) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(L10n.t("没有找到匹配的系统工具", "No matching tools found"))
                .font(.system(size: 13.5, weight: .semibold))
            Text(L10n.t("试试清空搜索词或切换顶部分类", "Try clearing your search or switching category"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func formatTimer(_ totalSeconds: Int) -> String {
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let s = totalSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
