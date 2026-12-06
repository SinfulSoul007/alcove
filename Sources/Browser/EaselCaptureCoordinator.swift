import AppKit
import WebKit
import BrowserCore

struct EaselCaptureChoice {
    let raster: EaselRaster
    let destination: EaselCaptureDestination
    var liveGeometry: EaselCaptureGeometry? = nil
}
@MainActor struct EaselCaptureEnvironment {
    var snapshot: (WKWebView, @escaping (Result<EaselRaster, Error>) -> Void) -> Void
    var preview: (EaselCaptureSource, EaselRaster, NSWindow, @escaping (EaselCaptureChoice?) throws -> Void) -> (() -> Void)
    var viewport: ((WKWebView, @escaping (Result<EaselCaptureViewport, Error>) -> Void) -> Void)? = nil
    static var live: Self { EaselCaptureNative().environment }
}

@MainActor final class EaselCaptureCoordinator {
    private final class Job {
        enum Phase { case before, snapshot, after, ready, preview, publishing }
        let source: EaselCaptureSource
        var phase: Phase = .before
        var beforeViewport: EaselCaptureViewport?
        var readiness: EaselSheetReadiness?
        var cancelPresentation: (() -> Void)?
        var monitor: Task<Void, Never>?
        var publication: Task<Void, Never>?
        var snapshotReceived: Bool { phase == .ready || phase == .preview || phase == .publishing }
        init(source: EaselCaptureSource) { self.source = source }
        deinit { monitor?.cancel(); publication?.cancel() }
    }
    private let environment: EaselCaptureEnvironment
    private var jobs: [ObjectIdentifier: Job] = [:]
    init(environment: EaselCaptureEnvironment? = nil) { self.environment = environment ?? .live }
    func isBusy(in window: NSWindow) -> Bool { jobs[ObjectIdentifier(window)] != nil }
    func capture(native target: BrowserNativeEaselCaptureTarget) {
        guard let window = target.window, jobs[ObjectIdentifier(window)] == nil else { return }
        do { start(try EaselCaptureSource(native: target), in: window) }
        catch { target.store?.message = "Bring the page into this window before capturing it." }
    }
    func capture(web: WKWebView, store: BrowserStore, window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard jobs[key] == nil else { return }
        let source: EaselCaptureSource
        do { source = try EaselCaptureSource(web: web, store: store, window: window) }
        catch { store.message = "Bring the page into this window before capturing it."; return }
        start(source, in: window)
    }
    func capture(liveCapture: EaselLivePageKey, store: BrowserStore, window: NSWindow, replacingSource: Bool) {
        guard jobs[ObjectIdentifier(window)] == nil else { return }
        do {
            let source = try EaselCaptureSource(liveCapture: liveCapture, store: store, window: window, replacingSource: replacingSource)
            start(source, in: window)
        } catch { store.message = error.localizedDescription }
    }
    private func start(_ source: EaselCaptureSource, in window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard jobs[key] == nil, source.isCurrent else { return }
        guard source.renderedWeb != nil || source.isNative else { return }
        let job = Job(source: source); jobs[key] = job
        source.store?.revision += 1
        job.monitor = Task { [weak self, weak job] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let job, self.jobs[key] === job else { return }
                if !job.source.isCurrent { self.finish(key, job: job); return }
                if !job.snapshotReceived, ContinuousClock.now >= deadline {
                    job.source.store?.message = "This page took too long to capture. Try again."
                    self.finish(key, job: job); return
                }
            }
        }
        if source.canCaptureLive, let read = environment.viewport, let rendered = source.renderedWeb {
            read(rendered) { [weak self, weak job] result in
                guard let self, let job, self.jobs[key] === job, job.phase == .before else { return }
                guard job.source.isCurrent else { self.finish(key, job: job); return }
                if case .success(let viewport) = result { job.beforeViewport = viewport }
                self.snapshot(key, job: job)
            }
        } else { snapshot(key, job: job) }
    }
    private func snapshot(_ key: ObjectIdentifier, job: Job) {
        job.phase = .snapshot
        let receive: (Result<EaselRaster, Error>) -> Void = { [weak self, weak job] result in
            guard let self, let job, self.jobs[key] === job, job.phase == .snapshot else { return }
            guard job.source.isCurrent else { self.finish(key, job: job); return }
            switch result {
            case .failure(let error):
                job.source.store?.message = "Couldn’t capture this page. " + error.localizedDescription
                self.finish(key, job: job)
            case .success(let raster):
                if job.source.canCaptureLive, let read = self.environment.viewport, let rendered = job.source.renderedWeb {
                    job.phase = .after
                    read(rendered) { [weak self, weak job] result in
                        guard let self, let job, self.jobs[key] === job, job.phase == .after else { return }
                        guard job.source.isCurrent else { self.finish(key, job: job); return }
                        if case .success(let viewport) = result, viewport == job.beforeViewport {
                            job.source.bindCapturedViewport(viewport)
                        }
                        self.preview(raster, key: key, job: job)
                    }
                } else { self.preview(raster, key: key, job: job) }
            }
        }
        if let rendered = job.source.renderedWeb { environment.snapshot(rendered, receive) }
        else if !job.source.snapshotNative(receive) {
            if job.source.isCurrent { job.source.store?.message = "This page is not ready to capture. Try again after it finishes loading." }
            finish(key, job: job)
        }
    }
    private func preview(_ raster: EaselRaster, key: ObjectIdentifier, job: Job) {
        guard let window = job.source.window else { finish(key, job: job); return }
        if let target = job.source.liveTarget {
            guard let viewport = job.source.capturedViewport else {
                job.source.store?.message = "The page moved while capturing its preview. Try again after it settles."
                finish(key, job: job); return
            }
            if !target.replacingSource {
                do {
                    guard let store = job.source.store else { throw SearchInputError.contextChanged }
                    let crop = target.definition.crop
                    let clipped = try raster.cropped(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height))
                    try publishLivePreview(clipped, geometry: EaselCaptureGeometry(viewport: viewport, crop: crop), store: store, key: key, job: job)
                } catch {
                    job.source.store?.message = "Couldn’t update this preview. " + error.localizedDescription
                    finish(key, job: job)
                }
                return
            }
        }
        job.phase = .ready
        job.readiness = EaselSheetReadiness(window: window, isCurrent: { [weak self, weak job] in
            guard let self, let job, self.jobs[key] === job else { return false }
            return job.source.isCurrent
        }, ready: { [weak self, weak job] in
            guard let self, let job, self.jobs[key] === job, job.phase == .ready, let window = job.source.window else { return }
            job.phase = .preview
            let cancel = self.environment.preview(job.source, raster, window) { [weak self, weak job] choice in
                guard let self, let job, self.jobs[key] === job, job.phase == .preview else { return }
                guard let choice else { self.finish(key, job: job); return }
                guard job.source.isCurrent, let store = job.source.store else { throw SearchInputError.contextChanged }
                if let target = job.source.liveTarget {
                    guard case .existing(let id, let revision) = choice.destination, id == target.easelID,
                          revision == target.revision, let geometry = choice.liveGeometry else { throw SearchInputError.contextChanged }
                    try self.publishLivePreview(choice.raster, geometry: geometry, store: store, key: key, job: job)
                    return
                } else {
                    _ = try store.publishEaselCapture(choice.raster, from: job.source, destination: choice.destination, liveGeometry: choice.liveGeometry)
                }
                self.finish(key, job: job)
            }
            if self.jobs[key] === job { job.cancelPresentation = cancel } else { cancel() }
        }, canceled: { [weak self, weak job] in
            guard let self, let job, self.jobs[key] === job else { return }
            job.source.store?.message = "Page capture was canceled because its window changed or it waited too long. Try again."
            self.finish(key, job: job)
        })
        job.readiness?.start()
    }
    private func publishLivePreview(_ raster: EaselRaster, geometry: EaselCaptureGeometry,
                                    store: BrowserStore, key: ObjectIdentifier, job: Job) throws {
        guard let preparation = try store.prepareEaselLivePreviewReturn(raster, from: job.source, liveGeometry: geometry) else {
            _ = try store.publishEaselLivePreview(raster, from: job.source, liveGeometry: geometry)
            finish(key, job: job)
            return
        }
        job.phase = .publishing
        job.publication = Task { @MainActor [weak self, weak job] in
            guard let self, let job else { return }
            do {
                try Task.checkCancellation()
                guard self.jobs[key] === job, job.phase == .publishing, job.source.isCurrent else { throw CancellationError() }
                try await store.returnEaselLivePagesBeforeEdit(preparation)
                try Task.checkCancellation()
                guard self.jobs[key] === job, job.source.isCurrent else { throw CancellationError() }
                do {
                    _ = try store.publishEaselLivePreview(raster, from: job.source, liveGeometry: geometry)
                } catch {
                    // A failed durable write may itself lock saving. Report
                    // that error in the context validated just before the call.
                    if self.jobs[key] === job { store.message = "Couldn’t save this capture. " + error.localizedDescription }
                }
                self.finish(key, job: job)
            } catch is CancellationError {
                self.finish(key, job: job)
            } catch {
                if self.jobs[key] === job, job.source.isCurrent { store.message = "Couldn’t save this capture. " + error.localizedDescription }
                self.finish(key, job: job)
            }
        }
    }
    private func finish(_ key: ObjectIdentifier, job: Job) {
        guard jobs[key] === job else { return }
        jobs.removeValue(forKey: key); job.monitor?.cancel(); job.monitor = nil
        job.publication?.cancel(); job.publication = nil
        if let store = job.source.store, !store.isShuttingDown { store.revision += 1 }
        job.readiness?.cancel(); job.readiness = nil
        let cancel = job.cancelPresentation; job.cancelPresentation = nil; cancel?()
    }
    func cancel(in window: NSWindow) {
        let key = ObjectIdentifier(window)
        if let job = jobs[key] { finish(key, job: job) }
    }
}
