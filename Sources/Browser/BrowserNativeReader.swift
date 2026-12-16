import AppKit
import BrowserCore
import Combine
import WebKit
import SwiftUI

@MainActor struct BrowserNativeReaderTarget {
    let backend: any BrowserPageBackend
    let binding: StoredPageBinding
    let document: UUID
    weak var store: BrowserStore?
    weak var source: (any BrowserPageSource)?
    weak var window: NSWindow?
    weak var view: NSView?
    let isCurrent: @MainActor () -> Bool
    let canInteract: @MainActor () -> Bool
    let canDispatch: @MainActor () -> Bool
}

extension AppDelegate {
    func nativeReaderTarget(in candidate: NSWindow?, allowCommandPalette: Bool = false) -> BrowserNativeReaderTarget? {
        guard !EngineNativeEvents.isDelivering, let window = candidate,
              let store = browserStore(in: window), store.pageEngine == .chromium,
              let tabID = store.focusedID, let source = store.pageSource,
              let attachment = store.pageSourceAttachmentID, let owner = store.pageSourceOwnerID,
              case let .prepared(binding) = source.pageLocation(tabID: tabID, profileID: store.activeProfileID),
              let generation = source.documentGeneration(for: binding) else { return nil }
        let selection = store.tabSelectionGeneration, profile = store.activeProfileID
        let current: @MainActor () -> Bool = { [weak self, weak window, weak store, weak source] in
            guard let self, let window, let store, let source,
                  !EngineNativeEvents.isDelivering, !self.terminalCleanupComplete,
                  self.windows[window] === store, store.acceptsNewRuntimeWork,
                  store.nativeProfileAuthorityValid, !store.awaitingInitialMetadata, !store.profileInUse,
                  store.pageEngine == .chromium, store.focusedID == tabID,
                  store.activeProfileID == profile,
                  store.profileID(for: tabID) == profile, !store.profileUnavailable(profile),
                  store.pageSource === source, store.pageSourceAttachmentID == attachment,
                  store.pageSourceOwnerID == owner, binding.context.ownerID == owner,
                  binding.context.profileID == profile, binding.context.isPrivate == store.isPrivate,
                  source.pageLocation(tabID: tabID, profileID: profile) == .prepared(binding),
                  source.documentGeneration(for: binding) == generation,
                  (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned else { return false }
            return true
        }
        let available: @MainActor (Bool) -> Bool = { [weak self, weak window, weak store] includePalette in
            guard current(), let self, let window, let store,
                  self.activeBrowserWindow === window, window.isVisible,
                  window.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
                  !self.pageOutput.isBusy(in: window), !store.onboardingVisible, store.presentedPanel == nil,
                  includePalette || !store.commandVisible else { return false }
            return true
        }
        let dispatch: @MainActor () -> Bool = { [weak store] in
            available(false) && store?.tabSelectionGeneration == selection
        }
        guard available(allowCommandPalette), let backend = store.pageBackend(forTabID: tabID),
              backend.navigationSnapshot?.context == binding.context,
              let snapshot = backend.navigationSnapshot, !snapshot.state.isLoading,
              let document = backend.readerDocumentID, let view = backend.nativeView,
              view.window === window, let parent = view.superview, !view.isHiddenOrHasHiddenAncestor,
              let url = store.tab(tabID).flatMap({ URL(string: $0.url) }),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, available(allowCommandPalette),
              allowCommandPalette || dispatch() else { return nil }
        return BrowserNativeReaderTarget(backend: backend, binding: binding, document: document,
            store: store, source: source, window: window, view: view,
            isCurrent: { [weak view, weak window, weak parent] in
                current() && view?.window === window && window != nil && parent != nil && view?.superview === parent
            },
            canInteract: { [weak view, weak window, weak parent] in
                available(false) && view?.window === window && window != nil && parent != nil && view?.superview === parent
            },
            canDispatch: { [weak view, weak window, weak parent] in
                dispatch() && view?.window === window && window != nil && parent != nil && view?.superview === parent
            })
    }
    func nativeReaderSession(in window: NSWindow?) -> BrowserNativeReaderSession? {
        guard let window, let session = nativeReaderSessions[ObjectIdentifier(window)] else { return nil }
        guard session.isCurrent else { session.dismiss(); return nil }
        return session
    }
    func canShowNativeReader(in window: NSWindow?, allowCommandPalette: Bool = false) -> Bool {
        guard !EngineNativeEvents.isDelivering, let window, activeBrowserWindow === window,
              let store = browserStore(in: window), window.isVisible, window.attachedSheet == nil,
              NSApp.keyWindow?.sheetParent == nil, !pageOutput.isBusy(in: window),
              !store.onboardingVisible, store.presentedPanel == nil,
              allowCommandPalette || !store.commandVisible else { return false }
        if nativeReaderSession(in: window) != nil { return true }
        return nativeReaderTarget(in: window, allowCommandPalette: allowCommandPalette) != nil
    }
    @discardableResult func toggleNativeReader(in window: NSWindow?) -> Bool {
        guard let window, browserStore(in: window)?.pageEngine == .chromium else { return false }
        if let session = nativeReaderSession(in: window) {
            guard canShowNativeReader(in: window) else { return true }
            session.dismiss(restoringFocus: true); return true
        }
        guard let target = nativeReaderTarget(in: window), let store = target.store else { return true }
        let session = BrowserNativeReaderSession(target: target)
        let key = ObjectIdentifier(window)
        session.onDismiss = { [weak self, weak session, weak store] in
            guard let self, let session, self.nativeReaderSessions[key] === session else { return }
            self.nativeReaderSessions.removeValue(forKey: key)
            store?.nativeReaderVisible = false
        }
        nativeReaderSessions[key] = session
        store.nativeReaderVisible = true
        store.stopNativePageFind(); store.findVisible = false
        session.start()
        return true
    }
}

/// Uses the native Chromium document only for extraction. The separate inert
/// article view has no profile, extension controller, scripts or network grant.
@MainActor final class BrowserNativeReaderSession: NSObject, ReaderViewSession, WKNavigationDelegate, WKUIDelegate {
    @Published private var loadState = ReaderLoadState()
    var state: ReaderLoadState.Phase { loadState.phase }
    @Published var appearanceVisible = false
    @Published private(set) var searchVisible = false
    @Published private(set) var searchFocusRequest = 0
    @Published private(set) var searchResult: Bool?
    @Published var searchText = "" { didSet { searchGeneration = UUID(); searchResult = nil } }
    @Published var theme = ReaderTheme.sepia {
        didSet { overlay?.appearance = theme.controlAppearance; updateStyle() }
    }
    @Published var sansSerif = false { didSet { updateStyle() } }
    @Published var textSize = 20.0 { didSet { updateStyle() } }
    @Published var lineWidth = 720.0 { didSet { updateStyle() } }
    let reader: WKWebView
    private let target: BrowserNativeReaderTarget
    private var searchGeneration = UUID()
    private var overlay: NSView?
    private var timeout: Task<Void, Never>?
    private var closing: NSObjectProtocol?
    private var presentationObservation: NSObjectProtocol?
    private var observation: UUID?
    private var modelObservation: AnyCancellable?
    private var originallyHidden: Bool?
    var onDismiss: (@MainActor () -> Void)?
    var isCurrent: Bool { state != .closed && target.isCurrent() }

