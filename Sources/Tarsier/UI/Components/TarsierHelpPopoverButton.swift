import SwiftUI

/// 轻量 `?` 说明气泡按钮：平时几乎不占视觉重量，点击弹出说明气泡，悬停同步提供系统提示。
struct TarsierHelpPopoverButton: View {
    let text: String
    var iconSize: CGFloat = 11.5
    @State private var isPresented: Bool = false
    @State private var isHovered: Bool = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(isHovered || isPresented ? TarsierPalette.accent : Color.secondary.opacity(0.72))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(text)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 240, alignment: .leading)
                .padding(12)
        }
    }
}
