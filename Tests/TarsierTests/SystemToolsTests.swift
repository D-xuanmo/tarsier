import AppKit
import Foundation
import Testing
@testable import Tarsier
@testable import TarsierFanCore

struct SystemToolsTests {

    @Test func privilegedHelperProtocolV4MaintenanceCommandsRoundTripAndRejectInvalid() {
        let valid: [FanHelperCommand] = [
            .flushDNS,
            .restartCoreAudio,
            .restartBluetooth,
            .clearProxy(serviceName: "Wi-Fi"),
            .clearProxy(serviceName: "USB 10/100/1000 LAN")
        ]
        for cmd in valid {
            #expect(cmd.isMaintenanceCommand)
            let line = cmd.encodeLine()
            #expect(FanHelperCommand.decode(line: line) == cmd)
            #expect(FanHelperCommand.decode(arguments: cmd.cliArguments) == cmd)
        }

        let controlCharEncoded = Data("Wi-Fi\n;rm -rf /".utf8).base64EncodedString()
        let emptyEncoded = Data().base64EncodedString()
        let tooLongEncoded = Data(String(repeating: "A", count: 140).utf8).base64EncodedString()
        let invalid = [
            "flush-dns extra",
            "restart-coreaudio now",
            "restart-bluetooth 1",
            "clear-proxy",
            "clear-proxy not-valid-base64!!!",
            "clear-proxy \(controlCharEncoded)",
            "clear-proxy \(emptyEncoded)",
            "clear-proxy \(tooLongEncoded)"
        ]
        for bad in invalid {
            #expect(FanHelperCommand.decode(line: bad) == nil, "Should reject: \(bad)")
        }
    }

    @Test func toolRegistryCoversEveryToolIDWithoutDuplicates() {
        let registeredIDs = SystemToolRegistry.allTools.map(\.id)
        #expect(Set(registeredIDs).count == registeredIDs.count)
        #expect(Set(registeredIDs) == Set(SystemToolID.allCases))
        #expect(SystemToolRegistry.allTools.count == 24)
    }

    @Test func networkServiceAndProxyParsersHandleRealMacOSOutput() throws {
        let servicesOutput = """
        An asterisk (*) denotes that a network service is disabled.
        Wi-Fi
        *Thunderbolt Bridge
        USB 10/100/1000 LAN
        """
        let services = SystemMaintenanceExecutor.parseNetworkServices(servicesOutput)
        #expect(services == ["Wi-Fi", "USB 10/100/1000 LAN"])

        let httpOutput = """
        Enabled: Yes
        Server: 127.0.0.1
        Port: 7890
        Authenticated Proxy Enabled: 0
        """
        let parsedHTTP = try #require(SystemMaintenanceExecutor.parseStandardProxyOutput(httpOutput))
        #expect(parsedHTTP.enabled)
        #expect(parsedHTTP.endpoint == "127.0.0.1:7890")

        let disabledOutput = """
        Enabled: No
        Server:
        Port: 0
        """
        let parsedDisabled = try #require(SystemMaintenanceExecutor.parseStandardProxyOutput(disabledOutput))
        #expect(!parsedDisabled.enabled)
        #expect(parsedDisabled.endpoint == nil)

        let pacOutput = """
        URL: http://127.0.0.1:7890/proxy.pac
        Enabled: Yes
        """
        let parsedPAC = try #require(SystemMaintenanceExecutor.parseAutoProxyOutput(pacOutput))
        #expect(parsedPAC.enabled)
        #expect(parsedPAC.url == "http://127.0.0.1:7890/proxy.pac")
    }

    @Test func hardwarePortsParserFindsWiFiDevice() {
        let ports = """
        Hardware Port: Ethernet Adapter (en4)
        Device: en4
        Ethernet Address: aa:bb:cc:dd:ee:01

        Hardware Port: Wi-Fi
        Device: en0
        Ethernet Address: aa:bb:cc:dd:ee:02

        Hardware Port: Thunderbolt Bridge
        Device: bridge0
        Ethernet Address: aa:bb:cc:dd:ee:03
        """
        #expect(SystemMaintenanceExecutor.parseWiFiDevice(from: ports) == "en0")
    }

    @Test func commandQuotingAndDefaultsBoolParsingAreSafe() {
        #expect(SystemToolCommandRunner.shellQuote("Wi-Fi") == "'Wi-Fi'")
        #expect(SystemToolCommandRunner.shellQuote("Bob's USB LAN") == "'Bob'\\''s USB LAN'")
        #expect(SystemToolCommandRunner.appleScriptEscape("a \"b\" \\ c") == "a \\\"b\\\" \\\\ c")

        #expect(SystemMaintenanceExecutor.parseDefaultsBool("1") == true)
        #expect(SystemMaintenanceExecutor.parseDefaultsBool("true") == true)
        #expect(SystemMaintenanceExecutor.parseDefaultsBool("0") == false)
        #expect(SystemMaintenanceExecutor.parseDefaultsBool("FALSE") == false)
        #expect(SystemMaintenanceExecutor.parseDefaultsBool("unknown") == nil)
    }

