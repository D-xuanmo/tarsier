import AppKit
import Testing
@testable import Tarsier
import TarsierFanCore

struct FanQuitTests {
    @MainActor
    @Test func restoreMustSucceedBeforeQuitting() {
        var failures: [String] = []
        func reply(_ result: FanControlResult) -> NSApplication.TerminateReply {
            TarsierAppDelegate.fanQuitReply(
                choice: .alertFirstButtonReturn,
                restore: { result },
                reportFailure: { failures.append($0) }
            )
        }
        #expect(reply(.failure("Cannot verify fan 1 mode")) == .terminateCancel)
        #expect(reply(.cancelled) == .terminateCancel)
        #expect(reply(.success) == .terminateNow)
        #expect(failures == ["Cannot verify fan 1 mode"])
    }

    @MainActor
    @Test func onlyExplicitKeepSpeedCanSkipRestoreAndQuit() {
        func reply(_ choice: NSApplication.ModalResponse) -> NSApplication.TerminateReply {
            TarsierAppDelegate.fanQuitReply(
                choice: choice,
                restore: {
                    Issue.record("Unexpected fan write")
                    return .failure("unexpected")
                },
                reportFailure: { _ in Issue.record("Unexpected alert") }
            )
        }
        #expect(reply(.alertSecondButtonReturn) == .terminateNow)
        #expect(reply(.alertThirdButtonReturn) == .terminateCancel)
        #expect(reply(.abort) == .terminateCancel)
    }

    @Test func fanModeReadbackDistinguishesAutomaticManualAndUnknown() {
        #expect(SMCFanWriter.manualMode(index: 0, mode: 0, mask: 1) == false)
        #expect(SMCFanWriter.manualMode(index: 0, mode: 1, mask: 0) == true)
        #expect(SMCFanWriter.manualMode(index: 0, mode: 2, mask: nil) == true)
        #expect(SMCFanWriter.manualMode(index: 0, mode: 3, mask: 1) == false)
        #expect(SMCFanWriter.manualMode(index: 0, mode: 4, mask: 0) == nil)
        #expect(SMCFanWriter.manualMode(index: 0, mode: 0.4, mask: nil) == nil)
        #expect(SMCFanWriter.manualMode(index: 0, mode: nil, mask: 2) == false)
        #expect(SMCFanWriter.manualMode(index: 1, mode: nil, mask: 2) == true)
        #expect(SMCFanWriter.manualMode(index: 1, mode: nil, mask: nil) == nil)
        #expect(SMCFanWriter.manualMode(index: 1, mode: .nan, mask: 65536) == nil)
        #expect(SMCFanWriter.manualMode(index: -1, mode: 0, mask: 0) == nil)
    }

    @Test func unknownReadingsAreNotAutomaticAndUnsupportedFansDoNotBlockQuit() {
        var thermal = ThermalMetrics(fans: [FanSensorMetrics(index: 0, controlMode: .automatic)])
        #expect(thermal.allFansAutomatic)
        #expect(!thermal.needsFanControlCheck)
        thermal.fans.append(FanSensorMetrics(index: 1, controlMode: .unknown))
        #expect(!thermal.allFansAutomatic)
        #expect(!thermal.hasManualFanMode)
        #expect(thermal.needsFanControlCheck)
        thermal.fans[1].controlMode = .unavailable
        #expect(!thermal.allFansAutomatic)
        #expect(!thermal.needsFanControlCheck)
        thermal.fans[0].controlMode = .manual
        #expect(thermal.hasManualFanMode)
        #expect(thermal.needsFanControlCheck)
    }

    @Test func systemTakeoverCompletesRestoreEvenWithoutAnIntermediateZero() {
        var reads = 0
        let result = SMCFanWriter.verifyRestore(
            count: 2, restoring: nil, maxAttempts: 3,
            readState: {
                reads += 1
                return reads == 1 ? ([1, 1], nil) : ([3, 0], nil)
            },
            sleep: { _ in }
        )
        #expect(result == .success(false))
        #expect(reads == 2)
    }

    @Test func systemTakeoverCannotHideAnUnrestoredSecondFan() {
        let result = SMCFanWriter.verifyRestore(
            count: 2, restoring: nil, maxAttempts: 1,
            readState: { ([3, 1], nil) },
            sleep: { _ in }
        )
        #expect(result == .failure(SMCWriteError(message: "Fan 2 is still in manual mode")))
    }

    @Test func restoreVerificationPollsAsyncSMCFirmwareTransition() {
        var reads = 0
        var sleeps = 0
        let result = SMCFanWriter.verifyRestore(
            count: 2,
            restoring: nil,
            maxAttempts: 6,
            pollInterval: 0.05,
            readState: {
                reads += 1
                if reads < 4 {
                    return ([1, 1], nil)
                }
                return ([0, 0], nil)
            },
            sleep: { _ in sleeps += 1 }
        )
        #expect(result == .success(false))
        #expect(reads == 4)
        #expect(sleeps == 3)
    }

    @Test func restoreVerificationFailsWhenFanStaysManualAfterPolling() {
        var reads = 0
        var sleeps = 0
        let result = SMCFanWriter.verifyRestore(
            count: 2,
            restoring: nil,
            maxAttempts: 4,
            pollInterval: 0.05,
            readState: {
                reads += 1
                return ([1, 0], nil)
            },
            sleep: { _ in sleeps += 1 }
        )
        #expect(result == .failure(SMCWriteError(message: "Fan 1 is still in manual mode")))
        #expect(reads == 4)
        #expect(sleeps == 3)
    }

    @Test func singleFanRestoreReportsOtherManualFanAfterTransition() {
        var reads = 0
        let result = SMCFanWriter.verifyRestore(
            count: 2,
            restoring: 0,
            maxAttempts: 5,
            pollInterval: 0.05,
            readState: {
                reads += 1
                return reads < 3 ? ([1, 1], nil) : ([0, 1], nil)
            },
            sleep: { _ in }
        )
        #expect(result == .success(true))
        #expect(reads == 3)
    }

    @Test func restoreVerificationFailsWhenModeUnreadable() {
        let result = SMCFanWriter.verifyRestore(
            count: 2,
            restoring: nil,
            maxAttempts: 2,
            pollInterval: 0.05,
            readState: { ([nil, nil], nil) },
            sleep: { _ in }
        )
        #expect(result == .failure(SMCWriteError(message: "Cannot verify fan 1 mode")))
    }
}
