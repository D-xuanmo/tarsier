import Foundation
import Testing
@testable import Tarsier

struct AppUninstallerTests {

    private func makeFakeApp(
        name: String,
        bundleName: String? = nil,
        bundlePath: String,
        bundleID: String?,
        isSystemProtected: Bool = false,
        isSelfApp: Bool = false
    ) -> InstalledAppInfo {
        InstalledAppInfo(
            name: name,
            bundleName: bundleName ?? name,
            bundlePath: bundlePath,
            bundleIdentifier: bundleID,
            version: "1.0.0",
            executableName: name,
            architecture: .appleSilicon,
            bundleSizeBytes: 1024 * 1024,
            lastModifiedDate: Date(),
            isSystemProtected: isSystemProtected,
            isSelfApp: isSelfApp
        )
    }

    @Test func preciseRemnantMatchingPreventsFalsePositives() {
        let notion = makeFakeApp(name: "Notion", bundlePath: "/Applications/Notion.app", bundleID: "notion.id")
        #expect(AppUninstallerService.matchesApp(entryName: "notion.id.plist", app: notion, category: .preferences))
        #expect(AppUninstallerService.matchesApp(entryName: "notion.id.helper.plist", app: notion, category: .launchAgents))
        #expect(AppUninstallerService.matchesApp(entryName: "Notion", app: notion, category: .supportData))
        #expect(AppUninstallerService.matchesApp(entryName: "TEAM12345.notion.id", app: notion, category: .containers))
        #expect(!AppUninstallerService.matchesApp(entryName: "com.other.app.plist", app: notion, category: .preferences))

        // 通用短名称不得在 Application Support 里误匹配其他应用
        let genericCode = makeFakeApp(name: "Code", bundlePath: "/Applications/Code.app", bundleID: "com.microsoft.VSCode")
        #expect(!AppUninstallerService.matchesApp(entryName: "Code", app: genericCode, category: .supportData))
        #expect(AppUninstallerService.matchesApp(entryName: "com.microsoft.VSCode", app: genericCode, category: .caches))
        #expect(AppUninstallerService.matchesApp(entryName: "com.microsoft.VSCode.savedState", app: genericCode, category: .logs))

        // Apple 系统组件严格禁止名称模糊匹配
        let appleNotes = makeFakeApp(name: "Notes", bundlePath: "/System/Applications/Notes.app", bundleID: "com.apple.Notes")
        #expect(!AppUninstallerService.matchesApp(entryName: "Notes", app: appleNotes, category: .supportData))
        #expect(AppUninstallerService.matchesApp(entryName: "com.apple.Notes", app: appleNotes, category: .containers))
    }

    @Test func buildUninstallPlanFindsAssociatedFilesAndExcludesUnrelated() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-uninstall-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let fakeAppDir = tempHome.appendingPathComponent("Applications/SampleApp.app/Contents", isDirectory: true)
        let cachesDir = tempHome.appendingPathComponent("Library/Caches/com.acme.sampleapp", isDirectory: true)
        let supportDir = tempHome.appendingPathComponent("Library/Application Support/SampleApp", isDirectory: true)
        let unrelatedDir = tempHome.appendingPathComponent("Library/Application Support/OtherApp", isDirectory: true)
        let prefsDir = tempHome.appendingPathComponent("Library/Preferences", isDirectory: true)

