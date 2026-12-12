import SwiftUI

struct SmoothWaveChart: View {
    @Environment(\.colorScheme) private var colorScheme

    var axis: PerformanceAxis? = nil
    var primary: [Double?]
    var secondary: [Double?]? = nil
    var primaryColor: Color = TarsierPalette.cpu
    var secondaryColor: Color = TarsierPalette.cpuSystem
    var maxValue: Double = 100
    var showGrid: Bool = false
    var showVerticalGrid: Bool = false
    var showBorder: Bool = false
    var showScaleLabels: Bool = false
    var secondaryDashed: Bool = false
    var showEndpointDot: Bool = false
    var lineWidth: CGFloat = 1.65
    var unitLabel: String = "%"

    // 悬停交互配置（大面板图表按需开启，迷你缩略图默认关闭）
    var enableHoverTooltip: Bool = false
    var primaryLabel: String? = nil
    var secondaryLabel: String? = nil
    var valueFormatter: ((Double) -> String)? = nil

    // 长时段历史在后台按列保留极值，悬停和拖动时只绘制可见点。
    struct PreparedPlot: Sendable {
        let primary: [[Int]]
        let secondary: [[Int]]?
        let peak: Double

        init(axis: PerformanceAxis, primary: [Double?], secondary: [Double?]?, width: Int) {
            self.primary = axis.plotSegments(values: primary, width: width)
            self.secondary = secondary.map { axis.plotSegments(values: $0, width: width) }
            peak = max(primary.compactMap { $0 }.max() ?? 0, secondary?.compactMap { $0 }.max() ?? 0)
        }
    }

    var preparedPlot: PreparedPlot? = nil

    @State private var hoverLocation: CGPoint? = nil

    private var effectiveMax: Double {
        let peak = preparedPlot?.peak ?? max(primary.lazy.compactMap { $0 }.max() ?? 0,
                                             secondary?.lazy.compactMap { $0 }.max() ?? 0)
        if maxValue > 0 { return max(maxValue, peak) }
        if peak <= 0.01 { return 1.0 }
        // 动态量程向上取整到清爽刻度，避免图表上下乱跳
        let raw = peak * 1.18
        if raw < 1 { return ceil(raw * 10) / 10 }
        if raw < 10 { return ceil(raw) }
        if raw < 100 { return ceil(raw / 5) * 5 }
        if raw < 1000 { return ceil(raw / 25) * 25 }
        return ceil(raw / 250) * 250
    }

    private func formatScale(_ val: Double) -> String {
        if unitLabel == "%" {
            return String(format: "%.0f%%", val)
        }
        if unitLabel == "°C" {
            return String(format: "%.0f°C", val)
        }
        if unitLabel == "RPM" {
            return String(format: "%.0f RPM", val)
        }
        if unitLabel == "MHz" {
            return String(format: "%.0f MHz", val)
        }
        if val >= 100 {
            return String(format: "%.0f %@", val, unitLabel)
        } else if val >= 10 {
            return String(format: "%.1f %@", val, unitLabel)
        } else {
            return String(format: "%.2f %@", val, unitLabel)
        }
    }

