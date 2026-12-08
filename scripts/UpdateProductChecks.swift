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
        func payload(product: String, filename: String, releaseTag: String? = nil) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["version": 1, "product": product, "tag": releaseTag ?? tag, "commit": commit, "installers": [["filename": filename, "size": 3, "sha256": digest]]], options: .sortedKeys)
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
        if let derived = UpdateProduct(rawValue: "dev.openbrowser.chromium-derived-preview") {
            let installed = "v0.25.0-chromium-derived-preview.1"
            let derivedTag = "v0.26.0-chromium-derived-preview.1"
            let derivedName = "AlcoveChromiumDerived-0.26.0-arm64-preview.dmg"
            let exact = try release(derivedTag, [derivedName, chromeName, webkitName])
            let mislabeled = try release("v99.0.0-preview.1", ["AlcoveChromiumDerived-99.0.0-arm64-preview.dmg"])
            let derivedOffer = try UpdateCatalog.latest(in: [mislabeled, mixed, exact], installedTag: installed, channel: .preview, product: derived)
            check(derivedOffer?.asset.filename == derivedName && derivedOffer?.tag == derivedTag, "Derived updates select the exact product and canonical derived tag")
            check(try UpdateCatalog.latest(in: [mislabeled, mixed], installedTag: installed, channel: .preview, product: derived) == nil,
                  "Retained and WebKit tags cannot advertise a derived installer")
            check(try UpdateCatalog.latest(in: [exact], installedTag: "v0.25.0-preview.1", channel: .preview, product: .chromiumPreview) == nil &&
                  (try UpdateCatalog.latest(in: [exact], installedTag: "v0.25.0-preview.1", channel: .preview)) == nil,
                  "A derived release tag cannot advertise WebKit or retained Chromium installers")
            check((try? UpdateCatalog.latest(in: [exact], installedTag: "v0.25.0-preview.1", channel: .preview, product: derived)) == nil,
                  "A derived catalog refuses an installed tag from a different channel")
            check(try UpdateCatalog.latest(in: [exact], installedTag: derivedTag, channel: .preview, product: derived) == nil &&
                  (try UpdateCatalog.latest(in: [exact], installedTag: installed, channel: .stable, product: derived)) == nil,
                  "Derived updates reject equal versions and respect the stable filter")
            let installer = UpdateReleaseManifest.Installer(filename: derivedName, size: 3, sha256: digest)
            let signed = try UpdateReleaseManifest.makePayload(tag: derivedTag, commit: commit, installers: [installer], product: derived)
            let signature = try signer.signature(for: signed)
            check((try? UpdateReleaseManifest.authenticate(derivedOffer ?? offer(derivedName), payload: signed, signature: signature, trustedKey: signer.publicKey, product: derived))?.asset.verify(Data("abc".utf8)) == true,
                  "A genuine signed derived manifest verifies the exact downloaded bytes")
            let impostorChrome = try payload(product: UpdateProduct.chromiumPreview.rawValue, filename: derivedName, releaseTag: derivedTag)
            let impostorWebKit = try payload(product: UpdateProduct.webKit.rawValue, filename: derivedName, releaseTag: derivedTag)
            check((try? UpdateReleaseManifest.authenticate(derivedOffer ?? offer(derivedName), payload: impostorChrome, signature: signer.signature(for: impostorChrome), trustedKey: signer.publicKey, product: derived)) == nil &&
                  (try? UpdateReleaseManifest.authenticate(derivedOffer ?? offer(derivedName), payload: impostorWebKit, signature: signer.signature(for: impostorWebKit), trustedKey: signer.publicKey, product: derived)) == nil &&
                  (try? UpdateReleaseManifest.authenticate(derivedOffer ?? offer(derivedName), payload: signed, signature: signature, trustedKey: signer.publicKey, product: .chromiumPreview)) == nil,
                  "A shared publisher key cannot authenticate another product's manifest")
            check((try? UpdateReleaseManifest.makePayload(tag: tag, commit: commit, installers: [installer], product: derived)) == nil &&
                  (try? UpdateReleaseManifest.makePayload(tag: derivedTag, commit: commit, installers: [.init(filename: chromeName, size: 3, sha256: digest)], product: derived)) == nil &&
                  (try? UpdateReleaseManifest.makePayload(tag: derivedTag, commit: commit, installers: [.init(filename: webkitName, size: 3, sha256: digest)], product: .webKit)) == nil,
                  "Manifest generation rejects other product installer names and tag lanes")
            check(UpdateReleaseManifest.payloadFilename(for: derived) == "AlcoveChromiumDerived-update-manifest-v1.json" &&
                  UpdateReleaseManifest.signatureFilename(for: derived) == "AlcoveChromiumDerived-update-manifest-v1.sig",
                  "Derived release manifests use their own public asset names")
        } else {
            check(false, "The derived engine has its own update product")
        }
        print("Update products: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
