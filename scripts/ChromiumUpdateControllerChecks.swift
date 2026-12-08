import Foundation
import CryptoKit
import BrowserCore

@main struct ChromiumUpdateControllerChecks {
    @MainActor static func main() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        let tag = "v0.26.0-preview.1", commit = String(repeating: "a", count: 40)
        let signer = Curve25519.Signing.PrivateKey()
        let digest = SHA256.hash(data: Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        let chrome = "AlcoveChromium-0.26.0-arm64-preview.dmg", wk = "Alcove-0.26.0-universal-unsigned-preview.dmg"
        let root = "https://github.com/SinfulSoul007/alcove/releases/download/\(tag)/"
        func catalog(_ names: [String]) throws -> Data {
            try JSONSerialization.data(withJSONObject: [["tag_name": tag, "draft": false, "prerelease": true, "assets": names.map { ["name": $0, "browser_download_url": root + $0, "state": "uploaded", "size": 3, "digest": "sha256:" + digest] as [String: Any] }]])
        }
        func payload(_ isChrome: Bool) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["version": 1, "product": isChrome ? "dev.openbrowser.chromium-preview" : "dev.openbrowser.mac", "tag": tag, "commit": commit, "installers": [["filename": isChrome ? chrome : wk, "size": 3, "sha256": digest]]], options: .sortedKeys)
        }
        let chromePayload = try payload(true), wkPayload = try payload(false)
        let chromeSignature = try signer.signature(for: chromePayload), wkSignature = try signer.signature(for: wkPayload)
        let chromeOnly = try catalog([chrome]), wkOnly = try catalog([wk]), mixed = try catalog([wk, chrome])
        var requests: [URL] = []
        func transport(_ catalog: Data, corrupt: Bool = false, wrongOrigin: Bool = false) -> UpdateController.Transport {
            { request in
                let url = request.url!; requests.append(url)
                var bytes = catalog, responseURL = url, status = 200
                switch url.lastPathComponent {
                case "AlcoveChromium-update-manifest-v1.json":
                    bytes = chromePayload
                    if corrupt { bytes.append(32) }
                    if wrongOrigin { responseURL = URL(string: "https://example.com/manifest.json")! }
                case "AlcoveChromium-update-manifest-v1.sig": bytes = chromeSignature
                case "Alcove-update-manifest-v1.json": bytes = wkPayload
                case "Alcove-update-manifest-v1.sig": bytes = wkSignature
                default: if url != UpdateCatalog.apiURL { status = 404; bytes = Data() }
                }
                return (bytes, HTTPURLResponse(url: responseURL, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let valid = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, transport: transport(chromeOnly))
        await valid.check(channel: .preview)
        check(valid.offer?.asset.filename == chrome && valid.authenticatedUpdate?.asset.sha256 == digest, "Chromium checks its signed release and offers the authenticated Chromium package")
        check(requests == [UpdateCatalog.apiURL, URL(string: root + "AlcoveChromium-update-manifest-v1.json")!, URL(string: root + "AlcoveChromium-update-manifest-v1.sig")!], "Chromium requests only its catalog and separate product manifest files")
        requests = []
        let missing = UpdateController(installedTag: "v0.25.0", product: .chromiumPreview, transport: transport(chromeOnly))
        check(!missing.updatesEnabled, "A Chromium build without its pinned update key is disabled")
        await missing.check(channel: .preview)
        check(requests.isEmpty && missing.offer == nil && missing.lastChecked == nil, "Missing-key Chromium builds never fall back to unsigned catalog offers")
        let other = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, transport: transport(wkOnly))
        await other.check(channel: .preview)
        check(other.offer == nil && other.result == .upToDate, "Chromium ignores WebKit-only releases from the same repository")
        let combined = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, transport: transport(mixed))
        await combined.check(channel: .preview)
        check(combined.offer?.asset.filename == chrome && combined.authenticatedUpdate?.asset.filename == chrome, "A mixed release cannot switch the selected engine product")
        let corrupted = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, transport: transport(chromeOnly, corrupt: true))
        await corrupted.check(channel: .preview)
        check(corrupted.offer == nil && corrupted.authenticatedUpdate == nil && corrupted.error != nil, "Mutated Chromium signed bytes produce an error and no offer")
        let redirected = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, transport: transport(chromeOnly, wrongOrigin: true))
        await redirected.check(channel: .preview)
        check(redirected.offer == nil && redirected.error != nil, "A Chromium manifest from another origin cannot authenticate an offer")
        let ordinary = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, transport: transport(wkOnly))
        await ordinary.check(channel: .preview)
        check(ordinary.offer?.asset.filename == wk && ordinary.authenticatedUpdate?.asset.sha256 == digest, "The existing signed WebKit controller remains compatible")
        let disabled = UpdateController(installedTag: "v0.25.0", trustedSigningKey: signer.publicKey, product: .chromiumPreview, updatesEnabled: false, transport: transport(chromeOnly))
        check(!disabled.updatesEnabled, "An explicitly disabled Chromium build stays disabled even with a key")
        print("Chromium update controller: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