    init(target: BrowserNativeReaderTarget) {
        self.target = target
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        reader = WKWebView(frame: .zero, configuration: configuration)
        reader.allowsBackForwardNavigationGestures = false; reader.allowsLinkPreview = false
        super.init(); reader.navigationDelegate = self; reader.uiDelegate = self
    }
    deinit {
        timeout?.cancel()
        if let closing { NotificationCenter.default.removeObserver(closing) }
        if let presentationObservation { NotificationCenter.default.removeObserver(presentationObservation) }
    }
    func start() {
        guard isCurrent, target.canDispatch(), let view = target.view, let parent = view.superview,
              let window = target.window else { dismiss(); return }
        let overlay = NSHostingView(rootView: ReaderPresentation(session: self))
        overlay.identifier = NSUserInterfaceItemIdentifier("AlcoveNativeReader")
        overlay.appearance = theme.controlAppearance
        overlay.frame = view.frame; overlay.autoresizingMask = [.width, .height]
        self.overlay = overlay; originallyHidden = view.isHidden
        parent.addSubview(overlay, positioned: .above, relativeTo: view)
        view.isHidden = true; view.setAccessibilityHidden(true)
        if window.isKeyWindow { window.makeFirstResponder(nil) }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        presentationObservation = NotificationCenter.default.addObserver(forName: NativePageHost.permissionPresentationChanged,
            object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.reconcile() }
                }
            }
        observation = target.source?.observe { [weak self] _, _ in self?.reconcile() }
        modelObservation = target.store?.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.reconcile() }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.isCurrent, self.state == .loading else { return }
            self.fail(.failed)
        }
        let accepted = target.backend.extractReaderArticle(expectedDocument: target.document,
            expectedContext: target.binding.context, validating: target.canDispatch) { [weak self] result in
                guard let self, self.isCurrent, self.state == .loading else { return }
                switch result {
                case .failure(let error): self.fail(error)
                case .success(let article):
                    guard self.loadState.beginDocument() else { return }
                    self.reader.loadHTMLString(ReaderDocument.html(title: article.title, byline: article.byline,
                        site: article.site, direction: article.direction, content: article.html), baseURL: nil)
                }
            }
        if !accepted { fail(.failed) }
    }
    private func reconcile() {
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.reconcile() }; return
        }
        guard isCurrent, let view = target.view, let parent = view.superview,
              let overlay, overlay.superview === parent else { dismiss(); return }
        if let host = parent as? NativePageHost, !host.permitsNativeHandoff(view, binding: target.binding) { dismiss(); return }
        let frame = view.frame
        guard target.isCurrent(), self.overlay === overlay, view.superview === parent else { dismiss(); return }
        if overlay.frame != frame { overlay.frame = frame }
        if !target.isCurrent() { dismiss() }
    }
    private func fail(_ error: ReaderFailure) {
        guard isCurrent else { dismiss(); return }
        timeout?.cancel(); timeout = nil
        _ = loadState.fail(error.message); reader.stopLoading()
    }
    func dismiss(restoringFocus: Bool = false) {
        guard state != .closed else { return }
        appearanceVisible = false
        let restore = target.isCurrent()
        loadState.close(); dismissFind(); timeout?.cancel(); timeout = nil
        modelObservation = nil
        if let observation { target.source?.removeObserver(observation); self.observation = nil }
        if let presentationObservation { NotificationCenter.default.removeObserver(presentationObservation); self.presentationObservation = nil }
        if let closing { NotificationCenter.default.removeObserver(closing); self.closing = nil }
        overlay?.removeFromSuperview(); overlay = nil
        if let view = target.view, let originallyHidden { view.isHidden = originallyHidden; view.setAccessibilityHidden(false) }
        reader.stopLoading(); reader.navigationDelegate = nil; reader.uiDelegate = nil
        reader.loadHTMLString("", baseURL: nil)
        let dismissed = onDismiss; onDismiss = nil; dismissed?()
        if restoringFocus, restore, let view = target.view, let window = target.window,
           window.isKeyWindow, window.attachedSheet == nil, view.window === window { window.makeFirstResponder(view) }
    }
    func requestFind() {
        guard isCurrent, state == .ready else { return }
        appearanceVisible = false
        searchVisible = true
        searchFocusRequest += 1
    }
    func dismissFind() { searchVisible = false; searchGeneration = UUID(); searchResult = nil }
    func find(backwards: Bool = false) {
        guard isCurrent, state == .ready, searchVisible, !searchText.isEmpty else { searchResult = nil; return }
        let generation = UUID(); searchGeneration = generation
        let configuration = WKFindConfiguration(); configuration.wraps = true; configuration.backwards = backwards
        reader.find(searchText, configuration: configuration) { [weak self] result in
            guard let self, self.isCurrent, self.state == .ready, self.searchVisible, self.searchGeneration == generation else { return }
            self.searchResult = result.matchFound
        }
    }
    private func updateStyle() {
        guard isCurrent, state == .ready else { return }
        let script: String
        do { script = try ReaderResources.styleScript() } catch { fail(.resources); return }
        let palette = theme.colors
        reader.callAsyncJavaScript(script, arguments: ["paper": palette.0, "ink": palette.1, "muted": palette.2, "link": palette.3,
            "size": min(30, max(14, textSize)), "width": min(960, max(480, lineWidth)),
            "font": sansSerif ? "-apple-system, BlinkMacSystemFont, sans-serif" : "Georgia, Charter, serif"], in: nil, in: .defaultClient) { _ in }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrent, state == .loading, webView === reader, loadState.finishDocument() else { return }
        timeout?.cancel(); timeout = nil; updateStyle()
        if let window = target.window, window.isKeyWindow, window.attachedSheet == nil,
           reader.window === window, target.canInteract() { window.makeFirstResponder(reader) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(.failed) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(.failed) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(.failed) }
    private func openLink(_ destination: URL, newPage: Bool) {
        guard isCurrent, state == .ready, ["http", "https"].contains(destination.scheme?.lowercased() ?? ""),
              destination.host?.isEmpty == false, destination.user == nil, destination.password == nil else { return }
        dismiss(restoringFocus: true)
        guard target.canInteract() else { return }
        if newPage { _ = target.store?.newTab(url: destination) }
        else { _ = target.source?.loadPageURL(target.binding, url: destination, userInitiated: true, onlyIfInitial: false, validating: target.canInteract) }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let destination = action.request.url { openLink(destination, newPage: true) }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated {
            decisionHandler(.cancel)
            if let destination = action.request.url { openLink(destination, newPage: action.targetFrame == nil || action.modifierFlags.contains(.command) || action.buttonNumber == 2) }
        } else { decisionHandler(loadState.isLoadingDocument && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel) }
    }
}
