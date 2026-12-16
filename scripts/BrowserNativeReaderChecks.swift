import AppKit
import BrowserCore
import CryptoKit

/// Real native window/store/binding/session, with only the unavailable vendor
/// extraction boundary controlled. Accepted requests are not engine execution.
@MainActor private final class ReaderBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let context: PageContext
    var document = UUID()
    var requests: [(UUID, PageContext)] = []
    var pending: (@MainActor (Result<ReaderArticle, ReaderFailure>) -> Void)?
    var beforeExtract: (() -> Void)?
    var onDocumentRead: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    var readerDocumentID: UUID? { let action = onDocumentRead; onDocumentRead = nil; action?(); return document }
    func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext, validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool {
        let action = beforeExtract; beforeExtract = nil; action?()
        guard expectedDocument == document, expectedContext == context, validating() else { return false }
        requests.append((expectedDocument, expectedContext)); pending = completion; return true
    }
    var canPrintPage: Bool { true }
    var canSavePage: Bool { true }
}

@MainActor private final class ReaderBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: ReaderBoundaryPage
    var binding: StoredPageBinding
    var generation: UInt64 = 1
    var presentationVersion: UInt64 = 0
    var current = true
    weak var nativeWindow: NSWindow?
    weak var initialParent: NSView?
    var developerTools: BrowserNativeDeveloperToolsPresentation?
    var loadedURLs: [URL] = []
    private var observers: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = ReaderBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && self.ownerID == ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        current && tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? { isCurrent(binding) ? generation : nil }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: "Reader article", committedURL: nil, favicon: nil, progress: 0))
    }
    func presentation(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPagePresentation? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPagePresentation(binding: binding, view: page.view, window: nativeWindow, initialParent: initialParent, developerTools: developerTools)
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool,
                     validating: @MainActor () -> Bool) -> Bool {
        guard isCurrent(binding), userInitiated, !onlyIfInitial, validating() else { return false }
        loadedURLs.append(url); return true
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && self.binding == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); observers[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { observers.removeValue(forKey: token) }
    func refresh() {}
    func changed(_ fields: BrowserPageFields = .state) { for callback in Array(observers.values) { callback(binding, fields) } }
}

