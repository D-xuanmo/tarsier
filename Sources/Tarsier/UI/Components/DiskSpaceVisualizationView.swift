import SwiftUI
import AppKit

// MARK: - Chart Mode & Shared Visual Palette

enum DiskChartMode: String, CaseIterable, Identifiable {
    case bubbles
    case sunburst
    case treemap

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .bubbles: return L10n.t("气泡", "Bubbles")
        case .sunburst: return L10n.t("旭日", "Sunburst")
        case .treemap: return L10n.t("树图", "Treemap")
        }
    }

    var symbolName: String {
        switch self {
        case .bubbles: return "circle.hexagongrid.fill"
        case .sunburst: return "circle.circle"
        case .treemap: return "square.grid.2x2"
        }
    }
}

enum DiskVisualPalette {
    /// 协调的空间透镜色阶（12 阶柔和高级色，深浅色模式通透不杂乱，前 12 项不再过早退化为一片灰）
    static let rankedColors: [Color] = [
        Color(red: 0.22, green: 0.52, blue: 0.96), // 1. 蔚蓝 Sapphire
        Color(red: 0.42, green: 0.40, blue: 0.95), // 2. 靛蓝 Indigo
        Color(red: 0.14, green: 0.68, blue: 0.66), // 3. 翡翠青 Teal
        Color(red: 0.60, green: 0.40, blue: 0.92), // 4. 鸢尾紫 Violet
        Color(red: 0.92, green: 0.54, blue: 0.24), // 5. 琥珀橙 Amber
        Color(red: 0.24, green: 0.68, blue: 0.88), // 6. 天青 Cyan
        Color(red: 0.88, green: 0.40, blue: 0.52), // 7. 珊瑚玫 Coral Rose
        Color(red: 0.30, green: 0.72, blue: 0.48), // 8. 翠绿 Mint
        Color(red: 0.76, green: 0.46, blue: 0.86), // 9. 丁香紫 Orchid
        Color(red: 0.88, green: 0.66, blue: 0.24), // 10. 暖金 Gold
        Color(red: 0.34, green: 0.58, blue: 0.82), // 11. 钢蓝 Steel Blue
        Color(red: 0.46, green: 0.66, blue: 0.58)  // 12. 鼠尾草绿 Sage
    ]

    static let tailColor = Color(red: 0.52, green: 0.56, blue: 0.63)

    static func color(forRank index: Int) -> Color {
        if index < rankedColors.count {
            return rankedColors[index]
        }
        return tailColor
    }

    static func colorMap(for childrenSortedBySize: [DiskNodeSummary]) -> [String: Color] {
        var map: [String: Color] = [:]
        map.reserveCapacity(childrenSortedBySize.count)
        for (idx, item) in childrenSortedBySize.enumerated() {
            map[item.path] = color(forRank: idx)
        }
        return map
    }
}

// MARK: - Pure Deterministic Layout Engine (Unit-Testable)

struct DiskSubBubble: Identifiable, Equatable {
    let id: String
    let name: String
    let bytes: UInt64
    let offset: CGPoint
    let radius: CGFloat
}

struct DiskBubbleItem: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String?
    let bytes: UInt64
    let share: Double
    let isDirectory: Bool
    let isAggregate: Bool
    let aggregateItemCount: Int
    let childHintCount: Int
    let subBubbles: [DiskSubBubble]
    let rankIndex: Int
    let center: CGPoint
    let radius: CGFloat
}

struct DiskSunburstArc: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let topLevelPath: String
    let bytes: UInt64
    let shareOfRoot: Double
    let isDirectory: Bool
    let depth: Int          // 1, 2, or 3
    let startAngle: Double  // radians, 0 at 3 o'clock, -pi/2 at 12 o'clock
    let endAngle: Double
    let rankIndex: Int
}

struct DiskTreemapSubTile: Identifiable, Equatable {
    let id: String
    let name: String
    let bytes: UInt64
    let rect: CGRect
}

struct DiskTreemapTile: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String?
    let bytes: UInt64
    let share: Double
    let isDirectory: Bool
    let isAggregate: Bool
    let rankIndex: Int
    let rect: CGRect
    let subTiles: [DiskTreemapSubTile]
}

/// 下钻分栏共享的布局尺寸：保证左侧列表工具条与右侧画布标题栏等高，分隔线对齐
enum DiskDrillDownLayout {
    static let paneToolbarHeight: CGFloat = 44
}

enum DiskSpaceLayoutEngine {
    static let aggregateOtherID = "__tarsier_other_aggregate__"

    struct CompactVisualEntry {
        let id: String
        let name: String
        let path: String?
        let bytes: UInt64
        let isDirectory: Bool
        let isAggregate: Bool
        let aggregateItemCount: Int
        let rankIndex: Int
        let subChildren: [DiskHierarchySlice]
    }

    /// 按画布面积动态决定气泡最多展示多少个独立实体（小窗 12 个，常规窗 16~20 个，宽大窗最多 24 个）
    static func recommendedBubbleLimit(for canvasSize: CGSize) -> Int {
        let area = max(1, canvasSize.width * canvasSize.height)
        let estimated = Int((area / 12_500.0).rounded())
        return max(12, min(24, estimated))
    }

    /// 将当前目录子项压缩为最多 `maxPrimary` 个清晰实体 + 1 个「其他」汇总项（保证画布舒朗不拥挤）
    static func buildCompactEntries(
        children: [DiskNodeSummary],
        hierarchyByPath: [String: [DiskHierarchySlice]],
        totalBytes: UInt64,
        maxPrimary: Int = 11,
        minDirectCount: Int = 6,
        minShareToKeep: Double = 0.012,
        otherLabel: String = "其他"
    ) -> [CompactVisualEntry] {
        let nonZero = children.filter { $0.allocatedBytes > 0 }
        guard !nonZero.isEmpty else { return [] }
        let sorted = nonZero.sorted { $0.allocatedBytes > $1.allocatedBytes }
        let effectiveTotal = max(totalBytes, sorted.reduce(UInt64(0)) { $0 &+ $1.allocatedBytes })

        var entries: [CompactVisualEntry] = []
        var otherBytes: UInt64 = 0
        var otherCount = 0

        for (idx, item) in sorted.enumerated() {
            let share = effectiveTotal > 0 ? Double(item.allocatedBytes) / Double(effectiveTotal) : 0
            let keepDirectly = idx < min(minDirectCount, maxPrimary) || (idx < maxPrimary && share >= minShareToKeep)
            if keepDirectly {
                entries.append(CompactVisualEntry(
                    id: item.path,
                    name: item.name,
                    path: item.path,
                    bytes: item.allocatedBytes,
                    isDirectory: item.isDirectory,
                    isAggregate: false,
                    aggregateItemCount: 0,
                    rankIndex: idx,
                    subChildren: hierarchyByPath[item.path] ?? []
                ))
            } else {
                otherBytes &+= item.allocatedBytes
                otherCount += 1
            }
        }

        if otherCount > 0 && otherBytes > 0 {
            entries.append(CompactVisualEntry(
                id: aggregateOtherID,
                name: "\(otherLabel) (\(otherCount))",
                path: nil,
                bytes: otherBytes,
                isDirectory: false,
                isAggregate: true,
                aggregateItemCount: otherCount,
                rankIndex: DiskVisualPalette.rankedColors.count,
                subChildren: []
            ))
        }
        return entries
    }

    // MARK: A. Deterministic Space Lens Circle Packing

