import SwiftUI

struct RulesView: View {
    @Bindable var monitor: SystemMonitor
    @Bindable var settings: AppSettings

    @State private var newPattern: String = ""
    @State private var newAction: RuleActionType = .efficiencyMode

    private var canAddRule: Bool {
        !newPattern.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(TarsierPalette.gpu.opacity(0.13))
                                .frame(width: 26, height: 26)
                            Image(systemName: "bolt.badge.automatic")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(TarsierPalette.gpu)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("新增进程自动化规则")
                                .font(.system(size: 14, weight: .semibold))
                            Text("当匹配的进程启动时，自动将其限制在能效核运行或调整优先级")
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
                            TextField("进程名或路径关键字（如 swift-frontend / backupd）", text: $newPattern)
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
                            "添加规则",
                            systemImage: "plus",
                            variant: .primary(accent: TarsierPalette.cpu)
                        ) {
                            addRule()
                        }
                        .disabled(!canAddRule)
                    }

                    HStack(spacing: 10) {
                        Text("执行动作")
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
                        Text("规则列表 (\(settings.automationRules.count))")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("开启后自动生效 · 每个进程实例仅应用一次")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    if settings.automationRules.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 22))
                                .foregroundStyle(.tertiary)
                            Text("暂无自动化规则")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("可在上方输入编译、备份或索引进程关键字，自动限制其后台资源占用")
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
                                    Text("已自动触发 \(rule.hitCount) 次" + (rule.lastHitDate.map { " · 最近：\($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                TarsierIconButton(systemImage: "trash", destructive: true) {
                                    let removed = rule.matchPattern
                                    settings.automationRules.removeAll { $0.id == rule.id }
                                    monitor.showToast("已删除规则：\(removed)")
                                }
                                .help("删除此规则")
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
        monitor.showToast("已添加规则：\(clean)")
    }

    private func actionTint(_ action: RuleActionType) -> Color {
        switch action {
        case .efficiencyMode: return TarsierPalette.battery
        case .lowPriority: return TarsierPalette.disk
        case .highPriority: return TarsierPalette.cpu
        }
    }
}
