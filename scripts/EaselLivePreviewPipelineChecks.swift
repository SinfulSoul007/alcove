import AppKit
import WebKit
import BrowserCore

private enum LivePreviewPipelineError: Error { case timeout }

@MainActor private final class LivePreviewPage {
    let store: BrowserStore, window: OutputFixtureWindow, canvas: EaselCanvasView
    let key: EaselLivePageKey, web: WKWebView, original: EaselItem
    init(address: URL, raster: EaselRaster, geometry: EaselCaptureGeometry) throws {
        store = BrowserStore(isPrivate: true); store.onboardingVisible = false
        window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let tab = try store.createEasel()
        original = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned preview pipeline", liveGeometry: geometry)
        key = EaselLivePageKey(tabID: tab, itemID: original.id)
        canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas
        web = try store.playEaselCapture(key)
    }
    var saved: EaselItem { store.easelContext(for: key.tabID)!.easel.items.first { $0.id == key.itemID }! }
    func close() { window.contentView = nil; window.close(); store.shutdown() }
}

@MainActor private final class LivePreviewPipelineBoundaries {
    var viewports: [(Result<EaselCaptureViewport, Error>) -> Void] = []
    var snapshots: [(Result<EaselRaster, Error>) -> Void] = []
    var previews: [(source: EaselCaptureSource, accept: (EaselCaptureChoice?) throws -> Void)] = []
    var cancellations = 0
    var environment: EaselCaptureEnvironment {
        EaselCaptureEnvironment(snapshot: { _, done in self.snapshots.append(done) },
            preview: { source, _, _, done in self.previews.append((source, done)); return { self.cancellations += 1 } },
            viewport: { _, done in self.viewports.append(done) })
    }
}

