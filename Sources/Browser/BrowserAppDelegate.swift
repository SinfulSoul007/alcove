import AppKit
import SwiftUI
import WebKit
import BrowserCore

struct QuickWindowKey: Hashable { let ownerID: UUID; let pageID: UUID }
enum PageOutputCommand { case printPage, pdf, webArchive }

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    var windows: [NSWindow: BrowserStore] = [:]
    var primaryOwners: [NSWindow: BrowserWindowOwner] = [:]
    var primaryLeases: [NSWindow: UUID] = [:]
    var owners: [UUID: BrowserWindowOwner] = [:]
    var normalOwner: BrowserWindowOwner?
    var temporaryStartupOwners: Set<UUID> = []
    var preparingMetadataOwners: Set<UUID> = []
    var pendingStartupQuickRequests:[UUID:Int] = [:]
    var quickWindows: [QuickWindowKey: QuickBrowseWindowController] = [:]
    let easelCapture = EaselCaptureCoordinator()
    var nativeReaderSessions: [ObjectIdentifier: BrowserNativeReaderSession] = [:]
    let pageOutput: PageOutputCoordinator
    lazy var nativePDFExports = BrowserNativePDFExportController(output: pageOutput)
    lazy var bookmarkExports = BookmarkExportController(output: pageOutput)
    lazy var easelExports = EaselExportController(output: pageOutput)
    let outputTermination: PageOutputTermination
    let updates: UpdateController
    var normalWindow: NSWindow?
    var spacesMenu: NSMenu?
    private(set) var builtMainMenu: NSMenu?, builtWindowsMenu: NSMenu?
    var escapeMonitor: Any?
    var paneFocusMonitor: Any?
    var updateTimer: Timer?
    private var terminating = false
    private var launched = false
    private var terminationGeneration: UInt64 = 0
    private struct HeldPrimaryClose {
        let owner: BrowserWindowOwner
        let store: BrowserStore
        let closePages: Bool
    }
    private var heldPrimaryCloses: [UUID: HeldPrimaryClose] = [:]
    private struct CancelledTermination {
        let closes: [UUID: HeldPrimaryClose]
        let dismiss: () -> Void
    }
    private var cancelledTerminations: [UUID: CancelledTermination] = [:]
    var terminalCleanupComplete = false
    let pageEngine: BrowserPageEngine
    let primaryWindows: (any BrowserPrimaryWindowProviding)?
    let makePrimaryStore: @MainActor (Bool, BrowserPageEngine) -> BrowserStore
    let makeOpenFilePanel: @MainActor () -> NSOpenPanel
    var localFileOpenRequests: [ObjectIdentifier: BrowserLocalFileOpenRequest] = [:]
    var sidebarMarkdownImports: [ObjectIdentifier: SidebarMarkdownRequest] = [:]
    var lastPrimaryWindowError: Error?
    private var fullscreenWindowCloseRequests: [ObjectIdentifier: UUID] = [:]
    override convenience init() { self.init(pageOutput: PageOutputCoordinator()) }
    init(pageOutput: PageOutputCoordinator? = nil, quitPresenter: PageOutputQuitPresenter? = nil,
         primaryWindows: (any BrowserPrimaryWindowProviding)? = nil,
         makeOpenFilePanel: @escaping @MainActor () -> NSOpenPanel = { NSOpenPanel() },
         makeStore: (@MainActor (Bool, BrowserPageEngine) -> BrowserStore)? = nil) {
        let resolvedOutput = pageOutput ?? PageOutputCoordinator()
        self.pageOutput = resolvedOutput
        self.primaryWindows = primaryWindows; pageEngine = primaryWindows?.engine ?? .webKit
        self.makeOpenFilePanel = makeOpenFilePanel
        updates = UpdateController(installedTag: Bundle.main.object(forInfoDictionaryKey: "AlcoveReleaseTag") as? String ?? "unknown", product: pageEngine == .chromium ? .chromiumPreview : .webKit)
        makePrimaryStore = makeStore ?? { BrowserStore(isPrivate: $0, pageEngine: $1) }
        outputTermination = PageOutputTermination(output: resolvedOutput, presenter: quitPresenter ?? PageOutputNative().quitPresenter)
        super.init()
    }
    var activeBrowserWindow: NSWindow? {
        let physical = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow ?? NSApp.mainWindow
        return fullscreenTarget(in: physical)?.window ?? physical
    }
    var activeQuick: QuickBrowseWindowController? { quickWindows.values.first { $0.window === activeBrowserWindow } }
    private func registeredBrowserStore(in window: NSWindow?) -> BrowserStore? {
        guard let window else { return nil }
        if let quick = quickWindows.values.first(where: { $0.window === window }) { return quick.store }
        guard !terminalCleanupComplete, let store = windows[window], !store.isShuttingDown else { return nil }
        if store.pageEngine == .chromium, primaryWindows?.owns(window, store: store) != true { return nil }
        return store
    }
    func fullscreenTarget(in window: NSWindow?) -> (store: BrowserStore, web: WKWebView, window: NSWindow, presentation: WebsiteFullscreen)? {
        guard let window else { return nil }
        var visited = Set<ObjectIdentifier>()
        let stores = Array(windows.values) + quickWindows.values.map(\.store)
        for store in stores where visited.insert(ObjectIdentifier(store)).inserted {
            for web in Array(store.views.values) + store.peekPages.values.map(\.web) {
                guard let presentation = (web as? SplitDropWebView)?.websiteFullscreen,
                      presentation.currentSource === web, presentation.matches(window),
                      let logical = presentation.logicalWindow, registeredBrowserStore(in: logical) === store else { continue }
                return (store, web, logical, presentation)
            }
        }
        return nil
    }
    func browserStore(in window: NSWindow?) -> BrowserStore? {
        registeredBrowserStore(in: window) ?? fullscreenTarget(in: window)?.store
    }
    var activeStore: BrowserStore? { browserStore(in: activeBrowserWindow) }
    var activeWebView: WKWebView? {
        if let target = fullscreenTarget(in: activeBrowserWindow) { return target.web }
        if let quick = activeQuick { return quick.activeWebView }
        guard let store = activeStore else { return nil }
        return store.primaryPeekView ?? store.focusedEaselLivePage(in: activeBrowserWindow) ?? store.currentView
    }
    var activePageBackend: (any BrowserPageBackend)? {
        guard let store = activeStore else { return nil }
        if let web = activeWebView { return store.pageBackend(for: web) }
        return store.pageEngine == .chromium ? store.primaryPageBackend : nil
    }
    func outputTarget(in window: NSWindow?) -> (store: BrowserStore, web: WKWebView, window: NSWindow)? {
        if let target = fullscreenTarget(in: window) { return (target.store, target.web, target.window) }
        guard let window else { return nil }
        let store: BrowserStore, web: WKWebView?
        if let quick = quickWindows.values.first(where: { $0.window === window }) {
            store = quick.store; web = quick.activeWebView
        } else if let primary = windows[window] {
            store = primary; web = primary.primaryPeekView ?? primary.focusedEaselLivePage(in: window) ?? primary.currentView
        } else { return nil }
        guard let web, web.window === window, store.isVisibleWebsite(web) else { return nil }
        return (store, web, window)
    }
    private func deferFullscreenCommand(in window: NSWindow? = nil, documentBound: Bool = false, perform: @escaping @MainActor () -> Void) -> Bool {
        // A source may already be restored while its document-modal sheet owns
        // the key window. Keep browser chrome behind that active native choice.
        if NSApp.keyWindow?.sheetParent != nil || (window ?? activeBrowserWindow)?.attachedSheet != nil { return true }
        guard let target = fullscreenTarget(in: window ?? activeBrowserWindow) else { return false }
        guard target.window.attachedSheet == nil, target.web.window?.attachedSheet == nil,
              let profile = target.store.profileID(for: target.web) else { return true }
        let presentation = target.store.presentationIdentity(for: target.web)
        let document = documentBound ? target.store.documentIdentity(for: target.web) : nil
        target.presentation.exit { [weak self, weak store = target.store, weak web = target.web, weak window = target.window] restored in
            guard restored, let self, let store, let web, let window, NSApp.isActive,
                  window.isVisible, window.isKeyWindow, window.attachedSheet == nil,
                  self.registeredBrowserStore(in: window) === store,
                  store.profileID(for: web) == profile, store.presentationIdentity(for: web) === presentation,
                  document.map({ store.documentIdentity(for: web) === $0 }) ?? true,
                  web.window === window, store.isVisibleWebsite(web) else { return }
            if self.activeWebView !== web {
                // A restored live capture belongs to a native Easel parent,
                // whose sidebar UUID deliberately has no primary WKWebView.
                guard let id = store.liveCaptureID(for: web), let record = store.liveCapturePage(id),
                      record.key.tabID == store.focusedID else { return }
            }
            perform()
        }
        return true
    }
    func performPageOutput(_ command: PageOutputCommand, in window: NSWindow?) {
        if pageEngine == .chromium, case .printPage = command {
            guard let target = nativePrintTarget(in: window) else { return }
            if !target.backend.printPage(expectedContext: target.context, validating: target.isCurrent), target.isCurrent() {
                target.store.message = "Couldn’t print this page."
            }
            return
        }
        if pageEngine == .chromium, case .pdf = command, outputTarget(in: window) == nil {
            guard let target = nativePDFTarget(in: window) else { return }
            _ = nativePDFExports.start(target: target); return
        }
        if pageEngine == .chromium, case .webArchive = command, outputTarget(in: window) == nil {
            guard let target = nativeSaveTarget(in: window) else { return }
            if !target.backend.savePage(expectedContext: target.context, validating: target.isCurrent), target.isCurrent() {
                target.store.message = "Couldn’t save this page."
            }
            return
        }
        guard let target = outputTarget(in: window) else { return }
        if deferFullscreenCommand(in: window, documentBound: true, perform: { [weak self, weak window = target.window] in
            self?.performPageOutput(command, in: window)
        }) { return }
        switch command {
        case .printPage: pageOutput.printPage(web: target.web, store: target.store, window: target.window)
        case .pdf: pageOutput.save(web: target.web, store: target.store, window: target.window, format: .pdf)
        case .webArchive: pageOutput.save(web: target.web, store: target.store, window: target.window, format: .webArchive)
        }
    }
    func performPageCapture(in window: NSWindow?) {
        let existing = outputTarget(in: window)
        if existing == nil, performNativeEaselCapture(in: window) { return }
        guard let target = existing else { return }
        if deferFullscreenCommand(in: window, documentBound: true, perform: { [weak self, weak window = target.window] in
            self?.performPageCapture(in: window)
        }) { return }
        easelCapture.capture(web: target.web, store: target.store, window: target.window)
    }
    func performEaselExport(_ format: EaselExportFormat, in window: NSWindow?) {
        guard let canvas = easelCanvas(in: window) else { return }
        _ = easelExports.start(canvas: canvas, format: format)
    }
    @objc func exportEaselPNG() { performEaselExport(.png, in: activeBrowserWindow) }
    @objc func exportEaselHTML() { performEaselExport(.html, in: activeBrowserWindow) }
    @objc func capturePage() { performPageCapture(in: activeBrowserWindow) }
    @objc func toggleReader() {
        if deferFullscreenCommand(documentBound: true, perform: { [weak self] in self?.toggleReader() }) { return }
        if toggleNativeReader(in: activeBrowserWindow) { return }
        if let target = outputTarget(in: activeBrowserWindow) { target.store.toggleReader(target.web) }
    }
    @objc func printPage() { performPageOutput(.printPage, in: activeBrowserWindow) }
    @objc func exportPDF() { performPageOutput(.pdf, in: activeBrowserWindow) }
    @objc func savePage() { performPageOutput(.webArchive, in: activeBrowserWindow) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !launched, !terminalCleanupComplete else { return }; launched = true
        NSApp.setActivationPolicy(.regular); buildMenu()
        let owner = ensureNormalOwner()
        if owner.store.awaitingInitialMetadata { openPrimary(owner, startupPlaceholder: true) }
        else if pageEngine == .chromium || owner.store.onboardingVisible || owner.store.savedWindowRestore != nil || owner.store.allQuickPages.isEmpty { openPrimary(owner) }
        else { syncQuickWindows(owner); quickWindows.values.first(where: { $0.windowOwner === owner })?.surface() }
        NSApp.activate(ignoringOtherApps: true)
        if updates.updatesEnabled {
            updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkNormalWindowAutomatically() }
            }
            updateTimer?.tolerance = 60
        }
        installPaneFocusMonitor()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            if self.handleRecentTabInput(event) { return nil }
            if event.type == .keyDown, event.keyCode == 53, self.handleEscape(in: event.window) { return nil }
            return event
        }
    }
    func hasMarkedText(in window: NSWindow?) -> Bool {
        (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }
    @discardableResult func handleEscape(in window: NSWindow?) -> Bool {
        guard let window, !hasMarkedText(in: window) else { return false }
        if let target = fullscreenTarget(in: window) { target.presentation.exit { _ in }; return true }
        if let manager=BrowserNativeExtensionManagerWindow.active {manager.escape();return true}
        if let manager=ExtensionManagerWindowController.active {manager.escape();return true}
        if SidebarResizeHandle.cancelActiveResize(in: window) { return true }
        if let pickerStore = browserStore(in: window), pickerStore.boostPicker?.source.window === window { pickerStore.cancelBoostPicker(); return true }
        if let target = outputTarget(in: window), let reader = target.store.readerSession(for: target.web) { reader.handleReaderEscape(); return true }
        if let quick = quickWindows.values.first(where: { $0.window === window }),
           quick.state.findVisible || quick.state.isEditingAddress || quick.store.quickPeekView(quick.pageID) != nil { quick.escape(); return true }
        guard let store = windows[window] else { return false }
        if store.presentedPanel == .boosts { Task { @MainActor [weak store] in _ = await store?.finishBoostEditor() } }
        else if store.presentedPanel != nil { store.presentedPanel = nil }
        else if store.commandVisible { store.dismissCommand() }
        else if let reader = nativeReaderSession(in: window) {
            reader.handleReaderEscape()
        }
        else if store.findVisible { store.findVisible = false }
        else if store.primaryPeekView != nil { store.closePrimaryPeek() }
        else { return false }
        return true
    }
    func makeOwner(_ store: BrowserStore) -> BrowserWindowOwner {
        let owner = BrowserWindowOwner(store: store) { [weak self, weak store] in
            guard let self, let store else { return }
            if let id = self.owners.first(where: { $0.value.store === store })?.key {
                self.temporaryStartupOwners.remove(id);self.pendingStartupQuickRequests.removeValue(forKey:id)
            }
            self.owners = self.owners.filter { $0.value.store !== store }
            if self.normalOwner?.store === store { self.normalOwner = nil }
        }
        owners[owner.id] = owner
        configurePrimaryActions(store, owner: owner)
        store.metadataDidLoad = { [weak self, weak owner] in if let owner { self?.metadataDidLoad(owner) } }
        store.quickPagesDidChange = { [weak self, weak owner] in if let owner { self?.syncQuickWindows(owner) } }
        return owner
    }
    func configurePrimaryActions(_ store: BrowserStore, owner: BrowserWindowOwner) {
        store.nativePageCaptureAvailable = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return false }
            return self.nativeEaselCaptureTarget(in: window, allowCommandPalette: true) != nil
        }
        store.nativePageCaptureRequested = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return }
            self.performPageCapture(in: window)
        }
        store.nativeReaderAvailable = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return false }
            return self.canShowNativeReader(in: window, allowCommandPalette: true)
        }
        store.nativeReaderRequested = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return }
            _ = self.toggleNativeReader(in: window)
        }
        store.nativeBookmarkRequested = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return }
            self.nativeBookmarkAction(in: window)?()
        }
        store.primaryAddressForCopy = { [weak self, weak store] in
            guard let self, let store, let window = self.activeBrowserWindow,
                  self.windows[window] === store else { return nil }
            return self.activeAddressForCopy
        }
        store.easelExportRequested = { [weak self, weak store] format in
            guard let self, let store, let window = self.activeBrowserWindow, self.windows[window] === store else { return }
            self.performEaselExport(format, in: window)
        }
        store.capturePageRequested = { [weak self, weak store] web in
            guard let self, let store, let target = self.outputTarget(in: web.window), target.store === store, target.web === web else { return }
            self.performPageCapture(in: web.window)
        }
        store.liveCapturePreviewRequested = { [weak self, weak store] key, replacing in
            guard let self, let store, let record = store.liveCapturePage(for: key),
                  let window = record.web?.window, self.windows[window] === store else { return }
            self.easelCapture.capture(liveCapture: key, store: store, window: window, replacingSource: replacing)
        }
        store.liveCapturePreviewIsBusy = { [weak self] window in self?.easelCapture.isBusy(in: window) ?? false }
        store.privateWindowRequested = { [weak self] in self?.openWindow(isPrivate: true) }
        store.extensionPrimaryWindowRequested = { [weak self,weak owner] in if let owner {self?.openPrimary(owner)} }
        store.onboardingDidFinish = { [weak self, weak store] in if let store { self?.checkAutomaticallyIfNeeded(store) } }
        store.automaticUpdatesDidChange = { [weak self, weak store] in if let store { self?.checkAutomaticallyIfNeeded(store) } }
        store.quickPageRequested = { [weak self, weak owner] id in
            guard let self, let owner else { return }
            self.syncQuickWindows(owner)
            if !self.preparingMetadataOwners.contains(owner.id) { self.quickWindows[QuickWindowKey(ownerID: owner.id, pageID: id)]?.surface() }
        }
    }
    func ensureNormalOwner() -> BrowserWindowOwner {
        if let normalOwner, !normalOwner.isClosed { return normalOwner }
        let owner = makeOwner(makePrimaryStore(false, pageEngine)); normalOwner = owner
        // Restored records have no native media yet; expire them before mounting windows.
        if !owner.store.awaitingInitialMetadata { owner.store.archiveInactiveQuickPages(); syncQuickWindows(owner) }
        return owner
    }
    func metadataDidLoad(_ owner: BrowserWindowOwner) {
        guard !owner.isClosed, !owner.store.awaitingInitialMetadata else { return }
        let mayActivate = NSApp.isActive && (activeStore == nil || activeStore === owner.store)
        let temporary = temporaryStartupOwners.remove(owner.id) != nil
        let restoresPrimary = owner.store.savedWindowRestore != nil && owner.store.windowGroup == nil
        preparingMetadataOwners.insert(owner.id)
        owner.store.archiveInactiveQuickPages()
        // Resolve explicit New Quick Browse requests only after the actual saved
        // account is known. Native compact leases precede placeholder disposal.
        let requests=pendingStartupQuickRequests.removeValue(forKey:owner.id) ?? 0
        for _ in 0..<requests {
            do {_ = try owner.store.openQuickPage()}
            catch {owner.store.message=error.localizedDescription;break}
        }
        if restoresPrimary { openPrimary(owner, activate: false) }
        let destinations = owner.drainExternalLinks()
        preparingMetadataOwners.remove(owner.id)
        syncQuickWindows(owner, orderFront: mayActivate)
        let needsPrimary = destinations.contains { if case .space = $0 { return true }; return false }
        if temporary && !needsPrimary && !restoresPrimary && owner.store.savedWindowRestore == nil && !owner.store.onboardingVisible && !owner.store.allQuickPages.isEmpty,
           let primary = primaryOwners.first(where: { $0.value === owner })?.key,
           quickWindows.values.contains(where: { $0.windowOwner === owner }) {
            // Compact controllers hold leases before the placeholder releases its lease.
            primary.close()
            if mayActivate { quickWindows.values.first(where: { $0.windowOwner === owner })?.surface() }
        } else if needsPrimary || restoresPrimary {
            showExternalPresenter(of: owner, activate: mayActivate)
        } else if preferredPrimary(of: owner) != nil || owner.store.savedWindowRestore != nil {
            openPrimary(owner, activate: mayActivate)
        }
        checkAutomaticallyIfNeeded(owner.store)
    }
    func syncQuickWindows(_ owner: BrowserWindowOwner, orderFront: Bool = true) {
        guard pageEngine == .webKit, !terminalCleanupComplete, !owner.isClosed,
              !owner.store.awaitingInitialMetadata, !preparingMetadataOwners.contains(owner.id) else { return }
        let pages = owner.store.allQuickPages
        let ids = Set(pages.map(\.id))
        let removed = quickWindows.values.filter { $0.windowOwner === owner && !ids.contains($0.pageID) }
        for controller in removed { controller.modelDidRemovePage() }
        func present(_ window: NSWindow?) {
            if orderFront { window?.orderFront(nil) }
            else { window?.orderBack(nil) }
        }
        for page in pages {
            let key = QuickWindowKey(ownerID: owner.id, pageID: page.id)
            if let existing = quickWindows[key] {
                if existing.window?.isVisible == false { present(existing.window) }
                continue
            }
            do {
                let controller = try QuickBrowseWindowController(owner: owner, pageID: page.id,
                    requestPrimary: { [weak self, weak owner] in if let owner { self?.openPrimary(owner) } },
                    requestProfiles: { [weak self] in self?.manageProfiles() },
                    didClose: { [weak self] in self?.quickWindows.removeValue(forKey: key) })
                quickWindows[key] = controller; present(controller.window)
            } catch { owner.store.message = error.localizedDescription }
        }
    }
    func openWindow(isPrivate: Bool) {
        if !isPrivate { openPrimary(ensureNormalOwner()); return }
        let store = makePrimaryStore(true, pageEngine)
        if let normal = normalOwner?.store {
            store.preferences.appearance = normal.preferences.appearance
            store.session.spaces[0].theme = normal.space.theme; store.session.spaces[0].customTheme = normal.space.customTheme
        }
        openPrimary(makeOwner(store))
    }
    func openPrimary(_ owner: BrowserWindowOwner, startupPlaceholder: Bool = false, activate: Bool = true) {
        guard !owner.isClosed else { return }
        let handoff = retainPrimaryHandoff(owner)
        defer { if let handoff { owner.release(handoff) } }
        if startupPlaceholder { temporaryStartupOwners.insert(owner.id) } else { temporaryStartupOwners.remove(owner.id) }
        let existing = preferredPrimary(of: owner)
        let store = owner.store
        if !store.isPrivate, store.savingEnabled, !store.awaitingInitialMetadata, store.vault != nil {
            do {
                let restored = try owner.restorePrimaryStores(reusing: existing.flatMap { primaryLeases[$0] })
                if !restored.isEmpty {
                    var focused: NSWindow?
                    var first: NSWindow?
                    for entry in restored {
                        do {
                            let window: NSWindow
                            if entry.store === store, let existing { window = existing }
                            else { window = try makePrimaryWindow(entry.store, owner: owner, lease: entry.lease) }
                            applyRestoredFrame(entry.frame, to: window)
                            if first == nil { first = window }
                            if entry.focused { focused = window }
                            if window !== existing { window.orderBack(nil) }
                        } catch { lastPrimaryWindowError = error; store.message = error.localizedDescription }
                    }
                    if let focused = focused ?? first {
                        normalWindow = focused
                        if activate { surfacePrimary(focused) }
                    }
                    return
                }
                if let existing {
                    if let lease = primaryLeases[existing] { try owner.adoptPrimaryLease(lease) }
                    if activate { surfacePrimary(existing) }
                } else {
                    let member = try owner.acquirePrimaryStore()
                    let window = try makePrimaryWindow(member.store, owner: owner, lease: member.lease)
                    if activate { surfacePrimary(window) }
                }
            } catch { store.message = error.localizedDescription }
            return
        }
        if let existing { if activate { surfacePrimary(existing) }; return }
        guard let lease = try? owner.acquirePrimary() else { return }
        do {
            let window = try makePrimaryWindow(store, owner: owner, lease: lease)
            if activate { surfacePrimary(window) }
        } catch { lastPrimaryWindowError = error; store.message = error.localizedDescription }
    }
    func preferredPrimary(of owner: BrowserWindowOwner) -> NSWindow? {
        func eligible(_ window: NSWindow) -> Bool {
            primaryOwners[window] === owner && windows[window]?.extensionPopupProfileID == nil && canPresentPrimaryWindow(window)
        }
        if let activeBrowserWindow, eligible(activeBrowserWindow) { return activeBrowserWindow }
        if let window = owner.store.windowGroup?.focusedPrimary?.extensionWindows[.primary]?.window,
           eligible(window) { return window }
        if let normalWindow, eligible(normalWindow) { return normalWindow }
        return primaryOwners.keys.first(where: eligible)
    }
    private func surfacePrimary(_ window: NSWindow) {
        guard canPresentPrimaryWindow(window) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        guard let primary = window as? ExtensionCommandWindow,
              primary.needsInitialPageFocus else { return }
        primary.needsInitialPageFocus = false
        // AppKit otherwise chooses the sidebar splitter as the first key view.
        // Existing windows retain their deliberate editor/control focus.
        guard window.attachedSheet == nil, let store = windows[window],
              !store.onboardingVisible, !store.commandVisible, !store.findVisible,
              store.presentedPanel == nil, store.primaryPeekView == nil,
              store.visibleRecentTabSwitcher == nil, store.boostPicker == nil else { return }
        let responder = window.firstResponder
        guard responder == nil || responder === window || responder is SidebarResizeHandle.Handle else { return }
        guard let web = store.currentView else {
            // Empty windows have no page to accept focus. Keep ordinary arrow
            // keys out of the splitter until the user deliberately focuses it.
            window.makeFirstResponder(window)
            return
        }
        guard web.window === window, store.isVisibleWebsite(web),
              let profile = store.profileID(for: web), !store.profileUnavailable(profile),
              store.websiteProtectionTicket(for: web)?.canPresent != true else { return }
        window.makeFirstResponder(web)
    }
    func showExternalPresenter(of owner: BrowserWindowOwner, activate: Bool = true) {
        if let presenter = owner.store.windowGroup?.focusedPrimary,
           let window = presenter.extensionWindows[.primary]?.window, primaryOwners[window] === owner {
            if activate { surfacePrimary(window) }
        } else { openPrimary(owner, activate: activate) }
    }
    private func applyRestoredFrame(_ frame: BrowserWindowFrame?, to window: NSWindow) {
        guard canPresentPrimaryWindow(window) else { return }
        guard let frame else { return }
        let saved = CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        let screens = NSScreen.screens
        let screen = screens.first { $0.frame.intersects(saved) } ?? window.screen ?? NSScreen.main
        if let screen, let adjusted = frame.constrained(to: screen.visibleFrame, minimumSize: window.minSize) {
            window.setFrame(adjusted, display: false)
        }
    }
    @available(macOS 15.4, *)
    func openExtensionWindow(for writer: BrowserStore, profileID: UUID, configuration: WKWebExtension.WindowConfiguration,
                             moving tabIDs: [UUID]) throws -> BrowserStore {
        guard pageEngine == .webKit, let owner = normalOwner, owner.store === writer, !owner.isClosed, !writer.isPrivate else {
            throw ExtensionHostError.stale
        }
        let frame = configuration.frame
        let dimensions = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
        guard dimensions.allSatisfy({ $0.isFinite || $0.isNaN }),
              frame.size.width.isNaN || frame.size.width > 0, frame.size.height.isNaN || frame.size.height > 0 else {
            throw ExtensionHostError.native("The requested window frame is unavailable.")
        }
        try writer.requireQuickProfile(profileID)
        let previous = normalWindow
        let popupProfileID = configuration.windowType == .popup ? profileID : nil
        let member = try owner.acquirePrimaryStore(copying: writer.windowGroup?.focusedPrimary,
                                                   focus: configuration.shouldBeFocused, claimSelection: false,
                                                   popupProfileID: popupProfileID)
        do { try member.store.prepareExtensionWindowTabs(profileID: profileID, URLs: configuration.tabURLs, moving: tabIDs) }
        catch { owner.release(member.lease); throw error }

        let window = try makePrimaryWindow(member.store, owner: owner, lease: member.lease)
        let defaultFrame = window.frame
        applyRestoredFrame(BrowserWindowFrame(x: frame.origin.x.isNaN ? defaultFrame.origin.x : frame.origin.x,
                                              y: frame.origin.y.isNaN ? defaultFrame.origin.y : frame.origin.y,
                                              width: frame.size.width.isNaN ? defaultFrame.width : frame.size.width,
                                              height: frame.size.height.isNaN ? defaultFrame.height : frame.size.height), to: window)
        if configuration.shouldBeFocused { surfacePrimary(window) }
        else {
            if let previous { normalWindow = previous }
            window.orderBack(nil)
        }
        switch configuration.windowState {
        case .normal: break
        case .minimized: window.miniaturize(nil)
        case .maximized: window.zoom(nil)
        case .fullscreen: window.toggleFullScreen(nil)
        @unknown default: break
        }
        return member.store
    }
    func checkAutomaticallyIfNeeded(_ store: BrowserStore) {
        guard updates.updatesEnabled, !store.isPrivate else { return }
        Task { [weak self, weak store] in
            guard let self, let store, store.acceptsNewRuntimeWork, !store.onboardingVisible,
                  store.savingEnabled, store.preferences.automaticUpdateChecks == true else { return }
            let channel = UpdateChannel(rawValue: store.preferences.updateChannel ?? "preview") ?? .preview
            await self.updates.checkIfIdle(channel: channel, automaticDefaults: .standard)
        }
    }
    func checkNormalWindowAutomatically() { if let store = normalOwner?.store { checkAutomaticallyIfNeeded(store) } }
    func applicationDidBecomeActive(_ notification: Notification) { checkNormalWindowAutomatically() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { openWindow(isPrivate: false); return true }
    func applicationDidResignActive(_ notification: Notification) {
        for store in windows.values { store.cancelRecentTabSwitcher() }
    }
    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow { windows[window]?.cancelRecentTabSwitcher() }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let store = windows[window], !store.isPrivate,
              store.extensionPopupProfileID == nil else { return }
        normalWindow = window
        store.windowGroup?.focusPrimary(store)
    }
    func windowDidMove(_ notification: Notification) { recordPrimaryFrame(notification) }
    func windowDidResize(_ notification: Notification) { recordPrimaryFrame(notification) }
    private func recordPrimaryFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let store = windows[window],
              !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        let frame = window.frame
        store.windowGroup?.recordFrame(BrowserWindowFrame(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height), for: store)
    }
    func windowShouldClose(_ window: NSWindow) -> Bool {
        guard !terminating, let store = windows[window] else { return true }
        if deferFullscreenWindowClose(window, store: store) { return false }
        guard store.flushEaselDrafts() else { return false }
        guard store.extensionPopupProfileID != nil else { return true }
        do { try store.closeExtensionPopupTabs(); return true }
        catch { store.message = error.localizedDescription; return false }
    }
    private func deferFullscreenWindowClose(_ window: NSWindow, store: BrowserStore) -> Bool {
        let key = ObjectIdentifier(window)
        if fullscreenWindowCloseRequests[key] != nil { return true }
        let pages = Array(store.views.values) + store.peekPages.values.map(\.web)
        guard let web = pages.first(where: { web in
            guard let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen else { return false }
            return fullscreen.logicalWindow === window && (fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen)
        }), let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen else { return false }
        guard let profile = store.profileID(for: web), let owner = primaryOwners[window],
              let lease = primaryLeases[window] else { return true }
        let document = store.documentIdentity(for: web), presentation = store.presentationIdentity(for: web)
        store.cancelWebsitePrompts(for: web)
        guard windows[window] === store, !store.isShuttingDown,
              store.documentIdentity(for: web) === document, store.presentationIdentity(for: web) === presentation else { return true }
        let token = UUID(); fullscreenWindowCloseRequests[key] = token
        // Keep the content, registration and lease alive until WebKit has
        // physically returned its page. Repeated close requests share this exit.
        fullscreen.exitForRetirement { [weak self, weak window, weak store, weak web, weak owner] restored in
            guard let self, self.fullscreenWindowCloseRequests[key] == token else { return }
            self.fullscreenWindowCloseRequests.removeValue(forKey: key)
            guard let window, let store, let web, let owner, !owner.isClosed, !store.isShuttingDown,
                  self.windows[window] === store, self.primaryOwners[window] === owner,
                  self.primaryLeases[window] == lease, store.profileID(for: web) == profile,
                  store.documentIdentity(for: web) === document, store.presentationIdentity(for: web) === presentation else { return }
            guard restored else {
                store.message = "Couldn’t leave fullscreen to close this window. Exit fullscreen and try again."
                return
            }
            // Re-enter the normal delegate path so another current presentation
            // or an extension popup's durable close still receives its own check.
            window.performClose(nil)
        }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        sidebarMarkdownImports[ObjectIdentifier(window)]?.cancel()
        fullscreenWindowCloseRequests.removeValue(forKey: ObjectIdentifier(window))
        nativeReaderSessions[ObjectIdentifier(window)]?.dismiss()
        nativePDFExports.cancel(in: window)
        pageOutput.cancel(in: window)
        let owner = primaryOwners.removeValue(forKey: window); let lease = primaryLeases.removeValue(forKey: window)
        let store = windows.removeValue(forKey: window)
        let registeredPrimary = store?.extensionWindows[.primary]?.window
        let ownsStorePresentation = registeredPrimary == nil || registeredPrimary === window
        if store?.pageEngine == .webKit { window.contentView = nil }
        else if store?.pageEngine == .chromium {
            if ownsStorePresentation { store?.detachPageSource() }
            primaryWindows?.retireWindow(window)
        }
        if ownsStorePresentation {
            store?.cancelRecentTabSwitcher()
            store?.unregisterExtensionWindow(kind:.primary)
        }
        if normalWindow === window { normalWindow = owner.flatMap { preferredPrimary(of: $0) } }
        if terminating {
            if let owner, let lease, let store {
                heldPrimaryCloses[lease] = HeldPrimaryClose(owner: owner, store: store, closePages: ownsStorePresentation && store.windowGroupID == nil)
            }
            return
        }
        if ownsStorePresentation, store?.windowGroupID == nil { store?.closePrimaryWindowPages() }
        if let lease { owner?.release(lease) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        guard !terminalCleanupComplete else { return }; terminalCleanupComplete = true
        for reader in Array(nativeReaderSessions.values) { reader.dismiss() }
        nativeReaderSessions.removeAll()
        nativePDFExports.cancelAll()
        cancelLocalFileOpenChoices()
        for request in Array(sidebarMarkdownImports.values) { request.cancel() }
        invalidateNativeTerminationReply(); outputTermination.cancelDecision()
        for token in Array(cancelledTerminations.keys) { finishNativeTerminationCancellation(token) }
        updateTimer?.invalidate()
        for owner in Array(owners.values) { owner.shutdown() }
        heldPrimaryCloses.removeAll()
        primaryWindows?.shutdown()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }; escapeMonitor = nil
        removePaneFocusMonitor()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func terminationDecision(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply { outputTermination.decision(reply: reply) }
    func resurfaceQuitChoices() -> Bool { outputTermination.resurface() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        applicationTerminationDecision { sender.reply(toApplicationShouldTerminate: $0) }
    }
    func applicationTerminationDecision(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !terminalCleanupComplete else { return .terminateNow }
        var seenDrafts = Set<ObjectIdentifier>()
        for store in windows.values {
            guard let drafts = store.existingEaselDrafts, seenDrafts.insert(ObjectIdentifier(drafts)).inserted else { continue }
            do { try drafts.flushAll() }
            catch { store.message = "This canvas has unsaved changes. " + error.localizedDescription; return .terminateCancel }
        }
        let generation = terminationGeneration
        let decision = terminationDecision { [weak self] allowed in
            guard let self, !self.terminalCleanupComplete, self.terminationGeneration == generation else { return }
            if allowed { self.terminating = true }
            reply(allowed)
        }
        if decision == .terminateNow { terminating = true }
        return decision
    }
    /// Cache-only revocation is safe even while a native event is delivering.
    func invalidateNativeTerminationReply() { terminationGeneration &+= 1 }
    func nativeTerminationCancelled() {
        guard !terminalCleanupComplete else { return }
        finishNativeTerminationCancellation(captureNativeTerminationCancellation())
    }
    /// Only cache state changes here, even if the engine is still delivering.
    /// A new quit can now create its own choice without sharing the old reply.
    func captureNativeTerminationCancellation() -> UUID {
        invalidateNativeTerminationReply(); terminating = false
        let token = UUID(), closes = heldPrimaryCloses; heldPrimaryCloses.removeAll()
        cancelledTerminations[token] = CancelledTermination(closes: closes, dismiss: outputTermination.detachDecision())
        return token
    }
    func finishNativeTerminationCancellation(_ token: UUID) {
        guard let cancelled = cancelledTerminations.removeValue(forKey: token) else { return }
        cancelled.dismiss()
        for (lease, closed) in cancelled.closes {
            if closed.closePages, !closed.store.isShuttingDown, closed.store.extensionWindows[.primary] == nil { closed.store.closePrimaryWindowPages() }
            closed.owner.release(lease)
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        openIncomingHTTPLinks(urls)
    }
    func buildMenu() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(); item.title = title; let menu = NSMenu(title: title); item.submenu = menu; main.addItem(item); return menu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
            let shiftedLetter = modifiers.contains(.shift) && key.utf8.count == 1 &&
                key.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
            let equivalent = shiftedLetter ? key.uppercased() : key
            let mask = shiftedLetter ? modifiers.subtracting(.shift) : modifiers
            let item = NSMenuItem(title: title, action: action, keyEquivalent: equivalent); item.keyEquivalentModifierMask = mask; item.target = self; menu.addItem(item)
        }
        let app = submenu("Alcove")
        add(app, "About Alcove", #selector(about), ""); add(app, "Settings…", #selector(settings), ",")
        add(app, "Site Search Settings…", #selector(siteSearchSettings), "")
        add(app, "Link Routing Settings…", #selector(linkRoutingSettings), "")
        add(app, "Website Boosts…", #selector(websiteBoosts), "")
        add(app, "Extensions…", #selector(manageExtensions), "")
        add(app, "Customize…", #selector(customize), ",", [.command, .shift])
        add(app, "Manage Profiles…", #selector(manageProfiles), "")
        add(app, "Check for Updates…", #selector(checkUpdates), "")
        add(app, "Welcome to Alcove…", #selector(welcome), "")
        app.addItem(.separator()); add(app, "Quit Alcove", #selector(quit), "q")
        let file = submenu("File")
        add(file, "New Window", #selector(newBrowserWindow), "n"); add(file, "Open Main Window", #selector(openMain), "")
        add(file, "New Quick Browse", #selector(newQuick), "n", [.command, .option])
        add(file, "New Tab", #selector(newTab), "t"); add(file, "New Private Window", #selector(privateWindow), "n", [.command, .shift])
        add(file, "Duplicate Tab", #selector(duplicateTab), "")
        add(file, "New Space…", #selector(newSpace), "n", [.command, .control]); add(file, "Open Location…", #selector(location), "l")
        add(file, "Open File…", #selector(openLocalFile), "o")
        add(file, "New Easel", #selector(newEasel), "")
        add(file, "Capture Page to Easel…", #selector(capturePage), "")
        add(file, "Export Easel as PNG…", #selector(exportEaselPNG), "")
        add(file, "Export Easel as HTML…", #selector(exportEaselHTML), "")
        add(file, "New Folder…", #selector(newFolder), "")
        add(file, "Import Bookmarks HTML…", #selector(importBookmarks), "")
        add(file, "Import Spaces from Markdown…", #selector(importSidebarMarkdown), "")
        add(file, "Export Bookmarks HTML…", #selector(exportBookmarks), "")
        add(file, "Import Preview Session…", #selector(importSession), "")
        file.addItem(.separator())
        add(file, "Save Page As…", #selector(savePage), "s", [.command, .shift])
        add(file, "Export as PDF…", #selector(exportPDF), "")
        add(file, "Print…", #selector(printPage), "p")
        file.addItem(.separator())
        add(file, "Close Tab", #selector(closeTab), "w"); add(file, "Reopen Closed Tab", #selector(reopen), "t", [.command, .shift])
        let edit = submenu("Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { edit.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)) }
        let redo = NSMenuItem(title: "Redo", action: #selector(EaselCanvasDocumentView.redo(_:)), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = .command
        edit.insertItem(redo, at: 1); edit.insertItem(.separator(), at: 2)
        add(edit, "Copy Current URL", #selector(copyCurrentURL), "c", [.command, .shift])
        add(edit, "Find in Page…", #selector(find), "f")
        let view = submenu("View")
        add(view, "Reload", #selector(reload), "r"); add(view, "Toggle Sidebar", #selector(sidebar), "s")
        add(view, "Toggle Split View", #selector(split), "D"); add(view, "Pin / Unpin Tab", #selector(pin), "p", [.command, .shift])
        if pageEngine == .chromium {add(view,"Cast…",#selector(showCastDialog),"")}
        add(view, "Show Reader", #selector(toggleReader), "")
        add(view, "Close Peek", #selector(closePeek), "\u{1b}", [])
        add(view, "Next Recent Tab", #selector(nextTab), "\t", .control); add(view, "Previous Recent Tab", #selector(previousTab), "\t", [.control, .shift])
        add(view, "Next Space", #selector(nextSpace), "\u{f703}", [.command, .option]); add(view, "Previous Space", #selector(previousSpace), "\u{f702}", [.command, .option])
        add(view, "Zoom In", #selector(zoomIn), "="); add(view, "Zoom Out", #selector(zoomOut), "-"); add(view, "Actual Size", #selector(resetZoom), "0")
        spacesMenu = submenu("Spaces"); spacesMenu?.delegate = self
        if let spacesMenu { rebuildSpacesMenu(spacesMenu) }
        let library = submenu("Library")
        add(library, "Show Library", #selector(showLibrary), "b", [.command, .shift])
        add(library, "Show Downloads", #selector(showDownloads), "l", [.command, .option])
        add(library, "Bookmark This Page", #selector(bookmark), "d")
        if pageEngine == .chromium {
            let develop=submenu("Develop")
            add(develop,"Show Developer Tools",#selector(showDeveloperTools),"i",[.command,.option])
            add(develop,"Show JavaScript Console",#selector(showJavaScriptConsole),"j",[.command,.option])
            add(develop,"Close Developer Tools",#selector(closeDeveloperTools),"")
        }
        let history = submenu("History")
        add(history, "Back", #selector(back), "["); add(history, "Forward", #selector(forward), "]")
        let window = submenu("Window")
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        builtMainMenu = main; builtWindowsMenu = window
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openLocalFile) { return canOpenLocalFile(in: activeBrowserWindow) }
        if menuItem.action == #selector(checkUpdates), !updates.updatesEnabled { return false }
        if pageEngine == .chromium, menuItem.action == #selector(newQuick) { return false }
        if ExtensionManagerWindowController.active != nil || BrowserNativeExtensionManagerWindow.active != nil {
            return [#selector(closeTab),#selector(quit),#selector(about),#selector(manageExtensions)].contains(menuItem.action)
        }
        if menuItem.action == #selector(showCastDialog) {return nativeCastTarget(in:activeBrowserWindow) != nil}
        if menuItem.action == #selector(manageExtensions) {return activeStore != nil}
        if [#selector(showDeveloperTools),#selector(showJavaScriptConsole),#selector(closeDeveloperTools)].contains(menuItem.action) {
            return nativeDeveloperToolsTarget(in:activeBrowserWindow) != nil
        }
        if menuItem.action == #selector(closePeek), hasMarkedText(in: NSApp.keyWindow) { return false }
        if menuItem.action == #selector(toggleReader) {
            if browserStore(in: activeBrowserWindow)?.pageEngine == .chromium {
                menuItem.title = nativeReaderSession(in: activeBrowserWindow) == nil ? "Show Reader" : "Exit Reader"
                return canShowNativeReader(in: activeBrowserWindow)
            }
            guard let target = outputTarget(in: activeBrowserWindow) else { return false }
            menuItem.title = target.store.readerSession(for: target.web) == nil ? "Show Reader" : "Exit Reader"
            return target.window.attachedSheet == nil && target.web.window?.attachedSheet == nil && target.store.canToggleReader(for: target.web)
        }
        if menuItem.action == #selector(exportEaselPNG) || menuItem.action == #selector(exportEaselHTML) {
            guard let canvas = easelCanvas(in: activeBrowserWindow) else { return false }
            return easelExports.canBegin(canvas: canvas)
        }
        if menuItem.action == #selector(capturePage) {
            if outputTarget(in: activeBrowserWindow) == nil, browserStore(in: activeBrowserWindow)?.pageEngine == .chromium {
                return nativeEaselCaptureTarget(in: activeBrowserWindow) != nil
            }
            guard let target = outputTarget(in: activeBrowserWindow) else { return false }
            return target.window.attachedSheet == nil && !easelCapture.isBusy(in: target.window) && target.store.canCapturePage(target.web)
        }
        let outputActions: Set<Selector> = [#selector(printPage), #selector(exportPDF), #selector(savePage)]
        if let action = menuItem.action, outputActions.contains(action) {
            if pageEngine == .chromium, action == #selector(exportPDF), outputTarget(in: activeBrowserWindow) == nil {
                guard let window = activeBrowserWindow else { return false }
                menuItem.title = nativeReaderSession(in: window) == nil ? "Export as PDF…" : "Export Original Page as PDF…"
                return !nativePDFExports.isBusy(in: window) && nativePDFTarget(in: window) != nil
            }
            if pageEngine == .chromium, action == #selector(printPage) {
                menuItem.title = "Print…"
                return nativePrintTarget(in: activeBrowserWindow) != nil
            }
            if pageEngine == .chromium, action == #selector(savePage), outputTarget(in: activeBrowserWindow) == nil {
                menuItem.title = "Save Page As…"
                return nativeSaveTarget(in: activeBrowserWindow) != nil
            }
            guard let target = outputTarget(in: activeBrowserWindow) else { return false }
            let reading = target.store.readerSession(for: target.web) != nil
            if action == #selector(printPage) { menuItem.title = reading ? "Print Original Page…" : "Print…" }
            else if action == #selector(exportPDF) { menuItem.title = reading ? "Export Original Page as PDF…" : "Export as PDF…" }
            else { menuItem.title = reading ? "Save Original Page As…" : "Save Page As…" }
            // Check the actual native presentation for readiness, without
            // starting output there. Execution restores its logical window first.
            let presentationWindow = fullscreenTarget(in: target.window)?.web.window ?? target.window
            return target.window.attachedSheet == nil && !pageOutput.isBusy(in: target.window)
                && pageOutput.canBegin(web: target.web, store: target.store, window: presentationWindow)
        }
        if activeStore?.awaitingInitialMetadata == true {
            return [#selector(openMain), #selector(newBrowserWindow), #selector(newQuick), #selector(privateWindow), #selector(closeTab), #selector(quit), #selector(about)].contains(menuItem.action)
        }
        let general: Set<Selector> = [#selector(openMain), #selector(newBrowserWindow), #selector(privateWindow), #selector(manageProfiles), #selector(quit), #selector(about), #selector(settings), #selector(customize), #selector(checkUpdates), #selector(siteSearchSettings), #selector(linkRoutingSettings), #selector(websiteBoosts), #selector(manageSpaces), #selector(recentlyDeletedSpaces)]
        if let action = menuItem.action, general.contains(action) { return true }
        guard let store = activeStore else { return menuItem.action == #selector(newTab) || menuItem.action == #selector(newQuick) || menuItem.action == #selector(location) }
        if menuItem.action == #selector(selectSpaceMenu(_:)),let id = menuItem.representedObject as? UUID {
            return store.session.spaces.contains(where:{$0.id == id})
        }
        if menuItem.action == #selector(undoSpaceDeletion) { return store.canUndoSpaceDeletion }
        if [#selector(renameCurrentSpace),#selector(deleteCurrentSpace),#selector(moveCurrentSpaceLeft),#selector(moveCurrentSpaceRight)].contains(menuItem.action) {
            guard activeQuick == nil,store.canManageSpace(store.space.id) else { return false }
            if menuItem.action == #selector(moveCurrentSpaceLeft) { return store.spaceIndex > 0 }
            if menuItem.action == #selector(moveCurrentSpaceRight) { return store.spaceIndex < store.session.spaces.count - 1 }
            return true
        }
        let quick = activeQuick
        let profile = quick.flatMap { store.quickProfileID($0.pageID) } ?? store.activeProfileID
        let available = !store.profileUnavailable(profile)
        if quick != nil {
            switch menuItem.action {
            case #selector(sidebar), #selector(split), #selector(pin), #selector(reopen), #selector(nextTab), #selector(previousTab), #selector(nextSpace), #selector(previousSpace), #selector(newSpace), #selector(newFolder), #selector(newEasel), #selector(importSession), #selector(importBookmarks), #selector(importSidebarMarkdown), #selector(exportBookmarks): return false
            default: break
            }
        }
        switch menuItem.action {
        case #selector(newQuick), #selector(newSpace), #selector(newFolder), #selector(newEasel): return store.canModifyLocalMetadata && !store.profileDataOperationInProgress && available
        case #selector(pin), #selector(reopen): return store.canModifyLocalMetadata && available
        case #selector(duplicateTab): return quick == nil && (store.focusedID.map(store.canDuplicateSidebarTab) ?? false)
        case #selector(copyCurrentURL): return available && activeAddressForCopy != nil
        case #selector(bookmark):
            if store.pageEngine == .chromium { return nativeBookmarkAction(in: activeBrowserWindow) != nil }
            return !store.isPrivate && store.savingEnabled && available && activeWebView?.url != nil
        case #selector(importBookmarks): return store.canImportBookmarkHTML
        case #selector(importSidebarMarkdown): return canImportSidebarMarkdown(in: activeBrowserWindow, store: store)
        case #selector(exportBookmarks): return activeBrowserWindow.map { bookmarkExports.canBegin(store: store, window: $0) } ?? false
        case #selector(importSession): return !store.isPrivate && store.savingEnabled && available
        case #selector(welcome): return !store.isPrivate && store.savingEnabled
        case #selector(back): return activePageBackend?.navigationSnapshot?.state.canGoBack == true && available
        case #selector(forward): return activePageBackend?.navigationSnapshot?.state.canGoForward == true && available
        case #selector(reload): return activePageBackend != nil && available
        case #selector(find):
            if let reader = nativeReaderSession(in: activeBrowserWindow) { return available && reader.state == .ready }
            return available && (activeWebView != nil || activePageBackend?.findDocumentID != nil)
        case #selector(zoomIn), #selector(zoomOut), #selector(resetZoom): return available && (activeWebView != nil || easelCanvas(in: activeBrowserWindow) != nil || activePageBackend?.zoomFactor != nil)
        default: return true
        }
    }
    @objc func about() {
        let chromium = pageEngine == .chromium
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: chromium ? "Alcove Chromium Preview" : "Alcove", .applicationVersion: updates.installedTag + " · Unsigned Preview", .credits: NSAttributedString(string: chromium ? "An experimental, open-source Chromium browser for Mac. Runtime and distribution remain unqualified." : "An independent, open-source WebKit browser for Mac. Not notarized by Apple.")])
    }
    @objc func quit() { if !resurfaceQuitChoices() { NSApp.terminate(nil) } }
    @objc func openMain() { openWindow(isPrivate: false) }
    @objc func newBrowserWindow() {
        let owner = ensureNormalOwner()
        guard preferredPrimary(of: owner) != nil, owner.store.savingEnabled, !owner.store.awaitingInitialMetadata else {
            openPrimary(owner)
            return
        }
        openPrimary(owner, activate: false)
        let source = preferredPrimary(of: owner).flatMap { windows[$0] }
        do {
            let member = try owner.acquirePrimaryStore(copying: source)
            surfacePrimary(try makePrimaryWindow(member.store, owner: owner, lease: member.lease))
        } catch { lastPrimaryWindowError = error; (source ?? owner.store).message = error.localizedDescription }
    }
    @objc func newQuick() {
        guard pageEngine == .webKit else {
            (activeStore ?? normalOwner?.store)?.message = "Quick Browse isn’t available in this preview yet."
            return
        }
        if let quick = activeQuick { quick.newQuick(); return }
        let owner = activeBrowserWindow.flatMap { primaryOwners[$0] } ?? ensureNormalOwner()
        if owner.store.awaitingInitialMetadata {
            let count=pendingStartupQuickRequests[owner.id,default:0]
            guard count<8 else {owner.store.message="Eight Quick Browse windows are already waiting for this profile to unlock.";return}
            pendingStartupQuickRequests[owner.id]=count+1
            let temporary=temporaryStartupOwners.contains(owner.id) || !primaryOwners.values.contains(where:{$0 === owner})
            openPrimary(owner,startupPlaceholder:temporary);return
        }
        let source = activeBrowserWindow.flatMap { windows[$0] } ?? owner.store
        do { _ = try source.openQuickPage() }
        catch { openPrimary(owner); owner.store.message = error.localizedDescription }
    }
    @objc func newTab() {
        guard ExtensionManagerWindowController.active == nil, BrowserNativeExtensionManagerWindow.active == nil else {return}
        if deferFullscreenCommand(perform: { [weak self] in self?.newTab() }) { return }
        if let quick = activeQuick { quick.newQuick(); return }
        if activeStore == nil { openMain() }
        guard let store = activeStore else { return }
        store.presentedPanel = nil; if store.onboardingVisible { store.finishOnboarding() }; store.showCommand(new: true)
    }
    @objc func privateWindow() { openWindow(isPrivate: true) }
    @objc func closePeek() {
        if let quick = activeQuick { quick.escape(); return }
        guard let store = activeStore else { return }
        if store.presentedPanel != nil { store.presentedPanel = nil }
        else if store.commandVisible { store.commandVisible = false }
        else if store.findVisible { store.findVisible = false }
        else { store.closePrimaryPeek() }
    }
    func stepTab(_ delta: Int) {
        guard activeQuick == nil, NSApp.keyWindow?.sheetParent == nil,
              ExtensionManagerWindowController.active == nil, BrowserNativeExtensionManagerWindow.active == nil else { return }
        if deferFullscreenCommand(perform: { [weak self] in self?.stepTab(delta) }) { return }
        guard let store = activeStore, store.advanceRecentTab(delta) else { return }
        store.chooseRecentTab()
    }
    func stepSpace(_ delta: Int) {
        guard activeQuick == nil, let store = activeStore else { return }
        if deferFullscreenCommand(perform: { [weak self] in self?.stepSpace(delta) }) { return }
        let spaces = store.session.spaces; store.selectSpace(spaces[(store.spaceIndex + delta + spaces.count) % spaces.count].id)
    }
    @objc func nextTab() { stepTab(1) }
    @objc func previousTab() { stepTab(-1) }
    @objc func nextSpace() { stepSpace(1) }
    @objc func previousSpace() { stepSpace(-1) }
    @objc func importSession() { guard activeQuick == nil, let store = activeStore, !store.isPrivate, store.savingEnabled, !store.profileUnavailable(store.activeProfileID) else { return }; store.importLegacySession() }
    @objc func newSpace() { if activeQuick == nil { activeStore?.requestNewSpace() } }
    @objc func newEasel() { if activeQuick == nil { activeStore?.requestNewEasel() } }
    @objc func newFolder() {if activeQuick == nil {activeStore?.requestNewTabFolder()}}
    @objc func duplicateTab() {
        guard activeQuick == nil, let store = activeStore, let id = store.focusedID else { return }
        store.duplicateSidebarTab(id)
    }
    @objc func location() {
        guard ExtensionManagerWindowController.active == nil, BrowserNativeExtensionManagerWindow.active == nil else {return}
        if deferFullscreenCommand(perform: { [weak self] in self?.location() }) { return }
        if let quick = activeQuick { quick.requestLocation(); return }
        if activeStore == nil { openMain() }
        guard let store = activeStore else { return }
        store.presentedPanel = nil; if store.onboardingVisible { store.finishOnboarding() }; store.showCommand()
    }
    @objc func closeTab() {
        if let manager=BrowserNativeExtensionManagerWindow.active {manager.closeFrontmost();return}
        if let manager=ExtensionManagerWindowController.active {manager.closeFrontmost();return}
        if deferFullscreenCommand(perform: { [weak self] in self?.closeTab() }) { return }
        if let quick = activeQuick { quick.window?.performClose(nil); return }
        guard let window = activeBrowserWindow,let store = browserStore(in:window) else {return}
        if store.awaitingInitialMetadata {window.performClose(nil);return}
        if store.presentedPanel != nil {store.presentedPanel = nil;return}
        if store.primaryPeekView != nil {store.closePrimaryPeek();return}
        if store.pageEngine == .chromium, store.pageSource == nil { window.performClose(nil); return }
        func isLocal(_ id: UUID) -> Bool {
            (store.windowGroup?.presentation(tabID: id, in: store) ?? .owned) == .owned
        }
        let closingID = store.focusedID
        let splitSurvivors = store.splitLayout?.tabIDs.filter { $0 != closingID } ?? []
        let selection = store.tabSelectionGeneration
        let finishClose = { [weak self, weak window, weak store] in
            guard let self, let window, let store, !store.isShuttingDown, window.isVisible,
                  self.browserStore(in: window) === store, store.tabSelectionGeneration == selection else { return }
            if splitSurvivors.contains(where: { store.visiblePaneIDs.contains($0) && store.tab($0)?.url.isEmpty == false && isLocal($0) }) {
                return
            }
            let visibleTabs = store.extensionPopupProfileID == nil ? store.space.tabs : store.extensionPopupTabs
            guard let next = visibleTabs.first(where: { !$0.pinned && !$0.url.isEmpty && isLocal($0.id) }) else {
                window.performClose(nil)
                return
            }
            if store.focusedID.map(isLocal) != true {
                if store.extensionPopupProfileID == nil { store.select(next.id) }
                else { store.selectExtensionPopupTab(next.id) }
            }
        }
        if let closingID, isLocal(closingID) { store.close(closingID, afterClosing: finishClose) }
        else { finishClose() }
    }
    @objc func reopen() { guard activeQuick == nil, let store = activeStore, store.canModifyLocalMetadata, !store.profileUnavailable(store.activeProfileID) else { return }; store.reopenClosed() }
    @objc func reload() { activePageBackend?.navigate(.reload) }
    @objc func sidebar() {
        guard activeQuick == nil, let store = activeStore, store.extensionPopupProfileID == nil else { return }
        if deferFullscreenCommand(perform: { [weak self] in self?.sidebar() }) { return }
        store.sidebarVisible.toggle()
    }
    @objc func split() {
        guard activeQuick == nil else { return }
        if deferFullscreenCommand(perform: { [weak self] in self?.split() }) { return }
        activeStore?.toggleSplit()
    }
    @objc func pin() { if activeQuick == nil, let store = activeStore, store.canModifyLocalMetadata, !store.profileUnavailable(store.activeProfileID), let id = store.focusedID { store.togglePin(id) } }
    @objc func back() { activePageBackend?.navigate(.back) }
    @objc func forward() { activePageBackend?.navigate(.forward) }
    @objc func find() {
        if deferFullscreenCommand(documentBound: true, perform: { [weak self] in self?.find() }) { return }
        if let reader = nativeReaderSession(in: activeBrowserWindow) { reader.requestFind(); return }
        if let source = activeWebView, let reader = activeStore?.readerSession(for: source) { reader.requestFind(); return }
        if let quick = activeQuick { quick.state.showFind() } else { activeStore?.beginPageFind() }
    }
    func easelCanvas(in window: NSWindow?) -> EaselCanvasView? {
        guard let window, window.attachedSheet == nil, fullscreenTarget(in: window) == nil,
              let store = windows[window], store.primaryPeekView == nil, store.currentView == nil,
              let tabID = store.focusedID, store.easelContext(for: tabID) != nil,
              let content = window.contentView else { return nil }
        func find(_ view: NSView) -> EaselCanvasView? {
            if let canvas = view as? EaselCanvasView, canvas.store === store, canvas.tabID == tabID,
               canvas.window === window, !canvas.isHiddenOrHasHiddenAncestor, canvas.isCurrentPresentation { return canvas }
            for child in view.subviews { if let result = find(child) { return result } }
            return nil
        }
        return find(content)
    }
    @discardableResult func zoomEasel(_ amount: Double, in window: NSWindow?, reset: Bool = false) -> Bool {
        guard let canvas = easelCanvas(in: window) else { return false }
        canvas.setZoom(reset ? 1 : canvas.magnification + amount)
        return true
    }
    func zoom(_ amount: Double) {
        if let reader = nativeReaderSession(in: activeBrowserWindow) {
            guard amount.isFinite else { return }
            reader.reader.pageZoom = min(3, max(0.5, reader.reader.pageZoom + amount)); return
        }
        if zoomEasel(amount, in: activeBrowserWindow) { return }
        if let source = activeWebView { let web = activeStore?.readerSession(for: source)?.reader ?? source; web.pageZoom = min(3, max(0.5, web.pageZoom + amount)); return }
        guard amount.isFinite, let page = activePageBackend, let context = page.navigationSnapshot?.context,
              let factor = page.zoomFactor else { return }
        page.setZoomFactor(min(3, max(0.5, factor + amount)), expectedContext: context)
    }
    @objc func zoomIn() { zoom(0.1) }
    @objc func zoomOut() { zoom(-0.1) }
    @objc func resetZoom() {
        if let reader = nativeReaderSession(in: activeBrowserWindow) { reader.reader.pageZoom = 1; return }
        if zoomEasel(0, in: activeBrowserWindow, reset: true) { return }
        if let source = activeWebView { (activeStore?.readerSession(for: source)?.reader ?? source).pageZoom = 1; return }
        guard let page = activePageBackend, let context = page.navigationSnapshot?.context,
              page.zoomFactor != nil else { return }
        page.setZoomFactor(1, expectedContext: context)
    }
    func primaryForActive() -> BrowserStore {
        let owner = activeQuick?.windowOwner ?? activeBrowserWindow.flatMap { primaryOwners[$0] } ?? ensureNormalOwner()
        openPrimary(owner)
        return preferredPrimary(of: owner).flatMap { windows[$0] } ?? owner.store
    }
    @objc func showLibrary() { showLibrarySection() }
    @objc func showDownloads() { showLibrarySection(.downloads) }
    private func showLibrarySection(_ section: LibrarySection? = nil) {
        if deferFullscreenCommand(perform: { [weak self] in self?.showLibrarySection(section) }) { return }
        let profile = activeQuick.flatMap { $0.store.quickProfileID($0.pageID) }
        let store = primaryForActive()
        do {
            if let profile { try store.focusProfileSpace(profile) }
            if let section { store.librarySection = section }
            store.libraryVisible = true
        } catch { store.message = error.localizedDescription }
    }
    @objc func copyCurrentURL() { _ = copyActiveAddress(to: .general) }
    @objc func bookmark() {
        if pageEngine == .chromium { nativeBookmarkAction(in: activeBrowserWindow)?(); return }
        guard let store = activeStore, let web = activeWebView else { return }
        do { try store.bookmarkWebsite(web) } catch { store.message = error.localizedDescription }
    }
    @objc func settings() {
        if deferFullscreenCommand(perform: { [weak self] in self?.settings() }) { return }
        primaryForActive().settingsVisible = true
    }
    @objc func siteSearchSettings() { primaryForActive().presentedPanel = .siteSearch }
    @objc func linkRoutingSettings() { primaryForActive().presentedPanel = .links }
    @objc func websiteBoosts() {
        if let quick = activeQuick { quick.requestBoosts(); return }
        let web = activeStore?.presentedPanel == nil ? activeWebView : nil
        let store = primaryForActive()
        do { try store.requestBoostEditor(for: web) } catch { store.message = error.localizedDescription }
    }
    @objc func manageExtensions() {
        if let manager=BrowserNativeExtensionManagerWindow.active {manager.surface();return}
        if let manager=ExtensionManagerWindowController.active {manager.surface();return}
        guard let store=activeStore,let window=activeBrowserWindow else {return}
        store.requestExtensionManager(from:window,profileID:activeQuick.flatMap{store.quickProfileID($0.pageID)})
    }
    @objc func customize() {
        if deferFullscreenCommand(perform: { [weak self] in self?.customize() }) { return }
        primaryForActive().appearanceVisible = true
    }
    @objc func manageProfiles() {
        let owner = ensureNormalOwner()
        openPrimary(owner)
        guard let window = preferredPrimary(of: owner), let store = windows[window] else { return }
        store.commandVisible = false; store.onboardingVisible = false; store.profilesVisible = true
    }
    @objc func welcome() {
        let store = primaryForActive()
        if !store.isPrivate && store.savingEnabled { store.presentedPanel = nil; store.onboardingVisible = true }
    }
    @objc func checkUpdates() {
        guard updates.updatesEnabled else { return }
        primaryForActive().showUpdates(using: updates)
    }
}
