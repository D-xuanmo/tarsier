import Foundation
import Darwin
import Testing
@testable import Tarsier

struct StorageCleanupTests {

    @Test func cleanupScannerFindsRulesAvoidsDuplicatesAndFiltersInstallersByAge() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        // 1. 开发者缓存 + 浏览器缓存 + 第三方应用缓存 + Apple 缓存（应忽略）
        let derived = tempHome.appendingPathComponent("Library/Developer/Xcode/DerivedData/MyApp-abc", isDirectory: true)
        let brew = tempHome.appendingPathComponent("Library/Caches/Homebrew/downloads", isDirectory: true)
        let chrome = tempHome.appendingPathComponent("Library/Caches/Google/Chrome/Default", isDirectory: true)
        let thirdPartyCache = tempHome.appendingPathComponent("Library/Caches/com.thirdparty.editor", isDirectory: true)
        let appleCache = tempHome.appendingPathComponent("Library/Caches/com.apple.SafariHelper", isDirectory: true)
        let diagLogs = tempHome.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let appLogs = tempHome.appendingPathComponent("Library/Logs/SomeApp", isDirectory: true)
        let trashDir = tempHome.appendingPathComponent(".Trash", isDirectory: true)
        let downloads = tempHome.appendingPathComponent("Downloads", isDirectory: true)

