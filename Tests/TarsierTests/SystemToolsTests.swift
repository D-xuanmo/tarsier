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
        #expect(SystemToolRegistry.allTools.count == 13)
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

    @Test func permissionDragGuideLayoutConvertsCoordinatesAndClampsToScreen() {
        // CoreGraphics (y向下) -> AppKit (y向上)
        let cgRect = CGRect(x: 200, y: 120, width: 715, height: 640)
        let appKitRect = PermissionDragGuideLayout.convertCGWindowRectToAppKit(cgRect, primaryScreenHeight: 1080)
        #expect(appKitRect == NSRect(x: 200, y: 320, width: 715, height: 640))

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = NSSize(width: 484, height: 212)
        let origin = PermissionDragGuideLayout.calculatePanelOrigin(
            settingsWindowRect: appKitRect,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        let cardOriginX = origin.x + PermissionDragGuideLayout.shadowPadding
        let cardOriginY = origin.y + PermissionDragGuideLayout.shadowPadding
        // 贴合在系统设置右侧列表底部
        #expect(cardOriginY == appKitRect.minY + 14)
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
}
