import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum ItemFullscreenError: Error { case timeout(String), fixture }

/// Lifecycle-only: fullscreen begins through WKWebView's native JavaScript API.
/// Trusted activating mouse entry is a separate, still unqualified input gate.
@main struct EaselLiveItemFullscreenChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned item fullscreen fixture:", error); exit(1) }
        }
        NSApplication.shared.run()
        print("FAIL: Fullscreen close event loop ended before its summary"); exit(1)
    }

    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_CLOSE_URL"], let address = URL(string: value) else { throw ItemFullscreenError.fixture }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 15, _ condition: () async -> Bool) async -> Bool {
            let end = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw ItemFullscreenError.timeout(label) }
        }
        func shortcut(_ window: NSWindow) -> Bool {
            guard NSApp.isActive, window.isKeyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        func exercise(isPrivate: Bool, failedSave: Bool = false) async throws {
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
                  let store = delegate.windows[window] else { throw ItemFullscreenError.fixture }
            defer {
                for owned in Array(delegate.windows.keys) { owned.contentView = nil; owned.close() }
                owner.shutdown(); writer.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            let scope = (isPrivate ? "Private" : "Normal") + (failedSave ? " failed-save" : " delete")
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
            guard let canvas = delegate.easelCanvas(in: window) else { throw ItemFullscreenError.fixture }
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            do {
                try await require("actual live item documents") {
                    for web in pages { if web.isLoading { return false }; if (try? await web.evaluateJavaScript("window.ownedDocument")) as? String == nil { return false } }
                    return true
                }
            } catch {
                print("OWNED_ITEM_SETUP_TIMEOUT", scope, "active", NSApp.isActive, "keyWindow", window.isKeyWindow,
                      "uptime", ProcessInfo.processInfo.systemUptime)
                for (index, web) in pages.enumerated() {
                    print("OWNED_ITEM_SETUP_PAGE", index, "loading", web.isLoading, "url", web.url?.absoluteString ?? "nil",
                          "window", web.window?.windowNumber ?? -1, "frame", NSStringFromRect(web.frame), "bounds", NSStringFromRect(web.bounds),
                          "registered", store.liveCaptureID(for: web) != nil, "delegateOwned", web.navigationDelegate === store)
                }
                throw error
            }
            let web = pages[0], sibling = pages[1], id = store.liveCaptureID(for: pages[0])!, siblingID = store.liveCaptureID(for: pages[1])!
            let document = store.documentIdentity(for: web), siblingDocument = store.documentIdentity(for: sibling)
            let siblingToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            let original = store.easelContext(for: tab)!.easel, assets = try store.easelAssets(for: store.profileID(for: tab)!)
            _ = try await web.callAsyncJavaScript("await document.getElementById('element').requestFullscreen();return true;", contentWorld: .page)
            try await require("actual borrowed item fullscreen") { web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true }
            let presentationWindow = web.window
            check(presentationWindow !== window && web.navigationDelegate === store,
                  "\(scope) begins with a real registered item borrowed into native fullscreen")
            writer.flush(); let saved = isPrivate ? nil : try Data(contentsOf: writer.sessionURL)
            if failedSave { writer.vault = MetadataStore(url: root, key: key) }
            canvas.select(items[0].id)
            let accepted = canvas.deleteSelected()
            check(accepted && store.easelContext(for: tab)?.easel == original && store.views[id] === web,
                  "\(scope) accepts deletion while keeping its saved card and host until fullscreen returns")
            let completed = await eventually(seconds: 6) {
                if failedSave { return !canvas.hasPendingSelectionEdit && !writer.savingEnabled }
                return !canvas.hasPendingSelectionEdit && store.views[id] == nil && store.easelContext(for: tab)?.easel.items.contains(where: { $0.id == items[0].id }) == false
            }
            check(completed, "\(scope) completes its deferred edit or reports its actual save failure")
            print("ITEM_EDIT_RETURN_OBSERVATION", scope, "saving", writer.savingEnabled, "state", web.fullscreenState.rawValue,
                  "borrowed", (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed ?? false, "message", store.message ?? "none")
            let physicallyReturned = await eventually(seconds: 6) {
                web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true
            }
            check(physicallyReturned && presentationWindow?.isVisible == false,
                  "\(scope) physically returns the borrowed view before saved card publication")
            check(failedSave ? store.easelContext(for: tab)?.easel == original : store.easelContext(for: tab)?.easel.items.contains(where: { $0.id == items[0].id }) == false,
                  "\(scope) publishes only a successfully saved item deletion")
            check(failedSave ? store.views[id] === web && store.documentIdentity(for: web) === document && store.liveCapturePage(id)?.host?.isCurrentMount == true :
                store.liveCapturePage(id) == nil && web.navigationDelegate == nil && web.uiDelegate == nil && web.superview == nil,
                  "\(scope) preserves the exact document on failure and detaches it after success")
            let keptToken = try await sibling.evaluateJavaScript("window.ownedDocument") as? String
            check(store.views[siblingID] === sibling && store.documentIdentity(for: sibling) === siblingDocument && keptToken == siblingToken,
                  "\(scope) preserves its sibling's actual document and webpage state")
            check(window.isVisible && store.tab(tab) != nil && NSApp.isRunning,
                  "\(scope) keeps the owning Easel and browser window open")
            check(try assets.read(items[0].content.previewAssetID!) == raster.data,
                  "\(scope) retains the original protected offline preview")
            if failedSave {
                check(try Data(contentsOf: writer.sessionURL) == saved && canvas.undoManager?.canUndo == false,
                      "\(scope) a failed save changes neither protected bytes nor native Undo history")
            } else {
                canvas.undoManager?.undo()
                check(store.easelContext(for: tab)?.easel.items.contains(items[0]) == true && store.liveCapturePage(for: EaselLivePageKey(tabID: tab, itemID: items[0].id)) == nil,
                      "\(scope) Undo restores the saved item without automatically playing it")
            }
            if isPrivate { check(!FileManager.default.fileExists(atPath: root.path), "\(scope) never writes normal saved files") }
            else { check(try Data(contentsOf: writer.sessionURL).range(of: Data("Owned fullscreen item board".utf8)) == nil, "\(scope) normal saved data remains protected") }
            if let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in fullscreen.exitForRetirement { continuation.resume(returning: $0) } }
                guard restored else { throw ItemFullscreenError.timeout("owned item cleanup") }
            }
            try await store.retireEaselLivePages(tabID: tab)
            withExtendedLifetime((delegate, owner, canvas)) {}
        }
        try await exercise(isPrivate: true)
        try await exercise(isPrivate: false)
        try await exercise(isPrivate: false, failedSave: true)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live item fullscreen checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
