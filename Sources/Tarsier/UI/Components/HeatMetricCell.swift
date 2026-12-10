import SwiftUI

struct HeatMetricCell: View {
    let text: String
    let ratio: Double
    let tint: Color
    var highlightText: Bool = false

    var body: some View {
        let clamped = min(1, max(0, ratio))
        Text(text)
            .font(.system(size: 11.5, weight: highlightText ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(highlightText ? tint : .primary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: 22)
            .background {
                if clamped > 0.015 {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tint.opacity(highlightText ? 0.16 : 0.10))
                        .scaleEffect(x: max(0.05, clamped), y: 1, anchor: .trailing)
                }
            }
    }
}
