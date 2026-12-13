import Foundation
import Combine
import ServiceManagement
import AppKit

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    @MainActor
    var localizedTitle: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .light: return L10n.t("浅色", "Light")
        case .dark: return L10n.t("深色", "Dark")
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: "mb_icon") } }
    @Published var animateMenuBarIcon: Bool { didSet { defaults.set(animateMenuBarIcon, forKey: "mb_icon_anim") } }
    @Published var showMenuBarCPU: Bool { didSet { defaults.set(showMenuBarCPU, forKey: "mb_cpu") } }
    @Published var showMenuBarTemp: Bool { didSet { defaults.set(showMenuBarTemp, forKey: "mb_temp") } }
    @Published var showMenuBarSparkline: Bool { didSet { defaults.set(showMenuBarSparkline, forKey: "mb_spark") } }
    @Published var showMenuBarMemory: Bool { didSet { defaults.set(showMenuBarMemory, forKey: "mb_mem") } }
    @Published var showMenuBarNetwork: Bool { didSet { defaults.set(showMenuBarNetwork, forKey: "mb_net") } }
    @Published var showMenuBarBattery: Bool { didSet { defaults.set(showMenuBarBattery, forKey: "mb_bat") } }
    @Published var showMenuBarPower: Bool { didSet { defaults.set(showMenuBarPower, forKey: "mb_power") } }
    @Published var showMenuBarFan: Bool { didSet { defaults.set(showMenuBarFan, forKey: "mb_fan") } }

    @Published var appearanceMode: AppAppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: "appearance_mode")
            applyAppearance()
        }
    }

    @Published var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "app_language")
        }
    }

    var resolvedLanguage: ResolvedLanguage {
        language.resolved
    }

    var locale: Locale {
        resolvedLanguage.locale
    }

    @Published var refreshInterval: Double { didSet { defaults.set(refreshInterval, forKey: "refresh_interval") } }
    @Published var historyRetentionDays: Int { didSet { defaults.set(historyRetentionDays, forKey: "history_days") } }
    @Published var hideDockWhenMainWindowClosed: Bool { didSet { defaults.set(hideDockWhenMainWindowClosed, forKey: "hide_dock") } }
    @Published var autoCheckUpdates: Bool { didSet { defaults.set(autoCheckUpdates, forKey: "auto_check_updates") } }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launch_at_login")
            applyLaunchAtLogin()
        }
    }

    @Published var automationRules: [AutomationRule] {
        didSet { saveRules() }
    }

    private init() {
        self.showMenuBarIcon = defaults.object(forKey: "mb_icon") as? Bool ?? true
        self.animateMenuBarIcon = defaults.object(forKey: "mb_icon_anim") as? Bool ?? true
        self.showMenuBarCPU = defaults.object(forKey: "mb_cpu") as? Bool ?? true
        self.showMenuBarTemp = defaults.object(forKey: "mb_temp") as? Bool ?? true
        self.showMenuBarSparkline = defaults.object(forKey: "mb_spark") as? Bool ?? true
        self.showMenuBarMemory = defaults.object(forKey: "mb_mem") as? Bool ?? true
        self.showMenuBarNetwork = defaults.object(forKey: "mb_net") as? Bool ?? true
        self.showMenuBarBattery = defaults.object(forKey: "mb_bat") as? Bool ?? false
        self.showMenuBarPower = defaults.object(forKey: "mb_power") as? Bool ?? false
        self.showMenuBarFan = defaults.object(forKey: "mb_fan") as? Bool ?? true
        if let rawAppearance = defaults.string(forKey: "appearance_mode"),
           let mode = AppAppearanceMode(rawValue: rawAppearance) {
            self.appearanceMode = mode
        } else {
            self.appearanceMode = .system
        }
        if let rawLang = defaults.string(forKey: "app_language"),
           let lang = AppLanguage(rawValue: rawLang) {
            self.language = lang
        } else {
            self.language = .system
        }
        self.refreshInterval = defaults.object(forKey: "refresh_interval") as? Double ?? 1.0
        self.historyRetentionDays = defaults.object(forKey: "history_days") as? Int ?? 7
        self.hideDockWhenMainWindowClosed = defaults.object(forKey: "hide_dock") as? Bool ?? true
        self.autoCheckUpdates = defaults.object(forKey: "auto_check_updates") as? Bool ?? true
        self.launchAtLogin = defaults.object(forKey: "launch_at_login") as? Bool ?? false

        if let data = defaults.data(forKey: "automation_rules"),
           let decoded = try? JSONDecoder().decode([AutomationRule].self, from: data) {
            self.automationRules = decoded
        } else {
            self.automationRules = [
                AutomationRule(matchPattern: "swift-frontend", action: .efficiencyMode, isEnabled: false),
                AutomationRule(matchPattern: "mds_stores", action: .lowPriority, isEnabled: false)
            ]
        }
    }

    func hasVisibleMenuBarMetric(hasTemperature: Bool, hasBattery: Bool, hasFans: Bool = false, hasPower: Bool = false) -> Bool {
        showMenuBarSparkline
            || showMenuBarCPU
            || (showMenuBarTemp && hasTemperature)
            || showMenuBarMemory
            || showMenuBarNetwork
            || (showMenuBarBattery && hasBattery)
            || (showMenuBarPower && hasPower)
            || (showMenuBarFan && hasFans)
    }

    func effectiveShowMenuBarIcon(hasTemperature: Bool, hasBattery: Bool, hasFans: Bool = false, hasPower: Bool = false) -> Bool {
        showMenuBarIcon || !hasVisibleMenuBarMetric(hasTemperature: hasTemperature, hasBattery: hasBattery, hasFans: hasFans, hasPower: hasPower)
    }

    func visibleMenuBarItemCount(hasTemperature: Bool, hasBattery: Bool, hasFans: Bool = false, hasPower: Bool = false) -> Int {
        var count = 0
        if showMenuBarIcon { count += 1 }
        if showMenuBarSparkline { count += 1 }
        if showMenuBarCPU { count += 1 }
        if showMenuBarTemp && hasTemperature { count += 1 }
        if showMenuBarMemory { count += 1 }
        if showMenuBarNetwork { count += 1 }
        if showMenuBarBattery && hasBattery { count += 1 }
        if showMenuBarPower && hasPower { count += 1 }
        if showMenuBarFan && hasFans { count += 1 }
        return count
    }

    static let appearanceDidChangeNotification = Notification.Name("TarsierAppearanceDidChange")

    /// 解析当前生效的 NSAppearance（供 NSPopover 等不会自动继承 NSApp.appearance 的浮窗同步外观）
    var resolvedNSAppearance: NSAppearance {
        let app = NSApp ?? NSApplication.shared
        switch appearanceMode {
        case .system:
            let matched = app.effectiveAppearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua
            ]) ?? .aqua
            return NSAppearance(named: matched) ?? app.effectiveAppearance
        case .light:
            return NSAppearance(named: .aqua) ?? app.effectiveAppearance
        case .dark:
            return NSAppearance(named: .darkAqua) ?? app.effectiveAppearance
        }
    }

    func applyAppearance() {
        let app = NSApp ?? NSApplication.shared
        switch appearanceMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
        NotificationCenter.default.post(name: Self.appearanceDidChangeNotification, object: self)
    }

    private func saveRules() {
        if let data = try? JSONEncoder().encode(automationRules) {
            defaults.set(data, forKey: "automation_rules")
        }
    }

    private func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // 在未签名或非 /Applications 路径开发运行时可能抛出，安全忽略
        }
    }
}
