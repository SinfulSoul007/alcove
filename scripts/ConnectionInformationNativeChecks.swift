import AppKit
import SwiftUI
import WebKit
import Security
import CryptoKit
import BrowserCore
import ApplicationServices
import ScreenCaptureKit

@MainActor private final class DeferredConnectionReader: ConnectionCertificateReading {
    var pending: CheckedContinuation<[Data], Never>?
    func data(for trust: SecTrust) async -> [Data] { await withCheckedContinuation { pending = $0 } }
    func finish(_ data: [Data]) { let next = pending; pending = nil; next?.resume(returning: data) }
}

@main struct ConnectionInformationNativeChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native connection checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Native connection fixture:", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ result: Bool, _ name: String) { checks += 1; if !result { failures += 1 }; print("\(result ? "PASS" : "FAIL"): \(name)") }
        func wait(seconds: Int = 3, _ condition: () -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !condition(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        func attribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector, with: name.rawValue)?.takeUnretainedValue()
        }
        func elements(_ root: Any) -> [AnyObject] {
            var result: [AnyObject] = [], visited: Set<ObjectIdentifier> = []
            func walk(_ value: Any) {
                let node = value as AnyObject
                guard result.count < 3000, visited.insert(ObjectIdentifier(node)).inserted else { return }
                result.append(node)
                ((attribute(node, .children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])).forEach(walk)
            }
            walk(root); return result
        }
        func find(_ id: String, in root: NSView) -> AnyObject? {
            elements(root).first { (attribute($0, .identifier) as? String ?? $0.accessibilityIdentifier?()) == id }
        }
        func press(_ node: AnyObject?) {
            guard let node else { return }
            let names = NSSelectorFromString("accessibilityActionNames"), action = NSSelectorFromString("accessibilityPerformAction:")
            if let object = node as? NSObject, object.responds(to: names), object.responds(to: action),
               let actions = object.perform(names)?.takeUnretainedValue() as? [String], actions.contains(NSAccessibility.Action.press.rawValue) {
                _ = object.perform(action, with: NSAccessibility.Action.press.rawValue)
            } else { _ = node.accessibilityPerformPress?() }
        }
        func initializeOwnAX() async -> Bool {
            await Task.detached {
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &value) == .success
                    && ((value as? [AXUIElement])?.isEmpty == false)
            }.value
        }
        func capture(_ window: NSWindow, _ name: String) async throws {
            if let root = ProcessInfo.processInfo.environment["ALCOVE_CONNECTION_RENDER_DIR"] {
                try await MiniPlayerOwnedWindowCapture.capture(window, kind: name, directory: root)
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.Connection." + UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in key })
        store.onboardingVisible = false; store.preferences.suspendTabs = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.title = "Alcove connection checks"
        let settings = NSHostingView(rootView: SettingsPanel(store: store, updates: UpdateController(installedTag: "test"))); settings.safeAreaRegions = []; settings.sizingOptions = []
        window.contentView = settings; window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
        guard await initializeOwnAX(), await wait({ find("link-routing-settings", in: settings) != nil }) else { throw CocoaError(.featureUnsupported) }
        press(find("link-routing-settings", in: settings))
        guard await wait({ store.presentedPanel == .links }) else { throw CocoaError(.featureUnsupported) }
        try await capture(window, "existing-settings")

        guard let id = store.selectedID, let loopback = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"].flatMap(URL.init(string:)) else { throw CocoaError(.fileNoSuchFile) }
        let web = store.view(for: id, deferringInitialNavigation: true)
        let container = NSView(frame: window.contentLayoutRect)
        web.frame = NSRect(x: 0, y: 0, width: 900, height: 580); container.addSubview(web)
        let control = NSHostingView(rootView: ConnectionInformationControl(store: store, web: web)); control.safeAreaRegions = []; control.sizingOptions = []
        control.frame = NSRect(x: 0, y: 580, width: 900, height: 60); container.addSubview(control)
        window.contentView = container
        web.load(URLRequest(url: loopback))
        guard await wait(seconds: 20, { !web.isLoading && web.backForwardList.currentItem?.url == loopback }) else { throw CocoaError(.fileReadUnknown) }
        let http = ConnectionInformationSource(store: store, web: web)
        check(http?.isCurrent == true && http?.information.kind == .unencrypted && http?.information.canInspectCertificate == false, "A real committed loopback page reports unencrypted HTTP")
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let unowned = WKWebView(frame: .zero, configuration: config)
        check(ConnectionInformationSource(store: store, web: unowned) == nil, "An unregistered view cannot borrow a browser profile")
        _ = await initializeOwnAX()
        check(find("connection-information-button", in: control) != nil, "The actual connection control is accessible")
        func anyControl(_ identifier: String) -> AnyObject? {
            NSApp.windows.filter(\.isVisible).compactMap(\.contentView).compactMap { find(identifier, in: $0) }.first
        }
        press(find("connection-information-button", in: control))
        let opened = await wait { anyControl("connection-information-status") != nil }
        check(opened, "The first press of the actual connection button opens its transport explanation")
        check(anyControl("connection-certificate-button") == nil, "The HTTP explanation offers no certificate action")
        try await capture(window, "http-control")
        window.makeKeyAndOrderFront(nil)

        // Public HTTPS, with WebKit's ordinary TLS validation. Never install a
        // test CA or accept an invalid certificate to make this precondition pass.
        let tlsURL = URL(string: "https://example.com/")!
        web.load(URLRequest(url: tlsURL))
        guard await wait(seconds: 30, { !web.isLoading && web.url?.scheme == "https" && web.url == web.backForwardList.currentItem?.url && web.serverTrust != nil }) else {
            print("FIXTURE: ordinary public HTTPS did not commit with server trust")
            throw CocoaError(.fileReadUnknown)
        }
        guard let trust = web.serverTrust else { throw CocoaError(.fileReadUnknown) }
        let actualData = await Task.detached { () -> [Data] in
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return [] }
            return chain.map { SecCertificateCopyData($0) as Data }
        }.value
        guard let first = actualData.first, let certificate = SecCertificateCreateWithData(nil, first as CFData) else { throw CocoaError(.fileReadCorruptFile) }
        let source = ConnectionInformationSource(store: store, web: web)
        check(source?.isCurrent == true && source?.information.canInspectCertificate == true && source?.information.origin == "https://example.com", "Actual validated HTTPS is tied to its canonical committed origin")
        let certificates = await source?.certificates()
        check(certificates?.first.map { SecCertificateCopyData($0) as Data } == first, "The certificate action returns the actual current page's leaf certificate")
        let details = ConnectionCertificateDetailsView(certificate: certificate)
        let displayed = details.certificate()?.takeUnretainedValue()
        check(displayed.map { SecCertificateCopyData($0) as Data } == first && !details.isEditable() && !details.isTrustDisplayed() && details.detailsDisplayed() && details.detailsDisclosed(), "Native details display the exact certificate with trust editing and trust controls disabled")

        press(find("connection-information-button", in: control))
        _ = await initializeOwnAX()
        _ = await wait { anyControl("connection-certificate-button") != nil }
        check(anyControl("connection-certificate-button") != nil, "A fresh HTTPS explanation exposes its own certificate action after HTTP navigation")
        try await capture(window, "https-control")
        press(anyControl("connection-certificate-button"))
        _ = await wait { window.attachedSheet != nil }
        let sheet = window.attachedSheet
        check(sheet != nil && sheet?.title == "Certificate — https://example.com", "The certificate action opens a sheet owned by the source page window and labeled with its origin")
        func nativeDetails(_ view: NSView) -> ConnectionCertificateDetailsView? {
            if let details = view as? ConnectionCertificateDetailsView { return details }
            return view.subviews.compactMap(nativeDetails).first
        }
        let sheetDetails = sheet?.contentView.flatMap(nativeDetails)
        check(sheetDetails?.certificate().map { SecCertificateCopyData($0.takeUnretainedValue()) as Data } == first && sheetDetails?.isEditable() == false && sheetDetails?.isTrustDisplayed() == false,
              "The actual certificate sheet contains the current leaf and no editable trust controls")
        if let sheet {
            // AppKit publishes attachedSheet before the compositor finishes
            // presenting it. Keep the exact same panel and require a real image.
            try await Task.sleep(for: .milliseconds(400))
            if let content = sheet.contentView, let details = sheetDetails {
                content.layoutSubtreeIfNeeded()
                let bounds = sheet.convertToScreen(content.convert(content.bounds, to: nil))
                func frame(_ id: String) -> NSRect {
                    find(id, in: content)?.accessibilityFrame?() ?? .zero
                }
                let origin = frame("connection-certificate-origin")
                let explanation = frame("connection-certificate-context")
                let done = frame("connection-certificate-done")
                let visible = sheet.convertToScreen(details.convert(details.visibleRect, to: nil))
                let viewport = NSRect(x: bounds.minX, y: done.maxY, width: bounds.width,
                                      height: max(0, explanation.minY - done.maxY))
                let fits = [origin, explanation, done].allSatisfy { !$0.isEmpty && bounds.contains($0) }
                print("Certificate layout", bounds, origin, explanation, visible, done)
                check(fits && origin.minY >= explanation.maxY && visible.intersection(viewport).height >= 100,
                      "The origin, trust context and Done button fit around the scrollable certificate details")
            } else {
                check(false, "The parent-owned sheet has no certificate content")
            }
            for attempt in 1...4 {
                guard window.attachedSheet === sheet, sheet.isVisible, sheet.sheetParent === window else {
                    throw CocoaError(.featureUnsupported)
                }
                do {
                    try await capture(sheet, "certificate-sheet")
                    break
                } catch let error as NSError where attempt < 4 && error.domain == SCStreamErrorDomain &&
                          error.code == SCStreamError.Code.invalidParameter.rawValue {
                    print("Retrying attached certificate sheet capture after compositor error", error.code, attempt)
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        press(sheet?.contentView.flatMap { find("connection-certificate-done", in: $0) })
        _ = await wait { window.attachedSheet == nil }
        check(sheet != nil && window.attachedSheet == nil, "The actual Done button dismisses the parent-owned certificate sheet")

        let deferred = DeferredConnectionReader()
        let pending = ConnectionInformationSource(store: store, web: web, reader: deferred)
        let job = Task { @MainActor in await pending?.certificates() }
        if pending != nil {
            guard await wait({ deferred.pending != nil }) else { throw CocoaError(.featureUnsupported) }
        }
        store.invalidateDocumentIdentity(for: web)
        deferred.finish(actualData)
        let stale = await job.value
        check(stale == nil && pending?.isCurrent == false, "A same-URL document change rejects the real deferred certificate result")
        let delegateSource = ConnectionInformationSource(store: store, web: web)
        web.navigationDelegate = nil
        check(delegateSource?.isCurrent == false, "Removing browser callbacks revokes certificate presentation")
        web.navigationDelegate = store
        let profileSource = ConnectionInformationSource(store: store, web: web)
        store.viewProfileIDs[id] = UUID()
        check(profileSource?.isCurrent == false, "A source cannot retain authority after its profile changes")
        store.viewProfileIDs[id] = BrowserProfile.defaultID
        let windowSource = ConnectionInformationSource(store: store, web: web)
        web.removeFromSuperview()
        check(windowSource?.isCurrent == false, "A detached native view cannot present a certificate sheet")
        container.addSubview(web)
        let presentationSource = ConnectionInformationSource(store: store, web: web)
        let other = BrowserStore(isPrivate: true, dataRoot: root.appendingPathComponent("other"), keyProvider: { _ in key })
        defer { other.shutdown() }
        let originalDocument = store.documentIdentity(for: web)
        let originalPresentation = store.presentationIdentity(for: web)
        store.transferDocumentBindings(for: web, to: other)
        check(web.window == nil && ConnectionInformationSource(store: store, web: web) == nil,
              "A transferred page has no connection source while detached")
        other.transferDocumentBindings(for: web, to: store)
        container.addSubview(web)
        check(web.window === window && store.documentIdentity(for: web) === originalDocument &&
              store.presentationIdentity(for: web) !== originalPresentation,
              "The same document returns to its window with a new presentation identity")
        check(presentationSource?.isCurrent == false, "An away-and-back presentation epoch revokes its earlier connection capture")
        let closingReader = DeferredConnectionReader()
        guard let shutdownSource = ConnectionInformationSource(store: store, web: web, reader: closingReader),
              shutdownSource.isCurrent else { throw CocoaError(.featureUnsupported) }
        let pendingClose = Task { @MainActor in await shutdownSource.certificates() }
        guard await wait({ closingReader.pending != nil }) else { throw CocoaError(.featureUnsupported) }
        store.shutdown()
        closingReader.finish(actualData)
        let afterShutdown = await pendingClose.value
        check(!shutdownSource.isCurrent && afterShutdown == nil, "Browser shutdown revokes the source before asynchronous presentation")
        check(!FileManager.default.fileExists(atPath: root.path), "Private connection inspection creates no normal metadata directory")
        print("Connection information native checks: \(checks) checked, \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
