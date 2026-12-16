import Foundation
import CryptoKit
import Security
import Testing
@testable import Tarsier

struct AppUpdateTrustTests {
    @Test func requireOneValidDigestForTheExactAssetName() {
        let name = "Tarsier-1.0.zip"
        let hash = String(repeating: "aB", count: 32)
        let line = "\(hash)  \(name)"
        #expect(UpdateTrust.checksum(in: line, for: name) == hash.lowercased())
        #expect(UpdateTrust.checksum(in: "\(hash) *\(name)\r\n", for: name) == hash.lowercased())
        for invalid in ["", "bogus  \(name)", "\(hash)  other.zip", "\(hash)  dir/\(name)",
                        "\(line)\n\(line)", String(repeating: "z", count: 64) + "  " + name] {
            #expect(UpdateTrust.checksum(in: invalid, for: name) == nil)
        }
    }

    private let base = "https://github.com/D-xuanmo/tarsier/releases/download/v1.0/"
    private let hash = String(repeating: "a", count: 64)

    private func asset(_ name: String, digest: String? = nil) -> [String: String] {
        var asset = ["name": name, "browser_download_url": base + name]
        asset["digest"] = digest
        return asset
    }

    @MainActor
    private func parse(_ assets: [[String: String]], trust: UpdateTrust? = .adHoc) throws -> AppUpdateManager.FetchOutcome {
        let data = try JSONSerialization.data(withJSONObject: ["tag_name": "v1.0", "assets": assets])
        return try AppUpdateManager.parseRelease(data, currentVersion: "0.9", trust: trust)
    }

    @MainActor
    @Test func adHocUpdatesPreferZipAndAcceptDmg() throws {
        let zip = asset("Tarsier.zip", digest: "sha256:" + hash)
        let dmg = asset("Tarsier.dmg", digest: "sha256:" + hash)
        let sums = asset("SHA256SUMS.txt")
        for (assets, expectedName) in [([dmg, zip, sums], "Tarsier.zip"), ([dmg, sums], "Tarsier.dmg")] {
            guard case .updateAvailable(let release) = try parse(assets) else {
                Issue.record("Expected an in-app update for \(expectedName)")
                continue
            }
            #expect(release.downloadURL.absoluteString == base + expectedName)
            #expect(release.checksumURL.absoluteString == base + "SHA256SUMS.txt")
            #expect(release.assetDigest == "sha256:" + hash)
            #expect(release.signatureRequirement == UpdateTrust.adHoc.requirement(for: "1.0"))
        }
    }

    @MainActor
    @Test func rejectMissingOrUntrustedUpdateMetadata() throws {
        let zip = asset("Tarsier.zip", digest: "sha256:" + hash)
        let sums = asset("SHA256SUMS.txt")
        #expect(try parse([zip, sums], trust: nil) == .failed(.invalidPublisher))
        #expect(try parse([zip]) == .failed(.missingChecksum))
        #expect(try parse([asset("Tarsier.zip"), sums]) == .failed(.missingChecksum))
        #expect(try parse([asset("Tarsier.zip", digest: "sha256:bad"), sums]) == .failed(.missingChecksum))
        #expect(try parse([asset("Tarsier.pkg"), sums]) == .failed(.noDownloadableAsset))
        #expect(try parse([asset("../Tarsier.zip", digest: "sha256:" + hash), sums]) == .failed(.noDownloadableAsset))
        var foreign = zip
        foreign["browser_download_url"] = "https://example.org/Tarsier.zip"
        #expect(try parse([foreign, sums]) == .failed(.noDownloadableAsset))
        var stale = sums
        stale["browser_download_url"] = base.replacingOccurrences(of: "v1.0", with: "v0.9") + "SHA256SUMS.txt"
        #expect(try parse([zip, stale]) == .failed(.missingChecksum))
        #expect(UpdateTrust.adHoc.requirement(for: "1.0\" or true") == nil)
    }

