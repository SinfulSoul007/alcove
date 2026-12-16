import Foundation
import CoreFoundation

/// Eligibility only selects the running app as a possible handler. The user
/// still has to request the change and macOS must confirm both schemes.
public enum DefaultBrowserEligibility: Equatable, Sendable {
    case eligible(URL), unqualifiedChromium, unavailable

    public var applicationURL: URL? {
        guard case .eligible(let url) = self else { return nil }
        return url
    }

    public init(bundleURL: URL, info: [String: Any]) {
        guard bundleURL.isFileURL, bundleURL.pathExtension.lowercased() == "app",
              info["CFBundlePackageType"] as? String == "APPL",
              let identifier = info["CFBundleIdentifier"] as? String,
              let product = UpdateProduct(rawValue: identifier),
              let executable = info["CFBundleExecutable"] as? String,
              let types = info["CFBundleURLTypes"] as? [[String: Any]] else {
            self = .unavailable
            return
        }
        let schemes = Set(types.flatMap { ($0["CFBundleURLSchemes"] as? [String] ?? []).map { $0.lowercased() } })
        guard schemes.isSuperset(of: ["http", "https"]) else { self = .unavailable; return }

        switch product {
        case .webKit:
            guard executable == "Alcove", info["AlcoveChromiumEngineSource"] == nil,
                  info["AlcovePreviewRuntimeQualified"] == nil,
                  info["NSPrincipalClass"] as? String != "BrowserCrApplication",
                  info["AlcoveUpdateProduct"] == nil || info["AlcoveUpdateProduct"] as? String == identifier else {
                self = .unavailable
                return
            }
        case .chromiumPreview, .chromiumDerivedPreview:
            let expected = product == .chromiumDerivedPreview ? "AlcoveChromiumDerived" : "AlcoveChromiumPreview"
            guard executable == expected, info["NSPrincipalClass"] as? String == "BrowserCrApplication",
                  info["AlcoveUpdateProduct"] as? String == identifier,
                  let tag = info["AlcoveReleaseTag"] as? String,
                  let version = product.version(forReleaseTag: tag),
                  info["CFBundleShortVersionString"] as? String == version.base,
                  let source = info["AlcoveChromiumEngineSource"] as? String, source.utf8.count == 40,
                  source.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                self = .unavailable
                return
            }
            // NSNumber(1) also bridges to Bool. Only an explicit plist true
            // qualifies either Chromium build to handle external web links.
            guard let flag = info["AlcovePreviewRuntimeQualified"],
                  CFGetTypeID(flag as CFTypeRef) == CFBooleanGetTypeID(), flag as? Bool == true else {
                self = .unqualifiedChromium
                return
            }
        }
        self = .eligible(bundleURL)
    }
}

public enum DefaultBrowserRequestFailure:Equatable,Sendable {case unavailable,notConfirmed,requestFailed(String)}
/// App-wide explicit default-handler requests. System mutation stays behind the
/// native adapter; this controller verifies read-back and suppresses duplicates.
@MainActor public final class DefaultBrowserRequest {
    public private(set) var ownedSchemes:Set<String>=[]
    public private(set) var busy=false
    public private(set) var failure:DefaultBrowserRequestFailure?
    public var isDefault:Bool{ownedSchemes==Set(Self.schemes)}
    private static let schemes=["http","https"]
    private let applicationURL:URL?
    private let readSchemes:@MainActor()->Set<String>
    private let request:@MainActor(URL,String)async throws->Void
    private let changed:@MainActor()->Void
    public init(applicationURL:URL?,readSchemes:@escaping @MainActor()->Set<String>,request:@escaping @MainActor(URL,String)async throws->Void,changed:@escaping @MainActor()->Void){self.applicationURL=applicationURL;self.readSchemes=readSchemes;self.request=request;self.changed=changed}
    private func read(){ownedSchemes=readSchemes().intersection(Self.schemes)}
    public func refresh(){
        guard !busy else{return}
        if applicationURL != nil{read()}
        if isDefault{failure=nil}
        changed()
    }
    public func makeDefault() async {
        guard !busy else{return}
        guard let app=applicationURL else{failure = .unavailable;changed();return}
        read()
        guard !isDefault else{failure=nil;changed();return}
        busy=true;failure=nil;changed()
        defer{
            read();busy=false
            if isDefault{failure=nil}else if failure==nil{failure = .notConfirmed}
            changed()
        }
        for scheme in Self.schemes {
            // One macOS consent may update both web schemes. Re-read before
            // requesting another, instead of presenting a redundant prompt.
            guard !readSchemes().contains(scheme) else{continue}
            do{try await request(app,scheme)}catch{failure = .requestFailed(error.localizedDescription);break}
        }
    }
}
