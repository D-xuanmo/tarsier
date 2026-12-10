import SwiftUI

/// 统一的胶囊分段切换控件（对齐进程页与设置页视觉规范）
struct TarsierSegmentedControl<Value: Equatable>: View {
    enum Size {
        case regular
        case compact

        var fontSize: CGFloat {
            switch self {
            case .regular: return 11.5
            case .compact: return 11
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: return 10
            case .compact: return 9
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .regular: return 5
            case .compact: return 4.5
            }
        }

        var itemCornerRadius: CGFloat {
            switch self {
            case .regular: return 6.5
            case .compact: return 6
            }
        }

        var trackCornerRadius: CGFloat {
            switch self {
            case .regular: return 8.5
            case .compact: return 8
            }
        }
    }

    enum Surface {
        case standard
        case popover
    }

    struct Option {
        let label: String
        let value: Value
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredIndex: Int? = nil

    private let options: [Option]
    private let selection: Value
    private let size: Size
    private let surface: Surface
    private let onSelect: (Value) -> Void

    init(
        items: [(label: String, value: Value)],
        selection: Value,
        size: Size = .regular,
        surface: Surface = .standard,
        onSelect: @escaping (Value) -> Void
    ) {
        self.options = items.map { Option(label: $0.label, value: $0.value) }
        self.selection = selection
        self.size = size
        self.surface = surface
        self.onSelect = onSelect
    }

    init(
        items: [(label: String, value: Value)],
        selection: Binding<Value>,
        size: Size = .regular,
        surface: Surface = .standard
    ) {
        self.init(
            items: items,
            selection: selection.wrappedValue,
            size: size,
            surface: surface,
            onSelect: { selection.wrappedValue = $0 }
        )
    }

    init(
        options: [Value],
        selection: Binding<Value>,
        title: KeyPath<Value, String>,
        size: Size = .regular,
        surface: Surface = .standard
    ) {
        self.init(
            items: options.map { ($0[keyPath: title], $0) },
            selection: selection.wrappedValue,
            size: size,
            surface: surface,
            onSelect: { selection.wrappedValue = $0 }
        )
    }

    private var trackFill: Color {
        switch surface {
        case .standard:
            return TarsierPalette.controlSurface
        case .popover:
            return Color.primary.opacity(0.06)
        }
    }

    private var activeFill: Color {
        switch surface {
        case .standard:
            return colorScheme == .dark
                ? Color.white.opacity(0.14)
                : TarsierPalette.cardBackground
        case .popover:
            return colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.white.opacity(0.90)
        }
    }

    private var hoverFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.black.opacity(0.035)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let isSelected = option.value == selection
                let isHovered = hoveredIndex == index && !isSelected

                Button {
                    onSelect(option.value)
                } label: {
                    Text(option.label)
                        .font(.system(size: size.fontSize, weight: isSelected ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, size.horizontalPadding)
                        .padding(.vertical, size.verticalPadding)
                        .background(
                            RoundedRectangle(cornerRadius: size.itemCornerRadius, style: .continuous)
                                .fill(isSelected ? activeFill : (isHovered ? hoverFill : Color.clear))
                        )
                        .shadow(
                            color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05) : .clear,
                            radius: 1.5,
                            y: 0.5
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredIndex = hovering ? index : (hoveredIndex == index ? nil : hoveredIndex)
                }
            }
        }
        .padding(2.5)
        .background(
            trackFill,
            in: RoundedRectangle(cornerRadius: size.trackCornerRadius, style: .continuous)
        )
    }
}
