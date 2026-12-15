import AppKit
import Foundation
import IOKit.ps
import TarsierFanCore

// MARK: - Charge Limit Models & Pure State Machine

enum ChargeLimitPreset: Int, CaseIterable, Identifiable, Sendable {
    case p60 = 60
    case p70 = 70
    case p80 = 80
    case p90 = 90

    var id: Int { rawValue }

    var label: String { "\(rawValue)%" }
}

enum ChargeLimitHysteresis: Int, CaseIterable, Identifiable, Sendable {
    case five = 5
    case ten = 10
    case fifteen = 15

    var id: Int { rawValue }

    @MainActor
    var localizedTitle: String {
        L10n.t("低 \(rawValue)% 复充", "-\(rawValue)%")
    }
}

struct ChargeLimitConfig: Sendable, Equatable {
    var isEnabled: Bool = false
    var limitPercent: Int = 80
    var hysteresisPercent: Int = 5
    var isTopUpActive: Bool = false
    var thermalPauseEnabled: Bool = false
    var thermalPauseThresholdC: Double = 40.0
    var restoreOnQuit: Bool = true

    var clampedLimitPercent: Int {
        min(95, max(50, limitPercent))
    }

    var resumePercent: Int {
        max(20, clampedLimitPercent - max(3, min(20, hysteresisPercent)))
    }

    var thermalResumeTempC: Double {
        max(30.0, thermalPauseThresholdC - 4.0)
    }
}

struct ChargeLimitBatteryObservation: Sendable, Equatable {
    var isPresent: Bool
    var percentage: Int
    var isPluggedIn: Bool
    var isCharging: Bool
    var temperatureC: Double?

    init(
        isPresent: Bool,
        percentage: Int,
        isPluggedIn: Bool,
        isCharging: Bool,
        temperatureC: Double? = nil
    ) {
        self.isPresent = isPresent
        self.percentage = percentage
        self.isPluggedIn = isPluggedIn
        self.isCharging = isCharging
        self.temperatureC = temperatureC
    }

    init(metrics: BatteryMetrics) {
        self.isPresent = metrics.isPresent
        self.percentage = metrics.percentage
        self.isPluggedIn = metrics.isPluggedIn
        self.isCharging = metrics.isCharging
        self.temperatureC = metrics.temperatureC
    }
}

enum ChargeLimitPhase: Sendable, Equatable {
    case disabled
    case unsupported
    case onBattery
    case chargingToLimit(target: Int)
    case holdingAtLimit(target: Int)
    case topUpToFull
    case thermalPaused(tempC: Double, resumeC: Double)

    @MainActor
    var localizedBadgeText: String {
        switch self {
        case .disabled:
            return L10n.t("未启用", "Off")
        case .unsupported:
            return L10n.t("暂不支持", "Unsupported")
        case .onBattery:
            return L10n.t("电池供电 · 待插电", "On Battery")
        case .chargingToLimit(let target):
            return L10n.t("充电中 · 上限 \(target)%", "Charging · Limit \(target)%")
        case .holdingAtLimit(let target):
            return L10n.t("已限 \(target)% · 电源直通", "Capped \(target)% · AC Direct")
        case .topUpToFull:
            return L10n.t("临时充满 100%", "Top Up 100%")
        case .thermalPaused(let tempC, _):
            return L10n.format("高温暂停 %.0f°C", "Thermal Pause %.0f°C", tempC)
        }
    }

    @MainActor
    var compactPopoverBadgeText: String? {
        switch self {
        case .disabled, .unsupported:
            return nil
        case .onBattery:
            return nil
        case .chargingToLimit(let target), .holdingAtLimit(let target):
            return L10n.t("限 \(target)%", "Cap \(target)%")
        case .topUpToFull:
            return L10n.t("充满中", "Top Up")
        case .thermalPaused:
            return L10n.t("高温暂停", "Cool")
        }
    }
}

enum ChargeLimitHardwareAction: Sendable, Equatable {
    case none
    case inhibitCharging
    case allowCharging
    case setHardwareLimit(Int)
    case restoreNormal
}

struct ChargeLimitControllerState: Sendable, Equatable {
    var isHardwareInhibited: Bool = false
    var appliedHardwareLimit: Int? = nil
    var isThermalPaused: Bool = false
    var wasPluggedInDuringTopUp: Bool = false
}

struct ChargeLimitEvaluation: Sendable, Equatable {
    let phase: ChargeLimitPhase
    let action: ChargeLimitHardwareAction
    let nextThermalPaused: Bool
    let shouldCancelTopUp: Bool
    let nextWasPluggedInDuringTopUp: Bool
}

