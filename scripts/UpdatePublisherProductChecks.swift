import Foundation
import CryptoKit
@testable import BrowserCore

@main struct UpdatePublisherProductChecks {
    static func main() throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let executable = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-publisher-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        // Publicly reproducible synthetic test material; never the release key.
        let bytes = Data(repeating: 7, count: 32), signer = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 7, count: 32))
        let key = root.appendingPathComponent("synthetic-key")
        guard FileManager.default.createFile(atPath: key.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { exit(2) }
        let tag = "v0.26.0-preview.1", commit = String(repeating: "a", count: 40)
        let chrome = root.appendingPathComponent("AlcoveChromium-0.26.0-arm64-preview.dmg")
        let wk = root.appendingPathComponent("Alcove-0.26.0-universal-unsigned-preview.dmg")
        try Data("abc".utf8).write(to: chrome); try Data("abc".utf8).write(to: wk)
        func run(_ product: String?, installer: URL, output: URL, releaseTag: String? = nil) throws -> Int32 {
            let task = Process(), pipe = Pipe()
            task.executableURL = executable
            task.environment = ["ALCOVE_EXPECTED_UPDATE_SIGNING_PUBLIC_KEY": signer.publicKey.rawRepresentation.base64EncodedString()]
            task.arguments = (product.map { ["--product", $0] } ?? []) + [releaseTag ?? tag, commit, key.path, output.path, installer.path]
            task.standardOutput = pipe; task.standardError = pipe
            try task.run(); task.waitUntilExit(); _ = pipe.fileHandleForReading.readDataToEndOfFile()
            return task.terminationStatus
        }
        func authenticated(_ output: URL, _ product: UpdateProduct, _ installer: URL, releaseTag: String? = nil) -> Bool {
            let tag = releaseTag ?? tag
            let name = installer.lastPathComponent, digest = SHA256.hash(data: Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
            let offer = UpdateOffer(version: SemanticVersion(tag)!, tag: tag, title: tag, notes: "", releaseURL: UpdateCatalog.releasesURL, asset: UpdateAsset(filename: name, downloadURL: URL(string: "https://github.com/SinfulSoul007/alcove/releases/download/\(tag)/\(name)")!, size: 3, sha256: digest))
            guard let payload = try? Data(contentsOf: output.appendingPathComponent(UpdateReleaseManifest.payloadFilename(for: product))),
                  let signature = try? Data(contentsOf: output.appendingPathComponent(UpdateReleaseManifest.signatureFilename(for: product))) else { return false }
            return (try? UpdateReleaseManifest.authenticate(offer, payload: payload, signature: signature, trustedKey: signer.publicKey, product: product))?.asset.sha256 == digest
        }
        let chromeOutput = root.appendingPathComponent("chromium")
        check(try run("dev.openbrowser.chromium-preview", installer: chrome, output: chromeOutput) == 0, "Publisher CLI accepts an explicit Chromium product")
        check(authenticated(chromeOutput, .chromiumPreview, chrome), "Published Chromium metadata has its own filenames and genuine product-bound signature")
        let wkOutput = root.appendingPathComponent("webkit")
        check(try run(nil, installer: wk, output: wkOutput) == 0 && authenticated(wkOutput, .webKit, wk), "Existing publisher arguments and WebKit signed bytes remain compatible")
        let wrong = root.appendingPathComponent("wrong")
        check(try run("dev.openbrowser.chromium-preview", installer: wk, output: wrong) != 0 && !FileManager.default.fileExists(atPath: wrong.path), "Chromium publisher refuses another engine's installer before publishing files")
        let unknown = root.appendingPathComponent("unknown")
        check(try run("dev.other.browser", installer: chrome, output: unknown) != 0 && !FileManager.default.fileExists(atPath: unknown.path), "Publisher rejects an unknown product")
        let derivedID = "dev.openbrowser.chromium-derived-preview"
        if let derivedProduct = UpdateProduct(rawValue: derivedID) {
            let derivedTag = "v0.26.0-chromium-derived-preview.1"
            let derived = root.appendingPathComponent("AlcoveChromiumDerived-0.26.0-arm64-preview.dmg")
            let derivedOutput = root.appendingPathComponent("derived")
            try Data("abc".utf8).write(to: derived)
            check(try run(derivedID, installer: derived, output: derivedOutput, releaseTag: derivedTag) == 0 &&
                  authenticated(derivedOutput, derivedProduct, derived, releaseTag: derivedTag),
                  "Publisher CLI signs and verifies a distinct derived installer")
            check(try run(derivedID, installer: derived, output: wrong) != 0 &&
                  run(derivedID, installer: chrome, output: wrong, releaseTag: derivedTag) != 0 &&
                  !FileManager.default.fileExists(atPath: wrong.path),
                  "Publisher CLI rejects a base tag or retained installer before producing derived metadata")
        } else {
            check(false, "Publisher CLI exposes the derived update product")
        }
        check(try Data(contentsOf: key) == bytes, "Publisher never changes its supplied synthetic signing key")
        print("Update publisher products: \(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
