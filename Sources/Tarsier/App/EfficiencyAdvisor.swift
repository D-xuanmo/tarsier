import AppKit
import IOKit.pwr_mgt
import UserNotifications

@MainActor
final class EfficiencyAdvisor: NSObject, ObservableObject {
    @Published var enabled = UserDefaults.standard.object(forKey: "efficiencySuggestions") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "efficiencySuggestions")
            if !enabled { reset() }
        }
    }
    @Published private(set) var suggestions: [EfficiencySuggestion] = []
    @Published private(set) var muted = Set(UserDefaults.standard.stringArray(forKey: "efficiencyMutedApps") ?? []) {
        didSet { UserDefaults.standard.set(Array(muted), forKey: "efficiencyMutedApps") }
    }
    @Published private(set) var banners = UserDefaults.standard.bool(forKey: "efficiencyBanners") {
        didSet { UserDefaults.standard.set(banners, forKey: "efficiencyBanners") }
    }
    @Published private(set) var message: String?
    @Published private(set) var requesting = false
    private var tracker = EfficiencyTracker()
    private var ignored: Set<String> = []
    private var applied: [Int32: ProcessItem] = [:]
    private var requested: (item: EfficiencySuggestion, after: TimeInterval)?
    private var pressureEnded: TimeInterval?
    private var lastSample: TimeInterval = 0
    private var center: UNUserNotificationCenter?
    private var delivered: Set<String> = []
    private static let notificationID = "efficiency.suggestions"
    private static let category = "efficiency.single"

    var showPopover: (() -> Void)?
    var refresh: (() -> Void)?
    var feedback: ((String) -> Void)?

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        // UNUserNotificationCenter requires an application bundle. Never prompt at launch.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        withdraw()
        if banners {
            configureActions()
            Task { _ = await verifyAuthorization(center) }
        }
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        reset()
        center?.delegate = nil
    }

    @objc private func sleeping() { reset() }

    @objc private func activated(_ event: Notification) {
        guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let path = app.bundleURL?.path
        tracker.activated(pid: app.processIdentifier, path: path)
        func matches(_ p: ProcessItem) -> Bool { p.pid == app.processIdentifier || p.suggestionKey == path }
        let active = applied.values.filter(matches)
        for p in active { restore(p) }
        if suggestions.contains(where: { matches($0.process) }) {
            replace(suggestions.filter { !matches($0.process) })
        }
    }

    private func reset() {
        tracker = EfficiencyTracker()
        pressureEnded = nil
        requested = nil
        ignored.removeAll()
        replace([])
        for item in Array(applied.values) { restore(item) }
    }

    private func restore(_ item: ProcessItem) {
        applied.removeValue(forKey: item.pid)
        guard let flags = ProcessCollector.backgroundFlags(for: item),
              flags & UInt32(PROC_FLAG_EXT_DARWINBG) != 0 else { return }
        if !ProcessCollector.setEfficiencyMode(for: item, enabled: false) {
            let failure = L10n.t("恢复 \(item.name) 默认调度失败", "Could not restore scheduling for \(item.name)")
            message = failure
            feedback?(failure)
        }
    }

    func manualChange(_ item: ProcessItem) {
        applied.removeValue(forKey: item.pid)
        ignore(item.suggestionKey)
    }

    func update(processes: [ProcessItem], cpu: CPUMetrics, battery: BatteryMetrics, thermal: ThermalMetrics,
                sampledAt now: TimeInterval, popoverOpen: Bool) {
        guard enabled else { return }
        if let requested, now < requested.after { return }
        guard now - lastSample >= 3 || now < lastSample || requested != nil else { return }
        lastSample = now
        guard cpu.performanceCoreCount > 0, cpu.efficiencyCoreCount > 0,
              let front = NSWorkspace.shared.frontmostApplication else { reset(); return }
        let pressure = cpu.totalUsage >= 60 || thermal.thermalPressure != .nominal ||
            (battery.isPresent && !battery.isPluggedIn && !battery.isCharging)
        let candidates = tracker.sample(processes, at: now, frontPID: front.processIdentifier,
                                        frontPath: front.bundleURL?.path, pressure: pressure)
        // 忽略保持到本次负载结束，短暂的整机压力变化不应重新弹出。
        if pressure { ignored.formIntersection(Set(candidates.map(\.key))) }
        pressureEnded = pressure ? nil : (pressureEnded ?? now)
        let previous = Set(suggestions.map(\.key))
        var seen = muted.union(ignored).union(applied.values.map(\.suggestionKey))
        var next: [EfficiencySuggestion] = []
        if !candidates.isEmpty {
            let protected = Self.protectedApps(processes)
            if protected == nil {
                message = L10n.t("无法检查电源断言，已暂停本次建议", "Suggestions paused because power assertions are unavailable.")
            }
            for item in candidates where !seen.contains(item.key) && protected?.contains(item.key) == false {
                guard ProcessCollector.backgroundFlags(for: item.process) == 0 else { continue }
                next.append(item)
                seen.insert(item.key)
            }
        }
        for p in Array(applied.values) {
            guard let live = processes.first(where: { $0.pid == p.pid }), live.startTimeKey == p.startTimeKey else {
                applied.removeValue(forKey: p.pid)
                continue
            }
            if let pressureEnded, now - pressureEnded >= 60 {
                restore(p)
            } else if live.suggestionKey == front.bundleURL?.path || live.pid == front.processIdentifier {
                restore(p)
            }
        }
        replace(next)
        if let request = requested?.item {
            requested = nil
            guard let current = next.first(where: { $0.id == request.id && $0.key == request.key }) else {
                feedback?(L10n.t("建议已失效，未调整进程", "Suggestion expired. No changes made."))
                return
            }
            let p = current.process
            if ProcessCollector.setEfficiencyMode(for: p, enabled: true) {
                applied[p.pid] = p
                ignore(current.key)
                feedback?(L10n.t("\(p.name) 已开启能效模式", "Enabled Efficiency Mode for \(p.name)"))
            } else {
                let failure = L10n.t("无法调整 \(p.name) 的调度", "Could not change scheduling for \(p.name)")
                message = failure
                feedback?(failure)
            }
            return
        }
        if banners, !popoverOpen, next.contains(where: { !previous.contains($0.key) }) { notifyIfNeeded() }
    }

    // 排除持有电源断言的任务（例如正在播放、录制或通话）及其所属应用和子进程。
    private static func protectedApps(_ processes: [ProcessItem]) -> Set<String>? {
        var value: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&value) == kIOReturnSuccess, let value else { return nil }
        let owners = value.takeRetainedValue() as NSDictionary
        let roots = Set(owners.allKeys.compactMap { ($0 as? NSNumber)?.int32Value }.filter { $0 > 1 })
        let protected = EfficiencyTracker.excluded(processes: processes, roots: roots)
        return Set(processes.compactMap { protected.contains($0.pid) ? $0.suggestionKey : nil })
    }

    func accept(_ item: EfficiencySuggestion) {
        guard enabled, requested == nil, suggestions.contains(where: { $0.id == item.id }) else { return }
        requested = (item, Date().timeIntervalSinceReferenceDate)
        refresh?()
    }

    func ignore(_ key: String, permanently: Bool = false) {
        if requested?.item.key == key { requested = nil }
        if permanently { muted.insert(key) }
        ignored.insert(key)
        replace(suggestions.filter { $0.key != key })
    }

    func unmute(_ key: String) {
        muted.remove(key)
        ignored.remove(key)
    }

    private func replace(_ items: [EfficiencySuggestion]) {
        if !delivered.isEmpty && Set(items.map(\.id)) != delivered { withdraw() }
        guard !suggestions.isEmpty || !items.isEmpty else { return }
        suggestions = items
    }
}

