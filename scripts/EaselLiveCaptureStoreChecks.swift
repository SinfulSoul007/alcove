import AppKit
import BrowserCore
import CryptoKit

/// Owned, injected metadata key only; no real Keychain, website or visible window.
@main struct EaselLiveCaptureStoreChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ name: String) { checks += 1; if !ok { failures += 1 }; print("\(ok ? "PASS" : "FAIL"): \(name)") }
        func rejects(_ name: String, _ body: () throws -> Void) { do { try body(); check(false, name) } catch { check(true, name) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveStore." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256); var lookups = 0
        let store = BrowserStore(dataRoot: root, keyProvider: { _ in lookups += 1; return key }); defer { store.shutdown() }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!
        let raster = try EaselRaster(data: png)
        let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 1, height: 1, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
        let tab = try store.createEasel(title: "Live captures"), initialLookups = lookups
        let destination = try store.easelImageDestination(for: tab)
        let item = try store.addEaselImage(raster, to: destination, sourceURL: "https://example.test/live", sourceTitle: "Owned source", liveGeometry: geometry)
        guard case .liveCapture(let saved) = item.content else { fatalError("Missing live definition") }
        let assets = try store.easelAssets(for: BrowserProfile.defaultID), asset = saved.previewAssetID
        check(saved.viewport == geometry.viewport && saved.crop == geometry.crop && saved.pixelWidth == raster.pixelWidth, "Actual publication retains the supplied crop, viewport and real preview dimensions")
        check(try assets.read(asset) == raster.data && lookups == initialLookups, "Live publication reuses the held key and matching preview store")
        let folder = root.appendingPathComponent("Easels/" + BrowserProfile.defaultID.uuidString)
        check(try Data(contentsOf: folder.appendingPathComponent(asset.uuidString + ".sealed")) != raster.data, "Published normal fallback bytes are encrypted")
        let document = try MetadataStore(url: store.sessionURL, key: key).load(BrowserDocument.self)!
        check(document.formatVersion == 11 && document.library(for: BrowserProfile.defaultID).easels?.first?.items.first == item, "Normal metadata is durable before the live card is published")
        try store.pruneEaselAssets(for: BrowserProfile.defaultID)
        check(try assets.read(asset) == raster.data, "Reference pruning retains a saved live capture's fallback")
        rejects("A stale destination cannot publish a second live capture") { _ = try store.addEaselImage(raster, to: destination, sourceURL: "https://example.test/live", sourceTitle: "Owned source", liveGeometry: geometry) }
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1, "A stale live publication leaves no extra asset")
        let failure = try store.easelImageDestination(for: tab), backup = root.appendingPathComponent("owned-original-ciphertext")
        try FileManager.default.moveItem(at: store.sessionURL, to: backup)
        try FileManager.default.createDirectory(at: store.sessionURL, withIntermediateDirectories: false)
        rejects("A real metadata write failure refuses live capture publication") { _ = try store.addEaselImage(raster, to: failure, sourceURL: "https://example.test/live", sourceTitle: "Owned source", liveGeometry: geometry) }
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1 && store.easelContext(for: tab)?.easel.items == [item], "Failed live save removes only its new fallback and keeps the original card")
        try FileManager.default.removeItem(at: store.sessionURL); try FileManager.default.moveItem(at: backup, to: store.sessionURL); store.savingEnabled = true
        let fresh = try store.easelImageDestination(for: tab)
        rejects("Live mode cannot omit source attribution") { _ = try store.addEaselImage(raster, to: fresh, liveGeometry: geometry) }
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1, "Rejected live attribution leaves no staged asset")
        let other = try store.createEasel(title: "Shared live fallback")
        let copy = try EaselItem(frame: item.frame, content: item.content)
        _ = try store.editEasel(in: other, expectedRevision: store.easelContext(for: other)!.easel.revision, edits: [.insert(copy)])
        let canvas = EaselCanvasView(store: store, tabID: other)
        canvas.select(copy.id); canvas.deleteSelected()
        try store.deleteLibraryEasel(store.easelContext(for: tab)!.easel.id, profileID: BrowserProfile.defaultID)
        check(try assets.read(asset) == raster.data, "Deleting the last saved reference retains a live fallback needed by native Undo")
        canvas.undoManager?.undo()
        check(try store.easelContext(for: other)?.easel.items.contains(copy) == true && assets.read(asset) == raster.data, "Native canvas Undo restores the exact live definition and its readable fallback")
        let beforeClear = try store.easelImageDestination(for: other)
        try await store.clearProfileData(BrowserProfile.defaultID, removeData: { _ in })
        check(try store.library.easels?.contains(where: { $0.items.contains(copy) }) == true && assets.read(asset) == raster.data, "Owned website-data clear keeps the saved live definition and preview in the library")
        check(store.tab(other) == nil, "Website-data clear retires the old page tab while retaining its saved board")
        rejects("Profile clear retires a prior live publication destination") { _ = try store.addEaselImage(raster, to: beforeClear, sourceURL: "https://example.test/live", sourceTitle: "Owned source", liveGeometry: geometry) }
        let privateRoot = root.appendingPathComponent("private-never-created")
        let privateStore = BrowserStore(isPrivate: true, dataRoot: privateRoot, keyProvider: { _ in fatalError("Private live publication must not request a key") }); defer { privateStore.shutdown() }
        let privateTab = try privateStore.createEasel()
        let privateItem = try privateStore.addEaselImage(raster, to: privateStore.easelImageDestination(for: privateTab), sourceURL: "https://example.test/private", sourceTitle: "Private source", liveGeometry: geometry)
        guard let privateAsset = privateItem.content.previewAssetID else { fatalError("Missing private preview") }
        let privateAssets = try privateStore.easelAssets(for: BrowserProfile.defaultID)
        check(try privateAssets.read(privateAsset) == raster.data && !FileManager.default.fileExists(atPath: privateRoot.path), "Actual private live publication uses only memory and no normal key or directory")
        privateStore.shutdown()
        check(try privateAssets.read(privateAsset) == nil, "Closing the private store clears retained live preview memory")
        check(store.views.isEmpty && privateStore.views.isEmpty, "Publishing offline live definitions opens no website or network view")
        store.shutdown()
        let reopened = BrowserStore(dataRoot: root, keyProvider: { _ in key }); defer { reopened.shutdown() }
        check(try reopened.library.easels?.contains(where: { $0.items.contains(copy) }) == true && reopened.easelAssets(for: BrowserProfile.defaultID).read(asset) == raster.data, "A fresh normal store cold-restores the protected live definition and fallback")
        print("Easel live capture store checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