enum ChargeLimitDecisionEngine {
    static func evaluate(
        config: ChargeLimitConfig,
        observation: ChargeLimitBatteryObservation,
        backend: SMCBatteryBackend,
        previous: ChargeLimitControllerState,
        forceSync: Bool = false
    ) -> ChargeLimitEvaluation {
        guard observation.isPresent, backend != .unsupported else {
            return ChargeLimitEvaluation(
                phase: .unsupported,
                action: .none,
                nextThermalPaused: false,
                shouldCancelTopUp: false,
                nextWasPluggedInDuringTopUp: false
            )
        }

        guard config.isEnabled else {
            let needsRestore = backend != .nativeMCL
                && (forceSync || previous.isHardwareInhibited || (previous.appliedHardwareLimit != nil && previous.appliedHardwareLimit != 100))
            return ChargeLimitEvaluation(
                phase: .disabled,
                action: needsRestore ? .restoreNormal : .none,
                nextThermalPaused: false,
                shouldCancelTopUp: config.isTopUpActive,
                nextWasPluggedInDuringTopUp: false
            )
        }

        // 0. macOS 原生 PowerUI (MCL) 后端：由系统原生 powerd/PowerUIAgent 直接执行硬件限充与滞回
        if backend == .nativeMCL {
            let targetLimit = config.clampedLimitPercent
            if config.isTopUpActive {
                let reachedFull = observation.percentage >= 100 && !observation.isCharging
                let unpluggedAfterPlug = previous.wasPluggedInDuringTopUp && !observation.isPluggedIn
                if reachedFull || unpluggedAfterPlug {
                    let nextPhase: ChargeLimitPhase = observation.isPluggedIn
                        ? (observation.percentage >= targetLimit ? .holdingAtLimit(target: targetLimit) : .chargingToLimit(target: targetLimit))
                        : .onBattery
                    return ChargeLimitEvaluation(
                        phase: nextPhase,
                        action: .none,
                        nextThermalPaused: false,
                        shouldCancelTopUp: true,
                        nextWasPluggedInDuringTopUp: false
                    )
                }
                return ChargeLimitEvaluation(
                    phase: .topUpToFull,
                    action: .none,
                    nextThermalPaused: false,
                    shouldCancelTopUp: false,
                    nextWasPluggedInDuringTopUp: previous.wasPluggedInDuringTopUp || observation.isPluggedIn
                )
            }
            let phase: ChargeLimitPhase
            if !observation.isPluggedIn {
                phase = .onBattery
            } else if observation.percentage >= targetLimit {
                phase = .holdingAtLimit(target: targetLimit)
            } else {
                phase = .chargingToLimit(target: targetLimit)
            }
            return ChargeLimitEvaluation(
                phase: phase,
                action: .none,
                nextThermalPaused: false,
                shouldCancelTopUp: false,
                nextWasPluggedInDuringTopUp: false
            )
        }

        // 1. 高温保护滞回判定（温度 >= 阈值触发，降到 <= 阈值 - 4°C 解除）
        let nextThermalPaused: Bool
        if config.thermalPauseEnabled, let temp = observation.temperatureC {
            if temp >= config.thermalPauseThresholdC {
                nextThermalPaused = true
            } else if temp <= config.thermalResumeTempC {
                nextThermalPaused = false
            } else {
                nextThermalPaused = previous.isThermalPaused
            }
        } else {
            nextThermalPaused = false
        }

        // 2. 临时充满 100% 生命周期判定：充满至 100%（且不再充电）或拔掉电源时自动结束
        var effectiveTopUp = config.isTopUpActive
        var shouldCancelTopUp = false
        var nextWasPluggedInDuringTopUp = previous.wasPluggedInDuringTopUp

        if effectiveTopUp {
            if observation.isPluggedIn {
                nextWasPluggedInDuringTopUp = true
            }
            let reachedFull = observation.percentage >= 100 && !observation.isCharging
            let unpluggedAfterPlug = previous.wasPluggedInDuringTopUp && !observation.isPluggedIn
            if reachedFull || unpluggedAfterPlug {
                effectiveTopUp = false
                shouldCancelTopUp = true
                nextWasPluggedInDuringTopUp = false
            }
        } else {
            nextWasPluggedInDuringTopUp = false
        }

        // 3. 高温暂停优先级最高（仅在接通电源时限制充电）
        if nextThermalPaused && observation.isPluggedIn {
            let tempC = observation.temperatureC ?? config.thermalPauseThresholdC
            let action: ChargeLimitHardwareAction
            if backend == .bclm {
                let target = max(SMCBatteryWriter.minHardwareLimit, min(observation.percentage, config.clampedLimitPercent))
                action = (forceSync || previous.appliedHardwareLimit != target) ? .setHardwareLimit(target) : .none
            } else {
                action = (forceSync || !previous.isHardwareInhibited) ? .inhibitCharging : .none
            }
            return ChargeLimitEvaluation(
                phase: .thermalPaused(tempC: tempC, resumeC: config.thermalResumeTempC),
                action: action,
                nextThermalPaused: true,
                shouldCancelTopUp: shouldCancelTopUp,
                nextWasPluggedInDuringTopUp: nextWasPluggedInDuringTopUp
            )
        }

        // 4. 临时充满 100% 模式
        if effectiveTopUp {
            let action: ChargeLimitHardwareAction
            if backend == .bclm {
                action = (forceSync || previous.appliedHardwareLimit != 100) ? .setHardwareLimit(100) : .none
            } else {
                action = (forceSync || previous.isHardwareInhibited) ? .allowCharging : .none
            }
            return ChargeLimitEvaluation(
                phase: .topUpToFull,
                action: action,
                nextThermalPaused: nextThermalPaused,
                shouldCancelTopUp: false,
                nextWasPluggedInDuringTopUp: nextWasPluggedInDuringTopUp
            )
        }

        let targetLimit = config.clampedLimitPercent
        let resumeLimit = config.resumePercent

        // 5. Intel BCLM 硬件百分比上限后端
        if backend == .bclm {
            let action: ChargeLimitHardwareAction = (forceSync || previous.appliedHardwareLimit != targetLimit)
                ? .setHardwareLimit(targetLimit)
                : .none
            let phase: ChargeLimitPhase
            if !observation.isPluggedIn {
                phase = .onBattery
            } else if observation.percentage >= targetLimit {
                phase = .holdingAtLimit(target: targetLimit)
            } else {
                phase = .chargingToLimit(target: targetLimit)
            }
            return ChargeLimitEvaluation(
                phase: phase,
                action: action,
                nextThermalPaused: nextThermalPaused,
                shouldCancelTopUp: shouldCancelTopUp,
                nextWasPluggedInDuringTopUp: nextWasPluggedInDuringTopUp
            )
        }

        // 6. Apple Silicon 禁充开关后端（CHTE / CH0B+CH0C）+ 滞回控制
        let shouldInhibit: Bool
        if observation.percentage >= targetLimit {
            shouldInhibit = true
        } else if observation.percentage <= resumeLimit {
            shouldInhibit = false
        } else {
            shouldInhibit = previous.isHardwareInhibited
        }

        if !observation.isPluggedIn {
            // 离电状态下避免频繁唤醒 Helper；若电量已降回复充线以下且硬件仍被锁着，顺手解锁以便下次插电立刻充电
            let action: ChargeLimitHardwareAction
            if !shouldInhibit && previous.isHardwareInhibited {
                action = .allowCharging
            } else {
                action = .none
            }
            return ChargeLimitEvaluation(
                phase: .onBattery,
                action: action,
                nextThermalPaused: nextThermalPaused,
                shouldCancelTopUp: shouldCancelTopUp,
                nextWasPluggedInDuringTopUp: nextWasPluggedInDuringTopUp
            )
        }

        let action: ChargeLimitHardwareAction
        if shouldInhibit {
            action = (forceSync || !previous.isHardwareInhibited) ? .inhibitCharging : .none
        } else {
            action = (forceSync || previous.isHardwareInhibited) ? .allowCharging : .none
        }

        let phase: ChargeLimitPhase = shouldInhibit
            ? .holdingAtLimit(target: targetLimit)
            : .chargingToLimit(target: targetLimit)

        return ChargeLimitEvaluation(
            phase: phase,
            action: action,
            nextThermalPaused: nextThermalPaused,
            shouldCancelTopUp: shouldCancelTopUp,
            nextWasPluggedInDuringTopUp: nextWasPluggedInDuringTopUp
        )
    }
}

