import SwiftUI
import AppKit

/// 非响应式几何坐标盒：仅在拖拽命中检测时读取，更新坐标不触发 SwiftUI 视图树重算，杜绝 PreferenceKey 重排环。
final class LayoutFrameBox<Key: Hashable> {
    var rects: [Key: CGRect] = [:]
}

private struct PopoverEditorFramePreferenceKey: PreferenceKey {
    static var defaultValue: [PopoverWidgetKind: CGRect] = [:]

    static func reduce(value: inout [PopoverWidgetKind: CGRect], nextValue: () -> [PopoverWidgetKind: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 编辑器静态快照：打开设置页时采样一次，拖拽排序/改宽期间零高频重绘、零全机进程排序。
private struct PopoverEditorSnapshot {
    let cpuText: String
    let cpuSub: String
    let cpuUserSysSub: String
    let memRatioText: String
    let memPressureText: String
    let memSwapText: String
    let memBreakdownText: String
    let memAppFrac: Double
    let memWiredFrac: Double
    let memCompFrac: Double
    let netDownText: String
    let netUpText: String
    let netInterface: String
    let diskSpeedText: String
    let diskReadText: String
    let diskWriteText: String
    let diskFreeText: String
    let gpuPct: Double
    let gpuVRAMText: String
    let batteryPresent: Bool
    let batteryPct: Int
    let batterySub: String
    let thermalTempSummary: String
    let thermalCPUOnly: String
    let thermalFanSummary: String
    let runningAppCount: Int
    let processCount: Int
    let topProcs: [(name: String, cpuText: String)]

    @MainActor
    static func capture(from monitor: SystemMonitor) -> PopoverEditorSnapshot {
        let totalMem = max(1.0, Double(monitor.memory.totalBytes))
        let top2 = monitor.processes
            .sorted { $0.cpuPercent > $1.cpuPercent }
            .prefix(2)
            .map { (name: $0.name, cpuText: String(format: "%.1f%%", $0.cpuPercent)) }

        let thermal = monitor.thermal
        var tempParts: [String] = []
        if let cpuT = thermal.cpuTemperatureC { tempParts.append(String(format: "CPU %.0f°C", cpuT)) }
        if let gpuT = thermal.gpuTemperatureC { tempParts.append(String(format: "GPU %.0f°C", gpuT)) }
        if let sysW = thermal.systemPowerWatts { tempParts.append(String(format: "%.1fW", sysW)) }

        let fanSummary: String = {
            if thermal.fans.count >= 2 {
                return "\(Int(round(max(0, thermal.fans[0].currentRPM)))) / \(Int(round(max(0, thermal.fans[1].currentRPM)))) RPM"
            }
            if let first = thermal.fans.first {
                return "\(Int(round(max(0, first.currentRPM)))) RPM"
            }
            return L10n.t("被动散热", "Fanless")
        }()

        let cpuTempStr = monitor.cpu.temperatureC.map { String(format: " · %.0f°C", $0) } ?? ""
        let cpuSub = monitor.cpu.popoverClusterUsageSummary.map { "\($0)\(cpuTempStr)" }
            ?? L10n.format("用户 %.0f%% · 系统 %.0f%%%@", "User %.0f%% · Sys %.0f%%%@", monitor.cpu.userUsage, monitor.cpu.systemUsage, cpuTempStr)

        return PopoverEditorSnapshot(
            cpuText: String(format: "%.1f%%", monitor.cpu.totalUsage),
            cpuSub: cpuSub,
            cpuUserSysSub: L10n.format(
                "用户 %.1f%% · 系统 %.1f%% · 空闲 %.1f%%",
                "User %.1f%% · Sys %.1f%% · Idle %.1f%%",
                monitor.cpu.userUsage,
                monitor.cpu.systemUsage,
                max(0, 100 - monitor.cpu.totalUsage)
            ),
            memRatioText: "\(ByteFormat.memoryCompact(monitor.memory.usedBytes))/\(ByteFormat.memoryCompact(monitor.memory.totalBytes))",
            memPressureText: L10n.t("压力\(monitor.memory.pressure.localizedTitle)", monitor.memory.pressure.localizedTitle),
            memSwapText: "Swap \(ByteFormat.memoryCompact(monitor.memory.swapUsedBytes))",
            memBreakdownText: "App \(ByteFormat.memoryCompact(monitor.memory.appBytes)) · \(L10n.t("联动", "Wired")) \(ByteFormat.memoryCompact(monitor.memory.wiredBytes)) · Swap \(ByteFormat.memoryCompact(monitor.memory.swapUsedBytes))",
            memAppFrac: Double(monitor.memory.appBytes) / totalMem,
            memWiredFrac: Double(monitor.memory.wiredBytes) / totalMem,
            memCompFrac: Double(monitor.memory.compressedBytes) / totalMem,
            netDownText: "↓ \(ByteFormat.speedCompact(monitor.network.downBytesPerSec))",
            netUpText: "↑ \(ByteFormat.speedCompact(monitor.network.upBytesPerSec))",
            netInterface: monitor.network.localizedPrimaryInterface,
            diskSpeedText: ByteFormat.speed(monitor.disk.readBytesPerSec + monitor.disk.writeBytesPerSec),
            diskReadText: L10n.t("读", "R") + " \(ByteFormat.speedCompact(monitor.disk.readBytesPerSec))",
            diskWriteText: L10n.t("写", "W") + " \(ByteFormat.speedCompact(monitor.disk.writeBytesPerSec))",
            diskFreeText: L10n.t("可用 \(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes))", "\(ByteFormat.storageDecimalCompact(monitor.disk.effectiveAvailableSpaceBytes)) free"),
            gpuPct: monitor.gpu.utilizationPercent,
            gpuVRAMText: L10n.t("显存 \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))", "VRAM \(ByteFormat.memoryCompact(monitor.gpu.inUseMemoryBytes))"),
            batteryPresent: monitor.battery.isPresent,
            batteryPct: monitor.battery.percentage,
            batterySub: monitor.battery.isPresent
                ? "\(monitor.battery.compactPowerText) · \(L10n.t("健康", "Health")) \(monitor.battery.healthPercentage)%"
                : L10n.t("台式 Mac · 交流电", "Desktop · AC Power"),
            thermalTempSummary: tempParts.isEmpty ? thermal.thermalPressure.localizedTitle : tempParts.joined(separator: " · "),
            thermalCPUOnly: thermal.cpuTemperatureC.map { String(format: "%.0f°C", $0) } ?? "--",
            thermalFanSummary: fanSummary,
            runningAppCount: monitor.runningAppCount,
            processCount: monitor.processes.count,
            topProcs: top2.isEmpty
                ? [("WindowServer", "12.4%"), ("Tarsier", "2.1%")]
                : Array(top2)
        )
    }
}

/// 设置页「悬浮面板」1:1 实时排版编辑器（左 416pt 真实宽度画布 + 右分类精简模块库）
struct PopoverLayoutEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: SystemMonitor
    @ObservedObject var settings: AppSettings

    @State private var selectedCategory: PopoverWidgetCategory? = nil
    @State private var snapshot: PopoverEditorSnapshot? = nil

    private var isDefaultLayout: Bool {
        settings.popoverLayout == PopoverLayoutConfig.defaultConfig
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            presetToolbar

            // 主窗口最小宽度 1080pt（详情区 ≥ 872pt），直接单分支 HStack 渲染，杜绝 ViewThatFits 双倍测量开销
            HStack(alignment: .top, spacing: 14) {
                PopoverEditorCanvasPreview(
                    settings: settings,
                    snapshot: snapshot ?? PopoverEditorSnapshot.capture(from: monitor)
                )
                .frame(width: PopoverLayoutConfig.fixedPanelWidth)

                moduleLibraryColumn
                    .frame(minWidth: 270, maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .onAppear {
            if snapshot == nil {
                snapshot = PopoverEditorSnapshot.capture(from: monitor)
            }
        }
    }

    // MARK: - Preset Toolbar

    private var presetToolbar: some View {
        HStack(spacing: 8) {
            Text(L10n.t("预设", "Presets"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(PopoverLayoutPreset.allCases) { preset in
                let isCurrent = settings.popoverLayout == preset.config
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        settings.popoverLayout = preset.config
                    }
                } label: {
                    Text(preset.localizedTitle)
                        .font(.system(size: 11, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? TarsierPalette.accent : .primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isCurrent ? TarsierPalette.accentPillFill : TarsierPalette.subtleSurface,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(isCurrent ? TarsierPalette.accentPillBorder : TarsierPalette.hairline, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    settings.popoverLayout = .defaultConfig
                }
            } label: {
                Label(L10n.t("恢复默认", "Reset"), systemImage: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isDefaultLayout ? Color.secondary.opacity(0.55) : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isDefaultLayout)
        }
    }

    // MARK: - Right Column: Categorized Single-Line Module Library

    private var moduleLibraryColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(L10n.t("模块库", "Widgets"))
                    .font(.system(size: 12, weight: .semibold))
                Text("\(settings.popoverLayout.widgets.count)/\(PopoverWidgetKind.allCases.count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(TarsierPalette.subtleSurface, in: Capsule())
                Spacer()
            }

            HStack(spacing: 4) {
                categoryFilterChip(title: L10n.t("全部", "All"), category: nil)
                ForEach(PopoverWidgetCategory.allCases) { cat in
                    categoryFilterChip(title: cat.localizedShortTitle, category: cat)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let categoriesToShow = selectedCategory.map { [$0] } ?? PopoverWidgetCategory.allCases
                    ForEach(categoriesToShow) { category in
                        let kinds = PopoverWidgetKind.allCases.filter { $0.category == category }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(category.localizedTitle)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                if category.supportsIconMode {
                                    Text(L10n.t("可缩纯图标", "Icon mode"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(TarsierPalette.accent)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(TarsierPalette.accentPillFill, in: Capsule())
                                }
                                Spacer()
                            }
                            .padding(.top, 2)

                            ForEach(kinds) { kind in
                                moduleLibraryRow(kind: kind)
                            }
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 372)

            if settings.popoverLayout.contains(.tabGroup) {
                Divider().opacity(0.6)
                tabGroupTabsConfig
            }
        }
        .padding(12)
        .background(
            TarsierPalette.subtleSurface,
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
        )
    }

    private func categoryFilterChip(title: String, category: PopoverWidgetCategory?) -> some View {
        let active = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    active ? TarsierPalette.accentSolid : TarsierPalette.controlSurface,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func moduleLibraryRow(kind: PopoverWidgetKind) -> some View {
        let isPlaced = settings.popoverLayout.contains(kind)
        return HStack(spacing: 7) {
            Image(systemName: kind.symbolName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isPlaced ? TarsierPalette.accent : .secondary)
                .frame(width: 18, height: 18)

            Text(kind.localizedTitle)
                .font(.system(size: 11.5, weight: isPlaced ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let helpText = kind.localizedHelpText {
                TarsierHelpPopoverButton(text: helpText, iconSize: 11)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    if isPlaced {
                        settings.popoverLayout.removeWidget(kind)
                    } else {
                        settings.popoverLayout.addWidget(kind)
                    }
                }
            } label: {
                Text(isPlaced ? L10n.t("移出", "Remove") : L10n.t("添加", "Add"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isPlaced ? .secondary : TarsierPalette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        isPlaced ? TarsierPalette.controlSurface : TarsierPalette.accentPillFill,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            TarsierPalette.cardBackground.opacity(isPlaced ? 0.55 : 0.92),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 0.6)
        )
    }

    private var tabGroupTabsConfig: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(L10n.t("聚合功能区标签", "Tabbed Hub Tabs"))
                    .font(.system(size: 11, weight: .semibold))
                TarsierHelpPopoverButton(
                    text: L10n.t(
                        "勾选要在聚合功能区中显示的标签，排在第一位的为打开浮窗时的默认标签。",
                        "Choose which tabs appear in Tabbed Hub. The first enabled tab opens by default."
                    ),
                    iconSize: 10.5
                )
                Spacer()
            }

            let orderedTabs: [PopoverTab] = {
                let enabled = settings.popoverLayout.enabledGroupTabs
                let disabled = PopoverTab.allCases.filter { !enabled.contains($0) }
                return enabled + disabled
            }()

            VStack(spacing: 4) {
                ForEach(orderedTabs) { tab in
                    let enabledIdx = settings.popoverLayout.enabledGroupTabs.firstIndex(of: tab)
                    let isEnabled = enabledIdx != nil
                    let canDisable = settings.popoverLayout.enabledGroupTabs.count > 1

                    HStack(spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { isEnabled },
                            set: { _ in
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    settings.popoverLayout.toggleGroupTab(tab)
                                }
                            }
                        )) {
                            HStack(spacing: 5) {
                                Text(tab.localizedTitle)
                                    .font(.system(size: 11, weight: isEnabled ? .medium : .regular))
                                    .foregroundStyle(isEnabled ? .primary : .secondary)
                                if enabledIdx == 0 {
                                    Text(L10n.t("默认", "Default"))
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(TarsierPalette.accent)
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(TarsierPalette.accentPillFill, in: Capsule())
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .disabled(isEnabled && !canDisable)

                        Spacer()

                        if let idx = enabledIdx {
                            HStack(spacing: 2) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        settings.popoverLayout.moveGroupTab(from: idx, to: idx - 1)
                                    }
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 9, weight: .semibold))
                                        .frame(width: 18, height: 18)
                                        .background(TarsierPalette.controlSurface, in: RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == 0)
                                .opacity(idx == 0 ? 0.35 : 1)

                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        settings.popoverLayout.moveGroupTab(from: idx, to: idx + 1)
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .frame(width: 18, height: 18)
                                        .background(TarsierPalette.controlSurface, in: RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                                .disabled(idx >= settings.popoverLayout.enabledGroupTabs.count - 1)
                                .opacity(idx >= settings.popoverLayout.enabledGroupTabs.count - 1 ? 0.35 : 1)
                            }
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(TarsierPalette.cardBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
        }
    }
}

// MARK: - 独立 1:1 拖拽排版画布（本地草稿拖拽 + 非响应式坐标缓存 + 静态轻量预览，锁 120fps）

private struct PopoverEditorCanvasPreview: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: AppSettings
    let snapshot: PopoverEditorSnapshot

    /// 拖拽排序/改宽期间仅改本地草稿，松手时一次性写回 AppSettings，避免每帧触发全应用重绘与落盘
    private enum CanvasDragMode {
        case none
        case ignored
        case reorder
        case resize
    }

    @State private var draftLayout: PopoverLayoutConfig
    @State private var frameBox = LayoutFrameBox<PopoverWidgetKind>()
    @State private var hoveredKind: PopoverWidgetKind? = nil
    @State private var hoveredResizeKind: PopoverWidgetKind? = nil
    @State private var dragMode: CanvasDragMode = .none
    @State private var draggingKind: PopoverWidgetKind? = nil
    @State private var dragCardSize: CGSize = .zero
    @State private var dragGrabOffset: CGSize = .zero
    @State private var dragPointerLocation: CGPoint = .zero
    @State private var lastReorderSwapAt: Date = .distantPast
    @State private var resizingKind: PopoverWidgetKind? = nil
    @State private var resizingInitialWidth: CGFloat = 0
    @State private var isResizeCursorPushed: Bool = false
    @GestureState private var isCanvasGestureActive: Bool = false

    init(settings: AppSettings, snapshot: PopoverEditorSnapshot) {
        self.settings = settings
        self.snapshot = snapshot
        self._draftLayout = State(initialValue: settings.popoverLayout)
    }

    private var activeLayout: PopoverLayoutConfig {
        (draggingKind != nil || resizingKind != nil) ? draftLayout : settings.popoverLayout
    }

    private var innerWidth: CGFloat {
        PopoverLayoutConfig.fixedPanelWidth - PopoverLayoutConfig.canvasHorizontalPadding * 2
    }

    var body: some View {
        VStack(spacing: 0) {
            fixedTopBarPreview
            Divider().opacity(0.45)

            let rows = activeLayout.packRows(autoExpandSingleOrphan: false, hideEmptyEfficiency: false)
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("从右侧添加模块到浮窗", "Add widgets from the right panel"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .padding(12)
            } else {
                VStack(alignment: .leading, spacing: PopoverLayoutConfig.gridSpacing) {
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: PopoverLayoutConfig.gridSpacing) {
                            ForEach(row.items) { rowItem in
                                let width = PopoverBentoGridMath.itemWidth(
                                    span: rowItem.renderSpan,
                                    totalWidth: innerWidth
                                )
                                editableCardContainer(rowItem: rowItem)
                                    .frame(width: width)
                            }
                            if row.remainingColumns > 0 {
                                let remWidth = PopoverBentoGridMath.itemWidth(
                                    span: row.remainingColumns,
                                    totalWidth: innerWidth
                                )
                                emptyRemainingSlot(columns: row.remainingColumns)
                                    .frame(width: remWidth)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(PopoverLayoutConfig.canvasHorizontalPadding)
                .overlay(alignment: .topLeading) {
                    if let dragging = draggingKind, dragCardSize.width > 0 {
                        let dragSpan = activeLayout.widgets.first(where: { $0.kind == dragging })?.span ?? dragging.defaultSpan
                        editorCardBody(kind: dragging, span: dragSpan)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(TarsierPalette.accent, lineWidth: 1.5)
                            )
                            .frame(width: dragCardSize.width, height: dragCardSize.height)
                            .scaleEffect(1.02)
                            .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
                            .position(
                                x: dragPointerLocation.x - dragGrabOffset.width,
                                y: dragPointerLocation.y - dragGrabOffset.height
                            )
                            .allowsHitTesting(false)
                            .zIndex(50)
                    }
                }
                .coordinateSpace(name: "popoverBentoEditor")
                .onPreferenceChange(PopoverEditorFramePreferenceKey.self) { frames in
                    frameBox.rects = frames
                }
                .gesture(canvasInteractionGesture)
                .onChangeCompat(of: isCanvasGestureActive) { active in
                    if !active {
                        finishActiveGestureIfNeeded()
                    }
                }
            }

            Divider().opacity(0.45)
            fixedFooterPreview
        }
        .frame(width: PopoverLayoutConfig.fixedPanelWidth)
        .background(
            colorScheme == .dark ? Color(nsColor: NSColor(red: 0.11, green: 0.12, blue: 0.145, alpha: 1)) : TarsierPalette.canvasBackground,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(TarsierPalette.hairline, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.08), radius: 10, y: 3)
        .onChangeCompat(of: settings.popoverLayout) { newLayout in
            if draggingKind == nil && resizingKind == nil {
                draftLayout = newLayout
            }
        }
        .onDisappear {
            hoveredKind = nil
            hoveredResizeKind = nil
            finishActiveGestureIfNeeded()
            if isResizeCursorPushed {
                NSCursor.pop()
                isResizeCursorPushed = false
            }
        }
    }

    // MARK: - Editable Card Container

    private func editableCardContainer(rowItem: PopoverLayoutRowItem) -> some View {
        let kind = rowItem.widget.kind
        let span = rowItem.renderSpan
        let isPlaceholder = draggingKind == kind
        let isResizing = resizingKind == kind
        let isHovered = hoveredKind == kind && draggingKind == nil && resizingKind == nil

        return editorCardBody(kind: kind, span: span)
            .allowsHitTesting(false)
            .opacity(isPlaceholder ? 0.22 : 1.0)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isResizing
                            ? TarsierPalette.accent
                            : (isHovered ? TarsierPalette.accent.opacity(0.55) : Color.clear),
                        lineWidth: isResizing ? 1.5 : 1.0
                    )
            )
            .overlay {
                if isPlaceholder {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            TarsierPalette.accent.opacity(0.68),
                            style: StrokeStyle(lineWidth: 1.25, dash: [5, 3])
                        )
                }
            }
            .overlay(alignment: .trailing) {
                if kind.isResizable && !isPlaceholder {
                    rightEdgeResizeHandle(kind: kind, currentSpan: span, visible: isHovered || isResizing)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                            settings.popoverLayout.removeWidget(kind)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(TarsierPalette.danger)
                            .frame(width: 17, height: 17)
                            .background(TarsierPalette.cardBackground, in: Circle())
                            .overlay(
                                Circle().strokeBorder(TarsierPalette.dangerPillBorder, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("移出画布", "Remove from popover"))
                    .padding(4)
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PopoverEditorFramePreferenceKey.self,
                        value: [kind: geo.frame(in: .named("popoverBentoEditor"))]
                    )
                }
            )
            .zIndex(isResizing ? 30 : 1)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard draggingKind == nil && resizingKind == nil else { return }
                if hovering {
                    hoveredKind = kind
                } else if hoveredKind == kind {
                    hoveredKind = nil
                }
            }
    }

    private func hitWidget(at point: CGPoint) -> (key: PopoverWidgetKind, value: CGRect)? {
        if let exact = frameBox.rects.first(where: { $0.value.contains(point) }) {
            return (exact.key, exact.value)
        }
        if let trailingEdge = frameBox.rects.first(where: { entry in
            let rect = entry.value
            return entry.key.isResizable
                && point.x >= rect.maxX
                && point.x <= rect.maxX + 3
                && point.y >= rect.minY
                && point.y <= rect.maxY
        }) {
            return (trailingEdge.key, trailingEdge.value)
        }
        return nil
    }

    private var canvasInteractionGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("popoverBentoEditor"))
            .updating($isCanvasGestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                if dragMode == .ignored { return }

                if dragMode == .none {
                    guard let hit = hitWidget(at: value.startLocation) else {
                        dragMode = .ignored
                        return
                    }
                    // 右侧拉伸手柄区域立即进入改宽模式（手势挂在外层稳定容器上，避免行重组销毁手势导致卡死）
                    if hit.key.isResizable && value.startLocation.x >= hit.value.maxX - 14 {
                        draftLayout = settings.popoverLayout
                        dragMode = .resize
                        resizingKind = hit.key
                        resizingInitialWidth = hit.value.width
                        hoveredKind = nil
                        hoveredResizeKind = hit.key
                        syncResizeCursor()
                    } else {
                        guard hypot(value.translation.width, value.translation.height) >= 6 else { return }
                        draftLayout = settings.popoverLayout
                        dragMode = .reorder
                        draggingKind = hit.key
                        dragCardSize = hit.value.size
                        dragGrabOffset = CGSize(
                            width: value.startLocation.x - hit.value.midX,
                            height: value.startLocation.y - hit.value.midY
                        )
                        dragPointerLocation = value.location
                        hoveredKind = nil
                        hoveredResizeKind = nil
                        syncResizeCursor()
                    }
                }

                switch dragMode {
                case .resize:
                    guard let kind = resizingKind else { return }
                    let desiredWidth = max(20, resizingInitialWidth + value.translation.width)
                    let targetCols = PopoverBentoGridMath.approximateColumns(
                        forWidth: desiredWidth,
                        totalWidth: innerWidth
                    )
                    let snapped = kind.nearestAllowedSpan(to: targetCols)
                    let activeSpan = draftLayout.widgets.first(where: { $0.kind == kind })?.span ?? kind.defaultSpan
                    if snapped != activeSpan {
                        withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.86)) {
                            draftLayout.setSpan(snapped, for: kind)
                        }
                    }

                case .reorder:
                    guard let current = draggingKind else { return }
                    dragPointerLocation = value.location

                    let now = Date()
                    guard now.timeIntervalSince(lastReorderSwapAt) >= 0.14 else { return }

                    if let targetEntry = frameBox.rects.first(where: { $0.key != current && $0.value.contains(value.location) }),
                       let fromIdx = draftLayout.widgets.firstIndex(where: { $0.kind == current }),
                       let toIdx = draftLayout.widgets.firstIndex(where: { $0.kind == targetEntry.key }),
                       fromIdx != toIdx {
                        lastReorderSwapAt = now
                        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.86)) {
                            draftLayout.moveWidget(from: fromIdx, to: toIdx)
                        }
                    }

                case .none, .ignored:
                    break
                }
            }
            .onEnded { _ in
                finishActiveGestureIfNeeded()
            }
    }

    private func finishActiveGestureIfNeeded() {
        let wasReordering = draggingKind != nil
        let wasResizing = resizingKind != nil
        dragMode = .none

        guard wasReordering || wasResizing else {
            syncResizeCursor()
            return
        }

        let committed = draftLayout
        if wasReordering {
            withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.88)) {
                draggingKind = nil
            }
        }
        resizingKind = nil
        hoveredResizeKind = nil
        hoveredKind = nil
        syncResizeCursor()

        if committed != settings.popoverLayout {
            settings.popoverLayout = committed
        }
    }

