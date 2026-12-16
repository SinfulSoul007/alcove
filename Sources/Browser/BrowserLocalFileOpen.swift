import AppKit
import BrowserCore
import UniformTypeIdentifiers

/// A chooser lifetime, retained only by its original window while choosing and
/// by an ephemeral pending native intent after acceptance. Never persisted.
@MainActor final class BrowserLocalFileOpenRequest {
    weak var window: NSWindow?
    weak var store: BrowserStore?
    weak var writer: BrowserStore?
    weak var source: (any BrowserPageSource)?
    weak var hostOwner: BrowserWindowOwner?
    weak var view: NSView?
    let panel: NSOpenPanel
    let request: BrowserNativeURLNavigationRequest
    let original: BrowserCore.Tab
    let generation: UUID
    let location: BrowserPageLocation
    let documentGeneration: UInt64?
    let lease: UUID
    var observations: [NSObjectProtocol] = []
    var presenting = false, completed = false, accepted = false, cancelled = false
    var dispatched = false
    var unclassifiedSheetEvents = 0
    init(window: NSWindow, store: BrowserStore, source: any BrowserPageSource,
         hostOwner: BrowserWindowOwner, lease: UUID, panel: NSOpenPanel,
         request: BrowserNativeURLNavigationRequest, original: BrowserCore.Tab,
         generation: UUID, location: BrowserPageLocation, documentGeneration: UInt64?, view: NSView?) {
        self.window = window; self.store = store; writer = store.metadataWriter; self.source = source
        self.hostOwner = hostOwner; self.lease = lease; self.panel = panel; self.request = request
        self.original = original; self.generation = generation; self.location = location
        self.documentGeneration = documentGeneration; self.view = view
    }
    var binding: StoredPageBinding? {
        if case .prepared(let binding) = location { return binding }; return nil
    }
    deinit { for observation in observations { NotificationCenter.default.removeObserver(observation) } }
}

extension AppDelegate {
    func canOpenLocalFile(in candidate: NSWindow?) -> Bool {
        guard !EngineNativeEvents.isDelivering, !terminalCleanupComplete,
              ExtensionManagerWindowController.active == nil, BrowserNativeExtensionManagerWindow.active == nil,
              let window = candidate, activeBrowserWindow === window, window.isVisible,
              window.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
              localFileOpenRequests[ObjectIdentifier(window)] == nil,
              !pageOutput.isBusy(in: window), let store = browserStore(in: window),
              windows[window] === store, primaryOwners[window] != nil, primaryLeases[window] != nil,
              store.pageEngine == .chromium, store.extensionPopupProfileID == nil,
              store.acceptsNewRuntimeWork, store.nativeProfileAuthorityValid, store.nativeProfileBindingReady,
              !store.awaitingInitialMetadata, !store.profileInUse, !store.profileDataOperationInProgress,
              store.isPrivate || store.savingEnabled, !store.profileUnavailable(store.activeProfileID),
              !store.commandVisible, !store.onboardingVisible, store.presentedPanel == nil,
              let id = store.focusedID, store.tab(id) != nil,
              store.profileID(for: id) == store.activeProfileID, store.nativeTabCloseRequests[id] == nil,
              store.pageSource != nil else { return false }
        return true
    }

    /// Cached model/presentation checks only; SDK queries finish before callers
    /// use this as their final validating closure at the load boundary.
    private func currentLocalFileOpen(_ job: BrowserLocalFileOpenRequest) -> Bool {
        guard !job.cancelled, job.unclassifiedSheetEvents == 0,
              let window = job.window, let store = job.store, let writer = job.writer,
              let source = job.source, let hostOwner = job.hostOwner,
              !EngineNativeEvents.isDelivering, !terminalCleanupComplete,
              ExtensionManagerWindowController.active == nil, BrowserNativeExtensionManagerWindow.active == nil,
              windows[window] === store, primaryOwners[window] === hostOwner, primaryLeases[window] == job.lease,
              activeBrowserWindow === window, window.isVisible,
              window.attachedSheet == nil || window.attachedSheet === job.panel,
              NSApp.keyWindow?.sheetParent == nil || NSApp.keyWindow?.sheetParent === window,
              !pageOutput.isBusy(in: window), store.pageEngine == .chromium,
              store.extensionPopupProfileID == nil, store.acceptsNewRuntimeWork,
              store.nativeProfileAuthorityValid, !store.awaitingInitialMetadata, !store.profileInUse,
              !store.profileDataOperationInProgress, store.isPrivate || store.savingEnabled,
              store.metadataWriter === writer, writer.acceptsNewRuntimeWork,
              !writer.awaitingInitialMetadata, !writer.profileInUse,
              store.isPrivate || (writer.savingEnabled && writer.vault != nil),
              !store.commandVisible, !store.onboardingVisible, store.presentedPanel == nil,
              store.focusedID == job.original.id, store.tabSelectionGeneration == job.generation,
              store.activeProfileID == job.request.profileID, store.space.id == job.request.spaceID,
              store.profileID(for: job.original.id) == job.request.profileID,
              !store.profileUnavailable(job.request.profileID), store.nativeTabCloseRequests[job.original.id] == nil,
              store.pageSource === source, store.pageSourceAttachmentID == job.request.attachmentID,
              store.pageSourceOwnerID == job.request.ownerID, store.nativeURLAuthorityEpoch == job.request.authorityEpoch,
              store.windowGroup.map(ObjectIdentifier.init) == job.request.groupID, store.windowGroupID == job.request.windowID,
              (store.windowGroup?.presentation(tabID: job.original.id, in: store) ?? .owned) == .owned else { return false }
        if !job.accepted {
            guard localFileOpenRequests[ObjectIdentifier(window)] === job,
                  store.nativeProfileBindingReady, store.tab(job.original.id)?.url == job.original.url,
                  source.pageLocation(tabID: job.original.id, profileID: job.request.profileID) == job.location else { return false }
        }
        if let binding = job.binding {
            guard let documentGeneration = job.documentGeneration,
                  (job.dispatched || source.documentGeneration(for: binding) == documentGeneration),
                  source.pageLocation(tabID: job.original.id, profileID: job.request.profileID) == .prepared(binding),
                  let view = job.view, view.window === window else { return false }
        }
        return true
    }

