import Darwin
import Foundation

struct StackHotspot: Equatable, Sendable {
    let symbol: String
    let count: Int

    enum Activity { case javaScript, python, video, drawing, image, database, compression }

    // 只解释有明确含义的函数名。库名、进程名和二进制映像列表都不能证明正在执行某项工作。
    var activity: Activity? {
        let name = symbol.components(separatedBy: "  (in ").first ?? symbol
        if name.contains("v8::internal::") || name.contains("JSC::") || name.contains("JSObjectCallAsFunction") { return .javaScript }
        if name.contains("PyEval_EvalFrame") || name.contains("PyObject_Call") { return .python }
        if name.contains("VTDecompressionSessionDecodeFrame") { return .video }
        if name.contains("CGContextDrawImage") || name.contains("CGContextFill") || name.contains("CA::Render::") { return .drawing }
        if name.contains("CGImageSourceCreateImage") || name.contains("jpeg_read_scanlines") { return .image }
        if name.contains("sqlite3_step") || name.contains("sqlite3Vdbe") || name.contains("sqlite3Btree") { return .database }
        if name.contains("compression_stream_process") || name == "deflate" || name == "inflate" { return .compression }
        return nil
    }

    static func parse(_ output: String, pid: Int32) throws -> [Self] {
        // sample 对每一个线程取样，锁等待也会出现在栈顶，次数不能当作 CPU 百分比。
        guard let start = output.range(of: "Sort by top of stack, same collapsed"),
              output[..<start.lowerBound].contains("(pid \(pid))"),
              let end = output.range(of: "Binary Images:", range: start.upperBound..<output.endIndex)
        else { throw DiagnosisToolError.invalidOutput }
        let waits = ["mach_msg", "__psynch_", "__ulock_wait", "semaphore_wait", "semaphore_timedwait",
                     "kevent", "__workq_kernreturn", "__select", "__semwait_signal",
                     "__poll", "poll ", "select ", "thread_switch", "mach_wait_until", "swtch_pri", "workq_kernreturn"]
        var entries: [Self] = []
        for raw in output[start.lowerBound..<end.lowerBound].split(whereSeparator: \.isNewline).dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let space = line.lastIndex(where: \.isWhitespace),
                  let count = Int(line[line.index(after: space)...]), count > 0 else {
                throw DiagnosisToolError.invalidOutput
            }
            let symbol = line[..<space].trimmingCharacters(in: .whitespaces)
            guard !symbol.isEmpty, !symbol.hasPrefix("???"), !symbol.hasPrefix("0x"),
                  !waits.contains(where: { symbol.hasPrefix($0) }) else { continue }
            entries.append(Self(symbol: symbol, count: count))
        }
        return entries.sorted { $0.count > $1.count }
    }
}

struct MemoryRegion: Sendable, Equatable {
    let name: String
    let dirty: UInt64

    static func parse(_ output: String, pid: Int32) throws -> [Self] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.contains(where: { $0.hasPrefix("Process:") && $0.hasSuffix("[\(pid)]") }),
              let header = lines.firstIndex(where: { $0.hasPrefix("REGION TYPE") }), header > 0,
              let end = lines[header...].firstIndex(where: { $0.hasPrefix("TOTAL ") }) else {
            throw DiagnosisToolError.invalidOutput
        }
        let columns = lines[header - 1].split(whereSeparator: \.isWhitespace)
        guard columns.prefix(3) == ["VIRTUAL", "RESIDENT", "DIRTY"] else {
            throw DiagnosisToolError.invalidOutput
        }
        var regions: [Self] = []
        for line in lines[(header + 1)..<end] where !line.hasPrefix("===") {
            // 区域名可能以数字结尾（App-Specific Tag 1）。去掉行尾注释后，按表头列数从右定位。
            let rowEnd = line.range(of: "see MALLOC ZONE table below")?.lowerBound ?? line.endIndex
            let fields = line[..<rowEnd].split(whereSeparator: \.isWhitespace)
            let start = fields.count - columns.count
            guard start > 0, bytes(fields[start]) != nil, bytes(fields[start + 1]) != nil,
                  let dirty = bytes(fields[start + 2]) else {
                throw DiagnosisToolError.invalidOutput
            }
            guard dirty > 0 else { continue }
            regions.append(Self(name: fields[..<start].joined(separator: " "), dirty: dirty))
        }
        return regions.sorted { $0.dirty > $1.dirty }
    }

    private static func bytes(_ value: Substring) -> UInt64? {
        if let raw = UInt64(value) { return raw }
        guard let unit = value.last, let power = ["B", "K", "M", "G", "T"].firstIndex(of: String(unit)),
              let n = Double(value.dropLast()), n.isFinite, n >= 0 else { return nil }
        return UInt64(exactly: (n * Double(1 << (10 * power))).rounded())
    }
}

