import Foundation
import Testing
@testable import Tarsier
@testable import TarsierFanCore

struct BatteryChargeLimitTests {

    // MARK: - Fake BatterySMC

    private final class FakeBatterySMC: BatterySMC {
        var keys: [String: (info: SMCBatteryKeyInfo, bytes: [UInt8])] = [:]
        var writes: [(key: String, bytes: [UInt8])] = []
        var reject: (String, [UInt8]) -> SMCWriteError? = { _, _ in nil }
        var ignoreWriteForKeys: Set<String> = []

        func open() -> Result<Void, SMCWriteError> { .success(()) }
        func close() {}

        func keyInfo(_ key: String) -> SMCBatteryKeyInfo? {
            guard let entry = keys[key], entry.info.size > 0 else { return nil }
            return entry.info
        }

        func readBytes(_ key: String) -> [UInt8]? {
            guard let entry = keys[key], entry.info.size > 0 else { return nil }
            return entry.bytes
        }

        func writeBytes(_ key: String, _ bytes: [UInt8]) -> Result<Void, SMCWriteError> {
            writes.append((key, bytes))
            if let error = reject(key, bytes) {
                return .failure(error)
            }
            guard var entry = keys[key] else {
                return .failure(SMCWriteError(message: "\(key) missing"))
            }
            if !ignoreWriteForKeys.contains(key) {
                entry.bytes = bytes
                keys[key] = entry
            }
            return .success(())
        }
    }

    // MARK: - Protocol v6 Battery Command Tests

    @Test func helperProtocolV6BatteryCommandsRoundTripAndRejectInvalid() {
        let valid: [FanHelperCommand] = [
            .setBatteryChargeInhibit(true),
            .setBatteryChargeInhibit(false),
            .setBatteryHardwareLimit(50),
            .setBatteryHardwareLimit(80),
            .setBatteryHardwareLimit(100),
            .restoreBatteryCharging
        ]

        for cmd in valid {
            #expect(cmd.isBatteryCommand)
            #expect(!cmd.isMaintenanceCommand)
            let line = cmd.encodeLine()
            #expect(FanHelperCommand.decode(line: line) == cmd)
            #expect(FanHelperCommand.decode(arguments: cmd.cliArguments) == cmd)
        }

        let invalid = [
            "battery-inhibit",
            "battery-inhibit true",
            "battery-inhibit 1",
            "battery-inhibit on extra",
            "battery-limit",
            "battery-limit 49",
            "battery-limit 101",
            "battery-limit abc",
            "battery-limit 80 extra",
            "battery-restore now"
        ]
        for bad in invalid {
            #expect(FanHelperCommand.decode(line: bad) == nil, "Expected rejection for: \(bad)")
        }
    }

    // MARK: - SMCBatteryWriter Tests

    @Test func smcBatteryWriterPrefersCHTEAndVerifiesReadback() throws {
        let smc = FakeBatterySMC()
        smc.keys["CHTE"] = (SMCBatteryKeyInfo(size: 4, type: "ui32"), [0x00, 0x00, 0x00, 0x00])
        smc.keys["CH0B"] = (SMCBatteryKeyInfo(size: 1, type: "hex_"), [0x00])

        let writer = SMCBatteryWriter(smc: smc)
        let cap = writer.probeCapability()
        #expect(cap.backend == .chte)
        #expect(cap.isSupported)

        try writer.setChargingInhibited(true).get()
        #expect(smc.writes.count == 1)
        #expect(smc.writes[0].key == "CHTE")
        #expect(smc.writes[0].bytes == [0x01, 0x00, 0x00, 0x00])
        #expect(writer.readState().isChargingInhibited == true)

        try writer.setChargingInhibited(false).get()
        #expect(writer.readState().isChargingInhibited == false)
    }

