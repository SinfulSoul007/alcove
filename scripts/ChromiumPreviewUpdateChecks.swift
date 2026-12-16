import Foundation
import CryptoKit
import BrowserCore

@main struct ChromiumPreviewUpdateChecks {
    @MainActor static func main() async {
        var checks = 0, failures = 0, requests = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }
        let api = UpdateCatalog.apiURL
        let bytes = Data("[{\"tag_name\":\"v9.0.0\",\"draft\":false,\"prerelease\":false,\"assets\":[{\"name\":\"Alcove-9.0.0-universal-unsigned-preview.zip\",\"browser_download_url\":\"https://github.com/SinfulSoul007/alcove/releases/download/v9.0.0/Alcove-9.0.0-universal-unsigned-preview.zip\",\"state\":\"uploaded\",\"size\":1234}]}]".utf8)
        let disabled = UpdateController(installedTag: "v0.25.0", updatesEnabled: false, transport: { _ in
            requests += 1
            return (bytes, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        check(!disabled.updatesEnabled, "Chromium preview exposes no eligible update channel")
        await disabled.check(channel: .stable)
        await disabled.check(channel: .preview)
        check(requests == 0, "Manual and automatic channel attempts cannot fetch the WebKit catalog")
        check(disabled.offer == nil && disabled.installerAsset == nil && disabled.authenticatedUpdate == nil,
              "Disabled preview cannot offer or download a WebKit installer")
        check(disabled.result == nil && disabled.lastChecked == nil && !disabled.checking,
              "Disabled updater publishes no misleading check result")
        let priorRequests = requests
        let ordinary = UpdateController(installedTag: "v0.25.0", transport: { _ in
            requests += 1
            return (bytes, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        await ordinary.check(channel: .stable)
        check(ordinary.offer?.tag == "v9.0.0" && requests == priorRequests + 1, "Existing WebKit catalog behavior stays available")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-updates-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let derivedProduct = "dev.openbrowser.chromium-derived-preview"
        let installed = "v0.25.0-chromium-derived-preview.1"
        let info: [String: Any] = [
            "CFBundleIdentifier": derivedProduct, "CFBundlePackageType": "APPL",
            "AlcoveChromiumEngineSource": String(repeating: "a", count: 40),
            "AlcoveReleaseTag": installed, "AlcoveUpdateProduct": derivedProduct,
            "AlcoveUpdateSigningPublicKey": "2LeSS0NhVxzm0E6xTeqEcFpdL1PyZ9LgLd1APsA71rg=",
            "AlcovePreviewRuntimeQualified": true,
        ]
        func bundle(_ changes: [String: Any]) throws -> Bundle {
            let path = root.appendingPathComponent(UUID().uuidString + ".app")
            let contents = path.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info.merging(changes) { _, new in new },
                                               format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            guard let bundle = Bundle(url: path) else { throw CocoaError(.fileReadCorruptFile) }
            return bundle
        }
        func configured(_ changes: [String: Any] = [:], tag: String? = nil, as product: UpdateProduct = .chromiumPreview) throws -> UpdateController {
            UpdateController(installedTag: tag ?? installed, product: product, bundle: try bundle(changes))
        }
        do {
            let ready = try configured()
            check(ready.product.rawValue == derivedProduct && ready.updatesEnabled,
                  "An ordinary Chromium owner selects its qualified derived update identity")
            let buildOnly = try configured(["AlcovePreviewRuntimeQualified": false])
            check(buildOnly.product.rawValue == derivedProduct && !buildOnly.updatesEnabled && buildOnly.result == nil,
                  "The compile-only derived bundle cannot request or show any update")
            let privateReady = ready.makePrivateController(), privateBuildOnly = buildOnly.makePrivateController()
            check(privateReady.product.rawValue == derivedProduct && privateReady.updatesEnabled &&
                  privateBuildOnly.product.rawValue == derivedProduct && !privateBuildOnly.updatesEnabled,
                  "Private windows preserve the resolved Chromium product and runtime qualification")
            check(try !configured(["AlcovePreviewRuntimeQualified": 1]).updatesEnabled &&
                  !configured(["AlcoveChromiumEngineSource": "other"]).updatesEnabled,
                  "Derived updates require qualified Boolean metadata and an exact engine source format")
            check(try !configured(["AlcoveUpdateProduct": "dev.openbrowser.chromium-preview"]).updatesEnabled &&
                  !configured(["AlcoveUpdateSigningPublicKey": "invalid"]).updatesEnabled &&
                  !configured(tag: "v0.25.0-preview.1").updatesEnabled,
                  "Derived updates require their own metadata, valid publisher pin and release tag")
            check(try !configured(["CFBundleIdentifier": derivedProduct + "-diagnostic"]).updatesEnabled &&
                  !configured(as: .webKit).updatesEnabled,
                  "Diagnostic and WebKit owners cannot start the derived update lane")
            let releaseTag = "v0.26.0-chromium-derived-preview.1"
            let name = "AlcoveChromiumDerived-0.26.0-arm64-preview.dmg"
            let releaseRoot = "https://github.com/SinfulSoul007/alcove/releases/download/\(releaseTag)/"
            let manifestURL = URL(string: releaseRoot + "AlcoveChromiumDerived-update-manifest-v1.json")!
            let signatureURL = URL(string: releaseRoot + "AlcoveChromiumDerived-update-manifest-v1.sig")!
            let digest = String(repeating: "a", count: 64), signer = Curve25519.Signing.PrivateKey()
            let manifest = try UpdateReleaseManifest.makePayload(tag: releaseTag, commit: String(repeating: "b", count: 40),
                installers: [.init(filename: name, size: 3, sha256: digest)], product: ready.product)
            let signed = try signer.signature(for: manifest)
            let catalog = try JSONSerialization.data(withJSONObject: [["tag_name": releaseTag, "draft": false, "prerelease": true,
                "assets": [["name": name, "browser_download_url": releaseRoot + name, "state": "uploaded", "size": 3]]]])
            var derivedRequests: [URL] = []
            let controller = UpdateController(installedTag: installed, trustedSigningKey: signer.publicKey, product: ready.product) { request in
                let url = request.url!
                derivedRequests.append(url)
                let bodies = [api: catalog, manifestURL: manifest, signatureURL: signed]
                return (bodies[url] ?? Data(), HTTPURLResponse(url: url, statusCode: bodies[url] == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!)
            }
            await controller.check(channel: .preview)
            check(derivedRequests == [api, manifestURL, signatureURL] && controller.authenticatedUpdate?.asset.sha256 == digest &&
                  controller.offer?.asset.filename == name, "A derived check requests only its own signed release metadata and authenticates the installer")
        } catch {
            check(false, "Bundle update identity fixture failed: \(error.localizedDescription)")
        }
        print("\(checks) preview updater checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
