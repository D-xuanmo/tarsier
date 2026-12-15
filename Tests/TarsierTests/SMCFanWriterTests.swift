import Testing
@testable import TarsierFanCore

struct SMCFanWriterTests {
    private final class Registers: FanSMC {
        var values: [String: Double] = ["FNum": 2, "F0Md": 3, "F1Md": 3, "Ftst": 0]
        var writes: [String] = []
        var elapsed = 0.0
        var reject: (String, Double) -> SMCWriteError? = { _, _ in nil }

        func open() -> Result<Void, SMCWriteError> { .success(()) }
        func close() {}
        func hasKey(_ key: String) -> Bool { values[key] != nil }
        func read(_ key: String) -> Double? { values[key] }
        func write(_ key: String, _ value: Double) -> Result<Void, SMCWriteError> {
            writes.append("\(key)=\(Int(value))")
            if let error = reject(key, value) { return .failure(error) }
            values[key] = value
            return .success(())
        }

        func writer() -> SMCFanWriter {
            SMCFanWriter(smc: self, sleep: { self.elapsed += $0 })
        }
    }

    @Test func automaticAndSystemManagedFansNeedNoWrites() throws {
        let smc = Registers()
        smc.values["F1Md"] = 0
        try smc.writer().setAllAuto().get()
        try smc.writer().setAuto(fanIndex: 0).get()
        #expect(smc.writes.isEmpty)
    }

    @Test func restoreSkipsSystemFanAndReleasesGlobalControl() throws {
        let smc = Registers()
        smc.values["F1Md"] = 1
        smc.values["Ftst"] = 1
        try smc.writer().setAllAuto().get()
        #expect(smc.writes == ["F1Md=0", "Ftst=0"])
    }

    @Test func systemCanTakeOverBetweenReadingAndWritingTheMode() throws {
        let smc = Registers()
        smc.values["F0Md"] = 1
        smc.reject = { [weak smc] key, _ in
            guard key == "F0Md" else { return nil }
            smc?.values[key] = 3
            return SMCWriteError(message: "F0Md denied", smcResult: 0x82)
        }
        try smc.writer().setAllAuto().get()
        #expect(smc.writes == ["F0Md=0"])
    }

    @Test func firstModeFailureStillReleasesNewUnlockIfModesAreUnreadable() {
        let smc = Registers()
        smc.values = ["FNum": 2, "Ftst": 0]
        guard case .failure(let error) = smc.writer().setAllPercent(25) else {
            Issue.record("Unexpected success")
            return
        }
        #expect(error.message.contains("not supported"))
        #expect(smc.writes == ["Ftst=1", "Ftst=0"])
    }

    @Test func singleRestoreKeepsOtherManualFanAndReleasesAfterLastFan() throws {
        let smc = Registers()
        smc.values["F1Md"] = 1
        smc.values["Ftst"] = 1
        try smc.writer().setAuto(fanIndex: 0).get()
        #expect(smc.writes.isEmpty)
        try smc.writer().setAuto(fanIndex: 1).get()
        #expect(smc.writes == ["F1Md=0", "Ftst=0"])
    }

    @Test func restoreContinuesAfterWriteFailureButDoesNotReportSuccess() {
        let smc = Registers()
        smc.values = ["FNum": 2, "F0Md": 1, "F1Md": 1, "Ftst": 1]
        let failure = SMCWriteError(message: "F0Md denied", smcResult: 0x82)
        smc.reject = { key, _ in key == "F0Md" ? failure : nil }
        let result = smc.writer().setAllAuto()
        #expect(throws: failure) { try result.get() }
        #expect(smc.writes == ["F0Md=0", "F1Md=0", "Ftst=0"])
    }

    @Test func maskOnlyMacPreservesOtherForceBits() throws {
        let smc = Registers()
        smc.values = ["FNum": 2, "FS! ": 3]
        try smc.writer().setAuto(fanIndex: 1).get()
        #expect(smc.writes == ["FS! =1"])
    }

    @Test func manualRequestWaitsForSystemHandoffBeforeWritingSpeed() throws {
        let smc = Registers()
        var refusals = 3
        smc.reject = { key, _ in
            guard key == "F0Md", refusals > 0 else { return nil }
            refusals -= 1
            return SMCWriteError(message: "F0Md denied", smcResult: 0x82)
        }
        try smc.writer().setAllPercent(50).get()
        #expect(smc.elapsed >= 0.3)
        #expect(smc.values["Ftst"] == 1)
        #expect(smc.writes.suffix(4) == ["F0Md=1", "F0Tg=3500", "F1Md=1", "F1Tg=3500"])
    }

    @Test func persistentRefusalReturnsOriginalErrorAndReleasesControl() {
        let smc = Registers()
        let failure = SMCWriteError(message: "F0Md denied", smcResult: 0x82)
        smc.reject = { key, _ in key == "F0Md" ? failure : nil }
        let result = smc.writer().setAllPercent(25)
        #expect(throws: failure) { try result.get() }
        #expect((5.9...6.1).contains(smc.elapsed))
        #expect(smc.writes.last == "Ftst=0")
        #expect(smc.values["F0Tg"] == nil)
    }

    @Test func failedSecondTargetRestoresBothFansWithoutRetryingTarget() {
        let smc = Registers()
        let failure = SMCWriteError(message: "F1Tg denied", smcResult: 0x82)
        smc.reject = { key, _ in key == "F1Tg" ? failure : nil }
        let result = smc.writer().setAllManualRPMs([2300, 2400])
        #expect(throws: failure) { try result.get() }
        #expect(smc.elapsed == 0)
        #expect(smc.writes.suffix(3) == ["F0Md=0", "F1Md=0", "Ftst=0"])
    }

    @Test func singleFailureLeavesIndependentManualFanAlone() {
        let smc = Registers()
        smc.values["F0Md"] = 1
        smc.values["Ftst"] = 1
        let failure = SMCWriteError(message: "F1Tg denied")
        smc.reject = { key, _ in key == "F1Tg" ? failure : nil }
        let result = smc.writer().setManualRPM(fanIndex: 1, targetRPM: 2500)
        #expect(throws: failure) { try result.get() }
        #expect(smc.writes == ["F1Md=1", "F1Tg=2500", "F1Md=0"])
    }

    @Test func failureToReleaseIsReportedAlongsideOriginalError() {
        let smc = Registers()
        smc.reject = { key, value in
            if key == "F0Md" { return SMCWriteError(message: "mode denied") }
            if key == "Ftst" && value == 0 { return SMCWriteError(message: "release denied") }
            return nil
        }
        guard case .failure(let error) = smc.writer().setAllPercent(25) else {
            Issue.record("Unexpected success")
            return
        }
        #expect(error.message.contains("mode denied"))
        #expect(error.message.contains("release denied"))
        #expect(smc.elapsed == 0)
    }
}
