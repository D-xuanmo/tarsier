import SwiftUI

/// macOS 13 / 14+ SF Symbols 兼容映射：
/// 高版本使用 SF Symbols 5+ 规范名，macOS 13 自动回退到等价的 SF Symbols 4 符号名。
enum TarsierSymbols {
    static var automationRule: String {
        if #available(macOS 14.0, *) {
            return "bolt.badge.automatic"
        }
        return "bolt.badge.a"
    }

    static var batteryLevel: String {
        if #available(macOS 14.0, *) {
            return "battery.75percent"
        }
        return "battery.75"
    }

    static var batteryCharging: String {
        if #available(macOS 14.0, *) {
            return "battery.100percent.bolt"
        }
        return "battery.100.bolt"
    }

    static func batterySymbol(percentage: Int, isCharging: Bool) -> String {
        if isCharging {
            return batteryCharging
        }
        if #available(macOS 14.0, *) {
            switch percentage {
            case 85...: return "battery.100percent"
            case 60...: return "battery.75percent"
            case 35...: return "battery.50percent"
            case 15...: return "battery.25percent"
            default: return "battery.0percent"
            }
        }
        switch percentage {
        case 85...: return "battery.100"
        case 60...: return "battery.75"
        case 35...: return "battery.50"
        case 15...: return "battery.25"
        default: return "battery.0"
        }
    }

    static var performanceGauge: String {
        if #available(macOS 14.0, *) {
            return "gauge.with.dots.needle.67percent"
        }
        return "gauge.medium"
    }
}

extension View {
    /// 兼容 macOS 13 的值变化监听：macOS 14+ 走新版双参数 `.onChange`，macOS 13 回退单参数版本。
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}
