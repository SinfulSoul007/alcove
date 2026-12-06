import AppKit
import BrowserCore
import CryptoKit
import WebKit

/// Real native store/window/source, with only vendor screenshot production
/// controlled. These checks do not claim actual Chromium CDP execution.
@MainActor private final class CaptureBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let context: PageContext
    var document = UUID()
    var requests: [(UUID, PageContext)] = []
    var pending: (@MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void)?
    var beforeCapture: (() -> Void)?
    var replyValidationResults: [Bool] = []
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    var outputDocumentID: UUID? { document }
    var readerDocumentID: UUID? { document }
    func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext, validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool {
        guard expectedDocument == document, expectedContext == context, validating() else { return false }
        completion(ReaderArticle.decode("{\"title\":\"Displayed article\",\"html\":\"<p>This is the displayed article text for capture.</p>\"}"))
        return true
    }
    func capturePagePNG(expectedDocument: UUID, expectedContext: PageContext, validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void) -> Bool {
        let action = beforeCapture; beforeCapture = nil; action?()
        guard expectedDocument == document, expectedContext == context, validating() else { return false }
        requests.append((expectedDocument, expectedContext))
        pending = { [weak self] result in
            guard let self else { return }
            let current = self.document == expectedDocument && self.context == expectedContext && validating()
            self.replyValidationResults.append(current)
            print("TRACE: native capture reply current=\(current)")
            guard current else { return }
            completion(result)
        }
        return true
    }
}

@MainActor private final class CaptureBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: CaptureBoundaryPage
    var binding: StoredPageBinding
    var generation: UInt64 = 1
    var presentationVersion: UInt64 = 0
    var current = true
    var committedURL: String
    var title = "Committed capture title"
    weak var nativeWindow: NSWindow?
    weak var initialParent: NSView?
    private var observers: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        committedURL = isPrivate ? "https://private.example.com/committed" : "https://example.com/committed"
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = CaptureBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && self.ownerID == ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        current && tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? { isCurrent(binding) ? generation : nil }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: title, committedURL: committedURL, favicon: nil, progress: 1))
    }
    func presentation(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPagePresentation? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPagePresentation(binding: binding, view: page.view, window: nativeWindow, initialParent: initialParent)
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && self.binding == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); observers[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { observers.removeValue(forKey: token) }
    func refresh() {}
    func changed(_ fields: BrowserPageFields = .presentation) {
        for callback in Array(observers.values) { callback(binding, fields) }
    }
}

@main struct BrowserNativeEaselCaptureChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native Easel capture checks outside qualified disposable runner\n", stderr); exit(78) }
        setbuf(stdout, nil)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) { fputs("FAIL: Native Easel capture fixture timeout\n", stderr); _exit(124) }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: Native Easel capture fixture precondition", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var count = 0, failures = 0
        func check(_ result: Bool, _ label: String) { count += 1; if !result { failures += 1 }; print("\(result ? "PASS" : "FAIL"): \(label)") }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 { if NSApp.isActive && NSApp.keyWindow === window { return }; try await Task.sleep(for: .milliseconds(10)) }
            print("TRACE: focus timeout requested=\(window.windowNumber) key=\(NSApp.keyWindow?.windowNumber ?? -1) ownSheet=\(window.attachedSheet?.windowNumber ?? -1)")
            throw CocoaError(.userCancelled)
        }
        func wait(_ label: String = "native capture", diagnostics: @MainActor () -> String = { "" },
                  _ condition: @MainActor () -> Bool) async throws {
            for _ in 0..<300 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            print("TRACE: wait timeout \(label): \(diagnostics())")
            throw CocoaError(.userCancelled)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-native-capture-" + UUID().uuidString)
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
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true)
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }),
              let normalID = normal.store.selectedID, let privateID = privateEntry.store.selectedID else { throw CocoaError(.fileNoSuchFile) }
        normal.store.update(normalID) { $0.url = "https://example.com/uncommitted-model-url" }
        privateEntry.store.update(privateID) { $0.url = "https://private.example.com/uncommitted-model-url" }
        let source = CaptureBoundarySource(tabID: normalID, isPrivate: false)
        let privateSource = CaptureBoundarySource(tabID: privateID, isPrivate: true)
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!
        let live = EaselCaptureEnvironment.live
        var previewSource: EaselCaptureSource?, acceptance: ((EaselCaptureChoice?) throws -> Void)?
        var expectedReader: WKWebView?, readerSnapshots = 0
        let environment = EaselCaptureEnvironment(snapshot: { web, done in
                guard web === expectedReader else { fatalError("Only the displayed inert Reader may use WK snapshot") }
                readerSnapshots += 1; live.snapshot(web, done)
            },
            preview: { captured, raster, window, accept in
                previewSource = captured; acceptance = accept
                print("TRACE: native capture preview presenting window=\(window.windowNumber) sourceCurrent=\(captured.isCurrent)")
                return live.preview(captured, raster, window, accept)
            })
        let coordinator = EaselCaptureCoordinator(environment: environment)
        defer { coordinator.cancel(in: normal.window); coordinator.cancel(in: privateEntry.window) }
        try await focus(normal.window)
        guard let target = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: target)
        check(source.page.requests.count == 1 && source.page.requests[0].0 == source.page.document && source.page.requests[0].1 == source.binding.context,
              "Capture dispatches the exact native document and binding without a WK page")
        source.presentationVersion += 1; source.changed()
        let messageBeforeFocusChange = normal.store.message
        try await focus(privateEntry.window)
        source.page.pending?(.success(png))
        check(coordinator.isBusy(in: normal.window) && previewSource == nil && normal.window.attachedSheet == nil,
              "A valid PNG arriving while another window is active waits for its original preview window")
        // didBecomeKey can synchronously present the completed capture sheet,
        // making that sheet key before focus() can observe its parent as key.
        // Assert the intended actual preview instead of waiting for that transient.
        normal.window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        try await wait("buffered capture preview", diagnostics: {
            "reply=\(source.page.replyValidationResults.last.map(String.init) ?? "none") targetCurrent=\(target.isCurrent) busy=\(coordinator.isBusy(in: normal.window)) preview=\(previewSource != nil) active=\(NSApp.isActive) key=\(NSApp.keyWindow?.windowNumber ?? -1) parent=\(normal.window.windowNumber) sheet=\(normal.window.attachedSheet?.windowNumber ?? -1) sheetTitle=\(normal.window.attachedSheet?.title ?? "none") message=\(String(describing: normal.store.message).prefix(512))"
        }) { NSApp.isActive && normal.window.attachedSheet?.title == "Save Page to Easel" && previewSource?.window === normal.window }
        check(source.page.replyValidationResults.last == true,
              "The exact native source validates and delivers the PNG while its window is temporarily unfocused")
        check(normal.store.message == messageBeforeFocusChange,
              "Returning to the original window presents the buffered capture without an error or retry")
        source.presentationVersion += 1; source.changed()
        check(previewSource?.isCurrent == true && coordinator.isBusy(in: normal.window),
              "Unrelated background metadata and presentation-version changes preserve the original capture and preview")
        check(normal.window.attachedSheet?.title == "Save Page to Easel" && normal.store.views.isEmpty,
              "A native viewport PNG opens the existing real Easel crop and destination sheet")
        guard let captured = previewSource else { throw CocoaError(.userCancelled) }
        check(captured.url.absoluteString == "https://example.com/committed" && captured.title == "Committed capture title" && !captured.canCaptureLive,
              "The preview holds original committed attribution and offers only static capture")
        let draft = EaselCapturePreviewState(source: captured, raster: try EaselRaster(data: png)); draft.name = "Native viewport"
        try acceptance?(draft.choice())
        check(!coordinator.isBusy(in: normal.window) && normal.window.attachedSheet == nil,
              "Accepting the existing preview publishes and releases its sheet")
        let boards = normal.store.library(for: BrowserProfile.defaultID).easels ?? []
        guard let board = boards.first, let item = board.items.first else { throw CocoaError(.fileNoSuchFile) }
        if case let .image(assetID, width, height, url, title) = item.content {
            let persistedPNG = try normal.store.easelAssets(for: BrowserProfile.defaultID).read(assetID)
            check(width == 1 && height == 1 && url == "https://example.com/committed" && title == "Committed capture title" && persistedPNG == png,
                  "Durable Easel publication retains original attribution and exact PNG asset")
        } else { check(false, "Durable Easel publication retains original attribution and exact PNG asset") }
        // Return to the captured website after publication selected its new board.
        normal.store.select(normalID)
        previewSource = nil; acceptance = nil
        guard let staleTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: staleTarget)
        let staleReply = source.page.pending
        source.generation += 1; source.page.document = UUID()
        staleReply?(.success(png))
        try await wait { !coordinator.isBusy(in: normal.window) }
        check(previewSource == nil && (normal.store.library(for: BrowserProfile.defaultID).easels ?? []).count == boards.count,
              "A delayed screenshot from a replaced document cannot preview or publish")
        previewSource = nil; acceptance = nil
        let peekConfiguration = WKWebViewConfiguration(); peekConfiguration.websiteDataStore = .nonPersistent()
        let peek = WKWebView(frame: source.page.view.frame, configuration: peekConfiguration)
        normal.content.addSubview(peek)
        peek.loadHTMLString("<html><head><title>Visible Peek</title></head><body style='background:#eaf4ff'><h1>Visible Peek</h1><p>This displayed Peek owns its capture.</p></body></html>", baseURL: nil)
        try await wait { !peek.isLoading && peek.title == "Visible Peek" }
        normal.store.peekPages[.primary] = PeekState(web: peek, profileID: BrowserProfile.defaultID, spaceID: normal.store.space.id)
        let requestsBeforePeek = source.page.requests.count
        check(app.nativeEaselCaptureTarget(in: normal.window) == nil && app.outputTarget(in: normal.window)?.web === peek,
              "A displayed hybrid WK Peek blocks direct capture of the underlying Chromium page")
        app.performPageCapture(in: normal.window)
        try await wait { normal.window.attachedSheet != nil }
        check(source.page.requests.count == requestsBeforePeek && app.easelCapture.isBusy(in: normal.window) && normal.window.attachedSheet?.title == "Save Page to Easel",
              "The actual Capture command snapshots a visible hybrid Peek through the existing WK path")
        app.easelCapture.cancel(in: normal.window); normal.store.closePrimaryPeek(); peek.removeFromSuperview()
        source.page.beforeCapture = { normal.store.clearingProfileID = BrowserProfile.defaultID }
        guard let clearTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        let requestsBeforeClear = source.page.requests.count
        coordinator.capture(native: clearTarget)
        check(source.page.requests.count == requestsBeforeClear && !coordinator.isBusy(in: normal.window),
              "Profile erasure at final dispatch prevents screenshot production")
        normal.store.clearingProfileID = nil
        guard let movingTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: movingTarget)
        let movedReply = source.page.pending
        source.page.view.removeFromSuperview()
        NotificationCenter.default.post(name: NativePageHost.permissionPresentationChanged, object: normal.content)
        normal.content.addSubview(source.page.view)
        movedReply?(.success(png))
        try await wait { !coordinator.isBusy(in: normal.window) }
        check(previewSource == nil, "Moving the native view away and back retires the captured presentation")
        app.toggleNativeReader(in: normal.window)
        try await wait { app.nativeReaderSession(in: normal.window)?.state == .ready }
        guard let reader = app.nativeReaderSession(in: normal.window) else { throw CocoaError(.userCancelled) }
        try await wait { reader.reader.window === normal.window }
        expectedReader = reader.reader
        let requestsBeforeReader = source.page.requests.count
        guard let readerTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: readerTarget)
        try await wait { normal.window.attachedSheet != nil && previewSource != nil }
        check(readerSnapshots == 1 && source.page.requests.count == requestsBeforeReader && previewSource?.renderedWeb === reader.reader,
              "Ready Reader captures its actual displayed inert article instead of the hidden Chromium page")
        let readerAcceptance = acceptance
        reader.dismiss()
        try await wait { !coordinator.isBusy(in: normal.window) }
        var staleReaderRejected = false
        do { try readerAcceptance?(EaselCaptureChoice(raster: try EaselRaster(data: png), destination: .new(title: "Retired Reader"))) }
        catch { staleReaderRejected = true }
        // The coordinator may already have retired its completion; either form
        // must leave the real persistent library unchanged.
        check((staleReaderRejected || normal.window.attachedSheet == nil) && normal.store.library(for: BrowserProfile.defaultID).easels?.count == boards.count,
              "Dismissing Reader closes its capture preview and rejects delayed publication")
        previewSource = nil; acceptance = nil; expectedReader = nil
        source.committedURL = "file:///tmp/user-selected-capture.pdf"; source.title = "Selected local document"
        source.generation += 1; source.page.document = UUID()
        normal.store.update(normalID) { $0.url = source.committedURL }
        guard let fileTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: fileTarget); source.page.pending?(.success(png))
        try await wait { normal.window.attachedSheet != nil && previewSource != nil }
        guard let fileCaptured = previewSource else { throw CocoaError(.userCancelled) }
        check(fileCaptured.url.isFileURL && fileCaptured.attributionURL == nil && fileCaptured.title == "Selected local document",
              "An already committed local document captures its visible native pixels without publishing its file path")
        let fileDraft = EaselCapturePreviewState(source: fileCaptured, raster: try EaselRaster(data: png))
        fileDraft.destination = board.id
        try acceptance?(fileDraft.choice())
        check(normal.store.library(for: BrowserProfile.defaultID).easels?.first?.items.count == 2,
              "Native local capture can publish through the existing destination picker and revision checks")
        normal.store.select(normalID); previewSource = nil; acceptance = nil
        guard let retiredFileTarget = app.nativeEaselCaptureTarget(in: normal.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: retiredFileTarget)
        let retiredFileReply = source.page.pending
        source.committedURL = "file:///tmp/different-document.html"; source.generation += 1; source.page.document = UUID()
        retiredFileReply?(.success(png))
        try await wait { !coordinator.isBusy(in: normal.window) }
        check(previewSource == nil && normal.store.library(for: BrowserProfile.defaultID).easels?.first?.items.count == 2,
              "A screenshot cannot retarget a newly committed local path or publish the retired file document")
        source.committedURL = "file://remote.example.com/foreign.pdf"
        check(app.nativeEaselCaptureTarget(in: normal.window) == nil,
              "A remote filesystem authority cannot become a native capture target")
        try await focus(privateEntry.window)
        guard let privateTarget = app.nativeEaselCaptureTarget(in: privateEntry.window) else { throw CocoaError(.userCancelled) }
        coordinator.capture(native: privateTarget); privateSource.page.pending?(.success(png))
        try await wait { privateEntry.window.attachedSheet != nil && previewSource != nil }
        guard let privateCaptured = previewSource else { throw CocoaError(.userCancelled) }
        let privateDraft = EaselCapturePreviewState(source: privateCaptured, raster: try EaselRaster(data: png)); privateDraft.name = "Private capture"
        check(privateDraft.boards.isEmpty, "A private capture cannot offer normal-profile destination boards")
        var foreignPublicationRejected = false
        do { _ = try normal.store.publishEaselCapture(try EaselRaster(data: png), from: privateCaptured, destination: .new(title: "Foreign capture")) }
        catch { foreignPublicationRejected = true }
        check(foreignPublicationRejected, "A private capture cannot be published through a different normal store")
        try acceptance?(privateDraft.choice())
        check(privateEntry.store.library(for: BrowserProfile.defaultID).easels?.count == 1 && normal.store.library(for: BrowserProfile.defaultID).easels?.count == boards.count,
              "Private publication stays in its original store and does not change the normal library")
        check(!FileManager.default.fileExists(atPath: root.appendingPathComponent("private").path),
              "Private capture publication creates no persistent profile directory")
        print("\(count - failures)/\(count) native Easel capture checks passed")
        return failures == 0 ? 0 : 1
    }
}