        for dir in [fakeAppDir, cachesDir, supportDir, unrelatedDir, prefsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let plistData = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleName</key><string>SampleApp</string>
            <key>CFBundleIdentifier</key><string>com.acme.sampleapp</string>
            <key>CFBundleShortVersionString</key><string>2.3.1</string>
        </dict></plist>
        """.data(using: .utf8)!
        try plistData.write(to: fakeAppDir.appendingPathComponent("Info.plist"))
        try Data(repeating: 0xAA, count: 16 * 1024).write(to: cachesDir.appendingPathComponent("blob.cache"))
        try Data(repeating: 0xBB, count: 8 * 1024).write(to: supportDir.appendingPathComponent("db.sqlite"))
        try Data(repeating: 0xCC, count: 8 * 1024).write(to: unrelatedDir.appendingPathComponent("keep.sqlite"))
        try Data(repeating: 0xDD, count: 4 * 1024).write(to: prefsDir.appendingPathComponent("com.acme.sampleapp.plist"))

        let service = AppUninstallerService()
        let apps = service.discoverInstalledApps(
            searchRoots: [tempHome.appendingPathComponent("Applications").path],
            homeDirectory: tempHome.path
        )
        #expect(apps.count == 1)
        #expect(apps[0].name == "SampleApp")
        #expect(apps[0].bundleIdentifier == "com.acme.sampleapp")
        #expect(apps[0].version == "2.3.1")

        let plan = service.buildUninstallPlan(
            for: apps[0],
            homeDirectory: tempHome.path,
            includeSystemLibrary: false
        )
        let names = Set(plan.remnants.map(\.name))
        #expect(names.contains("SampleApp.app"))
        #expect(names.contains("com.acme.sampleapp"))
        #expect(names.contains("SampleApp"))
        #expect(names.contains("com.acme.sampleapp.plist"))
        #expect(!names.contains("OtherApp"))
    }

    @Test func orphanScannerDetectsRemovedAppAndExcludesInstalledAndApple() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-orphan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let caches = tempHome.appendingPathComponent("Library/Caches", isDirectory: true)
        let prefs = tempHome.appendingPathComponent("Library/Preferences", isDirectory: true)
        try fm.createDirectory(at: caches.appendingPathComponent("com.removed.oldtool"), withIntermediateDirectories: true)
        try fm.createDirectory(at: caches.appendingPathComponent("com.installed.keepme"), withIntermediateDirectories: true)
        try fm.createDirectory(at: caches.appendingPathComponent("com.apple.Safari"), withIntermediateDirectories: true)
        try fm.createDirectory(at: caches.appendingPathComponent("PlainFolderNotBundleID"), withIntermediateDirectories: true)
        try fm.createDirectory(at: prefs, withIntermediateDirectories: true)

        try Data(repeating: 1, count: 16 * 1024).write(to: caches.appendingPathComponent("com.removed.oldtool/data.bin"))
        try Data(repeating: 2, count: 4 * 1024).write(to: prefs.appendingPathComponent("com.removed.oldtool.plist"))
        try Data(repeating: 3, count: 16 * 1024).write(to: caches.appendingPathComponent("com.installed.keepme/data.bin"))
        try Data(repeating: 4, count: 16 * 1024).write(to: caches.appendingPathComponent("com.apple.Safari/data.bin"))
        try Data(repeating: 5, count: 16 * 1024).write(to: caches.appendingPathComponent("PlainFolderNotBundleID/data.bin"))

        let installed = [
            makeFakeApp(name: "KeepMe", bundlePath: "/Applications/KeepMe.app", bundleID: "com.installed.keepme")
        ]
        let orphans = AppUninstallerService().scanOrphanRemnants(
            installedApps: installed,
            homeDirectory: tempHome.path,
            includeSystemAppsInWhitelist: false
        )

        #expect(orphans.count == 1)
        #expect(orphans[0].bundleIdentifier == "com.removed.oldtool")
        #expect(orphans[0].items.count == 2)
    }

    @Test func orphanScannerExcludesEmbeddedBundlesInsideInstalledApp() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-embedded-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        func writeInfoPlist(at dir: URL, bundleID: String, name: String) throws {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
                <key>CFBundleName</key><string>\(name)</string>
                <key>CFBundleIdentifier</key><string>\(bundleID)</string>
            </dict></plist>
            """.data(using: .utf8)!
            try plist.write(to: dir.appendingPathComponent("Info.plist"))
        }

        // 模拟 ChatGPT.app（主 Bundle ID 为 com.openai.codex）内部深层嵌套的 com.openai.sky.CUAService 及框架
        let appRoot = tempHome.appendingPathComponent("Applications/ChatGPT.app", isDirectory: true)
        try writeInfoPlist(at: appRoot.appendingPathComponent("Contents", isDirectory: true), bundleID: "com.openai.codex", name: "ChatGPT")
        let embeddedApp = appRoot.appendingPathComponent(
            "Contents/Resources/cua_node/lib/node_modules/@oai/sky/Codex Computer Use.app",
            isDirectory: true
        )
        try writeInfoPlist(at: embeddedApp.appendingPathComponent("Contents", isDirectory: true), bundleID: "com.openai.sky.CUAService", name: "CUAService")
        let nestedHelper = embeddedApp.appendingPathComponent("Contents/SharedSupport/CUALockScreenGuardian.app", isDirectory: true)
        try writeInfoPlist(at: nestedHelper.appendingPathComponent("Contents", isDirectory: true), bundleID: "com.openai.sky.CUAService.guardian", name: "Guardian")
        let frameworkResources = appRoot.appendingPathComponent("Contents/Frameworks/Sparkle.framework/Versions/A/Resources", isDirectory: true)
        try writeInfoPlist(at: frameworkResources, bundleID: "org.sparkle-project.Sparkle", name: "Sparkle")
        // 构造 Versions/Current -> A 符号链接以覆盖真实 macOS Framework 布局
        try fm.createSymbolicLink(
            atPath: appRoot.appendingPathComponent("Contents/Frameworks/Sparkle.framework/Versions/Current").path,
            withDestinationPath: "A"
        )

