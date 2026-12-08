import Foundation
import BrowserCore

// Wrong HTTPS/commit branches would mislabel a provisional or mixed page;
// retaining URL user-info or suffixes would expose secrets in the origin label.
var checked = 0, failed = 0
func check(_ result: Bool, _ name: String) {
    checked += 1; if !result { failed += 1 }
    print("\(result ? "PASS" : "FAIL"): \(name)")
}
func info(_ address: String?, committed: String? = nil, loading: Bool = false, secure: Bool = true, trust: Bool = true) -> ConnectionInformation {
    let url = address.flatMap(URL.init(string:))
    return ConnectionInformation(url: url, committedURL: committed.flatMap(URL.init(string:)) ?? url,
                                 isLoading: loading, hasOnlySecureContent: secure, hasServerTrust: trust)
}
let https = info("https://user:password@example.com:443/secret?token=private#private")
check(https.origin == "https://example.com", "HTTPS origin omits credentials, path, query, fragment and default port")
check(https.kind == .encrypted && https.title == "Connection encrypted" && https.canInspectCertificate, "Only a completed matching HTTPS page with trust reports encryption")
let mixed = info("https://example.com", secure: false)
check(mixed.kind == .mixed && mixed.title == "Some content is not encrypted" && mixed.canInspectCertificate, "Mixed HTTPS explains insecure subresources and retains certificate inspection")
check(info("https://example.com", trust: false).kind == .unavailable && !info("https://example.com", trust: false).canInspectCertificate, "HTTPS without server trust never claims encryption")
check(info("https://example.com", loading: true).kind == .loading && !info("https://example.com", loading: true).canInspectCertificate, "Provisional loading never exposes the previous certificate")
check(info("https://new.example", committed: "https://old.example").kind == .unavailable, "Different committed origin cannot lend its trust to a new URL")
check(info("https://example.com/new", committed: "https://example.com/old").kind == .unavailable, "Even same-origin uncommitted navigation has unavailable connection details")
check(ConnectionInformation(url: URL(string: "https://example.com"), committedURL: nil, isLoading: false, hasOnlySecureContent: true, hasServerTrust: true).kind == .unavailable, "Missing committed item cannot claim HTTPS verification")
let http = info("http://user:secret@example.com:80/a?q=secret#f")
check(http.kind == .unencrypted && http.title == "Connection not encrypted" && !http.canInspectCertificate && http.origin == "http://example.com", "HTTP is unencrypted and has no certificate action")
check(info("https://example.com:8443/a").origin == "https://example.com:8443", "Nondefault HTTPS port stays visible")
check(info("http://example.com:8080/a").origin == "http://example.com:8080", "Nondefault HTTP port stays visible")
check(info("https://[2001:db8::1]:8443/private").origin == "https://[2001:db8::1]:8443", "IPv6 origin retains exactly one pair of brackets")
check(info("https://bücher.example/private").origin == "https://xn--bcher-kva.example", "Unicode hostname is displayed as canonical ASCII punycode")
check(info("https://EXAMPLE.COM/a").origin == "https://example.com", "Host case canonicalizes without adding page suffixes")
check(info("https://" + String(repeating: "a", count: 254) + "/secret").origin == nil, "Oversized host does not enter the origin label")
for (address, kind) in [("alcove://easel/private", ConnectionInformation.Kind.internalPage), ("file:///private/secret", .localFile), ("webkit-extension://private-id/private", .extensionPage), ("about:blank", .unavailable), ("data:text/html,secret", .unavailable), ("ftp://user:secret@example.com/private", .unavailable)] {
    let result = info(address)
    check(result.kind == kind && result.origin == nil && !result.canInspectCertificate, "\(address.prefix(20)) uses neutral non-network details without an address leak")
}
check(info(nil).kind == .unavailable && info(nil).origin == nil, "Empty window has no transport claim")
check(!https.message.lowercased().contains("safe"), "Encryption copy makes no website-safety claim")
print("Connection information core checks: \(checked) checked, \(failed) failed")
exit(failed == 0 ? 0 : 1)