    @Test func smcBatteryWriterFallsBackFromCHTEToCH0BCH0CWhenCHTEDenied() throws {
        let smc = FakeBatterySMC()
        smc.keys["CHTE"] = (SMCBatteryKeyInfo(size: 4, type: "ui32"), [0x00, 0x00, 0x00, 0x00])
        smc.keys["CH0B"] = (SMCBatteryKeyInfo(size: 1, type: "hex_"), [0x00])
        smc.keys["CH0C"] = (SMCBatteryKeyInfo(size: 1, type: "hex_"), [0x00])
        smc.reject = { key, _ in
            key == "CHTE" ? SMCWriteError(message: "CHTE denied", smcResult: 0x82) : nil
        }

        let writer = SMCBatteryWriter(smc: smc)
        try writer.setChargingInhibited(true).get()
        #expect(smc.keys["CH0B"]?.bytes == [0x02])
        #expect(smc.keys["CH0C"]?.bytes == [0x02])
    }

    @Test func smcBatteryWriterDetectsFirmwareSilentRejectionOnReadback() {
        let smc = FakeBatterySMC()
        smc.keys["CHTE"] = (SMCBatteryKeyInfo(size: 4, type: "ui32"), [0x00, 0x00, 0x00, 0x00])
        smc.ignoreWriteForKeys = ["CHTE"]

        let writer = SMCBatteryWriter(smc: smc)
        let result = writer.setChargingInhibited(true)
        if case .success = result {
            Issue.record("Expected failure when firmware ignores CHTE write")
        }
    }

    @Test func smcBatteryWriterRejectsZeroSizePlaceholderKeys() {
        let smc = FakeBatterySMC()
        smc.keys["CHTE"] = (SMCBatteryKeyInfo(size: 0, type: "ui32"), [])
        smc.keys["CH0B"] = (SMCBatteryKeyInfo(size: 0, type: "hex_"), [])

        let writer = SMCBatteryWriter(smc: smc)
        #expect(writer.probeCapability().backend == .unsupported)
        if case .success = writer.setChargingInhibited(true) {
            Issue.record("Expected unsupported failure for zero-size placeholder keys")
        }
    }

    @Test func smcBatteryWriterHandlesBCLMAndSkipsAlreadyNormalOnRestore() throws {
        let smc = FakeBatterySMC()
        smc.keys["BCLM"] = (SMCBatteryKeyInfo(size: 1, type: "ui8 "), [100])

        let writer = SMCBatteryWriter(smc: smc)
        #expect(writer.probeCapability().backend == .bclm)

        // Already 100 -> restore should be a no-op
        try writer.restoreNormalCharging().get()
        #expect(smc.writes.isEmpty)

        try writer.setHardwareLimit(80).get()
        #expect(writer.readState().hardwareLimitPercent == 80)

        try writer.restoreNormalCharging().get()
        #expect(writer.readState().hardwareLimitPercent == 100)
    }

    // MARK: - ChargeLimitDecisionEngine State Machine Tests

