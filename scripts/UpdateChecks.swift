import Foundation
import CryptoKit
import BrowserCore

/// Exercise the real ephemeral URLSession and streaming delegate without issuing HTTP.
private final class InstallerProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var url: URL?
        var status = 200
        var headers: [String: String] = [:]
        var data: Data?
    }

    final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private var reply = Reply()
        private var request: URLRequest?
        func prepare(_ next: Reply) { lock.withLock { reply = next; request = nil } }
        func record(_ received: URLRequest) -> Reply { lock.withLock { request = received; return reply } }
        var lastRequest: URLRequest? { lock.withLock { request } }
    }

    static let fixture = Fixture()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.fixture.record(request)
        guard let data = reply.data else { return } // Stays in flight until cancellation.
        let response = HTTPURLResponse(url: reply.url ?? request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.prefix(127))
        client?.urlProtocol(self, didLoad: data.dropFirst(127))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct UpdateChecks {
    @MainActor private static func checkDownloads(signed: UpdateController, catalogOnly: UpdateController,
                                                  update: AuthenticatedUpdate, bytes: Data, folder: URL,
                                                  check: (Bool, String) -> Void) async throws {
        let fixture = InstallerProtocol.fixture
        let asset = update.asset
        let suite = "Alcove.UpdateChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let attemptKey = "lastAutomaticUpdateAttempt"
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let destination = folder.appendingPathComponent("chosen.zip")
        let cdn = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1234/a-b?token=opaque")!
        let redirect = UpdateAssetRequest.redirect(original: asset.downloadURL, from: asset.downloadURL, to: cdn)
        check(redirect?.url == cdn && redirect?.httpShouldHandleCookies == false &&
              redirect?.value(forHTTPHeaderField: "Authorization") == nil &&
              UpdateAssetRequest.redirect(original: asset.downloadURL, from: cdn, to: cdn) == nil,
              "Installer redirection permits one credential-free GitHub-to-CDN hop")
        let disallowed = [
            "http://release-assets.githubusercontent.com/github-production-release-asset/file",
            "https://release-assets.githubusercontent.com.evil.example/github-production-release-asset/file",
            "https://user@release-assets.githubusercontent.com/github-production-release-asset/file",
            "https://release-assets.githubusercontent.com:443/github-production-release-asset/file",
            "https://release-assets.githubusercontent.com/github-production-release-asset/../other",
            "https://release-assets.githubusercontent.com/github-production-release-asset/%2fother",
            "https://release-assets.githubusercontent.com/github-production-release-asset/file#fragment",
            "https://release-assets.githubusercontent.com/another-path/file",
            asset.downloadURL.absoluteString
        ]
        check(disallowed.allSatisfy {
            UpdateAssetRequest.redirect(original: asset.downloadURL, from: asset.downloadURL, to: URL(string: $0)) == nil
        }, "The download redirect rejects off-origin, ambiguous and repeated destinations")

        var choices = [String]()
        let choose: @MainActor (String) async -> URL? = { name in choices.append(name); return destination }
        check(fixture.lastRequest == nil &&
              catalogOnly.downloadInstaller(update, channel: .stable, chooseDestination: choose) == nil &&
              signed.downloadInstaller(update, channel: .preview, chooseDestination: choose) == nil,
              "Checks never download installers and unsigned or wrong-channel offers cannot start a download")
        fixture.prepare(.init(url: cdn, headers: ["Content-Length": String(bytes.count)], data: bytes))
        let download = signed.downloadInstaller(update, channel: .stable, chooseDestination: choose)
        check(download != nil && signed.downloadInstaller(update, channel: .stable, chooseDestination: choose) == nil,
              "Only one explicit download starts for an authenticated offer")
        await download?.value
        let request = fixture.lastRequest
        check(request?.url == asset.downloadURL && request?.httpMethod == "GET" &&
              request?.httpShouldHandleCookies == false && request?.value(forHTTPHeaderField: "Accept-Encoding") == "identity" &&
              ["Authorization", "Cookie", "Referer"].allSatisfy { request?.value(forHTTPHeaderField: $0) == nil },
              "The public installer request carries no credentials, referrer or cookies")
        check(signed.download == .saved(destination.lastPathComponent) && choices == [asset.filename] &&
              (try? asset.verifyInstaller(at: destination)) == .matches &&
              (try? destination.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil,
              "The signed installer reaches the chosen destination with its quarantine mark intact")
        let sentinel = Data("keep existing file".utf8)
        try sentinel.write(to: destination)
        await signed.downloadInstaller(update, channel: .stable, chooseDestination: choose)?.value
        func failed() -> Bool { if case .failed = signed.download { return true }; return false }
        check(failed() && (try? Data(contentsOf: destination)) == sentinel,
              "Saving refuses to overwrite an existing file even when it appeared after verification")
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: folder.appendingPathComponent("missing"))
        await signed.downloadInstaller(update, channel: .stable, chooseDestination: choose)?.value
        check(failed() && (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil,
              "A pre-existing dangling symlink is never replaced or followed")
        try FileManager.default.removeItem(at: destination)
        choices.removeAll()
        var changed = bytes
        changed[changed.endIndex - 1] ^= 1
        let invalid: [(String, InstallerProtocol.Reply)] = [
            ("changed bytes", .init(data: changed)),
            ("truncated body", .init(data: bytes.dropLast())),
            ("oversized body", .init(data: bytes + Data([42]))),
            ("conflicting Content-Length", .init(headers: ["Content-Length": "999999999"], data: bytes)),
            ("partial response", .init(status: 206, data: bytes)),
            ("unexpected encoding", .init(headers: ["Content-Encoding": "gzip"], data: bytes)),
            ("other host", .init(url: URL(string: "https://example.org/installer.zip"), data: bytes))
        ]
        for (label, reply) in invalid {
            fixture.prepare(reply)
            let job = signed.downloadInstaller(update, channel: .stable, chooseDestination: choose)
            await job?.value
            check(job != nil && fixture.lastRequest != nil && failed() && choices.isEmpty &&
                  !FileManager.default.fileExists(atPath: destination.path),
                  "The save panel stays closed for \(label)")
        }
        fixture.prepare(.init(data: bytes))
        var declined = false
        await signed.downloadInstaller(update, channel: .stable) { _ in declined = true; return nil }?.value
        check(declined && signed.download == nil, "Canceling the save panel discards a verified download")
        await signed.downloadInstaller(update, channel: .stable) { _ in
            signed.channelChanged(to: .preview)
            return destination
        }?.value
        check(signed.download == nil && signed.authenticatedUpdate == nil &&
              signed.downloadInstaller(update, channel: .stable, chooseDestination: choose) == nil &&
              !FileManager.default.fileExists(atPath: destination.path),
              "A channel change revokes an open save panel before it can publish a file")
        await signed.check(channel: .stable)
        let privateUpdates = signed.makePrivateController()
        await privateUpdates.checkIfIdle(channel: .preview, automaticDefaults: defaults, now: now)
        check(privateUpdates.checkedChannel == nil && privateUpdates.authenticatedUpdate == nil &&
              privateUpdates.lastChecked == nil && defaults.object(forKey: attemptKey) == nil,
              "A private window inherits no offer and cannot consume the automatic check")
        for recheck in [false, true] {
            fixture.prepare(.init())
            let job = signed.downloadInstaller(update, channel: .stable, chooseDestination: choose)
            for _ in 0..<100 {
                if fixture.lastRequest != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            await privateUpdates.checkIfIdle(channel: .stable)
            check(privateUpdates.authenticatedUpdate == update && privateUpdates.download == nil,
                  "A private manual check authenticates a separate offer with the same signing key")
            privateUpdates.channelChanged(to: .preview)
            check(privateUpdates.authenticatedUpdate == nil && signed.authenticatedUpdate == update &&
                  signed.download == .downloading(0) && signed.checkedChannel == .stable,
                  "A private channel switch leaves the normal transfer intact")
            await signed.checkIfIdle(channel: .stable, automaticDefaults: defaults, now: now)
            await signed.checkIfIdle(channel: .stable)
            check(signed.download == .downloading(0) && defaults.object(forKey: attemptKey) == nil,
                  "Activation and the update menu preserve an active transfer and its next automatic check")
            if recheck { await signed.check(channel: .stable) } else { signed.cancelDownload() }
            await job?.value
            check(fixture.lastRequest != nil && signed.download == nil && choices.isEmpty &&
                  signed.authenticatedUpdate == update, recheck
                  ? "Refreshing even the same release retires its prior in-flight transfer"
                  : "Cancel stops a pending HTTP request without opening the destination picker")
        }
        fixture.prepare(.init(data: bytes))
        var oldPanel: CheckedContinuation<URL?, Never>?
        let old = signed.downloadInstaller(update, channel: .stable) { _ in
            await withCheckedContinuation { oldPanel = $0 }
        }
        for _ in 0..<300 {
            if oldPanel != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let oldPanel else { old?.cancel(); throw CocoaError(.fileReadUnknown) }
        await privateUpdates.checkIfIdle(channel: .preview)
        privateUpdates.channelChanged(to: .stable)
        check(privateUpdates.checkedChannel == nil && signed.download == .choosingDestination &&
              signed.authenticatedUpdate == update && defaults.object(forKey: attemptKey) == nil,
              "Private checks and channel changes cannot dismiss another window's save panel")
        await signed.checkIfIdle(channel: .preview, automaticDefaults: defaults, now: now)
        await signed.checkIfIdle(channel: .stable)
        check(signed.download == .choosingDestination && signed.checkedChannel == .stable &&
              defaults.object(forKey: attemptKey) == nil,
              "Reopening Updates leaves the verified destination picker and its offer intact")
        await signed.check(channel: .stable)
        let fresh = folder.appendingPathComponent("new-choice.zip")
        await signed.downloadInstaller(update, channel: .stable) { _ in fresh }?.value
        oldPanel.resume(returning: destination)
        await old?.value
        check(!FileManager.default.fileExists(atPath: destination.path) &&
              signed.download == .saved(fresh.lastPathComponent) && (try? asset.verifyInstaller(at: fresh)) == .matches,
              "A late save-panel reply cannot write a file or replace the newer offer's status")
        await signed.checkIfIdle(channel: .stable, automaticDefaults: defaults, now: now)
        check(defaults.object(forKey: attemptKey) as? Date == now && signed.authenticatedUpdate == update,
              "A deferred automatic check records an attempt after the download completes")
        await signed.checkIfIdle(channel: .preview, automaticDefaults: defaults, now: now.addingTimeInterval(60))
        check(defaults.object(forKey: attemptKey) as? Date == now && signed.checkedChannel == .stable,
              "Repeated automatic checks respect the daily throttle")
    }

    @MainActor static func main() async throws {
        var failures = 0
        func check(_ value: Bool, _ name: String) {
            print("\(value ? "PASS" : "FAIL"): \(name)")
            if !value { failures += 1 }
        }
        // These literals follow SemVer's published precedence example.
        let precedence = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0"]
        let versions = precedence.compactMap(SemanticVersion.init)
        check(versions.count == precedence.count && zip(versions, versions.dropFirst()).allSatisfy { $0 < $1 }, "SemVer prerelease ordering follows the specification")
        check(SemanticVersion("v0.3.0-preview.10")! > SemanticVersion("0.3.0-preview.2")!, "Preview numbers compare numerically")
        check(SemanticVersion("1.10.0")! > SemanticVersion("1.9.99")!, "Minor versions compare numerically")
        check(SemanticVersion("1.0.0+build.1") == SemanticVersion("1.0.0+build.2"), "Build metadata does not change precedence")
        check(SemanticVersion("1.0.0-999999999999999999999999999999")! > SemanticVersion("1.0.0-99999999999999999999999999999")!, "Large prerelease numbers do not overflow")
        for malformed in ["", "1", "1.2", "1.2.3.4", "01.2.3", "1.02.3", "1.2.03", "1.2.3-01", "1.2.3-", "1.2.3-a..b", "1.2.3+", "1.2.3+one+two", "1.2.3/evil", " 1.2.3", "1.2.3\n", "V1.2.3", "1.2.3-é"] {
            check(SemanticVersion(malformed) == nil, "Malformed version rejected: \(String(reflecting: malformed))")
        }
        func release(_ tag: String, prerelease: Bool = false, draft: Bool = false, assets: [[String: Any]]? = nil) throws -> Release {
            let base = String(tag.dropFirst(tag.hasPrefix("v") ? 1 : 0).split(separator: "-")[0])
            let filename = "Alcove-\(base)-universal-unsigned-preview.dmg"
            let object: [String: Any] = ["id": 1, "tag_name": tag, "name": "Release \(tag)", "body": "A changelog.\n- Fixes", "draft": draft, "prerelease": prerelease, "html_url": "https://untrusted.example/release", "assets": assets ?? [["name": filename, "browser_download_url": "https://github.com/SinfulSoul007/alcove/releases/download/\(tag)/\(filename)", "state": "uploaded", "size": 1234, "digest": "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]]]
            return try JSONDecoder().decode(Release.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let stable = try release("v0.4.0")
        let preview = try release("v0.5.0-preview.2", prerelease: true)
        let drafts = try release("v9.0.0", draft: true)
        let releases = [drafts, preview, stable, try release("v0.5.0-preview.1", prerelease: true)]
        let stableOffer = try UpdateCatalog.latest(in: releases, installedTag: "v0.3.0-preview.1", channel: .stable)
        if let offer = stableOffer {
            let signer = Curve25519.Signing.PrivateKey()
            let otherSigner = Curve25519.Signing.PrivateKey()
            let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            let commit = String(repeating: "a", count: 40)
            let installer: [String: Any] = ["filename": offer.asset.filename, "size": offer.asset.size, "sha256": digest]
            let fields: [String: Any] = [
                "version": 1, "product": "dev.openbrowser.mac", "tag": offer.tag,
                "commit": commit, "installers": [installer]
            ]
            let payload = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
            let signature = try signer.signature(for: payload)
            func authenticated(_ data: Data, _ signature: Data) -> AuthenticatedUpdate? {
                try? UpdateReleaseManifest.authenticate(offer, payload: data, signature: signature, trustedKey: signer.publicKey)
            }
            func replacement(_ field: String, _ value: Any) throws -> AuthenticatedUpdate? {
                var changed = fields
                changed[field] = value
                let data = try JSONSerialization.data(withJSONObject: changed, options: .sortedKeys)
                return authenticated(data, try signer.signature(for: data))
            }
            let signed = authenticated(payload, signature)
            check(signed?.commit == commit && signed?.asset == offer.asset && signed?.asset.verify(Data("abc".utf8)) == true,
                  "A trusted release signature authenticates its exact installer and commit")
            let published = try UpdateReleaseManifest.makePayload(tag: offer.tag, commit: commit, installers: [
                .init(filename: offer.asset.filename, size: offer.asset.size, sha256: digest)
            ])
            let withoutDigest = try release(offer.tag, assets: [[
                "name": offer.asset.filename, "size": offer.asset.size, "state": "uploaded",
                "browser_download_url": offer.asset.downloadURL.absoluteString
            ]])
            if let unsignedCatalogOffer = try UpdateCatalog.latest(in: [withoutDigest], installedTag: "0.3.0", channel: .stable) {
                let verified = try UpdateReleaseManifest.authenticate(unsignedCatalogOffer, payload: published,
                    signature: signer.signature(for: published), trustedKey: signer.publicKey)
                check(verified.asset.sha256 == digest, "The publisher payload supplies a trusted checksum even if GitHub omits its digest")
            } else { check(false, "The catalog still supports an installer without a GitHub digest") }
            check(authenticated(payload, try otherSigner.signature(for: payload)) == nil,
                  "A signature from another signing key cannot authenticate the update")
            check(authenticated(payload + Data(" ".utf8), signature) == nil,
                  "The verifier authenticates the original manifest bytes before decoding")
            check(authenticated(payload, signature.dropLast()) == nil,
                  "A truncated detached signature is rejected")
            let oversized = payload + Data(repeating: 32, count: 65_537)
            check(authenticated(oversized, try signer.signature(for: oversized)) == nil,
                  "Oversized signed metadata is rejected")
            check(try replacement("tag", "v0.3.0") == nil && replacement("product", "dev.other.browser") == nil,
                  "A real signature cannot be transferred between products or release tags")
            check(try replacement("version", 2) == nil && replacement("commit", "HEAD") == nil,
                  "Unknown manifest schemas and ambiguous source revisions are rejected")
            check(try replacement("installers", [installer, installer]) == nil,
                  "A signed manifest cannot define an installer twice")
            var mismatched = installer
            mismatched["size"] = Int64(offer.asset.size + 1)
            check(try replacement("installers", [mismatched]) == nil,
                  "The signed installer length must match the catalog")
            mismatched = installer
            mismatched["sha256"] = String(repeating: "0", count: 64)
            check(try replacement("installers", [mismatched]) == nil,
                  "A signed installer cannot disagree with a published catalog checksum")
            mismatched["filename"] = "../" + offer.asset.filename
            check(try replacement("installers", [installer, mismatched]) == nil,
                  "All signed installer names must belong to the current release")
        }
        check(stableOffer?.tag == "v0.4.0", "Stable channel excludes preview releases and drafts")
        let previewOffer = try UpdateCatalog.latest(in: releases.reversed(), installedTag: "v0.3.0-preview.1", channel: .preview)
        check(previewOffer?.tag == "v0.5.0-preview.2", "Preview channel chooses greatest semantic version regardless of API order")
        check(stableOffer?.releaseURL.absoluteString == "https://github.com/SinfulSoul007/alcove/releases/tag/v0.4.0", "Release page is built from trusted repository, not API html_url")
        check(stableOffer?.notes == "A changelog.\n- Fixes", "GitHub changelog decoding preserves content")
        check(stableOffer?.asset.filename == "Alcove-0.4.0-universal-unsigned-preview.dmg", "Offer chooses the expected universal installer")
        check(stableOffer?.asset.verify(Data("abc".utf8)) == true && stableOffer?.asset.verify(Data("tampered".utf8)) == false, "Published SHA-256 accepts matching bytes and rejects tampering")
        let downloadFixtures = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-update-files-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadFixtures, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: downloadFixtures) }
        let installerBytes = Data(repeating: 42, count: 2_097_199)
        let installerDigest = SHA256.hash(data: installerBytes).map { String(format: "%02x", $0) }.joined()
        let installer = downloadFixtures.appendingPathComponent("Alcove-0.4.0-universal-unsigned-preview.dmg")
        try installerBytes.write(to: installer)
        let installerRecord = try UpdateReleaseManifest.Installer(contentsOf: installer)
        check(installerRecord.size == Int64(installerBytes.count) && installerRecord.sha256 == installerDigest,
              "The publisher streams the exact length and checksum of an installer spanning several chunks")
        let fixtureRelease = try release("v0.4.0", assets: [[
            "name": installer.lastPathComponent, "browser_download_url": stableOffer!.asset.downloadURL.absoluteString,
            "state": "uploaded", "size": installerBytes.count, "digest": "sha256:" + installerDigest
        ]])
        let fileOffer = try UpdateCatalog.latest(in: [fixtureRelease], installedTag: "v0.3.0", channel: .stable)!
        check(try fileOffer.asset.verifyInstaller(at: installer) == .matches, "A matching downloaded installer passes the streaming verifier")
        var changedBytes = installerBytes
        changedBytes[changedBytes.index(before: changedBytes.endIndex)] ^= 1
        let altered = downloadFixtures.appendingPathComponent("altered.dmg")
        try changedBytes.write(to: altered)
        check(try fileOffer.asset.verifyInstaller(at: altered) == .checksumMismatch, "A changed byte in the final chunk fails verification")
        try installerBytes.dropLast().write(to: altered)
        check(try fileOffer.asset.verifyInstaller(at: altered) == .sizeMismatch, "A truncated installer fails before hashing")
        try (installerBytes + Data([0])).write(to: altered)
        check(try fileOffer.asset.verifyInstaller(at: altered) == .sizeMismatch, "Extra installer bytes fail before hashing")
        let shortcut = downloadFixtures.appendingPathComponent("shortcut.dmg")
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: installer)
        check((try? fileOffer.asset.verifyInstaller(at: shortcut)) == nil &&
              (try? fileOffer.asset.verifyInstaller(at: downloadFixtures)) == nil,
              "A symlink or directory cannot be reported as a verified file")
        check(try UpdateCatalog.latest(in: releases, installedTag: "v1.0.0", channel: .preview) == nil, "Update checks never offer a downgrade")
        check(try UpdateCatalog.latest(in: [stable], installedTag: "0.4.0+another-build", channel: .stable) == nil, "Same version with different build metadata is not an update")
        check(try UpdateCatalog.latest(in: [try release("v0.4.0-preview.1")], installedTag: "0.3.0", channel: .stable) == nil, "Semantic prerelease is excluded even if GitHub flag is false")
        check(try UpdateCatalog.latest(in: [try release("v0.4.0", prerelease: true)], installedTag: "0.3.0", channel: .stable) == nil, "GitHub prerelease flag excludes a stable-looking tag")
        var badInstalledRejected = false
        do { _ = try UpdateCatalog.latest(in: releases, installedTag: "unknown", channel: .preview) } catch { badInstalledRejected = true }
        check(badInstalledRejected, "Unknown installed version cannot cause an unsafe version comparison")
        let validDMG = "https://github.com/SinfulSoul007/alcove/releases/download/v0.4.0/Alcove-0.4.0-universal-unsigned-preview.dmg"
        let badURLs = [validDMG.replacingOccurrences(of: "https:", with: "http:"), validDMG.replacingOccurrences(of: "github.com/", with: "github.com.evil.example/"), validDMG.replacingOccurrences(of: "github.com/", with: "evil.example@github.com/"), validDMG + "?redirect=evil", validDMG + "#fragment", validDMG.replacingOccurrences(of: "github.com/", with: "github.com:443/"), validDMG.replacingOccurrences(of: "SinfulSoul007/alcove", with: "other/alcove"), validDMG.replacingOccurrences(of: "v0.4.0/", with: "v0.3.0/"), validDMG.replacingOccurrences(of: "/download/", with: "/download/x/../"), validDMG.replacingOccurrences(of: ".dmg", with: "%2Edmg")]
        for url in badURLs {
            let bad = try release("v0.4.0", assets: [["name": "Alcove-0.4.0-universal-unsigned-preview.dmg", "browser_download_url": url, "state": "uploaded", "size": 1234]])
            check(try UpdateCatalog.latest(in: [bad], installedTag: "0.3.0", channel: .preview) == nil, "Untrusted asset URL rejected: \(url)")
        }
        let zip = ["name": "Alcove-0.4.0-universal-unsigned-preview.zip", "browser_download_url": validDMG.replacingOccurrences(of: ".dmg", with: ".zip"), "state": "uploaded", "size": 1234] as [String: Any]
        let zipped = try release("v0.4.0", assets: [zip])
        check(try UpdateCatalog.latest(in: [zipped], installedTag: "0.3.0", channel: .preview)?.asset.filename.hasSuffix(".zip") == true, "ZIP is available when a DMG is absent")
        check(try UpdateCatalog.latest(in: [zipped], installedTag: "0.3.0", channel: .preview)?.asset.verify(Data()) == nil, "Missing digest is shown as unavailable, not verified")
        let invalidDigest = try release("v0.4.0", assets: [["name": "Alcove-0.4.0-universal-unsigned-preview.dmg", "browser_download_url": validDMG, "state": "uploaded", "size": 1234, "digest": "sha256:broken"]])
        check(try UpdateCatalog.latest(in: [invalidDigest], installedTag: "0.3.0", channel: .preview) == nil, "Malformed published digest rejects the installer")
        let invalidDMGWithZIP = try release("v0.4.0", assets: [zip, ["name": "Alcove-0.4.0-universal-unsigned-preview.dmg", "browser_download_url": validDMG, "state": "uploaded", "size": 1234, "digest": "sha256:broken"]])
        check(try UpdateCatalog.latest(in: [invalidDMGWithZIP], installedTag: "0.3.0", channel: .preview) == nil, "ZIP fallback requires an absent DMG, not a failed DMG validation")
        let incomplete = try release("v0.4.0", assets: [["name": "Alcove-0.4.0-universal-unsigned-preview.dmg", "browser_download_url": validDMG, "state": "new", "size": 0]])
        check(try UpdateCatalog.latest(in: [incomplete], installedTag: "0.3.0", channel: .preview) == nil, "An incomplete upload is never offered")
        let both = try release("v0.4.0", assets: [zip, ["name": "Alcove-0.4.0-universal-unsigned-preview.dmg", "browser_download_url": validDMG, "state": "uploaded", "size": 1234]])
        check(try UpdateCatalog.latest(in: [both], installedTag: "0.3.0", channel: .preview)?.asset.filename.hasSuffix(".dmg") == true, "DMG is preferred over ZIP")

        // Injection replaces only the external HTTP boundary; selection and decoding are real.
        let api = URL(string: "https://api.github.com/repos/SinfulSoul007/alcove/releases?per_page=100")!
        let fixture = Data("[{\"tag_name\":\"v0.4.0\",\"name\":null,\"body\":null,\"draft\":false,\"prerelease\":false,\"assets\":[{\"name\":\"Alcove-0.4.0-universal-unsigned-preview.zip\",\"browser_download_url\":\"https://github.com/SinfulSoul007/alcove/releases/download/v0.4.0/Alcove-0.4.0-universal-unsigned-preview.zip\",\"state\":\"uploaded\",\"size\":1234,\"digest\":null}]}]".utf8)
        var requests: [URLRequest] = []
        let controller = UpdateController(installedTag: "v0.3.0-preview.1", installerProtocol: InstallerProtocol.self, transport: { request in
            requests.append(request)
            return (fixture, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        check(requests.isEmpty && controller.result == nil, "Creating an update controller makes no network request")
        await controller.check(channel: .stable)
        check(controller.offer?.tag == "v0.4.0" && controller.error == nil && !controller.checking && controller.lastChecked != nil, "Successful update request publishes a decoded offer and completion time")
        check(requests.first?.url == api && requests.first?.value(forHTTPHeaderField: "Authorization") == nil, "Update check uses public GitHub API without an account token")

        let signingKey = Curve25519.Signing.PrivateKey()
        let signedCommit = String(repeating: "b", count: 40)
        let verifiedPayload = Data(repeating: 9, count: 1234)
        let signedDigest = SHA256.hash(data: verifiedPayload).map { String(format: "%02x", $0) }.joined()
        let signedPayload = try UpdateReleaseManifest.makePayload(tag: "v0.4.0", commit: signedCommit, installers: [
            .init(filename: "Alcove-0.4.0-universal-unsigned-preview.zip", size: 1234, sha256: signedDigest)
        ])
        let signedBytes = try signingKey.signature(for: signedPayload)
        let root = URL(string: "https://github.com/SinfulSoul007/alcove/releases/download/v0.4.0/")!
        let manifestURL = root.appendingPathComponent(UpdateReleaseManifest.payloadFilename)
        let signatureURL = root.appendingPathComponent(UpdateReleaseManifest.signatureFilename)
        let cdn = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/fixture")!
        var signedRequests: [URLRequest] = []
        var signatureStatus = 200
        var returnedSignature = signedBytes
        var returnedOrigin = cdn
        let signedController = UpdateController(installedTag: "0.3.0", trustedSigningKey: signingKey.publicKey,
                                                installerProtocol: InstallerProtocol.self, transport: { request in
            signedRequests.append(request)
            switch request.url {
            case api:
                return (fixture, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            case manifestURL:
                return (signedPayload, HTTPURLResponse(url: cdn, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            case signatureURL:
                return (returnedSignature, HTTPURLResponse(url: returnedOrigin, statusCode: signatureStatus, httpVersion: nil, headerFields: nil)!)
            default:
                throw URLError(.unsupportedURL)
            }
        })
        await signedController.check(channel: .stable)
        check(signedController.offer?.tag == "v0.4.0" && signedController.authenticatedUpdate?.commit == signedCommit
              && signedController.authenticatedUpdate?.asset.sha256 == signedDigest && signedController.error == nil,
              "A trusted-key build offers only the exact authenticated installer")
        check(signedRequests.count == 3 && Set(signedRequests.compactMap(\.url)) == Set([api, manifestURL, signatureURL])
              && signedRequests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil },
              "Manifest and signature are fetched only from the selected release without credentials")
        let signedInstaller = downloadFixtures.appendingPathComponent("signed.zip")
        try verifiedPayload.write(to: signedInstaller)
        guard let signedAsset = signedController.installerAsset else { throw CocoaError(.fileReadUnknown) }
        await signedController.verifyInstaller(at: signedInstaller, for: signedAsset)
        check(signedController.installerReview?.outcome == .matches, "The update controller verifies the selected file with the signed checksum")
        await signedController.verifyInstaller(at: altered, for: signedAsset)
        check(signedController.installerReview?.outcome == .sizeMismatch, "A second choice supersedes the previous success")
        guard let signedUpdate = signedController.authenticatedUpdate else { throw CocoaError(.fileReadUnknown) }
        try await checkDownloads(signed: signedController, catalogOnly: controller, update: signedUpdate,
                                 bytes: verifiedPayload, folder: downloadFixtures, check: check)
        returnedSignature[0] ^= 1
        let privateController = signedController.makePrivateController()
        await privateController.checkIfIdle(channel: .stable)
        check(privateController.offer == nil && privateController.error != nil && signedController.authenticatedUpdate == signedUpdate,
              "A private check rejects a bad signature without replacing the normal authenticated offer")
        await signedController.check(channel: .stable)
        check(signedController.offer == nil && signedController.authenticatedUpdate == nil && signedController.error != nil,
              "A failed signature clears the previous authenticated offer and never falls back")
        await signedController.verifyInstaller(at: signedInstaller, for: signedAsset)
        check(signedController.installerReview == nil, "A picker for an expired offer cannot publish a result")
        check(signedController.downloadInstaller(signedUpdate, channel: .stable) { _ in signedInstaller } == nil,
              "A stale authenticated offer cannot start a download after signature failure")
        returnedSignature = signedBytes
        signatureStatus = 404
        await signedController.check(channel: .stable)
        check(signedController.offer == nil && signedController.error != nil, "A missing signature prevents the offer")
        signatureStatus = 200
        returnedOrigin = URL(string: "https://release-assets.githubusercontent.com.example.org/github-production-release-asset/fixture")!
        await signedController.check(channel: .stable)
        check(signedController.offer == nil && signedController.error != nil, "Valid signature bytes cannot authorize an unexpected response origin")

        let rateLimited = UpdateController(installedTag: "0.3.0", transport: { _ in (Data(), HTTPURLResponse(url: api, statusCode: 403, httpVersion: nil, headerFields: nil)!) })
        await rateLimited.check(channel: .preview)
        check(rateLimited.error != nil && rateLimited.offer == nil && !rateLimited.checking, "GitHub errors leave no stale or unverified download offer")
        let corrupt = UpdateController(installedTag: "0.3.0", transport: { _ in (Data("not-json".utf8), HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        await corrupt.check(channel: .preview)
        check(corrupt.error != nil && corrupt.result == nil, "Malformed release response reports an error")
        let redirected = UpdateController(installedTag: "0.3.0", transport: { _ in (fixture, HTTPURLResponse(url: URL(string: "https://evil.example/releases")!, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        await redirected.check(channel: .preview)
        check(redirected.error != nil && redirected.offer == nil, "Response from a different API origin is rejected")
        var shouldFail = false
        let repeated = UpdateController(installedTag: "0.3.0", transport: { _ in (fixture, HTTPURLResponse(url: api, statusCode: shouldFail ? 429 : 200, httpVersion: nil, headerFields: nil)!) })
        await repeated.check(channel: .stable)
        shouldFail = true
        await repeated.check(channel: .preview)
        check(repeated.offer == nil && repeated.result == nil && repeated.error != nil, "A failed recheck clears the previous channel’s offer")
        let upToDate = UpdateController(installedTag: "0.5.0", transport: { _ in (fixture, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        await upToDate.check(channel: .stable)
        check(upToDate.result == .upToDate && upToDate.offer == nil, "Installed newer version yields an up-to-date result")
        let now = Date(timeIntervalSince1970: 1_000_000)
        check(UpdateCheckSchedule.isDue(lastAttempt: nil, now: now), "Opted-in installs can perform their first automatic check")
        check(!UpdateCheckSchedule.isDue(lastAttempt: now.addingTimeInterval(-86399), now: now), "Automatic attempts remain throttled through the first 24 hours")
        check(UpdateCheckSchedule.isDue(lastAttempt: now.addingTimeInterval(-86400), now: now), "Automatic checks become due again after a full day")
        check(UpdateCheckSchedule.isDue(lastAttempt: now.addingTimeInterval(600), now: now), "A clock rollback cannot suppress future automatic checks indefinitely")
        if failures > 0 { exit(1) }
        print("All update checks passed")
    }
}
