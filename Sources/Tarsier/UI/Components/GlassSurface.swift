import SwiftUI
import AppKit

/// 统一清透的现代 macOS 色彩体系（浅色明亮通透、深色深邃干净，避免发闷发灰）
enum TarsierPalette {
    static let cpu = Color(red: 0.20, green: 0.48, blue: 0.96)
    static let cpuSystem = Color(red: 0.94, green: 0.54, blue: 0.16)
    static let memory = Color(red: 0.53, green: 0.35, blue: 0.93)
    static let disk = Color(red: 0.91, green: 0.50, blue: 0.15)
    static let network = Color(red: 0.11, green: 0.72, blue: 0.47)
    static let gpu = Color(red: 0.90, green: 0.28, blue: 0.52)
    static let battery = Color(red: 0.14, green: 0.74, blue: 0.44)
    static let update = Color(red: 0.96, green: 0.75, blue: 0.10)

    private static let updateTextNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.98, green: 0.80, blue: 0.24, alpha: 1.0)
            : NSColor(red: 0.68, green: 0.46, blue: 0.00, alpha: 1.0)
    }

    static let updateText = Color(nsColor: updateTextNSColor)

    static let canvasNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.082, green: 0.090, blue: 0.110, alpha: 1.0) // #15171C
            : NSColor(red: 0.973, green: 0.976, blue: 0.984, alpha: 1.0) // #F8F9FB 瓷白通透底
    }

    static let sidebarNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.098, green: 0.108, blue: 0.130, alpha: 1.0) // #191B21
            : NSColor(red: 0.949, green: 0.957, blue: 0.973, alpha: 1.0) // #F2F4F8 轻冷白侧栏
    }

    static let cardNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.122, green: 0.133, blue: 0.161, alpha: 1.0) // #1F2229
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)       // #FFFFFF 纯白卡片
    }

    static let subtleNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.048)
            : NSColor(red: 0.945, green: 0.953, blue: 0.969, alpha: 1.0) // #F1F3F7 清爽浅槽
    }

    static let controlNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.065)
            : NSColor(red: 0.933, green: 0.945, blue: 0.965, alpha: 1.0) // #EEF1F6 控件底槽
    }

    static let hoverNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.075)
            : NSColor(red: 0.914, green: 0.929, blue: 0.957, alpha: 1.0) // #E9EDF4 轻悬停
    }

    static let hairlineNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.085)
            : NSColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 0.075)
    }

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
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .shadow(color: shadowColor, radius: interactive ? 7 : 4, x: 0, y: 1.5)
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
