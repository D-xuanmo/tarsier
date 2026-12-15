import Foundation
import Testing
@testable import Tarsier
@testable import TarsierFanCore

struct FanHelperTests {
    @Test func commandRoundTripAndStrictValidation() {
        let valid: [FanHelperCommand] = [
            .ping,
            .autoAll,
            .autoFan(index: 0),
            .autoFan(index: 1),
            .setAllPercent(0),
            .setAllPercent(50),
            .setAllPercent(100),
            .setFanRPM(index: 0, rpm: 2800),
            .setAllFanRPMs([2200, 2400])
        ]
        for cmd in valid {
            let line = cmd.encodeLine()
            #expect(FanHelperCommand.decode(line: line) == cmd)
            #expect(FanHelperCommand.decode(arguments: cmd.cliArguments) == cmd)
        }

        let invalidLines = [
            "",
            "   ",
            "shell rm -rf /",
            "auto -1",
            "auto 8",
            "auto 0 extra",
            "set-percent -5",
            "set-percent 101",
            "set-percent nan",
            "set-percent inf",
            "set-rpm 9 3000",
            "set-rpm 0 -100",
            "set-rpm 0 99999",
            "set-all-rpm ",
            "set-all-rpm 1000,2000,3000,4000,5000,6000,7000,8000,9000",
            "ping; id",
            String(repeating: "a", count: FanHelperProtocol.maxLineBytes + 10)
        ]
        for bad in invalidLines {
            #expect(FanHelperCommand.decode(line: bad) == nil, "Expected rejection for: \(bad)")
        }
    }

    @Test func responseEncodingSanitizesNewlinesAndDecodes() {
        #expect(FanHelperResponse.decode(line: FanHelperResponse.ok(version: 1).encodeLine()) == .ok(version: 1))
        let err = FanHelperResponse.error("SMC write\nfailed\r\nnow")
        let encoded = err.encodeLine()
        #expect(!encoded.contains("\n"))
        #expect(!encoded.contains("\r"))
        #expect(FanHelperResponse.decode(line: encoded) == .error("SMC write failed  now"))
        #expect(FanHelperResponse.decode(line: "GARBAGE") == nil)
    }

    @Test func launchDaemonPlistIsValidOnDemandXML() throws {
        let hash = String(repeating: "ab", count: 20)
        let xml = FanHelperProtocol.launchDaemonPlistXML(authorizedUID: 704, authorizedCDHash: hash)
        let data = try #require(xml.data(using: .utf8))
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        #expect(plist["Label"] as? String == FanHelperProtocol.label)
        #expect(plist["RunAtLoad"] == nil)
        let args = try #require(plist["ProgramArguments"] as? [String])
        #expect(args.first == FanHelperProtocol.installedHelperPath)
        let authorization = FanHelperProtocol.daemonAuthorization(arguments: Array(args.dropFirst()))
        #expect(authorization?.uid == 704)
        #expect(authorization?.cdHash == hash)
        let sockets = try #require(plist["Sockets"] as? [String: Any])
        let listener = try #require(sockets[FanHelperProtocol.socketListenerKey] as? [String: Any])
        #expect(listener["SockPathName"] as? String == FanHelperProtocol.socketPath)
        #expect(listener["SockPathOwner"] as? Int == 704)
        #expect(listener["SockPathMode"] as? Int == 0o600)
    }

    @Test func daemonRequiresAnExplicitValidAccount() {
        for args in [["--daemon"], ["--daemon", "-1"], ["--daemon", "0"],
                     ["--daemon", "4294967295"], ["--daemon", "user"], ["--daemon", "501", "502"], ["--daemon", "501"], ["--daemon", "501", String(repeating: "z", count: 40)]] {
            #expect(FanHelperProtocol.daemonAuthorization(arguments: args) == nil)
        }
    }

