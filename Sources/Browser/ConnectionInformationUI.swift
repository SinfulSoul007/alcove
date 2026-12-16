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
    func data(for trust: SecTrust) async -> [Data] {
        // The public copy API is thread-safe but may evaluate internally. Never
        // block the UI actor or change the trust object's policies/exceptions.
        await Task.detached(priority: .userInitiated) {
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  !chain.isEmpty, chain.count <= 16 else { return [] }
            let data = chain.map { SecCertificateCopyData($0) as Data }
            guard data.allSatisfy({ !$0.isEmpty && $0.count <= 1_048_576 }),
                  data.reduce(0, { $0 + $1.count }) <= 4_194_304 else { return [] }
            return data
        }.value
    }
}

@MainActor final class ConnectionInformationSource: Identifiable {
    private weak var store: BrowserStore?
    private weak var web: WKWebView?
    private weak var window: NSWindow?
    private let profile: UUID, document: NSUUID, presentation: NSUUID
    private let url: URL?, committedURL: URL?, trust: SecTrust?
    private let reader: any ConnectionCertificateReading
    let information: ConnectionInformation

    init?(store: BrowserStore, web: WKWebView, reader: (any ConnectionCertificateReading)? = nil) {
        guard !store.isShuttingDown, web.navigationDelegate === store,
              let profile = store.profileID(for: web), !store.profileUnavailable(profile),
              let window = web.window, window.isVisible, !window.isMiniaturized else { return nil }
        self.store = store; self.web = web; self.window = window; self.profile = profile
        document = store.documentIdentity(for: web); presentation = store.presentationIdentity(for: web)
        url = web.url; committedURL = web.backForwardList.currentItem?.url
        information = ConnectionInformation(url: url, committedURL: committedURL, isLoading: web.isLoading,
                                            hasOnlySecureContent: web.hasOnlySecureContent, hasServerTrust: web.serverTrust != nil)
        trust = information.canInspectCertificate ? web.serverTrust : nil
        self.reader = reader ?? NativeConnectionCertificateReader()
    }
    var isCurrent: Bool {
        guard let store, let web, let window, !store.isShuttingDown,
              web.navigationDelegate === store, web.window === window, window.isVisible, !window.isMiniaturized,
              store.profileID(for: web) == profile, !store.profileUnavailable(profile), web.url == url,
              web.backForwardList.currentItem?.url == committedURL,
              store.documentIdentity(for: web) === document,
              store.presentationIdentity(for: web) === presentation else { return false }
        return true
    }
    private var canInspect: Bool {
        isCurrent && information.canInspectCertificate && web?.isLoading == false && trust != nil && web?.serverTrust === trust
    }
    func certificates() async -> [SecCertificate]? {
        guard !Task.isCancelled, canInspect, let trust else { return nil }
        let data = await reader.data(for: trust)
        guard !Task.isCancelled, canInspect, !data.isEmpty, data.count <= 16,
              data.allSatisfy({ !$0.isEmpty && $0.count <= 1_048_576 }),
              data.reduce(0, { $0 + $1.count }) <= 4_194_304 else { return nil }
        let certificates = data.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        return certificates.count == data.count ? certificates : nil
    }
    func present(_ certificates: [SecCertificate]) -> Bool {
        guard canInspect, !certificates.isEmpty, let window, window.attachedSheet == nil,
              let origin = information.origin else { return false }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.title = "Certificate — " + origin
        let host = NSHostingView(rootView: ConnectionCertificateSheet(origin: origin, certificates: certificates) { [weak window, weak panel] in
            if let window, let panel { window.endSheet(panel) }
        })
        host.safeAreaRegions = []; host.sizingOptions = []
        panel.contentView = host
        window.beginSheet(panel) { _ in panel.orderOut(nil); panel.contentView = nil }
        return true
    }
}