// MARK: - Conflict Detection

struct ChargeLimitConflictDetector {
    /// 检测系统中是否同时运行了其他电池限充工具（纯只读检测，无子进程开销）。
    static func detectActiveConflicts(
        runningBundleIDs: Set<String>? = nil,
        runningNames: Set<String>? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
        let bundleIDs: Set<String>
        let names: Set<String>
        if let runningBundleIDs, let runningNames {
            bundleIDs = runningBundleIDs
            names = runningNames
        } else {
            let apps = NSWorkspace.shared.runningApplications
            bundleIDs = Set(apps.compactMap { $0.bundleIdentifier?.lowercased() })
            names = Set(apps.compactMap { $0.localizedName?.lowercased() })
        }

        var conflicts: [String] = []

        let hasAlDente = bundleIDs.contains(where: { $0.contains("aldente") })
            || names.contains(where: { $0.contains("aldente") })
            || fileExists("/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist")
            || fileExists("/Library/LaunchDaemons/com.davidwernhart.Helper.plist")
        if hasAlDente {
            conflicts.append("AlDente")
        }

        let hasBatt = bundleIDs.contains(where: { $0.contains("cc.chl.batt") })
            || fileExists("/var/run/batt.sock")
            || fileExists("/opt/homebrew/var/run/batt.sock")
            || fileExists("/Library/LaunchDaemons/cc.chl.batt.plist")
        if hasBatt {
            conflicts.append("batt")
        }

        let hasBatteryApp = bundleIDs.contains("co.palokaj.battery")
        if hasBatteryApp {
            conflicts.append("Battery (actuallymentor)")
        }

        return conflicts
    }
}

// MARK: - BatteryChargeLimitService

/// 「充电上限保护」控制器：
/// - 主进程维护低频状态机（响应电源插拔、电量变化、休眠唤醒与高温保护）；
/// - 仅在需要切换硬件充放电状态时通过现有 `TarsierFanHelper` 按需 Socket 写入 AppleSMC；
/// - 无内置电池或固件不支持时自动优雅降级。
@MainActor
final class BatteryChargeLimitService {
    private enum DefaultsKey {
        static let enabled = "tarsier_charge_limit_enabled"
        static let nativeResume = "tarsier_native_charge_resume"
        static let limitPercent = "tarsier_charge_limit_percent"
        static let hysteresisPercent = "tarsier_charge_limit_hysteresis"
        static let thermalPauseEnabled = "tarsier_charge_limit_thermal_pause_enabled"
        static let thermalPauseThresholdC = "tarsier_charge_limit_thermal_pause_temp"
        static let restoreOnQuit = "tarsier_charge_limit_restore_on_quit"
    }

    private let defaults: UserDefaults
    private let nativePowerUI: any NativePowerUIBridge
    private let nativeSession = NativeChargeSession()
    private let executionQueue = DispatchQueue(label: "com.tarsier.chargelimit.smc", qos: .userInitiated)

    private(set) var config: ChargeLimitConfig
    private(set) var capability: SMCBatteryCapability = .unsupported
    private(set) var phase: ChargeLimitPhase = .disabled
    private(set) var conflicts: [String] = []
    private(set) var isBusy: Bool = false
    private(set) var lastError: String? = nil
    private(set) var hasObservedBattery: Bool = false

