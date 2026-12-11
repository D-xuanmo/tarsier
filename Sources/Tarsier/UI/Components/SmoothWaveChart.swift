import SwiftUI

struct SmoothWaveChart: View {
    @Environment(\.colorScheme) private var colorScheme

    var primary: [Double]
    var secondary: [Double]? = nil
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
    var timeWindowLabel: String? = nil

    // 悬停交互配置（大面板图表按需开启，迷你缩略图默认关闭）
    var enableHoverTooltip: Bool = false
    var primaryLabel: String? = nil
    var secondaryLabel: String? = nil
    var sampleIntervalSeconds: Double = 1.0
    var valueFormatter: ((Double) -> String)? = nil

    @State private var hoverLocation: CGPoint? = nil

    private var effectiveMax: Double {
        let peak1 = primary.max() ?? 0
        let peak2 = secondary?.max() ?? 0
        let peak = max(peak1, peak2)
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

    private func formatTimeAgo(index: Int, count: Int) -> String {
        let stepsAgo = max(0, (count - 1) - index)
        if stepsAgo == 0 {
            return L10n.t("当前", "Now")
        }
        let secs = Int(round(Double(stepsAgo) * max(0.5, sampleIntervalSeconds)))
        if secs < 60 {
            return L10n.t("\(secs) 秒前", "\(secs)s ago")
        }
        let mins = secs / 60
        let rem = secs % 60
        if rem == 0 {
            return L10n.t("\(mins) 分钟前", "\(mins)m ago")
        }
        return L10n.t("\(mins) 分 \(rem) 秒前", "\(mins)m \(rem)s ago")
    }

    private func hoverIndex(for x: CGFloat, width: CGFloat, count: Int) -> Int {
        guard count >= 2, width > 0 else { return 0 }
        let ratio = min(1.0, max(0.0, x / width))
        return min(count - 1, max(0, Int(round(ratio * Double(count - 1)))))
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
                let h = size.height
                guard w > 4, h > 4 else { return }

                // 合并所有网格线为单次 Path 绘制，保持极低渲染开销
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
                        let cols = 6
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
                    size: size,
                    data: primary,
                    color: primaryColor,
                    maxVal: topMax,
                    fillOpacity: showBorder ? 0.22 : 0.18,
                    dashed: false,
                    drawDot: showEndpointDot
                )
                if let secondary, !secondary.isEmpty {
                    drawSeries(
                        ctx: ctx,
                        size: size,
                        data: secondary,
                        color: secondaryColor,
                        maxVal: topMax,
                        fillOpacity: secondaryDashed ? 0.07 : 0.11,
                        dashed: secondaryDashed,
                        drawDot: false
                    )
                }

                // 悬停十字准线与数据高亮圆点
                if enableHoverTooltip, let loc = hoverLocation, primary.count >= 2 {
                    let idx = hoverIndex(for: loc.x, width: w, count: primary.count)
                    let stepX = w / CGFloat(primary.count - 1)
                    let snappedX = CGFloat(idx) * stepX

                    var guide = Path()
                    guide.move(to: CGPoint(x: snappedX, y: 0))
                    guide.addLine(to: CGPoint(x: snappedX, y: h))
                    ctx.stroke(
                        guide,
                        with: .color(Color.primary.opacity(colorScheme == .dark ? 0.34 : 0.24)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )

                    let pY = yPosition(for: primary[idx], maxVal: topMax, height: h)
                    drawHoverDot(ctx: ctx, center: CGPoint(x: snappedX, y: pY), color: primaryColor)

                    if let secondary, idx < secondary.count {
                        let sY = yPosition(for: secondary[idx], maxVal: topMax, height: h)
                        drawHoverDot(ctx: ctx, center: CGPoint(x: snappedX, y: sY), color: secondaryColor)
                    }
                }
            }

            if showScaleLabels {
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
                        Text(timeWindowLabel ?? L10n.t("60 秒", "60s"))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text("0")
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
                    if let loc = hoverLocation, primary.count >= 2 {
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
            let count = primary.count
            let idx = hoverIndex(for: location.x, width: w, count: count)
            let snappedX = CGFloat(idx) * (w / CGFloat(max(1, count - 1)))
            let pVal = primary[idx]
            let sVal: Double? = (secondary != nil && idx < (secondary?.count ?? 0)) ? secondary?[idx] : nil
            let pY = yPosition(for: pVal, maxVal: topMax, height: h)
            let isCompact = (w < 175 || h < 76)
            let showOnLeft = snappedX > w * 0.52
            let placeAtBottom = !isCompact && pY < h * 0.44
            let gap: CGFloat = isCompact ? 5 : 9

            let tooltipCard = VStack(alignment: .leading, spacing: isCompact ? 1.5 : 3) {
                Text(formatTimeAgo(index: idx, count: count))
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
                    Text(formatTooltipValue(pVal))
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

            ZStack(alignment: Alignment(horizontal: horizontalAlign, vertical: verticalAlign)) {
                Color.clear
                tooltipCard
                    .padding(.top, topPad)
                    .padding(.bottom, bottomPad)
                    .padding(.leading, showOnLeft ? 4 : min(max(4, w - 16), snappedX + gap))
                    .padding(.trailing, showOnLeft ? min(max(4, w - 16), max(4, w - snappedX + gap)) : 4)
            }
            .frame(width: w, height: h)
        }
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
        data: [Double],
        color: Color,
        maxVal: Double,
        fillOpacity: Double,
        dashed: Bool,
        drawDot: Bool
    ) {
        guard data.count >= 2 else { return }
        let w = size.width
        let h = size.height
        let padTop: CGFloat = 3
        let padBottom: CGFloat = 2
        let usableH = max(1, h - padTop - padBottom)
        let stepX = w / CGFloat(data.count - 1)

        var points: [CGPoint] = []
        points.reserveCapacity(data.count)
        for (i, val) in data.enumerated() {
            let clamped = min(maxVal, max(0, val))
            let ratio = maxVal > 0 ? clamped / maxVal : 0
            let x = CGFloat(i) * stepX
            let y = h - padBottom - CGFloat(ratio) * usableH
            points.append(CGPoint(x: x, y: y))
        }

        var linePath = Path()
        linePath.move(to: points[0])
        for i in 1..<points.count {
            let prev = points[i - 1]
            let cur = points[i]
            let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
            linePath.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            linePath.addLine(to: last)
        }

        if fillOpacity > 0 {
            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: w, y: h))
            fillPath.addLine(to: CGPoint(x: 0, y: h))
            fillPath.closeSubpath()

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

        if drawDot, let last = points.last {
            let glowRect = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
            ctx.fill(Path(ellipseIn: glowRect), with: .color(color.opacity(0.25)))
            let dotRect = CGRect(x: last.x - 2.4, y: last.y - 2.4, width: 4.8, height: 4.8)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(color))
        }
    }
}
