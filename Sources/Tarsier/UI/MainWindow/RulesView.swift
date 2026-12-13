import SwiftUI

struct RulesView: View {
    let monitor: SystemMonitor
    @ObservedObject var settings: AppSettings

    @State private var newPattern: String = ""
    @State private var newAction: RuleActionType = .efficiencyMode

    private var canAddRule: Bool {
        !newPattern.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                EfficiencyPreferences(advisor: monitor.advisor)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(TarsierPalette.gpu.opacity(0.13))
                                .frame(width: 26, height: 26)
                            Image(systemName: TarsierSymbols.automationRule)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(TarsierPalette.gpu)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(L10n.t("新增进程自动化规则", "New Process Automation Rule"))
                                .font(.system(size: 14, weight: .semibold))
                            Text(L10n.t("匹配的进程启动时，自动开启后台能效模式或调整优先级", "Apply Efficiency Mode or change priority when a matching process launches"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "text.magnifyingglass")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField(L10n.t("进程名或路径关键字（如 swift-frontend / backupd）", "Process name or path keyword (e.g. swift-frontend / backupd)"), text: $newPattern)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .onSubmit { addRule() }
                            if !newPattern.isEmpty {
                                Button {
                                    newPattern = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            TarsierPalette.subtleSurface,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                        )

                        TarsierActionButton(
                            L10n.t("添加规则", "Add Rule"),
                            systemImage: "plus",
                            variant: .primary(accent: TarsierPalette.accentSolid)
                        ) {
                            addRule()
                        }
                        .disabled(!canAddRule)
                    }

                    HStack(spacing: 10) {
                        Text(L10n.t("执行动作", "Action"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TarsierSegmentedControl(
                            options: RuleActionType.allCases,
                            selection: $newAction,
                            title: \.displayName,
                            size: .compact
                        )
                        Spacer()
                    }
                }
                .padding(16)
                .tarsierGlassCard(cornerRadius: 12)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.t("规则列表 (\(settings.automationRules.count))", "Rules (\(settings.automationRules.count))"))
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text(L10n.t("开启后自动生效 · 每个进程实例仅应用一次", "Active when enabled · Applied once per process instance"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    if settings.automationRules.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 22))
                                .foregroundStyle(.tertiary)
                            Text(L10n.t("暂无自动化规则", "No Automation Rules"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(L10n.t(
                                "可在上方输入编译、备份或索引进程关键字，自动限制其后台资源占用",
                                "Add keywords for compiler, backup, or indexing processes above to automatically limit background usage"
                            ))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .tarsierGlassCard(cornerRadius: 12)
                    } else {
                        ForEach($settings.automationRules) { $rule in
                            let accent = actionTint(rule.action)
                            HStack(spacing: 12) {
                                Toggle("", isOn: $rule.isEnabled)
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                                    .controlSize(.small)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(rule.matchPattern)
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                                        Text(rule.action.displayName)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(accent)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(accent.opacity(0.11), in: Capsule())
                                    }
                                    Text(
                                        L10n.t("已自动触发 \(rule.hitCount) 次", "Triggered \(rule.hitCount) \(rule.hitCount == 1 ? "time" : "times")")
                                        + (rule.lastHitDate.map { date in
                                            let formatted = date.formatted(.dateTime.hour().minute().locale(settings.locale))
                                            return L10n.t(" · 最近：\(formatted)", " · Last: \(formatted)")
                                        } ?? "")
                                    )
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                TarsierIconButton(systemImage: "trash", destructive: true) {
                                    let removed = rule.matchPattern
                                    settings.automationRules.removeAll { $0.id == rule.id }
                                    monitor.showToast(L10n.t("已删除规则：\(removed)", "Deleted rule: \(removed)"))
                                }
                                .help(L10n.t("删除此规则", "Delete Rule"))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .tarsierGlassCard(cornerRadius: 11)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func addRule() {
        let clean = newPattern.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        settings.automationRules.insert(
            AutomationRule(matchPattern: clean, action: newAction, isEnabled: true),
            at: 0
        )
        newPattern = ""
        monitor.showToast(L10n.t("已添加规则：\(clean)", "Added rule: \(clean)"))
    }

    private func actionTint(_ action: RuleActionType) -> Color {
        switch action {
        case .efficiencyMode: return TarsierPalette.battery
        case .lowPriority: return TarsierPalette.disk
        case .highPriority: return TarsierPalette.cpu
        }
    }
}

struct EfficiencyPreferences: View {
    @ObservedObject var advisor: EfficiencyAdvisor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.t("能效建议", "Efficiency Suggestions"), systemImage: "leaf.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TarsierPalette.success)
                Spacer()
                Toggle(L10n.t("能效建议", "Efficiency Suggestions"), isOn: $advisor.enabled)
                    .labelsHidden()
            }
            if advisor.enabled {
                Text(L10n.t("后台进程持续占用性能核时，在菜单栏和浮窗中提示。", "Show a menu bar indicator and suggestions in the popover for sustained background P-core use."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text(L10n.t("系统通知", "System Notifications"))
                    Text(L10n.t("静音 · 每 30 分钟最多一条", "Silent · At most once every 30 minutes"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle(L10n.t("系统通知", "System Notifications"),
                           isOn: Binding(get: { advisor.banners }, set: advisor.setBanners))
                        .labelsHidden()
                        .disabled(advisor.requesting)
                }
            }
            if let message = advisor.message {
                Text(message).font(.caption).foregroundStyle(TarsierPalette.warning)
            }
            if !advisor.muted.isEmpty {
                DisclosureGroup(L10n.t("不再提醒 (\(advisor.muted.count))", "Muted (\(advisor.muted.count))")) {
                    ForEach(advisor.muted.sorted(), id: \.self) { key in
                        HStack {
                            Text(URL(fileURLWithPath: key).lastPathComponent).lineLimit(1).help(key)
                            Spacer()
                            Button(L10n.t("恢复提醒", "Unmute")) { advisor.unmute(key) }
                        }
                    }
                }
            }
        }
        .font(.system(size: 12))
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(16)
        .tarsierGlassCard(cornerRadius: 12)
    }
}