        let caches = tempHome.appendingPathComponent("Library/Caches", isDirectory: true)
        let containers = tempHome.appendingPathComponent("Library/Containers", isDirectory: true)
        let prefs = tempHome.appendingPathComponent("Library/Preferences", isDirectory: true)
        for dir in [
            caches.appendingPathComponent("com.openai.sky.cuaservice"),
            containers.appendingPathComponent("com.openai.sky.CUAService"),
            caches.appendingPathComponent("com.openai.sky.cuaservice.guardian"),
            caches.appendingPathComponent("org.sparkle-project.Sparkle"),
            caches.appendingPathComponent("com.removed.realorphan"),
            prefs
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 8 * 1024).write(to: caches.appendingPathComponent("com.openai.sky.cuaservice/cache.bin"))
        try Data(repeating: 2, count: 8 * 1024).write(to: containers.appendingPathComponent("com.openai.sky.CUAService/state.bin"))
        try Data(repeating: 3, count: 4 * 1024).write(to: prefs.appendingPathComponent("com.openai.sky.cuaservice.plist"))
        try Data(repeating: 4, count: 8 * 1024).write(to: caches.appendingPathComponent("com.openai.sky.cuaservice.guardian/g.bin"))
        try Data(repeating: 5, count: 8 * 1024).write(to: caches.appendingPathComponent("org.sparkle-project.Sparkle/s.bin"))
        try Data(repeating: 6, count: 8 * 1024).write(to: caches.appendingPathComponent("com.removed.realorphan/orphan.bin"))

        let service = AppUninstallerService()
        let installed = service.discoverInstalledApps(
            searchRoots: [tempHome.appendingPathComponent("Applications").path],
            homeDirectory: tempHome.path
        )
        let orphans = service.scanOrphanRemnants(
            installedApps: installed,
            homeDirectory: tempHome.path,
            includeSystemAppsInWhitelist: false
        )

