import Foundation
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

    @Test func missingChecksumDisablesInAppInstallation() {
        let release = AppReleaseInfo(
            version: "1.0", tagName: "v1.0", title: "", notes: "", publishedAt: nil,
            pageURL: TarsierLinks.releasesURL, downloadURL: TarsierLinks.releasesURL,
            downloadAssetName: "Tarsier.zip", downloadAssetSize: nil, checksumURL: nil
        )
        #expect(!release.supportsInAppUpdate)
        #expect(UpdateTrust.requirement(for: "invalid version") == nil)
    }
}
