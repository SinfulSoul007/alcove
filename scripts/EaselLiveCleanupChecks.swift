import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveCleanupFixtureError: Error { case timeout(String) }

/// Real audio, registered children and browser cleanup. Media preparation uses
/// webpage APIs, not physical user input or substitute playback-state values.
@main struct EaselLiveCleanupChecks {
    @MainActor static var waitPhase = "setup"
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned live cleanup fixture:", String(describing: error)); exit(1) }
        }
        app.run(); print("FAIL: Live cleanup event loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if await condition() { return }; try await Task.sleep(for: .milliseconds(15)) }
            throw LiveCleanupFixtureError.timeout(waitPhase)
        }
        func state(_ web: WKWebView) async -> WKMediaPlaybackState {
            await withCheckedContinuation { reply in web.requestMediaPlaybackState { reply.resume(returning: $0) } }
        }
        func play(_ web: WKWebView) async throws {
            _ = try await web.callAsyncJavaScript("const a=document.getElementById('player'); a.volume=0; await a.play(); return true;", contentWorld: .page)
            try await wait { await state(web) == .playing }
        }
        func pause(_ web: WKWebView) async throws {
            await withCheckedContinuation { reply in web.pauseAllMediaPlayback { reply.resume() } }
            try await wait { await state(web) != .playing }
        }
        func suspend(_ web: WKWebView, _ value: Bool) async {
            await withCheckedContinuation { reply in web.setAllMediaPlaybackSuspended(value) { reply.resume() } }
        }
        func exercise(isPrivate: Bool, archive: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveCleanup." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate, "Private cleanup requested a normal key"); return key
            })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.archiveAfterDays = 0; store.preferences.suspendTabs = false
            let profile: UUID
            if isPrivate { profile = BrowserProfile.defaultID }
            else { profile = try store.createProfile(name: "Owned cleanup Alpha"); try websites.register(profile) }
            let owner = isPrivate ? nil : BrowserWindowOwner(store: store), lease = try owner?.acquirePrimaryStore().lease
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var movedWindow: NSWindow?, movedLease: UUID?
            defer {
                window.contentView = nil; window.close(); movedWindow?.contentView = nil; movedWindow?.close()
                if let movedLease { owner?.release(movedLease) }; if let lease { owner?.release(lease) }
                store.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            let scope = isPrivate ? "Private Clear Today" : (archive ? "Normal automatic archive" : "Normal shared-window Clear Today")
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            func board(_ title: String, count: Int) async throws -> (tab: UUID, canvas: EaselCanvasView, items: [EaselItem], pages: [WKWebView]) {
                let tab = try store.createEasel(title: title)
                store.togglePin(tab)
                var items: [EaselItem] = []
                for _ in 0..<count {
                    items.append(try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned cleanup player", liveGeometry: geometry))
                }
                let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
                let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
                try await wait { pages.allSatisfy { !$0.isLoading && $0.url == address } }
                return (tab, canvas, items, pages)
            }
            let playing = try await board("Playing board", count: 2)
            try await play(playing.pages[0]); try await play(playing.pages[1]); try await pause(playing.pages[0])
            let playingIDs = playing.pages.map { store.liveCaptureID(for: $0)! }
            let definition = store.easelContext(for: playing.tab)!.easel
            let idle = try await board("Idle board", count: 1)
            try await play(idle.pages[0]); try await pause(idle.pages[0])
            let idleID = store.liveCaptureID(for: idle.pages[0])!
            let ordinary = store.newTab(url: address.appendingPathComponent("idle")), ordinaryWeb = store.view(for: ordinary)
            let ordinaryHost = EdgeToEdgeWebHost(frame: window.contentLayoutRect)
            WebPane(webView: ordinaryWeb, store: store).mount(in: ordinaryHost)
            window.contentView = ordinaryHost; window.orderFrontRegardless(); ordinaryHost.layoutSubtreeIfNeeded()
            waitPhase = scope + " ordinary DOM"
            try await wait {
                guard !ordinaryWeb.isLoading, ordinaryWeb.url == address.appendingPathComponent("idle") else { return false }
                return (try? await ordinaryWeb.evaluateJavaScript("document.getElementById('player') !== null")) as? Bool == true
            }
            // Establish a native media session before measuring its paused state.
            waitPhase = scope + " ordinary media preparation"
            try await play(ordinaryWeb); try await pause(ordinaryWeb)
            let ordinaryIdleState = await state(ordinaryWeb)
            check(ordinaryIdleState == .paused || ordinaryIdleState == .none, "\(scope) prepares an actually idle ordinary webpage through native Pause")
            waitPhase = scope + " capture cleanup"
            var betaTab: UUID?, betaPage: WKWebView?, betaID: UUID?, betaCanvas: EaselCanvasView?
            if !isPrivate {
                let beta = try store.createProfile(name: "Owned cleanup Beta"); try websites.register(beta)
                let other = try await board("Other profile player", count: 1)
                betaTab = other.tab; betaPage = other.pages[0]; betaID = store.liveCaptureID(for: other.pages[0]); betaCanvas = other.canvas
                try await play(other.pages[0]); _ = store.newTab()
                store.update(other.tab) { $0.lastAccessed = .distantPast }
                try store.focusProfileSpace(profile)
            }
            let pinned = try store.createEasel(title: "Kept pinned board")
            let foreground = store.newTab()
            window.contentView = NSView(frame: window.contentLayoutRect)
            var playerOwner = store
            if !isPrivate, !archive, let owner {
                let acquired = try owner.acquirePrimaryStore(copying: store, focus: false, claimSelection: false)
                movedLease = acquired.lease; playerOwner = acquired.store; playerOwner.onboardingVisible = false
                playerOwner.select(playing.tab)
                let destinationWindow = NSWindow(contentRect: window.contentLayoutRect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
                destinationWindow.isReleasedWhenClosed = false; movedWindow = destinationWindow
                let movedCanvas = EaselCanvasView(store: playerOwner, tabID: playing.tab); movedCanvas.frame = destinationWindow.contentLayoutRect; destinationWindow.contentView = movedCanvas; destinationWindow.orderFrontRegardless()
                _ = playerOwner.newTab(); destinationWindow.contentView = NSView(frame: destinationWindow.contentLayoutRect)
            }
            for tab in [playing.tab, idle.tab, ordinary] { store.update(tab) { $0.lastAccessed = .distantPast } }
            // Qualify the actual background sessions after their final mount.
            // Stock WebKit may reset playback status while visibility changes.
            for web in [playing.pages[0], playing.pages[1], idle.pages[0], ordinaryWeb] + (betaPage.map { [$0] } ?? []) {
                try await wait {
                    (try? await web.evaluateJavaScript("document.visibilityState")) as? String == "hidden"
                }
            }
            for web in [playing.pages[0], idle.pages[0], ordinaryWeb] { try await play(web); try await pause(web) }
            try await play(playing.pages[1])
            if let betaPage { try await play(betaPage) }
            let firstState = await state(playing.pages[0]), secondState = await state(playing.pages[1])
            check(firstState != .playing && secondState == .playing && playerOwner.views[playingIDs[1]] === playing.pages[1], "\(scope) begins with an actually playing background child and an independently paused sibling")
            func cleanup() async throws {
                if archive { store.preferences.archiveAfterDays = 1; store.archiveOldTabs(); try await wait { !store.archivingOldTabs } }
                else { store.clearTodayTabs(); try await wait { !store.clearingToday } }
            }
            try await cleanup()
            let retainedState = await state(playing.pages[1])
            check(store.tab(playing.tab) != nil && playerOwner.views[playingIDs[1]] === playing.pages[1] && retainedState == .playing, "\(scope) preserves a parent whose real child is still playing")
            check(playerOwner.views[playingIDs[0]] === playing.pages[0] && playerOwner.easelContext(for: playing.tab)?.easel == definition, "\(scope) preserves every sibling and saved definition while one capture plays")
            try await wait { store.tab(idle.tab) == nil && store.pageStores.allSatisfy { $0.views[idleID] == nil } }
            check(store.tab(idle.tab) == nil && store.pageStores.allSatisfy { $0.liveCapturePage(idleID) == nil }, "\(scope) closes an idle captured board through normal child retirement")
            check(store.tab(ordinary) == nil && store.tab(foreground) != nil, "\(scope) still removes an ordinary idle tab and keeps the selected empty tab")
            check(store.tab(pinned)?.pinned == true, "\(scope) preserves an ordinary pinned Easel")
            let records = archive ? store.library(for: profile).archive : store.library(for: profile).closedTabs
            check(records.contains { $0.id == idle.tab } && records.contains { $0.id == ordinary } && !records.contains { $0.id == playing.tab }, "\(scope) records only the eligible idle tabs in its existing history")
            await suspend(playing.pages[1], true)
            try await wait { await state(playing.pages[1]) == .suspended }
            check(await state(playing.pages[1]) == .suspended, "\(scope) observes actual native media suspension independently of Pause")
            try await cleanup()
            check(store.tab(playing.tab) != nil && playerOwner.views[playingIDs[1]] === playing.pages[1], "\(scope) retains a parent while any real capture has suspended playback")
            await suspend(playing.pages[1], false); try await play(playing.pages[1])
            if let betaTab, let betaPage, let betaID {
                let betaState = await state(betaPage)
                check(store.tab(betaTab) != nil && store.views[betaID] === betaPage && betaState == .playing, "\(scope) preserves the other profile's actual background player")
            }
            try await pause(playing.pages[1]); try await cleanup()
            try await wait { store.tab(playing.tab) == nil && store.pageStores.allSatisfy { owner in playingIDs.allSatisfy { owner.views[$0] == nil } } }
            check(store.tab(playing.tab) == nil && store.pageStores.allSatisfy { owner in playingIDs.allSatisfy { owner.liveCapturePage($0) == nil } }, "\(scope) can close the same board after every child is actually paused")
            let saved = store.library(for: profile).easels?.first { $0.id == definition.id }
            let asset = try store.easelAssets(for: profile).read(playing.items[0].content.previewAssetID!)
            check(saved == definition && asset == raster.data, "\(scope) retains the closed board's protected offline definition and preview")
            let protected = isPrivate ? !FileManager.default.fileExists(atPath: root.path) : !(try Data(contentsOf: store.sessionURL)).contains(Data(address.absoluteString.utf8))
            check(protected, "\(scope) preserves private or encrypted storage during cleanup")
            if !archive {
                let documentRace = try await board("Pending document query", count: 1)
                let raceWeb = documentRace.pages[0], raceID = store.liveCaptureID(for: raceWeb)!
                store.clearTodayTabs()
                check(store.clearingToday, "\(scope) actually waits for the capture's native playback reply")
                store.invalidateDocumentIdentity(for: raceWeb)
                try await wait { !store.clearingToday }
                check(store.tab(documentRace.tab) != nil && store.views[raceID] === raceWeb, "\(scope) an old media query cannot close a newly invalidated capture document")
                let inventoryRace = try await board("Pending child query", count: 2)
                let replayKey = EaselLivePageKey(tabID: inventoryRace.tab, itemID: inventoryRace.items[1].id)
                let priorID = store.liveCaptureID(for: inventoryRace.pages[1])!
                _ = await store.stopEaselCapture(replayKey)
                store.clearTodayTabs()
                check(store.clearingToday, "\(scope) captures the original live-child set before its native replies")
                let newChild = try store.playEaselCapture(replayKey, in: inventoryRace.canvas)
                let newID = store.liveCaptureID(for: newChild)!
                try await wait { !store.clearingToday && !newChild.isLoading && newChild.url == address }
                check(newID != priorID && store.tab(inventoryRace.tab) != nil && store.views[newID] === newChild,
                      "\(scope) a newly started child invalidates the older parent cleanup batch")
                let initialSpace = store.space.id
                let otherSpace = try store.createSpace(name: "Other cleanup scope", profileID: profile)
                store.selectSpace(initialSpace)
                let spaceRace = try await board("Pending Space query", count: 1)
                let spaceWeb = spaceRace.pages[0], spacePageID = store.liveCaptureID(for: spaceWeb)!
                store.clearTodayTabs()
                check(store.clearingToday, "\(scope) begins the native query in its original Space")
                store.selectSpace(otherSpace)
                try await wait { !store.clearingToday }
                check(store.tab(spaceRace.tab) != nil && store.views[spacePageID] === spaceWeb,
                      "\(scope) changing Spaces cancels cleanup before retiring its capture")
                store.selectSpace(initialSpace)

            }
            withExtendedLifetime((playing.canvas, idle.canvas, betaCanvas)) {}
        }
        try await exercise(isPrivate: true, archive: false)
        try await exercise(isPrivate: false, archive: false)
        try await exercise(isPrivate: false, archive: true)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live cleanup checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
