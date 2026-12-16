import Foundation
import Darwin

/// 特权磁盘补扫请求（由主进程写入临时文件，交由 root 权限 CLI 子进程只读执行）
struct PrivilegedDiskScanRequest: Codable, Sendable, Equatable {
    var scanRootPath: String
    var targetPaths: [String]
}

/// 单个受限目录补扫后的子树快照与残留跳过统计
struct PrivilegedDiskSubtreePayload: Codable, Sendable, Equatable {
    var path: String
    var rootSnapshot: DiskTreeNodeSnapshot
    var skippedProtectedDirs: Int
    var skippedPermissionDeniedDirs: Int
    var skippedOperationNotPermittedDirs: Int
    var skippedProtectedSamples: [DiskSkippedDirectory]
}

/// 特权磁盘补扫响应
struct PrivilegedDiskScanResponse: Codable, Sendable, Equatable {
    var subtrees: [PrivilegedDiskSubtreePayload]
    var unlockedCount: Int
    var remainingSkippedDirs: Int
    var remainingPermissionDeniedDirs: Int
    var remainingOperationNotPermittedDirs: Int
    var remainingSkippedSamples: [DiskSkippedDirectory]
}

enum PrivilegedDiskScanOutcome: Sendable {
    case succeeded(PrivilegedDiskScanResponse)
    case cancelled
    case failed(String)
}

/// 受控只读管理员补扫服务：
/// - 复用当前已签名的 `Tarsier` 可执行文件，以 `--privileged-disk-scan <req> <out>` 无界面只读模式运行。
/// - 仅针对当前扫描结果中因权限不足跳过的目录子树执行补扫，不重扫已扫描的数百万普通文件。
/// - 请求/响应临时文件均由主进程以 `0600` 预先创建，root 子进程严格使用 `O_NOFOLLOW` + `S_IFREG` 校验读写，杜绝符号链接覆盖风险。
enum DiskPrivilegedScanService {
    static let cliFlag = "--privileged-disk-scan"

    // MARK: - CLI Entry Point (Runs as root via osascript)