    @Test func proxySnapshotSummarizesActiveEndpoints() {
        var snap = SystemProxySnapshot(serviceName: "Wi-Fi")
        #expect(!snap.hasAnyActiveProxy)
        #expect(snap.activeSummaries.isEmpty)

        snap.httpEnabled = true
        snap.httpEndpoint = "127.0.0.1:7890"
        snap.socksEnabled = true
        snap.socksEndpoint = "127.0.0.1:7891"
        #expect(snap.hasAnyActiveProxy)
        #expect(snap.activeEntries == [
            SystemProxySnapshot.Entry(protocolLabel: "HTTP", value: "127.0.0.1:7890"),
            SystemProxySnapshot.Entry(protocolLabel: "SOCKS", value: "127.0.0.1:7891")
        ])
        #expect(snap.activeSummaries == ["HTTP 127.0.0.1:7890", "SOCKS 127.0.0.1:7891"])
    }

    @MainActor
    @Test func keepAwakeServiceLifecycleStartsAndStopsCleanly() {
        let service = KeepAwakeService()
        #expect(!service.isActive)

        let started = service.start(mode: .systemOnly, duration: .minutes30)
        // 在受限沙箱里 IOPMAssertion 仍可能成功或被拒；若成功则验证状态与清理
        if started {
            #expect(service.isActive)
            #expect(service.mode == .systemOnly)
            #expect((service.remainingSeconds ?? 0) > 1700)
            service.stop()
            #expect(!service.isActive)
            #expect(service.remainingSeconds == nil)
        }
    }

    @Test func systemPermissionResetCommandsAndMetadataCoverAllKinds() {
        #expect(
            SystemPermissionService.buildResetCommand(for: .fullDiskAccess, bundleIdentifier: "com.tarsier.monitor")
                == "/usr/bin/tccutil reset SystemPolicyAllFiles 'com.tarsier.monitor'"
        )
        #expect(
            SystemPermissionService.buildResetCommand(for: .accessibility, bundleIdentifier: "com.tarsier.monitor")
                == "/usr/bin/tccutil reset Accessibility 'com.tarsier.monitor' && /usr/bin/tccutil reset ListenEvent 'com.tarsier.monitor'"
        )
        #expect(
            SystemPermissionService.buildResetCommand(for: .inputMonitoring, bundleIdentifier: "com.tarsier.monitor")
                == "/usr/bin/tccutil reset ListenEvent 'com.tarsier.monitor'"
        )
        #expect(SystemPermissionKind.fullDiskAccess.requiresAppRelaunchAfterGrant)
        #expect(SystemPermissionKind.inputMonitoring.requiresAppRelaunchAfterGrant)
        #expect(!SystemPermissionKind.accessibility.requiresAppRelaunchAfterGrant)
    }

    @Test func keyLockResetRequiresEveryPermissionResetToSucceed() throws {
        for kind in [SystemPermissionKind.accessibility, .inputMonitoring] {
            let command = SystemPermissionService.buildKeyLockResetCommand(for: kind, mainID: "com.tarsier.monitor")
            let script = command.replacingOccurrences(of: "/usr/bin/tccutil", with: "test_reset")
            try #require(script.contains("test_reset") && !script.contains("/usr/bin/tccutil"))
            func run(failing: String) -> Int32 {
                let stub = "test_reset() { [ \"$2:$3\" != \"\(failing)\" ]; }"
                return SystemToolCommandRunner.run("/bin/sh", arguments: ["-c", stub + "\n" + script]).exitCode
            }
            #expect(run(failing: "") == 0)
            for service in kind.tccResetServiceNames {
                #expect(run(failing: "\(service):\(KeyLockProtocol.bundleIdentifier)") != 0)
                #expect(run(failing: "\(service):com.tarsier.monitor") != 0)
            }
        }
    }

    @Test func fullDiskAccessEvaluationAggregatesProbeOutcomesCorrectly() {
        let targets = SystemPermissionService.defaultFullDiskAccessProbeTargets(homeDirectory: "/Users/tester")
        #expect(targets.count >= 6)
        #expect(targets.contains(where: { $0.path == "/Library/Application Support/com.apple.TCC/TCC.db" && !$0.isDirectory }))
        #expect(targets.contains(where: { $0.path == "/Users/tester/Library/Safari" && $0.isDirectory }))

        let granted = SystemPermissionService.evaluateFullDiskAccess(targets: targets) { target in
            target.path.hasSuffix("Library/Safari") ? .accessible : .permissionDenied
        }
        #expect(granted == .granted)

        let denied = SystemPermissionService.evaluateFullDiskAccess(targets: targets) { target in
            target.path.hasSuffix("TCC.db") ? .permissionDenied : .unavailable
        }
        #expect(denied == .notGranted)

        let unknown = SystemPermissionService.evaluateFullDiskAccess(targets: targets) { _ in
            .unavailable
        }
        #expect(unknown == .unknown)
    }

    @Test @MainActor func permissionDragStartsAnywhereOnTheAppRow() throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 436, height: 132))
        let row = AppBundleDragNSView(bundleURL: Bundle.main.bundleURL, appName: "Tarsier")
        row.frame = NSRect(x: 54, y: 44, width: 368, height: 44)
        container.addSubview(row)
        container.layoutSubtreeIfNeeded()

        // 图标、名称、提示和把手都必须保留拖拽条的首击行为。
        try #require(!row.subviews.isEmpty)
        for part in row.subviews {
            let point = NSPoint(x: part.frame.midX, y: part.frame.midY)
            let hit = try #require(container.hitTest(row.convert(point, to: container)))
            #expect(hit === row)
            #expect(!hit.mouseDownCanMoveWindow)
            #expect(hit.acceptsFirstMouse(for: nil))
        }
        #expect(container.hitTest(NSPoint(x: row.frame.midX, y: row.frame.midY)) === row)
        #expect(container.hitTest(.zero) !== row)
        row.isHidden = true
        #expect(container.hitTest(NSPoint(x: row.frame.midX, y: row.frame.midY)) !== row)
    }

    @Test @MainActor func permissionDragFeedbackSeparatesDropFromGrant() {
        let model = PermissionDragGuideWindowController.GuideModel()
        model.prepare(for: .fullDiskAccess)
        let initialHint = model.dragHint
        #expect(model.needsRelaunchCue)
        #expect(model.appBundleURL == Bundle.main.bundleURL.standardizedFileURL)

        for operation in [NSDragOperation.copy, .link, .generic] {
            model.statusNote = "previous attempt"
            model.beginDrag()
            #expect(model.dragState == .dragging)
            #expect(model.statusNote == nil)
            model.endDrag(operation)
            #expect(model.dragState == .dropped)
            #expect(!model.isGrantedBannerVisible)
            let droppedHint = model.dragHint
            #expect(droppedHint != initialHint)

            model.beginDrag()
            model.endDrag([])
            #expect(model.dragState == .notAccepted)
            #expect(!model.isGrantedBannerVisible)
            #expect(model.dragHint != initialHint && model.dragHint != droppedHint)
            #expect(model.dragHint.contains("+"))
        }

        model.beginDrag()
        model.prepare(for: .fullDiskAccess)
        model.endDrag(.copy)
        #expect(model.dragState == .ready)
        #expect(model.dragHint == initialHint)
    }

    @Test func permissionDragGuideLayoutConvertsCoordinatesAndClampsToScreen() {
        // CoreGraphics (y向下) -> AppKit (y向上)
        let cgRect = CGRect(x: 200, y: 120, width: 715, height: 640)
        let appKitRect = PermissionDragGuideLayout.convertCGWindowRectToAppKit(cgRect, primaryScreenHeight: 1080)
        #expect(appKitRect == NSRect(x: 200, y: 320, width: 715, height: 640))

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = NSSize(width: 484, height: 236)
        let origin = PermissionDragGuideLayout.calculatePanelOrigin(
            settingsWindowRect: appKitRect,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        let cardOriginX = origin.x + PermissionDragGuideLayout.shadowPadding
        // 保留系统设置底部添加/移除按钮的点击空间，包括透明的浮窗边缘。
        #expect(origin.y >= appKitRect.minY + 48)
        #expect(origin.y + panelSize.height < appKitRect.maxY)
        #expect(cardOriginX > appKitRect.minX + PermissionDragGuideLayout.defaultSidebarWidth)

        // 极端靠边位置仍应被安全裁剪回屏幕可见区
        let offscreenSettings = NSRect(x: 1300, y: -200, width: 420, height: 300)
        let clampedOrigin = PermissionDragGuideLayout.calculatePanelOrigin(
            settingsWindowRect: offscreenSettings,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        let clampedCardX = clampedOrigin.x + PermissionDragGuideLayout.shadowPadding
        let clampedCardY = clampedOrigin.y + PermissionDragGuideLayout.shadowPadding
        #expect(clampedCardX + PermissionDragGuideLayout.cardWidth <= screen.maxX - 12 + 0.01)
        #expect(clampedCardY >= screen.minY + 12 - 0.01)
    }

    @Test func proxyFailuresDoNotLookLikeDisabledProxies() {
        #expect(throws: SystemMaintenanceExecutor.ProxyReadError.self) {
            try SystemMaintenanceExecutor.inspectSystemProxies { args in
                if args.first == "-listallnetworkservices" { return "Wi-Fi" }
                return "Unable to read"
            }
        }
        #expect(throws: SystemMaintenanceExecutor.ProxyReadError.self) {
            try SystemMaintenanceExecutor.inspectSystemProxies { _ in throw SystemMaintenanceExecutor.ProxyReadError.failed("Denied") }
        }
    }

    @Test func processRunnerDrainsLargeOutputAndEnforcesDeadline() {
        let output = SystemToolCommandRunner.run("/usr/bin/seq", arguments: ["1", "60000"], timeout: 5)
        #expect(output.exitCode == 0)
        #expect(output.stdout.hasSuffix("60000"))
        let timed = SystemToolCommandRunner.run("/bin/sleep", arguments: ["1"], timeout: 0.05)
        #expect(timed.exitCode == -2)
    }

    @Test func keyLockHelperFreezePolicyPreservesCDHashAcrossMainAppUpdates() throws {
        // 未安装或二进制缺失时需要释放
        #expect(KeyLockProtocol.shouldInstallOrUpgradeHelper(installedVersion: nil, bundledVersion: "1", installedBinaryExists: false))
        #expect(KeyLockProtocol.shouldInstallOrUpgradeHelper(installedVersion: "1", bundledVersion: "1", installedBinaryExists: false))
        // 同版本已安装时严格不覆盖（保留 CDHash 与 macOS TCC 授权）
        #expect(!KeyLockProtocol.shouldInstallOrUpgradeHelper(installedVersion: "1", bundledVersion: "1", installedBinaryExists: true))
        #expect(!KeyLockProtocol.shouldInstallOrUpgradeHelper(installedVersion: "2", bundledVersion: "1", installedBinaryExists: true))
        // 仅当独立助手版本明确递增时才升级替换
        #expect(KeyLockProtocol.shouldInstallOrUpgradeHelper(installedVersion: "1", bundledVersion: "2", installedBinaryExists: true))

        // 命令与状态载荷 JSON 往返一致
        let cmd = KeyLockCommandPayload(action: .lock, durationSeconds: 60, languageCode: "zh", appearance: "dark", requestID: "req-1", timestamp: 1234)
        let decodedCmd = try JSONDecoder().decode(KeyLockCommandPayload.self, from: JSONEncoder().encode(cmd))
        #expect(decodedCmd == cmd)

        let state = KeyLockStatePayload(
            isLocked: true,
            blockedKeyCount: 5,
            expiresAtEpoch: 9999,
            accessibilityGranted: true,
            inputMonitoringGranted: false,
            helperPID: 4321,
            helperVersion: "1",
            lastRequestID: "req-1",
            lastError: nil,
            updatedAtEpoch: 1235
        )
        let decodedState = try JSONDecoder().decode(KeyLockStatePayload.self, from: JSONEncoder().encode(state))
        #expect(decodedState == state)
    }

    @Test func ejectVolumesAggregatesSuccessesAndClassifiesBusyFailures() {
        let emptyReport = SystemMaintenanceExecutor.ejectVolumes([])
        #expect(emptyReport.attemptedCount == 0)
        #expect(emptyReport.ejectedNames.isEmpty)
        #expect(emptyReport.failures.isEmpty)
        #expect(SystemMaintenanceExecutor.outcomeForEjectReport(emptyReport).isSuccess)

        let volumes = [
            ExternalVolumeSummary(name: "Backup", mountPath: "/Volumes/Backup", fileSystemType: "APFS", totalBytes: 1_000_000_000, isNetworkVolume: false),
            ExternalVolumeSummary(name: "USB", mountPath: "/Volumes/USB", fileSystemType: "ExFAT", totalBytes: 2_000_000_000, isNetworkVolume: false),
            ExternalVolumeSummary(name: "Installer", mountPath: "/Volumes/Installer", fileSystemType: "HFS+", totalBytes: 500_000_000, isNetworkVolume: false)
        ]

        let allOK = SystemMaintenanceExecutor.ejectVolumes(volumes) { _ in .success(()) }
        #expect(allOK.attemptedCount == 3)
        #expect(allOK.ejectedNames == ["Backup", "USB", "Installer"])
        #expect(allOK.failures.isEmpty)
        #expect(SystemMaintenanceExecutor.outcomeForEjectReport(allOK).isSuccess)

        let mixed = SystemMaintenanceExecutor.ejectVolumes(volumes) { path in
            if path == "/Volumes/USB" {
                return .failure(NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY), userInfo: [NSLocalizedDescriptionKey: "Resource busy"]))
            }
            if path == "/Volumes/Installer" {
                return .failure(NSError(domain: "TestError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown error"]))
            }
            return .success(())
        }
        #expect(mixed.ejectedNames == ["Backup"])
        #expect(mixed.failures.count == 2)
        #expect(mixed.failures.first(where: { $0.mountPath == "/Volumes/USB" })?.isBusy == true)
        #expect(mixed.failures.first(where: { $0.mountPath == "/Volumes/Installer" })?.isBusy == false)
        #expect(!SystemMaintenanceExecutor.outcomeForEjectReport(mixed).isSuccess)

        let inUseText = SystemMaintenanceExecutor.classifyEjectError(
            NSError(domain: "NSCocoaErrorDomain", code: 0, userInfo: [NSLocalizedDescriptionKey: "The volume is currently in use"])
        )
        #expect(inUseText.isBusy)
    }

    @Test func sleepAssertionAndWakeLogParsersHandleRealMacOSOutput() {
        let noAssertions = """
        2026-12-21 21:37:12 +0800
        No assertions.
        No kernel assertions.
        """
        #expect(SystemMaintenanceExecutor.parsePmsetAssertionsOutput(noAssertions).isEmpty)

        let assertionsOutput = """
        Listed by owning process:
           pid 412(WindowServer): [0x0000123400098765] 00:05:12 PreventUserIdleDisplaySleep named: "com.apple.windowserver.active"
           pid 888(caffeinate): [0x0000222200012345] 01:10:00 PreventUserIdleSystemSleep named: "Long build"
           pid 999(helper): [0x0000333300012345] 00:01:00 UserIsActive named: "Ignore non-sleep"
        """
        let parsed = SystemMaintenanceExecutor.parsePmsetAssertionsOutput(assertionsOutput)
        #expect(parsed.count == 2)
        #expect(parsed[0].pid == 412)
        #expect(parsed[0].blocksDisplaySleep)
        #expect(parsed[0].blocksSystemSleep)
        #expect(parsed[0].reason == "com.apple.windowserver.active")
        #expect(parsed[1].pid == 888)
        #expect(!parsed[1].blocksDisplaySleep)
        #expect(parsed[1].blocksSystemSleep)
        #expect(parsed[1].reason == "Long build")

        let wakeLog = """
        2026-12-21 08:00:00 +0800 Sleep               Entering Sleep state due to 'Idle Sleep': Using Batt
        2026-12-21 08:15:10 +0800 DarkWake            DarkWake from Deep Idle [CDNP] : due to RTC/Maintenance
        2026-12-21 08:30:22 +0800 Wake                Wake from Deep Idle [CDNVA] : due to EC.LidOpen/Lid Open
        2026-12-21 09:00:00 +0800 Sleep               Entering Sleep state due to 'Clamshell Sleep': Using AC
        2026-12-21 09:05:00 +0800 Assertions          PID 123(powerd) Created InternalPreventSleep
        """
        let events = SystemMaintenanceExecutor.parsePmsetWakeLog(wakeLog, limit: 3)
        #expect(events.count == 3)
        #expect(events[0].kind == .sleep)
        #expect(events[0].timestampText == "2026-12-21 09:00:00")
        #expect(events[1].kind == .wake)
        #expect(events[1].reason.contains("LidOpen"))
        #expect(events[2].kind == .darkWake)
    }

    @Test func resetQuickLookHandlesSuccessAndPartialFailure() {
        var calls: [[String]] = []
        let ok = SystemMaintenanceExecutor.resetQuickLook { path, args, _ in
            #expect(path == "/usr/bin/qlmanage")
            calls.append(args)
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(ok.isSuccess)
        #expect(calls == [["-r"], ["-r", "cache"]])

        let failServer = SystemMaintenanceExecutor.resetQuickLook { _, args, _ in
            if args == ["-r"] {
                return ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "server busy")
            }
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(!failServer.isSuccess)

        let failCache = SystemMaintenanceExecutor.resetQuickLook { _, args, _ in
            if args == ["-r", "cache"] {
                return ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "cache error")
            }
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(!failCache.isSuccess)
    }

    @Test func quarantineParsersAndSystemPathGuardWorkSafely() {
        let standard = SystemMaintenanceExecutor.parseQuarantineValue("0181;6580a2b0;Safari;12345678-ABCD-EF01-2345-6789ABCDEF01")
        #expect(standard.agent == "Safari")
        #expect(standard.timestamp == Date(timeIntervalSince1970: TimeInterval(0x6580a2b0)))

        let recursiveLine = SystemMaintenanceExecutor.parseQuarantineValue("Contents/MacOS/App: 0083;6580a2b0;Chrome;UUID")
        #expect(recursiveLine.agent == "Chrome")
        #expect(recursiveLine.timestamp != nil)

        let missingAgent = SystemMaintenanceExecutor.parseQuarantineValue("0081;6580a2b0;;UUID")
        #expect(missingAgent.agent == nil)
        #expect(missingAgent.timestamp != nil)

        let malformed = SystemMaintenanceExecutor.parseQuarantineValue("not-a-quarantine-value")
        #expect(malformed.agent == nil)
        #expect(malformed.timestamp == nil)

        #expect(SystemMaintenanceExecutor.parseCodeSignSummary("Authority=Developer ID Application: Example Corp (TEAMID)") == "Developer ID Application: Example Corp (TEAMID)")
        #expect(SystemMaintenanceExecutor.parseCodeSignSummary("Signature=adhoc\nIdentifier=com.example.app") == "Ad-hoc (临时签名)")
        #expect(SystemMaintenanceExecutor.parseCodeSignSummary("/Applications/Test.app: code object is not signed at all") == "Unsigned (未签名)")

        #expect(SystemMaintenanceExecutor.isProtectedQuarantineTarget("/"))
        #expect(SystemMaintenanceExecutor.isProtectedQuarantineTarget("/System"))
        #expect(SystemMaintenanceExecutor.isProtectedQuarantineTarget("/System/Applications/Safari.app"))
        #expect(SystemMaintenanceExecutor.isProtectedQuarantineTarget("/usr/bin/ls"))
        #expect(SystemMaintenanceExecutor.isProtectedQuarantineTarget("/Library/Apple/System"))
        #expect(!SystemMaintenanceExecutor.isProtectedQuarantineTarget("/Applications/Foo.app"))

        var invoked = false
        let refused = SystemMaintenanceExecutor.clearQuarantine(
            at: "/System/Applications/Safari.app",
            run: { _, _, _ in
                invoked = true
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            },
            fileExists: { _ in true }
        )
        #expect(!refused.isSuccess)
        #expect(!invoked)
    }

    @Test func dsStorePreferencesAndDirectoryCleanerWorkSafely() throws {
        let prefs = SystemMaintenanceExecutor.readDSStorePreferences { _, args, _ in
            if args.contains("DSDontWriteUSBStores") {
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "1", stderr: "")
            }
            return ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "not found")
        }
        #expect(prefs.dontWriteUSBStores)
        #expect(!prefs.dontWriteNetworkStores)

        let badKey = SystemMaintenanceExecutor.setDSStorePreference(key: "BadKey", enabled: true) { _, _, _ in
            ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(!badKey.isSuccess)

        var wroteArgs: [String] = []
        let okWrite = SystemMaintenanceExecutor.setDSStorePreference(key: SystemMaintenanceExecutor.dsStoreNetworkKey, enabled: true) { _, args, _ in
            wroteArgs = args
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(okWrite.isSuccess)
        #expect(wroteArgs == ["write", "com.apple.desktopservices", "DSDontWriteNetworkStores", "-bool", "true"])

        let fm = FileManager.default
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tarsier-dsstore-test-\(UUID().uuidString)", isDirectory: true)
        let outsideDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tarsier-dsstore-outside-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: tempRoot)
            try? fm.removeItem(at: outsideDir)
        }

        let nested = tempRoot.appendingPathComponent("sub/folder", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let ds1 = tempRoot.appendingPathComponent(".DS_Store")
        let ds2 = nested.appendingPathComponent(".DS_Store")
        let keepFile = nested.appendingPathComponent("README.md")
        let outsideDS = outsideDir.appendingPathComponent(".DS_Store")
        try Data("abcd".utf8).write(to: ds1)
        try Data("123456".utf8).write(to: ds2)
        try Data("hello".utf8).write(to: keepFile)
        try Data("outside".utf8).write(to: outsideDS)

        // Create symlink pointing outside; scanner must not descend into it.
        let symlinkURL = tempRoot.appendingPathComponent("link-out")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideDir)

        let scan = try #require(SystemMaintenanceExecutor.scanDSStores(in: tempRoot.path))
        #expect(!scan.isProtectedSystemPath)
        #expect(scan.filePaths.count == 2)
        #expect(scan.totalBytes == 10)
        #expect(!scan.filePaths.contains(outsideDS.path))

        let cleanOutcome = SystemMaintenanceExecutor.cleanDSStores(paths: scan.filePaths, directoryPath: tempRoot.path)
        #expect(cleanOutcome.isSuccess)
        #expect(!fm.fileExists(atPath: ds1.path))
        #expect(!fm.fileExists(atPath: ds2.path))
        #expect(fm.fileExists(atPath: keepFile.path))
        #expect(fm.fileExists(atPath: outsideDS.path))

        let protectedScan = try #require(SystemMaintenanceExecutor.scanDSStores(in: "/System/Library"))
        #expect(protectedScan.isProtectedSystemPath)
        #expect(protectedScan.filePaths.isEmpty)
        #expect(!SystemMaintenanceExecutor.cleanDSStores(paths: ["/System/Library/.DS_Store"], directoryPath: "/System/Library").isSuccess)
    }

    @Test func networkSnapshotAndPingParsersHandleRealMacOSOutput() {
        let routeOut = """
           route to: default
        destination: default
               mask: default
            gateway: 192.168.1.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
        """
        let route = SystemMaintenanceExecutor.parseDefaultRoute(routeOut)
        #expect(route.interface == "en0")
        #expect(route.gateway == "192.168.1.1")

        let dnsOut = """
        DNS configuration

        resolver #1
          nameserver[0] : 192.168.1.1
          nameserver[1] : 1.1.1.1
          nameserver[2] : 192.168.1.1
          if_index : 6 (en0)

        resolver #2
          domain   : local
          nameserver[0] : 10.0.0.1
        """
        #expect(SystemMaintenanceExecutor.parseScutilDNS(dnsOut) == ["192.168.1.1", "1.1.1.1"])

        let pingOut = "64 bytes from 192.168.1.1: icmp_seq=0 ttl=64 time=3.742 ms"
        #expect(SystemMaintenanceExecutor.parsePingLatencyMs(pingOut) == 4)
        #expect(SystemMaintenanceExecutor.parsePingLatencyMs("Request timeout for icmp_seq 0") == nil)

        func stage(_ id: String, _ status: ConnectivityStageResult.Status) -> ConnectivityStageResult {
            ConnectivityStageResult(id: id, titleZh: id, titleEn: id, status: status, latencyMs: nil, detailZh: "", detailEn: "")
        }
        #expect(SystemMaintenanceExecutor.summarizeConnectivityProbe(stages: [
            stage("gateway", .passed), stage("dns", .passed), stage("external", .passed)
        ]).allPassed)
        #expect(!SystemMaintenanceExecutor.summarizeConnectivityProbe(stages: [
            stage("gateway", .failed), stage("dns", .failed), stage("external", .skipped)
        ]).allPassed)
        #expect(SystemMaintenanceExecutor.summarizeConnectivityProbe(stages: [
            stage("gateway", .passed), stage("dns", .failed), stage("external", .skipped)
        ]).summaryZh.contains("DNS"))
        #expect(SystemMaintenanceExecutor.summarizeConnectivityProbe(stages: [
            stage("gateway", .passed), stage("dns", .passed), stage("external", .failed)
        ]).summaryZh.contains("443"))
    }

    @MainActor
    @Test func appearanceAndDisplaySleepCommandsWorkCorrectly() {
        #expect(SystemMaintenanceExecutor.parseSystemDarkModeOutput(exitCode: 0, stdout: "Dark\n"))
        #expect(!SystemMaintenanceExecutor.parseSystemDarkModeOutput(exitCode: 0, stdout: "Light"))
        #expect(!SystemMaintenanceExecutor.parseSystemDarkModeOutput(exitCode: 1, stdout: "The domain/default pair does not exist"))

        let okTheme = SystemMaintenanceExecutor.setSystemDarkMode(true) { path, args, _ in
            #expect(path == "/usr/bin/osascript")
            #expect(args.last?.contains("set dark mode to true") == true)
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(okTheme.isSuccess)

        let deniedTheme = SystemMaintenanceExecutor.setSystemDarkMode(false) { _, _, _ in
            ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "Not authorized to send Apple events to System Events. (-1743)")
        }
        #expect(!deniedTheme.isSuccess)
        #expect(deniedTheme.localizedMessage.contains("自动化") || deniedTheme.localizedMessage.contains("Automation"))

        let okSleep = SystemMaintenanceExecutor.sleepDisplayNow(delaySeconds: 0) { path, args, _ in
            #expect(path == "/usr/bin/pmset")
            #expect(args == ["displaysleepnow"])
            return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
        #expect(okSleep.isSuccess)

        let failSleep = SystemMaintenanceExecutor.sleepDisplayNow(delaySeconds: 0) { _, _, _ in
            ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "pmset error")
        }
        #expect(!failSleep.isSuccess)
    }

    @Test func rebuildLaunchServicesUsesGCAndRescanWithoutRemovedKillFlag() {
        var calls: [(path: String, args: [String])] = []
        let ok = SystemMaintenanceExecutor.rebuildLaunchServices(
            run: { path, args, _ in
                calls.append((path, args))
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            },
            isExecutable: { _ in true }
        )
        #expect(ok.isSuccess)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { !$0.args.contains("-kill") })
        #expect(calls[0].args == ["-gc"])
        #expect(calls[1].args == ["-r", "-all", "local,system,user"])
        #expect(calls[2].path == "/usr/bin/killall" && calls[2].args == ["Finder"])

        let failGC = SystemMaintenanceExecutor.rebuildLaunchServices(
            run: { _, args, _ in
                if args == ["-gc"] {
                    return ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "gc failed")
                }
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            },
            isExecutable: { _ in true }
        )
        #expect(!failGC.isSuccess)

        let failRescan = SystemMaintenanceExecutor.rebuildLaunchServices(
            run: { _, args, _ in
                if args.contains("-all") {
                    return ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "rescan failed")
                }
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            },
            isExecutable: { _ in true }
        )
        #expect(!failRescan.isSuccess)
    }

    @Test func lockScreenAndScreenTestPatternHelpersWorkCorrectly() {
        var fallbackCalled = false
        let directOK = SystemMaintenanceExecutor.lockScreenNow(
            invokeLock: { true },
            run: { _, _, _ in
                fallbackCalled = true
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            }
        )
        #expect(directOK.isSuccess)
        #expect(!fallbackCalled)

        let fallbackOK = SystemMaintenanceExecutor.lockScreenNow(
            invokeLock: { false },
            run: { path, args, _ in
                fallbackCalled = true
                #expect(path == "/usr/bin/osascript")
                #expect(args.last?.contains("keystroke \"q\"") == true)
                return ToolProcess.CommandOutput(exitCode: 0, stdout: "", stderr: "")
            }
        )
        #expect(fallbackOK.isSuccess)
        #expect(fallbackCalled)

        let bothFail = SystemMaintenanceExecutor.lockScreenNow(
            invokeLock: { false },
            run: { _, _, _ in
                ToolProcess.CommandOutput(exitCode: 1, stdout: "", stderr: "not allowed")
            }
        )
        #expect(!bothFail.isSuccess)

        let all = ScreenTestPattern.allCases
        #expect(all.count == 9)
        #expect(all.last?.next() == all.first)
        #expect(all.first?.previous() == all.last)
        #expect(ScreenTestPattern.pureRed.next() == .pureGreen)
        #expect(ScreenTestPattern.pureGreen.previous() == .pureRed)
    }

    @MainActor
    @Test func screenTestOverlayControllerCancelsPendingPresentationOnClose() {
        let controller = ScreenTestOverlayController()
        var states: [Bool] = []
        controller.onStateChange = { [weak controller] in
            if let controller {
                states.append(controller.isActive)
            }
        }

        #expect(!controller.isActive)

        guard !NSScreen.screens.isEmpty else {
            controller.show()
            #expect(!controller.isActive)
            controller.close()
            #expect(!controller.isActive)
            return
        }

        controller.show()
        #expect(controller.isActive)
        #expect(states == [true])

        controller.close()
        #expect(!controller.isActive)
        #expect(states == [true, false])

        // Let the queued async presentation block execute and verify close() cancelled it.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(!controller.isActive)
        #expect(states == [true, false])
    }

    @Test func screenCleaningBlackoutPolicyDecisionsAndRevealThreshold() {
        // 已在黑屏中时再次点击总是退出黑屏
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: true,
                isKeyboardLocked: false,
                accessibilityStatus: .notGranted
            ) == .stopBlackout
        )
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: true,
                isKeyboardLocked: true,
                accessibilityStatus: .granted
            ) == .stopBlackout
        )

        // 已锁定键盘时进入黑屏：保留现有键盘锁
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: false,
                isKeyboardLocked: true,
                accessibilityStatus: .granted
            ) == .showBlackoutKeepingExistingLock
        )
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: false,
                isKeyboardLocked: true,
                accessibilityStatus: .unknown
            ) == .showBlackoutKeepingExistingLock
        )

        // 未锁键盘且已授权辅助功能：同时锁定键盘并开启黑屏
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: false,
                isKeyboardLocked: false,
                accessibilityStatus: .granted
            ) == .startKeyboardLockAndShowBlackout
        )

        // 未锁键盘且未授权辅助功能：平滑降级为纯黑屏擦屏
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: false,
                isKeyboardLocked: false,
                accessibilityStatus: .notGranted
            ) == .showBlackoutOnlyWithoutKeyboardLock
        )
        #expect(
            ScreenCleaningBlackoutPolicy.launchAction(
                isBlackoutActive: false,
                isKeyboardLocked: false,
                accessibilityStatus: .unknown
            ) == .showBlackoutOnlyWithoutKeyboardLock
        )

        // 指针防抖阈值校验
        let origin = NSPoint(x: 400, y: 300)
        #expect(ScreenCleaningBlackoutPolicy.shouldRevealHUD(from: nil, to: origin))
        #expect(!ScreenCleaningBlackoutPolicy.shouldRevealHUD(from: origin, to: NSPoint(x: 405, y: 305)))
        #expect(ScreenCleaningBlackoutPolicy.shouldRevealHUD(from: origin, to: NSPoint(x: 418, y: 300)))
        #expect(ScreenCleaningBlackoutPolicy.shouldRevealHUD(from: origin, to: NSPoint(x: 413, y: 313)))

        // 确认 TarsierKeyLock v1 冻结版本未被修改，避免老用户辅助功能权限失效
        #expect(KeyLockProtocol.helperVersion == "1")
    }

    @MainActor
    @Test func screenCleaningBlackoutOverlayControllerCancelsPendingPresentationOnClose() {
        let controller = ScreenCleaningBlackoutOverlayController()
        var states: [Bool] = []
        controller.onStateChange = { [weak controller] in
            if let controller {
                states.append(controller.isActive)
            }
        }

        #expect(!controller.isActive)

        guard !NSScreen.screens.isEmpty else {
            controller.show(isKeyboardLocked: false, blockedCount: 0, remainingSeconds: nil)
            #expect(!controller.isActive)
            controller.close()
            #expect(!controller.isActive)
            return
        }

        controller.show(isKeyboardLocked: true, blockedCount: 3, remainingSeconds: 45)
        #expect(controller.isActive)
        #expect(states == [true])

        controller.close()
        #expect(!controller.isActive)
        #expect(states == [true, false])

        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(!controller.isActive)
        #expect(states == [true, false])
    }
}
