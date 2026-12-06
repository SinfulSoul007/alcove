import AppKit
import BrowserCore
import Combine
import PDFKit

@MainActor struct BrowserNativePagePDFTarget {
    let backend: any BrowserPageBackend
    let binding: StoredPageBinding
    let document: UUID
    let title: String?
    weak var store: BrowserStore?
    weak var source: (any BrowserPageSource)?
    weak var window: NSWindow?
    weak var parent: NSView?
    let isCurrent: @MainActor () -> Bool
    let canDispatch: @MainActor () -> Bool
    let canPresent: @MainActor () -> Bool
}

extension AppDelegate {
    func nativePDFTarget(in candidate: NSWindow?) -> BrowserNativePagePDFTarget? {
        guard !EngineNativeEvents.isDelivering, let window = candidate,
              outputTarget(in: window) == nil, !easelCapture.isBusy(in: window),
              let store = browserStore(in: window), store.pageEngine == .chromium,
              let tabID = store.focusedID, store.primaryPeekView == nil, store.quickPeekView(tabID) == nil,
              let source = store.pageSource,
              let attachment = store.pageSourceAttachmentID, let owner = store.pageSourceOwnerID,
              case let .prepared(binding) = source.pageLocation(tabID: tabID, profileID: store.activeProfileID),
              let generation = source.documentGeneration(for: binding) else { return nil }
        let selection = store.tabSelectionGeneration, profile = store.activeProfileID
        let current: @MainActor () -> Bool = { [weak self, weak window, weak store, weak source] in
            guard let self, let window, let store, let source,
                  !EngineNativeEvents.isDelivering, !self.terminalCleanupComplete,
                  self.windows[window] === store, store.acceptsNewRuntimeWork,
                  store.nativeProfileAuthorityValid, !store.awaitingInitialMetadata, !store.profileInUse,
                  store.pageEngine == .chromium, store.focusedID == tabID,
                  store.activeProfileID == profile, store.profileID(for: tabID) == profile,
                  !store.profileUnavailable(profile), store.pageSource === source,
                  store.pageSourceAttachmentID == attachment, store.pageSourceOwnerID == owner,
                  binding.context.ownerID == owner, binding.context.profileID == profile,
                  binding.context.isPrivate == store.isPrivate,
                  source.pageLocation(tabID: tabID, profileID: profile) == .prepared(binding),
                  source.documentGeneration(for: binding) == generation,
                  (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned else { return false }
            return true
        }
        let available: @MainActor () -> Bool = { [weak self, weak window, weak store] in
            guard current(), let self, let window, let store,
                  self.activeBrowserWindow === window, window.isVisible,
                  window.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
                  !self.pageOutput.isBusy(in: window), !store.onboardingVisible,
                  store.presentedPanel == nil, !store.commandVisible else { return false }
            return true
        }
        guard available(), let backend = store.pageBackend(forTabID: tabID),
              let snapshot = backend.navigationSnapshot, snapshot.context == binding.context,
              !snapshot.state.isLoading, let document = backend.outputDocumentID,
              let view = backend.nativeView, view.window === window, let parent = view.superview,
              let url = store.tab(tabID).flatMap({ URL(string: $0.url) }),
              ["http", "https", "file"].contains(url.scheme?.lowercased() ?? ""),
              available(), store.tabSelectionGeneration == selection else { return nil }
        let identity = BrowserPagePresentationIdentity(source: ObjectIdentifier(source), attachment: attachment, binding: binding)
        let mount = parent is NativePageHost ? NativePageHost.cachedPermissionLease(identity: identity, window: window) : nil
        guard !(parent is NativePageHost) || mount != nil else { return nil }
        let mounted: @MainActor () -> Bool = { [weak view, weak window, weak parent] in
            guard current(), let view, let window, let parent,
                  view.window === window, view.superview === parent else { return false }
            if let host = parent as? NativePageHost {
                return host.permitsNativeHandoff(view, binding: binding) && mount?.isCurrent() == true
            }
            return true
        }
        guard mounted(), available(), store.tabSelectionGeneration == selection else { return nil }
        return BrowserNativePagePDFTarget(backend: backend, binding: binding, document: document,
            title: store.tab(tabID)?.title, store: store, source: source, window: window, parent: parent,
            isCurrent: mounted,
            canDispatch: { [weak store] in available() && mounted() && store?.tabSelectionGeneration == selection },
            canPresent: { available() && mounted() })
    }
}

typealias BrowserNativePDFChooser = @MainActor (NSWindow, String, @escaping @MainActor (URL?) -> Void) -> (() -> Void)

@MainActor final class BrowserNativePDFExportController {
    @MainActor private final class Job {
        let key: ObjectIdentifier
        let target: BrowserNativePagePDFTarget
        var state = PagePDFExportState()
        var dispatched = false
        var callbackReceived = false
        var dismiss: (() -> Void)?
        var timeout: Task<Void, Never>?
        var validation: Task<Void, Never>?
        var notifications: [NSObjectProtocol] = []
        var sourceObservation: UUID?
        var modelObservation: AnyCancellable?
        init(target: BrowserNativePagePDFTarget, window: NSWindow) {
            self.target = target; key = ObjectIdentifier(window)
        }
        deinit { timeout?.cancel(); validation?.cancel(); notifications.forEach(NotificationCenter.default.removeObserver) }
    }
    private let output: PageOutputCoordinator
    private let choose: BrowserNativePDFChooser
    private let preparationTimeout: Duration
    private var jobs: [ObjectIdentifier: Job] = [:]
    init(output: PageOutputCoordinator, choose: BrowserNativePDFChooser? = nil, preparationTimeout: Duration = .seconds(30)) {
        self.output = output; self.choose = choose ?? Self.chooseNative; self.preparationTimeout = preparationTimeout
    }
    func isBusy(in window: NSWindow) -> Bool { jobs[ObjectIdentifier(window)] != nil }
    @discardableResult func start(target: BrowserNativePagePDFTarget) -> Bool {
        guard let window = target.window, !isBusy(in: window), !output.isBusy(in: window), target.canDispatch() else { return false }
        let job = Job(target: target, window: window); jobs[job.key] = job
        job.notifications.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak job] _ in
            MainActor.assumeIsolated { if let job { self?.finish(job, cancel: true) } }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification] {
            job.notifications.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak job] _ in
                MainActor.assumeIsolated { if let job { self?.reconcile(job) } }
            })
        }
        job.notifications.append(NotificationCenter.default.addObserver(forName: NativePageHost.permissionPresentationChanged,
            object: target.parent, queue: .main) { [weak self, weak job] _ in
                MainActor.assumeIsolated {
                    EngineNativeEvents.scheduleAfterDelivery { if let job { self?.reconcile(job) } }
                }
            })
        job.sourceObservation = target.source?.observe { [weak self, weak job] _, _ in
            guard let job else { return }
            EngineNativeEvents.scheduleAfterDelivery { [weak self, weak job] in if let job { self?.reconcile(job) } }
        }
        job.modelObservation = target.store?.objectWillChange.sink { [weak self, weak job] _ in
            Task { @MainActor in if let job { self?.reconcile(job) } }
        }
        job.timeout = Task { [weak self, weak job] in
            do { try await Task.sleep(for: self?.preparationTimeout ?? .seconds(30)) } catch { return }
            guard let self, let job, self.current(job), job.state.phase == .preparing else { return }
            self.fail(job, message: "Preparing this page took too long. Try exporting again.")
        }
        let accepted = target.backend.exportPDF(expectedDocument: target.document, expectedContext: target.binding.context,
            validating: { [weak self, weak job] in
                guard let self, let job else { return false }
                return self.current(job) && job.state.phase == .preparing && (job.dispatched ? target.isCurrent() : target.canDispatch())
            }) { [weak self, weak job] result in
                guard let self, let job, self.current(job), job.state.phase == .preparing, !job.callbackReceived else { return }
                job.callbackReceived = true
                guard job.target.isCurrent() else { self.finish(job, cancel: true); return }
                switch result {
                case .failure(let error): self.fail(job, message: error.message)
                case .success(let document):
                    // Parse on a worker without passing a PDFKit object across actors.
                    // Only immutable bounded bytes cross this boundary.
                    job.validation = Task { [weak self, weak job] in
                        let readable = await Task.detached(priority: .userInitiated) {
                            guard let pdf = PDFDocument(data: document.data) else { return false }
                            return !pdf.isLocked && !pdf.isEncrypted && pdf.pageCount > 0
                        }.value
                        guard !Task.isCancelled, let self, let job, self.current(job), job.state.phase == .preparing else { return }
                        guard job.target.isCurrent() else { self.finish(job, cancel: true); return }
                        guard readable else { self.fail(job, message: PagePDFFailure.invalid.message); return }
                        job.timeout?.cancel(); job.timeout = nil; job.validation = nil
                        guard job.state.receive(document) else { return }
                        self.reconcile(job)
                    }
                }
            }
        job.dispatched = accepted
        if !accepted { fail(job, message: PagePDFFailure.failed.message) }
        return accepted
    }
    private func current(_ job: Job) -> Bool { jobs[job.key] === job }
    private func reconcile(_ job: Job) {
        guard current(job) else { return }
        guard job.target.isCurrent() else { finish(job, cancel: true); return }
        guard job.state.phase == .ready, job.target.canPresent(), let window = job.target.window else { return }
        guard job.state.beginChoice() else { return }
        let dismiss = choose(window, PageOutputFormat.pdf.suggestedName(job.target.title)) { [weak self, weak job] destination in
            guard let self, let job, self.current(job), job.state.phase == .choosing else { return }
            guard let destination else { self.finish(job, cancel: false); return }
            guard let data = job.state.accept(destination: destination, authorized: job.target.isCurrent()) else {
                self.finish(job, cancel: true); return
            }
            // Native acceptance commits this snapshot. Source revocation cannot
            // revoke accepted IO or remove it from the existing termination drain.
            self.finish(job, cancel: false)
            self.output.writeAcceptedFile(data, to: destination,
                failureMessage: "Could not save the requested PDF. Check the destination and try again.")
        }
        if current(job), job.state.phase == .choosing { job.dismiss = dismiss }
        else { dismiss() }
    }
    private func fail(_ job: Job, message: String) {
        guard current(job) else { return }
        let stillCurrent = job.target.isCurrent()
        finish(job, cancel: true)
        if stillCurrent { job.target.store?.message = message }
    }
    private func finish(_ job: Job, cancel: Bool) {
        guard current(job) else { return }
        jobs.removeValue(forKey: job.key); job.state.cancel()
        job.timeout?.cancel(); job.timeout = nil; job.validation?.cancel(); job.validation = nil
        if let token = job.sourceObservation { job.target.source?.removeObserver(token); job.sourceObservation = nil }
        job.modelObservation = nil; job.notifications.forEach(NotificationCenter.default.removeObserver); job.notifications.removeAll()
        let dismiss = job.dismiss; job.dismiss = nil
        if cancel { dismiss?() }
    }
    func cancel(in window: NSWindow) { if let job = jobs[ObjectIdentifier(window)] { finish(job, cancel: true) } }
    func cancelAll() { for job in Array(jobs.values) { finish(job, cancel: true) } }
    private static func chooseNative(window: NSWindow, name: String, completion: @escaping @MainActor (URL?) -> Void) -> (() -> Void) {
        let panel = PageOutputNative.savePanel(name: name, format: .pdf)
        panel.beginSheetModal(for: window) { [weak panel] result in completion(result == .OK ? panel?.url : nil) }
        return { [weak panel] in panel?.cancel(nil) }
    }
}
