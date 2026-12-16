import Darwin
import Foundation
import Testing
import CNVMeSMART
@testable import Tarsier

struct DiskStorageTests {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tarsier-disk-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(at url: URL, bytes: Int) throws {
        let data = Data(repeating: 0x5A, count: bytes)
        try data.write(to: url)
    }

    @Test func scanEngineAggregatesHierarchyAndBreadcrumbs() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let subA = root.appendingPathComponent("Alpha", isDirectory: true)
        let subB = root.appendingPathComponent("Beta", isDirectory: true)
        let nested = subA.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        try writeFile(at: nested.appendingPathComponent("big.bin"), bytes: 64 * 1024)
        try writeFile(at: subB.appendingPathComponent("small.txt"), bytes: 8 * 1024)
        try writeFile(at: root.appendingPathComponent("root.dat"), bytes: 16 * 1024)

        let engine = DiskScanEngine()
        let result = engine.scan(rootPath: root.path, displayName: "TestRoot")

        #expect(!result.wasCancelled)
        #expect(result.totalFiles == 3)
        #expect(result.totalDirectories == 3)
        #expect(result.totalAllocatedBytes >= 64 * 1024)

        let topChildren = result.index.children(atPath: result.rootPath)
        #expect(topChildren.count == 3)
        #expect(topChildren[0].name == "Alpha")
        #expect(topChildren[0].isDirectory)