    private var controllerState = ChargeLimitControllerState()
    private var latestObservation = ChargeLimitBatteryObservation(
        isPresent: false,
        percentage: 100,
        isPluggedIn: false,
        isCharging: false,
        temperatureC: nil
    )

    private var wakeObserver: NSObjectProtocol?
    private var powerRunLoopSource: CFRunLoopSource?
    private var didBootstrapSMC = false

    var onStateChange: (() -> Void)?
    var onFeedback: ((SystemToolExecutionOutcome) -> Void)?

    init(defaults: UserDefaults = .standard, nativePowerUI: any NativePowerUIBridge = SystemPowerUIBridge()) {
        self.defaults = defaults
        self.nativePowerUI = nativePowerUI
        let savedLimit = defaults.object(forKey: DefaultsKey.limitPercent) as? Int ?? 80
        let savedHysteresis = defaults.object(forKey: DefaultsKey.hysteresisPercent) as? Int ?? 5
        let savedThermalTemp = defaults.object(forKey: DefaultsKey.thermalPauseThresholdC) as? Double ?? 40.0
        let savedRestoreOnQuit = defaults.object(forKey: DefaultsKey.restoreOnQuit) as? Bool ?? true

        self.config = ChargeLimitConfig(
            isEnabled: defaults.bool(forKey: DefaultsKey.enabled),
            limitPercent: min(95, max(50, savedLimit)),
            hysteresisPercent: [5, 10, 15].contains(savedHysteresis) ? savedHysteresis : 5,
            isTopUpActive: false,
            thermalPauseEnabled: defaults.bool(forKey: DefaultsKey.thermalPauseEnabled),
            thermalPauseThresholdC: min(50.0, max(35.0, savedThermalTemp)),
            restoreOnQuit: savedRestoreOnQuit
        )

        installObservers()
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerRunLoopSource, .defaultMode)
        }
    }

    // MARK: - Bootstrap & Refresh

    func probeAndRefresh(autoResumeIfReady: Bool = true) {
        guard !isBusy else { return }
        let detectedConflicts = ChargeLimitConflictDetector.detectActiveConflicts()
        conflicts = detectedConflicts
        let bridge = nativePowerUI

        executionQueue.async { [weak self] in
            // 优先探测 macOS 26/27+ 原生 PowerUI (MCL) 充电上限能力（无需 root，固件原生支持）
            let nativeSnap = bridge.readSnapshot()
            if nativeSnap.isSupported && !nativeSnap.availableLimits.isEmpty {
                let cap = SMCBatteryCapability(
                    backend: .nativeMCL,
                    availableLimits: nativeSnap.availableLimits
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard !self.isBusy else { return }
                    self.capability = cap
                    self.config.limitPercent = cap.nearestSupportedLimit(
                        for: nativeSnap.isEnabled && !nativeSnap.isTemporarilyDisabled
                            ? nativeSnap.currentLimit
                            : self.config.limitPercent
                    )

                    if nativeSnap.isEnabled {
                        self.config.isEnabled = true
                        self.config.isTopUpActive = nativeSnap.isTemporarilyDisabled
                        self.didBootstrapSMC = true
                        // 只展示 macOS 原有的限充，不把它保存为 Tarsier 的自动恢复意愿。
                        self.refreshPhaseOnly()
                    } else if !self.didBootstrapSMC {
                        self.didBootstrapSMC = true
                        if autoResumeIfReady && self.defaults.bool(forKey: DefaultsKey.nativeResume) {
                            // 上次退出前处于开启状态（退出时恢复了系统充电），启动后无感恢复限充
                            let target = cap.nearestSupportedLimit(for: self.config.limitPercent)
                            self.dispatchNativeOperation(
                                .limit(target),
                                onSuccess: { [weak self] in
                                    guard let self else { return }
                                    self.config.isEnabled = true
                                    self.config.limitPercent = target
                                    self.config.isTopUpActive = false
                                    self.refreshPhaseOnly()
                                    self.onStateChange?()
                                },
                                onFailure: { [weak self] err in
                                    guard let self else { return }
                                    self.config.isEnabled = false
                                    self.defaults.removeObject(forKey: DefaultsKey.nativeResume)
                                    self.persistConfig()
                                    self.lastError = err.localizedDescription
                                    self.refreshPhaseOnly()
                                    self.onStateChange?()
                                }
                            )
                        } else {
                            self.config.isEnabled = false
                            self.config.isTopUpActive = false
                            self.refreshPhaseOnly()
                        }
                    } else {
                        self.config.isEnabled = false
                        self.config.isTopUpActive = false
                        self.refreshPhaseOnly()
                    }
                    self.onStateChange?()
                }
                return
            }

            // 回退到 AppleSMC 底层探测（CHTE / CH0B+CH0C / BCLM）
            let writer = SMCBatteryWriter()
            let readState = writer.readState()
            let helperReady = FanControlService.checkHelperStatusSync().isReady
            writer.close()

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.capability = readState.capability
                if let inhibited = readState.isChargingInhibited {
                    self.controllerState.isHardwareInhibited = inhibited
                }
                if let hwLimit = readState.hardwareLimitPercent {
                    self.controllerState.appliedHardwareLimit = hwLimit
                }

                // 若启动时曾启用过限充但当前硬件不支持或助手未就绪，避免后台静默弹窗
                if !self.didBootstrapSMC {
                    self.didBootstrapSMC = true
                    if self.config.isEnabled && (!readState.capability.isSupported || !helperReady) {
                        self.config.isEnabled = false
                        self.persistConfig()
                    }
                }

                if autoResumeIfReady && self.config.isEnabled && helperReady && readState.capability.isSupported {
                    self.evaluateAndApply(interactive: false, forceSync: true)
                } else {
                    self.refreshPhaseOnly()
                }
                self.onStateChange?()
            }
        }
    }

    /// 供 `SystemMonitor` 每次采集到最新电池遥测后推送更新。
    func updateTelemetry(_ metrics: BatteryMetrics) {
        hasObservedBattery = metrics.isPresent
        let next = ChargeLimitBatteryObservation(metrics: metrics)
        let changed = next != latestObservation
        latestObservation = next

        guard changed else { return }
        if config.isEnabled {
            evaluateAndApply(interactive: false, forceSync: false)
        } else {
            refreshPhaseOnly()
            onStateChange?()
        }
    }

    // MARK: - User Actions

    func setEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        lastError = nil

        if enabled {
            guard capability.isSupported else {
                let msgZh = "当前 Mac 机型或系统固件未开放充电上限控制接口，暂不支持充电上限保护"
                let msgEn = "Battery charge limit controls are not available on this Mac or macOS version."
                lastError = L10n.t(msgZh, msgEn)
                onFeedback?(.failed(messageZh: msgZh, messageEn: msgEn))
                onStateChange?()
                return
            }

            if capability.isNativeMCL {
                let target = capability.nearestSupportedLimit(for: config.limitPercent)
                dispatchNativeOperation(
                    .limit(target),
                    onSuccess: { [weak self] in
                        guard let self else { return }
                        self.config.isEnabled = true
                        self.config.limitPercent = target
                        self.config.isTopUpActive = false
                        self.persistConfig()
                        self.refreshPhaseOnly()
                        let msgZh = "已开启充电上限保护（macOS 原生上限 \(target)%）"
                        let msgEn = "Charge Limit enabled (macOS native cap \(target)%)"
                        self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                        self.onStateChange?()
                    },
                    onFailure: { [weak self] err in
                        guard let self else { return }
                        self.emitNativeFailure(err)
                        self.onStateChange?()
                    }
                )
                return
            }

            let prevConfig = config
            config.isEnabled = true
            config.isTopUpActive = false
            persistConfig()

            let eval = ChargeLimitDecisionEngine.evaluate(
                config: config,
                observation: latestObservation,
                backend: capability.backend,
                previous: controllerState,
                forceSync: true
            )

            // 首次开启即便当前电量未达上限，也执行一次“允许充电”或探测验证，确保特权助手安装就绪并验证固件可写
            let commandToTest: FanHelperCommand
            switch eval.action {
            case .inhibitCharging:
                commandToTest = .setBatteryChargeInhibit(true)
            case .allowCharging:
                commandToTest = .setBatteryChargeInhibit(false)
            case .setHardwareLimit(let pct):
                commandToTest = .setBatteryHardwareLimit(pct)
            case .restoreNormal:
                commandToTest = .restoreBatteryCharging
            case .none:
                commandToTest = capability.usesHardwarePercentageLimit
                    ? .setBatteryHardwareLimit(config.clampedLimitPercent)
                    : .setBatteryChargeInhibit(false)
            }

            dispatchHardwareCommand(
                commandToTest,
                interactive: true,
                onSuccess: { [weak self] in
                    guard let self else { return }
                    self.applyCommandStateUpdate(commandToTest)
                    self.controllerState.isThermalPaused = eval.nextThermalPaused
                    self.phase = eval.phase
                    let msgZh = "已开启充电上限保护（上限 \(self.config.clampedLimitPercent)%）"
                    let msgEn = "Charge Limit enabled (cap \(self.config.clampedLimitPercent)%)"
                    self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                    self.onStateChange?()
                },
                onFailure: { [weak self] result in
                    guard let self else { return }
                    self.config = prevConfig
                    self.persistConfig()
                    self.refreshPhaseOnly()
                    self.emitFailure(result)
                    self.onStateChange?()
                }
            )
        } else {
            if capability.isNativeMCL {
                dispatchNativeOperation(
                    .disabled,
                    onSuccess: { [weak self] in
                        guard let self else { return }
                        self.config.isEnabled = false
                        self.config.isTopUpActive = false
                        self.persistConfig()
                        self.phase = .disabled
                        let msgZh = "已关闭充电上限保护并恢复系统正常充电"
                        let msgEn = "Charge Limit disabled and normal charging restored"
                        self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                        self.onStateChange?()
                    },
                    onFailure: { [weak self] err in
                        guard let self else { return }
                        self.emitNativeFailure(err)
                        self.onStateChange?()
                    }
                )
                return
            }

            let prevConfig = config
            config.isEnabled = false
            config.isTopUpActive = false
            persistConfig()

            dispatchHardwareCommand(
                .restoreBatteryCharging,
                interactive: true,
                onSuccess: { [weak self] in
                    guard let self else { return }
                    self.applyCommandStateUpdate(.restoreBatteryCharging)
                    self.controllerState.isThermalPaused = false
                    self.controllerState.wasPluggedInDuringTopUp = false
                    self.phase = .disabled
                    let msgZh = "已关闭充电上限保护并恢复系统正常充电"
                    let msgEn = "Charge Limit disabled and normal charging restored"
                    self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                    self.onStateChange?()
                },
                onFailure: { [weak self] result in
                    guard let self else { return }
                    self.config = prevConfig
                    self.persistConfig()
                    self.refreshPhaseOnly()
                    self.emitFailure(result)
                    self.onStateChange?()
                }
            )
        }
    }

    func setLimitPercent(_ percent: Int) {
        guard !isBusy else { return }
        let clamped = capability.isSupported
            ? capability.nearestSupportedLimit(for: percent)
            : min(95, max(50, percent))
        guard config.limitPercent != clamped || (capability.isNativeMCL && config.isTopUpActive) else { return }

        if capability.isNativeMCL {
            guard config.isEnabled else {
                config.limitPercent = clamped
                config.isTopUpActive = false
                persistConfig()
                refreshPhaseOnly()
                onStateChange?()
                return
            }
            dispatchNativeOperation(
                .limit(clamped),
                onSuccess: { [weak self] in
                    guard let self else { return }
                    self.config.limitPercent = clamped
                    self.config.isTopUpActive = false
                    self.persistConfig()
                    self.refreshPhaseOnly()
                    let msgZh = "已将充电上限调整为 \(clamped)%"
                    let msgEn = "Charge limit updated to \(clamped)%"
                    self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                    self.onStateChange?()
                },
                onFailure: { [weak self] err in
                    guard let self else { return }
                    self.emitNativeFailure(err)
                    self.onStateChange?()
                }
            )
            return
        }

        config.limitPercent = clamped
        persistConfig()
        if config.isEnabled {
            evaluateAndApply(interactive: true, forceSync: true)
        } else {
            refreshPhaseOnly()
            onStateChange?()
        }
    }

    func setHysteresisPercent(_ hysteresis: Int) {
        let clamped = max(3, min(20, hysteresis))
        guard config.hysteresisPercent != clamped else { return }
        config.hysteresisPercent = clamped
        persistConfig()
        if config.isEnabled {
            evaluateAndApply(interactive: false, forceSync: false)
        } else {
            onStateChange?()
        }
    }

    func setThermalPauseEnabled(_ enabled: Bool) {
        guard config.thermalPauseEnabled != enabled else { return }
        config.thermalPauseEnabled = enabled
        if !enabled {
            controllerState.isThermalPaused = false
        }
        persistConfig()
        if config.isEnabled {
            evaluateAndApply(interactive: false, forceSync: true)
        } else {
            onStateChange?()
        }
    }

    func setThermalPauseThreshold(_ tempC: Double) {
        let clamped = min(50.0, max(35.0, tempC))
        guard abs(config.thermalPauseThresholdC - clamped) > 0.1 else { return }
        config.thermalPauseThresholdC = clamped
        persistConfig()
        if config.isEnabled && config.thermalPauseEnabled {
            evaluateAndApply(interactive: false, forceSync: false)
        } else {
            onStateChange?()
        }
    }

    func setRestoreOnQuit(_ restore: Bool) {
        guard config.restoreOnQuit != restore else { return }
        config.restoreOnQuit = restore
        persistConfig()
        onStateChange?()
    }

    func toggleTopUpToFull() {
        guard config.isEnabled, !isBusy else { return }
        let nextTopUp = !config.isTopUpActive

        if capability.isNativeMCL {
            let target = capability.nearestSupportedLimit(for: config.limitPercent)
            dispatchNativeOperation(
                nextTopUp ? .topUp : .resume(target),
                onSuccess: { [weak self] in
                    guard let self else { return }
                    self.config.isTopUpActive = nextTopUp
                    self.controllerState.wasPluggedInDuringTopUp = nextTopUp && self.latestObservation.isPluggedIn
                    self.refreshPhaseOnly()
                    let msgZh = nextTopUp
                        ? "已开启临时充满 100%（充满或下次充电周期自动恢复 \(target)% 上限）"
                        : "已恢复充电上限 \(target)%"
                    let msgEn = nextTopUp
                        ? "Topping up to 100% (auto-resumes \(target)% cap)"
                        : "Resumed \(target)% charge limit"
                    self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                    self.onStateChange?()
                },
                onFailure: { [weak self] err in
                    guard let self else { return }
                    self.emitNativeFailure(err)
                    self.onStateChange?()
                }
            )
            return
        }

        config.isTopUpActive = nextTopUp
        controllerState.wasPluggedInDuringTopUp = nextTopUp && latestObservation.isPluggedIn
        evaluateAndApply(interactive: true, forceSync: true, notifyTopUpChange: nextTopUp)
    }

    /// 退出 App 前调用：若已启用且勾选了「退出时恢复正常充电」，尝试恢复 macOS 默认充电。
    func restoreOnAppTerminateIfNeeded() {
        guard config.restoreOnQuit, capability.isSupported else { return }
        if capability.isNativeMCL {
            do {
                let resume = try executionQueue.sync {
                    try nativeSession.restore(using: nativePowerUI)
                }
                defaults.set(resume, forKey: DefaultsKey.nativeResume)
            } catch {
                defaults.removeObject(forKey: DefaultsKey.nativeResume)
                emitNativeFailure(error)
                NSLog("Could not restore macOS charge limit: %@", error.localizedDescription)
            }
            return
        }
        guard config.isEnabled else { return }
        let prompt = L10n.t(
            "Tarsier 需要管理员权限，在退出前将电池恢复为 macOS 正常充电。",
            "Tarsier needs administrator privileges to restore normal macOS battery charging before quitting."
        )
        let result = FanControlService.restoreBatteryChargingBlocking(prompt: prompt)
        guard result == .success else {
            emitFailure(result)
            return
        }
        controllerState.isHardwareInhibited = false
        controllerState.appliedHardwareLimit = capability.usesHardwarePercentageLimit ? 100 : nil
    }

    // MARK: - Internal State Machine Execution

    private func evaluateAndApply(
        interactive: Bool,
        forceSync: Bool,
        notifyTopUpChange: Bool? = nil
    ) {
        let eval = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: latestObservation,
            backend: capability.backend,
            previous: controllerState,
            forceSync: forceSync
        )

        if eval.shouldCancelTopUp {
            config.isTopUpActive = false
        }
        controllerState.isThermalPaused = eval.nextThermalPaused
        controllerState.wasPluggedInDuringTopUp = eval.nextWasPluggedInDuringTopUp
        phase = eval.phase

        guard let command = helperCommand(for: eval.action) else {
            if let notifyTopUpChange {
                let msgZh = notifyTopUpChange ? "已进入临时充满 100% 模式" : "已恢复充电上限 \(config.clampedLimitPercent)%"
                let msgEn = notifyTopUpChange ? "Top Up to 100% enabled" : "Charge Limit \(config.clampedLimitPercent)% resumed"
                onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
            }
            onStateChange?()
            return
        }

        dispatchHardwareCommand(
            command,
            interactive: interactive,
            onSuccess: { [weak self] in
                guard let self else { return }
                self.applyCommandStateUpdate(command)
                if let notifyTopUpChange {
                    let msgZh = notifyTopUpChange ? "已开启临时充满 100%（充满或拔电后自动恢复限制）" : "已退出临时充满，恢复上限 \(self.config.clampedLimitPercent)%"
                    let msgEn = notifyTopUpChange ? "Topping up to 100% (auto-resumes cap after full or unplug)" : "Resumed \(self.config.clampedLimitPercent)% charge limit"
                    self.onFeedback?(.succeeded(messageZh: msgZh, messageEn: msgEn))
                }
                self.onStateChange?()
            },
            onFailure: { [weak self] result in
                guard let self else { return }
                if interactive {
                    self.emitFailure(result)
                } else if case .failure(let msg) = result {
                    self.lastError = msg
                }
                self.onStateChange?()
            }
        )
    }

    private func refreshPhaseOnly() {
        let eval = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: latestObservation,
            backend: capability.backend,
            previous: controllerState,
            forceSync: false
        )
        phase = eval.phase
    }

    private func helperCommand(for action: ChargeLimitHardwareAction) -> FanHelperCommand? {
        switch action {
        case .none:
            return nil
        case .inhibitCharging:
            return .setBatteryChargeInhibit(true)
        case .allowCharging:
            return .setBatteryChargeInhibit(false)
        case .setHardwareLimit(let pct):
            return .setBatteryHardwareLimit(pct)
        case .restoreNormal:
            return .restoreBatteryCharging
        }
    }

    private func applyCommandStateUpdate(_ command: FanHelperCommand) {
        lastError = nil
        switch command {
        case .setBatteryChargeInhibit(let inhibit):
            controllerState.isHardwareInhibited = inhibit
        case .setBatteryHardwareLimit(let pct):
            controllerState.appliedHardwareLimit = pct
        case .restoreBatteryCharging:
            controllerState.isHardwareInhibited = false
            if capability.usesHardwarePercentageLimit {
                controllerState.appliedHardwareLimit = 100
            }
        default:
            break
        }
    }

    private func dispatchNativeOperation(
        _ operation: NativeChargeSession.Operation,
        onSuccess: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (Error) -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        onStateChange?()

        executionQueue.async { [weak self, nativeSession, nativePowerUI] in
            let result = Result { try nativeSession.apply(operation, using: nativePowerUI) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBusy = false
                switch result {
                case .success:
                    self.lastError = nil
                    self.defaults.removeObject(forKey: DefaultsKey.nativeResume)
                    onSuccess()
                case .failure(let err):
                    onFailure(err)
                }
            }
        }
    }

    private func emitNativeFailure(_ error: Error) {
        let msg = error.localizedDescription
        lastError = msg
        onFeedback?(.failed(
            messageZh: "更新 macOS 原生充电上限失败：\(msg)",
            messageEn: "Failed to update macOS native charge limit: \(msg)"
        ))
    }

    private func dispatchHardwareCommand(
        _ command: FanHelperCommand,
        interactive: Bool,
        onSuccess: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor (FanControlResult) -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        onStateChange?()

        let installPrompt = interactive ? FanControlService.maintenanceInstallPrompt() : nil
        let fallbackPrompt = L10n.t(
            "Tarsier 需要管理员权限以写入电池充电上限控制。",
            "Tarsier needs administrator privileges to update the battery charge limit."
        )

        executionQueue.async { [weak self] in
            let res = FanControlService.executeBatteryCommandSync(
                command,
                interactive: interactive,
                installPrompt: installPrompt,
                fallbackPrompt: fallbackPrompt
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBusy = false
                if interactive {
                    FanHelperManager.shared.refreshStatus()
                }
                switch res {
                case .success:
                    onSuccess()
                case .cancelled, .failure:
                    onFailure(res)
                }
            }
        }
    }

    private func emitFailure(_ result: FanControlResult) {
        switch result {
        case .cancelled:
            onFeedback?(.cancelled)
        case .failure(let msg):
            lastError = msg
            let friendlyZh: String
            let friendlyEn: String
            if msg.localizedCaseInsensitiveContains("not supported") || msg.localizedCaseInsensitiveContains("rejected") {
                friendlyZh = "当前 Mac 或系统固件拒绝写入充电限制（\(msg)）"
                friendlyEn = "This Mac or macOS firmware rejected battery charge limit (\(msg))"
            } else {
                friendlyZh = "更新充电上限失败：\(msg)"
                friendlyEn = "Failed to update charge limit: \(msg)"
            }
            onFeedback?(.failed(messageZh: friendlyZh, messageEn: friendlyEn))
        case .success:
            break
        }
    }

    private func persistConfig() {
        // SMC 和原生 PowerUI 各自管理恢复意愿，不能把探测到的系统状态传给另一后端。
        if !capability.isNativeMCL { defaults.set(config.isEnabled, forKey: DefaultsKey.enabled) }
        defaults.set(config.limitPercent, forKey: DefaultsKey.limitPercent)
        defaults.set(config.hysteresisPercent, forKey: DefaultsKey.hysteresisPercent)
        defaults.set(config.thermalPauseEnabled, forKey: DefaultsKey.thermalPauseEnabled)
        defaults.set(config.thermalPauseThresholdC, forKey: DefaultsKey.thermalPauseThresholdC)
        defaults.set(config.restoreOnQuit, forKey: DefaultsKey.restoreOnQuit)
    }

    // MARK: - System Event Observers (Wake & Power Source)

    private func installObservers() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // 休眠唤醒后等待 1.5 秒让固件稳定，再强制校验一次 SMC 状态
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self else { return }
                self.probeAndRefresh(autoResumeIfReady: true)
            }
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let service = Unmanaged<BatteryChargeLimitService>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                service.handlePowerSourceNotification()
            }
        }, context)?.takeRetainedValue() {
            powerRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    private func handlePowerSourceNotification() {
        guard config.isEnabled else { return }
        if let quick = Self.readQuickPowerSourceObservation(existingTempC: latestObservation.temperatureC) {
            latestObservation = quick
            hasObservedBattery = quick.isPresent
            evaluateAndApply(interactive: false, forceSync: false)
        }
    }

    private static func readQuickPowerSourceObservation(existingTempC: Double?) -> ChargeLimitBatteryObservation? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String) else {
                continue
            }
            let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = min(100, max(0, Int(round(Double(current) * 100.0 / Double(maxCap)))))
            let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String
            let isPluggedIn = (powerSource == (kIOPSACPowerValue as String))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            return ChargeLimitBatteryObservation(
                isPresent: true,
                percentage: pct,
                isPluggedIn: isPluggedIn,
                isCharging: isCharging,
                temperatureC: existingTempC
            )
        }
        return nil
    }
}

