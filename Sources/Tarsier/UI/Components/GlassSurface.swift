import SwiftUI
import AppKit

/// 统一清透的现代 macOS 色彩体系（浅色明亮通透、深色高对比且不刺眼，避免暗底发闷看不清）
enum TarsierPalette {
    private static func adaptiveNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: adaptiveNSColor(light: light, dark: dark))
    }

    // MARK: - 语义图表与主题色（深色模式下提升明度，保证文本/图标/徽标清晰可读）

    static let cpu = adaptive(
        light: NSColor(red: 0.16, green: 0.44, blue: 0.92, alpha: 1.0),
        dark: NSColor(red: 0.45, green: 0.74, blue: 1.00, alpha: 1.0)
    )
    static let cpuSystem = adaptive(
        light: NSColor(red: 0.86, green: 0.44, blue: 0.08, alpha: 1.0),
        dark: NSColor(red: 1.00, green: 0.69, blue: 0.30, alpha: 1.0)
    )
    static let memory = adaptive(
        light: NSColor(red: 0.48, green: 0.30, blue: 0.88, alpha: 1.0),
        dark: NSColor(red: 0.76, green: 0.61, blue: 1.00, alpha: 1.0)
    )
    static let disk = adaptive(
        light: NSColor(red: 0.85, green: 0.43, blue: 0.08, alpha: 1.0),
        dark: NSColor(red: 1.00, green: 0.67, blue: 0.28, alpha: 1.0)
    )
    static let network = adaptive(
        light: NSColor(red: 0.06, green: 0.60, blue: 0.39, alpha: 1.0),
        dark: NSColor(red: 0.30, green: 0.88, blue: 0.64, alpha: 1.0)
    )
    static let gpu = adaptive(
        light: NSColor(red: 0.84, green: 0.22, blue: 0.46, alpha: 1.0),
        dark: NSColor(red: 1.00, green: 0.52, blue: 0.70, alpha: 1.0)
    )
    static let battery = adaptive(
        light: NSColor(red: 0.08, green: 0.62, blue: 0.35, alpha: 1.0),
        dark: NSColor(red: 0.34, green: 0.90, blue: 0.56, alpha: 1.0)
    )
    static let thermal = adaptive(
        light: NSColor(red: 0.04, green: 0.56, blue: 0.66, alpha: 1.0),
        dark: NSColor(red: 0.28, green: 0.84, blue: 0.92, alpha: 1.0)
    )
    static let connections = adaptive(
        light: NSColor(red: 0.09, green: 0.53, blue: 0.82, alpha: 1.0),
        dark: NSColor(red: 0.38, green: 0.82, blue: 1.00, alpha: 1.0)
    )
    static let update = adaptive(
        light: NSColor(red: 0.92, green: 0.68, blue: 0.05, alpha: 1.0),
        dark: NSColor(red: 0.98, green: 0.78, blue: 0.20, alpha: 1.0)
    )

    // MARK: - 交互与状态色（替代深色下对比度偏低的系统原生 .blue / .red / .orange / .green）

    static let accent = adaptive(
        light: NSColor(red: 0.08, green: 0.44, blue: 0.94, alpha: 1.0),
        dark: NSColor(red: 0.46, green: 0.75, blue: 1.00, alpha: 1.0)
    )
    static let danger = adaptive(
        light: NSColor(red: 0.83, green: 0.17, blue: 0.17, alpha: 1.0),
        dark: NSColor(red: 1.00, green: 0.54, blue: 0.52, alpha: 1.0)
    )
    static let warning = adaptive(
        light: NSColor(red: 0.82, green: 0.42, blue: 0.04, alpha: 1.0),
        dark: NSColor(red: 1.00, green: 0.72, blue: 0.30, alpha: 1.0)
    )
    static let success = adaptive(
        light: NSColor(red: 0.08, green: 0.60, blue: 0.34, alpha: 1.0),
        dark: NSColor(red: 0.34, green: 0.90, blue: 0.56, alpha: 1.0)
    )

    // MARK: - 实心按钮底色（搭配白色前景文字，保证浅/深色均满足高对比）

    static let accentSolid = adaptive(
        light: NSColor(red: 0.17, green: 0.46, blue: 0.93, alpha: 1.0),
        dark: NSColor(red: 0.20, green: 0.48, blue: 0.92, alpha: 1.0)
    )
    static let dangerSolid = adaptive(
        light: NSColor(red: 0.85, green: 0.20, blue: 0.20, alpha: 1.0),
        dark: NSColor(red: 0.82, green: 0.22, blue: 0.22, alpha: 1.0)
    )
    static let warningSolid = adaptive(
        light: NSColor(red: 0.82, green: 0.42, blue: 0.04, alpha: 1.0),
        dark: NSColor(red: 0.76, green: 0.42, blue: 0.04, alpha: 1.0)
    )

    // MARK: - 胶囊标签与轻底色按钮表面

    static let accentPillFill = adaptive(
        light: NSColor(red: 0.08, green: 0.44, blue: 0.94, alpha: 0.11),
        dark: NSColor(red: 0.24, green: 0.54, blue: 0.98, alpha: 0.22)
    )
    static let accentPillBorder = adaptive(
        light: NSColor(red: 0.08, green: 0.44, blue: 0.94, alpha: 0.20),
        dark: NSColor(red: 0.46, green: 0.75, blue: 1.00, alpha: 0.34)
    )
    static let dangerPillFill = adaptive(
        light: NSColor(red: 0.83, green: 0.17, blue: 0.17, alpha: 0.095),
        dark: NSColor(red: 0.92, green: 0.26, blue: 0.26, alpha: 0.22)
    )
    static let dangerPillHoverFill = adaptive(
        light: NSColor(red: 0.83, green: 0.17, blue: 0.17, alpha: 0.15),
        dark: NSColor(red: 0.92, green: 0.26, blue: 0.26, alpha: 0.32)
    )
    static let dangerPillBorder = adaptive(
        light: NSColor(red: 0.83, green: 0.17, blue: 0.17, alpha: 0.22),
        dark: NSColor(red: 1.00, green: 0.52, blue: 0.50, alpha: 0.36)
    )
    static let warningPillFill = adaptive(
        light: NSColor(red: 0.82, green: 0.42, blue: 0.04, alpha: 0.12),
        dark: NSColor(red: 0.96, green: 0.60, blue: 0.14, alpha: 0.20)
    )
    static let warningPillBorder = adaptive(
        light: NSColor(red: 0.82, green: 0.42, blue: 0.04, alpha: 0.28),
        dark: NSColor(red: 1.00, green: 0.72, blue: 0.30, alpha: 0.36)
    )

    static let updateText = adaptive(
        light: NSColor(red: 0.68, green: 0.46, blue: 0.00, alpha: 1.0),
        dark: NSColor(red: 0.98, green: 0.82, blue: 0.30, alpha: 1.0)
    )

    /// 菜单栏浮窗深色模式稳底遮罩：避免背后为浅色窗口时玻璃透色泛灰，导致彩色文字发糊
    static let popoverBackdropScrim = adaptive(
        light: NSColor.clear,
        dark: NSColor(red: 0.082, green: 0.090, blue: 0.112, alpha: 0.70)
    )

    static let canvasNSColor = adaptiveNSColor(
        light: NSColor(red: 0.973, green: 0.976, blue: 0.984, alpha: 1.0), // #F8F9FB 瓷白通透底
        dark: NSColor(red: 0.082, green: 0.090, blue: 0.110, alpha: 1.0)   // #15171C
    )

    static let sidebarNSColor = adaptiveNSColor(
        light: NSColor(red: 0.949, green: 0.957, blue: 0.973, alpha: 1.0), // #F2F4F8 轻冷白侧栏
        dark: NSColor(red: 0.098, green: 0.108, blue: 0.130, alpha: 1.0)   // #191B21
    )

    static let cardNSColor = adaptiveNSColor(
        light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),       // #FFFFFF 纯白卡片
        dark: NSColor(red: 0.122, green: 0.133, blue: 0.161, alpha: 1.0)   // #1F2229
    )

    static let subtleNSColor = adaptiveNSColor(
        light: NSColor(red: 0.945, green: 0.953, blue: 0.969, alpha: 1.0), // #F1F3F7 清爽浅槽
        dark: NSColor(white: 1.0, alpha: 0.048)
    )

    static let controlNSColor = adaptiveNSColor(
        light: NSColor(red: 0.933, green: 0.945, blue: 0.965, alpha: 1.0), // #EEF1F6 控件底槽
        dark: NSColor(white: 1.0, alpha: 0.065)
    )

    static let hoverNSColor = adaptiveNSColor(
        light: NSColor(red: 0.914, green: 0.929, blue: 0.957, alpha: 1.0), // #E9EDF4 轻悬停
        dark: NSColor(white: 1.0, alpha: 0.075)
    )

    static let hairlineNSColor = adaptiveNSColor(
        light: NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.075),
        dark: NSColor(white: 1.0, alpha: 0.085)
    )

    static let canvasBackground = Color(nsColor: canvasNSColor)
    static let sidebarBackground = Color(nsColor: sidebarNSColor)
    static let cardBackground = Color(nsColor: cardNSColor)
    static let subtleSurface = Color(nsColor: subtleNSColor)
    static let controlSurface = Color(nsColor: controlNSColor)
    static let hoverSurface = Color(nsColor: hoverNSColor)
    static let hairline = Color(nsColor: hairlineNSColor)
}

