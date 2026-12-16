import Foundation
import Testing
@testable import Tarsier

struct ProcessTerminationTests {
    @Test func sendSignalRejectsProtectedAndInvalidPids() {
        #expect(ProcessCollector.sendSignal(pid: -1, force: true) == .failed(EINVAL))
        #expect(ProcessCollector.sendSignal(pid: 0, force: true) == .failed(EINVAL))
        #expect(ProcessCollector.sendSignal(pid: 1, force: false) == .failed(EINVAL))
        #expect(ProcessCollector.sendSignal(pid: 1, force: true) == .failed(EINVAL))
        #expect(ProcessCollector.sendSignal(pid: 999_999, force: false) == .notFound)
    }

    @Test func sanitizedPrivilegedPidsFiltersUnsafeValuesAndPreservesOrder() {
        let input: [Int32] = [-10, 0, 1, 502, 410, 502, 1, 300, 410]
        #expect(ProcessCollector.sanitizedPrivilegedPids(input) == [502, 410, 300])
        #expect(ProcessCollector.buildPrivilegedKillShellCommand(pids: [-1, 0, 1], force: true) == nil)
    }

    @Test func buildPrivilegedKillShellCommandUsesExpectedSignalAndExecutesCleanly() throws {
        let termCmd = try #require(ProcessCollector.buildPrivilegedKillShellCommand(pids: [43078, 43076], force: false))
        #expect(termCmd.contains("/bin/kill -TERM"))
        #expect(termCmd.contains("for p in 43078 43076;"))

        let killCmd = try #require(ProcessCollector.buildPrivilegedKillShellCommand(pids: [43076], force: true))
        #expect(killCmd.contains("/bin/kill -KILL"))

        // 真实运行生成的 shell 脚本（不走提权），验证缺失 PID 与真实子进程都能被准确计数
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let childPid = child.processIdentifier
        defer {
            if child.isRunning {
                kill(childPid, SIGKILL)
            }
            child.waitUntilExit()
        }

        let liveCmd = try #require(ProcessCollector.buildPrivilegedKillShellCommand(pids: [childPid, 999_999], force: true))
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", liveCmd]
        let outPipe = Pipe()
        sh.standardOutput = outPipe
        try sh.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        sh.waitUntilExit()

        #expect(sh.terminationStatus == 0)
        let output = String(data: outData, encoding: .utf8) ?? ""
        let stats = ProcessCollector.parsePrivilegedKillOutput(output)
        #expect(stats == ProcessCollector.PrivilegedTerminationStats(killedCount: 1, deniedCount: 0, missingCount: 1))
    }