extension EfficiencyAdvisor: UNUserNotificationCenterDelegate {
    private func configureActions() {
        let actions = [
            UNNotificationAction(identifier: "enable", title: L10n.t("开启能效模式", "Enable Efficiency Mode")),
            UNNotificationAction(identifier: "ignore", title: L10n.t("忽略本次", "Ignore Once")),
            UNNotificationAction(identifier: "mute", title: L10n.t("不再提醒此应用", "Mute This App"))
        ]
        center?.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: actions,
                                                                    intentIdentifiers: [], options: [])])
    }

    func setBanners(_ on: Bool) {
        message = nil
        guard on else { banners = false; withdraw(); return }
        guard let center else {
            message = L10n.t("请从 Tarsier.app 开启通知", "Enable notifications from Tarsier.app")
            return
        }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let allowed = try await center.requestAuthorization(options: [.alert])
                guard enabled else { return }
                banners = allowed
                if allowed { configureActions() }
                else { message = L10n.t("通知未获授权，可在系统设置中允许", "Allow notifications in System Settings") }
            } catch { message = error.localizedDescription }
        }
    }

    private func withdraw() {
        delivered.removeAll()
        center?.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center?.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }

    private func verifyAuthorization(_ center: UNUserNotificationCenter) async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        guard banners else { return false }
        guard status == .authorized || status == .provisional else {
            banners = false
            withdraw()
            message = L10n.t("通知未获授权，可在系统设置中允许", "Allow notifications in System Settings")
            return false
        }
        return true
    }

    static func notification(for suggestions: [EfficiencySuggestion], lastSent: TimeInterval,
                             now: TimeInterval) -> UNMutableNotificationContent? {
        guard let first = suggestions.first, now - lastSent >= 1800 else { return nil }
        let content = UNMutableNotificationContent()
        content.title = L10n.t("能效建议", "Efficiency Suggestion")
        content.sound = nil
        if suggestions.count == 1 {
            content.categoryIdentifier = Self.category
            content.body = "\(first.name) · \(first.detail)"
            content.userInfo = ["target": first.id]
        } else {
            let count = suggestions.count
            content.body = L10n.t("\(count) 个后台应用持续占用性能核，点击查看", "\(count) background apps are using performance cores. Click to review.")
        }
        return content
    }

    private func notifyIfNeeded() {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        guard let center, delivered.isEmpty,
              let content = Self.notification(for: suggestions, lastSent: defaults.double(forKey: "efficiencyLastBanner"), now: now)
        else { return }
        delivered = Set(suggestions.map(\.id))
        let ids = delivered
        let request = UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil)
        Task {
            guard await verifyAuthorization(center), delivered == ids, enabled else { return }
            do {
                try await center.add(request)
                defaults.set(now, forKey: "efficiencyLastBanner")
                if delivered != ids { withdraw() }
            } catch {
                delivered.removeAll()
                message = error.localizedDescription
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let target = response.notification.request.content.userInfo["target"] as? String
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completionHandler() }
            guard self.enabled, self.banners, !self.delivered.isEmpty else { return }
            if action == UNNotificationDefaultActionIdentifier { self.showPopover?(); return }
            guard let target, self.delivered.contains(target),
                  let item = self.suggestions.first(where: { $0.id == target }) else { return }
            switch action {
            case "enable": self.accept(item)
            case "ignore": self.ignore(item.key)
            case "mute": self.ignore(item.key, permanently: true)
            default: break
            }
        }
    }
}