    @Test func decisionEngineEnforcesHysteresisBandWithoutOscillation() {
        let config = ChargeLimitConfig(isEnabled: true, limitPercent: 80, hysteresisPercent: 5)
        var state = ChargeLimitControllerState()

        // 1. Plugged in at 70% -> charge toward 80%
        let e1 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 70, isPluggedIn: true, isCharging: true),
            backend: .chte,
            previous: state
        )
        #expect(e1.phase == .chargingToLimit(target: 80))
        #expect(e1.action == .none)

        // 2. Reaches 80% -> inhibit charging
        let e2 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 80, isPluggedIn: true, isCharging: true),
            backend: .chte,
            previous: state
        )
        #expect(e2.phase == .holdingAtLimit(target: 80))
        #expect(e2.action == .inhibitCharging)
        state.isHardwareInhibited = true

        // 3. Drifts to 77% (inside 75..80 hysteresis band) -> stay inhibited
        let e3 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 77, isPluggedIn: true, isCharging: false),
            backend: .chte,
            previous: state
        )
        #expect(e3.phase == .holdingAtLimit(target: 80))
        #expect(e3.action == .none)

        // 4. Drops to 75% (<= resume threshold) -> resume charging
        let e4 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 75, isPluggedIn: true, isCharging: false),
            backend: .chte,
            previous: state
        )
        #expect(e4.phase == .chargingToLimit(target: 80))
        #expect(e4.action == .allowCharging)
        state.isHardwareInhibited = false

        // 5. Climbs back to 78% (inside band, currently charging) -> keep charging until 80%
        let e5 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 78, isPluggedIn: true, isCharging: true),
            backend: .chte,
            previous: state
        )
        #expect(e5.phase == .chargingToLimit(target: 80))
        #expect(e5.action == .none)
    }

    @Test func decisionEngineHandlesTopUpCompletionAndUnplugAutoCancel() {
        let config = ChargeLimitConfig(isEnabled: true, limitPercent: 80, hysteresisPercent: 5, isTopUpActive: true)
        var state = ChargeLimitControllerState(isHardwareInhibited: true, wasPluggedInDuringTopUp: true)

        // While charging at 88% in top-up mode -> lift inhibit
        let e1 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 88, isPluggedIn: true, isCharging: true),
            backend: .chte,
            previous: state
        )
        #expect(e1.phase == .topUpToFull)
        #expect(e1.action == .allowCharging)
        #expect(!e1.shouldCancelTopUp)
        state.isHardwareInhibited = false

        // Reaches 100% and stops charging -> auto-cancel top-up and re-inhibit
        let e2 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 100, isPluggedIn: true, isCharging: false),
            backend: .chte,
            previous: state
        )
        #expect(e2.shouldCancelTopUp)
        #expect(e2.phase == .holdingAtLimit(target: 80))
        #expect(e2.action == .inhibitCharging)

        // Unplugging AC while topping up at 90% -> auto-cancel top-up
        let e3 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 90, isPluggedIn: false, isCharging: false),
            backend: .chte,
            previous: state
        )
        #expect(e3.shouldCancelTopUp)
        #expect(e3.phase == .onBattery)
    }

    @Test func decisionEngineThermalPauseTriggersAndCoolsWithHysteresis() {
        let config = ChargeLimitConfig(
            isEnabled: true,
            limitPercent: 80,
            hysteresisPercent: 5,
            thermalPauseEnabled: true,
            thermalPauseThresholdC: 40.0
        )
        var state = ChargeLimitControllerState()

        // 41°C at 55% -> pause charging
        let e1 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 55, isPluggedIn: true, isCharging: true, temperatureC: 41.0),
            backend: .chte,
            previous: state
        )
        #expect(e1.nextThermalPaused)
        #expect(e1.action == .inhibitCharging)
        state.isHardwareInhibited = true
        state.isThermalPaused = true

        // 38°C (still above 36°C resume temp) -> stay paused
        let e2 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 55, isPluggedIn: true, isCharging: false, temperatureC: 38.0),
            backend: .chte,
            previous: state
        )
        #expect(e2.nextThermalPaused)
        #expect(e2.action == .none)

        // 35.5°C (<= 36°C) -> resume charging
        let e3 = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 55, isPluggedIn: true, isCharging: false, temperatureC: 35.5),
            backend: .chte,
            previous: state
        )
        #expect(!e3.nextThermalPaused)
        #expect(e3.phase == .chargingToLimit(target: 80))
        #expect(e3.action == .allowCharging)
    }

    @Test func conflictDetectorRecognizesCompetingLimitersWithoutFalsePositives() {
        let none = ChargeLimitConflictDetector.detectActiveConflicts(
            runningBundleIDs: ["com.apple.finder", "com.tarsier.app"],
            runningNames: ["finder", "tarsier"],
            fileExists: { _ in false }
        )
        #expect(none.isEmpty)

        let both = ChargeLimitConflictDetector.detectActiveConflicts(
            runningBundleIDs: ["com.apphousekitchen.aldente-pro"],
            runningNames: ["aldente"],
            fileExists: { $0 == "/var/run/batt.sock" }
        )
        #expect(both == ["AlDente", "batt"])
    }

    @Test func nativeMCLCapabilitySnapsLimitsAndDecisionEngineTracksPhases() {
        let cap = SMCBatteryCapability(backend: .nativeMCL, availableLimits: [80, 85, 90, 95])
        #expect(cap.isSupported)
        #expect(cap.isNativeMCL)
        #expect(!cap.requiresPrivilegedHelper)
        #expect(cap.nearestSupportedLimit(for: 70) == 80)
        #expect(cap.nearestSupportedLimit(for: 85) == 85)
        #expect(cap.nearestSupportedLimit(for: 92) == 90)
        #expect(cap.nearestSupportedLimit(for: 99) == 95)

        let snapActive = NativeMCLSnapshot(isSupported: true, availableLimits: [80, 85, 90, 95], rawEnabledState: 1, currentLimit: 80)
        #expect(snapActive.isEnabled)
        #expect(!snapActive.isTemporarilyDisabled)

        let snapTempOff = NativeMCLSnapshot(isSupported: true, availableLimits: [80, 85, 90, 95], rawEnabledState: 3, currentLimit: 100)
        #expect(snapTempOff.isEnabled)
        #expect(snapTempOff.isTemporarilyDisabled)

        let config = ChargeLimitConfig(isEnabled: true, limitPercent: 80)
        let holding = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 80, isPluggedIn: true, isCharging: false),
            backend: .nativeMCL,
            previous: ChargeLimitControllerState()
        )
        #expect(holding.phase == .holdingAtLimit(target: 80))
        #expect(holding.action == .none)

        let charging = ChargeLimitDecisionEngine.evaluate(
            config: config,
            observation: ChargeLimitBatteryObservation(isPresent: true, percentage: 65, isPluggedIn: true, isCharging: true),
            backend: .nativeMCL,
            previous: ChargeLimitControllerState()
        )
        #expect(charging.phase == .chargingToLimit(target: 80))
        #expect(charging.action == .none)
    }

    private final class NativeTestBridge: NativePowerUIBridge, @unchecked Sendable {
        var limit = 80
        var reject = false
        var ignoreWrite = false
        var disables = 0

        func readSnapshot() -> NativeMCLSnapshot {
            NativeMCLSnapshot(isSupported: true, availableLimits: [80, 85, 90, 95],
                              rawEnabledState: limit == 100 ? 0 : 1, currentLimit: limit)
        }
        func setLimit(_ percent: Int) -> Result<Void, Error> {
            if reject { return .failure(NativePowerUIError.operationFailed("Refused")) }
            if !ignoreWrite { limit = percent }
            return .success(())
        }
        func disable() -> Result<Void, Error> {
            disables += 1
            limit = 100
            return .success(())
        }
        func temporarilyDisable() -> Result<Void, Error> { .failure(NativePowerUIError.frameworkUnavailable) }
        func resumeFromTemporaryDisable(targetLimit: Int) -> Result<Void, Error> { setLimit(targetLimit) }
    }

    @MainActor @Test func nativeLimitOwnershipAndReadback() async throws {
        let domain = "charge-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let bridge = NativeTestBridge()
        let service = BatteryChargeLimitService(defaults: defaults, nativePowerUI: bridge)
        service.probeAndRefresh()
        for _ in 0..<200 where !service.capability.isNativeMCL { try await Task.sleep(for: .milliseconds(10)) }
        try #require(service.capability.isNativeMCL)
        service.restoreOnAppTerminateIfNeeded()
        #expect(bridge.disables == 0)
        #expect(!defaults.bool(forKey: "tarsier_charge_limit_enabled"))

        for reject in [true, false] {
            bridge.reject = reject
            bridge.ignoreWrite = !reject
            service.setLimitPercent(90)
            for _ in 0..<200 where service.isBusy { try await Task.sleep(for: .milliseconds(10)) }
            #expect(service.lastError != nil)
            #expect(service.config.limitPercent == 80)
            #expect(defaults.integer(forKey: "tarsier_charge_limit_percent") != 90)
        }
        bridge.ignoreWrite = false
        service.setLimitPercent(90)
        for _ in 0..<200 where service.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bridge.limit == 90)
        #expect(defaults.integer(forKey: "tarsier_charge_limit_percent") == 90)
        service.restoreOnAppTerminateIfNeeded()
        #expect(bridge.limit == 80)
        service.setLimitPercent(95)
        for _ in 0..<200 where service.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        bridge.limit = 85
        service.restoreOnAppTerminateIfNeeded()
        #expect(bridge.limit == 85)
    }
}
