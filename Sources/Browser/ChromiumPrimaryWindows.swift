#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import ArdiaCore
import BrowserCore

/// Owns Alcove's UI subtree and observations; the engine owns the window itself.
@MainActor final class ChromiumPrimaryWindows: BrowserPrimaryWindowProviding {
    @MainActor private final class Entry {
        let runtime: ChromiumWindowRuntime, store: BrowserStore
        let callbacks: BrowserPrimaryWindowCallbacks
        var presentation: ChromiumWindowPresentation?
        var observations: [NSObjectProtocol] = []
        var confirmedClosed = false
        init(runtime: ChromiumWindowRuntime, store: BrowserStore, callbacks: BrowserPrimaryWindowCallbacks) {
            self.runtime = runtime; self.store = store; self.callbacks = callbacks
        }
    }
    let engine = BrowserPageEngine.chromium
    private let runtime: ChromiumApplicationRuntime
    private let profiles: BrowserProfileBindings
    private var entries: [NSWindow: Entry] = [:]
    private var stopped = false
    private lazy var extensionCatalog=ChromiumExtensionCatalog(runtime:runtime,locate:{[weak self] page in
        self?.extensionCatalogLocator(for:page)
    })
    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        profiles = BrowserProfileBindings(runtime: ChromiumProfileBindingsRuntime(runtime: runtime))
    }

    /// This first pass reads cached model identities only. It is safe on the
    /// engine callback stack; every actual engine/window query is in the locator.
    func permissionLocator(for page:ArdiaCoreTab) -> ChromiumPermissionRequests.Locator? {
        pageConsentLocator(for:page,normalProfile:nil)
    }
    func extensionConsentLocator(for page:ArdiaCoreTab?,profile:ArdiaCoreProfile) -> ChromiumPermissionRequests.Locator? {
        guard let page else { return nil }
        return pageConsentLocator(for:page,normalProfile:profile)
    }
    /// The outer factory is cached-only; the real profile/path belong to the
    /// exact deferred page target, never to the focused/default profile.
    func extensionCatalogLocator(for page:ArdiaCoreTab) -> ChromiumExtensionCatalog.Locator? {
        guard let locate=permissionLocator(for:page) else {return nil}
        return {[weak self,weak page] in
            guard let self,let page,!self.stopped,!EngineNativeEvents.isDelivering,
                  let target=locate(),!target.isPrivate,let profile=page.profile,
                  !profile.destroyed,!profile.offTheRecord else {return nil}
            let directory=profile.path
            let current:@MainActor()->Bool = {[weak self,weak page,weak profile] in
                guard let self,let page,let profile,!EngineNativeEvents.isDelivering,
                      !self.stopped,self.runtime.application.engineIsReady,page.profile === profile,
                      !profile.destroyed,!profile.offTheRecord,profile.path == directory else {return false}
                // Existing mount/writer/held lease/document/owner validation ends
                // on the original cached ticket after every native getter.
                return target.isCurrent()
            }
            guard let scope=EngineExtensionCatalogScope(profile:profile,directory:directory,isCurrent:current),current() else {return nil}
            return EnginePermissionTarget(surface:scope,isPrivate:false,isCurrent:current,observe:target.observe)
        }
    }
    @discardableResult func loadExtensionCatalog(for page:ArdiaCoreTab,complete:@escaping ChromiumExtensionCatalog.Requests.Completion) -> ChromiumExtensionCatalog.Cancel {
        extensionCatalog.load(for:page,complete:complete)
    }
    private func pageConsentLocator(for page:ArdiaCoreTab,normalProfile:ArdiaCoreProfile?) -> ChromiumPermissionRequests.Locator? {
        guard !stopped, runtime.application.engineIsReady else { return nil }
        let profileScope = normalProfile.map { EngineExtensionConsentProfileScope(expected:$0) }
        for (window,entry) in entries {
            guard normalProfile == nil || !entry.store.isPrivate,
                  !entry.confirmedClosed, let source = entry.store.pageSource as? ChromiumStoredPages,
                  let attachment = entry.store.pageSourceAttachmentID,
                  let ticket = source.permissionTicket(for:page,ownerID:entry.runtime.session.pageBackendOwnerID) else { continue }
            let writerID = ObjectIdentifier(entry.store.metadataWriter)
            return { [weak self,weak entry,weak source,weak page,weak window] in
                guard let self,let entry,let source,let page,let window,
                      !EngineNativeEvents.isDelivering, self.entries[window] === entry,
                      source.permissionPage(ticket) === page, let profile = page.profile, !profile.destroyed,
                      profileScope.map({ $0.matches(page:profile,storeIsPrivate:entry.store.isPrivate,pageIsPrivate:profile.offTheRecord,destroyed:profile.destroyed) }) ?? true else { return nil }
                let document = page.committedDocumentCount, store = entry.store
                let profileName:String?
                if profileScope != nil {
                    guard let metadata=store.metadataWriter.profiles.first(where:{$0.id == ticket.binding.context.profileID}) else { return nil }
                    profileName=metadata.name
                } else { profileName=nil }
                let current: @MainActor () -> Bool = { [weak self,weak entry,weak source,weak page,weak profile,weak window,weak store] in
                    guard let self,let entry,let source,let page,let profile,let window,let store,
                          !EngineNativeEvents.isDelivering, !self.stopped, self.runtime.application.engineIsReady,
                          self.entries[window] === entry, !entry.confirmedClosed, entry.runtime.session.phase == .open,
                          ObjectIdentifier(store.metadataWriter) == writerID,
                          store.authorizesNativePermission(source:source,attachmentID:attachment,binding:ticket.binding),
                          source.permissionPage(ticket) === page, page.profile === profile, !profile.destroyed,
                          profileScope.map({ $0.matches(page:profile,storeIsPrivate:store.isPrivate,pageIsPrivate:profile.offTheRecord,destroyed:profile.destroyed) }) ?? true,
                          profileScope == nil || store.metadataWriter.profiles.first(where:{$0.id == ticket.binding.context.profileID})?.name == profileName,
                          page.committedDocumentCount == document, window.isVisible, !window.isMiniaturized,
                          source.permissionPage(ticket) === page, page.committedDocumentCount == document,
                          self.entries[window] === entry, !entry.confirmedClosed, entry.runtime.session.phase == .open else { return false }
                    let authorized = store.authorizesNativePermission(source:source,attachmentID:attachment,binding:ticket.binding)
                    // All potentially reentrant engine/view queries are above.
                    // End on the original cached document/model/owner identity.
                    return authorized && ObjectIdentifier(store.metadataWriter) == writerID &&
                        source.permissionTicketIsCurrent(ticket,page:page) &&
                        (profileScope == nil || store.metadataWriter.profiles.first(where:{$0.id == ticket.binding.context.profileID})?.name == profileName) && !self.stopped &&
                        self.runtime.application.engineIsReady && self.entries[window] === entry &&
                        !entry.confirmedClosed && entry.runtime.session.phase == .open
                }
                guard current() else { return nil }
                return EnginePermissionTarget(surface:window,isPrivate:store.isPrivate,profileName:profileName,isCurrent:current,
                    canPresent:{ [weak window] in window?.attachedSheet == nil },observe:{ [weak self,weak source,weak store,weak window] callback in
                        guard let self,let source,let store,let window else { callback(); return {} }
                        let sourceToken = source.observe { _,_ in callback() }
                        let storeToken = store.observeProfileState(callback), writer = store.metadataWriter
                        let writerToken = writer === store ? nil : writer.observeProfileState(callback)
                        let application = self.runtime.application, applicationToken = application.observe(callback)
                        let operationToken = ProfileDataOperations.shared.observe(callback)
                        let names: [Notification.Name] = [NSWindow.willCloseNotification,NSWindow.didMiniaturizeNotification,
                            NSWindow.didEndSheetNotification,NSWindow.didChangeOcclusionStateNotification]
                        let notifications = names.map { name in
                            NotificationCenter.default.addObserver(forName:name,object:window,queue:.main) { _ in
                                MainActor.assumeIsolated { callback() }
                            }
                        }
                        let mountNotification = NotificationCenter.default.addObserver(forName:NativePageHost.permissionPresentationChanged,object:nil,queue:.main) { _ in
                            MainActor.assumeIsolated { callback() }
                        }
                        return { [weak source,weak store,weak writer,weak application] in
                            source?.removeObserver(sourceToken); store?.removeProfileStateObserver(storeToken)
                            if let writerToken { writer?.removeProfileStateObserver(writerToken) }
                            application?.removeObserver(applicationToken)
                            ProfileDataOperations.shared.removeObserver(operationToken)
                            notifications.forEach(NotificationCenter.default.removeObserver)
                            NotificationCenter.default.removeObserver(mountNotification)
                        }
                    })
            }
        }
        return nil
    }
    func createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow {
        guard !stopped, store.pageEngine == .chromium, store.acceptsNewRuntimeWork,
              !EngineNativeEvents.isDelivering else { throw BrowserPrimaryWindowError.unavailable }
        let compact = store.extensionPopupProfileID != nil
        let native = try runtime.createStartupWindow(isPrivate: store.isPrivate,
            contentRect: NSRect(x: 0, y: 0, width: compact ? 760 : 1260, height: compact ? 600 : 820))
        let window = native.window, entry = Entry(runtime: native, store: store, callbacks: callbacks)
        entries[window] = entry
        native.session.surface.shouldClose = { [weak self, weak entry] window in
            guard let self, let entry, self.entries[window] === entry, !entry.confirmedClosed else { return false }
            return entry.callbacks.shouldClose(window)
        }
        let events: [(Notification.Name, BrowserPrimaryWindowEvent)] = [
            (NSWindow.didBecomeKeyNotification, .becameKey), (NSWindow.didResignKeyNotification, .resignedKey),
            (NSWindow.didMoveNotification, .moved), (NSWindow.didResizeNotification, .resized),
            (NSWindow.willCloseNotification, .closed)]
        for (name, event) in events {
            entry.observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak entry] _ in
                MainActor.assumeIsolated {
                    guard let entry else { return }
                    if name == NSWindow.willCloseNotification { entry.confirmedClosed = true }
                    entry.callbacks.changed(entry.runtime.window, event)
                }
            })
        }
        do {
            try callbacks.register(window)
            entry.presentation = try ChromiumWindowPresentation(runtime: native, store: store, updates: updates)
            guard owns(window, store: store), entry.presentation?.host.isMounted == true else { throw BrowserPrimaryWindowError.unavailable }
            try profiles.register(store: store, ownerID: native.session.pageBackendOwnerID)
            return window
        } catch {
            if native.session.phase == .closed || native.session.phase == .stopped { retireWindow(window) }
            else { _ = native.session.requestClose() }
            throw error
        }
    }
    func owns(_ window: NSWindow, store: BrowserStore) -> Bool {
        guard !stopped, runtime.application.engineIsAlive, let entry = entries[window],
              entry.store === store, !entry.confirmedClosed,
              entry.runtime.session.phase == .open || entry.runtime.session.phase == .closing else { return false }
        return entry.runtime.session.surface.isAvailable
    }
    func canPresent(_ window: NSWindow, store: BrowserStore) -> Bool {
        owns(window, store: store) && entries[window]?.presentation?.host.isMounted == true
    }
    func hasConfirmedClose(_ window: NSWindow) -> Bool { entries[window]?.confirmedClosed == true }
    func retireWindow(_ window: NSWindow) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        profiles.retire(store: entry.store, ownerID: entry.runtime.session.pageBackendOwnerID)
        entry.observations.forEach(NotificationCenter.default.removeObserver); entry.observations.removeAll()
        entry.runtime.session.surface.shouldClose = nil
        entry.presentation?.unmount(); entry.presentation = nil
    }
    func shutdown() {
        guard !stopped else { return }; stopped = true
        extensionCatalog.stop()
        profiles.stop()
        for window in Array(entries.keys) { retireWindow(window) }
    }
}
#endif