/// Actual owned pages and commits; injected timing covers duplicate/stale callbacks.
@main struct EaselLivePreviewPipelineChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        var checks = 0, failures = 0, pages: [LivePreviewPage] = []
        defer { pages.forEach { $0.close() } }
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            for _ in 0..<1200 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LivePreviewPipelineError.timeout
        }
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let viewport = try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1)
        let crop = try EaselCaptureCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        func page() async throws -> LivePreviewPage {
            let page = try LivePreviewPage(address: address, raster: raster, geometry: EaselCaptureGeometry(viewport: viewport, crop: crop))
            pages.append(page); try await wait { !page.web.isLoading && page.web.url == address }; return page
        }
        let stable = try await page(), boundaries = LivePreviewPipelineBoundaries(), coordinator = EaselCaptureCoordinator(environment: boundaries.environment)
        coordinator.capture(liveCapture: stable.key, store: stable.store, window: stable.window, replacingSource: false)
        coordinator.capture(liveCapture: stable.key, store: stable.store, window: stable.window, replacingSource: false)
        check(boundaries.viewports.count == 1 && boundaries.snapshots.isEmpty, "One live preview job first samples its actual source viewport")
        boundaries.viewports[0](.success(viewport)); boundaries.viewports[0](.success(viewport))
        check(boundaries.snapshots.count == 1, "Duplicate initial geometry cannot request another live preview snapshot")
        boundaries.snapshots[0](.success(raster)); boundaries.snapshots[0](.success(raster))
        check(boundaries.viewports.count == 2 && stable.saved == stable.original, "Pixels await a matching final sample before changing the saved fallback")
        boundaries.viewports[1](.success(viewport)); boundaries.viewports[1](.success(viewport))
        check(stable.saved.content.previewAssetID != stable.original.content.previewAssetID && boundaries.previews.isEmpty && !coordinator.isBusy(in: stable.window),
              "Update Preview publishes exactly once without presenting an unrelated destination picker")
        let moving = try await page(), motion = LivePreviewPipelineBoundaries(), movingCoordinator = EaselCaptureCoordinator(environment: motion.environment)
        movingCoordinator.capture(liveCapture: moving.key, store: moving.store, window: moving.window, replacingSource: false)
        motion.viewports[0](.success(viewport)); motion.snapshots[0](.success(raster))
        motion.viewports[1](.success(try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 240, pageZoom: 1)))
        check(moving.saved == moving.original && motion.previews.isEmpty && !movingCoordinator.isBusy(in: moving.window),
              "Geometry moving during a live update keeps the complete earlier fallback")
        let stopped = try await page(), pending = LivePreviewPipelineBoundaries(), stoppedCoordinator = EaselCaptureCoordinator(environment: pending.environment)
        stoppedCoordinator.capture(liveCapture: stopped.key, store: stopped.store, window: stopped.window, replacingSource: false)
        _ = await stopped.store.stopEaselCapture(stopped.key); pending.viewports[0](.success(viewport))
        check(pending.snapshots.isEmpty && stopped.saved == stopped.original && !stoppedCoordinator.isBusy(in: stopped.window),
              "Stop cancels a pending preview before a late viewport callback can capture or save")
        let replacing = try await page(), next = address.appendingPathComponent("next")
        replacing.store.loadWebsite(replacing.web, to: next); try await wait { !replacing.web.isLoading && replacing.web.url == next }
        let replacement = LivePreviewPipelineBoundaries(), replacementCoordinator = EaselCaptureCoordinator(environment: replacement.environment)
        replacementCoordinator.capture(liveCapture: replacing.key, store: replacing.store, window: replacing.window, replacingSource: true)
        replacement.viewports[0](.success(viewport)); replacement.snapshots[0](.success(raster)); replacement.viewports[1](.success(viewport))
        check(replacement.previews.count == 1 && replacing.saved == replacing.original, "Replace Source waits for explicit acceptance of a crop preview")
        let draft = EaselCapturePreviewState(source: replacement.previews[0].source, raster: raster)
        let choice = try draft.choice()
        check(draft.isLive && choice.liveGeometry?.crop == crop, "A replacement preview begins as a live capture with the saved crop")
        var redirected = false; draft.destination = UUID()
        do { _ = try draft.choice() } catch { redirected = true }
        check(redirected, "A replacement preview cannot redirect its frozen existing card into another Easel")
        try replacement.previews[0].accept(choice); try replacement.previews[0].accept(choice)
        guard case .liveCapture(let savedReplacement) = replacing.saved.content else { throw EaselError.invalidContent }
        check(savedReplacement.sourceURL == next.absoluteString && replacing.saved.id == replacing.original.id && replacement.cancellations == 1 && !replacementCoordinator.isBusy(in: replacing.window),
              "Explicit source acceptance replaces one original card and closes its preview exactly once")
        let canceled = try await page(), cancellation = LivePreviewPipelineBoundaries(), cancelCoordinator = EaselCaptureCoordinator(environment: cancellation.environment)
        cancelCoordinator.capture(liveCapture: canceled.key, store: canceled.store, window: canceled.window, replacingSource: true)
        cancellation.viewports[0](.success(viewport)); cancellation.snapshots[0](.success(raster)); cancellation.viewports[1](.success(viewport))
        cancelCoordinator.cancel(in: canceled.window); try cancellation.previews[0].accept(EaselCaptureChoice(raster: raster, destination: .new(title: "Ignored late replacement"), liveGeometry: EaselCaptureGeometry(viewport: viewport, crop: crop)))
        check(canceled.saved == canceled.original && cancellation.cancellations == 1, "Canceling a replacement discards late acceptance without changing the live definition")
        let actual = try await page(), actualCoordinator = EaselCaptureCoordinator()
        actualCoordinator.capture(liveCapture: actual.key, store: actual.store, window: actual.window, replacingSource: false)
        try await wait { !actualCoordinator.isBusy(in: actual.window) }
        guard case .liveCapture(let actualDefinition) = actual.saved.content else { throw EaselError.invalidContent }
        let bytes = try actual.store.easelAssets(for: BrowserProfile.defaultID).read(actualDefinition.previewAssetID)!
        let pixels = try EaselRaster(data: bytes)
        check(actualDefinition.previewAssetID != actual.original.content.previewAssetID && pixels.pixelWidth > 1 && pixels.pixelHeight > 1 && pixels.pixelWidth == actualDefinition.pixelWidth && actualDefinition.viewport == viewport && actualDefinition.crop == crop,
              "The real native snapshot pipeline saves matching webpage pixels, sampled viewport and crop")
        let image = try pixels.thumbnail(maxPixelSize: 8192)
        var samples = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let contrast = samples.withUnsafeMutableBytes { bytes -> Int in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return 0 }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let rgba = bytes.bindMemory(to: UInt8.self)
            var lows = [255, 255, 255, 255], highs = [0, 0, 0, 0]
            for index in stride(from: 0, to: rgba.count, by: 4) {
                for channel in 0..<4 { let value = Int(rgba[index + channel]); lows[channel] = min(lows[channel], value); highs[channel] = max(highs[channel], value) }
            }
            return zip(lows, highs).map { $1 - $0 }.max() ?? 0
        }
        check(contrast > 64, "The updated native fallback contains actual nonuniform webpage pixels rather than the supplied uniform seed image")
        print("Easel live preview pipeline checks: \(checks) checked, \(failures) failed")
        if failures != 0 { exit(1) }
    }
}
