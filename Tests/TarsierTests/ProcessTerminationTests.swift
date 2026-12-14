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
}