@main struct BrowserNativeReaderChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native Reader checks outside qualified disposable runner\n", stderr); exit(78) }
        setbuf(stdout, nil)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) { fputs("FAIL: Native Reader fixture timeout\n", stderr); _exit(124) }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: Native Reader fixture precondition", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var count = 0, failures = 0
        func check(_ result: Bool, _ label: String) { count += 1; if !result { failures += 1 }; print("\(result ? "PASS" : "FAIL"): \(label)") }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 { if NSApp.isActive && NSApp.keyWindow === window { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw CocoaError(.userCancelled)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-native-reader-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }),
              let normalID = normal.store.selectedID, let privateID = privateEntry.store.selectedID else { throw CocoaError(.fileNoSuchFile) }
        normal.store.update(normalID) { $0.url = "https://example.com/article" }
        privateEntry.store.update(privateID) { $0.url = "https://private.example.com/article" }
        let source = ReaderBoundarySource(tabID: normalID, isPrivate: false)
        let privateSource = ReaderBoundarySource(tabID: privateID, isPrivate: true)
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try await focus(normal.window)
        check(app.canShowNativeReader(in: normal.window) && source.page.requests.isEmpty, "Reader availability resolves the native page without extracting")
        privateEntry.store.nativeReaderRequested?()
        check(normal.store.nativeReaderAvailable?() == true && privateEntry.store.nativeReaderAvailable?() == false &&
              !normal.store.nativeReaderVisible && !privateEntry.store.nativeReaderVisible &&
              source.page.requests.isEmpty && privateSource.page.requests.isEmpty,
              "A background Reader control cannot start an extraction in either window")
        app.toggleNativeReader(in: normal.window)
        var first = app.nativeReaderSession(in: normal.window)
        var oldReply = source.page.pending
        check(source.page.requests.count == 1 && source.page.requests[0].0 == source.page.document && source.page.requests[0].1 == source.binding.context,
              "Reader sends the exact captured document and physical context through the stored wrapper")
        check(first?.state == .loading && source.page.view.isHidden && normal.store.views.isEmpty,
              "Preparing Reader covers the original Chromium view without a fallback website")
        check(normal.store.nativeReaderVisible && !privateEntry.store.nativeReaderVisible,
              "Only the owning Reader control shows an active article while loading")
        check(app.nativePrintTarget(in: normal.window)?.context == source.binding.context && app.nativeSaveTarget(in: normal.window)?.context == source.binding.context,
              "Print and Save continue to resolve the original native document while Reader covers it")
        app.location()
        let addressInput = NSTextField(frame: NSRect(x: 20, y: 20, width: 280, height: 24))
        addressInput.stringValue = "Address entry remains focused"
        normal.content.addSubview(addressInput)
        normal.window.makeFirstResponder(addressInput)
        guard let addressEditor = addressInput.currentEditor(), normal.window.firstResponder === addressEditor else {
            throw CocoaError(.userCancelled)
        }
        let articleData = try JSONSerialization.data(withJSONObject: ["html": "<p>A prepared article. <a href=\"https://example.com/next\">Read more</a></p>", "title": "Article"])
        let prepared = try ReaderArticle.decode(String(decoding: articleData, as: UTF8.self)).get()
        source.page.pending?(.success(prepared))
        for _ in 0..<500 { if first?.state == .ready { break }; try await Task.sleep(for: .milliseconds(10)) }
        check(first?.state == .ready, "A bounded extracted article loads in the actual inert Reader renderer")
        check(normal.store.nativeReaderVisible, "The Reader control stays active when extraction finishes")
        check(normal.window.firstResponder === addressEditor,
              "Async Reader readiness preserves address-input focus while the command palette is open")
        _ = app.handleEscape(in: normal.window)
        addressInput.removeFromSuperview()
        first?.reader.callAsyncJavaScript("document.querySelector('a').click();", arguments: [:], in: nil, in: .defaultClient) { _ in }
        for _ in 0..<300 { if !source.loadedURLs.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        check(source.loadedURLs.map(\.absoluteString) == ["https://example.com/next"] && first?.state == .closed,
              "A fresh Reader link gesture remains authorized after actual Cmd-L and palette cancellation")
        check(!normal.store.nativeReaderVisible, "Following an article link resets the Reader control")
        app.toggleNativeReader(in: normal.window)
        first = app.nativeReaderSession(in: normal.window); oldReply = source.page.pending
        source.page.pending?(.success(prepared))
        for _ in 0..<500 { if first?.state == .ready { break }; try await Task.sleep(for: .milliseconds(10)) }
        guard first?.state == .ready else { throw CocoaError(.userCancelled) }
        let findEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
        check(NSApp.mainMenu?.performKeyEquivalent(with: findEvent) == true && first?.searchVisible == true && !normal.store.findVisible,
              "Actual Cmd-F opens article search instead of native source-page Find")
        app.location()
        check(!app.canShowNativeReader(in: normal.window) && app.canShowNativeReader(in: normal.window, allowCommandPalette: true),
              "An existing Reader respects modal command availability while remaining discoverable in suggestions")
        _ = app.handleEscape(in: normal.window)
        check(!normal.store.commandVisible && first?.searchVisible == true, "Escape dismisses the command palette before the underlying Reader")
        first?.appearanceVisible = true
        _ = app.handleEscape(in: normal.window)
        check(first?.appearanceVisible == false && first?.searchVisible == true && app.nativeReaderSession(in: normal.window) === first,
              "Escape closes Reader appearance first and preserves article search")
        _ = app.handleEscape(in: normal.window)
        check(first?.searchVisible == false && app.nativeReaderSession(in: normal.window) === first,
              "Escape closes article search before dismissing Reader")
        source.presentationVersion += 1; source.changed(.presentation)
        check(app.nativeReaderSession(in: normal.window) === first, "Unrelated presentation metadata does not discard a current article request")
        source.generation += 1; source.page.document = UUID(); source.changed()
        check(!normal.store.nativeReaderVisible, "Replacing the source document resets the Reader control")
        check(first?.state == .closed && app.nativeReaderSession(in: normal.window) == nil && !source.page.view.isHidden,
              "Document replacement dismisses Reader and restores the original view")
        oldReply?(.success(try ReaderArticle.decode("{\"html\":\"<p>Stale article</p>\"}").get()))
        check(app.nativeReaderSession(in: normal.window) == nil && first?.state == .closed,
              "A delayed extraction reply cannot resurrect a retired document")
        source.page.beforeExtract = { normal.store.clearingProfileID = BrowserProfile.defaultID }
        let before = source.page.requests.count
        app.toggleNativeReader(in: normal.window)
        check(source.page.requests.count == before && app.nativeReaderSession(in: normal.window) == nil,
              "The final model fence rejects profile revocation during native dispatch")
        normal.store.clearingProfileID = nil
        source.page.onDocumentRead = { source.binding = StoredPageBinding(tabID: normalID, context: source.binding.context) }
        app.toggleNativeReader(in: normal.window)
        check(source.page.requests.count == before, "A binding replaced during document resolution receives no stale extraction")
        app.location()
        check(!app.canShowNativeReader(in: normal.window) && app.canShowNativeReader(in: normal.window, allowCommandPalette: true),
              "Command suggestions can discover Reader while document dispatch stays blocked by the palette")
        check(normal.store.availableCommands.contains(.reader), "Reader is available from actual native command-palette suggestions")
        normal.store.runCommand(.reader)
        check(!normal.store.commandVisible && source.page.requests.count == before + 1,
              "The native command palette closes and dispatches one exact Reader extraction")
        check(normal.store.nativeReaderVisible, "The Reader control reflects a command palette request")
        app.nativeReaderSession(in: normal.window)?.dismiss()
        check(!normal.store.nativeReaderVisible, "Direct dismissal resets the Reader control")
        let beforeToggle = source.page.requests.count
        normal.store.nativeReaderRequested?()
        let toggled = app.nativeReaderSession(in: normal.window)
        check(normal.store.nativeReaderVisible && !privateEntry.store.nativeReaderVisible &&
              toggled?.state == .loading && source.page.view.isHidden && source.page.requests.count == beforeToggle + 1,
              "The Reader control starts one native extraction and covers the focused page")
        normal.store.nativeReaderRequested?()
        check(!normal.store.nativeReaderVisible && toggled?.state == .closed && !source.page.view.isHidden &&
              source.page.requests.count == beforeToggle + 1 && app.nativeReaderSessions.isEmpty,
              "A second Reader control request restores the page without extracting again")
        source.nativeWindow = normal.window; source.initialParent = normal.content
        let oldHost = NativePageHost(frame: normal.content.bounds), newHost = NativePageHost(frame: normal.content.bounds)
        normal.content.addSubview(oldHost); normal.content.addSubview(newHost)
        var dockHeight: CGFloat = 90
        let inspector = NSView(); normal.content.addSubview(inspector)
        source.developerTools = BrowserNativeDeveloperToolsPresentation(view: inspector, initialParent: normal.content, layout: { size in
            // Pinned Chromium keeps DevTools at the full container size and
            // overlays the smaller inspected webpage above it.
            let viewport = NSSize(width: size.width.rounded(.towardZero), height: size.height.rounded(.towardZero))
            return (NSRect(x: 0, y: 0, width: viewport.width, height: max(0, viewport.height - dockHeight)), NSRect(origin: .zero, size: viewport))
        })
        let mountID = UUID()
        guard let presentation = normal.store.pagePresentation(forTabID: normalID), oldHost.bind(presentation, ownerID: mountID) else { throw CocoaError(.userCancelled) }
        app.toggleNativeReader(in: normal.window)
        let remounted = app.nativeReaderSession(in: normal.window)
        source.page.pending?(.success(prepared))
        for _ in 0..<500 { if remounted?.state == .ready { break }; try await Task.sleep(for: .milliseconds(10)) }
        guard remounted?.state == .ready, let overlay = oldHost.subviews.first(where: { $0.identifier?.rawValue == "AlcoveNativeReader" }) else { throw CocoaError(.userCancelled) }
        let hostBounds = oldHost.bounds, previousPageFrame = source.page.view.frame, previousOverlayFrame = overlay.frame
        var deferred = false
        EngineNativeEvents.perform {
            dockHeight = 180
            oldHost.layout()
            source.changed(.presentation)
            deferred = remounted?.state == .ready && source.page.view.frame == previousPageFrame && overlay.frame == previousOverlayFrame
        }
        for _ in 0..<300 {
            if source.page.view.frame != previousPageFrame && overlay.frame == source.page.view.frame { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        check(deferred && oldHost.bounds == hostBounds && source.page.view.superview === oldHost && inspector.superview === oldHost &&
              source.page.view.frame != previousPageFrame && overlay.frame == source.page.view.frame && remounted?.state == .ready &&
              app.nativeReaderSession(in: normal.window) === remounted,
              "A deferred dock resize keeps the same page mount and host bounds while Reader follows the current website rectangle")
        oldHost.unbind(ownerID: mountID)
        guard newHost.bind(presentation, ownerID: UUID()) else { throw CocoaError(.userCancelled) }
        for _ in 0..<100 { if remounted?.state == .closed { break }; try await Task.sleep(for: .milliseconds(10)) }
        check(remounted?.state == .closed && !source.page.view.isHidden &&
              !oldHost.subviews.contains(where: { $0.identifier?.rawValue == "AlcoveNativeReader" }),
              "Actual native-host remount notification cleans Reader without a source event or accessor repair")
        check(!normal.store.nativeReaderVisible, "The Reader control resets when the native page changes hosts")
        app.toggleNativeReader(in: normal.window)
        let detached = app.nativeReaderSession(in: normal.window)
        normal.store.detachPageSource()
        check(app.nativeReaderSession(in: normal.window) == nil && detached?.state == .closed,
              "Source detachment revokes a retained Reader session")
        check(!normal.store.nativeReaderVisible, "The Reader control resets after source detachment")
        try await focus(privateEntry.window)
        app.location()
        check(privateEntry.store.availableCommands.contains(.reader), "Private command suggestions include native Reader")
        privateEntry.store.runCommand(.reader)
        let privateSession = app.nativeReaderSession(in: privateEntry.window)
        check(privateSource.page.requests.count == 1 && privateSource.page.requests[0].1.isPrivate && privateSession != nil,
              "A private window extracts only its own exact private document")
        check(privateSession?.reader.configuration.websiteDataStore.isPersistent == false &&
              privateSession?.reader.configuration.defaultWebpagePreferences.allowsContentJavaScript == false && privateEntry.store.views.isEmpty,
              "Reader renders in an inert ephemeral view without a website profile")
        privateSource.page.pending?(.failure(.unavailable))
        if case .failed = privateSession?.state { check(true, "No-article extraction shows honest unavailable state") }
        else { check(false, "No-article extraction shows honest unavailable state") }
        check(privateEntry.store.nativeReaderVisible && !normal.store.nativeReaderVisible,
              "An unavailable article leaves the private Reader control active for dismissal")
        privateEntry.window.close()
        check(privateSession?.state == .closed && app.nativeReaderSessions.isEmpty,
              "Closing the owning window releases Reader and its content")
        check(!privateEntry.store.nativeReaderVisible, "Closing a private window clears its Reader control")
        print("BROWSER_NATIVE_READER_CHECKS", count, "FAILURES", failures)
        return failures == 0 ? 0 : 1
    }
}