    @objc func openLocalFile() {
        guard let window = activeBrowserWindow, canOpenLocalFile(in: window),
              let store = windows[window], let source = store.pageSource,
              let hostOwner = primaryOwners[window], let lease = primaryLeases[window],
              let id = store.focusedID, let original = store.tab(id) else { return }
        let generation = store.tabSelectionGeneration, version = source.presentationVersion
        let profile = store.activeProfileID
        let location = source.pageLocation(tabID: id, profileID: profile)
        let request: BrowserNativeURLNavigationRequest
        do { request = try store.nativeURLNavigationRequest() }
        catch { return }
        let view: NSView?
        let documentGeneration: UInt64?
        switch location {
        case .prepared(let binding):
            guard binding.tabID == id, binding.context.ownerID == request.ownerID,
                  binding.context.profileID == profile, binding.context.isPrivate == store.isPrivate,
                  let cachedGeneration = source.documentGeneration(for: binding),
                  let page = source.resolve(tabID: id, profileID: profile, ownerID: request.ownerID),
                  page.binding == binding, page.backend.engine == .chromium,
                  page.backend.navigationSnapshot?.context == binding.context, source.isCurrent(binding),
                  let nativeView = page.backend.nativeView, nativeView.window === window else { return }
            view = nativeView
            documentGeneration = cachedGeneration
        case .unprepared: view = nil; documentGeneration = nil
        case .unavailable: return
        }
        // Factory and native getters may synchronously call back into the host.
        let panel = makeOpenFilePanel()
        guard source.presentationVersion == version else { return }
        let job = BrowserLocalFileOpenRequest(window: window, store: store, source: source,
            hostOwner: hostOwner, lease: lease, panel: panel, request: request, original: original,
            generation: generation, location: location, documentGeneration: documentGeneration, view: view)
        guard localFileOpenRequests[ObjectIdentifier(window)] == nil else { return }
        localFileOpenRequests[ObjectIdentifier(window)] = job
        guard currentLocalFileOpen(job) else { cancelLocalFileOpen(job); return }
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.html, .pdf, .plainText]; panel.allowsOtherFileTypes = false
        panel.prompt = "Open"
        job.observations.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak job] _ in
            MainActor.assumeIsolated { if let job { self?.cancelLocalFileOpen(job) } }
        })
        job.observations.append(NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main) { [weak self, weak job] _ in
            MainActor.assumeIsolated {
                guard let self, let job, let window = job.window, !job.cancelled else { return }
                if job.accepted { self.cancelLocalFileOpen(job); return }
                if job.presenting || window.attachedSheet === job.panel || job.panel.sheetParent === window { return }
                // willBegin may precede sheet attachment. Classify on the next
                // main turn, and deny acceptance while that event is unresolved.
                job.unclassifiedSheetEvents += 1
                DispatchQueue.main.async { [weak self, weak job] in
                    guard let self, let job, let window = job.window, !job.cancelled else { return }
                    job.unclassifiedSheetEvents -= 1
                    if window.attachedSheet !== job.panel && job.panel.sheetParent !== window { self.cancelLocalFileOpen(job) }
                }
            }
        })
        job.presenting = true
        panel.beginSheetModal(for: window) { [weak self, weak job, weak store] result in
            guard let self, let job, let store, !job.completed else { return }
            guard result == .OK else { self.finishLocalFileChoice(job); return }
            let urls = job.panel.urls
            guard urls.count == 1, let file = urls.first, BrowserLocalFileURLPolicy.permits(file),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  self.currentLocalFileOpen(job), let acceptedOriginal = store.tab(job.original.id),
                  acceptedOriginal.url == job.original.url else { self.finishLocalFileChoice(job); return }
            // The chooser has finished. Only the ephemeral pending intent keeps
            // its captured authority alive, without retaining the native source.
            job.accepted = true
            self.finishLocalFileChoice(job)
            let selection = BrowserSelectedLocalFile(url: file, original: acceptedOriginal, binding: job.binding,
                validating: { [weak self, job] in self?.currentLocalFileOpen(job) == true },
                didDispatch: { [job] in job.dispatched = true })
            do { try store.navigateNativePage(userSelectedFile: selection, request: job.request, generation: job.generation) }
            catch { if store.acceptsNewRuntimeWork { store.message = error.localizedDescription } }
        }
        job.presenting = false
    }

    private func finishLocalFileChoice(_ job: BrowserLocalFileOpenRequest) {
        job.completed = true
        if let window = job.window, localFileOpenRequests[ObjectIdentifier(window)] === job {
            localFileOpenRequests.removeValue(forKey: ObjectIdentifier(window))
        }
    }
    private func cancelLocalFileOpen(_ job: BrowserLocalFileOpenRequest) {
        guard !job.cancelled else { return }
        job.cancelled = true
        let choosing = !job.completed
        finishLocalFileChoice(job)
        if choosing { job.panel.cancel(nil) }
    }
    func cancelLocalFileOpenChoices() {
        for job in Array(localFileOpenRequests.values) { cancelLocalFileOpen(job) }
    }
}