    static func packBubbles(
        entries: [CompactVisualEntry],
        totalBytes: UInt64,
        in size: CGSize
    ) -> [DiskBubbleItem] {
        guard !entries.isEmpty, size.width > 40, size.height > 40 else { return [] }
        let sumBytes = max(totalBytes, entries.reduce(UInt64(0)) { $0 &+ $1.bytes }, 1)
        let maxBytes = max(entries.map(\.bytes).max() ?? 1, 1)

        let minDim = min(size.width, size.height)
        let aspect = max(0.65, min(1.85, size.width / max(1, size.height)))
        let maxR = max(48, minDim * 0.295)
        let minR: CGFloat = entries.count > 12 ? max(16, minDim * 0.044) : max(20, minDim * 0.054)

        struct WorkingCircle {
            let entry: CompactVisualEntry
            var r: CGFloat
            var x: CGFloat
            var y: CGFloat
        }

        // 接近真实面积比例（r ∝ bytes^0.48），让大户与小项形成清晰视觉层次
        var circles: [WorkingCircle] = entries.map { entry in
            let rel = pow(Double(entry.bytes) / Double(maxBytes), 0.48)
            let r = minR + (maxR - minR) * CGFloat(rel)
            return WorkingCircle(entry: entry, r: max(minR, min(maxR, r)), x: 0, y: 0)
        }

        let gap: CGFloat = entries.count > 14 ? 6.0 : 7.5
        let goldenAngle = 2.399963229728653 // ~137.5° 黄金角螺旋，分布更自然均匀

        // 1. 最大球置中，其余按适应画布宽高比的黄金角螺旋紧密排布
        for i in 1..<circles.count {
            let curR = circles[i].r
            var placed = CGPoint.zero
            let angleOffset = Double(i) * goldenAngle
            var a: Double = 0
            while a < Double.pi * 34 {
                let spiralR = 10.0 + a * 6.4
                let tx = CGFloat(cos(a + angleOffset) * spiralR * Double(min(1.22, max(0.85, aspect))))
                let ty = CGFloat(sin(a + angleOffset) * spiralR * 0.88)
                var overlaps = false
                for j in 0..<i {
                    let dx = tx - circles[j].x
                    let dy = ty - circles[j].y
                    let minDist = curR + circles[j].r + gap
                    if dx * dx + dy * dy < minDist * minDist {
                        overlaps = true
                        break
                    }
                }
                if !overlaps {
                    placed = CGPoint(x: tx, y: ty)
                    break
                }
                a += 0.19
            }
            circles[i].x = placed.x
            circles[i].y = placed.y
        }

        // 2. 适配画布宽高比的温和向心聚合 + 防重叠推开，自然铺满矩形空间不留尴尬大白边
        let gravityX: CGFloat = aspect > 1.05 ? 0.990 : 0.982
        let gravityY: CGFloat = aspect > 1.05 ? 0.978 : 0.988
        for _ in 0..<56 {
            for i in 0..<circles.count {
                circles[i].x *= gravityX
                circles[i].y *= gravityY
            }
            for i in 0..<circles.count {
                for j in (i + 1)..<circles.count {
                    let dx = circles[j].x - circles[i].x
                    let dy = circles[j].y - circles[i].y
                    let dist = max(0.01, hypot(dx, dy))
                    let target = circles[i].r + circles[j].r + gap
                    if dist < target {
                        let push = (target - dist) * 0.52
                        let nx = dx / dist
                        let ny = dy / dist
                        circles[i].x -= nx * push
                        circles[i].y -= ny * push
                        circles[j].x += nx * push
                        circles[j].y += ny * push
                    }
                }
            }
        }

        // 3. 整体居中并等比缩放到画布安全留白内
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for c in circles {
            minX = min(minX, c.x - c.r)
            maxX = max(maxX, c.x + c.r)
            minY = min(minY, c.y - c.r)
            maxY = max(maxY, c.y + c.r)
        }
        let boxW = max(1, maxX - minX)
        let boxH = max(1, maxY - minY)
        let pad: CGFloat = 16
        let scale = min((size.width - pad * 2) / boxW, (size.height - pad * 2) / boxH, 1.18)
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5

        return circles.map { c in
            let share = Double(c.entry.bytes) / Double(sumBytes)
            let finalRadius = max(14, c.r * scale)
            let subBubbles: [DiskSubBubble] = (c.entry.isDirectory && finalRadius >= 46 && !c.entry.subChildren.isEmpty)
                ? packSubBubbles(subChildren: c.entry.subChildren, parentBytes: c.entry.bytes, parentRadius: finalRadius)
                : []
            return DiskBubbleItem(
                id: c.entry.id,
                name: c.entry.name,
                path: c.entry.path,
                bytes: c.entry.bytes,
                share: share,
                isDirectory: c.entry.isDirectory,
                isAggregate: c.entry.isAggregate,
                aggregateItemCount: c.entry.aggregateItemCount,
                childHintCount: c.entry.subChildren.count,
                subBubbles: subBubbles,
                rankIndex: c.entry.rankIndex,
                center: CGPoint(
                    x: size.width * 0.5 + (c.x - cx) * scale,
                    y: size.height * 0.5 + (c.y - cy) * scale
                ),
                radius: finalRadius
            )
        }
    }

    /// 为大目录球体生成真实比例的内部嵌套微缩子气泡（呈现 Space Lens 空间纵深感）
    private static func packSubBubbles(
        subChildren: [DiskHierarchySlice],
        parentBytes: UInt64,
        parentRadius: CGFloat
    ) -> [DiskSubBubble] {
        let top = subChildren.filter { $0.summary.allocatedBytes > 0 }.prefix(4)
        guard !top.isEmpty, parentBytes > 0 else { return [] }
        let maxSub = max(top.map(\.summary.allocatedBytes).max() ?? 1, 1)

        // 均匀分布在父球下半/右下区域，既展示内部体积感又避免干扰球心文字阅读
        let baseAngles: [Double] = [0.62, 2.38, -0.35, 1.52]
        var result: [DiskSubBubble] = []
        for (idx, slice) in top.enumerated() {
            let share = min(1.0, Double(slice.summary.allocatedBytes) / Double(parentBytes))
            let rel = pow(Double(slice.summary.allocatedBytes) / Double(maxSub), 0.45)
            let subR = max(5.5, min(parentRadius * 0.34, parentRadius * (0.14 + 0.20 * CGFloat(rel) * CGFloat(max(0.45, sqrt(share))))))
            let angle = baseAngles[idx % baseAngles.count]
            let ringDist = max(0, parentRadius - subR - parentRadius * 0.14) * (idx == 0 ? 0.68 : 0.86)
            let offset = CGPoint(
                x: CGFloat(cos(angle)) * ringDist,
                y: CGFloat(sin(angle)) * ringDist
            )
            result.append(DiskSubBubble(
                id: slice.summary.path,
                name: slice.summary.name,
                bytes: slice.summary.allocatedBytes,
                offset: offset,
                radius: subR
            ))
        }
        return result
    }

    // MARK: B. Multi-Ring Sunburst Arcs (Up to 3 Concentric Levels)

