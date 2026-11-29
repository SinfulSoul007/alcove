import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum CleanupTransactionError: Error { case timeout(String) }

@main struct EaselLiveCleanupTransactionChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned cleanup transaction fixture:", error); exit(1) }
        }
        app.run(); print("FAIL: Native cleanup transaction loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func wait(_ label: String, _ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw CleanupTransactionError.timeout(label)
        }
        func exercise(archive: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.CleanupTransaction." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256), store = BrowserStore(dataRoot: root, keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.archiveAfterDays = 0; store.preferences.suspendTabs = false; store.preferences.automaticUpdateChecks = false
            let profile = try store.createProfile(name: "Owned cleanup transaction"); try websites.register(profile)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
            let tab = try store.createEasel(title: "Saved cleanup board"); store.togglePin(tab)
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let items = try (0..<2).map { _ in try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned cleanup form", liveGeometry: geometry) }
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            for (index, web) in pages.enumerated() {
                try await wait("owned form load") {
                    guard !web.isLoading else { return false }
                    return (try? await web.evaluateJavaScript("document.getElementById('player') !== null")) as? Bool == true
                }
                _ = try await web.callAsyncJavaScript("const a=document.getElementById('player');a.volume=0;await a.play();window.ownedCleanupDraft=value;return true;", arguments: ["value": "unsaved form \(index) 🌲"], contentWorld: .page)
                await withCheckedContinuation { reply in web.pauseAllMediaPlayback { reply.resume() } }
                try await wait("actual paused native media") {
                    let state = await withCheckedContinuation { reply in web.requestMediaPlaybackState { reply.resume(returning: $0) } }
                    return state == .paused || state == .none
                }
            }
            let ids = pages.map { store.liveCaptureID(for: $0)! }, documents = pages.map { store.documentIdentity(for: $0) }
            let definition = store.easelContext(for: tab)!.easel, assets = try store.easelAssets(for: profile)
            _ = store.newTab(); window.contentView = NSView(frame: window.contentLayoutRect)
            store.update(tab) { $0.lastAccessed = .distantPast }
            store.flush(); let beforeBytes = try Data(contentsOf: store.sessionURL)
            let scope = archive ? "Automatic archive" : "Clear Today"
            check(store.tab(tab)?.pinned == false && ids.count == 2 && ids.allSatisfy { store.liveCapturePage($0) != nil }, "\(scope) begins with two genuine idle form documents on one unpinned saved parent")
            store.vault = MetadataStore(url: root, key: key)
            func cleanup() {
                if archive { store.preferences.archiveAfterDays = 1; store.archiveOldTabs() }
                else { store.clearTodayTabs() }
            }
            cleanup()
            try await wait("real failed cleanup write") { !store.savingEnabled && !store.clearingToday && !store.archivingOldTabs && store.metadataWriter.easelTabCloseRequests[tab] == nil }
            check(store.tab(tab) != nil, "\(scope) a failed durable transaction retains its saved parent tab")
            check(store.library(for: profile).easels?.first { $0.id == definition.id } == definition, "\(scope) a failed transaction preserves the complete saved board")
            var retained = true
            for (index, web) in pages.enumerated() {
                let token = (try? await web.evaluateJavaScript("window.ownedCleanupDraft")) as? String
                retained = retained && store.views[ids[index]] === web && store.liveCapturePage(ids[index])?.web === web && store.documentIdentity(for: web) === documents[index] && token == "unsaved form \(index) 🌲"
            }
            check(retained, "\(scope) a failed parent save preserves every original child, document and unsaved form")
            check(try Data(contentsOf: store.sessionURL) == beforeBytes, "\(scope) a failed transaction preserves the prior protected metadata bytes")
            let failedRecords = archive ? store.library(for: profile).archive : store.library(for: profile).closedTabs
            check(!failedRecords.contains { $0.id == tab }, "\(scope) a failed transaction creates no close or archive history record")
            let started = store.unlockLocalData(keyProvider: { key })
            try await wait("owned cached-data recovery") { !store.unlocking }
            check(started && store.savingEnabled && store.tab(tab) != nil, "\(scope) recovery keeps the retained parent available for a fresh retry")
            check(ids.enumerated().allSatisfy { store.views[$0.element] === pages[$0.offset] }, "\(scope) recovery preserves both original native documents")
            for (i, web) in pages.enumerated() {
                let state = await withCheckedContinuation { reply in web.requestMediaPlaybackState { reply.resume(returning: $0) } }
                let dom = try? await web.evaluateJavaScript("JSON.stringify({paused:document.getElementById('player').paused,visibility:document.visibilityState})")
                print("OWNED_RETRY_BEFORE", scope, i, state.rawValue, dom ?? "nil", "loading", web.isLoading, "retiring", store.liveCapturePage(ids[i])?.isRetiring as Any)
            }
            print("OWNED_RETRY_STORE", scope, "saving", store.savingEnabled, "initial", store.awaitingInitialMetadata, "operation", store.profileDataOperationInProgress, "unavailable", store.profileUnavailable(profile), "close", store.easelTabCloseRequests[tab] != nil, "selected", store.focusedID == tab, "message", store.message ?? "nil")
            cleanup()
            print("OWNED_RETRY_REQUESTED", scope, "clearing", store.clearingToday, "archiving", store.archivingOldTabs, "close", store.easelTabCloseRequests[tab] != nil)
            let completed = await { () async -> Bool in
                let deadline = ContinuousClock.now.advanced(by: .seconds(12))
                while ContinuousClock.now < deadline {
                    if store.tab(tab) == nil && ids.allSatisfy({ store.views[$0] == nil && store.liveCapturePage($0) == nil }) { return true }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return false
            }()
            check(completed, "\(scope) a successful fresh retry removes the parent and all registered children together")
            let records = archive ? store.library(for: profile).archive : store.library(for: profile).closedTabs
            check(records.filter { $0.id == tab }.count == 1, "\(scope) the successful retry records the parent exactly once in the correct history")
            check(try assets.read(items[0].content.previewAssetID!) == raster.data, "\(scope) retirement retains the saved protected offline fallback")
            store.flush()
            let saved = try MetadataStore(url: store.sessionURL, key: key).load(BrowserDocument.self)!
            let savedRecords = archive ? saved.library(for: profile).archive : saved.library(for: profile).closedTabs
            check(savedRecords.filter { $0.id == tab }.count == 1 && saved.library(for: profile).easels?.first { $0.id == definition.id } == definition, "\(scope) the completed parent transaction is durable with its saved board")
            check(try Data(contentsOf: store.sessionURL).range(of: Data(address.absoluteString.utf8)) == nil, "\(scope) failure, recovery and retirement keep normal source data protected")
            withExtendedLifetime(canvas) {}
        }
        try await exercise(archive: false); try await exercise(archive: true)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live cleanup transaction checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
