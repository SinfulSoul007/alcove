import Foundation
import Combine
import CryptoKit
import CoreFoundation
import CoreServices
import Darwin
import BrowserCore

enum UpdateCheckResult: Equatable {
    case upToDate
    case available(UpdateOffer)
}

struct UpdateInstallerReview {
    enum Outcome: Equatable {
        case verifying, matches, sizeMismatch, checksumMismatch, unreadable
    }

    let id = UUID()
    let filename: String
    var outcome: Outcome = .verifying
}

enum UpdateDownloadState: Equatable {
    case downloading(Int64), verifying, choosingDestination, saving, saved(String), failed(String)

    var isActive: Bool {
        switch self {
        case .saved, .failed: false
        default: true
        }
    }
}

/// Automatic checks fetch metadata only. An explicit download never installs or opens the file.
@MainActor
final class UpdateController: ObservableObject {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)
    let installedTag: String
    let product: UpdateProduct
    @Published private(set) var checking = false
    @Published private(set) var result: UpdateCheckResult?
    @Published private(set) var authenticatedUpdate: AuthenticatedUpdate?
    @Published private(set) var installerReview: UpdateInstallerReview?
    @Published private(set) var download: UpdateDownloadState?
    private var downloadTask: Task<Void, Never>?
    private var downloadID: UUID?
    private let installerProtocol: URLProtocol.Type?
    @Published private(set) var error: String?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var checkedChannel: UpdateChannel?
    private let transport: Transport
    private let signingTrust: SigningTrust
    private let allowsAutomaticChecks: Bool
    var updatesEnabled: Bool { if case .disabled = signingTrust { return false }; return true }
    let unavailableReason = "This development build has no update channel. Check Releases for newer builds."

    var offer: UpdateOffer? { guard updatesEnabled else { return nil }; if case .available(let offer) = result { return offer }; return nil }
    var installerAsset: UpdateAsset? { updatesEnabled ? (authenticatedUpdate?.asset ?? offer?.asset) : nil }
    var releasePage: URL { UpdateCatalog.releasesURL }

    private enum SigningTrust {
        case catalogOnly, required(Curve25519.Signing.PublicKey), invalid, disabled

        static func from(bundle: Bundle, installedTag: String, product: UpdateProduct) -> Self {
            let bundleProduct = bundle.bundleIdentifier.flatMap(UpdateProduct.init(rawValue:))
            let engineSource = bundle.object(forInfoDictionaryKey: "AlcoveChromiumEngineSource")
            if product == .webKit {
                if (bundleProduct != nil && bundleProduct != .webKit) || engineSource != nil { return .disabled }
            } else {
                guard bundleProduct == product,
                      bundle.object(forInfoDictionaryKey: "AlcoveUpdateProduct") as? String == product.rawValue else { return .disabled }
            }
            if product == .chromiumDerivedPreview {
                guard let qualified = bundle.object(forInfoDictionaryKey: "AlcovePreviewRuntimeQualified"),
                      CFGetTypeID(qualified as CFTypeRef) == CFBooleanGetTypeID(), qualified as? Bool == true,
                      let source = engineSource as? String, source.utf8.count == 40,
                      source.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                      product.version(forReleaseTag: installedTag) != nil else { return .disabled }
            }
            guard let value = bundle.object(forInfoDictionaryKey: "AlcoveUpdateSigningPublicKey") else {
                return product == .webKit ? .catalogOnly : .disabled
            }
            guard let text = value as? String, text.utf8.count == 44, let bytes = Data(base64Encoded: text),
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes) else {
                return product == .chromiumDerivedPreview ? .disabled : .invalid
            }
            return .required(key)
        }
    }

    private init(installedTag: String, signingTrust: SigningTrust, product: UpdateProduct,
                 allowsAutomaticChecks: Bool = true,
                 installerProtocol: URLProtocol.Type? = nil, transport: @escaping Transport) {
        self.installedTag = installedTag
        self.product = product
        self.signingTrust = signingTrust
        self.allowsAutomaticChecks = allowsAutomaticChecks
        self.transport = transport
        self.installerProtocol = installerProtocol
    }

    /// Share the build's resolved trust and credential-free transport. Each
    /// private window owns its own offer, file review and transfer lifetime.
    func makePrivateController() -> UpdateController {
        UpdateController(installedTag: installedTag, signingTrust: signingTrust, product: product,
                         allowsAutomaticChecks: false, installerProtocol: installerProtocol, transport: transport)
    }

    convenience init(installedTag: String, trustedSigningKey: Curve25519.Signing.PublicKey? = nil,
                     product: UpdateProduct = .webKit, updatesEnabled: Bool = true,
                     installerProtocol: URLProtocol.Type? = nil,
                     transport: @escaping Transport) {
        let trust: SigningTrust
        if !updatesEnabled { trust = .disabled }
        else if let trustedSigningKey { trust = .required(trustedSigningKey) }
        else { trust = product == .webKit ? .catalogOnly : .disabled }
        self.init(installedTag: installedTag, signingTrust: trust, product: product,
                  installerProtocol: installerProtocol, transport: transport)
    }
    convenience init(installedTag: String, session: URLSession? = nil,
                     product: UpdateProduct = .webKit, bundle: Bundle = .main, updatesEnabled: Bool = true) {
        let bundleIsDerived = bundle.bundleIdentifier == UpdateProduct.chromiumDerivedPreview.rawValue
        let selectedProduct: UpdateProduct = product == .chromiumPreview && bundleIsDerived ? .chromiumDerivedPreview : product
        let trust: SigningTrust = updatesEnabled ? .from(bundle: bundle, installedTag: installedTag, product: selectedProduct) : .disabled
        let session = session ?? Self.makeSession()
        self.init(installedTag: installedTag, signingTrust: trust,
                  product: selectedProduct, transport: { try await UpdateHTTP.load($0, using: session) })
    }
    private static func makeSession() -> URLSession {
        let configuration = UpdateHTTP.configuration()
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: UpdateRedirectDelegate(), delegateQueue: nil)
    }

    /// Menu, panel and activation callbacks may arrive during a transfer or a
    /// save sheet. Leave that operation alone and keep a due daily check due.
    func checkIfIdle(channel: UpdateChannel, automaticDefaults: UserDefaults? = nil, now: Date = Date()) async {
        guard !Task.isCancelled, updatesEnabled, !checking, downloadID == nil,
              installerReview?.outcome != .verifying else { return }
        if let defaults = automaticDefaults {
            guard allowsAutomaticChecks else { return }
            let key = "lastAutomaticUpdateAttempt"
            guard UpdateCheckSchedule.isDue(lastAttempt: defaults.object(forKey: key) as? Date, now: now) else { return }
            defaults.set(now, forKey: key)
        }
        await check(channel: channel)
    }

    func check(channel: UpdateChannel) async {
        guard updatesEnabled else { return }
        guard !checking else { return }
        cancelDownload()
        checking = true; result = nil; authenticatedUpdate = nil; installerReview = nil; error = nil; checkedChannel = channel
        defer { checking = false }
        var request = URLRequest(url: UpdateCatalog.apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Alcove-Update-Check", forHTTPHeaderField: "User-Agent")
        do {
            if case .invalid = signingTrust { throw CheckError.invalidSigningKey }
            let (data, response) = try await transport(request)
            try Task.checkCancellation()
            guard checkedChannel == channel else { return }
            guard let http = response as? HTTPURLResponse, http.url == UpdateCatalog.apiURL else { throw CheckError.untrustedResponse }
            guard http.statusCode == 200 else { throw CheckError.http(http.statusCode) }
            guard data.count <= UpdateHTTP.catalogLimit else { throw UpdateHTTP.ResponseTooLarge() }
            let releases = try JSONDecoder().decode([Release].self, from: data)
            if let offer = try UpdateCatalog.latest(in: releases, installedTag: installedTag, channel: channel, product: product) {
                if case .required(let key) = signingTrust {
                    let authenticated = try await authenticate(offer, key: key)
                    try Task.checkCancellation()
                    guard checkedChannel == channel else { return }
                    authenticatedUpdate = authenticated
                }
                result = .available(offer)
            } else { result = .upToDate }
            lastChecked = Date()
        } catch is CancellationError {
            // Closing a caller-owned task leaves the panel idle, without a misleading result.
        } catch {
            guard !Task.isCancelled, checkedChannel == channel else { return }
            self.error = (error as? LocalizedError)?.errorDescription ?? "Could not read GitHub release information. Try again later or open the releases page."
        }
    }

    func verifyInstaller(at url: URL, for asset: UpdateAsset) async {
        guard updatesEnabled, !checking, downloadID == nil, installerAsset == asset, asset.sha256 != nil,
              installerReview?.outcome != .verifying else { return }
        download = nil
        var review = UpdateInstallerReview(filename: url.lastPathComponent)
        installerReview = review
        let worker = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try? asset.verifyInstaller(at: url)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard installerReview?.id == review.id else { return }
        if Task.isCancelled {
            installerReview = nil
            return
        }
        switch result {
        case .matches: review.outcome = .matches
        case .sizeMismatch: review.outcome = .sizeMismatch
        case .checksumMismatch: review.outcome = .checksumMismatch
        case nil: review.outcome = .unreadable
        }
        installerReview = review
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadID = nil
        download = nil
    }

    func channelChanged(to channel: UpdateChannel) {
        guard checkedChannel != channel else { return }
        cancelDownload()
        checkedChannel = nil
        result = nil
        authenticatedUpdate = nil
        installerReview = nil
        error = nil
    }

    @discardableResult
    func downloadInstaller(_ update: AuthenticatedUpdate, channel: UpdateChannel,
                           chooseDestination: @escaping @MainActor (String) async -> URL?) -> Task<Void, Never>? {
        guard case .required = signingTrust, !checking, checkedChannel == channel,
              let offer, authenticatedUpdate == update, update.asset.downloadURL == offer.asset.downloadURL,
              update.asset.sha256 != nil, downloadID == nil, installerReview?.outcome != .verifying else { return nil }
        let asset = update.asset
        guard asset.size > 0, asset.size <= UpdateInstallerTransfer.maximumSize else {
            download = .failed("This installer is too large for in-app downloading. Use the GitHub link.")
            return nil
        }
        let id = UUID()
        downloadID = id
        installerReview = nil
        download = .downloading(0)
        let task = Task { [self] in
            defer {
                if downloadID == id { downloadID = nil; downloadTask = nil }
            }
            @MainActor func requireCurrentOffer() throws {
                try Task.checkCancellation()
                guard downloadID == id, checkedChannel == channel, authenticatedUpdate == update else {
                    throw CancellationError()
                }
            }
            do {
                try requireCurrentOffer()
                let staging = try UpdateStagingArea()
                defer { staging.remove() }
                let transfer = try UpdateInstallerTransfer(asset: asset, staging: staging.url) { [weak self] count in
                    Task { @MainActor in
                        guard let self, self.downloadID == id,
                              case let .downloading(previous) = self.download, count > previous else { return }
                        self.download = .downloading(count)
                    }
                }
                try await transfer.receive(using: installerProtocol)
                try requireCurrentOffer()
                download = .verifying
                try await staging.verify(asset)
                try requireCurrentOffer()
                download = .choosingDestination
                guard let destination = await chooseDestination(asset.filename) else { throw CancellationError() }
                try requireCurrentOffer()
                guard destination.isFileURL, destination.pathExtension.lowercased() == asset.downloadURL.pathExtension else {
                    throw UpdateDownloadError.save
                }
                download = .saving
                let access = destination.startAccessingSecurityScopedResource()
                defer { if access { destination.stopAccessingSecurityScopedResource() } }
                // The chosen destination may be on another volume. Verify the exact
                // copy about to be published, then commit without replacing anything.
                let output = try UpdateStagingArea(for: destination)
                defer { output.remove() }
                try await output.verify(asset, copying: staging.url)
                try requireCurrentOffer()
                try output.publish(to: destination)
                download = .saved(destination.lastPathComponent)
            } catch {
                guard downloadID == id else { return }
                if error is CancellationError || Task.isCancelled { download = nil }
                else if let failure = error as? UpdateDownloadError { download = .failed(failure.message) }
                else if download == .saving { download = .failed(UpdateDownloadError.save.message) }
                else { download = .failed("Couldn’t download and verify the installer. Retry or use the GitHub link.") }
            }
        }
        downloadTask = task
        return task
    }

    private func authenticate(_ offer: UpdateOffer, key: Curve25519.Signing.PublicKey) async throws -> AuthenticatedUpdate {
        let root = offer.asset.downloadURL.deletingLastPathComponent()
        let payload = try await loadSignatureAsset(UpdateReleaseManifest.payloadFilename(for: product), from: root)
        let signature = try await loadSignatureAsset(UpdateReleaseManifest.signatureFilename(for: product), from: root)
        return try UpdateReleaseManifest.authenticate(offer, payload: payload, signature: signature, trustedKey: key, product: product)
    }

    private func loadSignatureAsset(_ filename: String, from root: URL) async throws -> Data {
        let url = root.appendingPathComponent(filename)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, UpdateHTTP.accepts(response.url, for: url) else {
            throw CheckError.untrustedResponse
        }
        guard response.statusCode == 200 else { throw CheckError.missingSignatureAssets }
        guard data.count <= UpdateHTTP.limit(for: url) else { throw UpdateHTTP.ResponseTooLarge() }
        return data
    }

    private enum CheckError: LocalizedError {
        case untrustedResponse, invalidSigningKey, missingSignatureAssets, http(Int)
        var errorDescription: String? {
            switch self {
            case .untrustedResponse: return "GitHub returned an unexpected response address. Open the releases page to check manually."
            case .invalidSigningKey: return "This build’s update signing key is invalid. Check its release information manually."
            case .missingSignatureAssets: return "GitHub could not provide this release’s signed update manifest."
            case .http(403), .http(429): return "GitHub is limiting update checks. Try again later or open the releases page."
            case .http(let status): return "GitHub could not provide releases (HTTP \(status)). Try again later."
            }
        }
    }
}