    static func buildSunburstArcs(
        hierarchy: [DiskHierarchySlice],
        totalBytes: UInt64,
        maxDepth: Int = 3
    ) -> [DiskSunburstArc] {
        guard !hierarchy.isEmpty else { return [] }
        let rootTotal = max(totalBytes, hierarchy.reduce(UInt64(0)) { $0 &+ $1.summary.allocatedBytes }, 1)
        var arcs: [DiskSunburstArc] = []

        func visit(
            nodes: [DiskHierarchySlice],
            parentBytes: UInt64,
            depth: Int,
            startAngle: Double,
            endAngle: Double,
            topLevelPath: String?,
            topRank: Int
        ) {
            guard depth <= maxDepth, !nodes.isEmpty, parentBytes > 0 else { return }
            let spanAvailable = endAngle - startAngle
            guard spanAvailable > 0.03 else { return }

            let sorted = nodes.sorted { $0.summary.allocatedBytes > $1.summary.allocatedBytes }
            var cursor = startAngle

            for (idx, slice) in sorted.enumerated() {
                let bytes = slice.summary.allocatedBytes
                guard bytes > 0 else { continue }
                let fraction = min(1.0, Double(bytes) / Double(parentBytes))
                let arcSpan = spanAvailable * fraction
                let nextCursor = min(endAngle, cursor + arcSpan)

                if arcSpan >= 0.032 {
                    let resolvedTopPath = depth == 1 ? slice.summary.path : (topLevelPath ?? slice.summary.path)
                    let resolvedRank = depth == 1 ? idx : topRank
                    arcs.append(DiskSunburstArc(
                        id: "\(depth):\(slice.summary.path)",
                        name: slice.summary.name,
                        path: slice.summary.path,
                        topLevelPath: resolvedTopPath,
                        bytes: bytes,
                        shareOfRoot: Double(bytes) / Double(rootTotal),
                        isDirectory: slice.summary.isDirectory,
                        depth: depth,
                        startAngle: cursor,
                        endAngle: nextCursor,
                        rankIndex: resolvedRank
                    ))

                    if depth < maxDepth && !slice.children.isEmpty {
                        visit(
                            nodes: slice.children,
                            parentBytes: bytes,
                            depth: depth + 1,
                            startAngle: cursor,
                            endAngle: nextCursor,
                            topLevelPath: resolvedTopPath,
                            topRank: resolvedRank
                        )
                    }
                }
                cursor = nextCursor
            }
        }

        visit(
            nodes: hierarchy,
            parentBytes: rootTotal,
            depth: 1,
            startAngle: -Double.pi / 2,
            endAngle: Double.pi * 1.5,
            topLevelPath: nil,
            topRank: 0
        )
        return arcs
    }

    // MARK: C. Squarified Treemap with Nested Sub-Previews

    private struct WeightedBox<Payload> {
        let payload: Payload
        let area: CGFloat
    }

    private static func squarify<Payload>(
        items: [(payload: Payload, weight: Double)],
        in bounds: CGRect
    ) -> [(payload: Payload, rect: CGRect)] {
        let totalWeight = items.reduce(0.0) { $0 + max(0, $1.weight) }
        guard totalWeight > 0, bounds.width > 1, bounds.height > 1 else { return [] }

        let totalArea = bounds.width * bounds.height
        var remaining: [WeightedBox<Payload>] = items.compactMap { item in
            guard item.weight > 0 else { return nil }
            return WeightedBox(payload: item.payload, area: CGFloat(item.weight / totalWeight) * totalArea)
        }
        guard !remaining.isEmpty else { return [] }

        func worstAspect(_ row: [WeightedBox<Payload>], shortSide: CGFloat) -> CGFloat {
            guard !row.isEmpty, shortSide > 0 else { return .greatestFiniteMagnitude }
            let sum = row.reduce(CGFloat(0)) { $0 + $1.area }
            guard sum > 0 else { return .greatestFiniteMagnitude }
            let maxA = row.map(\.area).max() ?? 0
            let minA = max(0.0001, row.map(\.area).min() ?? 0.0001)
            let s2 = shortSide * shortSide
            return max((s2 * maxA) / (sum * sum), (sum * sum) / (s2 * minA))
        }

        var results: [(payload: Payload, rect: CGRect)] = []
        results.reserveCapacity(remaining.count)

        var rx = bounds.minX
        var ry = bounds.minY
        var rw = bounds.width
        var rh = bounds.height

        while !remaining.isEmpty && rw > 0.5 && rh > 0.5 {
            let shortSide = min(rw, rh)
            var row: [WeightedBox<Payload>] = [remaining.removeFirst()]
            while !remaining.isEmpty {
                let candidate = row + [remaining[0]]
                if worstAspect(candidate, shortSide: shortSide) <= worstAspect(row, shortSide: shortSide) {
                    row.append(remaining.removeFirst())
                } else {
                    break
                }
            }

            let rowArea = row.reduce(CGFloat(0)) { $0 + $1.area }
            if rw >= rh {
                let colW = min(rw, rowArea / max(rh, 0.01))
                var cy = ry
                for box in row {
                    let tileH = min(ry + rh - cy, box.area / max(colW, 0.01))
                    results.append((box.payload, CGRect(x: rx, y: cy, width: max(0, colW), height: max(0, tileH))))
                    cy += tileH
                }
                rx += colW
                rw -= colW
            } else {
                let rowH = min(rh, rowArea / max(rw, 0.01))
                var cx = rx
                for box in row {
                    let tileW = min(rx + rw - cx, box.area / max(rowH, 0.01))
                    results.append((box.payload, CGRect(x: cx, y: ry, width: max(0, tileW), height: max(0, rowH))))
                    cx += tileW
                }
                ry += rowH
                rh -= rowH
            }
        }

        return results
    }

    static func buildTreemapTiles(
        entries: [CompactVisualEntry],
        totalBytes: UInt64,
        in size: CGSize
    ) -> [DiskTreemapTile] {
        guard !entries.isEmpty, size.width > 40, size.height > 40 else { return [] }
        let pad: CGFloat = 10
        let gap: CGFloat = 5
        let bounds = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
        let sumBytes = max(totalBytes, entries.reduce(UInt64(0)) { $0 &+ $1.bytes }, 1)

        let rawTiles = squarify(
            items: entries.map { ($0, Double($0.bytes)) },
            in: bounds
        )

        return rawTiles.map { entry, rawRect in
            let insetRect = CGRect(
                x: rawRect.minX + gap * 0.5,
                y: rawRect.minY + gap * 0.5,
                width: max(2, rawRect.width - gap),
                height: max(2, rawRect.height - gap)
            )

            // Large directory tiles render a crisp nested sub-treemap preview
            var subTiles: [DiskTreemapSubTile] = []
            if entry.isDirectory && !entry.subChildren.isEmpty && insetRect.width >= 116 && insetRect.height >= 76 {
                let headerH: CGFloat = 26
                let innerBounds = CGRect(
                    x: 6,
                    y: headerH,
                    width: insetRect.width - 12,
                    height: insetRect.height - headerH - 6
                )
                let topSubs = Array(entry.subChildren.prefix(6))
                let subLayout = squarify(
                    items: topSubs.map { ($0.summary, Double($0.summary.allocatedBytes)) },
                    in: innerBounds
                )
                subTiles = subLayout.map { subSummary, subRect in
                    DiskTreemapSubTile(
                        id: subSummary.path,
                        name: subSummary.name,
                        bytes: subSummary.allocatedBytes,
                        rect: subRect.insetBy(dx: 1.5, dy: 1.5)
                    )
                }
            }

            return DiskTreemapTile(
                id: entry.id,
                name: entry.name,
                path: entry.path,
                bytes: entry.bytes,
                share: Double(entry.bytes) / Double(sumBytes),
                isDirectory: entry.isDirectory,
                isAggregate: entry.isAggregate,
                rankIndex: entry.rankIndex,
                rect: insetRect,
                subTiles: subTiles
            )
        }
    }
}

// MARK: - Isolated Hover Coordinator for Drill-Down Split View

/// 目录穿透左右分栏的轻量悬停协调器：
/// - 左侧列表行悬停采用 O(1) 点对点回调，不触发 ForEach 或 StorageView 整棵视图树刷新；
/// - 快速滚动时对行内操作按钮与右侧画布高亮联动做 40ms 稳定防抖，消除滚动掉帧；
/// - 右侧画布悬停立即同步到图表与左侧对应行高亮，保持零延迟交互。
@MainActor
final class DiskDrillDownHoverModel: ObservableObject {
    @Published var visualHoveredPath: String? = nil
    @Published var canvasHoveredPath: String? = nil
    @Published var deepHoveredArc: DiskSunburstArc? = nil