struct ConnectionInformationControl: View {
    @ObservedObject var store: BrowserStore
    let web: WKWebView?
    @State private var source: ConnectionInformationSource?
    private var information: ConnectionInformation {
        ConnectionInformation(url: web?.url, committedURL: web?.backForwardList.currentItem?.url,
                              isLoading: web?.isLoading ?? false, hasOnlySecureContent: web?.hasOnlySecureContent ?? false,
                              hasServerTrust: web?.serverTrust != nil)
    }
    var body: some View {
        Button {
            source = web.flatMap { ConnectionInformationSource(store: store, web: $0) }
        } label: {
            Image(systemName: information.symbol).font(.system(size: 11))
                .frame(width: 24, height: 26).contentShape(Rectangle())
        }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .disabled(web == nil || store.isShuttingDown)
            .help("Connection Information — " + information.title)
            .accessibilityLabel("Connection Information")
            .accessibilityIdentifier("connection-information-button")
            // Present the same capture that triggered the click. A separate
            // flag can show an empty first popover with the previous nil source.
            .popover(item: $source, arrowEdge: .bottom) { presented in
                ConnectionInformationPopover(source: presented) {
                    if source === presented { source = nil }
                }
            }
            .onChange(of: store.revision) { if source?.isCurrent == false { source = nil } }
            .onChange(of: web.map(ObjectIdentifier.init)) { source = nil }
    }
}

@MainActor final class ConnectionCertificateDetailsView: SFCertificateView {
    init(certificate: SecCertificate) { super.init(frame: .zero); display(certificate) }
    required init?(coder: NSCoder) { nil }
    func display(_ certificate: SecCertificate) {
        setEditableTrust(false); setDisplayTrust(false)
        setCertificate(certificate)
        setEditableTrust(false); setDisplayTrust(false)
        setDisplayDetails(true); setDetailsDisclosed(true)
    }
}
struct ReadOnlyCertificateView: NSViewRepresentable {
    let certificate: SecCertificate
    func makeNSView(context: Context) -> ConnectionCertificateDetailsView { ConnectionCertificateDetailsView(certificate: certificate) }
    func updateNSView(_ view: ConnectionCertificateDetailsView, context: Context) {
        if let current = view.certificate()?.takeUnretainedValue(), CFEqual(current, certificate) { return }
        view.display(certificate)
    }
}

private struct ConnectionInformationPopover: View {
    let source: ConnectionInformationSource
    let dismiss: () -> Void
    @State private var job: Task<Void, Never>?
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(source.information.title, systemImage: source.information.symbol).font(.headline)
                .accessibilityIdentifier("connection-information-status")
            if let origin = source.information.origin { Text(origin).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Text(source.information.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if source.information.canInspectCertificate {
                Button(busy ? "Reading Certificate…" : "View Certificate") {
                    busy = true; error = nil
                    job = Task { @MainActor in
                        let certificates = await source.certificates()
                        guard !Task.isCancelled else { return }
                        busy = false
                        if let certificates, source.present(certificates) { dismiss() }
                        else { error = "This page changed, or its certificate is unavailable. Reopen Connection Information to try again." }
                        job = nil
                    }
                }.disabled(busy).accessibilityIdentifier("connection-certificate-button")
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }.padding(18).frame(width: 340, alignment: .leading)
            .onDisappear { job?.cancel(); job = nil }
    }
}

private struct ConnectionCertificateSheet: View {
    let origin: String, certificates: [SecCertificate]
    let done: () -> Void
    @State private var selection = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Certificate").font(.title2.weight(.semibold))
            Text(origin).font(.callout.monospaced()).textSelection(.enabled).lineLimit(3)
                .accessibilityIdentifier("connection-certificate-origin")
            if certificates.count > 1 {
                Picker("Chain", selection: $selection) {
                    ForEach(certificates.indices, id: \.self) { index in
                        Text((SecCertificateCopySubjectSummary(certificates[index]) as String?) ?? "Certificate \(index + 1)").tag(index)
                    }
                }
            }
            // SFCertificateView receives only the selected certificate, while
            // the picker is populated from WebKit's full server trust.
            Text("WebKit supplied this chain for the connection. macOS evaluates the selected certificate separately below.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("connection-certificate-context")
            // The native view reports the full expanded certificate height.
            // Keep its origin, chain picker and dismissal action outside the scroll area.
            ScrollView {
                ReadOnlyCertificateView(certificate: certificates[selection])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id(selection)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Certificate details")
            HStack { Spacer(); Button("Done", action: done).keyboardShortcut(.defaultAction).accessibilityIdentifier("connection-certificate-done") }
        }.padding(20).frame(width: 680, height: 560).onExitCommand(perform: done)
    }
}
