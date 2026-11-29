import AppKit
import WebKit
import ImageIO
import BrowserCore

/// Capture timing is controlled; publication, assets, document identity and window ownership are real.
@main struct EaselLiveCapturePipelineChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 }
        }
        let fixture = try OutputFixture(); defer { fixture.close() }
        let source = try EaselCaptureSource(web: fixture.web, store: fixture.store, window: fixture.window)
        let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
        let viewport = try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1)
        let geometry = EaselCaptureGeometry(viewport: viewport, crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
        var rejected = false
        do { _ = try fixture.store.publishEaselCapture(raster, from: source, destination: .new(title: "Unverified geometry"), liveGeometry: geometry) }
        catch { rejected = true }
        check(rejected, "A live capture cannot attach unsampled geometry to an ordinary page source")
        check(fixture.store.library.easels?.isEmpty != false, "Refusing unsampled live geometry publishes no board")
        var fixtures: [OutputFixture] = []
        defer { fixtures.forEach { $0.close() } }
        func fresh() throws -> OutputFixture { let f = try OutputFixture(); fixtures.append(f); return f }
        let pixels = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        pixels.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)); pixels.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let pageRaster = try EaselRaster.png(pixels.makeImage()!)
        let before = try EaselCaptureViewport(width: 800, height: 600, scrollX: 10, scrollY: 120, pageZoom: 1.25)
        let moved = try EaselCaptureViewport(width: 800, height: 600, scrollX: 10, scrollY: 240, pageZoom: 1.25)
        let fullCrop = try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1)
        let boundaries = LiveCaptureBoundaries(), stable = try fresh()
        let coordinator = EaselCaptureCoordinator(environment: boundaries.environment)
        coordinator.capture(web: stable.web, store: stable.store, window: stable.window)
        check(boundaries.snapshots.isEmpty && boundaries.previews.isEmpty, "Capture waits for the initial viewport sample before requesting pixels")
        boundaries.viewports[0](.success(before)); boundaries.viewports[0](.success(moved))
        check(boundaries.snapshots.count == 1, "A duplicate initial sample cannot start a second snapshot")
        boundaries.snapshots[0](.success(pageRaster)); boundaries.snapshots[0](.success(pageRaster))
        check(boundaries.previews.isEmpty && boundaries.viewports.count == 2, "Snapshot completion waits for exactly one final geometry sample")
        boundaries.viewports[1](.success(before)); boundaries.viewports[1](.success(moved))
        check(boundaries.previews.count == 1 && boundaries.previews[0].source.capturedViewport == before, "Equal samples bind immutable geometry to exactly one preview")
        let draft = EaselCapturePreviewState(source: boundaries.previews[0].source, raster: pageRaster)
        draft.isLive = true; draft.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let choice = try draft.choice()
        let expectedCrop = try EaselCaptureCrop(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        check(choice.liveGeometry?.viewport == before && choice.liveGeometry?.crop == expectedCrop && choice.raster.pixelWidth == 60 && choice.raster.pixelHeight == 40,
              "The live choice couples the sampled native viewport with the selected region and actual cropped pixels")
        rejected = false
        do { _ = try stable.store.publishEaselCapture(pageRaster, from: boundaries.previews[0].source, destination: .new(title: "Forged viewport"), liveGeometry: EaselCaptureGeometry(viewport: moved, crop: fullCrop)) }
        catch { rejected = true }
        check(rejected && stable.store.library.easels?.isEmpty != false, "A prepared source refuses replacement geometry before staging a saved board")
        try boundaries.previews[0].accept(choice)
        if case .liveCapture(let saved) = stable.store.library.easels?.first?.items.first?.content {
            let savedPixels = try stable.store.easelAssets(for: BrowserProfile.defaultID).read(saved.previewAssetID)
            check(saved.viewport == before && saved.crop == choice.liveGeometry?.crop && saved.pixelWidth == 60 && saved.pixelHeight == 40 && savedPixels == choice.raster.data,
                  "Acceptance atomically publishes the matching live definition and actual cropped fallback")
        } else { check(false, "Acceptance atomically publishes the matching live definition and actual cropped fallback") }
        let unstable = try fresh(), changed = LiveCaptureBoundaries()
        let changedCoordinator = EaselCaptureCoordinator(environment: changed.environment)
        changedCoordinator.capture(web: unstable.web, store: unstable.store, window: unstable.window)
        changed.viewports[0](.success(before)); changed.snapshots[0](.success(pageRaster)); changed.viewports[1](.success(moved))
        let changedDraft = EaselCapturePreviewState(source: changed.previews[0].source, raster: pageRaster)
        changedDraft.isLive = true; rejected = false
        do { _ = try changedDraft.choice() } catch { rejected = true }
        check(rejected && changed.previews[0].source.capturedViewport == nil, "Scrolling during the snapshot disables a misleading live capture")
        changedDraft.isLive = false
        try changed.previews[0].accept(try changedDraft.choice())
        if case .image = unstable.store.library.easels?.first?.items.first?.content { check(true, "A moving page can still be saved as its explicit static preview") }
        else { check(false, "A moving page can still be saved as its explicit static preview") }
        let unavailable = try fresh(), failed = LiveCaptureBoundaries()
        let failedCoordinator = EaselCaptureCoordinator(environment: failed.environment)
        failedCoordinator.capture(web: unavailable.web, store: unavailable.store, window: unavailable.window)
        failed.viewports[0](.failure(OutputCheckError.expected)); failed.snapshots[0](.success(pageRaster)); failed.viewports[1](.success(before))
        check(failed.previews.count == 1 && failed.previews[0].source.capturedViewport == nil, "A failed geometry read preserves static capture without inventing live coordinates")
        try failed.previews[0].accept(nil)
        let canceled = try fresh(), pending = LiveCaptureBoundaries()
        let canceledCoordinator = EaselCaptureCoordinator(environment: pending.environment)
        canceledCoordinator.capture(web: canceled.web, store: canceled.store, window: canceled.window)
        canceled.store.invalidateDocumentIdentity(for: canceled.web); pending.viewports[0](.success(before))
        check(pending.snapshots.isEmpty && !canceledCoordinator.isBusy(in: canceled.window), "Navigation while sampling cancels the old capture before snapshot or publication")
        let late = try fresh(), lateBoundaries = LiveCaptureBoundaries()
        let lateCoordinator = EaselCaptureCoordinator(environment: lateBoundaries.environment)
        lateCoordinator.capture(web: late.web, store: late.store, window: late.window)
        lateBoundaries.viewports[0](.success(before)); lateBoundaries.snapshots[0](.success(pageRaster))
        late.store.invalidateEaselImages(for: BrowserProfile.defaultID); lateBoundaries.viewports[1](.success(before))
        check(lateBoundaries.previews.isEmpty && !lateCoordinator.isBusy(in: late.window), "Profile retirement during final sampling cannot open a stale preview")
        let local = try fresh(), localBoundaries = LiveCaptureBoundaries()
        local.web.fixtureURL = URL(string: "file:///tmp/owned-capture.html")!
        let localCoordinator = EaselCaptureCoordinator(environment: localBoundaries.environment)
        localCoordinator.capture(web: local.web, store: local.store, window: local.window)
        localBoundaries.snapshots[0](.success(pageRaster))
        let localDraft = EaselCapturePreviewState(source: localBoundaries.previews[0].source, raster: pageRaster)
        localDraft.isLive = true; rejected = false
        do { _ = try localDraft.choice() } catch { rejected = true }
        check(localBoundaries.viewports.isEmpty && rejected, "Local-file capture remains static and never acquires live website coordinates")
        try localBoundaries.previews[0].accept(nil)
        print("Easel live capture pipeline checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}

@MainActor private final class LiveCaptureBoundaries {
    var viewports: [(Result<EaselCaptureViewport, Error>) -> Void] = []
    var snapshots: [(Result<EaselRaster, Error>) -> Void] = []
    var previews: [(source: EaselCaptureSource, accept: (EaselCaptureChoice?) throws -> Void)] = []
    var environment: EaselCaptureEnvironment {
        EaselCaptureEnvironment(snapshot: { _, done in self.snapshots.append(done) },
            preview: { source, _, _, done in self.previews.append((source, done)); return {} },
            viewport: { _, done in self.viewports.append(done) })
    }
}
