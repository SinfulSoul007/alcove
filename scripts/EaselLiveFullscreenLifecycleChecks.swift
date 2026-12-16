import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum FullscreenCloseError: Error { case timeout(String), fixture }

/// The navigation and lifecycle runners start two real pages concurrently.
/// A timeout must not trigger an extra WebKit request or expose a page token.
@MainActor final class OwnedEaselDocumentReadiness {
    private struct Phase: Equatable {
        let loading, documentChanged, committed: Bool
    }
    private var phases: [Int: Phase] = [:]
    private let scope: String
    private let store: BrowserStore
    private let pages: [WKWebView]
    private let initialDocuments: [NSUUID]
    private var lastProbe: [ObjectIdentifier: String] = [:]
    private var scriptCalls: [ObjectIdentifier: Int] = [:]
    private var polls = 0

    static func mark(_ event: String, scope: String) {
        print("EASEL_PAIR", Int64(Date().timeIntervalSince1970 * 1000), scope, event)
    }

    init(_ pages: [WKWebView], store: BrowserStore, scope: String) {
        self.scope = scope
        self.store = store
        self.pages = pages
        initialDocuments = pages.map { store.documentIdentity(for: $0) }
    }

    // These snapshots are taken on the existing polling loop. No page scripts,
    // extra navigations or logging of document identifiers are needed.
    private func observePhases() {
        for (index, web) in pages.enumerated() {
            let phase = Phase(loading: web.isLoading,
                              documentChanged: store.documentIdentity(for: web) !== initialDocuments[index],
                              committed: web.backForwardList.currentItem != nil)
            guard phases[index] != phase else { continue }
            phases[index] = phase
            print("EASEL_DOCUMENT_PHASE", Int64(Date().timeIntervalSince1970 * 1000), scope,
                  "page", index, "loading", phase.loading,
                  "documentChanged", phase.documentChanged, "committed", phase.committed)
        }
    }

    func ready() async -> Bool {
        polls += 1
        observePhases()
        // WebKit launches these documents independently. Do not send a script
        // to an already-loaded sibling on every poll of a provisional load.
        if pages.contains(where: \.isLoading) {
            for web in pages {
                lastProbe[ObjectIdentifier(web)] = web.isLoading ? "loading" : "waiting-for-sibling"
            }
            return false
        }
        for web in pages {
            let id = ObjectIdentifier(web)
            if web.isLoading { lastProbe[id] = "loading"; return false }
            do {
                scriptCalls[id, default: 0] += 1
                guard try await web.evaluateJavaScript("window.ownedDocument") is String else {
                    lastProbe[id] = "missing-token"
                    return false
                }
                lastProbe[id] = "ready"
            } catch {
                let failure = error as NSError
                lastProbe[id] = "\(failure.domain)/\(failure.code)"
                return false
            }
        }
        // Either page can start another navigation across an await.
        return !pages.contains(where: \.isLoading)
    }

