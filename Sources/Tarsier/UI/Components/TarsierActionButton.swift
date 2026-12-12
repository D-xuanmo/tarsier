import SwiftUI

/// 统一的现代化操作按钮（对齐进程详情与设置页的清透圆角规范，替代生硬的系统原生按钮）
struct TarsierActionButton: View {
    enum Variant {
        case primary(accent: Color = TarsierPalette.accentSolid)
        case secondary
        case destructive
        case destructiveProminent
    }

    enum Size {
        case regular
        case compact

        var fontSize: CGFloat {
            switch self {
            case .regular: return 12
            case .compact: return 11
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .regular: return 11
            case .compact: return 10
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: return 12
            case .compact: return 9
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .regular: return 6
            case .compact: return 4.5
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .regular: return 8
            case .compact: return 7
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered: Bool = false

    private let title: String
    private let systemImage: String?
    private let variant: Variant
    private let size: Size
    private let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        variant: Variant = .secondary,
        size: Size = .regular,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.size = size
        self.action = action
    }

    private var effectiveHover: Bool {
        isHovered && isEnabled
    }

    private var foregroundColor: Color {
        if !isEnabled {
            return .primary.opacity(0.85)
        }
        switch variant {
        case .primary, .destructiveProminent:
            return .white
        case .secondary:
            return .primary.opacity(effectiveHover ? 0.96 : 0.84)
        case .destructive:
            return TarsierPalette.danger
        }
    }

    private var backgroundColor: Color {
        if !isEnabled {
            return TarsierPalette.controlSurface
        }
        switch variant {
        case .primary(let accent):
            return accent.opacity(effectiveHover ? 0.88 : 1.0)
        case .destructiveProminent:
            return TarsierPalette.dangerSolid.opacity(effectiveHover ? 0.88 : 1.0)
        case .secondary:
            return effectiveHover ? TarsierPalette.hoverSurface : TarsierPalette.subtleSurface
        case .destructive:
            return effectiveHover ? TarsierPalette.dangerPillHoverFill : TarsierPalette.dangerPillFill
        }
    }

    private var borderColor: Color {
        if !isEnabled {
            return TarsierPalette.hairline
        }
        switch variant {
        case .primary(let accent):
            return accent.opacity(colorScheme == .dark ? 0.35 : 0.18)
        case .destructiveProminent:
            return TarsierPalette.dangerSolid.opacity(0.28)
        case .secondary:
            return TarsierPalette.hairline
        case .destructive:
            return TarsierPalette.dangerPillBorder
        }
    }

    private var shadowColor: Color {
        guard isEnabled else { return .clear }
        switch variant {
        case .primary(let accent):
            return accent.opacity(colorScheme == .dark ? 0.28 : 0.22)
        case .destructiveProminent:
            return TarsierPalette.dangerSolid.opacity(0.22)
        case .secondary, .destructive:
            return .clear
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size.iconSize, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: size.fontSize, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .background(
                backgroundColor,
                in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .shadow(color: shadowColor, radius: 4, y: 1.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// 统一的轻量图标按钮（如列表删除/操作图标，带悬停柔和底色）
struct TarsierIconButton: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    private var isHovered: Bool { hovering && isEnabled }

    private let systemImage: String
    private let destructive: Bool
    private let size: CGFloat
    private let action: () -> Void

    init(
        systemImage: String,
        destructive: Bool = false,
        size: CGFloat = 28,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.destructive = destructive
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    destructive
                        ? (isHovered ? TarsierPalette.danger : Color.secondary)
                        : (isHovered ? Color.primary : Color.secondary)
                )
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isHovered
                                ? (destructive ? TarsierPalette.dangerPillFill : TarsierPalette.hoverSurface)
                                : TarsierPalette.subtleSurface.opacity(0.75)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isHovered && destructive ? TarsierPalette.dangerPillBorder : TarsierPalette.hairline,
                            lineWidth: 0.75
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
    }
}
