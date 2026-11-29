import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LivePreviewRecoveryError: Error { case timeout }

/// Real encrypted writes and deliberate failure only inside an owned temp root.
/// Uses an injected key, never the user's Keychain or normal browser data.
@main struct EaselLivePreviewRecoveryChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(); guard await websites.cleanup() else { exit(1) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LivePreviewRecovery." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LivePreviewRecoveryError.timeout
        }
        func exercise() async throws {
            let key = SymmetricKey(size: .bits256), store = BrowserStore(dataRoot: root, keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close(); store.shutdown() }
            let profile = try store.createProfile(name: "Owned Preview Recovery"); try websites.register(profile)
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(), original = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Protected source", liveGeometry: geometry)
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas
            let capture = EaselLivePageKey(tabID: tab, itemID: original.id), web = try store.playEaselCapture(capture)
            try await wait { !web.isLoading && web.url == address }
            _ = try await web.evaluateJavaScript("window.previewRecoveryDraft='kept through failed save 🌲';true")
            let pageID = store.liveCaptureID(for: web)!, document = store.documentIdentity(for: web)
            let source = try EaselCaptureSource(liveCapture: capture, store: store, window: window, replacingSource: false)
            source.bindCapturedViewport(geometry.viewport)
            store.flush()
            let metadata = store.vault!.url, ciphertext = try Data(contentsOf: metadata)
            let assets = try store.easelAssets(for: profile), folder = root.appendingPathComponent("Easels/" + profile.uuidString)
            let priorAssets = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            let backup = root.appendingPathComponent("owned-saved-metadata")
            try FileManager.default.moveItem(at: metadata, to: backup)
            try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: false)
            var refused = false
            do { _ = try store.publishEaselLivePreview(raster, from: source, liveGeometry: geometry) } catch { refused = true }
            check(refused && !store.savingEnabled, "A real encrypted metadata write failure refuses preview publication")
            check(store.easelContext(for: tab)?.easel.items.first == original && store.liveCapturePage(pageID)?.definition.previewAssetID == original.content.previewAssetID,
                  "Failure keeps both the saved fallback and runtime definition unchanged")
            check(try FileManager.default.contentsOfDirectory(atPath: folder.path) == priorAssets && Data(contentsOf: backup) == ciphertext,
                  "A failed preview removes its staged asset while preserving the prior encrypted metadata")
            let draft = (try? await web.evaluateJavaScript("window.previewRecoveryDraft")) as? String
            check(store.views[pageID] === web && store.documentIdentity(for: web) === document && draft == "kept through failed save 🌲",
                  "A failed preview preserves the actual webpage and its runtime state")
            try FileManager.default.removeItem(at: metadata); try FileManager.default.moveItem(at: backup, to: metadata)
            store.unlockLocalData(); try await wait { store.savingEnabled && !store.unlocking }
            check(store.views[pageID] === web && store.liveCapturePage(pageID)?.key == capture,
                  "Protected metadata recovery keeps the same real capture page")
            let retry = try EaselCaptureSource(liveCapture: capture, store: store, window: window, replacingSource: false)
            retry.bindCapturedViewport(geometry.viewport)
            let saved = try store.publishEaselLivePreview(raster, from: retry, liveGeometry: geometry)
            guard case .liveCapture(let definition) = saved.content else { throw EaselError.invalidContent }
            check(saved.id == original.id && definition.previewAssetID != original.content.previewAssetID && store.views[pageID] === web,
                  "A fresh retry publishes one replacement while retaining its original page")
            let durable = try MetadataStore(url: metadata, key: key).load(BrowserDocument.self)!
            check(durable.library(for: profile).easels?.first?.items.first == saved,
                  "Successful preview publication is durable in the encrypted profile document")
            check(try assets.read(definition.previewAssetID) == raster.data && Data(contentsOf: folder.appendingPathComponent(definition.previewAssetID.uuidString + ".sealed")) != raster.data,
                  "The newly saved normal preview uses real encrypted asset storage")
            canvas.undoManager?.undo()
            let reverted = try MetadataStore(url: metadata, key: key).load(BrowserDocument.self)!
            check(reverted.library(for: profile).easels?.first?.items.first?.content == original.content && store.liveCapturePage(pageID)?.definition.previewAssetID == original.content.previewAssetID && store.views[pageID] === web,
                  "Native Undo durably restores the prior fallback and adopts it without replacing the page")
            window.contentView = nil; store.shutdown()
            let restored = BrowserStore(dataRoot: root, keyProvider: { _ in key }); defer { restored.shutdown() }
            check(restored.library(for: profile).easels?.first?.items.first?.content == original.content,
                  "Cold restore reads the protected fallback selected by Undo")
            check(restored.liveCapturePage(for: capture) == nil && restored.views[pageID] == nil,
                  "Cold restore never automatically starts a saved live page")
        }
        try await exercise()
        guard await websites.cleanup() else { exit(1) }
        print("Easel live preview recovery checks: \(checks) checked, \(failures) failed")
        if failures != 0 { exit(1) }
    }
}