        let crumbs = result.index.breadcrumbs(toPath: nested.path)
        #expect(crumbs.map(\.name) == ["TestRoot", "Alpha", "Nested"])
    }

    @Test func scanEngineDeduplicatesHardLinksAndIgnoresSymlinkLoops() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let original = root.appendingPathComponent("origin.bin")
        let hardLink = root.appendingPathComponent("hardlink.bin")
        try writeFile(at: original, bytes: 128 * 1024)
        try FileManager.default.linkItem(at: original, to: hardLink)

        // 构造指向父目录的循环符号链接，验证不会死循环
        let loopLink = root.appendingPathComponent("loop-to-root")
        try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: root)

        let engine = DiskScanEngine()
        let result = engine.scan(rootPath: root.path)

        var st = stat()
        #expect(lstat(original.path, &st) == 0)
        let singleFileBlocks = UInt64(st.st_blocks) * 512

        // 硬链接不双算：总占块应接近单份文件（加极小 symlink 自身占块，绝不会是两倍）
        #expect(result.totalAllocatedBytes >= singleFileBlocks)
        #expect(result.totalAllocatedBytes < singleFileBlocks * 2)
    }

    @Test func treeIndexIncrementalRemoveAndSubtreeReplacePropagateUpward() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f1 = folder.appendingPathComponent("a.bin")
        let f2 = folder.appendingPathComponent("b.bin")
        try writeFile(at: f1, bytes: 64 * 1024)
        try writeFile(at: f2, bytes: 32 * 1024)

        let engine = DiskScanEngine()
        let result = engine.scan(rootPath: root.path)
        let initialTotal = result.totalAllocatedBytes

        // 1. 增量移除单个文件，验证父目录与根节点体积/计数准确扣减
        let removed = result.index.removeNode(atPath: f1.path)
        #expect(removed > 0)
        let rootAfterRemove = result.index.summary(atPath: result.rootPath)
        #expect(rootAfterRemove?.allocatedBytes == initialTotal - removed)
        #expect(rootAfterRemove?.fileCount == 1)

        // 2. 实际磁盘写入新文件后局部重扫 Cache 分支并替换
        let f3 = folder.appendingPathComponent("c.bin")
        try writeFile(at: f3, bytes: 96 * 1024)
        try? FileManager.default.removeItem(at: f1)
        let subScan = engine.scan(rootPath: folder.path)
        result.index.replaceSubtree(atPath: folder.path, with: subScan.index)

        let rootAfterReplace = result.index.summary(atPath: result.rootPath)
        #expect(rootAfterReplace?.fileCount == 2)
        #expect((rootAfterReplace?.allocatedBytes ?? 0) > (rootAfterRemove?.allocatedBytes ?? 0))
    }

    @Test func treeIndexExtractsLargestFilesUnderSubtree() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let media = root.appendingPathComponent("Media", isDirectory: true)
        let docs = root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)

        try writeFile(at: media.appendingPathComponent("clip1.mp4"), bytes: 120 * 1024)
        try writeFile(at: media.appendingPathComponent("clip2.mp4"), bytes: 200 * 1024)
        try writeFile(at: docs.appendingPathComponent("report.pdf"), bytes: 160 * 1024)

        let result = DiskScanEngine().scan(rootPath: root.path)
        let allTop = result.index.largestFiles(limit: 2, minBytes: 1024)
        #expect(allTop.map(\.name) == ["clip2.mp4", "report.pdf"])

        let mediaTop = result.index.largestFiles(underPath: media.path, limit: 10, minBytes: 1024)
        #expect(mediaTop.map(\.name) == ["clip2.mp4", "clip1.mp4"])
    }

    @Test func protectedPathGuardBlocksSystemAndRootDirectories() {
        let fakeHome = "/Users/tester"
        let mounts = ["/", "/Volumes/BackupSSD"]

        #expect(!StorageActionService.evaluateTrashSafety(path: "/", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: "/System/Library/CoreServices", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: "/usr/bin/env", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: "/Library/Apple", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: fakeHome, volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: "\(fakeHome)/Library", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(!StorageActionService.evaluateTrashSafety(path: "/Volumes/BackupSSD", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)

        // 用户目录内的具体子项与 /usr/local 子项允许安全移至废纸篓
        #expect(StorageActionService.evaluateTrashSafety(path: "\(fakeHome)/Downloads/installer.dmg", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(StorageActionService.evaluateTrashSafety(path: "\(fakeHome)/Library/Caches/com.example.app", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(StorageActionService.evaluateTrashSafety(path: "/usr/local/Homebrew/cache.tar.gz", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
        #expect(StorageActionService.evaluateTrashSafety(path: "/Volumes/BackupSSD/old-backup.zip", volumeMountPaths: mounts, homeDirectory: fakeHome).isAllowed)
    }

    @Test func volumeInfoComputesPurgeableUsedAndEjectableCorrectly() {
        let internalRoot = DiskVolumeInfo(
            name: "Macintosh HD",
            mountPath: "/",
            deviceID: 1,
            fileSystemType: "APFS",
            totalBytes: 500_000_000_000,
            availableBytes: 50_000_000_000,
            importantAvailableBytes: 80_000_000_000,
            isRootVolume: true,
            isInternal: true,
            isRemovable: false,
            isEjectable: false,
            isReadOnly: false,
            isNetworkVolume: false
        )
        #expect(internalRoot.purgeableBytes == 30_000_000_000)
        #expect(internalRoot.usedBytes == 420_000_000_000)
        #expect(!internalRoot.canEject)

        let externalSSD = DiskVolumeInfo(
            name: "T7 Shield",
            mountPath: "/Volumes/T7 Shield",
            deviceID: 2,
            fileSystemType: DiskVolumeCollector.friendlyFileSystemName("exfat"),
            totalBytes: 1_000_000_000_000,
            availableBytes: 400_000_000_000,
            importantAvailableBytes: 400_000_000_000,
            isRootVolume: false,
            isInternal: false,
            isRemovable: true,
            isEjectable: true,
            isReadOnly: false,
            isNetworkVolume: false
        )
        #expect(externalSSD.fileSystemType == "ExFAT")
        #expect(externalSSD.purgeableBytes == 0)
        #expect(externalSSD.canEject)
    }

    @Test func treeIndexHierarchyAndVisualLayoutEnginesProduceValidGeometry() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let dev = root.appendingPathComponent("Developer", isDirectory: true)
        let xcode = dev.appendingPathComponent("Xcode", isDirectory: true)
        let derived = xcode.appendingPathComponent("DerivedData", isDirectory: true)
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)

        try writeFile(at: derived.appendingPathComponent("index.db"), bytes: 180 * 1024)
        try writeFile(at: xcode.appendingPathComponent("archive.bin"), bytes: 80 * 1024)
        try writeFile(at: caches.appendingPathComponent("pkg.cache"), bytes: 96 * 1024)
        try writeFile(at: root.appendingPathComponent("readme.dat"), bytes: 32 * 1024)

        let result = DiskScanEngine().scan(rootPath: root.path, displayName: "Root")
        let children = result.index.children(atPath: result.rootPath)
        let hierarchy = result.index.hierarchy(atPath: result.rootPath, maxDepth: 3, maxChildrenPerLevel: 10)

        #expect(hierarchy.count == 3)
        #expect(hierarchy[0].summary.name == "Developer")
        #expect(hierarchy[0].children.first?.summary.name == "Xcode")
        #expect(hierarchy[0].children.first?.children.first?.summary.name == "DerivedData")

        let hierarchyByPath = Dictionary(uniqueKeysWithValues: hierarchy.map { ($0.summary.path, $0.children) })
        let entries = DiskSpaceLayoutEngine.buildCompactEntries(
            children: children,
            hierarchyByPath: hierarchyByPath,
            totalBytes: result.totalAllocatedBytes
        )
        #expect(entries.count == 3)

        // 1. Bubble layout stays inside canvas bounds with positive radii
        let canvasSize = CGSize(width: 480, height: 360)
        let bubbles = DiskSpaceLayoutEngine.packBubbles(entries: entries, totalBytes: result.totalAllocatedBytes, in: canvasSize)
        #expect(bubbles.count == 3)
        for b in bubbles {
            #expect(b.radius >= 14)
            #expect(b.center.x - b.radius >= -1)
            #expect(b.center.x + b.radius <= canvasSize.width + 1)
            #expect(b.center.y - b.radius >= -1)
            #expect(b.center.y + b.radius <= canvasSize.height + 1)
        }

        // 2. Sunburst generates depth 1..3 arcs with topLevelPath pointing to Developer
        let arcs = DiskSpaceLayoutEngine.buildSunburstArcs(hierarchy: hierarchy, totalBytes: result.totalAllocatedBytes, maxDepth: 3)
        let derivedArc = arcs.first(where: { $0.name == "DerivedData" })
        #expect(derivedArc != nil)
        #expect(derivedArc?.depth == 3)
        #expect(derivedArc?.topLevelPath == dev.path)

        // 3. Treemap generates valid positive rects and nested sub-tiles for Developer
        let tiles = DiskSpaceLayoutEngine.buildTreemapTiles(entries: entries, totalBytes: result.totalAllocatedBytes, in: canvasSize)
        #expect(tiles.count == 3)
        let devTile = tiles.first(where: { $0.name == "Developer" })
        #expect(devTile != nil)
        #expect((devTile?.rect.width ?? 0) > 100)
        #expect(!(devTile?.subTiles.isEmpty ?? true))

        // 4. Dynamic bubble count scales cleanly with canvas area and large directory generates real nested sub-bubbles
        let smallLimit = DiskSpaceLayoutEngine.recommendedBubbleLimit(for: CGSize(width: 360, height: 300))
        let largeLimit = DiskSpaceLayoutEngine.recommendedBubbleLimit(for: CGSize(width: 720, height: 560))
        #expect(smallLimit >= 12)
        #expect(largeLimit > smallLimit)
        #expect(largeLimit <= 24)

        let devBubble = bubbles.first(where: { $0.name == "Developer" })
        #expect(devBubble != nil)
        #expect(!(devBubble?.subBubbles.isEmpty ?? true))
    }

    @Test func nvmeSmartParserConvertsRawTelemetryAndHealthLevelsAccurately() {
        // 1. Data units to bytes (1 data unit = 512,000 bytes) & decimal TB formatting
        let writtenBytes = NVMeSMARTParser.dataUnitsToBytes(lo: 244_511_719, hi: 0)
        #expect(writtenBytes == 125_190_000_128_000)
        #expect(ByteFormat.storageDecimal(writtenBytes) == "125.19 TB")
        #expect(NVMeSMARTParser.dataUnitsToBytes(lo: 100, hi: 1) == UInt64.max)
        #expect(NVMeSMARTParser.dataUnitsToBytes(lo: UInt64.max, hi: 0) == UInt64.max)

        // 2. Kelvin to Celsius conversion & sanity bounds
        let tempC = NVMeSMARTParser.kelvinToCelsius(299)
        #expect(tempC != nil)
        #expect(abs((tempC ?? 0) - 25.85) < 0.01)
        #expect(NVMeSMARTParser.kelvinToCelsius(0) == nil)
        #expect(NVMeSMARTParser.kelvinToCelsius(500) == nil)

        // 3. Full raw struct parsing
        var raw = TarsierNVMeSMARTResult()
        raw.valid = true
        raw.isInternal = true
        raw.capacityBytes = 500_277_790_720
        raw.criticalWarning = 0
        raw.temperatureKelvin = 299
        raw.availableSpare = 100
        raw.availableSpareThreshold = 99
        raw.percentageUsed = 5
        raw.dataUnitsReadLo = 412_050_781
        raw.dataUnitsWrittenLo = 244_511_719
        raw.powerCycles = 248
        raw.powerOnHours = 3_505
        raw.unsafeShutdowns = 13
        raw.mediaErrors = 0
        withUnsafeMutableBytes(of: &raw.modelNumber) { buf in
            let bytes = Array("APPLE SSD AP0512R".utf8)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }

        let parsed = NVMeSMARTParser.parse(raw)
        #expect(parsed != nil)
        #expect(parsed?.modelName == "APPLE SSD AP0512R")
        #expect(parsed?.modelWithCapacity == "APPLE SSD AP0512R (500 GB)")
        #expect(parsed?.isSelfTestPassed == true)
        #expect(parsed?.remainingHealthPercent == 95)
        #expect(parsed?.percentageUsed == 5)
        #expect(parsed?.availableSparePercent == 100)
        #expect(parsed?.isSpareHealthy == true)
        #expect(parsed?.powerOnHours == 3_505)
        #expect(parsed?.powerCycles == 248)
        #expect(parsed?.unsafeShutdowns == 13)
        // 13 unsafe shutdowns triggers caution level
        #expect(parsed?.overallHealthLevel == .caution)

        // 4. Health level transitions: healthy -> caution -> critical
        var healthy = parsed!
        healthy.unsafeShutdowns = 2
        #expect(healthy.overallHealthLevel == .healthy)

        var criticalByWarning = healthy
        criticalByWarning.criticalWarning = 0x04
        #expect(!criticalByWarning.isSelfTestPassed)
        #expect(criticalByWarning.overallHealthLevel == .critical)

        var criticalByMediaErr = healthy
        criticalByMediaErr.mediaErrors = 1
        #expect(!criticalByMediaErr.isSelfTestPassed)
        #expect(criticalByMediaErr.overallHealthLevel == .critical)

        var atThresholdSpare = healthy
        atThresholdSpare.availableSparePercent = 99
        atThresholdSpare.availableSpareThresholdPercent = 99
        #expect(atThresholdSpare.isSpareHealthy)
        #expect(atThresholdSpare.overallHealthLevel == .healthy)

        var criticalBySpare = healthy
        criticalBySpare.availableSparePercent = 98
        criticalBySpare.availableSpareThresholdPercent = 99
        #expect(!criticalBySpare.isSpareHealthy)
        #expect(criticalBySpare.overallHealthLevel == .critical)
    }

    @Test func scanEngineRecordsSkippedDirectoryReasonsAndSamples() throws {
        // root 账号不受 000 POSIX 权限限制，仅在非 root 环境下验证 EACCES 分类与样本采集
        guard geteuid() != 0 else { return }

        let root = try makeTempDirectory()
        let locked = root.appendingPathComponent("LockedDir", isDirectory: true)
        let readable = root.appendingPathComponent("ReadableDir", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        try writeFile(at: readable.appendingPathComponent("ok.bin"), bytes: 8 * 1024)

        defer {
            _ = chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(chmod(locked.path, 0o000) == 0)

        let result = DiskScanEngine().scan(rootPath: root.path)
        #expect(result.skippedProtectedDirs == 1)
        #expect(result.skippedPermissionDeniedDirs == 1)
        #expect(result.skippedOperationNotPermittedDirs == 0)
        #expect(result.skippedProtectedSamples == [
            DiskSkippedDirectory(
                path: StorageActionService.normalizedPath(locked.path),
                reason: .permissionDenied
            )
        ])

        let children = result.index.children(atPath: result.rootPath)
        let lockedNode = children.first(where: { $0.name == "LockedDir" })
        #expect(lockedNode?.isAccessDenied == true)
    }

    @Test func privilegedSupplementScanMergesUnlockedSubtreeAndUpdatesTotals() throws {
        guard geteuid() != 0 else { return }

        let root = try makeTempDirectory()
        let locked = root.appendingPathComponent("RootOwnedMock", isDirectory: true)
        let nested = locked.appendingPathComponent("Inner", isDirectory: true)
        let readable = root.appendingPathComponent("Public", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)

        try writeFile(at: nested.appendingPathComponent("secret.bin"), bytes: 128 * 1024)
        try writeFile(at: readable.appendingPathComponent("pub.bin"), bytes: 16 * 1024)

        defer {
            _ = chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }

        // 1. 普通用户扫描阶段：Locked 目录无权限被跳过
        #expect(chmod(locked.path, 0o000) == 0)
        let initial = DiskScanEngine().scan(rootPath: root.path)
        let deniedPaths = initial.index.accessDeniedDirectoryPaths()
        #expect(deniedPaths == [StorageActionService.normalizedPath(locked.path)])
        #expect(initial.skippedProtectedDirs == 1)
        #expect(initial.skippedPermissionDeniedDirs == 1)
        #expect(initial.totalFiles == 1)
        #expect(!initial.didRunPrivilegedSupplementScan)

        // 2. 模拟 root 补扫（恢复可读权限后通过 CLI 文件协议执行并回写结果）
        #expect(chmod(locked.path, 0o755) == 0)

        let reqURL = root.appendingPathComponent("priv-req.json")
        let outURL = root.appendingPathComponent("priv-out.json")
        let request = PrivilegedDiskScanRequest(scanRootPath: root.path, targetPaths: deniedPaths)
        try JSONEncoder().encode(request).write(to: reqURL)
        try Data().write(to: outURL)

        let exitCode = DiskPrivilegedScanService.handleCLIIfNeeded(arguments: [
            "Tarsier",
            DiskPrivilegedScanService.cliFlag,
            reqURL.path,
            outURL.path
        ])
        #expect(exitCode == 0)

        let responseData = try DiskPrivilegedScanService.readRegularFileNoFollow(atPath: outURL.path)
        let response = try JSONDecoder().decode(PrivilegedDiskScanResponse.self, from: responseData)
        #expect(response.unlockedCount == 1)
        #expect(response.remainingSkippedDirs == 0)

        // 3. 合并回原内存树，验证大小、文件数、跳过计数与访问标记全部正确更新
        let merged = DiskPrivilegedScanService.applyPrivilegedResponse(response, to: initial)
        #expect(merged.unlockedCount == 1)
        #expect(merged.addedBytes >= 128 * 1024)
        #expect(merged.updatedResult.didRunPrivilegedSupplementScan)
        #expect(merged.updatedResult.skippedProtectedDirs == 0)
        #expect(merged.updatedResult.skippedPermissionDeniedDirs == 0)
        #expect(merged.updatedResult.skippedProtectedSamples.isEmpty)
        #expect(merged.updatedResult.totalFiles == 2)
        #expect(merged.updatedResult.index.accessDeniedDirectoryPaths().isEmpty)

        let unlockedSummary = merged.updatedResult.index.summary(atPath: locked.path)
        #expect(unlockedSummary?.isAccessDenied == false)
        #expect((unlockedSummary?.allocatedBytes ?? 0) >= 128 * 1024)
        #expect(merged.updatedResult.index.children(atPath: nested.path).map(\.name) == ["secret.bin"])
    }

    @Test func privilegedCLIRefusesSymlinkOutputPath() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("victim.txt")
        let symlinkOut = root.appendingPathComponent("evil-out.json")
        let reqURL = root.appendingPathComponent("req.json")
        try Data("DO_NOT_OVERWRITE".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: symlinkOut, withDestinationURL: target)
        let request = PrivilegedDiskScanRequest(scanRootPath: root.path, targetPaths: [root.path])
        try JSONEncoder().encode(request).write(to: reqURL)

        let exitCode = DiskPrivilegedScanService.handleCLIIfNeeded(arguments: [
            "Tarsier",
            DiskPrivilegedScanService.cliFlag,
            reqURL.path,
            symlinkOut.path
        ])
        #expect(exitCode == 1)
        #expect(try String(contentsOf: target, encoding: .utf8) == "DO_NOT_OVERWRITE")
    }

    @Test func volumeDisplayAvailableAndDecimalFormattingMatchFinder() {
        let vol = DiskVolumeInfo(
            name: "Macintosh HD",
            mountPath: "/",
            deviceID: 1,
            fileSystemType: "APFS",
            totalBytes: 500_000_000_000,
            availableBytes: 25_000_000_000,
            importantAvailableBytes: 60_000_000_000,
            isRootVolume: true,
            isInternal: true,
            isRemovable: false,
            isEjectable: false,
            isReadOnly: false,
            isNetworkVolume: false
        )

        #expect(vol.purgeableBytes == 35_000_000_000)
        #expect(vol.displayAvailableBytes == 60_000_000_000)
        #expect(vol.usedBytes == 440_000_000_000)
        #expect(vol.usedBytes + vol.displayAvailableBytes == vol.totalBytes)

        var metrics = DiskMetrics()
        metrics.totalSpaceBytes = vol.totalBytes
        metrics.availableSpaceBytes = vol.availableBytes
        metrics.purgeableSpaceBytes = vol.purgeableBytes
        metrics.usedSpaceBytes = vol.usedBytes
        #expect(metrics.effectiveAvailableSpaceBytes == 60_000_000_000)

        #expect(ByteFormat.storageDecimalCompact(27_200_000_000) == "27.2G")
        #expect(ByteFormat.storageDecimalCompact(1_250_000_000_000) == "1.25T")
        #expect(ByteFormat.storageDecimalCompact(450_000_000) == "450M")
    }

    @Test func volumeAvailableDeltaAndForceRefreshInvalidateImportantCache() {
        let lock = NSLock()
        var currentImportant: Int64 = 130_000_000_000
        var callbackCount = 0
        let firstDone = DispatchSemaphore(value: 0)
        let secondDone = DispatchSemaphore(value: 0)
        let testQueue = DispatchQueue(label: "tarsier.test.disk-volume")

        let collector = DiskVolumeCollector(refreshQueue: testQueue) { _ in
            lock.lock()
            let val = currentImportant
            lock.unlock()
            return val
        }
        collector.onImportantCapacityUpdated = {
            lock.lock()
            callbackCount += 1
            let count = callbackCount
            lock.unlock()
            if count == 1 {
                firstDone.signal()
            } else if count == 2 {
                secondDone.signal()
            }
        }

        // 首次记录基准可用空间
        #expect(!collector.recordAvailableAndCheckDelta(for: "/", availableBytes: 100_000_000_000))
        // 低于 10 MB 噪声不触发
        #expect(!collector.recordAvailableAndCheckDelta(for: "/", availableBytes: 100_005_000_000))
        // 外部删除 5 GB 超过阈值，应触发重算
        #expect(collector.recordAvailableAndCheckDelta(for: "/", availableBytes: 105_005_000_000))

        let t0: TimeInterval = 1_000
        collector.refreshImportantCapacityAsync(for: "/", now: t0, force: false)
        #expect(firstDone.wait(timeout: .now() + 2.0) == .success)
        #expect(collector.readCachedImportantCapacity(for: "/") == 130_000_000_000)

        // 30 秒内正常轮询不会重查，但 force=true 会立刻绕过 30 秒缓存并回调
        lock.lock()
        currentImportant = 135_000_000_000
        lock.unlock()
        collector.refreshImportantCapacityAsync(for: "/", now: t0 + 5.0, force: false)
        #expect(collector.readCachedImportantCapacity(for: "/") == 130_000_000_000)

        collector.refreshImportantCapacityAsync(for: "/", now: t0 + 5.0, force: true)
        #expect(secondDone.wait(timeout: .now() + 2.0) == .success)
        #expect(collector.readCachedImportantCapacity(for: "/") == 135_000_000_000)
    }
}