    @Test func unauthorizedPeerNeverReachesTheFanWriter() throws {
        // 文件属于测试账户，可以建立连接。把服务授权给另一个 UID，独立验证服务端的凭据检查。
        let path = "/tmp/tarsier-deny-\(UUID().uuidString).sock"
        let server = try #require(FanHelperSocketServer.bind(
            socketPath: path, authorizedUID: geteuid() == 501 ? 502 : 501, idleTimeoutMs: 500
        ) { _ in
            Issue.record("A command from an unauthorized peer reached the fan writer")
            return .success(())
        })
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            server.runLoop()
            done.signal()
        }
        let status = FanControlService.checkHelperStatusSync(helperPath: path, plistPath: path, socketPath: path)
        #expect(status == .accessDenied)
        let result = FanHelperSocketClient.send(.setAllPercent(50), socketPath: path)
        #expect(result == .success(.error(FanHelperProtocol.unauthorizedClient)))
        #expect(done.wait(timeout: .now() + 2) == .success)
    }

    // 这些用例是同步 socket 客户端，串行验证各旧版本以免占满 Swift 测试执行池。
    @Test(.serialized, arguments: [1, 4, 5, 6])
    func legacyHelperNeedsUpdateBeforePasswordlessUse(version: Int) throws {
        let path = "/tmp/tarsier-old-\(UUID().uuidString).sock"
        let server = try #require(FanHelperSocketServer.bind(
            socketPath: path, idleTimeoutMs: 500, helperVersion: version
        ) { _ in
            Issue.record("Checking an old helper must not write fan settings")
            return .success(())
        })
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            server.runLoop()
            done.signal()
        }
        let status = FanControlService.checkHelperStatusSync(helperPath: path, plistPath: path, socketPath: path)
        #expect(status == .needsUpdate(installedVersion: version))
        #expect(!status.isReady)
        #expect(done.wait(timeout: .now() + 2) == .success)
    }

    @Test func unixSocketClientServerEndToEnd() throws {
        let sockPath = "/tmp/tarsier-fan-test-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sockPath) }

        let lock = NSLock()
        var received: [FanHelperCommand] = []
        var shouldStop = false

        let server = try #require(
            FanHelperSocketServer.bind(
                socketPath: sockPath,
                idleTimeoutMs: 250,
                helperVersion: FanHelperProtocol.helperVersion
            ) { command in
                lock.lock()
                received.append(command)
                lock.unlock()
                if case .setFanRPM(index: 7, rpm: _) = command {
                    return .failure(SMCWriteError(message: "Fan index 7 out of range"))
                }
                return .success(())
            }
        )

        let serverDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            server.runLoop(shouldStop: {
                lock.lock()
                defer { lock.unlock() }
                return shouldStop
            })
            serverDone.signal()
        }

        let pingRes = FanHelperSocketClient.send(.ping, socketPath: sockPath, timeoutSeconds: 2.0)
        #expect(pingRes == .success(.ok(version: FanHelperProtocol.helperVersion)))

        let pctRes = FanHelperSocketClient.send(.setAllPercent(75), socketPath: sockPath, timeoutSeconds: 2.0)
        #expect(pctRes == .success(.ok(version: FanHelperProtocol.helperVersion)))

        let autoRes = FanHelperSocketClient.send(.autoAll, socketPath: sockPath, timeoutSeconds: 2.0)
        #expect(autoRes == .success(.ok(version: FanHelperProtocol.helperVersion)))

        let errRes = FanHelperSocketClient.send(.setFanRPM(index: 7, rpm: 3000), socketPath: sockPath, timeoutSeconds: 2.0)
        #expect(errRes == .success(.error("Fan index 7 out of range")))

        lock.lock()
        shouldStop = true
        let recorded = received
        lock.unlock()

        #expect(recorded == [.setAllPercent(75), .autoAll, .setFanRPM(index: 7, rpm: 3000)])
        _ = serverDone.wait(timeout: .now() + 2.0)

        let missingRes = FanHelperSocketClient.send(.ping, socketPath: "/tmp/tarsier-nonexistent-\(UUID().uuidString.prefix(8)).sock")
        if case .failure(let err) = missingRes {
            #expect(err.isUnavailable)
        } else {
            Issue.record("Expected unavailable socket error")
        }
    }

    @Test func helperStatusReflectsDiskAndSocketState() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-status-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let helperFile = tempDir.appendingPathComponent("helper").path
        let plistFile = tempDir.appendingPathComponent("daemon.plist").path
        let sockPath = "/tmp/tarsier-stat-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sockPath) }

        // 1. Neither file exists -> notInstalled
        #expect(FanControlService.checkHelperStatusSync(helperPath: helperFile, plistPath: plistFile, socketPath: sockPath) == .notInstalled)

        // 2. Only binary exists -> needsRepair
        FileManager.default.createFile(atPath: helperFile, contents: Data())
        #expect(FanControlService.checkHelperStatusSync(helperPath: helperFile, plistPath: plistFile, socketPath: sockPath) == .needsRepair)

        // 3. Both files exist, no listening socket -> needsRepair
        FileManager.default.createFile(atPath: plistFile, contents: Data())
        #expect(FanControlService.checkHelperStatusSync(helperPath: helperFile, plistPath: plistFile, socketPath: sockPath) == .needsRepair)

        // 4. Live socket with current version -> installed
        let liveServer = try #require(
            FanHelperSocketServer.bind(
                socketPath: sockPath,
                idleTimeoutMs: 250,
                helperVersion: FanHelperProtocol.helperVersion,
                executor: { _ in .success(()) }
            )
        )
        let done = DispatchSemaphore(value: 0)
        let stopLock = NSLock()
        var stopFlag = false
        Thread.detachNewThread {
            liveServer.runLoop(shouldStop: {
                stopLock.lock()
                defer { stopLock.unlock() }
                return stopFlag
            })
            done.signal()
        }

        #expect(
            FanControlService.checkHelperStatusSync(helperPath: helperFile, plistPath: plistFile, socketPath: sockPath)
                == .installed(version: FanHelperProtocol.helperVersion)
        )

        stopLock.lock()
        stopFlag = true
        stopLock.unlock()
        _ = done.wait(timeout: .now() + 2.0)
    }

    @Test func installAndUninstallShellCommandsQuotePathsSafely() {
        let installCmd = FanControlService.buildInstallShellCommand(
            bundledHelperPath: "/tmp/My App's Dir/TarsierFanHelper",
            tempPlistPath: "/tmp/test.plist", helperDigest: "helper", plistDigest: "plist"
        )
        #expect(installCmd.contains("'/tmp/My App'\\''s Dir/TarsierFanHelper'"))
        #expect(installCmd.contains("/bin/launchctl bootstrap system"))
        #expect(!installCmd.contains("set-percent"))

        let uninstallCmd = FanControlService.buildUninstallShellCommand()
        #expect(uninstallCmd.contains("/bin/launchctl bootout system/\(FanHelperProtocol.label)"))
        #expect(uninstallCmd.contains(FanHelperProtocol.installedHelperPath))
        #expect(uninstallCmd.contains(FanHelperProtocol.launchDaemonPlistPath))
    }

    @Test func unapprovedBuildIsRejectedForTheSameAccount() throws {
        let path = "/tmp/tarsier-client-\(UUID().uuidString).sock"
        let server = try #require(FanHelperSocketServer.bind(
            socketPath: path, authorizedCDHash: String(repeating: "0", count: 40), idleTimeoutMs: 300
        ) { _ in
            Issue.record("Unapproved client reached the executor")
            return .success(())
        })
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            server.runLoop()
            done.signal()
        }
        let result = FanHelperSocketClient.send(.ping, socketPath: path)
        #expect(result == .success(.error(FanHelperProtocol.unauthorizedBuild)))
        #expect(done.wait(timeout: .now() + 2) == .success)
    }
}
