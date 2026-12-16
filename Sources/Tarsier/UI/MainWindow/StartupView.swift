import SwiftUI
import AppKit

struct StartupView: View {
    let monitor: SystemMonitor
    @ObservedObject var startupState: SystemMonitor.StartupState
    @ObservedObject private var settings = AppSettings.shared
    @State private var scope: StartupScope = .all
    @State private var searchText: String = ""
    @State private var previewItem: StartupItem? = nil
    @State private var previewContent: String = ""

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        self.startupState = monitor.startupState
    }

    private var filtered: [StartupItem] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return startupState.startupItems.filter { item in
            if scope != .all && item.scope != scope { return false }
            if q.isEmpty { return true }
            return item.label.lowercased().contains(q)
                || item.displayName.lowercased().contains(q)
                || item.program.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TarsierSegmentedControl(
                    options: StartupScope.allCases,
                    selection: $scope,
                    title: \.localizedTitle
                )

                Button {
                    monitor.refreshStartupItems()
                } label: {
                    Label(L10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("搜索服务名称或路径", "Search service name or path"), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(minWidth: 130, idealWidth: 170, maxWidth: 185)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    TarsierPalette.cardBackground,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 6) {
                    if filtered.isEmpty {
                        Text(L10n.t("未发现符合条件的启动项或后台代理", "No matching startup items or background agents"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 40)
                    } else {
                        ForEach(filtered) { item in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.displayName)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(item.scope.localizedTitle)
                                            .font(.system(size: 10))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.07), in: Capsule())
                                            .foregroundStyle(.secondary)
                                        if item.keepAlive {
                                            Text(L10n.t("常驻守护", "KeepAlive"))
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(TarsierPalette.warningPillFill, in: Capsule())
                                                .foregroundStyle(TarsierPalette.warning)
                                        }
                                    }
                                    Text(item.label)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("\(item.localizedTriggerDescription) · \(item.program)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()

                                if item.isRunning {
                                    Text(verbatim: L10n.t("运行中 (\(item.pid ?? 0))", "Running (\(item.pid ?? 0))"))
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(TarsierPalette.success)
                                } else {
                                    Text(item.isEnabled ? L10n.t("已加载", "Loaded") : L10n.t("已禁用", "Disabled"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }

                                TarsierActionButton(L10n.t("查看配置", "Config"), variant: .secondary, size: .compact) {
                                    previewContent = monitor.plistPreview(for: item)
                                    previewItem = item
                                }

                                TarsierActionButton(L10n.t("定位", "Reveal"), variant: .secondary, size: .compact) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.plistPath)])
                                }

                                TarsierActionButton(
                                    item.isRunning ? L10n.t("停止", "Stop") : L10n.t("启动", "Start"),
                                    systemImage: item.scope == .systemDaemon ? "lock.fill" : nil,
                                    variant: item.isRunning ? .destructive : .secondary,
                                    size: .compact
                                ) {
                                    monitor.toggleStartupItem(item)
                                }
                                .disabled(startupState.isPerformingAction)
                                .help(item.scope == .systemDaemon
                                    ? L10n.t(
                                        "系统后台服务需管理员授权启停；停止后会通过 launchctl 卸载并阻止自动重启",
                                        "System daemons require administrator approval; stopping unloads via launchctl and prevents auto-restart"
                                    )
                                    : L10n.t(
                                        "通过 launchctl 启停此服务",
                                        "Start or stop this service via launchctl"
                                    ))
                            }
                            .padding(10)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(14)
            }
        }
        .sheet(item: $previewItem) { item in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(item.label).font(.headline)
                    Spacer()
                    Button(L10n.t("关闭", "Close")) { previewItem = nil }
                }
                Text(item.plistPath).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                ScrollView {
                    Text(previewContent)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)
            .frame(width: 580, height: 440)
        }
        .onAppear {
            if let pending = startupState.pendingSearchQuery {
                searchText = pending
                scope = .all
                startupState.pendingSearchQuery = nil
            }
            if monitor.startupItems.isEmpty {
                monitor.refreshStartupItems()
            }
        }
        .onChangeCompat(of: startupState.pendingSearchQuery) { newQuery in
            guard let newQuery else { return }
            searchText = newQuery
            scope = .all
            startupState.pendingSearchQuery = nil
        }
    }
}
