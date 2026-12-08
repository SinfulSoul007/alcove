import AppKit
import BrowserCore

enum BrowserPageEngine: Equatable { case webKit, chromium }

/// The native URL bridge does not dispatch files, scripts or external protocols.
/// Extension destinations still pass through Chromium's extension policy.
enum BrowserNativeURLPolicy {
    static func permits(_ url: URL) -> Bool {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let scheme = parts.scheme?.lowercased(),let host = parts.host,!host.isEmpty else { return false }
        if scheme == "http" || scheme == "https" { return true }
        return scheme == "chrome-extension" && parts.user == nil && parts.password == nil && parts.port == nil &&
            host.utf8.count == 32 && host.utf8.allSatisfy { (97...112).contains($0) }
    }
}

@MainActor protocol BrowserPageBackend: PageNavigationBackend {
    var engine: BrowserPageEngine { get }
    /// Cached native tab state; querying this must not read engine audio getters.
    var tabAudioState: (audible: Bool, muted: Bool)? { get }
    @discardableResult func setTabMuted(_ muted: Bool, expectedContext: PageContext,
                                       validating: @MainActor () -> Bool) -> Bool
    /// Host ownership/readiness only; native policy is checked when Print runs.
    var canPrintPage: Bool { get }
    @discardableResult func printPage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool
    /// Host ownership/readiness only; native save policy is checked on dispatch.
    var canSavePage: Bool { get }
    @discardableResult func savePage(expectedContext: PageContext,
                                     validating: @MainActor () -> Bool) -> Bool
    /// Exact native document, separate from the Reader presentation document.
    var readerDocumentID: UUID? { get }
    @discardableResult func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext,
        validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool
    /// Cached physical document identity shared by native PDF and PNG output.
    var outputDocumentID: UUID? { get }
    @discardableResult func exportPDF(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void) -> Bool
    @discardableResult func capturePagePNG(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void) -> Bool
    var canShowCastDialog:Bool { get }
    @discardableResult func showCastDialog(expectedContext:PageContext,validating:@MainActor()->Bool)->Bool
    var canShowDeveloperTools:Bool { get }
    @discardableResult func performDeveloperTools(_ command:BrowserDeveloperToolsCommand,expectedContext:PageContext,
                                                   validating:@MainActor()->Bool)->Bool
    var nativeView: NSView? { get }
    /// Exact physical document identity; nil when native Find is unavailable.
    var findDocumentID: UUID? { get }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext) -> Bool
    /// The bound wrapper supplies the final model-only fence after SDK queries.
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 validating: @MainActor () -> Bool,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext,
                                        validating: @MainActor () -> Bool) -> Bool
    /// A positive scale factor, with 1 representing actual size; nil when unsupported.
    var zoomFactor: Double? { get }
    @discardableResult func setZoomFactor(_ factor: Double, expectedContext: PageContext) -> Bool
}

extension BrowserPageBackend {
    var canShowCastDialog:Bool { false }
    @discardableResult func showCastDialog(expectedContext:PageContext,validating:@MainActor()->Bool)->Bool { false }
    var canShowDeveloperTools:Bool { false }
    @discardableResult func performDeveloperTools(_ command:BrowserDeveloperToolsCommand,expectedContext:PageContext,
                                                   validating:@MainActor()->Bool)->Bool { false }
    var outputDocumentID: UUID? { nil }
    @discardableResult func exportPDF(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void) -> Bool { false }
    @discardableResult func capturePagePNG(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void) -> Bool { false }
    var readerDocumentID: UUID? { nil }
    @discardableResult func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext,
        validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool { false }
    var canPrintPage: Bool { false }
    @discardableResult func printPage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool { false }
    var canSavePage: Bool { false }
    @discardableResult func savePage(expectedContext: PageContext,
                                     validating: @MainActor () -> Bool) -> Bool { false }
    var tabAudioState: (audible: Bool, muted: Bool)? { nil }
    @discardableResult func setTabMuted(_ muted: Bool, expectedContext: PageContext,
                                       validating: @MainActor () -> Bool) -> Bool { false }
    var findDocumentID: UUID? { nil }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool { false }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext) -> Bool { false }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 validating: @MainActor () -> Bool,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        guard validating() else { return false }
        return find(query, backwards: backwards, expectedDocument: expectedDocument, expectedContext: expectedContext, completion: completion)
    }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext,
                                        validating: @MainActor () -> Bool) -> Bool {
        guard validating() else { return false }
        return stopFinding(expectedDocument: expectedDocument, expectedContext: expectedContext)
    }
    var zoomFactor: Double? { nil }
    @discardableResult func setZoomFactor(_ factor: Double, expectedContext: PageContext) -> Bool { false }
    @discardableResult func navigate(_ command: PageNavigationCommand) -> Bool {
        PageNavigation.perform(command, on: self)
    }
}