    private var activeListRowPath: String? = nil
    private var activeListRowClear: (() -> Void)? = nil
    private var listSettleTask: Task<Void, Never>? = nil

    func claimListRowHover(
        path: String,
        onClear: @escaping @MainActor () -> Void,
        onSettle: @escaping @MainActor () -> Void
    ) {
        if activeListRowPath != path {
            activeListRowClear?()
        }
        activeListRowPath = path
        activeListRowClear = onClear
        listSettleTask?.cancel()
        listSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard let self, !Task.isCancelled, self.activeListRowPath == path else { return }
            onSettle()
            if self.canvasHoveredPath == nil, self.visualHoveredPath != path {
                self.visualHoveredPath = path
            }
        }
    }

    func releaseListRowHover(path: String) {
        guard activeListRowPath == path else { return }
        listSettleTask?.cancel()
        listSettleTask = nil
        activeListRowPath = nil
        activeListRowClear = nil
        if canvasHoveredPath == nil, visualHoveredPath == path {
            visualHoveredPath = nil
        }
    }

    func setCanvasHover(path: String?, deepArc: DiskSunburstArc? = nil) {
        if path != nil {
            listSettleTask?.cancel()
            listSettleTask = nil
            if activeListRowPath != nil {
                activeListRowClear?()
                activeListRowPath = nil
                activeListRowClear = nil
            }
        }
        if deepHoveredArc != deepArc {
            deepHoveredArc = deepArc
        }
        if canvasHoveredPath != path {
            canvasHoveredPath = path
        }
        if let path {
            if visualHoveredPath != path {
                visualHoveredPath = path
            }
        } else {
            let fallback = activeListRowPath
            if visualHoveredPath != fallback {
                visualHoveredPath = fallback
            }
        }
    }

    func clearCanvasHoverIfMatching(path: String) {
        guard canvasHoveredPath == path || visualHoveredPath == path else { return }
        setCanvasHover(path: nil, deepArc: nil)
    }

    func clearDeepArc() {
        if deepHoveredArc != nil {
            deepHoveredArc = nil
        }
    }

    func reset() {
        listSettleTask?.cancel()
        listSettleTask = nil
        activeListRowClear?()
        activeListRowPath = nil
        activeListRowClear = nil
        if deepHoveredArc != nil { deepHoveredArc = nil }
        if canvasHoveredPath != nil { canvasHoveredPath = nil }
        if visualHoveredPath != nil { visualHoveredPath = nil }
    }
}

// MARK: - Unified Interactive Disk Visualization Panel

struct DiskSpaceVisualizationPanel: View {
    @Environment(\.colorScheme) private var colorScheme

    let dataSignature: String
    let currentFolderName: String
    let currentFolderPath: String
    let currentBytes: UInt64
    let canGoUp: Bool
    let children: [DiskNodeSummary]
    let childrenByPath: [String: DiskNodeSummary]
    let rankIndexByPath: [String: Int]
    let hierarchy: [DiskHierarchySlice]
    let hierarchyByPath: [String: [DiskHierarchySlice]]
    @Binding var chartMode: DiskChartMode
    let hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onGoUp: () -> Void
    let onRevealInFinder: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void
    let canTrashPath: (String) -> Bool