/// 原生浮窗背后透视玻璃底板（菜单栏浮窗使用）
struct NativeWindowGlassBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat = 16
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            return glass
        }
        #endif
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let vev = nsView as? NSVisualEffectView {
            vev.material = material
        }
    }
}

/// 左侧侧边栏清透底板（浅色清爽冷白、深色深邃通透，彻底消除发灰发暗）
struct SidebarVisualEffectBackdrop: View {
    var body: some View {
        TarsierPalette.sidebarBackground
    }
}

/// 精致的现代卡片表面（纯白/深邃卡片 + 极细冷灰边框 + 柔光投影）
struct ElevatedCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 12
    var interactive: Bool = false

    func body(content: Content) -> some View {
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.085)
            : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.07)
        let shadowColor: Color = colorScheme == .dark
            ? Color.black.opacity(0.24)
            : Color(red: 0.06, green: 0.12, blue: 0.24).opacity(interactive ? 0.055 : 0.032)

        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(TarsierPalette.cardBackground)
                    .shadow(color: shadowColor, radius: interactive ? 7 : 4, x: 0, y: 1.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
    }
}

/// 浮动提示（Toast）玻璃胶囊修饰符
struct FloatingToastModifier: ViewModifier {
    var cornerRadius: CGFloat = 10

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallbackToast(content)
        }
        #else
        fallbackToast(content)
        #endif
    }

    private func fallbackToast(_ content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func tarsierGlassCard(cornerRadius: CGFloat = 12, interactive: Bool = false) -> some View {
        modifier(ElevatedCardModifier(cornerRadius: cornerRadius, interactive: interactive))
    }

    func tarsierToastSurface(cornerRadius: CGFloat = 10) -> some View {
        modifier(FloatingToastModifier(cornerRadius: cornerRadius))
    }
}
