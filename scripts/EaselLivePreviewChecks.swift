import AppKit
import WebKit
import BrowserCore

private enum LivePreviewFixtureError: Error { case timeout }

/// Real owned WebKit/store/history. The raster is supplied to isolate publication;
/// coordinator/native snapshot checks separately qualify sampled pixels.
@main struct EaselLivePreviewChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LivePreview." + UUID().uuidString)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private preview requested a normal key") })
        store.onboardingVisible = false
        let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close(); store.shutdown(); try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func rejects(_ name: String, _ body: () throws -> Void) { do { try body(); check(false, name) } catch { check(true, name) } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1000 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LivePreviewFixtureError.timeout
        }
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let initialGeometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let tab = try store.createEasel(), original = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Saved source", liveGeometry: initialGeometry)
        let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas
        let key = EaselLivePageKey(tabID: tab, itemID: original.id), web = try store.playEaselCapture(key)
        try await wait { !web.isLoading && web.url == address }
        _ = try await web.evaluateJavaScript("window.previewDraft='kept 🌲 مرحبا';window.scrollTo(0,240);true")
        try await wait { (try? await web.evaluateJavaScript("window.scrollY")) as? Int == 240 }
        let pageID = store.liveCaptureID(for: web)!, document = store.documentIdentity(for: web), assets = try store.easelAssets(for: BrowserProfile.defaultID)
        func saved() -> EaselItem { store.easelContext(for: tab)!.easel.items.first { $0.id == original.id }! }
        func sample() async throws -> EaselCaptureViewport {
            try await withCheckedThrowingContinuation { continuation in
                EaselCaptureNative().environment.viewport!(web) { continuation.resume(with: $0) }
            }
        }
        rejects("Ordinary page capture still refuses a nested playing capture") { _ = try EaselCaptureSource(web: web, store: store, window: window) }
        let source = try EaselCaptureSource(liveCapture: key, store: store, window: window, replacingSource: false)
        let viewport = try await sample(), geometry = EaselCaptureGeometry(viewport: viewport, crop: initialGeometry.crop)
        rejects("A live preview cannot publish unsampled geometry") { _ = try store.publishEaselLivePreview(raster, from: source, liveGeometry: geometry) }
        check(saved() == original && store.views[pageID] === web, "A refused preview preserves its saved fallback and live page")
        source.bindCapturedViewport(viewport)
        let replacement = try store.publishEaselLivePreview(raster, from: source, liveGeometry: geometry)
        check(replacement.id == original.id && replacement.frame == original.frame && replacement.content.previewAssetID != original.content.previewAssetID,
              "Update Preview replaces only the existing card's immutable preview and definition")
        guard case .liveCapture(let updated) = replacement.content else { throw EaselError.invalidContent }
        check(updated.viewport == viewport && updated.crop == initialGeometry.crop && updated.sourceURL == address.absoluteString,
              "The published definition keeps its source and crop with the newly sampled viewport")
        check(store.views[pageID] === web && store.documentIdentity(for: web) === document && store.liveCapturePage(pageID)?.definition == updated,
              "A successful preview adopts its definition without replacing or retiring the real webpage")
        check((try? await web.evaluateJavaScript("window.previewDraft")) as? String == "kept 🌲 مرحبا", "Preview publication preserves the actual document state")
        try store.pruneEaselAssets(for: BrowserProfile.defaultID)
        check(try assets.read(original.content.previewAssetID!) != nil && assets.read(updated.previewAssetID) != nil,
              "Pruning retains both the saved preview and its native Undo fallback")
        canvas.undoManager?.undo()
        check(saved().content == original.content && store.views[pageID] === web && store.liveCapturePage(pageID)?.definition.viewport == initialGeometry.viewport,
              "Native Undo restores the prior preview and live definition without restarting the page")
        canvas.undoManager?.redo()
        check(saved().content == replacement.content && store.views[pageID] === web && store.liveCapturePage(pageID)?.definition == updated,
              "Native Redo restores the updated preview while retaining the same real page")
        rejects("A stale captured revision cannot publish another preview") { _ = try store.publishEaselLivePreview(raster, from: source, liveGeometry: geometry) }
        let next = address.appendingPathComponent("next")
        store.loadWebsite(web, to: next)
        try await wait { !web.isLoading && web.url == next }
        rejects("Update Preview refuses to silently replace a different current source") { _ = try EaselCaptureSource(liveCapture: key, store: store, window: window, replacingSource: false) }
        let replaceSource = try EaselCaptureSource(liveCapture: key, store: store, window: window, replacingSource: true)
        let nextViewport = try await sample(); replaceSource.bindCapturedViewport(nextViewport)
        let newCrop = try EaselCaptureCrop(x: 0.2, y: 0.1, width: 0.6, height: 0.8)
        let changed = try store.publishEaselLivePreview(raster, from: replaceSource, liveGeometry: EaselCaptureGeometry(viewport: nextViewport, crop: newCrop))
        guard case .liveCapture(let changedDefinition) = changed.content else { throw EaselError.invalidContent }
        check(changedDefinition.sourceURL == next.absoluteString && changedDefinition.crop == newCrop && changed.id == original.id && store.views[pageID] === web,
              "Explicit Replace Source commits the chosen current source and crop without reloading it")
        check(await store.stopEaselCapture(key), "Stop retires the real page after a source replacement")
        canvas.undoManager?.undo()
        check(saved().content == replacement.content && store.liveCapturePage(for: key) == nil && store.views[pageID] == nil,
              "Undo restores an earlier saved source without reviving a stopped page")
        try store.pruneEaselAssets(for: BrowserProfile.defaultID)
        check(try assets.read(changedDefinition.previewAssetID) != nil && assets.read(updated.previewAssetID) != nil,
              "History retains both source-replacement fallbacks after Stop and Undo")
        check(!FileManager.default.fileExists(atPath: root.path), "Private preview updates and source replacements create no normal metadata directory")
        print("Easel live preview checks: \(checks) checked, \(failures) failed")
        if failures != 0 { exit(1) }
    }
}