    var body: some View {
        VStack(spacing: 0) {
            canvasHeader
            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)

            ZStack {
                if children.isEmpty || currentBytes == 0 {
                    emptyCanvasPlaceholder
                } else {
                    switch chartMode {
                    case .bubbles:
                        SpaceLensBubbleCanvas(
                            dataSignature: dataSignature,
                            currentFolderPath: currentFolderPath,
                            children: children,
                            hierarchyByPath: hierarchyByPath,
                            totalBytes: currentBytes,
                            hoverModel: hoverModel,
                            onNavigate: onNavigate,
                            onRevealInFinder: onRevealInFinder,
                            onRequestTrash: onRequestTrash,
                            canTrashPath: canTrashPath
                        )
                    case .sunburst:
                        SunburstRadialCanvas(
                            dataSignature: dataSignature,
                            currentFolderName: currentFolderName,
                            currentFolderPath: currentFolderPath,
                            currentBytes: currentBytes,
                            canGoUp: canGoUp,
                            hierarchy: hierarchy,
                            hoverModel: hoverModel,
                            onNavigate: onNavigate,
                            onGoUp: onGoUp
                        )
                    case .treemap:
                        SquarifiedTreemapCanvas(
                            dataSignature: dataSignature,
                            currentFolderPath: currentFolderPath,
                            children: children,
                            hierarchyByPath: hierarchyByPath,
                            totalBytes: currentBytes,
                            hoverModel: hoverModel,
                            onNavigate: onNavigate,
                            onRevealInFinder: onRevealInFinder,
                            onRequestTrash: onRequestTrash,
                            canTrashPath: canTrashPath
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            Rectangle().fill(TarsierPalette.hairline).frame(height: 1)
            DiskVisualizationFooterView(
                currentBytes: currentBytes,
                chartMode: chartMode,
                childrenByPath: childrenByPath,
                rankIndexByPath: rankIndexByPath,
                hoverModel: hoverModel
            )
        }
        .onChangeCompat(of: currentFolderPath) { _ in
            hoverModel.clearDeepArc()
        }
        .onChangeCompat(of: chartMode) { _ in
            hoverModel.clearDeepArc()
        }
    }

    // MARK: Canvas Header

    private var canvasHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // 精致的 3 态图形切换胶囊
            HStack(spacing: 2) {
                ForEach(DiskChartMode.allCases) { mode in
                    let isSelected = chartMode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            chartMode = mode
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(mode.localizedTitle)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? TarsierPalette.cardBackground : Color.clear)
                                .shadow(
                                    color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.28 : 0.07) : .clear,
                                    radius: 2, x: 0, y: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(TarsierPalette.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
            )
        }
        .padding(.horizontal, 14)
        .frame(height: DiskDrillDownLayout.paneToolbarHeight)
    }

    private var headerTitle: String {
        switch chartMode {
        case .bubbles: return L10n.t("空间透镜气泡", "Space Lens Bubbles")
        case .sunburst: return L10n.t("多层旭日透视", "Multi-Ring Sunburst")
        case .treemap: return L10n.t("嵌套矩形树图", "Nested Treemap")
        }
    }

    private var emptyCanvasPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(L10n.t("当前目录暂无可展示的空间占用", "No allocated space to visualize"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DiskVisualizationFooterView: View {
    let currentBytes: UInt64
    let chartMode: DiskChartMode
    let childrenByPath: [String: DiskNodeSummary]
    let rankIndexByPath: [String: Int]
    @ObservedObject var hoverModel: DiskDrillDownHoverModel

    var body: some View {
        HStack(spacing: 8) {
            if let deep = hoverModel.deepHoveredArc {
                let pct = deep.shareOfRoot * 100.0
                Circle()
                    .fill(DiskVisualPalette.color(forRank: deep.rankIndex))
                    .frame(width: 7, height: 7)
                Text(deep.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormat.storageDecimal(deep.bytes))
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(DiskVisualPalette.color(forRank: deep.rankIndex))
                Text(String(format: "%.1f%%", pct))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                if deep.isDirectory {
                    Text(L10n.t("单击直达该目录", "Click to open"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            } else if let hoveredPath = hoverModel.visualHoveredPath,
                      let item = childrenByPath[hoveredPath] {
                let pct = currentBytes > 0 ? (Double(item.allocatedBytes) / Double(currentBytes) * 100.0) : 0
                let rankIdx = rankIndexByPath[item.path] ?? DiskVisualPalette.rankedColors.count
                let tint = DiskVisualPalette.color(forRank: rankIdx)
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(item.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormat.storageDecimal(item.allocatedBytes))
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(tint)
                Text(pct >= 0.1 || pct == 0 ? String(format: "%.1f%%", pct) : "<0.1%")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                if item.isDirectory {
                    Text(L10n.t("\(item.totalItemCount) 项 · 单击穿透", "\(item.totalItemCount) items · Click to open"))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else {
                    Text(L10n.t("单个文件", "File"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            } else {
                Image(systemName: "hand.tap")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Text(footerIdleHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(TarsierPalette.subtleSurface.opacity(0.45))
    }

    private var footerIdleHint: String {
        switch chartMode {
        case .bubbles:
            return L10n.t("单击文件夹气泡下钻 · 悬停与左侧列表双向联动", "Click folder bubbles to drill down · Hover syncs with list")
        case .sunburst:
            return L10n.t("外环展开最多 3 层目录 · 点击外环跨层直达，点中心返回上级", "3 nested rings · Click any ring to jump, center to go up")
        case .treemap:
            return L10n.t("面积严格等于磁盘占比 · 大目录内自动透视子项分布", "Area matches exact disk share · Large folders preview children")
        }
    }
}

// MARK: - A. Space Lens Bubble Map Canvas (Liquid Glass Spatial Orbs)

private final class BubbleLayoutMemo: ObservableObject {
    struct Key: Equatable {
        let dataSignature: String
        let width: Int
        let height: Int
        let otherLabel: String
    }

    private var cachedKey: Key?
    private var cachedBubbles: [DiskBubbleItem] = []

    func resolve(
        key: Key,
        size: CGSize,
        children: [DiskNodeSummary],
        hierarchyByPath: [String: [DiskHierarchySlice]],
        totalBytes: UInt64
    ) -> [DiskBubbleItem] {
        if cachedKey == key {
            return cachedBubbles
        }
        let maxPrimary = DiskSpaceLayoutEngine.recommendedBubbleLimit(for: size)
        let entries = DiskSpaceLayoutEngine.buildCompactEntries(
            children: children,
            hierarchyByPath: hierarchyByPath,
            totalBytes: totalBytes,
            maxPrimary: maxPrimary,
            minDirectCount: min(14, maxPrimary),
            minShareToKeep: 0.0025,
            otherLabel: key.otherLabel
        )
        let packed = DiskSpaceLayoutEngine.packBubbles(
            entries: entries,
            totalBytes: totalBytes,
            in: size
        )
        cachedKey = key
        cachedBubbles = packed
        return packed
    }
}

private struct SpaceLensBubbleCanvas: View {
    let dataSignature: String
    let currentFolderPath: String
    let children: [DiskNodeSummary]
    let hierarchyByPath: [String: [DiskHierarchySlice]]
    let totalBytes: UInt64
    let hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void
    let canTrashPath: (String) -> Bool

    @StateObject private var layoutMemo = BubbleLayoutMemo()

    var body: some View {
        let otherLabel = L10n.t("其他", "Other")
        return GeometryReader { geo in
            let layoutKey = BubbleLayoutMemo.Key(
                dataSignature: dataSignature,
                width: Int(geo.size.width.rounded()),
                height: Int(geo.size.height.rounded()),
                otherLabel: otherLabel
            )
            let bubbles = layoutMemo.resolve(
                key: layoutKey,
                size: geo.size,
                children: children,
                hierarchyByPath: hierarchyByPath,
                totalBytes: totalBytes
            )
            SpaceLensBubbleInteractiveLayer(
                currentFolderPath: currentFolderPath,
                canvasSize: geo.size,
                bubbles: bubbles,
                hoverModel: hoverModel,
                onNavigate: onNavigate,
                onRevealInFinder: onRevealInFinder,
                onRequestTrash: onRequestTrash,
                canTrashPath: canTrashPath
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SpaceLensBubbleInteractiveLayer: View {
    @Environment(\.colorScheme) private var colorScheme

    let currentFolderPath: String
    let canvasSize: CGSize
    let bubbles: [DiskBubbleItem]
    @ObservedObject var hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void
    let canTrashPath: (String) -> Bool

    /// 支持悬停「其他 (N)」汇总球时也展示浮标说明
    @State private var hoveredAggregateID: String? = nil

    var body: some View {
        let activeHoveredPath = hoverModel.visualHoveredPath
        let hoveredBubble = bubbles.first(where: { bubble in
            if let path = bubble.path {
                return activeHoveredPath == path
            }
            return bubble.isAggregate && hoveredAggregateID == bubble.id
        })

        ZStack {
            // 极轻柔的空间透镜环境光底色（去除了生硬虚线环）
            RadialGradient(
                gradient: Gradient(colors: [
                    TarsierPalette.disk.opacity(colorScheme == .dark ? 0.07 : 0.045),
                    Color.clear
                ]),
                center: .center,
                startRadius: 12,
                endRadius: max(canvasSize.width, canvasSize.height) * 0.56
            )
            .allowsHitTesting(false)

            ForEach(bubbles) { bubble in
                let isHovered = (bubble.path != nil && activeHoveredPath == bubble.path)
                    || (bubble.isAggregate && hoveredAggregateID == bubble.id)
                bubbleNodeView(bubble, isHovered: isHovered, activeHoveredPath: activeHoveredPath)
                    .position(bubble.center)
                    .zIndex(isHovered ? 10 : 1)
            }

            // 悬停小气泡或「其他」汇总球时浮现精致毛玻璃浮标，确保任意小项都能清晰可读
            if let active = hoveredBubble, active.radius < 46 || active.isAggregate {
                floatingCallout(for: active, in: canvasSize)
                    .zIndex(30)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .id(currentFolderPath)
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
        .animation(.easeOut(duration: 0.20), value: currentFolderPath)
        .onChangeCompat(of: currentFolderPath) { _ in
            hoveredAggregateID = nil
        }
    }

    @ViewBuilder
    private func bubbleNodeView(_ bubble: DiskBubbleItem, isHovered: Bool, activeHoveredPath: String?) -> some View {
        let tint = bubble.isAggregate ? DiskVisualPalette.tailColor : DiskVisualPalette.color(forRank: bubble.rankIndex)
        let hasActiveHover = activeHoveredPath != nil || hoveredAggregateID != nil
        let isDimmed = hasActiveHover && !isHovered
        let diameter = bubble.radius * 2
        let isLight = colorScheme == .light

        ZStack {
            // 1. 柔和通透球体底色（深浅色模式分别调校立体景深）
            Circle()
                .fill(sphereBodyGradient(tint: tint, isAggregate: bubble.isAggregate, isLight: isLight, radius: bubble.radius))
                .frame(width: diameter, height: diameter)
                .shadow(
                    color: (isLight ? tint.opacity(isHovered ? 0.24 : 0.12) : Color.black.opacity(isHovered ? 0.45 : 0.28)),
                    radius: isHovered ? 14 : 7,
                    x: 0,
                    y: isHovered ? 6 : 3
                )

            // 2. 大文件夹内部真实比例嵌套微缩子气泡（呈现 Space Lens 层级纵深）
            if !bubble.subBubbles.isEmpty {
                ZStack {
                    ForEach(bubble.subBubbles) { sub in
                        Circle()
                            .fill(
                                RadialGradient(
                                    gradient: Gradient(colors: [
                                        (isLight ? Color.white.opacity(0.45) : tint.opacity(0.24)),
                                        tint.opacity(isLight ? 0.14 : 0.10)
                                    ]),
                                    center: UnitPoint(x: 0.35, y: 0.3),
                                    startRadius: 1,
                                    endRadius: sub.radius * 1.1
                                )
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        (isLight ? Color.white.opacity(0.55) : tint.opacity(0.32)),
                                        lineWidth: 0.6
                                    )
                            )
                            .frame(width: sub.radius * 2, height: sub.radius * 2)
                            .offset(x: sub.offset.x, y: sub.offset.y)
                    }
                }
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                .allowsHitTesting(false)
            }

            // 3. 左上柔和漫反射高光（替代生硬的白弧线，呈现真实液态玻璃球面质感）
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(stops: [
                            .init(color: Color.white.opacity(isLight ? 0.56 : 0.16), location: 0.0),
                            .init(color: Color.white.opacity(isLight ? 0.18 : 0.04), location: 0.42),
                            .init(color: Color.clear, location: 0.85)
                        ]),
                        center: UnitPoint(x: 0.28, y: 0.22),
                        startRadius: 0,
                        endRadius: bubble.radius * 0.95
                    )
                )
                .frame(width: diameter, height: diameter)
                .allowsHitTesting(false)

            // 4. 极细定向镜面边缘描边（悬停时柔和提亮）
            if bubble.isAggregate {
                Circle()
                    .strokeBorder(
                        tint.opacity(isHovered ? 0.72 : (isLight ? 0.38 : 0.42)),
                        style: StrokeStyle(lineWidth: isHovered ? 1.4 : 0.95, dash: [3.5, 3])
                    )
                    .frame(width: diameter, height: diameter)
            } else {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: isLight
                                ? [Color.white.opacity(isHovered ? 0.95 : 0.82), tint.opacity(isHovered ? 0.78 : 0.42)]
                                : [Color.white.opacity(isHovered ? 0.42 : 0.24), tint.opacity(isHovered ? 0.88 : 0.52), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: isHovered ? 1.75 : 0.9
                    )
                    .frame(width: diameter, height: diameter)
            }

            // 5. 悬停极淡外光晕
            if isHovered {
                Circle()
                    .strokeBorder(tint.opacity(0.32), lineWidth: 3)
                    .frame(width: diameter + 6, height: diameter + 6)
                    .allowsHitTesting(false)
            }

            // 6. 球内分级清晰排版（小气泡不硬塞截断文字，靠浮标精准读数）
            bubbleLabel(bubble, tint: tint, isLight: isLight)
                .frame(width: max(18, diameter * 0.82))
                .allowsHitTesting(false)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .opacity(isDimmed ? 0.42 : 1.0)
        .scaleEffect(isHovered ? 1.045 : 1.0)
        .animation(.spring(response: 0.24, dampingFraction: 0.80), value: isHovered)
        .animation(.easeOut(duration: 0.16), value: isDimmed)
        .onHover { hovering in
            if let path = bubble.path {
                if hovering {
                    hoveredAggregateID = nil
                    hoverModel.setCanvasHover(path: path)
                } else {
                    hoverModel.clearCanvasHoverIfMatching(path: path)
                }
            } else if bubble.isAggregate {
                if hovering {
                    hoverModel.setCanvasHover(path: nil)
                    hoveredAggregateID = bubble.id
                } else if hoveredAggregateID == bubble.id {
                    hoveredAggregateID = nil
                }
            }
        }
        .onTapGesture {
            if bubble.isDirectory, let path = bubble.path {
                onNavigate(path)
            }
        }
        .contextMenu {
            if let path = bubble.path {
                if bubble.isDirectory {
                    Button {
                        onNavigate(path)
                    } label: {
                        Label(L10n.t("穿透进入目录", "Open Folder"), systemImage: "arrow.down.right.circle")
                    }
                }
                Button {
                    onRevealInFinder(path)
                } label: {
                    Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
                }
                Divider()
                Button(role: .destructive) {
                    onRequestTrash(bubble.name, path, bubble.bytes)
                } label: {
                    Label(L10n.t("移至废纸篓...", "Move to Trash..."), systemImage: "trash")
                }
                .disabled(!canTrashPath(path))
            }
        }
    }

    private func sphereBodyGradient(tint: Color, isAggregate: Bool, isLight: Bool, radius: CGFloat) -> RadialGradient {
        let endR = max(16, radius * 1.18)
        if isAggregate {
            return RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: tint.opacity(isLight ? 0.18 : 0.22), location: 0.0),
                    .init(color: tint.opacity(isLight ? 0.10 : 0.13), location: 0.72),
                    .init(color: tint.opacity(isLight ? 0.17 : 0.20), location: 1.0)
                ]),
                center: UnitPoint(x: 0.35, y: 0.30),
                startRadius: 1,
                endRadius: endR
            )
        }
        if isLight {
            return RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: Color.white.opacity(0.76), location: 0.0),
                    .init(color: tint.opacity(0.18), location: 0.45),
                    .init(color: tint.opacity(0.32), location: 1.0)
                ]),
                center: UnitPoint(x: 0.33, y: 0.27),
                startRadius: 1,
                endRadius: endR
            )
        } else {
            return RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: tint.opacity(0.42), location: 0.0),
                    .init(color: tint.opacity(0.22), location: 0.60),
                    .init(color: tint.opacity(0.34), location: 1.0)
                ]),
                center: UnitPoint(x: 0.33, y: 0.27),
                startRadius: 1,
                endRadius: endR
            )
        }
    }

    @ViewBuilder
    private func bubbleLabel(_ bubble: DiskBubbleItem, tint: Color, isLight: Bool) -> some View {
        let valueColor: Color = isLight ? tint.opacity(0.95) : Color.white.opacity(0.94)
        if bubble.radius >= 66 {
            VStack(spacing: 3) {
                Image(systemName: bubble.isDirectory ? "folder.fill" : (bubble.isAggregate ? "ellipsis.circle.fill" : "doc.fill"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(tint.opacity(isLight ? 0.85 : 0.95))
                Text(bubble.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormat.storageDecimal(bubble.bytes))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                Text(String(format: "%.1f%%", bubble.share * 100))
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        (isLight ? Color.white.opacity(0.55) : Color.black.opacity(0.24)),
                        in: Capsule()
                    )
            }
        } else if bubble.radius >= 44 {
            VStack(spacing: 2) {
                Text(bubble.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormat.storageDecimal(bubble.bytes))
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
            }
        } else if bubble.radius >= 30 {
            VStack(spacing: 1) {
                Text(bubble.name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteFormat.storageDecimal(bubble.bytes))
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
            }
        } else if bubble.radius >= 21 {
            Text(ByteFormat.storageDecimal(bubble.bytes))
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
        } else {
            EmptyView()
        }
    }

    private func floatingCallout(for bubble: DiskBubbleItem, in canvasSize: CGSize) -> some View {
        let tint = bubble.isAggregate ? DiskVisualPalette.tailColor : DiskVisualPalette.color(forRank: bubble.rankIndex)
        let pct = bubble.share * 100.0
        let pctText = (pct >= 0.1 || pct == 0) ? String(format: "%.1f%%", pct) : "<0.1%"
        let placeBelow = bubble.center.y - bubble.radius < 46
        let calloutY = placeBelow
            ? min(canvasSize.height - 20, bubble.center.y + bubble.radius + 20)
            : max(20, bubble.center.y - bubble.radius - 20)
        let calloutX = min(max(106, bubble.center.x), max(106, canvasSize.width - 106))

        return HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(bubble.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(ByteFormat.storageDecimal(bubble.bytes))
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
            Text(pctText)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(TarsierPalette.hairline, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.12), radius: 8, x: 0, y: 3)
        .position(x: calloutX, y: calloutY)
    }
}

// MARK: - B. Multi-Ring Sunburst Radial Canvas (DaisyDisk-inspired)

private final class SunburstArcMemo: ObservableObject {
    private var cachedSignature: String?
    private var cachedArcs: [DiskSunburstArc] = []

    func resolve(
        signature: String,
        hierarchy: [DiskHierarchySlice],
        totalBytes: UInt64
    ) -> [DiskSunburstArc] {
        if cachedSignature == signature {
            return cachedArcs
        }
        let built = DiskSpaceLayoutEngine.buildSunburstArcs(hierarchy: hierarchy, totalBytes: totalBytes, maxDepth: 3)
        cachedSignature = signature
        cachedArcs = built
        return built
    }
}

private struct SunburstRadialCanvas: View {
    let dataSignature: String
    let currentFolderName: String
    let currentFolderPath: String
    let currentBytes: UInt64
    let canGoUp: Bool
    let hierarchy: [DiskHierarchySlice]
    let hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onGoUp: () -> Void

    @StateObject private var arcMemo = SunburstArcMemo()

    var body: some View {
        let arcs = arcMemo.resolve(
            signature: dataSignature,
            hierarchy: hierarchy,
            totalBytes: currentBytes
        )
        return GeometryReader { geo in
            SunburstRadialInteractiveLayer(
                currentFolderName: currentFolderName,
                currentFolderPath: currentFolderPath,
                currentBytes: currentBytes,
                canGoUp: canGoUp,
                hierarchy: hierarchy,
                arcs: arcs,
                canvasSize: geo.size,
                hoverModel: hoverModel,
                onNavigate: onNavigate,
                onGoUp: onGoUp
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SunburstRadialInteractiveLayer: View {
    @Environment(\.colorScheme) private var colorScheme

    let currentFolderName: String
    let currentFolderPath: String
    let currentBytes: UInt64
    let canGoUp: Bool
    let hierarchy: [DiskHierarchySlice]
    let arcs: [DiskSunburstArc]
    let canvasSize: CGSize
    @ObservedObject var hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onGoUp: () -> Void

    var body: some View {
        let side = min(canvasSize.width, canvasSize.height)
        let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
        let maxR = max(60, side * 0.44)
        let hubR = maxR * 0.35
        let ringWidth = (maxR - hubR) / 3.0
        let activeHoveredPath = hoverModel.visualHoveredPath
        let deepHoveredArc = hoverModel.deepHoveredArc

        ZStack {
            Canvas { context, _ in
                // 极淡同心辅助线
                for lvl in 1...3 {
                    let guideR = hubR + ringWidth * CGFloat(lvl)
                    var guide = Path()
                    guide.addEllipse(in: CGRect(x: center.x - guideR, y: center.y - guideR, width: guideR * 2, height: guideR * 2))
                    context.stroke(guide, with: .color(TarsierPalette.hairline.opacity(0.6)), lineWidth: 0.75)
                }

                let activeTopPath = deepHoveredArc?.topLevelPath ?? activeHoveredPath

                for arc in arcs {
                    let rIn = hubR + CGFloat(arc.depth - 1) * ringWidth + 2.5
                    let rOut = hubR + CGFloat(arc.depth) * ringWidth - 2.0
                    let gapAngle = min(0.014, (arc.endAngle - arc.startAngle) * 0.08)
                    let a0 = arc.startAngle + gapAngle * 0.5
                    let a1 = arc.endAngle - gapAngle * 0.5
                    guard a1 > a0 else { continue }

                    var path = Path()
                    path.addArc(center: center, radius: rOut, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                    path.addArc(center: center, radius: rIn, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
                    path.closeSubpath()

                    let baseColor = DiskVisualPalette.color(forRank: arc.rankIndex)
                    let baseOpacity: Double = {
                        switch arc.depth {
                        case 1: return colorScheme == .light ? 0.88 : 0.86
                        case 2: return 0.60
                        default: return 0.36
                        }
                    }()

                    let resolvedOpacity: Double
                    if let deep = deepHoveredArc {
                        if arc.id == deep.id {
                            resolvedOpacity = 1.0
                        } else if arc.topLevelPath == deep.topLevelPath {
                            resolvedOpacity = min(0.92, baseOpacity + 0.08)
                        } else {
                            resolvedOpacity = max(0.14, baseOpacity * 0.30)
                        }
                    } else if let top = activeTopPath {
                        if arc.topLevelPath == top {
                            resolvedOpacity = arc.depth == 1 ? 1.0 : min(0.88, baseOpacity + 0.14)
                        } else {
                            resolvedOpacity = max(0.14, baseOpacity * 0.30)
                        }
                    } else {
                        resolvedOpacity = baseOpacity
                    }

                    context.fill(path, with: .color(baseColor.opacity(resolvedOpacity)))
                    context.stroke(path, with: .color(TarsierPalette.cardBackground), lineWidth: 1.1)

                    // 一级大扇区直接绘制白色居中文字
                    let span = a1 - a0
                    if arc.depth == 1 && span >= 0.44 {
                        let midAngle = (a0 + a1) * 0.5
                        let labelR = (rIn + rOut) * 0.5
                        let labelPos = CGPoint(
                            x: center.x + CGFloat(cos(midAngle)) * labelR,
                            y: center.y + CGFloat(sin(midAngle)) * labelR
                        )
                        let shortName = arc.name.count > 9 ? String(arc.name.prefix(8)) + "…" : arc.name
                        let resolved = context.resolve(
                            Text(shortName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.white)
                        )
                        context.draw(resolved, at: labelPos, anchor: .center)
                    }
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    if let hit = hitTestArc(at: pt, center: center, hubR: hubR, ringWidth: ringWidth) {
                        hoverModel.setCanvasHover(path: hit.topLevelPath, deepArc: hit)
                    } else {
                        hoverModel.setCanvasHover(path: nil, deepArc: nil)
                    }
                case .ended:
                    hoverModel.setCanvasHover(path: nil, deepArc: nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let pt = value.location
                        let dist = hypot(pt.x - center.x, pt.y - center.y)
                        if dist < hubR {
                            if canGoUp { onGoUp() }
                            return
                        }
                        if let hit = hitTestArc(at: pt, center: center, hubR: hubR, ringWidth: ringWidth),
                           hit.isDirectory {
                            onNavigate(hit.path)
                        }
                    }
            )

            // 中心圆盘（显示当前目录或悬停节点信息，点击返回上级）
            sunburstCenterHub(hubR: hubR, activeHoveredPath: activeHoveredPath, deepHoveredArc: deepHoveredArc)
                .position(center)
                .allowsHitTesting(false)
        }
        .id(currentFolderPath)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .animation(.easeOut(duration: 0.20), value: currentFolderPath)
    }

    private func sunburstCenterHub(hubR: CGFloat, activeHoveredPath: String?, deepHoveredArc: DiskSunburstArc?) -> some View {
        let hoveredTop = activeHoveredPath.flatMap { path in hierarchy.first(where: { $0.summary.path == path }) }
        let title: String
        let sizeText: String
        let accent: Color
        let subtitle: String

        if let deep = deepHoveredArc {
            title = deep.name
            sizeText = ByteFormat.storageDecimal(deep.bytes)
            accent = DiskVisualPalette.color(forRank: deep.rankIndex)
            subtitle = String(format: "%.1f%%", deep.shareOfRoot * 100)
        } else if let top = hoveredTop {
            let idx = hierarchy.firstIndex(where: { $0.summary.path == top.summary.path }) ?? 0
            let pct = currentBytes > 0 ? Double(top.summary.allocatedBytes) / Double(currentBytes) * 100.0 : 0
            title = top.summary.name
            sizeText = ByteFormat.storageDecimal(top.summary.allocatedBytes)
            accent = DiskVisualPalette.color(forRank: idx)
            subtitle = String(format: "%.1f%%", pct)
        } else {
            title = currentFolderName
            sizeText = ByteFormat.storageDecimal(currentBytes)
            accent = TarsierPalette.disk
            subtitle = canGoUp ? L10n.t("← 返回上级", "← Parent") : L10n.t("\(hierarchy.count) 个主目录", "\(hierarchy.count) items")
        }

        return ZStack {
            Circle()
                .fill(TarsierPalette.cardBackground)
                .frame(width: (hubR - 2) * 2, height: (hubR - 2) * 2)
                .overlay(
                    Circle().strokeBorder(TarsierPalette.hairline, lineWidth: 1)
                )

            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(sizeText)
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: max(40, hubR * 1.56))
        }
    }

    private func hitTestArc(at point: CGPoint, center: CGPoint, hubR: CGFloat, ringWidth: CGFloat) -> DiskSunburstArc? {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let r = CGFloat(hypot(dx, dy))
        guard r >= hubR, r <= hubR + ringWidth * 3.0 else { return nil }

        let depth = Int((r - hubR) / ringWidth) + 1
        guard (1...3).contains(depth) else { return nil }

        // Normalize angle to [-pi/2, 3*pi/2) to match arc generation
        var angle = atan2(dy, dx)
        if angle < -Double.pi / 2 {
            angle += Double.pi * 2
        }

        return arcs.first { arc in
            arc.depth == depth && angle >= arc.startAngle && angle <= arc.endAngle
        }
    }
}

// MARK: - C. Nested Squarified Treemap Canvas

private final class TreemapLayoutMemo: ObservableObject {
    struct Key: Equatable {
        let dataSignature: String
        let width: Int
        let height: Int
        let otherLabel: String
    }

    private var cachedKey: Key?
    private var cachedTiles: [DiskTreemapTile] = []

    func resolve(
        key: Key,
        size: CGSize,
        children: [DiskNodeSummary],
        hierarchyByPath: [String: [DiskHierarchySlice]],
        totalBytes: UInt64
    ) -> [DiskTreemapTile] {
        if cachedKey == key {
            return cachedTiles
        }
        let entries = DiskSpaceLayoutEngine.buildCompactEntries(
            children: children,
            hierarchyByPath: hierarchyByPath,
            totalBytes: totalBytes,
            maxPrimary: 11,
            otherLabel: key.otherLabel
        )
        let built = DiskSpaceLayoutEngine.buildTreemapTiles(
            entries: entries,
            totalBytes: totalBytes,
            in: size
        )
        cachedKey = key
        cachedTiles = built
        return built
    }
}

private struct SquarifiedTreemapCanvas: View {
    let dataSignature: String
    let currentFolderPath: String
    let children: [DiskNodeSummary]
    let hierarchyByPath: [String: [DiskHierarchySlice]]
    let totalBytes: UInt64
    let hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void
    let canTrashPath: (String) -> Bool

    @StateObject private var layoutMemo = TreemapLayoutMemo()

    var body: some View {
        let otherLabel = L10n.t("其他", "Other")
        return GeometryReader { geo in
            let key = TreemapLayoutMemo.Key(
                dataSignature: dataSignature,
                width: Int(geo.size.width.rounded()),
                height: Int(geo.size.height.rounded()),
                otherLabel: otherLabel
            )
            let tiles = layoutMemo.resolve(
                key: key,
                size: geo.size,
                children: children,
                hierarchyByPath: hierarchyByPath,
                totalBytes: totalBytes
            )
            SquarifiedTreemapInteractiveLayer(
                currentFolderPath: currentFolderPath,
                tiles: tiles,
                hoverModel: hoverModel,
                onNavigate: onNavigate,
                onRevealInFinder: onRevealInFinder,
                onRequestTrash: onRequestTrash,
                canTrashPath: canTrashPath
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SquarifiedTreemapInteractiveLayer: View {
    @Environment(\.colorScheme) private var colorScheme

    let currentFolderPath: String
    let tiles: [DiskTreemapTile]
    @ObservedObject var hoverModel: DiskDrillDownHoverModel
    let onNavigate: (String) -> Void
    let onRevealInFinder: (String) -> Void
    let onRequestTrash: (String, String, UInt64) -> Void
    let canTrashPath: (String) -> Bool

    var body: some View {
        let activeHoveredPath = hoverModel.visualHoveredPath
        ZStack(alignment: .topLeading) {
            ForEach(tiles) { tile in
                treemapTileView(tile, activeHoveredPath: activeHoveredPath)
                    .offset(x: tile.rect.minX, y: tile.rect.minY)
            }
        }
        .id(currentFolderPath)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
        .animation(.easeOut(duration: 0.18), value: currentFolderPath)
    }

    @ViewBuilder
    private func treemapTileView(_ tile: DiskTreemapTile, activeHoveredPath: String?) -> some View {
        let tint = tile.isAggregate ? DiskVisualPalette.tailColor : DiskVisualPalette.color(forRank: tile.rankIndex)
        let isHovered = tile.path != nil && activeHoveredPath == tile.path
        let isDimmed = activeHoveredPath != nil && !isHovered
        let isLight = colorScheme == .light

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(isLight ? (isHovered ? 0.20 : 0.12) : (isHovered ? 0.30 : 0.19)))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            tint.opacity(isHovered ? 0.92 : (isLight ? 0.45 : 0.56)),
                            lineWidth: isHovered ? 1.8 : 1.0
                        )
                )

            // 大目录内嵌子目录透视小块
            ForEach(Array(tile.subTiles.enumerated()), id: \.element.id) { idx, sub in
                if sub.rect.width > 4 && sub.rect.height > 4 {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(tint.opacity(isLight ? (idx == 0 ? 0.18 : 0.11) : (idx == 0 ? 0.24 : 0.14)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
                            )

                        if sub.rect.width >= 58 && sub.rect.height >= 26 {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sub.name)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if sub.rect.height >= 40 {
                                    Text(ByteFormat.storageDecimal(sub.bytes))
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                    }
                    .frame(width: sub.rect.width, height: sub.rect.height)
                    .offset(x: sub.rect.minX, y: sub.rect.minY)
                    .allowsHitTesting(false)
                }
            }

            // 顶栏名称与大小
            if tile.rect.width >= 56 && tile.rect.height >= 28 {
                if tile.rect.width >= 125 {
                    HStack(spacing: 4) {
                        Text(tile.name)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(ByteFormat.storageDecimal(tile.bytes))
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(tint)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                } else {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(tile.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if tile.rect.height >= 44 {
                            Text(ByteFormat.storageDecimal(tile.bytes))
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(tint)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 6)
                }
            }
        }
        .frame(width: tile.rect.width, height: tile.rect.height)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .opacity(isDimmed ? 0.42 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isDimmed)
        .onHover { hovering in
            guard let path = tile.path else { return }
            if hovering {
                hoverModel.setCanvasHover(path: path)
            } else {
                hoverModel.clearCanvasHoverIfMatching(path: path)
            }
        }
        .onTapGesture {
            if tile.isDirectory, let path = tile.path {
                onNavigate(path)
            }
        }
        .contextMenu {
            if let path = tile.path {
                if tile.isDirectory {
                    Button {
                        onNavigate(path)
                    } label: {
                        Label(L10n.t("穿透进入目录", "Open Folder"), systemImage: "arrow.down.right.circle")
                    }
                }
                Button {
                    onRevealInFinder(path)
                } label: {
                    Label(L10n.t("在访达中显示", "Reveal in Finder"), systemImage: "folder")
                }
                Divider()
                Button(role: .destructive) {
                    onRequestTrash(tile.name, path, tile.bytes)
                } label: {
                    Label(L10n.t("移至废纸篓...", "Move to Trash..."), systemImage: "trash")
                }
                .disabled(!canTrashPath(path))
            }
        }
    }
}
