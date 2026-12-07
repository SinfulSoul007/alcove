#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

#if compiler(>=6.0)
extension ArdiaCoreTab: @retroactive EnginePageObject {}
#else
extension ArdiaCoreTab: EnginePageObject {}
#endif
extension ArdiaCoreTab {
    public typealias Profile = ArdiaCoreProfile
    @MainActor public var enginePageProfile: ArdiaCoreProfile? { profile }
    @MainActor public var enginePageIsClosed: Bool { closed }
}

enum ChromiumNativeTabChange {
    case inserted(ArdiaCoreTab, opener: ArdiaCoreTab?, disposition: String, hostPrepared: Bool)
    case activated(ArdiaCoreTab)
    case removed(ArdiaCoreTab)
}

/// Owns Chrome's native window; never replaces its NSWindow delegate or close
/// implementation. The pinned engine invokes its UI delegate on the main thread.
@MainActor final class ChromiumWindowSurface: NSObject, EngineWindowSurface, @preconcurrency ArdiaCoreWindowDelegate {
    typealias Profile = ArdiaCoreProfile
    typealias Page = ArdiaCoreTab
    let owner: ArdiaCoreWindow
    let nativeWindow: NSWindow
    private weak var engine: ArdiaCoreEngine?
    private weak var authority: (any EngineWindowAuthority)?
    private var closeObserver: (any NSObjectProtocol)?
    private(set) var isClosed = false
    var eventHandler: (@MainActor (EngineWindowEvent<ArdiaCoreTab>) -> Void)?
    var confirmDownloadClose: (@MainActor (Int, @escaping @MainActor (Bool) -> Void) -> Void)?
    var shouldClose: (@MainActor (NSWindow) -> Bool)?
    var didChangeNativeState: (@MainActor () -> Void)?
    var nativeTabChanged: (@MainActor (ChromiumNativeTabChange) -> Void)?
    var developerToolsChanged:(@MainActor(ArdiaCoreTab)->Void)?
    var autofillPromptReceived:(@MainActor([String:Any],ArdiaCoreTab)->Void)?
    private(set) var lastActivatedTab: ArdiaCoreTab?
    private(set) var requestedShowActive: Bool?
    private var hostBlankDepth = 0
    func consumeShowRequest() -> Bool? {
        let requested = requestedShowActive; requestedShowActive = nil; return requested
    }

