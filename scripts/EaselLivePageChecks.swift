import AppKit
import WebKit
import BrowserCore

private enum LivePageFixtureError: Error { case timeout }
/// Registered-page lifetimes in real owned stores/windows. Native input and
/// extension/permission policy are qualified by their separate fixtures.
@main struct EaselLivePageChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let sourceURL = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LivePageFixtureError.timeout
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LivePages." + UUID().uuidString)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private playback requested a normal key") })
        store.onboardingVisible = false
        let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 240, pageZoom: 1.25),
            crop: try EaselCaptureCrop(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        func add(to tab: UUID) throws -> EaselItem {
            try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: sourceURL.absoluteString, sourceTitle: "Owned live page", liveGeometry: geometry)
        }
        let firstTab = try store.createEasel(title: "First board"), first = try add(to: firstTab), second = try add(to: firstTab)
        let firstCanvas = EaselCanvasView(store: store, tabID: firstTab)
        firstCanvas.frame = window.contentLayoutRect; window.contentView = firstCanvas
        let saved = store.makeDocument(), firstKey = EaselLivePageKey(tabID: firstTab, itemID: first.id)
        let secondKey = EaselLivePageKey(tabID: firstTab, itemID: second.id)
        check(store.views.isEmpty, "Opening and mounting saved live cards starts no website automatically")
        let web = try store.playEaselCapture(firstKey)
        try await wait {
            guard !web.isLoading, web.url == sourceURL else { return false }
            return (try? await web.evaluateJavaScript("window.scrollY")) as? Double == 240
        }
        guard let id = store.liveCaptureID(for: web) else { fatalError("Playback has no registered runtime page identity") }
        check(id != firstTab && store.views[id] === web && store.liveCapturePage(id)?.key == firstKey,
              "Play registers a fresh child page owned by the exact Easel tab and item")
        check(store.profileID(for: id) == BrowserProfile.defaultID && store.profileID(for: web) == BrowserProfile.defaultID && store.spaceID(for: web) == store.space.id,
              "Runtime child and web-view lookups retain the owning profile and Space")
        check(web.navigationDelegate === store && web.uiDelegate === store && !web.configuration.websiteDataStore.isPersistent &&
              web.configuration.websiteDataStore === store.websiteDataStore(forProfile: BrowserProfile.defaultID),
              "Private playback uses the real browser delegates and the same nonpersistent profile store")
        check(store.isCurrentLiveCapture(web, focused: false) && web.window === window,
              "A played page is attached to its actual visible native card before it becomes a current website")
        let cssWidth = (try? await web.evaluateJavaScript("window.innerWidth")) as? Double
        check(web.bounds.size == CGSize(width: 800, height: 600) && web.pageZoom == 1.25 && cssWidth == 640,
              "Real playback restores the captured native viewport, page zoom and CSS scroll inside the fitted card")
        check(!store.canCapturePage(web), "Nested capture cannot snapshot a hidden full viewport behind a clipped card")
        check(store.tab(id)?.url == sourceURL.absoluteString && store.quickPage(id) == nil && store.makeDocument().session == saved.session,
              "The runtime website binding never becomes a persistent sidebar or Quick Browse tab")
        check(try store.playEaselCapture(firstKey) === web, "Repeated Play preserves the same live document")
        let sibling = try store.playEaselCapture(secondKey)
        check(sibling !== web && store.liveCaptureID(for: sibling) != id, "Two cards have independent registered page identities")
        store.update(id) { $0.url = sourceURL.appendingPathComponent("navigated").absoluteString; $0.title = "Runtime navigation" }
        check(store.tab(id)?.title == "Runtime navigation" && store.easelContext(for: firstTab)?.easel == saved.library.easels?.first,
              "Runtime title and URL observations cannot rewrite the saved capture source or board")
        let otherTab = try store.createEasel(title: "Other board"), otherItem = try add(to: otherTab)
        let otherCanvas = EaselCanvasView(store: store, tabID: otherTab)
        otherCanvas.frame = window.contentLayoutRect; window.contentView = otherCanvas
        let otherKey = EaselLivePageKey(tabID: otherTab, itemID: otherItem.id), otherWeb = try store.playEaselCapture(otherKey)
        check(otherWeb !== web && otherWeb !== sibling && store.liveCaptureID(for: web) == id,
              "Opening another board does not recreate an already-owned background live page")
        check(!store.isCurrentLiveCapture(web, focused: false), "An owned background capture cannot claim visible-page authority")
        store.select(firstTab); window.contentView = firstCanvas
        check(try store.playEaselCapture(firstKey) === web, "Returning to a board preserves its original live document")
        let stopped = await store.stopEaselCapture(firstKey), stoppedAgain = await store.stopEaselCapture(firstKey)
        check(stopped && stoppedAgain && store.views[id] == nil && store.liveCapturePage(id) == nil && store.liveCaptureID(for: web) == nil,
              "Stop is idempotent and removes the exact runtime page and view")
        store.update(id) { $0.url = "https://example.invalid/late" }
        check(store.tab(id) == nil && web.navigationDelegate == nil && web.uiDelegate == nil && web.superview == nil,
              "A retired child cannot reappear through late observations or retain browser delegates")
        check(try store.easelAssets(for: BrowserProfile.defaultID).read(first.content.previewAssetID!) == raster.data,
              "Stopping playback retains the saved offline preview")
        let beforeRemoval = store.easelContext(for: firstTab)!.easel
        _ = try store.editEasel(in: firstTab, expectedRevision: beforeRemoval.revision, edits: [.remove([second.id])])
        try await wait { store.liveCaptureID(for: sibling) == nil }
        check(store.liveCaptureID(for: sibling) == nil && store.liveCaptureID(for: otherWeb) != nil,
              "A committed item removal retires only its own live child")
        let replayed = try store.playEaselCapture(firstKey)
        check(replayed !== web && store.liveCaptureID(for: replayed) != id, "Explicit Play after Stop creates a fresh page without reviving the retired identity")
        try await store.retireEaselLivePages(tabID: firstTab)
        check(store.liveCaptureID(for: replayed) == nil && store.liveCaptureID(for: otherWeb) != nil,
              "Retiring one owning tab leaves another board's live page intact")
        store.shutdown()
        check(store.views.isEmpty && store.liveCaptureID(for: otherWeb) == nil && !FileManager.default.fileExists(atPath: root.path),
              "Private shutdown retires every child without normal key access or files")
        print("Easel live page checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
