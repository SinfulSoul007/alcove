#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// The owning Chromium runtime creates and retains the tab, profile and window.
/// This adapter grants no authority after their engine ownership changes.
@MainActor final class ChromiumPageBackend: BrowserPageBackend {
    private weak var tab: ArdiaCoreTab?
    private weak var profile: ArdiaCoreProfile?
    private weak var owner: ArdiaCoreWindow?
    private let context: PageContext
    private weak var authority: (any PageBackendOwner)?
    let engine = BrowserPageEngine.chromium
    private let findSession = PageFindSession()
    private var pdfRequestID: UUID?
    private var findNeedsReset = true
    private(set) var tabAudioState: (audible: Bool, muted: Bool)?
    private(set) var tabAudioNeedsRefresh = true
    private var tabAudioRevision: UInt64 = 0
    /// Source record and application epoch only; this closure performs no SDK reads.
    var tabAudioAuthorityVersion: (@MainActor () -> UInt64?)?

    init?(tab: ArdiaCoreTab, profile: ArdiaCoreProfile, owner: ArdiaCoreWindow,
          authority: any PageBackendOwner, profileID: UUID) {
        self.tab = tab; self.profile = profile; self.owner = owner
        self.authority = authority
        context = PageContext(ownerID: authority.pageBackendOwnerID, profileID: profileID,
                              pageID: ObjectIdentifier(tab), isPrivate: profile.offTheRecord)
        guard ownedTab() != nil else { return nil }
    }
    private func permits(_ authority:any PageBackendOwner,presentation:Bool) -> Bool {
        if presentation, let presenter = authority as? any PagePresentationOwner { return presenter.isPageContextPresentable(context) }
        return authority.isPageContextAvailable(context)
    }
    private func ownedTab(presentation:Bool = false) -> ArdiaCoreTab? {
        guard let authority, authority.pageBackendOwnerID == context.ownerID, permits(authority,presentation:presentation),
              let tab, let profile, let owner,
              !tab.closed, !profile.destroyed, tab.profile === profile,
              profile.offTheRecord == context.isPrivate, ObjectIdentifier(tab) == context.pageID,
              owner.tabs(for: profile).contains(where: { $0 === tab }), permits(authority,presentation:presentation) else { return nil }
        return tab
    }
    var nativeView: NSView? { ownedTab(presentation:true)?.view }
    var navigationSnapshot: PageNavigationSnapshot? {
        guard let tab = ownedTab() else { return nil }
        return PageNavigationSnapshot(context: context,
            state: PageNavigationState(canGoBack: tab.canGoBack, canGoForward: tab.canGoForward, isLoading: tab.loading))
    }
    @discardableResult func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        guard expectedContext == context, let tab = ownedTab() else { return false }
        switch operation {
        case .back: guard tab.canGoBack else { return false }; tab.goBack()
        case .forward: guard tab.canGoForward else { return false }; tab.goForward()
        case .reload: tab.reload()
        case .stop: tab.stop()
        case .reloadIgnoringCache: tab.reloadIgnoringCache()
        }
        return true
    }
    var findDocumentID: UUID? {
        let document = findSession.documentID
        guard !EngineNativeEvents.isDelivering, ownedTab() != nil, findSession.documentID == document else { return nil }
        return document
    }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        find(query, backwards: backwards, expectedDocument: expectedDocument, expectedContext: expectedContext,
             validating: { true }, completion: completion)
    }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 validating: @MainActor () -> Bool,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        guard !query.isEmpty, expectedContext == context, !EngineNativeEvents.isDelivering,
              let tab = ownedTab(), findSession.documentID == expectedDocument, validating() else { return false }
        if findNeedsReset {
            findNeedsReset = false; tab.stopFinding()
            guard findSession.documentID == expectedDocument, ownedTab() === tab, validating() else { return false }
        }
        guard findSession.begin(expectedDocument: expectedDocument, completion: completion) else { return false }
        tab.find(query, forward: !backwards)
        return true
    }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext) -> Bool {
        stopFinding(expectedDocument: expectedDocument, expectedContext: expectedContext, validating: { true })
    }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext,
                                        validating: @MainActor () -> Bool) -> Bool {
        guard expectedContext == context, !EngineNativeEvents.isDelivering,
              let tab = ownedTab(), findSession.documentID == expectedDocument, validating() else { return false }
        findSession.stop(); findNeedsReset = false
        tab.stopFinding()
        return true
    }
    /// No engine reads here: capture the callback's current host request before
    /// deferral. Chromium's FindTabHelper already filters old query sessions.
    func captureFindResult(count: Int, active: Int, final: Bool) -> (@MainActor () -> Void)? {
        guard let delivery = findSession.capture(count: count, active: active, final: final) else { return nil }
        return { [weak self] in
            guard let self, !EngineNativeEvents.isDelivering, self.ownedTab() != nil else { return }
            delivery()
        }
    }
    func invalidateFindDocument(clearHighlights: Bool = false) {
        let wasSearching = findSession.isSearching
        findSession.replaceDocument(); findNeedsReset = true
        guard clearHighlights, wasSearching else { return }
        let document = findSession.documentID
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.findSession.documentID == document, self.findNeedsReset,
                  !self.findSession.isSearching, let tab = self.ownedTab(),
                  self.findSession.documentID == document, self.findNeedsReset, !self.findSession.isSearching else { return }
            self.findNeedsReset = false; tab.stopFinding()
        }
    }
    var outputDocumentID: UUID? { EngineNativeEvents.isDelivering ? nil : findSession.documentID }
    @discardableResult func exportPDF(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == context,
              let target = ownedTab(presentation: true), findSession.documentID == expectedDocument else { return false }
        let committed = target.committedDocumentCount
        let physicalPage = ObjectIdentifier(target)
        guard !target.loading, let url = URL(string: target.url),
              ["http", "https", "file"].contains(url.scheme?.lowercased() ?? ""),
              findSession.documentID == expectedDocument, validating() else { return false }
        let request = UUID(); pdfRequestID = request
        target.devToolsCall("Page.printToPDF", params: ["printBackground": true, "preferCSSPageSize": true,
            "displayHeaderFooter": false, "transferMode": "ReturnAsBase64"], timeout: 25) { [weak self] result, error in
            MainActor.assumeIsolated {
                EngineNativeEvents.scheduleAfterDelivery {
                    guard let self, self.pdfRequestID == request else { return }
                    guard self.findSession.documentID == expectedDocument,
                          let current = self.ownedTab(presentation: true), ObjectIdentifier(current) == physicalPage,
                          current.committedDocumentCount == committed, !current.loading,
                          self.findSession.documentID == expectedDocument, validating(),
                          self.pdfRequestID == request else {
                        if self.pdfRequestID == request { self.pdfRequestID = nil }; return
                    }
                    self.pdfRequestID = nil
                    completion(PagePDFDocument.decode(result as? [String: Any], error: error))
                }
            }
        }
        return true
    }