    private func formatTooltipValue(_ val: Double) -> String {
        if let valueFormatter {
            return valueFormatter(val)
        }
        switch unitLabel {
        case "%":
            return String(format: "%.1f%%", val)
        case "°C":
            return String(format: "%.1f°C", val)
        case "RPM":
            return String(format: "%.0f RPM", val)
        case "MHz":
            return String(format: "%.0f MHz", val)
        case "IOPS":
            return String(format: "%.0f IOPS", val)
        case "W":
            return String(format: "%.1f W", val)
        case "GB":
            return String(format: "%.2f GB", val)
        case "MB/s":
            return ByteFormat.speed(max(0, val) * 1_048_576.0)
        default:
            return formatScale(val)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private func tick(_ timestamp: TimeInterval, axis: PerformanceAxis) -> String {
        let formatter = axis.duration < 120 ? Self.timeFormatter :
            (axis.duration >= 86400 && axis.range == nil ? Self.dayFormatter : Self.clockFormatter)
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private func formatTime(at index: Int) -> String {
        guard let axis else { return "" }
        let timestamp = axis.timestamps[index]
        if axis.range == nil || axis.duration >= PerformanceRange.oneHour.duration {
            return Self.timeFormatter.string(from: Date(timeIntervalSince1970: timestamp))
        }
        let secs = Int((axis.end - timestamp).rounded())
        if secs == 0 { return L10n.t("当前", "Now") }
        if secs < 60 { return L10n.t("\(secs) 秒前", "\(secs)s ago") }
        let mins = secs / 60
        let rem = secs % 60
        if rem == 0 { return L10n.t("\(mins) 分钟前", "\(mins)m ago") }
        return L10n.t("\(mins) 分 \(rem) 秒前", "\(mins)m \(rem)s ago")
    }

    private func hoverIndex(at x: CGFloat, width: CGFloat) -> Int? {
        guard width > 0, let axis else { return nil }
        return axis.chartIndex(at: x / width, width: width, primary: primary, secondary: secondary)
    }

    private func plotHeight(_ height: CGFloat) -> CGFloat {
        showScaleLabels ? max(1, height - 18) : height
    }

    private func yPosition(for val: Double, maxVal: Double, height: CGFloat) -> CGFloat {
        let padTop: CGFloat = 3
        let padBottom: CGFloat = 2
        let usableH = max(1, height - padTop - padBottom)
        let clamped = min(maxVal, max(0, val))
        let ratio = maxVal > 0 ? clamped / maxVal : 0
        return height - padBottom - CGFloat(ratio) * usableH
    }

    var body: some View {
        let topMax = effectiveMax
        let baseChart = ZStack {
            Canvas { ctx, size in
                let w = size.width
                let h = plotHeight(size.height)
                guard w > 4, h > 4 else { return }
                let plotSize = CGSize(width: w, height: h)

                // 合并所有网格线为单次 Path 绘制，保持极低渲染开销
                let cols = 6
                if showGrid || showVerticalGrid {
                    var gridPath = Path()
                    if showGrid {
                        for step in 1...3 {
                            let y = round(h * CGFloat(step) / 4.0) + 0.5
                            gridPath.move(to: CGPoint(x: 0, y: y))
                            gridPath.addLine(to: CGPoint(x: w, y: y))
                        }
                    }
                    if showVerticalGrid {
                        for step in 1..<cols {
                            let x = round(w * CGFloat(step) / CGFloat(cols)) + 0.5
                            gridPath.move(to: CGPoint(x: x, y: 0))
                            gridPath.addLine(to: CGPoint(x: x, y: h))
                        }
                    }
                    ctx.stroke(
                        gridPath,
                        with: .color(primaryColor.opacity(showBorder ? 0.11 : 0.08)),
                        style: StrokeStyle(lineWidth: 0.6)
                    )
                }

                drawSeries(
                    ctx: ctx,
                    size: plotSize,
                    data: primary,
                    prepared: preparedPlot?.primary,
                    color: primaryColor,
                    maxVal: topMax,
                    fillOpacity: showBorder ? 0.22 : 0.18,
                    dashed: false,
                    drawDot: showEndpointDot
                )
                if let secondary, !secondary.isEmpty {
                    drawSeries(
                        ctx: ctx,
                        size: plotSize,
                        data: secondary,
                        prepared: preparedPlot?.secondary,
                        color: secondaryColor,
                        maxVal: topMax,
                        fillOpacity: secondaryDashed ? 0.07 : 0.11,
                        dashed: secondaryDashed,
                        drawDot: false
                    )
                }

                if showScaleLabels, showVerticalGrid, let axis, axis.range == nil || axis.duration >= PerformanceRange.oneHour.duration {
                    let spacing = w >= 420 ? 1 : 2
                    for step in stride(from: spacing, to: cols, by: spacing) {
                        let fraction = Double(step) / Double(cols)
                        let label = Text(tick(axis.time(at: fraction), axis: axis))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundColor(.secondary)
                        ctx.draw(label, at: CGPoint(x: fraction * w, y: size.height - 4), anchor: .bottom)
                    }
                }

                // 悬停十字准线与数据高亮圆点
                if enableHoverTooltip, let loc = hoverLocation, let axis,
                   let idx = hoverIndex(at: loc.x, width: w) {
                    let snappedX = axis.fraction(at: idx) * w

                    var guide = Path()
                    guide.move(to: CGPoint(x: snappedX, y: 0))
                    guide.addLine(to: CGPoint(x: snappedX, y: h))
                    ctx.stroke(
                        guide,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.34 : 0.24)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )

                    if let value = primary[idx] {
                        let pY = yPosition(for: value, maxVal: topMax, height: h)
                        drawHoverDot(ctx: ctx, center: CGPoint(x: snappedX, y: pY), color: primaryColor)
                    }

                    if let secondary, idx < secondary.count, let value = secondary[idx] {
                        let sY = yPosition(for: value, maxVal: topMax, height: h)
                        drawHoverDot(ctx: ctx, center: CGPoint(x: snappedX, y: sY), color: secondaryColor)
                    }
                }
            }

            if showScaleLabels, let axis {
                VStack {
                    HStack {
                        Spacer()
                        Text(formatScale(topMax))
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Spacer()
                    HStack {
                        Text(axis.range?.localizedTitle ?? tick(axis.end - axis.duration, axis: axis))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(axis.range == nil ? tick(axis.end, axis: axis) : L10n.t("当前", "Now"))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .allowsHitTesting(false)
            }
        }
        .background(showBorder ? primaryColor.opacity(0.028) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: showBorder ? 8 : 0, style: .continuous))
        .overlay {
            if showBorder {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(primaryColor.opacity(0.24), lineWidth: 0.85)
            }
        }

        if enableHoverTooltip {
            baseChart
                .overlay {
                    if let loc = hoverLocation {
                        hoverTooltipOverlay(location: loc, topMax: topMax)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        hoverLocation = location
                    case .ended:
                        hoverLocation = nil
                    }
                }
        } else {
            baseChart
        }
    }

    private func hoverTooltipOverlay(location: CGPoint, topMax: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            if let axis, let idx = hoverIndex(at: location.x, width: w) {
                tooltipCard(index: idx, pVal: primary[idx], snappedX: axis.fraction(at: idx) * w,
                            width: w, height: h, topMax: topMax)
            }
        }
    }

    private func tooltipCard(index idx: Int, pVal: Double?, snappedX: CGFloat,
                             width w: CGFloat, height h: CGFloat, topMax: Double) -> some View {
        let sVal = secondary.flatMap { $0.indices.contains(idx) ? $0[idx] : nil }
        let pY = yPosition(for: pVal ?? sVal ?? 0, maxVal: topMax, height: plotHeight(h))
        let isCompact = (w < 175 || h < 76)
        let showOnLeft = snappedX > w * 0.52
        let placeAtBottom = !isCompact && pY < h * 0.44
        let gap: CGFloat = isCompact ? 5 : 9

        let tooltipCard = VStack(alignment: .leading, spacing: isCompact ? 1.5 : 3) {
            Text(formatTime(at: idx))
                .font(.system(size: isCompact ? 8.5 : 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Circle()
                    .fill(primaryColor)
                    .frame(width: isCompact ? 5 : 6, height: isCompact ? 5 : 6)
                if let primaryLabel, !primaryLabel.isEmpty, !isCompact {
                    Text(primaryLabel)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text(pVal.map(formatTooltipValue) ?? "—")
                    .font(.system(size: isCompact ? 10 : 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            if let sVal {
                HStack(spacing: 4) {
                    if secondaryDashed {
                        HStack(spacing: 1) {
                            Capsule().fill(secondaryColor).frame(width: 2.5, height: 2)
                            Capsule().fill(secondaryColor).frame(width: 2.5, height: 2)
                        }
                    } else {
                        Circle()
                            .fill(secondaryColor)
                            .frame(width: isCompact ? 5 : 6, height: isCompact ? 5 : 6)
                    }
                    if let secondaryLabel, !secondaryLabel.isEmpty, !isCompact {
                        Text(secondaryLabel)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Text(formatTooltipValue(sVal))
                        .font(.system(size: isCompact ? 10 : 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, isCompact ? 6 : 8)
        .padding(.vertical, isCompact ? 3.5 : 5.5)
        .background(
            RoundedRectangle(cornerRadius: isCompact ? 6 : 7.5, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: isCompact ? 6 : 7.5, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09),
                    lineWidth: 0.75
                )
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.10), radius: 6, x: 0, y: 2)

        let verticalAlign: VerticalAlignment = isCompact ? .center : (placeAtBottom ? .bottom : .top)
        let horizontalAlign: HorizontalAlignment = showOnLeft ? .trailing : .leading
        let topPad: CGFloat = isCompact ? 0 : (placeAtBottom ? 0 : 7)
        let bottomPad: CGFloat = isCompact ? 0 : (placeAtBottom ? 18 : 0)

        return ZStack(alignment: Alignment(horizontal: horizontalAlign, vertical: verticalAlign)) {
            Color.clear
            tooltipCard
                .padding(.top, topPad)
                .padding(.bottom, bottomPad)
                .padding(.leading, showOnLeft ? 4 : min(max(4, w - 16), snappedX + gap))
                .padding(.trailing, showOnLeft ? min(max(4, w - 16), max(4, w - snappedX + gap)) : 4)
        }
        .frame(width: w, height: h)
    }

    private func drawHoverDot(ctx: GraphicsContext, center: CGPoint, color: Color) {
        let haloRect = CGRect(x: center.x - 5.5, y: center.y - 5.5, width: 11, height: 11)
        ctx.fill(Path(ellipseIn: haloRect), with: .color(color.opacity(0.24)))
        let ringRect = CGRect(x: center.x - 3.6, y: center.y - 3.6, width: 7.2, height: 7.2)
        ctx.fill(Path(ellipseIn: ringRect), with: .color(TarsierPalette.cardBackground))
        let dotRect = CGRect(x: center.x - 2.4, y: center.y - 2.4, width: 4.8, height: 4.8)
        ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
    }

    private func drawSeries(
        ctx: GraphicsContext,
        size: CGSize,
        data: [Double?],
        prepared: [[Int]]?,
        color: Color,
        maxVal: Double,
        fillOpacity: Double,
        dashed: Bool,
        drawDot: Bool
    ) {
        guard !data.isEmpty else { return }
        let w = size.width
        let h = size.height
        let stepX = w / CGFloat(max(1, data.count - 1))
        let isDense = prepared != nil || (axis != nil && CGFloat(data.count) > w)
        let segments = prepared ?? axis?.plotSegments(values: data, width: Int(w)) ?? [Array(data.indices)]
        var linePath = Path()
        var fillPath = Path()
        var last: CGPoint?
        for indices in segments {
            var segment = Path()
            var first: CGPoint?
            var previous: CGPoint?
            for i in indices {
                guard let value = data[i] else { continue }
                let x = axis.map { $0.fraction(at: i) * w } ?? CGFloat(i) * stepX
                let point = CGPoint(x: x, y: yPosition(for: value, maxVal: maxVal, height: h))
                if let previous {
                    if isDense {
                        segment.addLine(to: point)
                    } else {
                        let mid = CGPoint(x: (previous.x + point.x) * 0.5, y: (previous.y + point.y) * 0.5)
                        segment.addQuadCurve(to: mid, control: previous)
                    }
                } else {
                    segment.move(to: point)
                    first = point
                }
                previous = point
            }
            guard let first, let previous else { continue }
            last = previous
            if indices.count == 1 {
                let dot = CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4)
                ctx.fill(Path(ellipseIn: dot), with: .color(color))
            }
            segment.addLine(to: previous)
            linePath.addPath(segment)
            if fillOpacity > 0 {
                segment.addLine(to: CGPoint(x: previous.x, y: h))
                segment.addLine(to: CGPoint(x: first.x, y: h))
                segment.closeSubpath()
                fillPath.addPath(segment)
            }
        }

        if fillOpacity > 0 {
            let gradient = Gradient(colors: [
                color.opacity(fillOpacity),
                color.opacity(0.015)
            ])
            ctx.fill(fillPath, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
        }

        let strokeStyle: StrokeStyle
        if dashed {
            strokeStyle = StrokeStyle(lineWidth: max(1.1, lineWidth - 0.35), lineCap: .round, lineJoin: .round, dash: [4, 3])
        } else {
            strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        }
        ctx.stroke(linePath, with: .color(color), style: strokeStyle)

        if drawDot, let last {
            let glowRect = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
            ctx.fill(Path(ellipseIn: glowRect), with: .color(color.opacity(0.25)))
            let dotRect = CGRect(x: last.x - 2.4, y: last.y - 2.4, width: 4.8, height: 4.8)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
        }
    }
}
