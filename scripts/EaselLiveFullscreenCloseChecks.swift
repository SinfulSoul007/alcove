import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum FullscreenCloseError: Error { case timeout(String), fixture }

@main struct EaselLiveFullscreenCloseChecks {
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
            guard let canvas = delegate.easelCanvas(in: window) else { throw FullscreenCloseError.fixture }
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            try await require("actual child documents") {
                for web in pages {
                    if web.isLoading { return false }
                    if (try? await web.evaluateJavaScript("window.ownedDocument")) as? String == nil { return false }
                }
                return true
            }
            let web = pages[0], ids = pages.map { store.liveCaptureID(for: $0)! }, documents = pages.map { store.documentIdentity(for: $0) }
            check(pages.allSatisfy { $0.configuration.preferences.isElementFullscreenEnabled && $0.navigationDelegate === store }, "\(scope) uses production configured and registered live pages")
            let focusAccepted = window.makeFirstResponder(web)
            guard let point = try await web.evaluateJavaScript("(()=>{const r=enter.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()") as? [String: Double], let x = point["x"], let y = point["y"] else { throw FullscreenCloseError.fixture }
            let local = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), location = web.convert(local, to: nil)
            var target = window.contentView.flatMap { content in content.superview.map { content.hitTest($0.convert(location, from: nil)) } } ?? nil
            var ancestors: [String] = []
            while let view = target, ancestors.count < 12 { ancestors.append(String(describing: type(of: view))); target = view.superview }
            print("OWNED_FULLSCREEN_TARGET", scope, "focus", focusAccepted, "active", NSApp.isActive, "key", window.isKeyWindow,
                  "web", web.frame, web.bounds, web.visibleRect, "canvas", canvas.frame, canvas.documentVisibleRect,
                  "point", local, location, "ancestors", ancestors)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 8, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0) else { throw FullscreenCloseError.fixture }
                NSApp.postEvent(event, atStart: false)
            }
            do {
                try await require("genuine captured page fullscreen") {
                    web.fullscreenState == .inFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true
                }
            } catch {
                print("OWNED_FULLSCREEN_ENTRY_STATE", web.fullscreenState.rawValue,
                      (try? await web.evaluateJavaScript("JSON.stringify({click:window.ownedClick,result:window.entry,focus:document.hasFocus(),enabled:document.fullscreenEnabled})")) ?? "unavailable")
                throw error
            }
            let trusted = (try? await web.evaluateJavaScript("window.ownedClick?.trusted===true&&window.ownedClick?.active===true")) as? Bool == true
            check(trusted && web.window !== window, "\(scope) a trusted native click enters genuine WebKit fullscreen")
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
        print("Easel live fullscreen close checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
