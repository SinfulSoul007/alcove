import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveHandoffFixtureError: Error { case timeout }

/// Real grouped windows and document state; JS markers observe lifetime only.
/// Mouse/Unicode input is tested separately through native events.
@main struct EaselLiveHandoffChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveHandoff." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LiveHandoffFixtureError.timeout
        }
        func exercise(autoClose: Bool = false) async throws {
            let key = SymmetricKey(size: .bits256), root = BrowserStore(dataRoot: rootURL.appendingPathComponent(autoClose ? "automatic" : "explicit"), keyProvider: { _ in key })
            root.onboardingVisible = false
            let profile = try root.createProfile(name: "Owned capture handoff"); try websites.register(profile)
            let owner = BrowserWindowOwner(store: root), first = try owner.acquirePrimaryStore()
            let second = try owner.acquirePrimaryStore(copying: root, focus: false, claimSelection: false), destination = second.store
            defer { owner.release(first.lease); owner.release(second.lease) }
            destination.onboardingVisible = false
            let firstWindow = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            let secondWindow = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            firstWindow.isReleasedWhenClosed = false; secondWindow.isReleasedWhenClosed = false
            defer { firstWindow.contentView = nil; secondWindow.contentView = nil; firstWindow.close(); secondWindow.close() }
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 240, pageZoom: 1.25),
                crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try root.createEasel(), item = try root.addEaselImage(raster, to: root.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned moving page", liveGeometry: geometry)
            let firstCanvas = EaselCanvasView(store: root, tabID: tab); firstCanvas.frame = firstWindow.contentLayoutRect; firstWindow.contentView = firstCanvas
            let captureKey = EaselLivePageKey(tabID: tab, itemID: item.id), web = try root.playEaselCapture(captureKey)
            try await wait { !web.isLoading && web.url == address }
            _ = try await web.evaluateJavaScript("window.handoffDraft='kept 🌲 مرحبا';true")
            let pageID = root.liveCaptureID(for: web)!, document = root.documentIdentity(for: web)
            let editingUndo = web.undoManager
            check(editingUndo != nil && editingUndo !== firstCanvas.undoManager && editingUndo?.groupsByEvent == true,
                  "Each actual capture starts with independent automatic webpage editing history")
            let oldProtection = WebsiteProtectionSource(store: root, web: web, profileID: profile)
            let group = root.windowGroup!
            if autoClose {
                owner.release(first.lease)
                destination.select(tab)
                let nextCanvas = EaselCanvasView(store: destination, tabID: tab)
                nextCanvas.frame = secondWindow.contentLayoutRect; secondWindow.contentView = nextCanvas; nextCanvas.reconcile()
                check(destination.views[pageID] === web && root.views[pageID] == nil && destination.liveCapturePage(pageID)?.key == captureKey,
                      "Closing a capture's current owner automatically transfers the same child to a surviving window")
                check(web.undoManager === editingUndo && web.undoManager !== nextCanvas.undoManager,
                      "Automatic handoff preserves the page editing history outside the destination canvas history")
                check(web.window === secondWindow && destination.documentIdentity(for: web) === document,
                      "Automatic close handoff preserves the native host and real document identity")
                check((try? await web.evaluateJavaScript("window.handoffDraft")) as? String == "kept 🌲 مرحبا",
                      "Automatic window-close handoff preserves the actual live document state")
                check(oldProtection.currentWeb == nil && destination.isCurrentLiveCapture(web, focused: false),
                      "Automatic handoff revokes the closed owner and grants visibility only to the surviving native card")
                return
            }
            check(destination.easelContext(for: tab) == nil && destination.views[pageID] == nil,
                  "A second window cannot render or register another owner's native capture")
            let claimed = group.claimPresentation(tabID: tab, in: destination)
            check(claimed, "The owning Easel tab can be claimed by another normal window")
            destination.select(tab)
            let nextCanvas = EaselCanvasView(store: destination, tabID: tab)
            nextCanvas.frame = secondWindow.contentLayoutRect; secondWindow.contentView = nextCanvas; nextCanvas.reconcile()
            check(destination.views[pageID] === web && root.views[pageID] == nil && destination.liveCapturePage(pageID)?.key == captureKey && root.liveCapturePage(pageID) == nil,
                  "Claiming the parent transfers the same registered child and record exactly once")
            check(web.undoManager === editingUndo && web.undoManager !== nextCanvas.undoManager,
                  "Explicit handoff preserves the page editing history outside the destination canvas history")
            check(web.navigationDelegate === destination && web.uiDelegate === destination && destination.documentIdentity(for: web) === document,
                  "A moved capture keeps its real document while transferring common browser bindings")
            check(web.window === secondWindow && destination.isCurrentLiveCapture(web, focused: false) && !root.isCurrentLiveCapture(web, focused: false),
                  "Only the new mounted native card can claim the moved page's visibility")
            check(oldProtection.currentWeb == nil && WebsiteProtectionSource(store: destination, web: web, profileID: profile).currentWeb === web,
                  "Handoff revokes old-window protection sources and binds the new owner")
            check((try? await web.evaluateJavaScript("window.handoffDraft")) as? String == "kept 🌲 مرحبا",
                  "Changing windows preserves the actual live document state")
            nextCanvas.setZoom(0.5); secondWindow.setContentSize(NSSize(width: 600, height: 440)); nextCanvas.layoutSubtreeIfNeeded()
            check(destination.views[pageID] === web && web.bounds.size == CGSize(width: 800, height: 600),
                  "Canvas zoom and a narrower destination keep the same captured native viewport")
            owner.release(first.lease)
            check(destination.views[pageID] === web && destination.liveCaptureID(for: web) == pageID,
                  "Closing the former owner cannot close an already transferred live page")
        }
        try await exercise()
        try await exercise(autoClose: true)
        guard await websites.cleanup() else { exit(1) }
        print("Easel live handoff checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
