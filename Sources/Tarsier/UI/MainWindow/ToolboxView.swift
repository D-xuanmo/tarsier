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

    private var visibleNetworkTools: [SystemToolID] {
        ([.flushDNS, .systemProxyReset, .restartWiFi] as [SystemToolID]).filter(matchesFilter)
    }

    private var visibleFinderTools: [SystemToolID] {
        ([.hideDesktopIcons, .showHiddenFiles] as [SystemToolID]).filter(matchesFilter)
    }

    private var visibleRecoveryTools: [SystemToolID] {
        ([.restartFinder, .restartDock, .restartCoreAudio, .restartBluetooth, .rebuildLaunchServices] as [SystemToolID]).filter(matchesFilter)
    }

    private var hasAnyVisibleTool: Bool {
        showChargeLimitCard || showKeyboardCard || showKeepAwakeCard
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

                        // 第二排：左右均衡分组清单卡（左：网络代理 3 项 + 访达开关 2 项；右：系统修复 5 项）
                        let hasLeftColumn = !visibleNetworkTools.isEmpty || !visibleFinderTools.isEmpty
                        let hasRightColumn = !visibleRecoveryTools.isEmpty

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
                                    groupedListCard(
                                        title: L10n.t("系统服务快速修复", "System Service Recovery"),
                                        icon: "wrench.and.screwdriver",
                                        accent: TarsierPalette.accent,
                                        ids: visibleRecoveryTools
                                    )
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                        } else {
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
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fanHelper.refreshStatus()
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
        let isActive = toolManager.isKeyboardLocked
        let accent = TarsierPalette.disk
        let needsAccess = permissions.accessibilityStatus != .granted

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? accent : accent.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.t("清洁键盘锁", "Keyboard Cleaning Lock"))
                            .font(.system(size: 14, weight: .bold))
                        if isActive {
                            statusPill(
                                toolManager.keyboardRemainingSeconds.map { L10n.t("已锁定 \(formatTimer($0))", "Locked \(formatTimer($0))") }
                                    ?? L10n.t("已锁定", "Locked"),
                                color: accent
                            )
                        }
                    }
                    Text(
                        isActive
                            ? L10n.t("已拦截 \(toolManager.keyboardBlockedKeys) 次按键 · 鼠标长按浮窗可解锁", "Blocked \(toolManager.keyboardBlockedKeys) keys · Hold overlay to unlock")
                            : L10n.t("擦拭键盘时屏蔽全部按键与快捷键，仅支持鼠标解锁", "Block all keys & shortcuts while cleaning; unlock with mouse")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(isActive ? accent : .secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                TarsierActionButton(
                    isActive ? L10n.t("解除锁定", "Unlock") : L10n.t("锁定键盘", "Lock"),
                    systemImage: isActive ? "lock.open.fill" : "lock.fill",
                    variant: isActive ? .destructive : .primary(accent: accent),
                    size: .compact
                ) {
                    toolManager.toggleKeyboardLock()
                }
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
                .disabled(isActive)
            }

            if needsAccess {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(TarsierPalette.warning)

                    Text(L10n.t(
                        "需为「Tarsier 键盘锁」授权辅助功能（仅需授权一次，后续更新 Tarsier 主程序无需重新授权）",
                        "Grant Accessibility to Tarsier KeyLock once — preserved across future Tarsier updates"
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
                }

                rowSubtitle(for: tool)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            rowTrailingControl(for: tool, isRunning: isRunning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func rowSubtitle(for tool: SystemToolDescriptor) -> some View {
        if tool.id == .systemProxyReset {
            if toolManager.isInspectingProxies {
                Text(L10n.t("正在检测网络代理状态...", "Checking network proxy status..."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let error = toolManager.proxyReadError {
                Text(L10n.t("代理状态读取失败，请重试", "Proxy status unavailable. Retry."))
                    .font(.system(size: 11))
                    .foregroundStyle(TarsierPalette.warning)
                    .help(error)
            } else {
                let active = toolManager.proxySnapshots.filter(\.hasAnyActiveProxy)
                if active.isEmpty {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(TarsierPalette.success)
                            .frame(width: 5.5, height: 5.5)
                        Text(L10n.t("当前直连，未检测到活跃系统代理", "Direct connection — no active system proxy"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    let detail = active.map { "\($0.serviceName): \($0.activeSummaries.joined(separator: ", "))" }.joined(separator: " · ")
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(TarsierPalette.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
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
        if isRunning {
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

            case .systemProxyReset:
                HStack(spacing: 6) {
                    TarsierIconButton(systemImage: "arrow.clockwise", size: 24) {
                        toolManager.refreshProxySnapshots()
                    }
                    .help(L10n.t("重新检查系统代理", "Recheck system proxies"))

                    let hasActive = toolManager.activeProxyCount > 0
                    TarsierActionButton(
                        L10n.t("关闭代理", "Clear"),
                        variant: hasActive ? .destructive : .secondary,
                        size: .compact
                    ) {
                        toolManager.runAction(.systemProxyReset)
                    }
                    .disabled(!hasActive)
                }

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
        case .hideDesktopIcons:
            return L10n.t("共享屏幕或录屏时隐藏桌面全部文件图标", "Hide desktop icons while presenting or recording")
        case .showHiddenFiles:
            return L10n.t("在访达中显示 .env、.git 等隐藏文件", "Show dotfiles like .env and .git in Finder")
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