private enum UpdateHTTP {
    static let catalogLimit = 4 * 1024 * 1024

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static func limit(for url: URL?) -> Int {
        guard let name = url?.lastPathComponent else { return catalogLimit }
        if UpdateProduct.allCases.contains(where: { UpdateReleaseManifest.payloadFilename(for: $0) == name }) {
            return UpdateReleaseManifest.maximumPayloadBytes
        }
        if UpdateProduct.allCases.contains(where: { UpdateReleaseManifest.signatureFilename(for: $0) == name }) { return 64 }
        return catalogLimit
    }

    static func accepts(_ destination: URL?, for requested: URL) -> Bool {
        guard let destination else { return false }
        if destination == requested { return true }
        let prefix = "https://release-assets.githubusercontent.com/github-production-release-asset/"
        guard requested.host == "github.com", destination.absoluteString.hasPrefix(prefix),
              destination.fragment == nil else { return false }
        let path = destination.absoluteString.dropFirst(prefix.count).prefix { $0 != "?" }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." &&
                $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                    (97...122).contains($0) || [45, 46, 95].contains($0) }
        }
    }

    static func load(_ request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return (Data(), response) }
        let limit = limit(for: request.url)
        guard response.expectedContentLength <= limit else { throw ResponseTooLarge() }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw ResponseTooLarge() }
            data.append(byte)
        }
        return (data, response)
    }

    struct ResponseTooLarge: LocalizedError {
        var errorDescription: String? { "The release response is too large. Open the releases page to check manually." }
    }
}