struct BrowserPageMetadata {
    var title: String
    var committedURL: String?
    var favicon: NSImage?
    var progress: Double
}
struct BrowserPageHistoryVisit {
    let url: String
    let title: String
    let documentGeneration: UInt64
}
struct BrowserBoundPage {
    let binding: StoredPageBinding
    let backend: any BrowserPageBackend
    let metadata: BrowserPageMetadata
}
enum BrowserPageLocation: Equatable {
    case unprepared, prepared(StoredPageBinding), unavailable
}
struct BrowserBoundPagePresentation {
    let binding: StoredPageBinding
    let view: NSView
    let window: NSWindow?
    let initialParent: NSView?
    let developerTools:BrowserNativeDeveloperToolsPresentation?
    init(binding:StoredPageBinding,view:NSView,window:NSWindow? = nil,initialParent:NSView? = nil,
         developerTools:BrowserNativeDeveloperToolsPresentation? = nil) {
        self.binding = binding; self.view = view; self.window = window; self.initialParent = initialParent
        self.developerTools=developerTools
    }
}
struct BrowserPageFields: OptionSet, Sendable {
    let rawValue: UInt8
    static let title = Self(rawValue: 1 << 0)
    static let address = Self(rawValue: 1 << 1)
    static let favicon = Self(rawValue: 1 << 2)
    static let state = Self(rawValue: 1 << 3)
    /// Requery presentation only; carries no metadata or command authority.
    static let presentation = Self(rawValue: 1 << 4)
    /// An observed document commit, separate from metadata readback or refresh.
    static let historyVisit = Self(rawValue: 1 << 5)
}
@MainActor protocol BrowserPageSource: AnyObject {
    var engine: BrowserPageEngine { get }
    var isPrivate: Bool { get }
    /// Pure monotonic stamp; advance synchronously when display scope, binding,
    /// native view or owning window changes. No native queries in this getter.
    var presentationVersion: UInt64 { get }
    func hasOwner(_ ownerID: UUID) -> Bool
    /// Cached identity only; this must perform no native queries.
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation
    /// Cached exact-binding document epoch. No engine or Find getters here.
    func documentGeneration(for binding: StoredPageBinding) -> UInt64?
    /// Take the visit once, only during delivery to its owning stored page.
    func takeHistoryVisit(for binding: StoredPageBinding) -> BrowserPageHistoryVisit?
    func canTransferPage(_ binding: StoredPageBinding, to ownerID: UUID) -> Bool
    func transferPage(_ binding: StoredPageBinding, to ownerID: UUID) throws -> StoredPageBinding
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage?
    func isCurrent(_ binding: StoredPageBinding) -> Bool
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPagePresentation?
    func isPresentable(_ binding:StoredPageBinding) -> Bool
    func observe(_ callback: @escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID
    func removeObserver(_ token: UUID)
    func refresh()
    func preparePage(tabID:UUID,profileID:UUID,ownerID:UUID) throws -> StoredPageBinding
    func prepareBlankPage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding
    /// Validate the caller's model after native ownership queries and immediately
    /// before loading. A repeated initial request succeeds without reloading.
    func loadPageURL(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,onlyIfInitial:Bool,
                     validating:@MainActor () -> Bool) -> Bool
    func restoreChromiumProfileControl(_ binding: StoredPageBinding, destination: ChromiumProfileControlRestore,
                                       validating: @MainActor () -> Bool) -> Bool
    /// Separate explicit native file-choice route; generic URL loads stay web-only.
    func loadUserSelectedLocalFile(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,
                                  validating:@MainActor () -> Bool) -> Bool
    func selectPage(_ binding:StoredPageBinding) -> Bool
    func retirePage(tabID:UUID,profileID:UUID,ownerID:UUID,
                    completion:@escaping @MainActor (PageRetirementResult) -> Void) -> Bool
}
extension BrowserPageSource {
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation { .unavailable }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? { nil }
    func takeHistoryVisit(for binding: StoredPageBinding) -> BrowserPageHistoryVisit? { nil }
    func canTransferPage(_ binding: StoredPageBinding, to ownerID: UUID) -> Bool { false }
    func transferPage(_ binding: StoredPageBinding, to ownerID: UUID) throws -> StoredPageBinding { throw StoredPageError.unavailable }
    func preparePage(tabID:UUID,profileID:UUID,ownerID:UUID) throws -> StoredPageBinding { throw StoredPageError.unavailable }
    func prepareBlankPage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        try preparePage(tabID: tabID, profileID: profileID, ownerID: ownerID)
    }
    func loadPageURL(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,onlyIfInitial:Bool,
                     validating:@MainActor () -> Bool) -> Bool { false }
    func restoreChromiumProfileControl(_ binding: StoredPageBinding, destination: ChromiumProfileControlRestore,
                                       validating: @MainActor () -> Bool) -> Bool { false }
    func loadUserSelectedLocalFile(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,
                                  validating:@MainActor () -> Bool) -> Bool { false }
    func selectPage(_ binding:StoredPageBinding) -> Bool { false }
    func retirePage(tabID:UUID,profileID:UUID,ownerID:UUID,
                    completion:@escaping @MainActor (PageRetirementResult) -> Void) -> Bool { false }
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPagePresentation? {
        guard let page = resolve(tabID:tabID,profileID:profileID,ownerID:ownerID), let view = page.backend.nativeView,
              isCurrent(page.binding) else { return nil }
        return BrowserBoundPagePresentation(binding:page.binding,view:view)
    }
    func isPresentable(_ binding:StoredPageBinding) -> Bool { isCurrent(binding) }
}

@MainActor protocol BrowserPageHandoffHost: AnyObject {
    func permitsNativeHandoff(_ view: NSView, binding: StoredPageBinding) -> Bool
}
@MainActor enum BrowserPageHandoff {
    static func permits(_ view: NSView, binding: StoredPageBinding, from window: NSWindow, engineParent: NSView) -> Bool {
        guard view.window == nil || view.window === window else { return false }
        guard let parent = view.superview else { return view.window == nil }
        if parent === engineParent { return view.window === window }
        return view.window === window && (parent as? any BrowserPageHandoffHost)?.permitsNativeHandoff(view, binding: binding) == true
    }
}
