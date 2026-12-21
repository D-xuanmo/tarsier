import AppKit
import Foundation
import Testing
@testable import Tarsier

struct PopoverLayoutTests {
    @Test func allWidgetSymbolsResolveToValidSystemImages() {
        for kind in PopoverWidgetKind.allCases {
            #expect(
                NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil) != nil,
                "Missing SF Symbol \(kind.symbolName) for \(kind.rawValue)"
            )
        }
    }
    @Test func categoryRulesEnforceIconModeAndMinimumWidths() {
        // 图表监控卡：不允许缩成纯图标，最小半宽 6
        for kind: PopoverWidgetKind in [.cpu, .memory, .network, .disk] {
            #expect(kind.category == .charts)
            #expect(kind.supportsIconMode == false)
            #expect(kind.allowedSpans == [6, 12])
            #expect(kind.clampedSpan(2) == 6)
            #expect(kind.clampedSpan(4) == 6)
            #expect(kind.clampedSpan(12) == 12)
        }

        // 轻量状态卡：支持 4 / 6 / 12，不缩纯图标
        for kind: PopoverWidgetKind in [.gpu, .battery, .thermal] {
            #expect(kind.category == .status)
            #expect(kind.supportsIconMode == false)
            #expect(kind.allowedSpans == [4, 6, 12])
            #expect(kind.clampedSpan(2) == 4)
            #expect(kind.clampedSpan(4) == 4)
        }

        // 快捷工具类：唯一支持 2/12 纯图标模式，且每个都映射到真实 SystemToolID
        let tools = PopoverWidgetKind.allCases.filter { $0.category == .tools }
        #expect(tools.count == SystemToolID.allCases.count)
        for kind in tools {
            #expect(kind.supportsIconMode == true)
            #expect(kind.allowedSpans == [2, 3, 4, 6, 12])
            #expect(kind.systemToolID != nil)
            #expect(kind.clampedSpan(2) == 2)
        }

        // 列表与交互面板：固定 12 通栏，不支持缩小
        for kind: PopoverWidgetKind in [.tabGroup, .procList, .portList, .fileLocks, .thermalPanel, .efficiency] {
            #expect(kind.category == .panels)
            #expect(kind.supportsIconMode == false)
            #expect(kind.isResizable == false)
            #expect(kind.allowedSpans == [12])
            #expect(kind.clampedSpan(3) == 12)
        }
    }

    @Test func twelveColumnGridMathSumsToExactRowWidth() {
        let total: CGFloat = 392
        let gap: CGFloat = 8

        // 6 个 2/12 纯图标按钮
        let sixIcons = 6 * PopoverBentoGridMath.itemWidth(span: 2, totalWidth: total, spacing: gap) + 5 * gap
        #expect(abs(sixIcons - total) < 0.001)

        // 3 个 4/12 状态卡
        let threeStatus = 3 * PopoverBentoGridMath.itemWidth(span: 4, totalWidth: total, spacing: gap) + 2 * gap
        #expect(abs(threeStatus - total) < 0.001)

        // 混合行：2 + 4 + 6 = 12
        let mixed = PopoverBentoGridMath.itemWidth(span: 2, totalWidth: total, spacing: gap)
            + PopoverBentoGridMath.itemWidth(span: 4, totalWidth: total, spacing: gap)
            + PopoverBentoGridMath.itemWidth(span: 6, totalWidth: total, spacing: gap)
            + 2 * gap
        #expect(abs(mixed - total) < 0.001)
    }

    @Test func packRowsHandlesMixedSpansAndOrphanExpansion() {
        let config = PopoverLayoutConfig(widgets: [
            PopoverWidgetItem(kind: .toolKeepAwake, span: 2),
            PopoverWidgetItem(kind: .toolChargeLimit, span: 2),
            PopoverWidgetItem(kind: .toolFlushDNS, span: 2),
            PopoverWidgetItem(kind: .cpu, span: 6),      // 2+2+2+6 = 12 刚好满行
            PopoverWidgetItem(kind: .memory, span: 6),   // 落单半宽，因为下一张是通栏
            PopoverWidgetItem(kind: .thermal, span: 12),
            PopoverWidgetItem(kind: .efficiency, span: 12)
        ])

        // 编辑态：不自动拉满落单半宽，保留空余 6 格提示；显示能效建议卡
        let editorRows = config.packRows(autoExpandSingleOrphan: false, hideEmptyEfficiency: false)
        #expect(editorRows.count == 4)
        #expect(editorRows[0].usedColumns == 12)
        #expect(editorRows[0].items.count == 4)
        #expect(editorRows[1].usedColumns == 6)
        #expect(editorRows[1].remainingColumns == 6)
        #expect(editorRows[1].items[0].renderSpan == 6)
        #expect(editorRows[3].items[0].widget.kind == .efficiency)

        // 运行态：落单半宽自动撑满 12 格；无能效建议时自动隐藏该行
        let liveRows = config.packRows(autoExpandSingleOrphan: true, hideEmptyEfficiency: true)
        #expect(liveRows.count == 3)
        #expect(liveRows[1].usedColumns == 12)
        #expect(liveRows[1].items[0].renderSpan == 12)
    }

    @Test func mutationsPreserveInvariantsAndCodableRoundTrip() throws {
        var config = PopoverLayoutConfig.defaultConfig
        let initialCount = config.widgets.count

        // 去重添加
        config.addWidget(.cpu)
        #expect(config.widgets.count == initialCount)

        // 添加工具并拖至 2 格纯图标
        config.addWidget(.toolKeepAwake, at: 0)
        #expect(config.widgets.first?.kind == .toolKeepAwake)
        config.setSpan(2, for: .toolKeepAwake)
        #expect(config.widgets.first?.span == 2)

        // 尝试把 CPU 强行设为 2 格，应被校正为最小合法值 6
        config.setSpan(2, for: .cpu)
        #expect(config.widgets.first(where: { $0.kind == .cpu })?.span == 6)

        // 循环切换 span
        config.cycleSpan(for: .cpu)
        #expect(config.widgets.first(where: { $0.kind == .cpu })?.span == 12)
        config.cycleSpan(for: .cpu)
        #expect(config.widgets.first(where: { $0.kind == .cpu })?.span == 6)

        // 聚合标签至少保留 1 项
        config.toggleGroupTab(.ports)
        config.toggleGroupTab(.locks)
        config.toggleGroupTab(.thermal)
        #expect(config.enabledGroupTabs == [.procs])
        config.toggleGroupTab(.procs)
        #expect(config.enabledGroupTabs == [.procs])

        // JSON 编解码往返一致
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(PopoverLayoutConfig.self, from: data).sanitized()
        #expect(decoded == config)
    }

    @Test func adaptiveHeightShrinksForMinimalPresetsAndCapsForLargeLayouts() {
        let minimal = PopoverLayoutPreset.minimalHardware.config
        let classic = PopoverLayoutPreset.classic.config
        let minimalHeight = minimal.estimatedPanelHeight(hasEfficiencySuggestions: false)
        let classicHeight = classic.estimatedPanelHeight(hasEfficiencySuggestions: false)

        #expect(minimalHeight >= PopoverLayoutConfig.minPanelHeight)
        #expect(minimalHeight < classicHeight)
        #expect(classicHeight <= PopoverLayoutConfig.defaultMaxPanelHeight)
    }

    @Test func approximateColumnsInvertsItemWidthAndSnapsDragDeltas() {
        let total: CGFloat = 392
        let gap: CGFloat = 8

        for span in [2, 3, 4, 6, 12] {
            let width = PopoverBentoGridMath.itemWidth(span: span, totalWidth: total, spacing: gap)
            let cols = PopoverBentoGridMath.approximateColumns(forWidth: width, totalWidth: total, spacing: gap)
            #expect(abs(cols - Double(span)) < 0.001)
        }

        // Chart widget: 6 -> 12 -> 6 via drag delta
        let cpuStart = PopoverBentoGridMath.itemWidth(span: 6, totalWidth: total, spacing: gap)
        let cpuWidenTarget = PopoverBentoGridMath.approximateColumns(forWidth: cpuStart + 120, totalWidth: total, spacing: gap)
        #expect(PopoverWidgetKind.cpu.nearestAllowedSpan(to: cpuWidenTarget) == 12)
        let cpuShrinkTarget = PopoverBentoGridMath.approximateColumns(forWidth: cpuStart - 20, totalWidth: total, spacing: gap)
        #expect(PopoverWidgetKind.cpu.nearestAllowedSpan(to: cpuShrinkTarget) == 6)

        // Status widget: 4 -> 6 -> 12 -> 4
        let gpuStart = PopoverBentoGridMath.itemWidth(span: 4, totalWidth: total, spacing: gap)
        let gpuHalf = PopoverBentoGridMath.itemWidth(span: 6, totalWidth: total, spacing: gap)
        let gpuFull = PopoverBentoGridMath.itemWidth(span: 12, totalWidth: total, spacing: gap)
        #expect(PopoverWidgetKind.gpu.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: gpuStart + (gpuHalf - gpuStart), totalWidth: total, spacing: gap)) == 6)
        #expect(PopoverWidgetKind.gpu.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: gpuStart + (gpuFull - gpuStart), totalWidth: total, spacing: gap)) == 12)
        #expect(PopoverWidgetKind.gpu.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: gpuFull - (gpuFull - gpuStart), totalWidth: total, spacing: gap)) == 4)

        // Tool widget: 3 -> 2 (icon mode) -> 6 -> 12 -> 3
        let toolStart = PopoverBentoGridMath.itemWidth(span: 3, totalWidth: total, spacing: gap)
        let toolIcon = PopoverBentoGridMath.itemWidth(span: 2, totalWidth: total, spacing: gap)
        let toolHalf = PopoverBentoGridMath.itemWidth(span: 6, totalWidth: total, spacing: gap)
        let toolFull = PopoverBentoGridMath.itemWidth(span: 12, totalWidth: total, spacing: gap)
        #expect(PopoverWidgetKind.toolKeepAwake.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: toolStart + (toolIcon - toolStart), totalWidth: total, spacing: gap)) == 2)
        #expect(PopoverWidgetKind.toolKeepAwake.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: toolStart + (toolHalf - toolStart), totalWidth: total, spacing: gap)) == 6)
        #expect(PopoverWidgetKind.toolKeepAwake.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: toolStart + (toolFull - toolStart), totalWidth: total, spacing: gap)) == 12)
        #expect(PopoverWidgetKind.toolKeepAwake.nearestAllowedSpan(to: PopoverBentoGridMath.approximateColumns(forWidth: toolFull - (toolFull - toolStart), totalWidth: total, spacing: gap)) == 3)
    }
}