private class UpdateRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    // The callback's actor annotation varies across Foundation SDKs.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url else { completionHandler(nil); return }
        completionHandler(UpdateAssetRequest.redirect(original: original, from: response.url, to: request.url))
    }
}

/// GitHub may redirect once, from the catalog's exact asset URL to its HTTPS asset CDN.
/// Rebuild the GET so a redirect cannot supply cookies, a referrer or credentials.
enum UpdateAssetRequest {
    static func make(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("Alcove-Update-Check", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func redirect(original: URL, from: URL?, to: URL?) -> URLRequest? {
        guard from == original, let to, to != original, UpdateHTTP.accepts(to, for: original) else { return nil }
        return make(to)
    }
}

private enum UpdateDownloadError: Error {
    case response, size, checksum, save, exists, quarantine

    var message: String {
        switch self {
        case .response: "GitHub returned an unexpected installer response. Nothing was saved."
        case .size: "The download size differs from the signed release. Nothing was saved."
        case .checksum: "The download failed its signed checksum. Nothing was saved."
        case .save: "Couldn’t save the installer. Choose a writable location and keep the file extension."
        case .exists: "That name is already in use. Download again and choose a new filename."
        case .quarantine: "macOS could not mark this download for security checks. Use the GitHub link."
        }
    }
}

private struct UpdateStagingArea: Sendable {
    private let directory: URL
    let url: URL

    init(for destination: URL? = nil) throws {
        let manager = FileManager.default
        if let destination {
            // The save panel grants the selected path, not its enclosing folder.
            directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        } else {
            directory = manager.temporaryDirectory.appendingPathComponent(".alcove-update-" + UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        }
        url = directory.appendingPathComponent("installer.part")
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func verify(_ asset: UpdateAsset, copying source: URL? = nil) async throws {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            if let source { try FileManager.default.copyItem(at: source, to: url) }
            try Task.checkCancellation()
            switch try asset.verifyInstaller(at: url) {
            case .matches: break
            case .sizeMismatch: throw UpdateDownloadError.size
            default: throw UpdateDownloadError.checksum
            }
            guard try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
                throw UpdateDownloadError.quarantine
            }
        }
        try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    func publish(to destination: URL) throws {
        guard renamex_np(url.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? UpdateDownloadError.exists : UpdateDownloadError.save
        }
    }
}

/// One transfer per session. Only its serial delegate queue mutates the stream
/// after resume. No unbounded in-memory response or unverified user-visible file.
private final class UpdateInstallerTransfer: UpdateRedirectDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumSize: Int64 = 2 * 1024 * 1024 * 1024
    private let asset: UpdateAsset
    private let file: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private var completion: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var accepted = false
    private var received: Int64 = 0
    private var lastProgress: Int64 = 0

    init(asset: UpdateAsset, staging: URL, progress: @escaping @Sendable (Int64) -> Void) throws {
        self.asset = asset
        self.progress = progress
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw UpdateDownloadError.save }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var url = staging, properties = URLResourceValues()
        properties.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineAgentNameKey as String: "Alcove",
            kLSQuarantineDataURLKey as String: asset.downloadURL
        ]
        do { try url.setResourceValues(properties) }
        catch { throw UpdateDownloadError.quarantine }
    }