    init(engine: ArdiaCoreEngine, authority: any EngineWindowAuthority, contentRect: NSRect) throws {
        guard authority.engineIsReady, authority.engineIsAlive, ArdiaCoreEngine.shared === engine else { throw EngineWindowError.unavailable }
        self.engine = engine; self.authority = authority
        owner = ArdiaCoreWindow(contentRect: contentRect); nativeWindow = owner.window
        super.init()
        owner.delegate = self
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nativeWindow, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                self.isClosed = true; self.eventHandler?(.closed); self.didChangeNativeState?()
            }
        }
    }
    deinit { if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) } }
    var isAvailable: Bool {
        guard !isClosed, authority?.engineIsAlive == true, let engine else { return false }
        return ArdiaCoreEngine.shared === engine
    }
    var activeProfile: ArdiaCoreProfile? { isAvailable ? owner.activeProfile : nil }
    func pages(for profile: ArdiaCoreProfile) -> [ArdiaCoreTab] {
        guard isAvailable, !profile.destroyed else { return [] }
        return owner.tabs(for: profile)
    }
    func createBlank(profile: ArdiaCoreProfile, foreground: Bool) -> ArdiaCoreTab? {
        guard isAvailable, authority?.engineIsReady == true, !profile.destroyed else { return nil }
        // The engine's empty URL creates a made-ahead about:blank tab. URL
        // navigation stays behind the separate security/fullscreen migration.
        hostBlankDepth += 1
        defer { hostBlankDepth -= 1 }
        return owner.openTab("", profile: profile, foreground: foreground)
    }
    private func owns(_ page: ArdiaCoreTab) -> Bool {
        guard isAvailable, !page.closed, let profile = page.enginePageProfile, !profile.destroyed else { return false }
        return owner.tabs(for: profile).contains(where: { $0 === page })
    }
    func activate(_ page: ArdiaCoreTab) {
        guard owns(page), let profile = page.enginePageProfile else { return }
        owner.activeProfile = profile; owner.activate(page)
    }
    func close(_ page: ArdiaCoreTab) { if owns(page) { page.close() } }
    func requestClose() { if isAvailable { owner.close() } }
    private func adoptionResult(_ result: ArdiaCoreAdoption) -> EnginePageAdoption {
        switch result { case .adopted: return .adopted; case .busy: return .busy; case .refused: return .refused; @unknown default: return .refused }
    }
    func canAdopt(_ page: ArdiaCoreTab) -> EnginePageAdoption {
        guard !EngineNativeEvents.isDelivering, isAvailable, authority?.engineIsReady == true else { return .refused }
        return adoptionResult(owner.canAdoptTab(page))
    }
    func adopt(_ page: ArdiaCoreTab) -> EnginePageAdoption {
        guard !EngineNativeEvents.isDelivering, isAvailable, authority?.engineIsReady == true else { return .refused }
        return adoptionResult(owner.adoptTab(page))
    }

    func window(_ window: ArdiaCoreWindow, didInsert tab: ArdiaCoreTab, opener: ArdiaCoreTab?, disposition: String) {
        guard window === owner, isAvailable else { return }
        eventHandler?(.inserted(tab, opener: opener))
        EngineNativeEvents.perform {
            nativeTabChanged?(.inserted(tab, opener: opener, disposition: disposition, hostPrepared: hostBlankDepth > 0))
        }
        didChangeNativeState?()
    }
    func window(_ window: ArdiaCoreWindow, didRemove tab: ArdiaCoreTab) {
        guard window === owner, !isClosed else { return }
        EngineNativeEvents.perform { nativeTabChanged?(.removed(tab)) }
        eventHandler?(.removed(tab))
        if lastActivatedTab === tab { lastActivatedTab = nil }
        didChangeNativeState?()
    }
    func window(_ window: ArdiaCoreWindow, didActivate tab: ArdiaCoreTab) {
        guard window === owner, isAvailable else { return }
        // This callback is per profile Browser. The shared session compares
        // activeProfile before treating it as physical window activation.
        lastActivatedTab = tab
        eventHandler?(.activated(tab))
        EngineNativeEvents.perform { nativeTabChanged?(.activated(tab)) }
        didChangeNativeState?()
    }
    func window(_ window:ArdiaCoreWindow,autofillPrompt prompt:[String:Any],for tab:ArdiaCoreTab) {
        guard window === owner,!isClosed else{return}
        EngineNativeEvents.perform { autofillPromptReceived?(prompt,tab) }
    }
    func window(_ window:ArdiaCoreWindow,devToolsDidChangeFor tab:ArdiaCoreTab,view:NSView?) {
        guard window === owner,!isClosed else{return}
        // The source captures its own record identity without native queries.
        // Resolution and view/layout getters run after the engine callback.
        EngineNativeEvents.perform { developerToolsChanged?(tab) }
    }
    func window(_ window: ArdiaCoreWindow, showRequestedActive active: Bool) {
        guard window === owner, !isClosed else { return }
        requestedShowActive = active; didChangeNativeState?()
    }
    func windowShouldClose(_ window: ArdiaCoreWindow) -> Bool {
        guard window === owner, isAvailable else { return false }
        return EngineNativeEvents.perform {
            guard shouldClose?(nativeWindow) != false, isAvailable else { return false }
            eventHandler?(.closeRequested)
            return isAvailable
        }
    }
    func windowDidCancelClose(_ window: ArdiaCoreWindow) {
        guard window === owner, isAvailable else { return }
        eventHandler?(.closeCancelled)
        didChangeNativeState?()
    }
    func windowCanTakeTabs(_ window: ArdiaCoreWindow) {
        guard window === owner, isAvailable else { return }
        eventHandler?(.nativeOwnershipChanged)
    }
    func window(_ window: ArdiaCoreWindow, confirmCloseWithDownloads count: Int32, completion: @escaping (Bool) -> Void) {
        guard window === owner, isAvailable else { return }
        var answered = false
        let answer: @MainActor (Bool) -> Void = { [weak self] accepted in
            guard !answered, self?.isAvailable == true else { return }
            answered = true; completion(accepted)
        }
        EngineNativeEvents.perform {
            if let confirmDownloadClose { confirmDownloadClose(Int(count), answer) }
            else { answer(false) }
        }
    }
}

/// Typed native integration for the existing Alcove page-backend boundary.
/// Consumer startup and view mounting are separate, unqualified gates.
@MainActor final class ChromiumWindowRuntime {
    typealias Session = EngineWindowSession<ChromiumProfileProvider, ChromiumWindowSurface>
    let session: Session
    init(_ session: Session) { self.session = session }
    static func create(initialBinding: EngineWindowBinding, pool: EngineProfilePool<ChromiumProfileProvider>,
                       engine: ArdiaCoreEngine, authority: any EngineWindowAuthority, contentRect: NSRect) async throws -> ChromiumWindowRuntime {
        let session = try await Session.create(initialBinding: initialBinding, pool: pool) {
            try ChromiumWindowSurface(engine: engine, authority: authority, contentRect: contentRect)
        }
        return ChromiumWindowRuntime(session)
    }
    var window: NSWindow { session.surface.nativeWindow }
    var hostView: NSView? { session.surface.isAvailable ? session.surface.owner.hostView : nil }
    func pageBackend(for page: ArdiaCoreTab) -> ChromiumPageBackend? {
        guard let context = session.context(for: page), let profile = page.enginePageProfile else { return nil }
        return ChromiumPageBackend(tab: page, profile: profile, owner: session.surface.owner,
                                   authority: session, profileID: context.profileID)
    }
}
#endif
