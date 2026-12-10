import SwiftUI

/// 方案 A · 夜巡 Night Watch —— 品牌彩色应用图标矢量组件
struct TarsierAppLogoMark: View {
    var size: CGFloat = 32
    var simplified: Bool? = nil

    private var useSimplified: Bool {
        simplified ?? (size < 26)
    }

    var body: some View {
        let cornerRadius = size * (185.0 / 824.0)
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let s = min(w, h) / 824.0
            let ox = (w - 824.0 * s) * 0.5
            let oy = (h - 824.0 * s) * 0.5

            // 将原 1024×1024 中 (100..924) 的有效图标区域映射到满幅画布
            func pt(_ x1024: CGFloat, _ y1024: CGFloat) -> CGPoint {
                CGPoint(x: ox + (x1024 - 100.0) * s, y: oy + (y1024 - 100.0) * s)
            }

            let bgRect = CGRect(x: ox, y: oy, width: 824.0 * s, height: 824.0 * s)
            let bgPath = Path(roundedRect: bgRect, cornerRadius: 185.0 * s, style: .continuous)

            // 1. 午夜蓝纵向渐变底 (#1B2340 -> #0C1122)
            let nightGradient = Gradient(colors: [
                Color(red: 27.0 / 255.0, green: 35.0 / 255.0, blue: 64.0 / 255.0),
                Color(red: 12.0 / 255.0, green: 17.0 / 255.0, blue: 34.0 / 255.0)
            ])
            ctx.fill(
                bgPath,
                with: .linearGradient(nightGradient, startPoint: CGPoint(x: bgRect.midX, y: bgRect.minY), endPoint: CGPoint(x: bgRect.midX, y: bgRect.maxY))
            )

            // 2. 双圆耳 (#232E52，小尺寸自动隐藏)
            if !useSimplified {
                let earColor = Color(red: 35.0 / 255.0, green: 46.0 / 255.0, blue: 82.0 / 255.0)
                let earR = 54.0 * s
                for ex in [CGFloat(296), CGFloat(728)] {
                    let c = pt(ex, 330)
                    let rect = CGRect(x: c.x - earR, y: c.y - earR, width: earR * 2, height: earR * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(earColor))
                }
            }

            // 3. 琥珀色大眼径向渐变 (#FFD98F -> #F2A93B @ 55% -> #C9761B)
            let irisGradient = Gradient(stops: [
                .init(color: Color(red: 255.0 / 255.0, green: 217.0 / 255.0, blue: 143.0 / 255.0), location: 0.0),
                .init(color: Color(red: 242.0 / 255.0, green: 169.0 / 255.0, blue: 59.0 / 255.0), location: 0.55),
                .init(color: Color(red: 201.0 / 255.0, green: 118.0 / 255.0, blue: 27.0 / 255.0), location: 1.0)
            ])
            let pupilColor = Color(red: 12.0 / 255.0, green: 17.0 / 255.0, blue: 34.0 / 255.0)
            let catchlightColor = Color(red: 255.0 / 255.0, green: 246.0 / 255.0, blue: 227.0 / 255.0)

            let eyeR = (useSimplified ? 158.0 : 148.0) * s
            let pupilR = (useSimplified ? 66.0 : 60.0) * s
            let catchR = (useSimplified ? 24.0 : 20.0) * s

            for ex in [CGFloat(372), CGFloat(652)] {
                let c = pt(ex, 512)
                let eyeRect = CGRect(x: c.x - eyeR, y: c.y - eyeR, width: eyeR * 2, height: eyeR * 2)
                let gradCenter = CGPoint(x: c.x, y: c.y - eyeR * 0.16)
                ctx.fill(
                    Path(ellipseIn: eyeRect),
                    with: .radialGradient(irisGradient, center: gradCenter, startRadius: 0, endRadius: eyeR * 1.44)
                )

                let pupilRect = CGRect(x: c.x - pupilR, y: c.y - pupilR, width: pupilR * 2, height: pupilR * 2)
                ctx.fill(Path(ellipseIn: pupilRect), with: .color(pupilColor))

                let hl = pt(ex - 32.0, 470)
                let hlRect = CGRect(x: hl.x - catchR, y: hl.y - catchR, width: catchR * 2, height: catchR * 2)
                ctx.fill(Path(ellipseIn: hlRect), with: .color(catchlightColor))
            }

            // 4. 鼻子/嘴部弧线 (#3A4670，小尺寸自动隐藏)
            if !useSimplified {
                var nose = Path()
                nose.move(to: pt(492, 640))
                nose.addQuadCurve(to: pt(532, 640), control: pt(512, 664))
                ctx.stroke(
                    nose,
                    with: .color(Color(red: 58.0 / 255.0, green: 70.0 / 255.0, blue: 112.0 / 255.0)),
                    style: StrokeStyle(lineWidth: max(1.0, 18.0 * s), lineCap: .round)
                )
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
        )
        .shadow(color: Color(red: 0.05, green: 0.07, blue: 0.16).opacity(0.24), radius: size * 0.12, y: size * 0.05)
    }
}