    func receive(using protocolClass: URLProtocol.Type?) async throws {
        let configuration = UpdateHTTP.configuration()
        configuration.timeoutIntervalForResource = 1800
        if let protocolClass { configuration.protocolClasses = [protocolClass] }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                let task = session.dataTask(with: UpdateAssetRequest.make(asset.downloadURL))
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard !accepted, let http = response as? HTTPURLResponse, http.statusCode == 200,
              UpdateHTTP.accepts(http.url, for: asset.downloadURL),
              http.value(forHTTPHeaderField: "Content-Range") == nil,
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" else {
            failure = UpdateDownloadError.response; completionHandler(.cancel); return
        }
        if let length = http.value(forHTTPHeaderField: "Content-Length"), Int64(length) != asset.size {
            failure = UpdateDownloadError.size; completionHandler(.cancel); return
        }
        accepted = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard accepted, data.count <= asset.size - received else {
            failure = UpdateDownloadError.size; dataTask.cancel(); return
        }
        do { try file.write(contentsOf: data) }
        catch { failure = UpdateDownloadError.save; dataTask.cancel(); return }
        received += Int64(data.count)
        if received == asset.size || received - lastProgress >= 262_144 {
            lastProgress = received
            progress(received)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = completion
        completion = nil
        do {
            try file.close()
            if let failure = failure ?? error { throw failure }
            guard accepted, received == asset.size else { throw UpdateDownloadError.size }
            continuation?.resume()
        } catch { continuation?.resume(throwing: error) }
    }
}