    func reportTimeout(window: NSWindow, address: URL) {
        Self.mark("timeout", scope: scope)
        observePhases()
        for (index, web) in pages.enumerated() {
            let id = ObjectIdentifier(web)
            let record = store.liveCaptureID(for: web).flatMap { store.liveCapturePage($0) }
            let protection = store.websiteProtectionTickets.values.first { $0.source.web === web && $0.isPending }
            let preparing = store.extensionNavigationTickets.values.contains { $0.source.web === web }
            print("EASEL_DOCUMENT_TIMEOUT", scope, "page", index, "polls", polls,
                  "lastProbe", lastProbe[id] ?? "not-reached", "scripts", scriptCalls[id, default: 0], "loading", web.isLoading,
                  "progress", web.estimatedProgress, "url", web.url == nil ? "none" : (web.url == address ? "fixture" : "other"),
                  "documentChanged", store.documentIdentity(for: web) !== initialDocuments[index],
                  "committed", web.backForwardList.currentItem?.url == address,
                  "finished", record?.initialScrollPending == false, "mounted", record?.host?.isCurrentMount == true,
                  "visible", !web.isHiddenOrHasHiddenAncestor && !web.visibleRect.isEmpty,
                  "inWindow", web.window === window, "delegate", web.navigationDelegate === store,
                  "protectionPending", protection != nil, "warning", protection?.assessment != nil,
                  "extensionPending", preparing, "extensionFailed", store.extensionNavigationProblem?.source.web === web,
                  "loadFailed", store.navigationFailureNotice?.web === web, "processRecovery", store.websiteProcessRecoveries[id] != nil)
        }
    }
}

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLiveFullscreenLifecycleChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned fullscreen close fixture:", error); exit(1) }
        }
        NSApplication.shared.run()
        print("FAIL: Fullscreen close event loop ended before its summary"); exit(1)
    }

    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw FullscreenCloseError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw FullscreenCloseError.timeout(label) }
        }
        func shortcut(_ window: NSWindow) -> Bool {
            guard NSApp.isActive, window.isKeyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        func exercise(isPrivate: Bool, pinned: Bool, command: Bool = false, lastWindow: Bool = false,
                      failedSave: Bool = false, cancel: Bool = false) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.FullscreenClose." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let writer = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate, "Private fullscreen requested a metadata key"); return key
            })
            writer.preferences.onboardingCompleted = true; writer.onboardingVisible = false
            writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false
            writer.preferences.automaticUpdateChecks = false
            if !isPrivate { try websites.register(try writer.createProfile(name: "Owned fullscreen close")) }
            let delegate = AppDelegate(), owner = delegate.makeOwner(writer)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key,
                  let store = delegate.windows[window] else { throw FullscreenCloseError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            let scope = (isPrivate ? "Private" : "Normal") + (pinned ? " pinned" : " unpinned") +
                (command ? " CmdW" : " direct") + (lastWindow ? " last-window" : " survivor") +
                (failedSave ? " failed-save" : "") + (cancel ? " newer-action" : "")
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Owned fullscreen board")
            var items: [EaselItem] = []
            for offset in 0..<2 {
                let image = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned fullscreen", liveGeometry: geometry)
                let item = try EaselItem(id: image.id, frame: EaselFrame(x: 45 + Double(offset) * 650, y: 40, width: 620, height: 490), content: image.content)
                _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(item)])
                items.append(item)
            }
            if !pinned { store.togglePin(tab) }
            let survivor = lastWindow ? nil : store.newTab(url: address, activate: false)
            store.select(tab); window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("actual active browser canvas") { NSApp.isActive && window.isKeyWindow && delegate.easelCanvas(in: window) != nil }
            window.contentView?.layoutSubtreeIfNeeded()
            guard let canvas = delegate.easelCanvas(in: window) else { throw FullscreenCloseError.fixture }
            OwnedEaselDocumentReadiness.mark("begin", scope: scope)
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            let readiness = OwnedEaselDocumentReadiness(pages, store: store, scope: scope)
            do {
                try await require("actual child documents") { await readiness.ready() }
                OwnedEaselDocumentReadiness.mark("ready", scope: scope)
            } catch {
                readiness.reportTimeout(window: window, address: address)
                throw error
            }
            let web = pages[0], ids = pages.map { store.liveCaptureID(for: $0)! }, documents = pages.map { store.documentIdentity(for: $0) }
            check(pages.allSatisfy { $0.configuration.preferences.isElementFullscreenEnabled && $0.navigationDelegate === store }, "\(scope) uses production configured and registered live pages")
            _ = try await web.callAsyncJavaScript("""
                await document.getElementById('element').requestFullscreen();
                return true;
                """, contentWorld: .page)
            try await require("actual WebKit fullscreen through the native API") {
                web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true
            }
            check(web.window !== window, "\(scope) the native API enters actual WebKit fullscreen with a borrowed view")
            let presentationWindow = web.window
            writer.flush(); let saved = isPrivate ? nil : try Data(contentsOf: writer.sessionURL)
            if failedSave { writer.vault = MetadataStore(url: root, key: key) }
            var callbacks = 0
            let accepted: Bool
            if command { accepted = shortcut(NSApp.keyWindow ?? window) }
            else { accepted = true; store.close(tab, afterClosing: { callbacks += 1 }) }
            if cancel { store.update(tab) { $0.customTitle = "Newer fullscreen action" } }
            check(accepted && window.isVisible && store.tab(tab) != nil && zip(ids, pages).allSatisfy { store.views[$0.0] === $0.1 }, "\(scope) the accepted close keeps the parent and every native child until return")
            let completed = await eventually(seconds: 6) {
                if failedSave { return !writer.savingEnabled && writer.easelTabCloseRequests[tab] == nil }
                if cancel { return writer.easelTabCloseRequests[tab] == nil }
                return ids.allSatisfy { store.views[$0] == nil && store.liveCapturePage($0) == nil }
            }
            let preserves = failedSave || cancel
            check(completed && (command || callbacks == (preserves ? 0 : 1)), "\(scope) the operation completes only after its owned lifecycle finishes")
            check(cancel ? web.fullscreenState == .inFullscreen : web.fullscreenState == .notInFullscreen &&
                (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true && presentationWindow?.isVisible == false,
                "\(scope) native fullscreen ownership matches the accepted or cancelled request")
            check(preserves ? store.tab(tab) != nil && (!cancel || store.tab(tab)?.customTitle == "Newer fullscreen action") :
                (pinned ? store.tab(tab)?.pinned == true : store.tab(tab) == nil), "\(scope) the parent keeps the expected pin or newer action")
            check(preserves ? zip(ids, pages).allSatisfy { store.views[$0.0] === $0.1 } && zip(pages, documents).allSatisfy { store.documentIdentity(for: $0.0) === $0.1 } :
                pages.allSatisfy { $0.navigationDelegate == nil && $0.uiDelegate == nil && $0.superview == nil }, "\(scope) exact child documents are preserved on cancellation and detached after closing")
            check(NSApp.isRunning && (command && lastWindow && !preserves ? !window.isVisible : window.isVisible) &&
                (survivor.map { store.tab($0) != nil } ?? true), "\(scope) CmdW preserves other tabs and closes an empty window while the application keeps running")
            if isPrivate { check(!FileManager.default.fileExists(atPath: root.path), "\(scope) private fullscreen closure creates no normal metadata") }
            else {
                let after = try Data(contentsOf: writer.sessionURL)
                check(failedSave ? after == saved : after.range(of: Data("Owned fullscreen board".utf8)) == nil, "\(scope) normal saved data stays protected and failed writes preserve earlier bytes")
            }
            // Failure diagnostics must still return WebKit's actual borrowed view
            // before disposing of this fixture's owned window and profile.
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw FullscreenCloseError.timeout("fixture fullscreen cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            withExtendedLifetime((delegate, owner, canvas)) {}
        }
        try await exercise(isPrivate: true, pinned: true)
        try await exercise(isPrivate: false, pinned: false)
        try await exercise(isPrivate: true, pinned: false, command: true)
        try await exercise(isPrivate: false, pinned: true, command: true, lastWindow: true)
        try await exercise(isPrivate: false, pinned: false, failedSave: true)
        try await exercise(isPrivate: true, pinned: false, cancel: true)
        for ordinary in [false, true] {
            let store = BrowserStore(isPrivate: true)
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false; store.preferences.automaticUpdateChecks = false
            let delegate = AppDelegate(), owner = delegate.makeOwner(store)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key else { throw FullscreenCloseError.fixture }
            if ordinary { _ = store.newTab(url: address) }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("ordinary CmdW active window") { NSApp.isActive && window.isKeyWindow }
            let accepted = shortcut(window), closed = await eventually { !window.isVisible }
            check(accepted && closed, "\(ordinary ? "Last ordinary tab" : "Empty browser window") closes through the real native CmdW menu")
            check(NSApp.isRunning && delegate.windows[window] == nil, "Closing the final browser window leaves the application running")
            owner.shutdown(); store.shutdown()
        }
        guard await websites.cleanup() else { exit(1) }
        print("Easel live fullscreen lifecycle checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
