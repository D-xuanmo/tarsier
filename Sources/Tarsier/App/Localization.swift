import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var resolved: ResolvedLanguage {
        switch self {
        case .system:
            return Self.resolveSystemLanguage()
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        }
    }

    @MainActor
    var optionLabel: String {
        switch self {
        case .system:
            return L10n.t("跟随系统", "System")
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }

    static func resolveSystemLanguage() -> ResolvedLanguage {
        for lang in Locale.preferredLanguages {
            let lower = lang.lowercased()
            if lower.hasPrefix("zh") {
                return .zhHans
            }
            if lower.hasPrefix("en") {
                return .en
            }
        }
        return .en
    }
}

enum ResolvedLanguage: String, Equatable, Sendable {
    case zhHans = "zh-Hans"
    case en = "en"

    var locale: Locale {
        switch self {
        case .zhHans: return Locale(identifier: "zh_Hans_CN")
        case .en: return Locale(identifier: "en_US")
        }
    }
}

/// 轻量强类型本地化工具：在 @MainActor 上直接读取 AppSettings.shared.language，
/// 配合 SwiftUI @Observable 实现零重启即时切换中英文。
enum L10n {
    @MainActor
    static var current: ResolvedLanguage {
        AppSettings.shared.resolvedLanguage
    }

    @MainActor
    static var isEnglish: Bool {
        current == .en
    }

    @MainActor
    static func t(_ zh: String, _ en: String) -> String {
        current == .en ? en : zh
    }

    @MainActor
    static func format(_ zhFormat: String, _ enFormat: String, _ args: CVarArg...) -> String {
        let fmt = current == .en ? enFormat : zhFormat
        return String(format: fmt, locale: current.locale, arguments: args)
    }

    @MainActor
    static func friendlyInterfaceName(_ name: String) -> String {
        switch name {
        case "en0": return "Wi-Fi (en0)"
        case "en1": return "Ethernet / TB (en1)"
        default:
            if name.hasPrefix("utun") { return "VPN (\(name))" }
            if name.hasPrefix("bridge") {
                return t("桥接 (\(name))", "Bridge (\(name))")
            }
            return name
        }
    }
}