    private func syncResizeCursor() {
        let shouldShow = (resizingKind != nil) || (draggingKind == nil && hoveredResizeKind != nil)
        if shouldShow && !isResizeCursorPushed {
            NSCursor.resizeLeftRight.push()
            isResizeCursorPushed = true
        } else if !shouldShow && isResizeCursorPushed {
            NSCursor.pop()
            isResizeCursorPushed = false
        }
    }

    private func rightEdgeResizeHandle(kind: PopoverWidgetKind, currentSpan: Int, visible: Bool) -> some View {
        ZStack {
            Color.clear.frame(width: 12)
            Capsule()
                .fill(resizingKind == kind ? TarsierPalette.accent : TarsierPalette.accent.opacity(visible ? 0.72 : 0.0))
                .frame(width: 3, height: 22)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredResizeKind = kind
            } else if hoveredResizeKind == kind {
                hoveredResizeKind = nil
            }
            syncResizeCursor()
        }
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                settings.popoverLayout.cycleSpan(for: kind)
            }
        }
    }

    // MARK: - 轻量高保真编辑器卡片渲染（零 Canvas 动画 / 零高频订阅）

    private var previewCardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.68)
    }

    private var previewCardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065)
    }

    @ViewBuilder
    private func editorCardBody(kind: PopoverWidgetKind, span: Int) -> some View {
        if let toolID = kind.systemToolID {
            editorToolPreview(kind: kind, toolID: toolID, span: span)
        } else {
            switch kind {
            case .cpu:
                editorHardwareCard {
                    HStack {
                        Label("CPU", systemImage: "cpu")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(snapshot.cpuText)
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                    }
                    staticMiniWave(color: TarsierPalette.cpu)
                        .frame(height: span >= 12 ? 30 : 24)
                    Text(span >= 12 ? snapshot.cpuUserSysSub : snapshot.cpuSub)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

            case .memory:
                editorHardwareCard {
                    HStack {
                        Label(L10n.t("内存", "Memory"), systemImage: "memorychip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(snapshot.memRatioText)
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                    }
                    staticSegmentedBar(
                        segments: [
                            (TarsierPalette.cpu, snapshot.memAppFrac),
                            (TarsierPalette.memory, snapshot.memWiredFrac),
                            (TarsierPalette.disk, snapshot.memCompFrac)
                        ]
                    )
                    .frame(height: 8)
                    .padding(.vertical, 8)
                    if span >= 12 {
                        Text(snapshot.memBreakdownText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        HStack {
                            Text(snapshot.memPressureText).foregroundStyle(TarsierPalette.success)
                            Spacer()
                            Text(snapshot.memSwapText).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 10.5).monospacedDigit())
                    }
                }

            case .network:
                editorHardwareCard {
                    HStack {
                        Label(L10n.t("网络", "Network"), systemImage: "wifi")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(snapshot.netDownText)
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.network)
                        if span >= 12 {
                            Text(snapshot.netUpText)
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(TarsierPalette.cpu)
                        }
                    }
                    staticMiniWave(color: TarsierPalette.network)
                        .frame(height: span >= 12 ? 30 : 24)
                    Text("\(snapshot.netUpText) · \(snapshot.netInterface)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

            case .disk:
                editorHardwareCard {
                    HStack {
                        Label(L10n.t("磁盘", "Disk"), systemImage: "internaldrive")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if span >= 12 {
                            Text("\(snapshot.diskReadText) · \(snapshot.diskWriteText)")
                                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        } else {
                            Text(snapshot.diskSpeedText)
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                        }
                    }
                    staticMiniWave(color: TarsierPalette.disk)
                        .frame(height: span >= 12 ? 30 : 24)
                    HStack(spacing: 4) {
                        Text(snapshot.diskFreeText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "trash")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }

            case .gpu:
                editorHardwareCard(padding: span <= 4 ? 8 : 9) {
                    HStack(spacing: 4) {
                        Label("GPU", systemImage: "display")
                            .font(.system(size: span <= 4 ? 11 : 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Text(String(format: "%.0f%%", snapshot.gpuPct))
                            .font(.system(size: span <= 4 ? 12 : 13, weight: .bold).monospacedDigit())
                    }
                    staticProgressBar(fraction: snapshot.gpuPct / 100.0, color: TarsierPalette.gpu)
                        .frame(height: span <= 4 ? 5 : 7)
                        .padding(.vertical, span <= 4 ? 3 : 5)
                    Text(snapshot.gpuVRAMText)
                        .font(.system(size: span <= 4 ? 10 : 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

            case .battery:
                editorHardwareCard(padding: span <= 4 ? 8 : 9) {
                    HStack(spacing: 4) {
                        Label(L10n.t("电池", "Bat"), systemImage: TarsierSymbols.batteryLevel)
                            .font(.system(size: span <= 4 ? 11 : 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(snapshot.batteryPresent ? "\(snapshot.batteryPct)%" : L10n.t("交流电", "AC"))
                            .font(.system(size: span <= 4 ? 12 : 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.battery)
                    }
                    staticProgressBar(fraction: Double(snapshot.batteryPresent ? snapshot.batteryPct : 100) / 100.0, color: TarsierPalette.battery)
                        .frame(height: span <= 4 ? 5 : 7)
                        .padding(.vertical, span <= 4 ? 3 : 5)
                    Text(snapshot.batterySub)
                        .font(.system(size: span <= 4 ? 10 : 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

            case .thermal:
                if span >= 12 {
                    HStack(spacing: 7) {
                        Image(systemName: "fanblades.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TarsierPalette.thermal)
                        Text(L10n.t("散热", "Thermal"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(snapshot.thermalTempSummary)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(snapshot.thermalFanSummary)
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.thermal)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(previewCardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(previewCardBorder, lineWidth: 0.75))
                } else {
                    editorHardwareCard(padding: span <= 4 ? 8 : 9) {
                        HStack(spacing: 4) {
                            Label(L10n.t("散热", "Therm"), systemImage: "fanblades.fill")
                                .font(.system(size: span <= 4 ? 11 : 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(snapshot.thermalCPUOnly)
                                .font(.system(size: span <= 4 ? 12 : 13, weight: .bold).monospacedDigit())
                        }
                        Text(snapshot.thermalFanSummary)
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TarsierPalette.thermal)
                            .lineLimit(1)
                        if span >= 6 {
                            Text(snapshot.thermalTempSummary)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

            default:
                panelPreviewStub(kind: kind)
            }
        }
    }

    private func editorToolPreview(kind: PopoverWidgetKind, toolID: SystemToolID, span: Int) -> some View {
        let descriptor = SystemToolRegistry.descriptor(for: toolID)
        let accent = PopoverAtomicWidgetView.color(for: descriptor.accent)
        return Group {
            switch span {
            case 2:
                Image(systemName: kind.symbolName)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, minHeight: 40)
            case 3:
                HStack(spacing: 4.5) {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(kind.localizedShortTitle)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 40)
            case 4:
                HStack(spacing: 6) {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(kind.localizedShortTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 40)
            case 6:
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(accent.opacity(0.14))
                            .frame(width: 28, height: 28)
                        Image(systemName: kind.symbolName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(kind.localizedTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                        Text(descriptor.kind == .stateful ? L10n.t("状态开关", "Toggle") : L10n.t("快捷操作", "Action"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            default:
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: kind.symbolName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.localizedTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if let caption = kind.localizedFullRowCaption {
                            Text(caption)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(descriptor.kind == .stateful ? L10n.t("开关", "Toggle") : L10n.t("执行", "Run"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            }
        }
        .background(previewCardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(previewCardBorder, lineWidth: 0.75)
        )
    }

    private func editorHardwareCard<Content: View>(
        padding: CGFloat = 9,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(previewCardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(previewCardBorder, lineWidth: 0.75)
        )
    }

    private func staticMiniWave(color: Color) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts: [CGFloat] = [0.78, 0.65, 0.72, 0.48, 0.56, 0.36, 0.44, 0.30, 0.52, 0.40, 0.45]
            let step = w / CGFloat(max(1, pts.count - 1))
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h))
                    for (idx, p) in pts.enumerated() {
                        path.addLine(to: CGPoint(x: CGFloat(idx) * step, y: h * p))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                }
                .fill(color.opacity(0.16))

                Path { path in
                    for (idx, p) in pts.enumerated() {
                        let pt = CGPoint(x: CGFloat(idx) * step, y: h * p)
                        if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func staticProgressBar(fraction: Double, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule()
                .fill(color)
                .scaleEffect(x: min(1, max(0.04, fraction)), y: 1, anchor: .leading)
        }
    }

    private func staticSegmentedBar(segments: [(Color, Double)]) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                HStack(spacing: 0) {
                    ForEach(0..<segments.count, id: \.self) { idx in
                        segments[idx].0
                            .frame(width: max(0, geo.size.width * segments[idx].1))
                    }
                }
                .clipShape(Capsule())
            }
        }
    }

    @ViewBuilder
    private func panelPreviewStub(kind: PopoverWidgetKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch kind {
            case .tabGroup:
                HStack(spacing: 4) {
                    ForEach(activeLayout.enabledGroupTabs) { tab in
                        let isFirst = tab == activeLayout.enabledGroupTabs.first
                        Text(tab.localizedTitle)
                            .font(.system(size: 10, weight: isFirst ? .semibold : .medium))
                            .foregroundStyle(isFirst ? .primary : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                isFirst ? TarsierPalette.cardBackground : Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                    }
                    Spacer()
                }
                staticProcessRows

            case .procList:
                HStack {
                    Label(L10n.t("Top 进程", "Top Processes"), systemImage: "list.bullet.rectangle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("CPU / " + L10n.t("内存", "Mem"))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                staticProcessRows

            case .portList:
                HStack {
                    Label(L10n.t("监听端口", "Listening Ports"), systemImage: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(":3000 · :8080")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(TarsierPalette.accent)
                }

            case .fileLocks:
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 13))
                        .foregroundStyle(TarsierPalette.accent)
                    Text(L10n.t("文件 / 硬盘拖放查占用", "Drop file or drive to inspect locks"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

            case .thermalPanel:
                HStack(spacing: 8) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 13))
                        .foregroundStyle(TarsierPalette.thermal)
                    Text(L10n.t("热区机身图 + 风扇快捷调速", "Thermal chassis + Fan presets"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

            case .efficiency:
                HStack(spacing: 6) {
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TarsierPalette.success)
                    Text(L10n.t("能效建议（无建议时自动收起）", "Efficiency Tips (auto-hides when empty)"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TarsierPalette.success)
                    Spacer()
                }

            default:
                EmptyView()
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(previewCardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(previewCardBorder, lineWidth: 0.75)
        )
    }

    private var staticProcessRows: some View {
        VStack(spacing: 3) {
            ForEach(0..<snapshot.topProcs.count, id: \.self) { idx in
                let proc = snapshot.topProcs[idx]
                HStack {
                    Text(proc.name)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text(proc.cpuText)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private func emptyRemainingSlot(columns: Int) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12),
                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
            )
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.02))
            )
            .overlay {
                Text(columns >= 4 ? L10n.t("空余 \(columns) 格", "\(columns) free") : "+\(columns)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 40)
    }

    // MARK: - Fixed Top & Footer Chrome Previews

    private var fixedTopBarPreview: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Text(L10n.t("搜进程、PID 或 :端口", "Search process, PID, or :port"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            ForEach(["pin", "arrow.up.left.and.arrow.down.right", "arrow.triangle.2.circlepath", "gearshape"], id: \.self) { sym in
                Image(systemName: sym)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            GitHubMarkIcon(size: 11)
                .foregroundStyle(.tertiary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .opacity(0.75)
        .help(L10n.t("顶部栏固定显示，不参与画布排版", "Fixed top bar (not editable)"))
    }

    private var fixedFooterPreview: some View {
        HStack {
            Text(verbatim: L10n.t(
                "\(snapshot.runningAppCount) 个应用 · \(snapshot.processCount) 个进程",
                "\(snapshot.runningAppCount) apps · \(snapshot.processCount) processes"
            ))
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .help(L10n.t("底部状态栏固定显示", "Fixed footer status bar"))
    }
}
