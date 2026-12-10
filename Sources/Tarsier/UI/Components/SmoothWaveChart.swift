import SwiftUI

struct SmoothWaveChart: View {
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
        return ceil(raw / 25) * 25
    }

    private func formatScale(_ val: Double) -> String {
        if unitLabel == "%" {
            return String(format: "%.0f%%", val)
        }
        if val >= 100 {
            return String(format: "%.0f %@", val, unitLabel)
        } else if val >= 10 {
            return String(format: "%.1f %@", val, unitLabel)
        } else {
            return String(format: "%.2f %@", val, unitLabel)
        }
    }

    var body: some View {
        let topMax = effectiveMax
        ZStack {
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