    /// 若命令行包含 `--privileged-disk-scan <reqPath> <outPath>`，执行只读补扫并返回退出码；否则返回 `nil` 走正常 GUI 流程。
    static func handleCLIIfNeeded(arguments: [String] = CommandLine.arguments) -> Int32? {
        guard let idx = arguments.firstIndex(of: cliFlag) else { return nil }
        guard arguments.count >= idx + 3 else {
            fputs("Missing request or output path for \(cliFlag).\n", stderr)
            return 2
        }

        let reqPath = arguments[idx + 1]
        let outPath = arguments[idx + 2]

        do {
            let reqData = try readRegularFileNoFollow(atPath: reqPath)
            let request = try JSONDecoder().decode(PrivilegedDiskScanRequest.self, from: reqData)
            let response = executeRequest(request)
            let outData = try JSONEncoder().encode(response)
            try writeExistingRegularFileNoFollow(outData, toPath: outPath)
            return 0
        } catch {
            fputs("Privileged disk scan failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    // MARK: - Pure Read-Only Subtree Batch Execution

    static func executeRequest(_ request: PrivilegedDiskScanRequest) -> PrivilegedDiskScanResponse {
        let normalizedRoot = StorageActionService.normalizedPath(request.scanRootPath)
        var seen = Set<String>()
        var validPaths: [String] = []
        validPaths.reserveCapacity(request.targetPaths.count)
        for raw in request.targetPaths {
            let norm = StorageActionService.normalizedPath(raw)
            guard norm.hasPrefix("/"), seen.insert(norm).inserted else { continue }
            validPaths.append(norm)
        }

        guard !validPaths.isEmpty else {
            return PrivilegedDiskScanResponse(
                subtrees: [],
                unlockedCount: 0,
                remainingSkippedDirs: 0,
                remainingPermissionDeniedDirs: 0,
                remainingOperationNotPermittedDirs: 0,
                remainingSkippedSamples: []
            )
        }

        var excludedPaths: Set<String> = []
        var extraAllowedDevices: Set<dev_t> = []
        if normalizedRoot == "/" {
            excludedPaths = DiskScanEngine.rootExcludedPaths
            var rootStat = stat()
            if lstat("/", &rootStat) == 0 {
                extraAllowedDevices.insert(rootStat.st_dev)
            }
            var dataStat = stat()
            if stat("/System/Volumes/Data", &dataStat) == 0 {
                extraAllowedDevices.insert(dataStat.st_dev)
            }
        }

        let engine = DiskScanEngine()
        let maxConcurrency = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount))
        let semaphore = DispatchSemaphore(value: maxConcurrency)
        let queue = DispatchQueue(label: "com.tarsier.diskscan.privileged", qos: .userInitiated, attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()

        var payloads: [PrivilegedDiskSubtreePayload] = []
        payloads.reserveCapacity(validPaths.count)
        var unlockedCount = 0
        var remainingSkipped = 0
        var remainingPermissionDenied = 0
        var remainingOperationNotPermitted = 0
        var remainingSamplesByPath: [String: DiskSkippedDirectory] = [:]

        for targetPath in validPaths {
            semaphore.wait()
            group.enter()
            queue.async {
                defer {
                    semaphore.signal()
                    group.leave()
                }

                let subResult = engine.scan(
                    rootPath: targetPath,
                    excludedPathsOverride: excludedPaths.isEmpty ? nil : excludedPaths,
                    extraAllowedDevices: extraAllowedDevices
                )
                let rootSummary = subResult.index.summary(atPath: targetPath)
                let isUnlocked = (rootSummary?.isAccessDenied == false)
                let payload = PrivilegedDiskSubtreePayload(
                    path: targetPath,
                    rootSnapshot: subResult.index.exportSnapshot(),
                    skippedProtectedDirs: subResult.skippedProtectedDirs,
                    skippedPermissionDeniedDirs: subResult.skippedPermissionDeniedDirs,
                    skippedOperationNotPermittedDirs: subResult.skippedOperationNotPermittedDirs,
                    skippedProtectedSamples: subResult.skippedProtectedSamples
                )

                lock.lock()
                payloads.append(payload)
                if isUnlocked { unlockedCount += 1 }
                remainingSkipped += subResult.skippedProtectedDirs
                remainingPermissionDenied += subResult.skippedPermissionDeniedDirs
                remainingOperationNotPermitted += subResult.skippedOperationNotPermittedDirs
                for sample in subResult.skippedProtectedSamples {
                    if remainingSamplesByPath.count < DiskScanEngine.maxRetainedSkippedSamples || remainingSamplesByPath[sample.path] != nil {
                        remainingSamplesByPath[sample.path] = sample
                    }
                }
                lock.unlock()
            }
        }
        group.wait()

        payloads.sort { $0.path < $1.path }
        let sortedSamples = remainingSamplesByPath.values.sorted { $0.path < $1.path }

        return PrivilegedDiskScanResponse(
            subtrees: payloads,
            unlockedCount: unlockedCount,
            remainingSkippedDirs: remainingSkipped,
            remainingPermissionDeniedDirs: remainingPermissionDenied,
            remainingOperationNotPermittedDirs: remainingOperationNotPermitted,
            remainingSkippedSamples: Array(sortedSamples.prefix(DiskScanEngine.maxRetainedSkippedSamples))
        )
    }

    // MARK: - Host App Invocation (Runs on background queue)

    static func scanRestrictedDirectories(
        scanRootPath: String,
        targetPaths: [String],
        prompt: String,
        executablePath: String? = nil
    ) -> PrivilegedDiskScanOutcome {
        guard !targetPaths.isEmpty else {
            return .succeeded(PrivilegedDiskScanResponse(
                subtrees: [],
                unlockedCount: 0,
                remainingSkippedDirs: 0,
                remainingPermissionDeniedDirs: 0,
                remainingOperationNotPermittedDirs: 0,
                remainingSkippedSamples: []
            ))
        }

        guard let execPath = resolveExecutablePath(override: executablePath) else {
            return .failed("Unable to locate Tarsier executable for privileged scan.")
        }

        let tempDir = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let reqURL = tempDir.appendingPathComponent("tarsier-priv-scan-\(token).req.json")
        let outURL = tempDir.appendingPathComponent("tarsier-priv-scan-\(token).out.json")

        defer {
            try? FileManager.default.removeItem(at: reqURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        do {
            let request = PrivilegedDiskScanRequest(scanRootPath: scanRootPath, targetPaths: targetPaths)
            let reqData = try JSONEncoder().encode(request)
            try createPrivateFile(at: reqURL, data: reqData)
            try createPrivateFile(at: outURL, data: Data())
        } catch {
            return .failed(error.localizedDescription)
        }

        let command = [
            SystemToolCommandRunner.shellQuote(execPath),
            cliFlag,
            SystemToolCommandRunner.shellQuote(reqURL.path),
            SystemToolCommandRunner.shellQuote(outURL.path)
        ].joined(separator: " ")

        let res = SystemToolCommandRunner.runAdministratorShell(command, prompt: prompt, timeout: 240)
        if res.cancelled {
            return .cancelled
        }
        guard res.exitCode == 0 else {
            let detail = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(detail.isEmpty ? "Exit code \(res.exitCode)" : detail)
        }

        do {
            let outData = try readRegularFileNoFollow(atPath: outURL.path)
            let response = try JSONDecoder().decode(PrivilegedDiskScanResponse.self, from: outData)
            return .succeeded(response)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Merge Privileged Subtrees Into Live Index

    static func applyPrivilegedResponse(
        _ response: PrivilegedDiskScanResponse,
        to result: DiskScanResult
    ) -> (updatedResult: DiskScanResult, addedBytes: UInt64, unlockedCount: Int) {
        let beforeBytes = result.totalAllocatedBytes

        for subtree in response.subtrees {
            let freshIndex = DiskTreeIndex(rootPath: subtree.path, snapshot: subtree.rootSnapshot)
            result.index.replaceSubtree(atPath: subtree.path, with: freshIndex)
        }

        var updated = result
        if let rootSummary = result.index.summary(atPath: result.rootPath) {
            updated.totalAllocatedBytes = rootSummary.allocatedBytes
            updated.totalFiles = rootSummary.fileCount
            updated.totalDirectories = rootSummary.directoryCount
        }
        updated.skippedProtectedDirs = response.remainingSkippedDirs
        updated.skippedPermissionDeniedDirs = response.remainingPermissionDeniedDirs
        updated.skippedOperationNotPermittedDirs = response.remainingOperationNotPermittedDirs
        updated.skippedProtectedSamples = response.remainingSkippedSamples
        updated.didRunPrivilegedSupplementScan = true
        updated.completedAt = Date()

        let addedBytes = updated.totalAllocatedBytes >= beforeBytes
            ? (updated.totalAllocatedBytes - beforeBytes)
            : 0
        return (updated, addedBytes, response.unlockedCount)
    }

    // MARK: - Safe File I/O Helpers (O_NOFOLLOW + S_IFREG)

    private static func resolveExecutablePath(override: String?) -> String? {
        if let override, !override.isEmpty, FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        if let bundleExec = Bundle.main.executablePath,
           FileManager.default.isExecutableFile(atPath: bundleExec) {
            return bundleExec
        }
        if let arg0 = ProcessInfo.processInfo.arguments.first,
           FileManager.default.isExecutableFile(atPath: arg0) {
            return arg0
        }
        return nil
    }

    private static func createPrivateFile(at url: URL, data: Data) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        try writeAll(data, to: fd)
    }

    static func readRegularFileNoFollow(atPath path: String) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXError(.EINVAL)
        }

        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(min(st.st_size, 64 * 1024 * 1024)))
        }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return data
    }

    static func writeExistingRegularFileNoFollow(_ data: Data, toPath path: String) throws {
        let fd = open(path, O_WRONLY | O_TRUNC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXError(.EINVAL)
        }

        try writeAll(data, to: fd)
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let written = write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}
