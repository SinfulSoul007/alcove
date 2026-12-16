import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum ItemNavigationError: Error { case timeout(String), fixture }

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLiveItemNavigationChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned item navigation fixture:", error); exit(1) }
        }
        NSApplication.shared.run()
        print("FAIL: Fullscreen close event loop ended before its summary"); exit(1)
    }

    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw ItemNavigationError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw ItemNavigationError.timeout(label) }
        }
        func exercise(isPrivate: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.ItemFullscreen." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let writer = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate); return key
            })
            writer.preferences.onboardingCompleted = true; writer.onboardingVisible = false
            writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false; writer.preferences.automaticUpdateChecks = false
            if !isPrivate { try websites.register(try writer.createProfile(name: "Owned fullscreen item")) }
            let delegate = AppDelegate(), owner = delegate.makeOwner(writer)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key,
                  let store = delegate.windows[window] else { throw ItemNavigationError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            let scope = (isPrivate ? "Private" : "Normal") + " newer-navigation"
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Owned fullscreen item board")
            var items: [EaselItem] = []
            for offset in 0..<2 {
                let added = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned fullscreen item", liveGeometry: geometry)
                let item = try EaselItem(id: added.id, frame: EaselFrame(x: 45 + Double(offset) * 650, y: 40, width: 620, height: 490), content: added.content)
                _ = try store.editEasel(in: tab, expectedRevision: store.easelContext(for: tab)!.easel.revision, edits: [.replace(item)])
                items.append(item)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate()
            try await require("actual active item canvas") { NSApp.isActive && window.isKeyWindow && delegate.easelCanvas(in: window) != nil }
            window.contentView?.layoutSubtreeIfNeeded()
            guard let canvas = delegate.easelCanvas(in: window) else { throw ItemNavigationError.fixture }
            OwnedEaselDocumentReadiness.mark("begin", scope: scope)
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            let readiness = OwnedEaselDocumentReadiness(pages, store: store, scope: scope)
            do {
                try await require("actual live item documents") { await readiness.ready() }
                OwnedEaselDocumentReadiness.mark("ready", scope: scope)
            } catch {
                readiness.reportTimeout(window: window, address: address)
                throw error
            }
            let web = pages[0], sibling = pages[1], id = store.liveCaptureID(for: pages[0])!, siblingID = store.liveCaptureID(for: pages[1])!
            let document = store.documentIdentity(for: web), siblingDocument = store.documentIdentity(for: sibling)
            let originalToken = try await web.evaluateJavaScript("window.ownedDocument") as? String
            let siblingToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            let original = store.easelContext(for: tab)!.easel, assets = try store.easelAssets(for: store.profileID(for: tab)!)
            _ = try await web.callAsyncJavaScript("await document.getElementById('element').requestFullscreen();return true;", contentWorld: .page)
            try await require("actual borrowed item fullscreen") { web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true }
            let presentationWindow = web.window
            check(presentationWindow !== window && web.navigationDelegate === store,
                  "\(scope) begins with a real registered item borrowed into native fullscreen")
            writer.flush()
            canvas.select(items[0].id)
            let accepted = canvas.deleteSelected()
            check(accepted && canvas.hasPendingSelectionEdit && store.easelContext(for: tab)?.easel == original,
                  "\(scope) exposes a pending edit while retaining the original saved board")
            // Real browser navigation request and an actual owned HTTP load.
            // No manually delivered navigation callback or DOM click is used.
            let newerURL = address.appendingPathComponent("owned-newer-navigation")
            store.loadWebsite(web, to: newerURL)
            let completed = await eventually(seconds: 6) {
                guard !canvas.hasPendingSelectionEdit, !web.isLoading, web.url == newerURL else { return false }
                let value = (try? await web.evaluateJavaScript("window.ownedDocument")) as? String
                return value != nil && value != originalToken
            }
            check(completed, "\(scope) completes the newer real browser navigation")
            let navigationToken = (try? await web.evaluateJavaScript("window.ownedDocument")) as? String
            check(store.views[id] === web && store.documentIdentity(for: web) !== document && navigationToken != nil && navigationToken != originalToken,
                  "\(scope) preserves the actual newly loaded document in its original registered page")
            check(web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true && presentationWindow?.isVisible == false,
                  "\(scope) returns native fullscreen for the accepted newer navigation")
            check(store.easelContext(for: tab)?.easel == original && canvas.undoManager?.canUndo == false,
                  "\(scope) the superseded deletion changes neither the saved card nor Undo history")
            let keptToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument && keptToken == siblingToken,
                  "\(scope) preserves its sibling's real document and state")
            check(window.isVisible && store.tab(tab) != nil && NSApp.isRunning,
                  "\(scope) keeps the owning Easel and browser window open")
            check(try assets.read(items[0].content.previewAssetID!) == raster.data,
                  "\(scope) retains the protected offline preview")
            check(store.liveCapturePage(id)?.host?.isCurrentMount == true && web.navigationDelegate === store && web.uiDelegate === store,
                  "\(scope) retains the exact owned native host and browser callbacks")
            if isPrivate { check(!FileManager.default.fileExists(atPath: root.path), "\(scope) creates no normal saved files") }
            else { check(try Data(contentsOf: writer.sessionURL).range(of: Data("Owned fullscreen item board".utf8)) == nil, "\(scope) keeps normal saved data protected") }
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw ItemNavigationError.timeout("owned cancellation cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            withExtendedLifetime((delegate, owner, canvas)) {}
        }
        try await exercise(isPrivate: true)
        try await exercise(isPrivate: false)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live item navigation checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
