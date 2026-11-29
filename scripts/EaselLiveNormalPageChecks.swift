import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveNormalFixtureError: Error { case timeout }

@main struct EaselLiveNormalPageChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let owned = try OwnedWebsiteStores(); guard await owned.cleanup() else { exit(1) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveNormal." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LiveNormalFixtureError.timeout
        }
        func exercise() async throws {
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(dataRoot: root, keyProvider: { _ in key }); store.onboardingVisible = false
            let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close(); store.shutdown() }
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 240, pageZoom: 1.25),
                crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            func board() throws -> (UUID, EaselItem, EaselCanvasView) {
                let tab = try store.createEasel()
                let item = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned normal live page", liveGeometry: geometry)
                let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect
                return (tab, item, canvas)
            }
            let alpha = try store.createProfile(name: "Owned Live Alpha"); try owned.register(alpha)
            let (alphaTab, alphaItem, alphaCanvas) = try board(), alphaSpace = store.space.id
            window.contentView = alphaCanvas
            let alphaKey = EaselLivePageKey(tabID: alphaTab, itemID: alphaItem.id), alphaWeb = try store.playEaselCapture(alphaKey)
            try await wait { !alphaWeb.isLoading && alphaWeb.url == address }
            _ = try await alphaWeb.evaluateJavaScript("window.liveDraft='kept through failed save';true")
            let alphaPageID = store.liveCaptureID(for: alphaWeb)!
            let beta = try store.createProfile(name: "Owned Live Beta"); try owned.register(beta)
            let (betaTab, betaItem, betaCanvas) = try board()
            window.contentView = betaCanvas
            let betaKey = EaselLivePageKey(tabID: betaTab, itemID: betaItem.id), betaWeb = try store.playEaselCapture(betaKey)
            try await wait { !betaWeb.isLoading && betaWeb.url == address }
            check(alphaWeb.configuration.websiteDataStore !== betaWeb.configuration.websiteDataStore &&
                  alphaWeb.configuration.websiteDataStore.identifier == alpha && betaWeb.configuration.websiteDataStore.identifier == beta,
                  "Two normal capture profiles use separate real named website stores")
            check(store.profileID(for: alphaPageID) == alpha && store.liveCapturePage(alphaPageID)?.profileID == alpha,
                  "A background capture retains its original profile after another profile becomes active")
            store.selectSpace(alphaSpace); store.select(alphaTab); window.contentView = alphaCanvas
            store.flush()
            let metadataURL = store.vault!.url, encryptedBefore = try Data(contentsOf: metadataURL)
            try FileManager.default.removeItem(at: metadataURL)
            try FileManager.default.createDirectory(at: metadataURL, withIntermediateDirectories: false)
            var refused = false
            do { _ = try store.editEasel(in: alphaTab, expectedRevision: store.easelContext(for: alphaTab)!.easel.revision, edits: [.remove([alphaItem.id])]) }
            catch { refused = true }
            check(refused && store.liveCaptureID(for: alphaWeb) == alphaPageID && store.easelContext(for: alphaTab)?.easel.items.contains(alphaItem) == true,
                  "A real failed metadata write preserves the saved live card and its running page")
            check((try? await alphaWeb.evaluateJavaScript("window.liveDraft")) as? String == "kept through failed save",
                  "The live document survives a failed edit without being recreated")
            try FileManager.default.removeItem(at: metadataURL); try encryptedBefore.write(to: metadataURL, options: .atomic)
            check(store.unlockLocalData(keyProvider: { key }), "The normal saved-data recovery can retry with its already-owned key")
            try await wait { store.savingEnabled && !store.unlocking }
            check(store.liveCaptureID(for: alphaWeb) == alphaPageID && store.liveCaptureID(for: betaWeb) != nil,
                  "Successful recovery preserves runtime pages whose saved capture definitions still match")
            check((try? await alphaWeb.evaluateJavaScript("window.liveDraft")) as? String == "kept through failed save",
                  "Recovering protected metadata keeps the same live page state")
            try await store.clearProfileData(alpha)
            check(store.liveCaptureID(for: alphaWeb) == nil && store.liveCaptureID(for: betaWeb) != nil,
                  "Clearing one profile retires only that profile's live pages")
            check(store.library(for: alpha).easels?.contains(where: { $0.items.contains(alphaItem) }) == true,
                  "Website data clear retains the normal saved live definition and offline preview reference")
        }
        try await exercise()
        guard await owned.cleanup() else { exit(1) }
        print("Easel normal live page checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
