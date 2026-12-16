import Foundation

/// A transport description, never a judgment about a website's safety.
public struct ConnectionInformation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case encrypted, mixed, unencrypted, loading, internalPage, localFile, extensionPage, unavailable
    }
    public let kind: Kind
    public let origin: String?
    public var title: String {
        switch kind {
        case .encrypted: return "Connection encrypted"
        case .mixed: return "Some content is not encrypted"
        case .unencrypted: return "Connection not encrypted"
        case .loading: return "Page is loading"
        case .internalPage: return "Alcove page"
        case .localFile: return "Local file"
        case .extensionPage: return "Extension page"
        case .unavailable: return "Connection details unavailable"
        }
    }
    public var message: String {
        switch kind {
        case .encrypted: return "HTTPS encrypts data in transit. It does not verify the website's claims."
        case .mixed: return "This page uses HTTPS, but some resources were loaded without encryption."
        case .unencrypted: return "HTTP does not encrypt data sent between this browser and the website."
        case .loading: return "Connection details will be available after this page finishes loading."
        case .internalPage: return "This is a page provided by Alcove, rather than an HTTPS website."
        case .localFile: return "This page was opened from a file on this Mac."
        case .extensionPage: return "This page belongs to an installed extension."
        case .unavailable: return "This page has no current website connection to inspect."
        }
    }
    public var symbol: String {
        switch kind {
        case .encrypted: return "lock.fill"
        case .mixed, .unencrypted: return "exclamationmark.triangle"
        default: return "info.circle"
        }
    }
    public var canInspectCertificate: Bool { kind == .encrypted || kind == .mixed }

    public init(url: URL?, committedURL: URL?, isLoading: Bool, hasOnlySecureContent: Bool, hasServerTrust: Bool) {
        guard let url, let scheme = url.scheme?.lowercased() else { kind = .unavailable; origin = nil; return }
        guard scheme == "https" || scheme == "http" else {
            switch scheme {
            case "alcove": kind = .internalPage
            case "file": kind = .localFile
            case "webkit-extension", "chrome-extension", "safari-web-extension": kind = .extensionPage
            default: kind = .unavailable
            }
            origin = nil; return
        }
        guard var host = url.host?.lowercased(), !host.isEmpty, host.utf8.count <= 253,
              host.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-.:[]".unicodeScalars.contains($0)) }),
              url.port.map({ (1...65535).contains($0) }) ?? true else {
            kind = .unavailable; origin = nil; return
        }
        if host.contains(":"), !host.hasPrefix("[") { host = "[" + host + "]" }
        let port = url.port.flatMap { ($0 == (scheme == "https" ? 443 : 80)) ? nil : ":\($0)" } ?? ""
        origin = scheme + "://" + host + port
        if isLoading { kind = .loading }
        else if committedURL != url { kind = .unavailable }
        else if scheme == "http" { kind = .unencrypted }
        else if !hasServerTrust { kind = .unavailable }
        else { kind = hasOnlySecureContent ? .encrypted : .mixed }
    }
}