/// 仅由 BatteryChargeLimitService 的串行队列访问，退出也排在最后一次写入之后。
private final class NativeChargeSession: @unchecked Sendable {
    enum Operation: Sendable {
        case limit(Int), resume(Int), topUp, disabled

        func perform(using bridge: any NativePowerUIBridge) throws -> NativeMCLSnapshot {
            switch self {
            case .limit(let value): try bridge.setLimit(value).get()
            case .resume(let value): try bridge.resumeFromTemporaryDisable(targetLimit: value).get()
            case .topUp: try bridge.temporarilyDisable().get()
            case .disabled: try bridge.disable().get()
            }
            let state = bridge.readSnapshot()
            let matches: Bool
            switch self {
            case .limit(let value), .resume(let value):
                matches = state.rawEnabledState == 1 && state.currentLimit == value
            case .topUp: matches = state.isTemporarilyDisabled
            case .disabled: matches = state.rawEnabledState == 0
            }
            guard state.isSupported && matches else {
                throw NativePowerUIError.operationFailed("macOS did not confirm the requested charge limit")
            }
            return state
        }
    }

    private var original: NativeMCLSnapshot?
    private var lastApplied: NativeMCLSnapshot?

    func apply(_ operation: Operation, using bridge: any NativePowerUIBridge) throws {
        let before = bridge.readSnapshot()
        guard before.isSupported, [0, 1, 3].contains(before.rawEnabledState) else {
            throw NativePowerUIError.frameworkUnavailable
        }
        let after = try operation.perform(using: bridge)
        if !after.isEnabled {
            original = nil
            lastApplied = nil
        } else if after != before {
            if lastApplied != before { original = before }
            lastApplied = after
        }
    }

    /// 仅在本次会话从关闭切为开启、退出又成功关闭后，才允许下次启动自动恢复。
    func restore(using bridge: any NativePowerUIBridge) throws -> Bool {
        guard let original, let lastApplied, bridge.readSnapshot() == lastApplied else { return false }
        if original == lastApplied { return false }
        if !original.isEnabled {
            _ = try Operation.disabled.perform(using: bridge)
            return true
        }
        if original.availableLimits.contains(original.currentLimit) {
            _ = try Operation.limit(original.currentLimit).perform(using: bridge)
        }
        if original.isTemporarilyDisabled {
            _ = try Operation.topUp.perform(using: bridge)
        }
        return false
    }
}
