import Foundation
import CryptoKit
@testable import BrowserCore

@main struct UpdateProductChecks {
    static func main() throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        let tag = "v0.26.0-preview.1", commit = String(repeating: "a", count: 40)
        let chromeName = "AlcoveChromium-0.26.0-arm64-preview.dmg"
        let webkitName = "Alcove-0.26.0-universal-unsigned-preview.dmg"
        let digest = SHA256.hash(data: Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        func release(_ tag: String, _ names: [String]) throws -> Release {
            let assets = names.map { name in ["name": name, "browser_download_url": "https://github.com/SinfulSoul007/alcove/releases/download/\(tag)/\(name)", "state": "uploaded", "size": 3, "digest": "sha256:" + digest] as [String: Any] }
            let object: [String: Any] = ["tag_name": tag, "draft": false, "prerelease": true, "assets": assets]
            return try JSONDecoder().decode(Release.self, from: JSONSerialization.data(withJSONObject: object))
        }
        func offer(_ name: String) -> UpdateOffer {
            UpdateOffer(version: SemanticVersion(tag)!, tag: tag, title: tag, notes: "", releaseURL: URL(string: "https://github.com/SinfulSoul007/alcove/releases/tag/" + tag)!, asset: UpdateAsset(filename: name, downloadURL: URL(string: "https://github.com/SinfulSoul007/alcove/releases/download/\(tag)/\(name)")!, size: 3, sha256: digest))
        }
        let mixed = try release(tag, [webkitName, chromeName])
        let webkitOnly = try release("v99.0.0-preview.1", ["Alcove-99.0.0-universal-unsigned-preview.dmg"])
        let chrome = try UpdateCatalog.latest(in: [mixed, webkitOnly], installedTag: "v0.25.0", channel: .preview, product: .chromiumPreview)
        check(chrome?.tag == tag && chrome?.asset.filename == chromeName, "Chromium chooses its own installer even beside a newer WebKit release")
        check(try UpdateCatalog.latest(in: [webkitOnly], installedTag: "v0.25.0", channel: .preview, product: .chromiumPreview) == nil, "A WebKit-only catalog supplies no Chromium update")
        check(try UpdateCatalog.latest(in: [mixed], installedTag: "v0.25.0", channel: .preview)?.asset.filename == webkitName, "Existing WebKit callers retain their installer selection")
        let signer = Curve25519.Signing.PrivateKey()
        func payload(product: String, filename: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["version": 1, "product": product, "tag": tag, "commit": commit, "installers": [["filename": filename, "size": 3, "sha256": digest]]], options: .sortedKeys)
        }
        let chromePayload = try payload(product: "dev.openbrowser.chromium-preview", filename: chromeName)
        let wkPayload = try payload(product: "dev.openbrowser.mac", filename: webkitName)
        let accepted = try? UpdateReleaseManifest.authenticate(offer(chromeName), payload: chromePayload, signature: signer.signature(for: chromePayload), trustedKey: signer.publicKey, product: .chromiumPreview)
        check(accepted?.asset.filename == chromeName && accepted?.asset.verify(Data("abc".utf8)) == true, "A genuine Chromium publisher signature authenticates the exact Chromium installer")
        check((try? UpdateReleaseManifest.authenticate(offer(webkitName), payload: wkPayload, signature: signer.signature(for: wkPayload), trustedKey: signer.publicKey, product: .chromiumPreview)) == nil, "Even the same publisher key cannot authenticate a WebKit package for Chromium")
        check((try? UpdateReleaseManifest.authenticate(offer(chromeName), payload: chromePayload, signature: signer.signature(for: chromePayload), trustedKey: signer.publicKey)) == nil, "Existing WebKit verification rejects the Chromium product")
        let made = try? UpdateReleaseManifest.makePayload(tag: tag, commit: commit, installers: [.init(filename: chromeName, size: 3, sha256: digest)], product: .chromiumPreview)
        let decoded = made.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        check(decoded?["product"] as? String == "dev.openbrowser.chromium-preview", "Publisher generation binds the Chromium product into the signed bytes")
        check((try? UpdateReleaseManifest.makePayload(tag: tag, commit: commit, installers: [.init(filename: webkitName, size: 3, sha256: digest)], product: .chromiumPreview)) == nil, "Chromium publication refuses an installer from the other product")
        check((try? UpdateReleaseManifest.makePayload(tag: tag, commit: commit, installers: [.init(filename: "AlcoveChromium-0.26.0-x86_64-preview.dmg", size: 3, sha256: digest)], product: .chromiumPreview)) == nil, "The ARM64 Chromium preview does not accept an unqualified architecture")
        check(try UpdateCatalog.latest(in: [mixed], installedTag: tag, channel: .preview, product: .chromiumPreview) == nil, "Chromium still rejects equal-version updates")
        print("Update products: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