enum DiagnosisToolError: Error {
    case unavailable, timedOut, outputLimit, invalidOutput

    @MainActor var localizedReason: String {
        switch self {
        case .unavailable: return L10n.t("工具执行失败或权限不足", "Tool failed or access was denied")
        case .timedOut: return L10n.t("采样超时", "Sampling timed out")
        case .outputLimit: return L10n.t("报告超过大小限制", "Output exceeded the size limit")
        case .invalidOutput: return L10n.t("无法解析系统报告", "Unrecognized system report")
        }
    }
}

enum DiagnosisTools {
    static func stacks(pid: Int32, seconds: Int) async -> Result<[StackHotspot], DiagnosisToolError> {
        do {
            let text = try await run("/usr/bin/sample", [String(pid), String(seconds), "10", "-file", "/dev/stdout"])
            return .success(try StackHotspot.parse(text, pid: pid))
        } catch {
            return .failure(error as? DiagnosisToolError ?? .unavailable)
        }
    }

    static func memory(pid: Int32) async -> Result<[MemoryRegion], DiagnosisToolError> {
        do {
            let text = try await run("/usr/bin/vmmap", ["-summary", String(pid)], timeout: 3)
            return .success(try MemoryRegion.parse(text, pid: pid))
        } catch {
            return .failure(error as? DiagnosisToolError ?? .unavailable)
        }
    }

    static func network(_ item: ProcessItem, seconds: Int) async -> Result<SystemConnectionTable.Snapshot, DiagnosisToolError> {
        do {
            let text = try await run("/usr/bin/nettop", ["-n", "-x", "-L", "2", "-s", String(seconds),
                                                        "-p", String(item.pid), "-J", "state,bytes_in,bytes_out"])
            let table = SystemConnectionTable.parse(text, processNames: [item.pid: item.name], onlyPID: item.pid)
            guard table.counters.count == 2 else { throw DiagnosisToolError.invalidOutput }
            return .success(table)
        } catch {
            return .failure(error as? DiagnosisToolError ?? .unavailable)
        }
    }

    // 只读取本次启动的系统工具。非阻塞管道避免占满协作线程池，也不向临时目录写入堆栈或端点。
    static func run(_ executable: String, _ arguments: [String], timeout: Int = 9) async throws -> String {
        try Task.checkCancellation()
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: executable)
        tool.arguments = arguments
        tool.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        tool.standardOutput = pipe
        tool.standardError = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw DiagnosisToolError.unavailable }
        try tool.run()
        defer {
            if tool.isRunning { tool.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw DiagnosisToolError.timedOut }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 16 * 1024 * 1024 else { throw DiagnosisToolError.outputLimit }
                data.append(buffer, count: count)
            } else if count == 0 && !tool.isRunning {
                break
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                throw DiagnosisToolError.unavailable
            } else {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard tool.terminationReason == .exit, tool.terminationStatus == 0 else { throw DiagnosisToolError.unavailable }
        return String(decoding: data, as: UTF8.self)
    }
}
