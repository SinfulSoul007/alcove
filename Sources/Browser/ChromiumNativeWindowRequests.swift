#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Retains the actual supplied profile and empty host across the synchronous
/// SDK factory. All scope, model, tab-strip, mount and show work is deferred.
@MainActor final class ChromiumNativeWindowRequests {
    @MainActor private final class Request {
        let profile: ArdiaCoreProfile, surface: ChromiumWindowSurface, compact: Bool
        var hold: EngineProfileLease<ArdiaCoreProfile>?
        var releaseParent: (@MainActor () -> Void)?
        var runtime: ChromiumWindowRuntime?
        var store: BrowserStore?
        var imported: [ObjectIdentifier: BrowserCore.Tab] = [:]
        var importedPages: [ObjectIdentifier: ArdiaCoreTab] = [:]
        var selectedPage: ObjectIdentifier?
        var errorView: FailureView?
        let state = EngineNativeWindowAdoptionState<ArdiaCoreTab>()
        var attached = false
        init(profile: ArdiaCoreProfile, surface: ChromiumWindowSurface, compact: Bool, hold: EngineProfileLease<ArdiaCoreProfile>?) {
            self.profile = profile; self.surface = surface; self.compact = compact; self.hold = hold
        }
    }
    @MainActor private final class FailureView: NSView {
        var retry: (@MainActor () -> Void)?, close: (@MainActor () -> Void)?
        init(frame: NSRect, retry: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void) {
            self.retry = retry; self.close = close; super.init(frame: frame)
            autoresizingMask = [.width, .height]
            let message = NSTextField(wrappingLabelWithString: "Alcove couldn’t open this window. Your page is still open. Try again, or close the window.")
            let retryButton = NSButton(title: "Try Again", target: self, action: #selector(retryNow))
            let closeButton = NSButton(title: "Close Window", target: self, action: #selector(closeNow))
            let row = NSStackView(views: [retryButton, closeButton]); row.orientation = .horizontal
            let stack = NSStackView(views: [message, row]); stack.orientation = .vertical; stack.spacing = 16
            stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
            NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor), stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440), stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24)])
        }
        required init?(coder: NSCoder) { nil }
        @objc private func retryNow() { retry?() }
        @objc private func closeNow() { close?() }
    }
    private let runtime: ChromiumApplicationRuntime
    private weak var ui: BrowserApplicationUI?
    private var requests: [ObjectIdentifier: Request] = [:]
    private var observation: UUID?
    private var scheduled = false, stopped = false
    init(runtime: ChromiumApplicationRuntime, ui: BrowserApplicationUI) {
        self.runtime = runtime; self.ui = ui
        observation = runtime.application.observe { [weak self] in self?.schedule() }
    }
    func receive(profile: ArdiaCoreProfile, type: String) -> ArdiaCoreWindow? {
        guard !stopped, runtime.application.engineIsReady else { return nil }
        do {
            // Holding a known identity touches only Swift-owned pool records.
            let hold = runtime.application.retainNativeProfileIdentity(profile)
            let surface = try runtime.createNativeBrowserSurface(contentRect: NSRect(x: 0, y: 0, width: type == "popup" ? 760 : 1260, height: type == "popup" ? 600 : 820))
            let request = Request(profile: profile, surface: surface, compact: type == "popup", hold: hold)
            if let hold, let windows = ui?.host?.primaryWindows as? ChromiumPrimaryWindows,
               let token = windows.retainNativePrivateParent(hold) {
                request.releaseParent = { [weak windows] in windows?.releasePendingPrivateParent(token) }
            }
            requests[ObjectIdentifier(surface)] = request
            surface.didChangeNativeState = { [weak self] in self?.schedule() }
            schedule()
            return surface.owner
        } catch {
            runtime.reportUIStartupFailure(error); return nil
        }
    }
    private func schedule() {
        guard !stopped, !scheduled else { return }; scheduled = true
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, !self.stopped else { return }
            self.scheduled = false; self.drain()
        }
    }
    private func drain() {
        guard !stopped, !EngineNativeEvents.isDelivering else { return }
        for (id, request) in Array(requests) {
            if request.surface.isClosed {
                request.surface.didChangeNativeState = nil; request.hold?.close(); request.hold = nil
                request.releaseParent?(); request.releaseParent = nil
                requests.removeValue(forKey: id); continue
            }
            guard request.state.canWork(phase: request.runtime?.session.phase ?? .open), runtime.application.engineIsReady, let host = ui?.host,
                  !host.terminalCleanupComplete, let windows = host.primaryWindows as? ChromiumPrimaryWindows else { continue }
            do {
                windows.refreshNativeProfileAuthority()
                if !request.attached {
                    let state = request.profile.engineProfileState
                    guard !state.isDestroyed, let storage = EngineProfileDirectories.storageID(for: state.storageURL.lastPathComponent) else { throw BrowserPrimaryWindowError.unavailable }
                    let key = EngineProfileKey(storageID: storage, isPrivate: state.isPrivate)
                    let directories = try EngineProfileDirectories(root: runtime.application.root)
                    guard directories.matches(state, for: key), runtime.application.isStorageAvailable(key) else { throw BrowserPrimaryWindowError.unavailable }
                    let input = BrowserNativeWindowAdoptionRequest(window: request.surface.nativeWindow, key: key,
                        compact: request.compact, isCurrent: { [weak self, weak request] in
                            guard let self, let request else { return false }
                            return !self.stopped && self.runtime.application.engineIsReady && !request.surface.isClosed && request.surface.isAvailable && !request.profile.destroyed
                        }, prepare: { [weak self, weak request, weak windows] store, binding in
                            guard let self, let request, let windows else { throw BrowserPrimaryWindowError.unavailable }
                            let native = try request.runtime ?? self.runtime.adoptNativeBrowserSurface(request.surface, binding: binding, profile: request.profile,
                                onCreated: { [weak request] value in request?.runtime = value })
                            request.runtime = native; request.store = store
                            try native.session.recoverNativePages(profileID: binding.profileID)
                            try windows.reserveNativeWindow(native, binding: binding, store: store, prepareSource: { [weak self, weak request, weak store] source in
                                guard let self, let request, let store else { throw BrowserPrimaryWindowError.unavailable }
                                try self.importPages(request, store: store, source: source)
                            })
                            request.hold?.close(); request.hold = nil
                        })
                    _ = try BrowserNativeWindowAdoption(host: host).adopt(input)
                    request.attached = true
                    request.releaseParent?(); request.releaseParent = nil
                }
                if let store = request.store, let source = store.pageSource { try importPages(request, store: store, source: source) }
                if let store = request.store, windows.canPresent(request.surface.nativeWindow, store: store) {
                    request.releaseParent?(); request.releaseParent = nil
                    request.errorView?.removeFromSuperview(); request.errorView = nil
                    if let active = request.surface.consumeShowRequest() {
                        if active { request.surface.nativeWindow.makeKeyAndOrderFront(nil) }
                        else { request.surface.owner.showInactive() }
                    }
                }
            } catch {
                guard request.state.fail(phase: request.runtime?.session.phase ?? .open) else { continue }
                if let store = request.store, host.windows[request.surface.nativeWindow] === store { request.attached = true }
                else if let store = request.store { windows.discardNativeReservation(store: store) }
                showFailure(request)
            }
        }
    }
    private func importPages(_ request: Request, store: BrowserStore, source: any BrowserPageSource) throws {
        guard !EngineNativeEvents.isDelivering, let native = request.runtime, native.session.phase == .open,
              let source = source as? ChromiumStoredPages, store.pageSource === source,
              store.pageSourceOwnerID == native.session.pageBackendOwnerID,
              !request.profile.destroyed else { throw BrowserPrimaryWindowError.unavailable }
        let pages = request.surface.pages(for: request.profile)
        let active = request.surface.lastActivatedTab ?? (request.selectedPage == nil ? pages.first : nil)
        for page in pages {
            guard let context = native.session.context(for: page), page.profile === request.profile else { continue }
            let identity = ObjectIdentifier(page)
            let value = request.imported[identity] ?? BrowserCore.Tab(title: page.title.isEmpty ? "Page" : page.title, url: page.url.isEmpty ? "about:blank" : page.url)
            request.imported[identity] = value
            request.importedPages[identity] = page
            let selected = active === page && request.selectedPage != identity
            _ = try store.importNativeWindowPage(value, profileID: context.profileID, source: source,
                ownerID: native.session.pageBackendOwnerID, selected: selected, bind: { id in
                    try request.state.binding(for: page, tabID: id, context: context, isCurrent: source.isCurrent,
                        make: { try source.bind(tabID: id, page: page, in: native) })
                })
            if selected { request.selectedPage = identity }
        }
        for (identity, page) in Array(request.importedPages) where page.closed {
            guard let value = request.imported[identity], source.knownTabID(for: page) == value.id,
                  store.pageSource === source, store.pageSourceOwnerID == native.session.pageBackendOwnerID,
                  store.acceptsNewRuntimeWork, runtime.application.engineIsReady else { continue }
            store.commitClosedTab(value.id)
            request.imported.removeValue(forKey: identity); request.importedPages.removeValue(forKey: identity)
        }
    }
    private func showFailure(_ request: Request) {
        guard !stopped, runtime.application.engineIsAlive, !request.surface.isClosed else { return }
        let container = request.surface.owner.hostView
        if request.errorView == nil {
            let view = FailureView(frame: container.bounds, retry: { [weak self, weak request] in
                guard let self, let request, self.runtime.application.engineIsReady else { return }
                if request.attached, let store = request.store, let windows = self.ui?.host?.primaryWindows as? ChromiumPrimaryWindows {
                    do { try windows.retryNativeWindow(request.surface.nativeWindow, store: store) } catch { return }
                }
                request.state.retry(); self.schedule()
            }, close: { [weak request] in
                guard let request, !EngineNativeEvents.isDelivering else { return }
                if let native = request.runtime { _ = native.session.requestClose() }
                else { request.surface.requestClose() }
            })
            request.errorView = view; container.addSubview(view)
        }
        request.surface.owner.showInactive()
    }
    func retry() { for request in requests.values { request.state.retry() }; schedule() }
    func stop() {
        guard !stopped else { return }; stopped = true
        if let observation { runtime.application.removeObserver(observation) }; observation = nil
        let old = Array(requests.values); requests.removeAll()
        for request in old {
            request.surface.didChangeNativeState = nil; request.hold?.close(); request.hold = nil
            request.releaseParent?(); request.releaseParent = nil
        }
    }
}
#endif
