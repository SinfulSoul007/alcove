import AppKit
import SwiftUI
import WebKit
import Security
import SecurityInterface
import BrowserCore

@MainActor protocol ConnectionCertificateReading {
    func data(for trust: SecTrust) async -> [Data]
}
@MainActor struct NativeConnectionCertificateReader: ConnectionCertificateReading {
    func data(for trust: SecTrust) async -> [Data] { [] }
}

@MainActor final class ConnectionInformationSource {
    let information = ConnectionInformation(url: nil, committedURL: nil, isLoading: false, hasOnlySecureContent: false, hasServerTrust: false)
    init?(store: BrowserStore, web: WKWebView, reader: (any ConnectionCertificateReading)? = nil) { return nil }
    var isCurrent: Bool { false }
    func certificates() async -> [SecCertificate]? { nil }
}

struct ConnectionInformationControl: View {
    @ObservedObject var store: BrowserStore
    let web: WKWebView?
    var body: some View { EmptyView() }
}

@MainActor final class ConnectionCertificateDetailsView: SFCertificateView {
    init(certificate: SecCertificate) { super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
}
struct ReadOnlyCertificateView: NSViewRepresentable {
    let certificate: SecCertificate
    func makeNSView(context: Context) -> ConnectionCertificateDetailsView { ConnectionCertificateDetailsView(certificate: certificate) }
    func updateNSView(_ view: ConnectionCertificateDetailsView, context: Context) {}
}