    @Test func parsePrivilegedKillOutputHandlesWhitespaceAndRejectsMalformed() {
        #expect(
            ProcessCollector.parsePrivilegedKillOutput("KILLED=2 DENIED=1 MISSING=0\r\n")
                == ProcessCollector.PrivilegedTerminationStats(killedCount: 2, deniedCount: 1, missingCount: 0)
        )
        #expect(
            ProcessCollector.parsePrivilegedKillOutput("  KILLED=0   DENIED=0   MISSING=3  ")
                == ProcessCollector.PrivilegedTerminationStats(killedCount: 0, deniedCount: 0, missingCount: 3)
        )
        #expect(ProcessCollector.parsePrivilegedKillOutput("KILLED=1 DENIED=0") == nil)
        #expect(ProcessCollector.parsePrivilegedKillOutput("KILLED=-1 DENIED=0 MISSING=0") == nil)
        #expect(ProcessCollector.parsePrivilegedKillOutput("") == nil)
    }

    @Test func appleScriptEscapingSanitizesQuotesBackslashesAndNewlines() {
        let dirtyPrompt = "Quit \"Bad\\App\"\nwith\rnewline"
        let escaped = ProcessCollector.escapeAppleScript(dirtyPrompt)
        #expect(escaped == "Quit \\\"Bad\\\\App\\\" with newline")
        #expect(!escaped.contains("\n"))
        #expect(!escaped.contains("\r"))

        let script = ProcessCollector.buildPrivilegedKillAppleScript(
            shellCommand: "echo \"KILLED=1\"",
            prompt: dirtyPrompt
        )
        #expect(script.contains("with administrator privileges"))
        #expect(script.contains("with prompt \"Quit \\\"Bad\\\\App\\\" with newline\""))
        #expect(!script.contains("\n"))
        #expect(!script.contains("\r"))
    }

    @Test func collectProcessTreePidsOrdersChildrenBeforeParent() {
        let makeProc: (Int32, Int32) -> ProcessItem = { pid, ppid in
            ProcessItem(
                pid: pid,
                ppid: ppid,
                uid: 0,
                user: "root",
                name: "p\(pid)",
                appName: "p\(pid)",
                bundlePath: nil,
                executablePath: "/usr/bin/p\(pid)",
                cpuPercent: 0,
                memoryBytes: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                architecture: .apple,
                isEfficiencyMode: false,
                niceValue: 0,
                threadCount: 1,
                handleCount: 1
            )
        }
        let all = [
            makeProc(100, 1),
            makeProc(200, 100),
            makeProc(300, 200),
            makeProc(201, 100)
        ]
        let order = ProcessCollector.collectProcessTreePids(rootPid: 100, allProcesses: all)
        #expect(order.last == 100)
        #expect(Set(order) == Set([100, 200, 201, 300]))
        if let grandChildIdx = order.firstIndex(of: 300), let childIdx = order.firstIndex(of: 200) {
            #expect(grandChildIdx < childIdx)
        } else {
            Issue.record("Expected both 300 and 200 in process tree order")
        }
        #expect(ProcessCollector.collectProcessTreePids(rootPid: 1, allProcesses: all).isEmpty)
    }

    @Test func livenessAndSurvivorVerificationDetectTermIgnoringProcessAndRespectStartTimeKey() throws {
        // 启动一个忽略 SIGTERM 的子进程，模拟死锁/拦截 SIGTERM 的真实场景
        let stubborn = Process()
        stubborn.executableURL = URL(fileURLWithPath: "/bin/sh")
        stubborn.arguments = ["-c", "trap '' TERM; sleep 30"]
        try stubborn.run()
        let pid = stubborn.processIdentifier
        defer {
            if stubborn.isRunning {
                kill(pid, SIGKILL)
            }
            stubborn.waitUntilExit()
        }

        // 等待 sh 安装好 trap
        usleep(120_000)

        let startKey = try #require(ProcessCollector.processStartTimeKey(pid: pid))
        #expect(startKey != 0)
        #expect(ProcessCollector.isProcessAlive(pid: pid, expectedStartTimeKey: startKey))
        #expect(!ProcessCollector.isProcessAlive(pid: pid, expectedStartTimeKey: startKey ^ 0xFF))
        #expect(!ProcessCollector.isProcessAlive(pid: 1))
        #expect(!ProcessCollector.isProcessAlive(pid: 999_999))

        // 优雅退出 (SIGTERM) 投递成功，但进程忽略了 SIGTERM，仍应出现在存活列表
        let termOutcome = ProcessCollector.sendSignal(pid: pid, force: false)
        #expect(termOutcome == .succeeded)
        usleep(120_000)
        let identity = ProcessCollector.ProcessIdentity(pid: pid, startTimeKey: startKey)
        let survivorsAfterTerm = ProcessCollector.liveSurvivors(from: [identity])
        #expect(survivorsAfterTerm == [identity])

        // 强制结束 (SIGKILL) 必须立即终止进程
        let killOutcome = ProcessCollector.sendSignal(pid: pid, force: true)
        #expect(killOutcome == .succeeded)
        stubborn.waitUntilExit()
        #expect(!ProcessCollector.isProcessAlive(pid: pid, expectedStartTimeKey: startKey))
        #expect(ProcessCollector.liveSurvivors(from: [identity]).isEmpty)
    }

    @Test @MainActor func terminationStateTracksUnresponsiveAndPrunesExitedOrReusedPids() {
        let state = SystemMonitor.TerminationState()
        let p1 = ProcessCollector.ProcessIdentity(pid: 4001, startTimeKey: 111)
        let p2 = ProcessCollector.ProcessIdentity(pid: 4002, startTimeKey: 222)
        state.markUnresponsive([p1, p2])

        #expect(state.isUnresponsive(pid: 4001, startTimeKey: 111))
        #expect(!state.isUnresponsive(pid: 4001, startTimeKey: 999)) // PID 复用保护
        #expect(state.hasAnyUnresponsive(pids: [4002, 5000]))

        let makeProc: (Int32, UInt64) -> ProcessItem = { pid, startKey in
            ProcessItem(
                pid: pid,
                ppid: 1,
                uid: 501,
                user: "user",
                name: "p\(pid)",
                appName: "p\(pid)",
                bundlePath: nil,
                executablePath: "/usr/bin/p\(pid)",
                cpuPercent: 0,
                memoryBytes: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                architecture: .apple,
                isEfficiencyMode: false,
                niceValue: 0,
                threadCount: 1,
                handleCount: 1,
                startTimeKey: startKey
            )
        }

        // 4001 仍存活且 startTimeKey 一致，4002 已被新进程复用（startTimeKey 变化）
        state.prune(liveProcesses: [makeProc(4001, 111), makeProc(4002, 999)])
        #expect(state.isUnresponsive(pid: 4001, startTimeKey: 111))
        #expect(!state.isUnresponsive(pid: 4002))

        // 强制结束后清理
        state.clear(pids: [4001])
        #expect(!state.isUnresponsive(pid: 4001))
        #expect(state.unresponsivePids.isEmpty)
    }

    @Test func respawnDetectionIdentifiesDaemonRespawnAndIgnoresBaselineSiblings() {
        let makeProc: (Int32, Int32, String, String, UInt64) -> ProcessItem = { pid, ppid, name, execPath, startKey in
            ProcessItem(
                pid: pid,
                ppid: ppid,
                uid: 0,
                user: "root",
                name: name,
                appName: name,
                bundlePath: StartupManager.enclosingAppBundlePath(for: execPath),
                executablePath: execPath,
                cpuPercent: 0,
                memoryBytes: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                architecture: .rosetta,
                isEfficiencyMode: false,
                niceValue: 0,
                threadCount: 1,
                handleCount: 1,
                startTimeKey: startKey
            )
        }

        let ecExec = "/Applications/EasyConnect.app/Contents/Resources/bin/ECAgent"
        let helperExec = "/Applications/Google Chrome.app/Contents/Frameworks/Helper"

        let exitedTargets = [
            ProcessCollector.ProcessIdentity(pid: 17420, startTimeKey: 100, name: "ECAgent", executablePath: ecExec),
            ProcessCollector.ProcessIdentity(pid: 5000, startTimeKey: 200, name: "Helper", executablePath: helperExec)
        ]
        // 发起结束前，Chrome 已有另一实例 5001 在运行
        let baselinePids: Set<Int32> = [17420, 5000, 5001]
        let currentProcesses = [
            // ECAgent 被 launchd 重新拉起为新 PID 51759
            makeProc(51759, 1, "ECAgent", ecExec, 999),
            // Chrome 原有实例 5001 仍在运行，不应被误判为复活
            makeProc(5001, 4900, "Helper", helperExec, 201)
        ]

        let matches = ProcessCollector.detectRespawnedProcesses(
            exitedTargets: exitedTargets,
            baselinePids: baselinePids,
            currentProcesses: currentProcesses
        )

        #expect(matches.count == 1)
        #expect(matches.first?.previousPid == 17420)
        #expect(matches.first?.newPid == 51759)
        #expect(matches.first?.newPpid == 1)
        #expect(matches.first?.executablePath == ecExec)
    }

    @Test func appleScriptCancelDetectionAvoidsFalsePositives() {
        #expect(ProcessCollector.isAppleScriptUserCancelledError("execution error: User canceled. (-128)"))
        #expect(ProcessCollector.isAppleScriptUserCancelledError("execution error: 用户已取消。 (-128)"))
        #expect(!ProcessCollector.isAppleScriptUserCancelledError("command failed with code -1280"))
        #expect(!ProcessCollector.isAppleScriptUserCancelledError("kill: PID-128: Operation not permitted"))
    }

    @Test func startupManagerValidatesPathsLabelsAndMatchesSiblingDaemons() {
        let home = "/Users/tester"
        #expect(StartupManager.isSafeLabel("com.sangfor.ECAgent"))
        #expect(!StartupManager.isSafeLabel(""))
        #expect(!StartupManager.isSafeLabel("com.sangfor/ECAgent"))
        #expect(!StartupManager.isSafeLabel("com.sangfor ECAgent"))

        #expect(StartupManager.isSafePlistPath("/Library/LaunchDaemons/com.sangfor.ECAgent.plist", scope: .systemDaemon, homeDirectory: home))
        #expect(!StartupManager.isSafePlistPath("/Library/LaunchDaemons/../tmp/evil.plist", scope: .systemDaemon, homeDirectory: home))
        #expect(!StartupManager.isSafePlistPath("/Library/LaunchAgents/com.sangfor.plist", scope: .systemDaemon, homeDirectory: home))
        #expect(StartupManager.isSafePlistPath("\(home)/Library/LaunchAgents/com.demo.agent.plist", scope: .userAgent, homeDirectory: home))
        #expect(!StartupManager.isSafePlistPath("/Library/LaunchDaemons/not-a-plist.sh", scope: .systemDaemon, homeDirectory: home))

        let ecAgent = ProcessItem(
            pid: 51759,
            ppid: 1,
            uid: 0,
            user: "root",
            name: "ECAgent",
            appName: "EasyConnect",
            bundlePath: nil, // 即便 bundlePath 未填充，也能从 executablePath 推断出 EasyConnect.app
            executablePath: "/Applications/EasyConnect.app/Contents/Resources/bin/ECAgent",
            cpuPercent: 0,
            memoryBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            architecture: .rosetta,
            isEfficiencyMode: false,
            niceValue: 0,
            threadCount: 0,
            handleCount: 0
        )

        let items = [
            StartupItem(
                label: "com.sangfor.ECAgent",
                displayName: "ECAgent",
                program: "/Applications/EasyConnect.app/Contents/Resources/bin/ECAgent",
                plistPath: "/Library/LaunchDaemons/com.sangfor.ECAgent.plist",
                scope: .systemDaemon,
                isEnabled: true,
                isRunning: true,
                pid: 51759,
                runAtLoad: true,
                keepAlive: true,
                startInterval: nil
            ),
            StartupItem(
                label: "com.sangfor.EasyMonitor",
                displayName: "EasyMonitor",
                program: "/Applications/EasyConnect.app/Contents/Resources/bin/EasyMonitor",
                plistPath: "/Library/LaunchDaemons/com.sangfor.EasyMonitor.plist",
                scope: .systemDaemon,
                isEnabled: true,
                isRunning: true,
                pid: 505,
                runAtLoad: true,
                keepAlive: true,
                startInterval: nil
            ),
            StartupItem(
                label: "com.other.shell",
                displayName: "shell",
                program: "/bin/sh",
                plistPath: "/Library/LaunchDaemons/com.other.shell.plist",
                scope: .systemDaemon,
                isEnabled: true,
                isRunning: false,
                pid: nil,
                runAtLoad: false,
                keepAlive: false,
                startInterval: nil
            )
        ]

        let matchedWithSiblings = StartupManager.matchingStartupItems(for: ecAgent, in: items, includeSiblingBundleItems: true)
        #expect(Set(matchedWithSiblings.map(\.label)) == Set(["com.sangfor.ECAgent", "com.sangfor.EasyMonitor"]))

        let matchedDirectOnly = StartupManager.matchingStartupItems(for: ecAgent, in: items, includeSiblingBundleItems: false)
        #expect(matchedDirectOnly.map(\.label) == ["com.sangfor.ECAgent"])
    }

    @Test func startupManagerBuildsPrivilegedLaunchctlCommandsAndParsesBatchOutput() throws {
        let daemon = StartupItem(
            label: "com.sangfor.ECAgent",
            displayName: "ECAgent",
            program: "/Applications/EasyConnect.app/Contents/Resources/bin/ECAgent",
            plistPath: "/Library/LaunchDaemons/com.sangfor.ECAgent.plist",
            scope: .systemDaemon,
            isEnabled: true,
            isRunning: true,
            pid: 51759,
            runAtLoad: true,
            keepAlive: true,
            startInterval: nil
        )
        let stopCmd = try #require(StartupManager.buildToggleShellCommand(item: daemon, enabled: false, uid: 501))
        #expect(stopCmd.contains("/bin/launchctl bootout 'system/com.sangfor.ECAgent'"))
        #expect(stopCmd.contains("/bin/launchctl disable 'system/com.sangfor.ECAgent'"))

        let startCmd = try #require(StartupManager.buildToggleShellCommand(item: daemon, enabled: true, uid: 501))
        #expect(startCmd.contains("/bin/launchctl enable 'system/com.sangfor.ECAgent'"))
        #expect(startCmd.contains("/bin/launchctl bootstrap 'system' '/Library/LaunchDaemons/com.sangfor.ECAgent.plist'"))

        let batchCmd = try #require(StartupManager.buildPrivilegedBatchStopShellCommand(items: [daemon, daemon], uid: 501))
        #expect(batchCmd.contains("STOPPED=$stopped FAILED=$failed"))

        let parsed = StartupManager.parseBatchStopOutput("STOPPED=2 FAILED=0\n")
        #expect(parsed?.stopped == 2)
        #expect(parsed?.failed == 0)
        #expect(StartupManager.parseBatchStopOutput("invalid") == nil)
        #expect(StartupManager.parseBatchStopOutput("STOPPED=2 FAILED=1 FAILED=0") == nil)
        #expect(!StartupActionResult.incompleteStop(stopped: 1, total: 2).didStopAll)
        #expect(!StartupActionResult.cancelled.didStopAll)
        #expect(!StartupActionResult.commandFailed("denied").didStopAll)
        #expect(StartupActionResult.stoppedMultiple(2).didStopAll)
    }

    @Test func serviceStopChecksDisableAndConfirmsUnloadedForEveryItem() throws {
        let daemon = StartupItem(
            label: "com.test.first", displayName: "First", program: "/bin/true",
            plistPath: "/Library/LaunchDaemons/com.test.first.plist", scope: .systemDaemon,
            isEnabled: true, isRunning: true, pid: nil, runAtLoad: true, keepAlive: true, startInterval: nil
        )
        var other = daemon
        other.label = "com.test.second"
        other.plistPath = "/Library/LaunchDaemons/com.test.second.plist"
        let stop = try #require(StartupManager.buildToggleShellCommand(item: daemon, enabled: false, uid: 501))
        let start = try #require(StartupManager.buildToggleShellCommand(item: daemon, enabled: true, uid: 501))
        let batch = try #require(StartupManager.buildPrivilegedBatchStopShellCommand(items: [daemon, other, other], uid: 501))

        // 仅执行生成的控制流，所有 launchctl 调用均替换为本地 shell 函数。
        func run(_ command: String, toggle: Int, probe: Int) throws -> SystemToolCommandRunner.CommandOutput {
            let stub = """
            test_launchctl() {
              case "$1" in
                enable|disable) [ "$2" = system/com.test.first ] && return \(toggle) || return 0 ;;
                print) return \(probe) ;;
                *) return 0 ;;
              esac
            }
            """
            let script = command.replacingOccurrences(of: "/bin/launchctl", with: "test_launchctl")
                .replacingOccurrences(of: "/bin/sleep 0.1", with: ":")
            try #require(script.contains("test_launchctl") && !script.contains("/bin/launchctl"))
            return SystemToolCommandRunner.run("/bin/sh", arguments: ["-c", stub + "\n" + script])
        }
        #expect(try run(stop, toggle: 5, probe: 113).exitCode != 0)
        #expect(try run(stop, toggle: 0, probe: 113).exitCode == 0)
        #expect(try run(stop, toggle: 0, probe: 1).exitCode != 0)
        #expect(try run(stop, toggle: 0, probe: 0).exitCode != 0)
        #expect(try run(start, toggle: 0, probe: 113).exitCode == 0)
        #expect(try run(start, toggle: 5, probe: 113).exitCode != 0)
        #expect(try run(batch, toggle: 5, probe: 113).stdout == "STOPPED=1 FAILED=1")
        #expect(try run(batch, toggle: 0, probe: 113).stdout == "STOPPED=2 FAILED=0")
        #expect(try run(batch, toggle: 0, probe: 1).stdout == "STOPPED=0 FAILED=2")
        var agent = daemon
        agent.scope = .systemAgent
        agent.plistPath = "/Library/LaunchAgents/com.test.first.plist"
        let userStop = try #require(StartupManager.buildToggleShellCommand(item: agent, enabled: false, uid: 501))
        #expect(userStop.contains("disable 'gui/501/com.test.first'"))
        #expect(try run(userStop, toggle: 0, probe: 1).exitCode != 0)
    }

    @Test @MainActor func terminationStateTracksAndPrunesRespawnNotices() {
        let state = SystemMonitor.TerminationState()
        let ecExec = "/Applications/EasyConnect.app/Contents/Resources/bin/ECAgent"
        state.markRespawned([
            ProcessCollector.RespawnedProcessMatch(
                previousPid: 17420,
                newPid: 51759,
                newPpid: 1,
                newStartTimeKey: 999,
                name: "ECAgent",
                executablePath: ecExec
            )
        ])

        #expect(state.respawnNotice(for: ecExec)?.newPid == 51759)
        // 进程全部退出后自动清理复活提示
        state.prune(liveProcesses: [])
        #expect(state.respawnNotice(for: ecExec) == nil)
    }
}
