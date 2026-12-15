import Foundation

/// 主程序和助手共用同一套超时与输出处理。两个管道必须在子进程运行期间同时排空。
package enum ToolProcess {
    package struct CommandOutput: Sendable {
        package let exitCode: Int32
        package let stdout: String
        package let stderr: String

        fileprivate static let timedOut = CommandOutput(exitCode: -2, stdout: "", stderr: "Command timed out")
    }

    private final class Reader: @unchecked Sendable {
        // 每个 Reader 只有一个写任务，调用方仅在 DispatchGroup 完成后读取。
        private(set) var text = ""
        let pipe = Pipe()

        func start(group: DispatchGroup) {
            DispatchQueue.global(qos: .utility).async(group: group) { [self] in
                let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    package static func run(_ path: String, arguments: [String], timeout: TimeInterval = 15) -> CommandOutput {
        guard timeout > 0 else { return .timedOut }
        let deadline = DispatchTime.now() + timeout
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Reader(), err = Reader()
        process.standardOutput = out.pipe
        process.standardError = err.pipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return CommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
        let readers = DispatchGroup()
        out.start(group: readers)
        err.start(group: readers)
        guard finished.wait(timeout: deadline) == .success else {
            if process.isRunning { process.terminate() }
            return .timedOut
        }
        guard readers.wait(timeout: deadline) == .success else { return .timedOut }
        return CommandOutput(exitCode: process.terminationStatus, stdout: out.text, stderr: err.text)
    }
}