        #expect(orphans.count == 1)
        #expect(orphans[0].bundleIdentifier == "com.removed.realorphan")
    }

    @Test func orphanScannerRespectsActiveStartupItemsAndLaunchServices() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-ls-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let caches = tempHome.appendingPathComponent("Library/Caches", isDirectory: true)
        let existingExec = tempHome.appendingPathComponent("bin/active-daemon")
        try fm.createDirectory(at: existingExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x23, 0x21]).write(to: existingExec)

        for id in [
            "com.active.agent",
            "com.stale.removedagent",
            "com.customlocation.tool",
            "com.customlocation.tool.helper",
            "com.trashed.oldapp"
        ] {
            let dir = caches.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 8 * 1024).write(to: dir.appendingPathComponent("data.bin"))
        }

        let activeStartup = StartupItem(
            label: "com.active.agent",
            displayName: "Active Agent",
            program: existingExec.path,
            plistPath: tempHome.appendingPathComponent("Library/LaunchAgents/com.active.agent.plist").path,
            scope: .userAgent,
            isEnabled: true,
            isRunning: false,
            pid: nil,
            runAtLoad: true,
            keepAlive: false,
            startInterval: nil
        )
        let staleStartup = StartupItem(
            label: "com.stale.removedagent",
            displayName: "Stale Agent",
            program: tempHome.appendingPathComponent("bin/does-not-exist").path,
            plistPath: tempHome.appendingPathComponent("Library/LaunchAgents/com.stale.removedagent.plist").path,
            scope: .userAgent,
            isEnabled: false,
            isRunning: false,
            pid: nil,
            runAtLoad: false,
            keepAlive: false,
            startInterval: nil
        )

        let orphans = AppUninstallerService().scanOrphanRemnants(
            installedApps: [],
            startupItems: [activeStartup, staleStartup],
            homeDirectory: tempHome.path,
            includeSystemAppsInWhitelist: false,
            resolveRegisteredBundleURLs: { bundleID in
                if bundleID.lowercased() == "com.customlocation.tool" {
                    // 使用必然存在且非临时/非废纸篓路径模拟自定义目录现存应用
                    return [URL(fileURLWithPath: "/System/Applications")]
                }
                if bundleID.lowercased() == "com.trashed.oldapp" {
                    return [URL(fileURLWithPath: "/Users/demo/.Trash/OldApp.app")]
                }
                return []
            }
        )

        let foundIDs = Set(orphans.map(\.bundleIdentifier))
        #expect(!foundIDs.contains("com.active.agent"))
        #expect(!foundIDs.contains("com.customlocation.tool"))
        #expect(!foundIDs.contains("com.customlocation.tool.helper"))
        #expect(foundIDs.contains("com.stale.removedagent"))
        #expect(foundIDs.contains("com.trashed.oldapp"))
        #expect(orphans.first { $0.bundleIdentifier == "com.trashed.oldapp" }?.displayName == "OldApp")
        #expect(orphans.count == 2)
    }

    @Test func machODetectionIdentifiesCurrentSystemBinary() {
        let arch = AppUninstallerService.detectMachOArchitecture(atPath: "/bin/ls")
        #expect(arch == .universal || arch == .appleSilicon || arch == .intel)
    }

    @Test func unrelatedAndSharedDataAreNotPreselected() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let appsDir = home.appendingPathComponent("Applications")
        for suffix in ["", ".Beta"] {
            let contents = appsDir.appendingPathComponent("Studio\(suffix).app/Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.Studio\(suffix)"],
                                                          format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        for folder in ["Containers/org.example.Studio.Beta", "Containers/org.example.Studio",
                       "Group Containers/group.org.example.Studio", "Application Support/Studio"] {
            try fm.createDirectory(at: home.appendingPathComponent("Library/" + folder), withIntermediateDirectories: true)
        }
        let service = AppUninstallerService()
        let apps = service.discoverInstalledApps(searchRoots: [appsDir.path])
        let app = try #require(apps.first { $0.name == "Studio" })
        #expect(!app.hasMeasuredSize)
        let plan = service.buildUninstallPlan(for: app, installedApps: apps, homeDirectory: home.path, includeSystemLibrary: false)
        #expect(!plan.remnants.contains { $0.name == "org.example.Studio.Beta" })
        let selected = Set(plan.remnants.filter(\.isSelected).map(\.name))
        #expect(selected == ["Studio.app", "org.example.Studio"])
    }

    @Test func uninstallOnlyQuitsConfirmedProcessInstances() {
        let original = ProcessCollector.ProcessIdentity(pid: 42, startTimeKey: 1)
        let reused = ProcessCollector.ProcessIdentity(pid: 42, startTimeKey: 2)
        #expect(AppUninstallerService.canQuit([original], confirmed: [original]))
        #expect(!AppUninstallerService.canQuit([reused], confirmed: [original]))
        #expect(!AppUninstallerService.canQuit([original], confirmed: []))
    }

    @Test func orphanScannerResolvesRealAppNamesOfflineAcrossAllSources() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-orphan-names-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let containers = tempHome.appendingPathComponent("Library/Containers", isDirectory: true)
        let caches = tempHome.appendingPathComponent("Library/Caches", isDirectory: true)
        let trash = tempHome.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: containers, withIntermediateDirectories: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)

        // 1. 沙盒容器元数据（.com.apple.containermanagerd.metadata.plist）
        let container1 = containers.appendingPathComponent("com.vendor.cryptic1", isDirectory: true)
        try fm.createDirectory(at: container1, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8 * 1024).write(to: container1.appendingPathComponent("data.bin"))
        let mcmPlist: [String: Any] = [
            "MCMMetadataIdentifier": "com.vendor.cryptic1",
            "MCMMetadataInfo": [
                "SandboxProfileDataValidationInfo": [
                    "SandboxProfileDataValidationParametersKey": [
                        "application_bundle": "/Applications/Super Sketch.app/Contents/PlugIns/ShareExt.appex"
                    ]
                ]
            ]
        ]
        try PropertyListSerialization.data(fromPropertyList: mcmPlist, format: .xml, options: 0)
            .write(to: container1.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))

        // 1b. 旧版 Container.plist
        let container2 = containers.appendingPathComponent("com.vendor.legacybox", isDirectory: true)
        try fm.createDirectory(at: container2, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8 * 1024).write(to: container2.appendingPathComponent("data.bin"))
        let legacyPlist: [String: Any] = [
            "SandboxProfileDataValidationInfo": [
                "SandboxProfileDataValidationParametersKey": [
                    "application_bundle": "/Applications/Legacy Reader.app"
                ]
            ]
        ]
        try PropertyListSerialization.data(fromPropertyList: legacyPlist, format: .xml, options: 0)
            .write(to: container2.appendingPathComponent("Container.plist"))

        // 2. 废纸篓中仍存在 .app（Info.plist 提供 CFBundleDisplayName）
        let trashedCache = caches.appendingPathComponent("com.vendor.trashedpkg", isDirectory: true)
        try fm.createDirectory(at: trashedCache, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 8 * 1024).write(to: trashedCache.appendingPathComponent("cache.bin"))
        let trashedAppContents = trash.appendingPathComponent("Fancy Editor 14.32.10.app/Contents", isDirectory: true)
        try fm.createDirectory(at: trashedAppContents, withIntermediateDirectories: true)
        let trashedInfo: [String: Any] = [
            "CFBundleIdentifier": "com.vendor.trashedpkg",
            "CFBundleDisplayName": "Fancy Editor"
        ]
        try PropertyListSerialization.data(fromPropertyList: trashedInfo, format: .xml, options: 0)
            .write(to: trashedAppContents.appendingPathComponent("Info.plist"))

        // 3. InstallHistory.plist（含精确匹配 + 父级 helper 匹配 + 新版本覆盖旧版本）
        for id in ["com.vendor.pkgapp", "com.vendor.pkgapp.helper"] {
            let dir = caches.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 3, count: 8 * 1024).write(to: dir.appendingPathComponent("blob.bin"))
        }
        let historyEntries: [[String: Any]] = [
            [
                "displayName": "Old Package Name",
                "packageIdentifiers": ["com.vendor.pkgapp"]
            ],
            [
                "displayName": "Studio Suite",
                "packageIdentifiers": ["com.vendor.pkgapp", "com.vendor.other"]
            ],
            [
                "displayName": "Acme Video Pro",
                "packageIdentifiers": ["com.vendor.pkgapp"]
            ]
        ]
        let installHistoryURL = tempHome.appendingPathComponent("InstallHistory.plist")
        try PropertyListSerialization.data(fromPropertyList: historyEntries, format: .xml, options: 0)
            .write(to: installHistoryURL)

        // 4. 失效启动项的 .app 程序路径
        let staleCache = caches.appendingPathComponent("com.vendor.oldvpn.daemon", isDirectory: true)
        try fm.createDirectory(at: staleCache, withIntermediateDirectories: true)
        try Data(repeating: 4, count: 8 * 1024).write(to: staleCache.appendingPathComponent("blob.bin"))
        let staleStartup = StartupItem(
            label: "com.vendor.oldvpn",
            displayName: "oldvpn",
            program: "/Applications/Rocket VPN.app/Contents/MacOS/RocketVPNDaemon",
            plistPath: tempHome.appendingPathComponent("Library/LaunchAgents/com.vendor.oldvpn.plist").path,
            scope: .userAgent,
            isEnabled: false,
            isRunning: false,
            pid: nil,
            runAtLoad: false,
            keepAlive: false,
            startInterval: nil
        )

        // 5. 无任何元数据：测试保留大小写合并、平台/角色后缀剥离与离线知名表
        let mixedLower = caches.appendingPathComponent("com.acme.codepilot", isDirectory: true)
        let mixedUpper = containers.appendingPathComponent("com.acme.CodePilot", isDirectory: true)
        let figmaDesktop = caches.appendingPathComponent("com.figma.Desktop", isDirectory: true)
        let raycastMac = caches.appendingPathComponent("com.raycast.macos", isDirectory: true)
        let slackGap = caches.appendingPathComponent("com.tinyspeck.slackmacgap", isDirectory: true)
        for dir in [mixedLower, mixedUpper, figmaDesktop, raycastMac, slackGap] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 5, count: 8 * 1024).write(to: dir.appendingPathComponent("blob.bin"))
        }

        let orphans = AppUninstallerService().scanOrphanRemnants(
            installedApps: [],
            startupItems: [staleStartup],
            homeDirectory: tempHome.path,
            includeSystemAppsInWhitelist: false,
            installHistoryPath: installHistoryURL.path
        )

        let byID = Dictionary(uniqueKeysWithValues: orphans.map { ($0.bundleIdentifier.lowercased(), $0) })
        #expect(byID["com.vendor.cryptic1"]?.displayName == "Super Sketch")
        #expect(byID["com.vendor.legacybox"]?.displayName == "Legacy Reader")
        #expect(byID["com.vendor.trashedpkg"]?.displayName == "Fancy Editor")
        #expect(byID["com.vendor.pkgapp"]?.displayName == "Acme Video Pro")
        #expect(byID["com.vendor.pkgapp.helper"]?.displayName == "Acme Video Pro (Helper)")
        #expect(byID["com.vendor.oldvpn.daemon"]?.displayName == "Rocket VPN (Daemon)")
        #expect(byID["com.acme.codepilot"]?.bundleIdentifier == "com.acme.CodePilot")
        #expect(byID["com.acme.codepilot"]?.displayName == "CodePilot")
        #expect(byID["com.figma.desktop"]?.displayName == "Figma")
        #expect(byID["com.raycast.macos"]?.displayName == "Raycast")
        #expect(byID["com.tinyspeck.slackmacgap"]?.displayName == "Slack")
    }

    @Test func bundleIdentifierFallbackFormattingHandlesEdgeCases() {
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.openai.ChatGPT") == "ChatGPT")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.acme.iTerm2") == "iTerm2")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.spotify.client") == "Spotify")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.tencent.qq.macos") == "QQ")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.acme.WidgetStudio.helper") == "WidgetStudio (Helper)")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.acme.Editor.v2") == "Editor")
        #expect(AppUninstallerService.inferDisplayName(fromBundleIdentifier: "com.acme.my-cool-tool") == "My Cool Tool")
        #expect(AppUninstallerService.extractAppName(fromBundlePath: "/Users/demo/.Trash/OldApp 14.32.10.app") == "OldApp")
    }

    @Test func orphanScannerExcludesContainerWhoseOwnerBundleStillExists() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("tarsier-active-container-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let containers = tempHome.appendingPathComponent("Library/Containers", isDirectory: true)
        let caches = tempHome.appendingPathComponent("Library/Caches", isDirectory: true)
        try fm.createDirectory(at: containers, withIntermediateDirectories: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)

        func writeContainerMetadata(at containerURL: URL, bundleID: String, applicationBundle: String) throws {
            try fm.createDirectory(at: containerURL, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8 * 1024).write(to: containerURL.appendingPathComponent("data.bin"))
            let plist: [String: Any] = [
                "MCMMetadataIdentifier": bundleID,
                "MCMMetadataInfo": [
                    "SandboxProfileDataValidationInfo": [
                        "SandboxProfileDataValidationParametersKey": [
                            "application_bundle": applicationBundle
                        ]
                    ]
                ]
            ]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: containerURL.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))
        }

        // 1. 宿主包仍存在于磁盘（模拟深层目录的在用扩展，如 Adobe Sync 下的 .appex）：应连同同 ID 缓存一并排除
        let activeID = "com.adobe.accmac.ACCFinderSync"
        try writeContainerMetadata(
            at: containers.appendingPathComponent(activeID, isDirectory: true),
            bundleID: activeID,
            applicationBundle: "/System/Applications"
        )
        let activeCache = caches.appendingPathComponent(activeID, isDirectory: true)
        try fm.createDirectory(at: activeCache, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 8 * 1024).write(to: activeCache.appendingPathComponent("cache.bin"))

        // 2. 宿主包已不存在：仍应识别为孤儿残留
        let removedID = "com.vendor.deletedext"
        try writeContainerMetadata(
            at: containers.appendingPathComponent(removedID, isDirectory: true),
            bundleID: removedID,
            applicationBundle: "/Applications/DeletedSuite.app/Contents/PlugIns/DeletedExt.appex"
        )

        let orphans = AppUninstallerService().scanOrphanRemnants(
            installedApps: [],
            homeDirectory: tempHome.path,
            includeSystemAppsInWhitelist: false
        )

        let foundIDs = Set(orphans.map(\.bundleIdentifier))
        #expect(!foundIDs.contains(activeID))
        #expect(foundIDs.contains(removedID))
        #expect(orphans.count == 1)
    }

    @Test func applyOrphanTrashOutcomesUpdatesInPlaceWithoutDroppingFailedItems() {
        let containerItem = AppRemnantItem(
            name: "com.adobe.accmac.ACCFinderSync",
            path: "/Users/demo/Library/Containers/com.adobe.accmac.ACCFinderSync",
            category: .containers,
            sizeBytes: 2_000_000,
            isDirectory: true,
            isSystemScope: false
        )
        let cacheItem = AppRemnantItem(
            name: "com.adobe.accmac.ACCFinderSync",
            path: "/Users/demo/Library/Caches/com.adobe.accmac.ACCFinderSync",
            category: .caches,
            sizeBytes: 500_000,
            isDirectory: true,
            isSystemScope: false
        )
        let staleItem = AppRemnantItem(
            name: "com.adobe.accmac.ACCFinderSync.plist",
            path: "/Users/demo/Library/Preferences/com.adobe.accmac.ACCFinderSync.plist",
            category: .preferences,
            sizeBytes: 4_096,
            isDirectory: false,
            isSystemScope: false
        )
        let otherGroup = OrphanRemnantGroup(
            bundleIdentifier: "com.other.orphan",
            displayName: "Other",
            items: [
                AppRemnantItem(
                    name: "com.other.orphan",
                    path: "/Users/demo/Library/Caches/com.other.orphan",
                    category: .caches,
                    sizeBytes: 100_000,
                    isDirectory: true,
                    isSystemScope: false
                )
            ]
        )
        let targetGroup = OrphanRemnantGroup(
            bundleIdentifier: "com.adobe.accmac.ACCFinderSync",
            displayName: "ACCFinderSync",
            items: [containerItem, cacheItem, staleItem]
        )

        // 部分失败：容器权限不足保留在原位，成功与已不存在项就地移除
        let partial = AppUninstallerService.applyOrphanTrashOutcomes(
            groupID: targetGroup.id,
            in: [targetGroup, otherGroup],
            outcomes: [
                containerItem.path: .permissionDenied(path: containerItem.path, message: "Operation not permitted"),
                cacheItem.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash"),
                staleItem.path: .notFound(path: staleItem.path)
            ]
        )
        #expect(partial.updatedGroups.count == 2)
        #expect(partial.updatedGroups[0].items == [containerItem])
        #expect(partial.report?.removedCount == 2)
        #expect(partial.report?.freedBytes == 500_000)
        #expect(partial.report?.failedItems.count == 1)
        #expect(partial.report?.hasContainerPermissionFailure == true)

        // 全部成功：整组移除，不影响其他分组
        let full = AppUninstallerService.applyOrphanTrashOutcomes(
            groupID: otherGroup.id,
            in: partial.updatedGroups,
            outcomes: [
                otherGroup.items[0].path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash")
            ]
        )
        #expect(full.updatedGroups.count == 1)
        #expect(full.updatedGroups[0].id == targetGroup.id)
        #expect(full.report?.failedItems.isEmpty == true)
        #expect(full.report?.removedCount == 1)
    }

    @Test func classifyTrashErrorInspectsUnderlyingErrors() {
        let permUnderlying = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: nil)
        let wrappedPerm = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteUnknownError,
            userInfo: [
                NSLocalizedDescriptionKey: "Failed to move item",
                NSUnderlyingErrorKey: permUnderlying
            ]
        )
        let permOutcome = StorageActionService.classifyTrashError(wrappedPerm, path: "/Users/demo/Library/Containers/com.test.app")
        if case .permissionDenied = permOutcome {
            // expected
        } else {
            Issue.record("Expected .permissionDenied, got \(permOutcome)")
        }

        let busyUnderlying = NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY), userInfo: nil)
        let wrappedBusy = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteUnknownError,
            userInfo: [
                NSLocalizedDescriptionKey: "Resource busy",
                NSUnderlyingErrorKey: busyUnderlying
            ]
        )
        let busyOutcome = StorageActionService.classifyTrashError(wrappedBusy, path: "/Users/demo/Library/Caches/com.test.app")
        if case .busyOrLocked = busyOutcome {
            // expected
        } else {
            Issue.record("Expected .busyOrLocked, got \(busyOutcome)")
        }

        let finderBusy = NSError(domain: NSOSStatusErrorDomain, code: -47, userInfo: [NSLocalizedDescriptionKey: "File is busy"])
        let finderBusyOutcome = StorageActionService.classifyTrashError(finderBusy, path: "/Users/demo/Library/Caches/com.test.app")
        if case .busyOrLocked = finderBusyOutcome {
            // expected
        } else {
            Issue.record("Expected .busyOrLocked for fBsyErr, got \(finderBusyOutcome)")
        }
    }

    @Test func applyUninstallOutcomesUpdatesInstalledListInPlaceWithoutRescanning() {
        var alpha = makeFakeApp(name: "Alpha", bundlePath: "/Applications/Alpha.app", bundleID: "com.acme.alpha")
        alpha.bundleSizeBytes = 200_000_000
        alpha.hasMeasuredSize = true

        var beta = makeFakeApp(name: "Beta", bundlePath: "/Applications/Beta.app", bundleID: "com.acme.beta")
        beta.bundleSizeBytes = 900_000_000
        beta.hasMeasuredSize = true

        var gamma = makeFakeApp(name: "Gamma", bundlePath: "/Applications/Gamma.app", bundleID: "com.acme.gamma")
        gamma.bundleSizeBytes = 500_000_000
        gamma.hasMeasuredSize = true

        let allApps = [alpha, beta, gamma]
        // 模拟按体积排序后的可见顺序：Beta (900MB) -> Gamma (500MB) -> Alpha (200MB)
        let sizeOrderedPaths = [beta.bundlePath, gamma.bundlePath, alpha.bundlePath]

        let betaBundle = AppRemnantItem(
            name: "Beta.app",
            path: beta.bundlePath,
            category: .appBundle,
            sizeBytes: beta.bundleSizeBytes,
            isDirectory: true,
            isSystemScope: false
        )
        let betaCache = AppRemnantItem(
            name: "com.acme.beta",
            path: "/Users/demo/Library/Caches/com.acme.beta",
            category: .caches,
            sizeBytes: 30_000_000,
            isDirectory: true,
            isSystemScope: false
        )
        let betaPlan = AppUninstallPlan(
            app: beta,
            remnants: [betaBundle, betaCache],
            runningProcesses: [],
            relatedStartupItems: []
        )

        // 1. 正常彻底卸载：仅移除 Beta，保留其余应用已统计体积，并按可见顺序选中下一项 Gamma（而非字母序首项 Alpha）
        let full = AppUninstallerService.applyUninstallOutcomes(
            plan: betaPlan,
            in: allApps,
            outcomes: [
                betaBundle.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash"),
                betaCache.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash")
            ],
            orderedVisiblePaths: sizeOrderedPaths
        )
        #expect(full.appBundleRemoved)
        #expect(full.updatedPlan == nil)
        #expect(full.updatedApps == [alpha, gamma])
        #expect(full.updatedApps.allSatisfy { $0.hasMeasuredSize })
        #expect(full.nextSelectedAppPath == gamma.bundlePath)
        #expect(full.report.removedCount == 2)
        #expect(full.report.freedBytes == 930_000_000)
        #expect(full.report.failedItems.isEmpty)
        #expect(full.report.appName == "Beta")

        // 2. 删除可见列表末尾项时回退选中前一项
        let alphaBundle = AppRemnantItem(
            name: "Alpha.app",
            path: alpha.bundlePath,
            category: .appBundle,
            sizeBytes: alpha.bundleSizeBytes,
            isDirectory: true,
            isSystemScope: false
        )
        let alphaPlan = AppUninstallPlan(app: alpha, remnants: [alphaBundle], runningProcesses: [], relatedStartupItems: [])
        let tailRemoved = AppUninstallerService.applyUninstallOutcomes(
            plan: alphaPlan,
            in: full.updatedApps,
            outcomes: [alphaBundle.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash")],
            orderedVisiblePaths: [gamma.bundlePath, alpha.bundlePath]
        )
        #expect(tailRemoved.nextSelectedAppPath == gamma.bundlePath)
        #expect(tailRemoved.updatedApps == [gamma])

        // 3. 搜索过滤后仅剩唯一匹配项被卸载时，不自动跳选列表外隐藏应用
        let filteredRemoved = AppUninstallerService.applyUninstallOutcomes(
            plan: alphaPlan,
            in: allApps,
            outcomes: [alphaBundle.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash")],
            orderedVisiblePaths: [alpha.bundlePath]
        )
        #expect(filteredRemoved.appBundleRemoved)
        #expect(filteredRemoved.updatedApps == [beta, gamma])
        #expect(filteredRemoved.nextSelectedAppPath == nil)
    }

    @Test func applyUninstallOutcomesPreservesAppWhenBundleRemainsAndKeepsFailureContext() {
        let app = makeFakeApp(name: "Demo", bundlePath: "/Applications/Demo.app", bundleID: "com.acme.demo")
        let other = makeFakeApp(name: "Other", bundlePath: "/Applications/Other.app", bundleID: "com.acme.other")

        let appItem = AppRemnantItem(
            name: "Demo.app",
            path: app.bundlePath,
            category: .appBundle,
            sizeBytes: app.bundleSizeBytes,
            isDirectory: true,
            isSystemScope: false,
            isSelected: false
        )
        let cacheItem = AppRemnantItem(
            name: "com.acme.demo",
            path: "/Users/demo/Library/Caches/com.acme.demo",
            category: .caches,
            sizeBytes: 12_000,
            isDirectory: true,
            isSystemScope: false
        )
        let vanishedState = AppRemnantItem(
            name: "com.acme.demo.savedState",
            path: "/Users/demo/Library/Saved Application State/com.acme.demo.savedState",
            category: .logs,
            sizeBytes: 4_000,
            isDirectory: true,
            isSystemScope: false
        )
        let agentPlistPath = "/Users/demo/Library/LaunchAgents/com.acme.demo.plist"
        let agentItem = AppRemnantItem(
            name: "com.acme.demo.plist",
            path: agentPlistPath,
            category: .launchAgents,
            sizeBytes: 2_000,
            isDirectory: false,
            isSystemScope: false
        )
        let startup = StartupItem(
            label: "com.acme.demo",
            displayName: "Demo Agent",
            program: "/Applications/Demo.app/Contents/MacOS/Demo",
            plistPath: agentPlistPath,
            scope: .userAgent,
            isEnabled: true,
            isRunning: true,
            pid: 999,
            runAtLoad: true,
            keepAlive: false,
            startInterval: nil
        )
        let plan = AppUninstallPlan(
            app: app,
            remnants: [appItem, cacheItem, vanishedState, agentItem],
            runningProcesses: [ProcessCollector.ProcessIdentity(pid: 999, startTimeKey: 123)],
            relatedStartupItems: [startup]
        )

        // 1. 仅清理关联残留（未勾选应用本体），且启动项停用后 plist 删除失败：保留应用、就地更新残留与启动项状态
        let remnantsOnly = AppUninstallerService.applyUninstallOutcomes(
            plan: plan,
            in: [app, other],
            outcomes: [
                cacheItem.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash"),
                vanishedState.path: .notFound(path: vanishedState.path),
                agentItem.path: .busyOrLocked(path: agentItem.path, message: "Resource busy")
            ],
            stoppedStartupPaths: [agentPlistPath],
            orderedVisiblePaths: [app.bundlePath, other.bundlePath]
        )
        #expect(!remnantsOnly.appBundleRemoved)
        #expect(remnantsOnly.updatedApps == [app, other])
        #expect(remnantsOnly.nextSelectedAppPath == app.bundlePath)
        #expect(remnantsOnly.updatedPlan?.remnants == [appItem, agentItem])
        #expect(remnantsOnly.updatedPlan?.runningProcesses.isEmpty == true)
        #expect(remnantsOnly.updatedPlan?.relatedStartupItems.first?.isEnabled == false)
        #expect(remnantsOnly.updatedPlan?.relatedStartupItems.first?.isRunning == false)
        #expect(remnantsOnly.report.removedCount == 2)
        #expect(remnantsOnly.report.freedBytes == 12_000)
        #expect(remnantsOnly.report.lockedPaths == [agentItem.path])
        #expect(remnantsOnly.report.failedItems.count == 1)

        // 2. 应用本体移至废纸篓成功，但某残留被占用失败：移除应用并前进到下一应用，同时保留锁定路径与原应用名供提示横幅使用
        let partialBundleRemoved = AppUninstallerService.applyUninstallOutcomes(
            plan: plan,
            in: [app, other],
            outcomes: [
                appItem.path: .succeeded(detailZh: "已移至废纸篓", detailEn: "Moved to Trash"),
                cacheItem.path: .busyOrLocked(path: cacheItem.path, message: "Resource busy")
            ],
            orderedVisiblePaths: [app.bundlePath, other.bundlePath]
        )
        #expect(partialBundleRemoved.appBundleRemoved)
        #expect(partialBundleRemoved.updatedApps == [other])
        #expect(partialBundleRemoved.nextSelectedAppPath == other.bundlePath)
        #expect(partialBundleRemoved.report.appName == "Demo")
        #expect(partialBundleRemoved.report.lockedPaths == [cacheItem.path])
        #expect(partialBundleRemoved.report.failedItems.count == 1)
    }
}