    @MainActor
    @Test func adHocArchiveChecksSignatureVersionAndInstalledExecutable() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Tarsier update '\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Tarsier.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Tarsier")
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)

        func run(_ tool: String, _ args: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = args
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        func sign(version: String) throws {
            let plist = ["CFBundleIdentifier": "com.tarsier.monitor", "CFBundleExecutable": "Tarsier",
                         "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
            try #require(run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) == 0)
        }

        func stage(trust: UpdateTrust, digest: String? = nil, checksum: String? = nil) throws -> StagedAppUpdate {
            let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let archive = directory.appendingPathComponent("Tarsier.zip")
            try #require(run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, archive.path]) == 0)
            let sha = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
            let zip = asset("Tarsier.zip", digest: "sha256:" + (digest ?? sha))
            let result = try parse([zip, asset("SHA256SUMS.txt")], trust: trust)
            guard case .updateAvailable(let release) = result else { throw AppUpdateFailure.invalidResponse }
            return try AppUpdateManager.verifyAndExtractUpdate(
                release: release, archiveURL: archive, stagingDirectory: directory,
                expectedSHA256: checksum ?? sha
            )
        }

        try sign(version: "0.9")
        var code: SecStaticCode?
        try #require(SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess)
        let signed = try #require(code)
        let identity = try #require(UpdateTrust.identity(of: signed))
        #expect(identity == .adHoc)
        #expect(throws: AppUpdateFailure.invalidPublisher) { try stage(trust: identity) }

        try sign(version: "1.0")
        #expect(throws: AppUpdateFailure.checksumMismatch) { try stage(trust: identity, digest: hash) }
        #expect(throws: AppUpdateFailure.checksumMismatch) { try stage(trust: identity, digest: hash, checksum: hash) }
        #expect(throws: AppUpdateFailure.invalidPublisher) { try stage(trust: .publisher("anchor apple generic")) }
        let staged = try stage(trust: identity)

        // 只替换临时目录中的副本，绝不使用测试宿主推导出的安装路径。
        let target = root.appendingPathComponent("installed/Tarsier.app")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let local = StagedAppUpdate(
            release: staged.release, stagingDirectory: staged.stagingDirectory, appBundleURL: staged.appBundleURL,
            archiveSHA256: staged.archiveSHA256, executableSHA256: staged.executableSHA256,
            targetInstallURL: target, replacesCurrentBundle: true
        )
        let script = AppUpdateManager.replacementScript(for: local)
        try #require(run("/bin/sh", ["-c", script]) == 0)
        let installed = target.appendingPathComponent("Contents/MacOS/Tarsier")
        let original = try Data(contentsOf: installed)
        let replacement = local.appBundleURL.appendingPathComponent("Contents/MacOS/Tarsier")
        try fm.removeItem(at: replacement)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: replacement)
        try #require(run("/usr/bin/codesign", ["--force", "--sign", "-", local.appBundleURL.path]) == 0)
        try #require(run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "-R=" + staged.release.signatureRequirement, local.appBundleURL.path]) == 0)
        #expect(try run("/bin/sh", ["-c", script]) != 0)
        #expect(try Data(contentsOf: installed) == original)

        // 用同一个已签名的更新包模拟“稍后重启”，恢复时不能信任上次的安装位置。
        let suite = "TarsierStagedTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Date().timeIntervalSince1970, forKey: "last_update_check_ts")
        var checksumRequests = 0
        var checkResult: AppUpdateManager.FetchOutcome?
        func manager() -> AppUpdateManager {
            AppUpdateManager(defaults: defaults, cacheDirectory: root, currentVersion: "0.9", trust: identity, fetch: { _, _ in
                if let checkResult { return checkResult }
                Issue.record("Restoring a pending update must not make a network request")
                return .failed(.noInternet)
            }, fetchChecksum: { _, _ in
                checksumRequests += 1
                if checksumRequests == 1 { throw AppUpdateFailure.noInternet }
                return hash
            })
        }
        func restored() async throws -> AppUpdateManager {
            let instance = manager()
            for _ in 0..<300 where instance.isPreparing { try await Task.sleep(for: .milliseconds(10)) }
            return instance
        }

        manager().markReadyToInstall(local)
        let ready = try await restored()
        #expect(ready.status == .downloaded(staged.release, error: nil))
        #expect(checksumRequests == 0)
        #expect(!fm.fileExists(atPath: local.appBundleURL.path))
        #expect(ready.shouldShowUpdateDot)
        #expect(!ready.isUpdating)

        checkResult = .failed(.timedOut)
        ready.checkForUpdates()
        await ready.activeCheckTask?.value
        #expect(ready.status == .downloaded(staged.release, error: nil))
        #expect(ready.refreshError == .timedOut)
        checkResult = .updateAvailable(staged.release)
        ready.checkForUpdates()
        await ready.activeCheckTask?.value
        #expect(ready.status == .downloaded(staged.release, error: nil))
        #expect(ready.refreshError == nil)
        #expect(checksumRequests == 0)
        checkResult = nil

        ready.startUpdate(for: staged.release)
        #expect(ready.isPreparing)
        for _ in 0..<300 where ready.isPreparing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(checksumRequests == 1)
        #expect(ready.status == .downloaded(staged.release, error: .noInternet))

        ready.startUpdate(for: staged.release)
        for _ in 0..<300 where ready.isPreparing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(checksumRequests == 2)
        #expect(ready.status == .installFailed(staged.release, error: .checksumMismatch))
        #expect(!fm.fileExists(atPath: staged.stagingDirectory.path))

        let damaged = try stage(trust: identity)
        manager().markReadyToInstall(damaged)
        let archive = damaged.stagingDirectory.appendingPathComponent("Tarsier.zip")
        try #require(fm.fileExists(atPath: archive.path))
        try Data("changed".utf8).write(to: archive)
        let tampered = try await restored()
        #expect(tampered.status == .installFailed(damaged.release, error: .checksumMismatch))
        #expect(!fm.fileExists(atPath: damaged.stagingDirectory.path))
        #expect(manager().availableRelease == damaged.release)
        #expect(!manager().isReadyToInstall)

        let missing = try stage(trust: identity)
        manager().markReadyToInstall(missing)
        let loaded = try await restored()
        try fm.removeItem(at: missing.stagingDirectory)
        let expired = try await restored()
        #expect(expired.status == .installFailed(missing.release, error: .cachedPackageUnavailable))
        loaded.startUpdate(for: missing.release)
        #expect(loaded.status == expired.status)
        #expect(checksumRequests == 2)
        #expect(!expired.isUpdating)
        #expect(try Data(contentsOf: installed) == original)

        let withdrawn = try stage(trust: identity)
        manager().markReadyToInstall(withdrawn)
        let pending = try await restored()
        checkResult = .upToDate(latestVersion: "0.9", note: .noPublishedRelease)
        pending.checkForUpdates()
        await pending.activeCheckTask?.value
        #expect(!pending.hasUpdateAvailable)
        #expect(!manager().hasUpdateAvailable)
        #expect(!fm.fileExists(atPath: withdrawn.stagingDirectory.path))
        #expect(checksumRequests == 2)
    }
}