        for d in [derived, brew, chrome, thirdPartyCache, appleCache, diagLogs, appLogs, trashDir, downloads] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }

        try Data(repeating: 1, count: 64 * 1024).write(to: derived.appendingPathComponent("build.o"))
        try Data(repeating: 2, count: 32 * 1024).write(to: brew.appendingPathComponent("pkg.bottle.tar.gz"))
        try Data(repeating: 3, count: 48 * 1024).write(to: chrome.appendingPathComponent("img.bin"))
        try Data(repeating: 4, count: 40 * 1024).write(to: thirdPartyCache.appendingPathComponent("cache.db"))
        try Data(repeating: 5, count: 40 * 1024).write(to: appleCache.appendingPathComponent("sys.db"))
        try Data(repeating: 6, count: 16 * 1024).write(to: diagLogs.appendingPathComponent("app.ips"))
        try Data(repeating: 7, count: 24 * 1024).write(to: appLogs.appendingPathComponent("run.log"))
        try Data(repeating: 8, count: 20 * 1024).write(to: trashDir.appendingPathComponent("deleted.tmp"))

        let oldDmg = downloads.appendingPathComponent("OldInstaller.dmg")
        let freshDmg = downloads.appendingPathComponent("FreshInstaller.dmg")
        try Data(repeating: 9, count: 48 * 1024).write(to: oldDmg)
        try Data(repeating: 10, count: 48 * 1024).write(to: freshDmg)

        // 把 OldInstaller.dmg 的修改时间设为 14 天前
        let fourteenDaysAgo = Date().addingTimeInterval(-14 * 86400)
        try fm.setAttributes([.modificationDate: fourteenDaysAgo], ofItemAtPath: oldDmg.path)

        let service = StorageCleanupService()
        let result = service.scan(
            homeDirectory: tempHome.path,
            minDynamicAppCacheBytes: 16 * 1024,
            minOldInstallerBytes: 16 * 1024,
            oldInstallerAgeSeconds: 7 * 86400
        )

        let namesEn = Set(result.targets.map(\.nameEn))
        #expect(namesEn.contains("Xcode DerivedData"))
        #expect(namesEn.contains("Homebrew Download Cache"))
        #expect(namesEn.contains("Google Chrome Cache"))
        #expect(namesEn.contains("com.thirdparty.editor Cache"))
        #expect(!namesEn.contains("com.apple.SafariHelper Cache"))
        #expect(!namesEn.contains("Homebrew Cache")) // 已被专项规则覆盖，不重复收录
        #expect(namesEn.contains("Diagnostic & Crash Reports"))
        #expect(namesEn.contains("User Application Logs"))
        #expect(namesEn.contains("Items in Trash"))
        #expect(namesEn.contains("OldInstaller.dmg"))
        #expect(!namesEn.contains("FreshInstaller.dmg"))

        // 安全级别默认勾选策略：safe 默认勾选，review（废纸篓与旧安装包）默认不勾选
        let derivedTarget = try #require(result.targets.first { $0.nameEn == "Xcode DerivedData" })
        #expect(derivedTarget.isSelected)
        let trashTarget = try #require(result.targets.first { $0.nameEn == "Items in Trash" })
        #expect(!trashTarget.isSelected)
        #expect(trashTarget.isPermanentTrashEmpty)
        let dmgTarget = try #require(result.targets.first { $0.nameEn == "OldInstaller.dmg" })
        #expect(!dmgTarget.isSelected)
    }

    @Test func permanentTrashEmptyOnlyOperatesInsideRealTrashDirectory() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-trash-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let trashDir = tempHome.appendingPathComponent(".Trash", isDirectory: true)
        let importantDir = tempHome.appendingPathComponent("Important", isDirectory: true)
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: importantDir, withIntermediateDirectories: true)

        let trashFile = trashDir.appendingPathComponent("stale.dat")
        let importantFile = importantDir.appendingPathComponent("keep.txt")
        try Data(repeating: 1, count: 16 * 1024).write(to: trashFile)
        try Data(repeating: 2, count: 16 * 1024).write(to: importantFile)

        let service = StorageCleanupService()

        // 1. 伪造一个非 .Trash 路径并标记 isPermanentTrashEmpty，必须被安全守卫拒绝
        let forged = StorageCleanupTarget(
            nameZh: "伪造",
            nameEn: "Forged",
            impactZh: "",
            impactEn: "",
            path: importantDir.path,
            category: .trashAndInstallers,
            riskLevel: .review,
            sizeBytes: 16 * 1024,
            itemCount: 1,
            cleanContentsOnly: true,
            isPermanentTrashEmpty: true,
            isSelected: true
        )
        let refusedReport = service.execute(selectedTargets: [forged], homeDirectory: tempHome.path)
        #expect(fm.fileExists(atPath: importantFile.path))
        #expect(!refusedReport.failedTargets.isEmpty)

        // 2. 合法 .Trash 路径可正常清空并保留 .Trash 目录本身
        var validTrash = try #require(service.scan(homeDirectory: tempHome.path).targets.first { $0.isPermanentTrashEmpty })
        validTrash.isSelected = true
        let okReport = service.execute(selectedTargets: [validTrash], homeDirectory: tempHome.path)
        #expect(okReport.failedTargets.isEmpty)
        #expect(okReport.permanentlyFreedBytes > 0)
        #expect(!fm.fileExists(atPath: trashFile.path))
        #expect(fm.fileExists(atPath: trashDir.path))
    }

    @Test func trashRequiresUnchangedSnapshotAndSeparateSelection() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let trash = home.appendingPathComponent(".Trash")
        let cache = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        let service = StorageCleanupService()
        for dir in [trash, cache] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 16384).write(to: dir.appendingPathComponent("first"))
        }
        var scan = service.scan(homeDirectory: home.path)
        scan.toggleSelection(path: trash.path)
        #expect(scan.selectedCount == 1)
        let selected = scan.targets.filter(\.isSelected)
        #expect(selected.first?.isPermanentTrashEmpty == true)
        #expect(!service.execute(selectedTargets: scan.targets, homeDirectory: home.path).failedTargets.isEmpty)
        let late = trash.appendingPathComponent("later")
        try Data([2]).write(to: late)
        let report = service.execute(selectedTargets: selected, homeDirectory: home.path)
        #expect(report.cleanedTargetCount == 0)
        #expect(!report.failedTargets.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2)
        scan.toggleSelection(path: cache.path)
        #expect(!scan.hasPermanentTrashSelected)
    }

    @Test func fileNamesKeepTrailingWhitespace() {
        for path in ["/tmp/Summary ", "/tmp/Summary\n", "/tmp/Summary"] {
            #expect(StorageActionService.normalizedPath(path) == path)
        }
    }

    @Test func nestedChangesAndReplacedTrashRequireNewConfirmation() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let trash = home.appendingPathComponent(".Trash")
        let nested = trash.appendingPathComponent("old/nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 32768).write(to: nested.appendingPathComponent("first"))
        let service = StorageCleanupService()
        var item = try #require(service.scan(homeDirectory: home.path).targets.first { $0.isPermanentTrashEmpty })
        item.isSelected = true
        let later = nested.appendingPathComponent("later")
        try Data([1]).write(to: later)
        let changed = service.execute(selectedTargets: [item], homeDirectory: home.path)
        #expect(!changed.failedTargets.isEmpty)
        #expect(fm.fileExists(atPath: later.path))

        let moved = home.appendingPathComponent("original")
        try fm.moveItem(at: trash, to: moved)
        try fm.createSymbolicLink(at: trash, withDestinationURL: moved)
        #expect(TrashSnapshot(path: trash.path) == nil)
        let replaced = service.execute(selectedTargets: [item], homeDirectory: home.path)
        #expect(!replaced.failedTargets.isEmpty)
        #expect(fm.fileExists(atPath: later.path))
    }

    @Test func inspectTrashDistinguishesEmptyAndReadySnapshot() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-inspect-trash-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)

        let service = StorageCleanupService()

        // 1. 仅含 .DS_Store 时视为空废纸篓
        try Data([0x00]).write(to: trash.appendingPathComponent(".DS_Store"))
        #expect(service.inspectTrash(homeDirectory: home.path) == .empty)

        // 2. 放入文件后应返回 .ready 并携带可执行的 TrashSnapshot
        let sample = trash.appendingPathComponent("old-archive.zip")
        try Data(repeating: 7, count: 24 * 1024).write(to: sample)
        let inspection = service.inspectTrash(homeDirectory: home.path)
        guard case .ready(let target) = inspection else {
            Issue.record("Expected .ready trash target, got \(inspection)")
            return
        }
        #expect(target.isPermanentTrashEmpty)
        #expect(target.itemCount == 1)
        #expect(target.sizeBytes > 0)
        #expect(target.trashSnapshot != nil)

        // 3. 使用该快照直接执行清空，确认文件被彻底删除且 .Trash 目录保留
        let report = service.execute(selectedTargets: [target], homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(report.permanentlyFreedBytes > 0)
        #expect(!fm.fileExists(atPath: sample.path))
        #expect(service.inspectTrash(homeDirectory: home.path) == .empty)
    }

    @Test func emptyTrashRemovesReadOnlyLockedAndUnreadableItemsAndIgnoresDSStoreChange() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-trash-hard-\(UUID().uuidString)", isDirectory: true)
        defer {
            // 清理前确保测试目录可删
            let trash = home.appendingPathComponent(".Trash")
            if let enumerator = fm.enumerator(atPath: trash.path) {
                for case let rel as String in enumerator {
                    let full = trash.appendingPathComponent(rel).path
                    _ = chflags(full, 0)
                    _ = chmod(full, 0o700)
                }
            }
            try? fm.removeItem(at: home)
        }

        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)

        // 1. 只读目录 (0555) + 内部只读且带 uchg 锁定的文件
        let roDir = trash.appendingPathComponent("ReadOnlyBundle.app/Contents", isDirectory: true)
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        let lockedFile = roDir.appendingPathComponent("locked.dat")
        try Data(repeating: 0xAB, count: 16 * 1024).write(to: lockedFile)
        #expect(chmod(lockedFile.path, 0o444) == 0)
        #expect(chflags(lockedFile.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(chmod(roDir.path, 0o555) == 0)
        #expect(chmod(roDir.deletingLastPathComponent().path, 0o555) == 0)

        // 2. 0000 不可读子目录（以往会让 TrashSnapshot 直接返回 nil）
        let unreadableParent = trash.appendingPathComponent("BrokenPermDir", isDirectory: true)
        let unreadableChild = unreadableParent.appendingPathComponent("secret", isDirectory: true)
        try fm.createDirectory(at: unreadableChild, withIntermediateDirectories: true)
        try Data(repeating: 0xCD, count: 8 * 1024).write(to: unreadableChild.appendingPathComponent("inside.bin"))
        #expect(chmod(unreadableChild.path, 0o000) == 0)

        // 3. 指向废纸篓外部文件的符号链接（清空废纸篓只删链接，绝不修改或删除外部目标）
        let outsideFile = home.appendingPathComponent("outside-keep.txt")
        try Data("keep".utf8).write(to: outsideFile)
        let trashLink = trash.appendingPathComponent("link-to-outside")
        try fm.createSymbolicLink(atPath: trashLink.path, withDestinationPath: outsideFile.path)

        let service = StorageCleanupService()
        let inspection = service.inspectTrash(homeDirectory: home.path)
        guard case .ready(let target) = inspection else {
            Issue.record("Expected .ready trash target even with unreadable/locked items, got \(inspection)")
            return
        }
        #expect(target.itemCount == 3)

        // 模拟访达在确认清空前写入 .DS_Store（会修改 .Trash 目录的 ctime，不应误拒清空）
        try Data([0x01, 0x02, 0x03]).write(to: trash.appendingPathComponent(".DS_Store"))

        let report = service.execute(selectedTargets: [target], homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(report.cleanedTargetCount == 1)
        #expect(service.inspectTrash(homeDirectory: home.path) == .empty)
        // 确认外部目标文件完好无损
        #expect(fm.fileExists(atPath: outsideFile.path))
    }

    @Test func emptyTrashIncludesZeroByteItemsAndICloudTrash() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-trash-icloud-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }

        let localTrash = home.appendingPathComponent(".Trash", isDirectory: true)
        let icloudTrash = home.appendingPathComponent("Library/Mobile Documents/.Trash", isDirectory: true)
        try fm.createDirectory(at: localTrash.appendingPathComponent("EmptyFolderOnly", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: icloudTrash, withIntermediateDirectories: true)

        // 1. 仅含 0 字节空目录时，scan() 也应收录废纸篓项而非隐藏
        let service = StorageCleanupService()
        let scanEmptyDirOnly = service.scan(homeDirectory: home.path)
        let zeroByteTrash = try #require(scanEmptyDirOnly.targets.first { $0.isPermanentTrashEmpty })
        #expect(zeroByteTrash.itemCount == 1)

        // 2. 加入 iCloud 云盘废纸篓文件后，应合并统计并一次清空两个目录
        let icloudFile = icloudTrash.appendingPathComponent("SyncedDoc.pdf")
        try Data(repeating: 0xEF, count: 16 * 1024).write(to: icloudFile)

        let combinedScan = service.scan(homeDirectory: home.path)
        var combinedTrash = try #require(combinedScan.targets.first { $0.isPermanentTrashEmpty })
        #expect(combinedTrash.itemCount == 2)
        combinedTrash.isSelected = true

        let report = service.execute(selectedTargets: [combinedTrash], homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(!fm.fileExists(atPath: localTrash.appendingPathComponent("EmptyFolderOnly").path))
        #expect(!fm.fileExists(atPath: icloudFile.path))
        #expect(service.inspectTrash(homeDirectory: home.path) == .empty)
    }

    @Test func nestedDSStoreChangeDoesNotInvalidateTrashSnapshot() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-trash-dsstore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }

        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        let nested = trash.appendingPathComponent("Project/Subdir", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 5, count: 16 * 1024).write(to: nested.appendingPathComponent("data.bin"))

        let service = StorageCleanupService()
        var target = try #require(service.scan(homeDirectory: home.path).targets.first { $0.isPermanentTrashEmpty })
        target.isSelected = true

        // 模拟访达在确认清空前向废纸篓子目录写入或更新 .DS_Store
        try Data([0x01, 0x02, 0x03]).write(to: nested.appendingPathComponent(".DS_Store"))

        let report = service.execute(selectedTargets: [target], homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(report.cleanedTargetCount == 1)
        #expect(service.inspectTrash(homeDirectory: home.path) == .empty)
    }

    @Test func inspectTrashQuickRespectsBudgetAndEmptiesReliably() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-quick-trash-\(UUID().uuidString)", isDirectory: true)
        defer {
            let trash = home.appendingPathComponent(".Trash")
            if let enumerator = fm.enumerator(atPath: trash.path) {
                for case let rel as String in enumerator {
                    let full = trash.appendingPathComponent(rel).path
                    _ = chflags(full, 0)
                    _ = chmod(full, 0o700)
                }
            }
            try? fm.removeItem(at: home)
        }

        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)

        // 1. 常规文件
        let regularFile = trash.appendingPathComponent("regular.bin")
        try Data(repeating: 0x11, count: 16 * 1024).write(to: regularFile)

        // 2. 只读目录 + uchg 锁定文件
        let roDir = trash.appendingPathComponent("ReadOnlyDir/Inner", isDirectory: true)
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        let lockedFile = roDir.appendingPathComponent("locked.dat")
        try Data(repeating: 0x22, count: 8 * 1024).write(to: lockedFile)
        #expect(chmod(lockedFile.path, 0o444) == 0)
        #expect(chflags(lockedFile.path, UInt32(UF_IMMUTABLE)) == 0)
        #expect(chmod(roDir.path, 0o555) == 0)
        #expect(chmod(roDir.deletingLastPathComponent().path, 0o555) == 0)

        // 3. 0000 不可读子目录
        let unreadableDir = trash.appendingPathComponent("UnreadableDir", isDirectory: true)
        let secretSubdir = unreadableDir.appendingPathComponent("secret", isDirectory: true)
        try fm.createDirectory(at: secretSubdir, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 8 * 1024).write(to: secretSubdir.appendingPathComponent("hidden.bin"))
        #expect(chmod(secretSubdir.path, 0o000) == 0)

        // 4. 指向外部文件的符号链接
        let outsideFile = home.appendingPathComponent("outside-safe.txt")
        try Data("safe".utf8).write(to: outsideFile)
        let trashLink = trash.appendingPathComponent("external-link")
        try fm.createSymbolicLink(atPath: trashLink.path, withDestinationPath: outsideFile.path)

        let service = StorageCleanupService()

        // 预算为 0 时遇到目录应标记为近似大小，但仍返回完整顶层条目列表
        guard case .ready(let approxPlan) = service.inspectTrashQuick(homeDirectory: home.path, sizeTimeBudget: 0) else {
            Issue.record("Expected .ready quick trash plan with budget 0")
            return
        }
        #expect(approxPlan.isSizeApproximate)
        #expect(approxPlan.items.count == 4)

        // 充足预算时应精确计算且不标记近似（遇到 0000 目录也不失败）
        guard case .ready(let exactPlan) = service.inspectTrashQuick(homeDirectory: home.path, sizeTimeBudget: 5) else {
            Issue.record("Expected .ready quick trash plan with budget 5")
            return
        }
        #expect(!exactPlan.isSizeApproximate)
        #expect(exactPlan.items.count == 4)
        #expect(exactPlan.totalBytes >= 16 * 1024)

        let report = service.executeQuickTrashEmpty(plan: exactPlan, homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(report.cleanedTargetCount == 1)
        #expect(report.permanentlyFreedBytes > 0)
        #expect(service.inspectTrashQuick(homeDirectory: home.path) == .empty)
        #expect(fm.fileExists(atPath: outsideFile.path))
    }

    @Test func executeQuickTrashEmptyRefusesForgedPathsAndPreservesConcurrentNewItems() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-quick-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }

        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        let outsideDir = home.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let oldTrashFile = trash.appendingPathComponent("old.tmp")
        let outsideFile = outsideDir.appendingPathComponent("important.txt")
        try Data(repeating: 0xAA, count: 8 * 1024).write(to: oldTrashFile)
        try Data(repeating: 0xBB, count: 8 * 1024).write(to: outsideFile)

        let service = StorageCleanupService()

        // 1. 伪造废纸篓外部路径必须被拒绝
        let fakeParentID = try #require(TrashSnapshot.DirectoryIdentity(outsideDir.path))
        var outsideStat = stat()
        #expect(lstat(outsideFile.path, &outsideStat) == 0)
        let forgedPlan = StorageCleanupService.QuickTrashPlan(
            directories: [outsideDir.path: fakeParentID],
            items: [
                StorageCleanupService.QuickTrashItem(
                    path: outsideFile.path,
                    parentDir: outsideDir.path,
                    parentIdentity: fakeParentID,
                    device: outsideStat.st_dev,
                    inode: outsideStat.st_ino,
                    fileType: outsideStat.st_mode & S_IFMT,
                    allocatedBytes: UInt64(max(0, outsideStat.st_blocks)) &* 512
                )
            ],
            totalBytes: UInt64(max(0, outsideStat.st_blocks)) &* 512,
            isSizeApproximate: false
        )
        let refused = service.executeQuickTrashEmpty(plan: forgedPlan, homeDirectory: home.path)
        #expect(!refused.failedTargets.isEmpty)
        #expect(refused.cleanedTargetCount == 0)
        #expect(fm.fileExists(atPath: outsideFile.path))

        // 2. 扫描后新增到废纸篓的新文件不应阻止已确认旧项被清空，且新文件完好保留
        guard case .ready(let validPlan) = service.inspectTrashQuick(homeDirectory: home.path) else {
            Issue.record("Expected .ready quick trash plan")
            return
        }
        let concurrentNewFile = trash.appendingPathComponent("arrived-later.txt")
        try Data(repeating: 0xCC, count: 4 * 1024).write(to: concurrentNewFile)

        let partialOk = service.executeQuickTrashEmpty(plan: validPlan, homeDirectory: home.path)
        #expect(partialOk.failedTargets.isEmpty)
        #expect(partialOk.cleanedTargetCount == 1)
        #expect(!fm.fileExists(atPath: oldTrashFile.path))
        #expect(fm.fileExists(atPath: concurrentNewFile.path))
    }

    @Test func analyzeTrashRemovalFailuresDetectsLockingProcessAndExcludesSelf() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tarsier-lock-trash-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }

        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        let projectDir = trash.appendingPathComponent("busy-project", isDirectory: true)
        try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = projectDir
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        Thread.sleep(forTimeInterval: 0.1)

        let service = StorageCleanupService()
        let analysis = service.analyzeTrashRemovalFailures(
            failedTargets: [("busy-project", projectDir.path, "Directory not empty")]
        )
        #expect(analysis.primaryLockedPath == projectDir.path)
        #expect(analysis.lockingProcesses.contains(where: { $0.pid == child.processIdentifier }))
        #expect(!analysis.lockingProcesses.contains(where: { $0.pid == getpid() }))

        let targetLocks = analysis.lockingProcesses.filter { $0.pid == child.processIdentifier }
        let release = StorageCleanupService.releaseLockingProcesses(targetLocks, timeoutSeconds: 2.0)
        child.waitUntilExit()
        #expect(release.remainingProcesses.isEmpty)
        #expect(release.terminatedCount == 1)

        guard case .ready(let plan) = service.inspectTrashQuick(homeDirectory: home.path, sizeTimeBudget: 1) else {
            Issue.record("Expected .ready quick trash plan")
            return
        }
        let report = service.executeQuickTrashEmpty(plan: plan, homeDirectory: home.path)
        #expect(report.failedTargets.isEmpty)
        #expect(!fm.fileExists(atPath: projectDir.path))
    }

    @Test func scanFileLocksMatchesExecutablePathInsideTarget() {
        let targetDir = "/tmp/tarsier-exe-match-\(UUID().uuidString)"
        let fakeProc = ProcessItem(
            pid: 999999,
            ppid: 1,
            uid: getuid(),
            user: "test",
            name: "my-tool",
            appName: "my-tool",
            bundlePath: nil,
            executablePath: "\(targetDir)/bin/my-tool",
            cpuPercent: 0,
            memoryBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            totalDiskReadBytes: 0,
            totalDiskWriteBytes: 0,
            architecture: .apple,
            isEfficiencyMode: false,
            cpuTimes: nil,
            niceValue: 0,
            threadCount: 1,
            handleCount: 0,
            isMainAppProcess: false,
            isSystemRestricted: false,
            startTimeKey: 0
        )
        let expectedExePath = "\(targetDir)/bin/my-tool"
        let result = PortAndFileLockScanner().scanFileLocks(targetPath: targetDir, processes: [fakeProc])
        let matched = result.locks.first(where: { $0.pid == 999999 && $0.fd == "exe" })
        #expect(matched?.executablePath == expectedExePath)
    }
}