@discardableResult func capturePagePNG(expectedDocument: UUID, expectedContext: PageContext,
    validating: @escaping @MainActor () -> Bool,
    completion: @escaping @MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void) -> Bool {
    guard !EngineNativeEvents.isDelivering, expectedContext == context,
          let tab = ownedTab(presentation: true), findSession.documentID == expectedDocument else { return false }
    let document = tab.committedDocumentCount
    let physicalPage = ObjectIdentifier(tab)
    guard !tab.loading, let url = URL(string: tab.url), BrowserPageCaptureURLPolicy.permitsCommitted(url),
          findSession.documentID == expectedDocument, validating() else { return false }
    // Fixed viewport-only screenshot of this exact WebContents. No screen or
    // window capture, emulation, full-page expansion, or caller-supplied CDP.
    tab.devToolsCall("Page.captureScreenshot", params: ["format": "png", "fromSurface": true,
        "captureBeyondViewport": false], timeout: 12) { [weak self] result, error in
        MainActor.assumeIsolated {
            EngineNativeEvents.scheduleAfterDelivery {
                guard let self, self.findSession.documentID == expectedDocument,
                      let current = self.ownedTab(presentation: true), ObjectIdentifier(current) == physicalPage,
                      current.committedDocumentCount == document, !current.loading,
                      self.findSession.documentID == expectedDocument, validating() else { return }
                completion(error == nil ? BrowserPageCapturePayload.decode(result) : .failure(.failed))
            }
        }
    }
    return true
}

    var readerDocumentID: UUID? { findDocumentID }
    @discardableResult func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext,
        validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool {
        let script: String
        do { script = try ReaderResources.extractionScript() }
        catch { return false }
        guard !EngineNativeEvents.isDelivering, expectedContext == context,
              let tab = ownedTab(presentation: true), findSession.documentID == expectedDocument else { return false }
        let document = tab.committedDocumentCount
        guard !tab.loading, let parts = URLComponents(string: tab.url),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty == false, findSession.documentID == expectedDocument,
              validating() else { return false }
        // Pinned SDK Evaluate wraps code in function(post), in the main world.
        // An ordinary JS return never delivers its result. Native grammar
        // validation below is required even though Extract.js sanitizes too.
        tab.evaluate("post((()=>{\n" + script + "\n})());") { [weak self] json in
            MainActor.assumeIsolated {
                EngineNativeEvents.scheduleAfterDelivery {
                    guard let self, self.findSession.documentID == expectedDocument,
                          let tab = self.ownedTab(presentation: true),
                          tab.committedDocumentCount == document,
                          self.findSession.documentID == expectedDocument else { return }
                    completion(ReaderArticle.decode(json))
                }
            }
        }
        return true
    }
    var canShowCastDialog:Bool {
        !EngineNativeEvents.isDelivering && ownedTab(presentation:true) != nil
    }
    @discardableResult func showCastDialog(expectedContext:PageContext,validating:@MainActor()->Bool)->Bool {
        guard !EngineNativeEvents.isDelivering,expectedContext==context,
              let tab=ownedTab(presentation:true),validating() else{return false}
        return tab.showCastDialog()
    }
    var canShowDeveloperTools:Bool {
        !EngineNativeEvents.isDelivering && ownedTab(presentation:true) != nil
    }
    @discardableResult func performDeveloperTools(_ command:BrowserDeveloperToolsCommand,expectedContext:PageContext,
                                                   validating:@MainActor()->Bool)->Bool {
        guard !EngineNativeEvents.isDelivering,expectedContext==context,
              let tab=ownedTab(presentation:true),validating() else{return false}
        // Only fixed public UI selectors. Never a generic CDP/script command.
        switch command {
        case .show:tab.showDevTools()
        case .console:tab.showDevToolsPanel("console")
        case .close:tab.closeDevTools()
        }
        return true
    }
    var canPrintPage: Bool {
        !EngineNativeEvents.isDelivering && ownedTab(presentation: true) != nil
    }
    @discardableResult func printPage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == context,
              let tab = ownedTab(presentation: true), validating() else { return false }
        // Pinned Chromium IDC_PRINT. The public exact-tab selector performs
        // native print policy/dialog checks; no SDK read follows the model fence.
        return tab.executeChromeCommand(35003)
    }
    var canSavePage: Bool {
        !EngineNativeEvents.isDelivering && ownedTab(presentation: true) != nil
    }
    @discardableResult func savePage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == context,
              let tab = ownedTab(presentation: true), validating() else { return false }
        // Pinned Chromium IDC_SAVE_PAGE. The public exact-tab selector performs
        // native save policy/dialog checks; no SDK read follows the model fence.
        return tab.executeChromeCommand(35004)
    }
    func markTabAudioChanged() { tabAudioRevision &+= 1; tabAudioNeedsRefresh = true }
    func refreshTabAudioState() {
        let revision = tabAudioRevision
        guard !EngineNativeEvents.isDelivering, let epoch = tabAudioAuthorityVersion?(),
              let tab = ownedTab() else { tabAudioState = nil; return }
        let audible = tab.audible, muted = tab.muted
        guard tabAudioAuthorityVersion?() == epoch, tabAudioRevision == revision else { tabAudioState = nil; return }
        tabAudioState = (audible, muted); tabAudioNeedsRefresh = false
    }
    @discardableResult func setTabMuted(_ muted: Bool, expectedContext: PageContext,
                                       validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == context,
              let epoch = tabAudioAuthorityVersion?(), let tab = ownedTab(),
              tabAudioAuthorityVersion?() == epoch, validating() else { return false }
        // No SDK query follows the exact source/lifecycle and caller model fences.
        tab.muted = muted
        return true
    }
    var zoomFactor: Double? {
        guard let tab = ownedTab() else { return nil }
        let factor = tab.zoomFactor
        return factor.isFinite && factor > 0 ? factor : nil
    }
    @discardableResult func setZoomFactor(_ factor: Double, expectedContext: PageContext) -> Bool {
        guard expectedContext == context, factor.isFinite, factor > 0, let tab = ownedTab() else { return false }
        tab.zoomFactor = factor
        return true
    }
}
#endif