/// 方案 A 菜单栏单色极简模板图标（双环大眼 + 实心瞳孔，告警态瞳孔放大）
struct TarsierMenuBarIcon: View {
    var isAlert: Bool = false
    var color: Color = .primary

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let sx = w / 22.0
            let sy = h / 18.0
            let s = min(sx, sy)
            let ox = (w - 22.0 * s) * 0.5
            let oy = (h - 18.0 * s) * 0.5

            let ringR = 5.1 * s
            let strokeW = 1.65 * s
            let pupilR = (isAlert ? 3.05 : 2.1) * s

            for cxRaw in [CGFloat(6.2), CGFloat(15.8)] {
                let cx = ox + cxRaw * s
                let cy = oy + 9.0 * s

                let ringRect = CGRect(x: cx - ringR, y: cy - ringR, width: ringR * 2, height: ringR * 2)
                ctx.stroke(Path(ellipseIn: ringRect), with: .color(color), style: StrokeStyle(lineWidth: strokeW))

                let pupilRect = CGRect(x: cx - pupilR, y: cy - pupilR, width: pupilR * 2, height: pupilR * 2)
                ctx.fill(Path(ellipseIn: pupilRect), with: .color(color))
            }
        }
        .frame(width: 20, height: 16)
    }
}

/// 标准 GitHub Invertocat 矢量轮廓图标（16×16 归一化坐标系）
struct GitHubMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16.0
        let ox = rect.minX + (rect.width - 16.0 * s) * 0.5
        let oy = rect.minY + (rect.height - 16.0 * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()
        path.move(to: pt(8.0, 0.0))
        path.addCurve(to: pt(0.0, 8.0), control1: pt(3.58, 0.0), control2: pt(0.0, 3.58))
        path.addCurve(to: pt(5.47, 15.59), control1: pt(0.0, 11.54), control2: pt(2.29, 14.53))
        path.addCurve(to: pt(6.02, 15.21), control1: pt(5.87, 15.66), control2: pt(6.02, 15.42))
        path.addCurve(to: pt(6.01, 13.72), control1: pt(6.02, 15.02), control2: pt(6.01, 14.39))
        path.addCurve(to: pt(3.32, 12.78), control1: pt(4.00, 14.09), control2: pt(3.48, 13.23))
        path.addCurve(to: pt(2.50, 11.65), control1: pt(3.23, 12.55), control2: pt(2.84, 11.84))
        path.addCurve(to: pt(2.49, 11.12), control1: pt(2.22, 11.50), control2: pt(1.82, 11.13))
        path.addCurve(to: pt(3.72, 11.94), control1: pt(3.12, 11.11), control2: pt(3.57, 11.70))
        path.addCurve(to: pt(6.05, 12.60), control1: pt(4.44, 13.15), control2: pt(5.59, 12.81))
        path.addCurve(to: pt(6.56, 11.53), control1: pt(6.12, 12.08), control2: pt(6.33, 11.73))
        path.addCurve(to: pt(2.92, 7.58), control1: pt(4.78, 11.33), control2: pt(2.92, 10.64))
        path.addCurve(to: pt(3.74, 5.43), control1: pt(2.92, 6.71), control2: pt(3.23, 5.99))
        path.addCurve(to: pt(3.82, 3.31), control1: pt(3.66, 5.23), control2: pt(3.38, 4.41))
        path.addCurve(to: pt(6.02, 4.13), control1: pt(3.82, 3.31), control2: pt(4.49, 3.10))
        path.addCurve(to: pt(8.02, 3.86), control1: pt(6.66, 3.95), control2: pt(7.34, 3.86))
        path.addCurve(to: pt(10.02, 4.13), control1: pt(8.70, 3.86), control2: pt(9.38, 3.95))
        path.addCurve(to: pt(12.22, 3.31), control1: pt(11.55, 3.09), control2: pt(12.22, 3.31))
        path.addCurve(to: pt(12.30, 5.43), control1: pt(12.66, 4.41), control2: pt(12.38, 5.23))
        path.addCurve(to: pt(13.12, 7.58), control1: pt(12.81, 5.99), control2: pt(13.12, 6.70))
        path.addCurve(to: pt(9.47, 11.53), control1: pt(13.12, 10.65), control2: pt(11.25, 11.33))
        path.addCurve(to: pt(10.01, 13.01), control1: pt(9.76, 11.78), control2: pt(10.01, 12.26))
        path.addCurve(to: pt(10.00, 15.21), control1: pt(10.01, 14.08), control2: pt(10.00, 14.94))
        path.addCurve(to: pt(10.55, 15.59), control1: pt(10.00, 15.42), control2: pt(10.15, 15.67))
        path.addCurve(to: pt(16.0, 8.0), control1: pt(13.71, 14.53), control2: pt(16.0, 11.54))
        path.addCurve(to: pt(8.0, 0.0), control1: pt(16.0, 3.58), control2: pt(12.42, 0.0))
        path.closeSubpath()
        return path
    }
}

struct GitHubMarkIcon: View {
    var size: CGFloat = 13

    var body: some View {
        GitHubMarkShape()
            .frame(width: size, height: size)
    }
}
