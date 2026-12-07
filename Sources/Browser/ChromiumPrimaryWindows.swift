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
        var ordinaryTabs: ChromiumNativeTabAdoption?
        var observations: [NSObjectProtocol] = []
        var confirmedClosed = false
        var profilesRegistered = false
        var hostRegistered = false
        var retryAttachment: (@MainActor () throws -> Void)?
        var privateExtensionID: UUID?
        var privateExtensionTask: Task<Void,Never>?
        var privateExtensionLifetime: EngineExtensionManagementLifetime?
        var privateExtensionObservation: (@MainActor()->Void)?
        var privateExtensionCancellation: (@MainActor()->Void)?
        init(runtime: ChromiumWindowRuntime, store: BrowserStore, callbacks: BrowserPrimaryWindowCallbacks) {
            self.runtime = runtime; self.store = store; self.callbacks = callbacks
        }
    }
    let engine = BrowserPageEngine.chromium
    private let runtime: ChromiumApplicationRuntime
    private lazy var autofillPrompts = ChromiumAutofillPrompts(runtime:runtime,locate:{ [weak self] page in
        self?.permissionLocator(for:page)
    })
    private let profiles: BrowserProfileBindings
    private let profileRuntime: ChromiumProfileBindingsRuntime
    private struct Reserved {
        let runtime: ChromiumWindowRuntime
        let binding: EngineWindowBinding
        let prepareSource: @MainActor (any BrowserPageSource) throws -> Void
    }
    private let nativeProfileControls = ChromiumNativeProfileControls()
    private let detachedModeledTabs = NSHashTable<ArdiaCoreTab>(options: [.weakMemory, .objectPointerPersonality])
    private var reserved: [ObjectIdentifier: Reserved] = [:]
    private var entries: [NSWindow: Entry] = [:]
    private var quickWindows: [UUID: ChromiumQuickWindow] = [:]
    private var preparingQuickPages: Set<UUID> = []
    private var stopped = false
    private lazy var extensionCatalog=ChromiumExtensionCatalog(runtime:runtime,locate:{[weak self] page in
        self?.extensionCatalogLocator(for:page)
    })
    private lazy var extensionManagers=ChromiumExtensionManagers(runtime:runtime)
    private lazy var privateUBlock=ChromiumPrivateUBlockInstallation(runtime:runtime)
    private lazy var extensionControls=ChromiumExtensionControls(runtime:runtime,windows:self)
    private lazy var extensionSidePanels=ChromiumExtensionSidePanels(runtime:runtime,rootAnchor:{[weak self] store in
        self?.entries.values.first(where:{$0.store === store})?.presentation?.host.extensionShortcutAnchor
    },activeSource:{[weak self] store,anchor in
        self?.extensionControlSource(store:store,anchor:anchor)
    },load:{[weak self] target,gate,complete in
        guard let self else{complete(.failure(.unavailable));return{}}
        return self.loadExtensionCatalog(target:target,isCurrent:gate,complete:complete)
    })
    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        profileRuntime = ChromiumProfileBindingsRuntime(runtime: runtime)
        profiles = BrowserProfileBindings(runtime: profileRuntime)
    }
    func canPrepareQuickWindow(store:BrowserStore,profileID:UUID) -> Bool {
        !stopped && runtime.application.engineIsReady && store.pageEngine == .chromium &&
            store.metadataWriter === store && !store.isPrivate && store.acceptsNewRuntimeWork &&
            !store.awaitingInitialMetadata && store.savingEnabled && store.vault != nil &&
            !store.profileUnavailable(profileID)
    }

    func prepareQuickWindow(windowOwner:BrowserWindowOwner,pageID:UUID,profileID:UUID) async throws -> ChromiumQuickWindow {
        try Task.checkCancellation()
        let writer = windowOwner.store
        guard !EngineNativeEvents.isDelivering,canPrepareQuickWindow(store:writer,profileID:profileID),
              quickWindows[pageID] == nil,preparingQuickPages.insert(pageID).inserted else {
            throw BrowserPrimaryWindowError.unavailable
        }
        defer { preparingQuickPages.remove(pageID) }

        // The provider owns this writer lease through native retirement. The
        // empty physical owner exists before its compact profile is published.
        let leaseID = try windowOwner.acquireAuxiliary()
        let native: ChromiumWindowRuntime
        do {
            native = try runtime.createStartupWindow(isPrivate:false,contentRect:NSRect(x:0,y:0,width:760,height:600))
        } catch {
            windowOwner.release(leaseID)
            throw error
        }
        let ownerID = native.session.pageBackendOwnerID
        let binding = EngineWindowBinding(profileID:profileID,key:EngineProfileKey(storageID:profileID,isPrivate:false))
        let source: ChromiumStoredPages
        do {
            try profiles.retainNormalCompact(writer:writer,windowOwner:windowOwner,leaseID:leaseID,ownerID:ownerID,profileID:profileID)
            try await profileRuntime.bind(binding,ownerID:ownerID)
            try Task.checkCancellation()
            guard canPrepareQuickWindow(store:writer,profileID:profileID),native.session.phase == .open,
                  profiles.isCurrentNormalCompact(writer:writer,windowOwner:windowOwner,leaseID:leaseID,ownerID:ownerID,profileID:profileID),
                  let family = try profileRuntime.source(ownerID:ownerID,modelID:ObjectIdentifier(writer),isPrivate:false) as? ChromiumStoredPages else {
                throw BrowserPrimaryWindowError.unavailable
            }
            source = family
        } catch {
            retireUnpreparedCompact(native,windowOwner:windowOwner,leaseID:leaseID)
            throw error
        }

        let compact = ChromiumQuickWindow(runtime:native,source:source,profileID:profileID,pageID:pageID,
            profileIsPresentable:{ [weak self,weak windowOwner] in
                guard let self,let windowOwner else { return false }
                return !self.stopped && self.quickWindows[pageID]?.ownerID == ownerID &&
                    self.profiles.isPresentableNormalCompact(writer:windowOwner.store,windowOwner:windowOwner,
                        leaseID:leaseID,ownerID:ownerID,profileID:profileID)
            },profileIsCurrent:{ [weak self,weak windowOwner] in
                guard let self,let windowOwner else { return false }
                return !self.stopped && self.quickWindows[pageID]?.ownerID == ownerID &&
                    self.profiles.isCurrentNormalCompact(writer:windowOwner.store,windowOwner:windowOwner,
                        leaseID:leaseID,ownerID:ownerID,profileID:profileID)
            },didRetire:{ [weak self,adapter=profileRuntime,binder=profiles] compact in
                if self?.quickWindows[pageID] === compact { self?.quickWindows.removeValue(forKey:pageID) }
                adapter.releaseSource(ownerID:ownerID)
                binder.retireNormalCompact(ownerID:ownerID)
                windowOwner.release(leaseID)
            })
        quickWindows[pageID] = compact
        do {
            try compact.prepare()
            return compact
        } catch {
            compact.abandon()
            throw error
        }
    }

    private func retireUnpreparedCompact(_ native:ChromiumWindowRuntime,windowOwner:BrowserWindowOwner,leaseID:UUID) {
        let adapter = profileRuntime, binder = profiles, session = native.session
        let ownerID = session.pageBackendOwnerID
        EngineNativeEvents.scheduleAfterDelivery {
            var observation: UUID?
            @MainActor func finishRetirement() {
                guard let token = observation,
                      session.phase == .stopped || (session.phase == .closed && session.surface.isClosed) else { return }
                observation = nil
                session.removeObserver(token)
                adapter.releaseSource(ownerID:ownerID)
                binder.retireNormalCompact(ownerID:ownerID)
                windowOwner.release(leaseID)
            }
            observation = session.observe {
                EngineNativeEvents.scheduleAfterDelivery { finishRetirement() }
            }
            if session.phase == .open { _ = session.requestClose() }
            finishRetirement()
        }
    }

    func reserveNativeWindow(_ native: ChromiumWindowRuntime, binding: EngineWindowBinding, store: BrowserStore,
                             prepareSource: @escaping @MainActor (any BrowserPageSource) throws -> Void) throws {
        guard !stopped, !EngineNativeEvents.isDelivering, native.session.phase == .open,
              native.session.isPrivate == store.isPrivate else { throw BrowserPrimaryWindowError.unavailable }
        if let previous = entries[native.window], !previous.hostRegistered { retireWindow(native.window) }
        guard !stopped, !EngineNativeEvents.isDelivering, native.session.phase == .open,
              native.session.isPrivate == store.isPrivate, reserved[ObjectIdentifier(store)] == nil,
              entries[native.window] == nil else { throw BrowserPrimaryWindowError.unavailable }
        try profileRuntime.registerNativeBinding(binding, ownerID: native.session.pageBackendOwnerID)
        reserved[ObjectIdentifier(store)] = Reserved(runtime: native, binding: binding, prepareSource: prepareSource)
    }
    func discardNativeReservation(store: BrowserStore) {
        if let value = reserved.removeValue(forKey: ObjectIdentifier(store)) {
            profileRuntime.releaseSource(ownerID: value.runtime.session.pageBackendOwnerID)
        }
    }
    func retainNativePrivateParent(_ hold: EngineProfileLease<ArdiaCoreProfile>) -> UUID? {
        profileRuntime.retainNativePrivateParent(hold)
    }
    func releasePendingPrivateParent(_ token: UUID) {
        profileRuntime.releasePendingPrivateParent(token)
        if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.profiles.refresh() } }
        else { profiles.refresh() }
    }
    func refreshNativeProfileAuthority() { profiles.refresh() }
    func retryNativeWindow(_ window: NSWindow, store: BrowserStore) throws {
        guard let entry = entries[window], entry.store === store, !entry.confirmedClosed,
              entry.runtime.session.phase == .open, !EngineNativeEvents.isDelivering else { throw BrowserPrimaryWindowError.unavailable }
        try entry.retryAttachment?()
        profiles.retry(ownerID: entry.runtime.session.pageBackendOwnerID)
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
    @discardableResult func loadExtensionCatalog(target:ChromiumExtensionCatalog.Requests.Target,isCurrent:@escaping @MainActor()->Bool,complete:@escaping ChromiumExtensionCatalog.Requests.Completion)->ChromiumExtensionCatalog.Cancel {
        extensionCatalog.load(target:target,isCurrent:isCurrent,complete:complete)
    }
    func manageExtensions(from window:NSWindow,store:BrowserStore,profileID:UUID)->Bool {
        extensionManagerAction(from:window,store:store,profileID:profileID)?.invoke()==true
    }
    func extensionManagerAction(from window:NSWindow,store:BrowserStore,profileID:UUID)->BrowserNativeExtensionManagerAction? {
        if store.isPrivate { return privateExtensionManagerAction(from:window,store:store,profileID:profileID) }
        guard !stopped,!EngineNativeEvents.isDelivering,!store.isPrivate,
              let entry=entries[window],entry.store === store,!entry.confirmedClosed,
              let nativeScope=entry.runtime.session.extensionManagementScope(profileID:profileID),
              let metadata=store.metadataWriter.profiles.first(where:{$0.id==profileID}),
              let lease=store.metadataWriter.metadataOwnership else{return nil}
        let writer=store.metadataWriter,owner=entry.runtime.session.pageBackendOwnerID
        // This predicate is intentionally callback-safe: no SDK, view or file
        // getters. A temporary loss is latched by the manager before deferring UI.
        let cached:@MainActor()->Bool = {[weak self,weak entry,weak store,weak writer,weak lease,weak window] in
            guard let self,let entry,let store,let writer,let lease,let window else{return false}
            return !self.stopped && self.runtime.application.isStorageAvailable(EngineProfileKey(storageID:profileID,isPrivate:false)) &&
                self.entries[window] === entry && !entry.confirmedClosed && entry.runtime.session.phase == .open && entry.store === store &&
                !store.isPrivate && store.acceptsNewRuntimeWork && writer.acceptsNewRuntimeWork && store.metadataWriter === writer &&
                writer.metadataOwnership === lease && writer.savingEnabled && !writer.awaitingInitialMetadata && !writer.profileInUse && writer.vault != nil &&
                store.savingEnabled && !store.awaitingInitialMetadata && !store.profileInUse && !store.profileUnavailable(profileID) &&
                BrowserNativeWindowHost.currentOwner(for:store)==owner && writer.profiles.contains(where:{$0.id==profileID && $0.name==metadata.name})
        }
        let current:@MainActor()->Bool = {[weak lease] in
            guard !EngineNativeEvents.isDelivering,cached(),let lease else{return false}
            do{try lease.validate()}catch{return false}
            guard nativeScope.isCurrent() else{return false};return cached()
        }
        guard current(),let scope=EngineExtensionCatalogScope(profile:nativeScope.profile,directory:nativeScope.directory,isCurrent:current) else{return nil}
        let observe:@MainActor(@escaping @MainActor()->Void)->(@MainActor()->Void) = {[weak store,weak writer,weak session=entry.runtime.session,weak application=runtime.application] changed in
            guard let store,let writer,let session,let application else{changed();return {}}
            let storeToken=store.observeProfileState(changed),writerToken=writer === store ? nil:writer.observeProfileState(changed)
            let sessionToken=session.observe(changed),applicationToken=application.observe(changed),operationToken=ProfileDataOperations.shared.observe(changed)
            return{[weak store,weak writer,weak session,weak application] in
                store?.removeProfileStateObserver(storeToken);if let writerToken{writer?.removeProfileStateObserver(writerToken)}
                session?.removeObserver(sessionToken);application?.removeObserver(applicationToken);ProfileDataOperations.shared.removeObserver(operationToken)
            }
        }
        let browseSource=store.pageSource,browseAttachment=store.pageSourceAttachmentID
        let browseURL:@MainActor(URL)->Bool = {[weak store,weak window,weak browseSource] url in
            guard let store,let window,let browseSource,current(),store.pageEngine == .chromium,!store.isPrivate,
                  store.pageSource === browseSource,store.pageSourceAttachmentID==browseAttachment,
                  store.pageSourceOwnerID==owner else{return false}
            do{if store.activeProfileID != profileID{try store.focusProfileSpace(profileID)}}catch{return false}
            guard current(),store.activeProfileID==profileID,store.nativeProfileBindingReady,store.nativeProfileAuthorityValid,
                  store.pageSource === browseSource,store.pageSourceAttachmentID==browseAttachment,store.pageSourceOwnerID==owner else{return false}
            guard let browseAttachment,
                  store.browseNativeExtensionURL(url,profileID:profileID,source:browseSource,
                    attachmentID:browseAttachment,ownerID:owner,isCurrent:current) else{return false}
            window.makeKeyAndOrderFront(nil);return true
        }
        return BrowserNativeExtensionManagerAction(isCurrent:current,perform:{[weak self,weak window] in
            guard let self,let window,current() else{return false}
            return self.extensionManagers.open(source:window,profileID:profileID,profileName:metadata.name,scope:scope,cachedCurrent:cached,
                browse:{browseURL($0.url)},openOptionsPage:browseURL,observe:observe)
        })
    }
    /// UI capability only: no SDK/profile or AppKit getters on this path.
    func privateExtensionHostAvailable(in store:BrowserStore)->Bool {
        guard !stopped,store.isPrivate,store.acceptsNewRuntimeWork,store.nativeProfileAuthorityValid,
              runtime.application.engineIsReady else{return false}
        return entries.values.contains { entry in
            entry.store === store && !entry.confirmedClosed && entry.runtime.session.phase == .open &&
                BrowserNativeWindowHost.currentOwner(for:store)==entry.runtime.session.pageBackendOwnerID
        }
    }
    /// Private installation is explicit work on this window's held transient
    /// parent. Normal account manager and popup authorities remain separate.
    private func privateExtensionManagerAction(from window:NSWindow,store:BrowserStore,profileID:UUID)->BrowserNativeExtensionManagerAction? {
        guard !stopped,!EngineNativeEvents.isDelivering,store.isPrivate,
              let entry=entries[window],entry.store === store,!entry.confirmedClosed,
              store.activeProfileID==profileID else{return nil}
        let owner=entry.runtime.session.pageBackendOwnerID,controls=extensionControls
        let cached:@MainActor()->Bool = {[weak self,weak entry,weak store,weak controls,weak window] in
            guard let self,let entry,let store,let controls,let window else{return false}
            return !self.stopped && self.entries[window] === entry && entry.store === store && !entry.confirmedClosed &&
                entry.runtime.session.phase == .open && self.runtime.application.engineIsReady &&
                store.isPrivate && store.activeProfileID==profileID && store.acceptsNewRuntimeWork &&
                store.nativeProfileAuthorityValid && store.nativeExtensionControls === controls &&
                BrowserNativeWindowHost.currentOwner(for:store)==owner
        }
        guard cached() else{return nil}
        return BrowserNativeExtensionManagerAction(isCurrent:cached,perform:{[weak self,weak entry,weak store,weak window] in
            guard let self,let entry,let store,let window,!EngineNativeEvents.isDelivering,cached(),
                  window.isVisible,!window.isMiniaturized,window.attachedSheet==nil else{return false}
            if entry.privateExtensionID != nil{return true}
            let id=UUID();entry.privateExtensionID=id
            var heldScope:EnginePrivateExtensionsScope<ArdiaCoreProfile>?
            var heldRevision:InstalledExtensionPackage?
            let lifetime=EngineExtensionManagementLifetime(cachedCurrent:{cached() && (heldScope?.isOwnerCurrent() ?? true)})
            entry.privateExtensionLifetime=lifetime
            let current:@MainActor()->Bool = {[weak entry] in
                guard let entry,entry.privateExtensionID==id else{return false}
                return lifetime.isCurrent({cached() && (heldScope?.isOwnerCurrent() ?? true)}) && entry.privateExtensionID==id
            }
            let observe:@MainActor(@escaping @MainActor()->Void)->(@MainActor()->Void) = {[weak store,weak session=entry.runtime.session,weak application=self.runtime.application] changed in
                guard let store,let session,let application else{changed();return {}}
                let a=store.observeProfileState(changed),b=session.observe(changed),c=application.observe(changed)
                return{[weak store,weak session,weak application] in
                    store?.removeProfileStateObserver(a);session?.removeObserver(b);application?.removeObserver(c)
                }
            }
            entry.privateExtensionObservation=observe{[weak self,weak entry] in
                lifetime.authorityChanged()
                guard let self,let entry,entry.privateExtensionID==id,!current() else{return}
                self.cancelPrivateExtensions(in:entry)
            }
            guard entry.privateExtensionID==id,current() else{self.cancelPrivateExtensions(in:entry);return false}
            store.message="Preparing uBlock Origin for this private window…"
            entry.privateExtensionTask=Task{@MainActor [weak self,weak entry,weak store,weak window] in
                guard let self,let entry,let store,let window else{return}
                guard current(),!Task.isCancelled else{
                    if entry.privateExtensionID==id{self.cancelPrivateExtensions(in:entry)}
                    return
                }
                do {
                    let namespace=try await self.profiles.preparePrivateExtensionsNamespace(ownerID:owner,profileID:profileID)
                    guard !Task.isCancelled,current(),
                          let scope=entry.runtime.session.privateExtensionsScope(profileID:profileID,namespace:namespace) else{
                        throw EngineExtensionCatalogFailure.cancelled
                    }
                    heldScope=scope
                    guard current(),scope.isCurrent() else{throw EngineExtensionCatalogFailure.cancelled}
                    let cancel=self.privateUBlock.install(from:window,scope:scope,cachedCurrent:current,observe:observe,published:{revision in
                        guard current(),heldRevision==nil else{return};heldRevision=revision
                    }){[weak self,weak entry,weak store] result in
                        EngineNativeEvents.scheduleAfterDelivery{
                            guard let self,let entry,let store,entry.privateExtensionID==id else{return}
                            var notify=current()
                            if case .success=result{
                                notify = notify && heldScope?.isCurrent()==true && current()
                                if notify,let heldRevision {
                                    do{try heldRevision.validatePublishedRevision()}catch{notify=false}
                                }else{notify=false}
                                notify = notify && current()
                            }
                            guard entry.privateExtensionID==id else{return}
                            self.cancelPrivateExtensions(in:entry)
                            guard notify,entry.privateExtensionID==nil,cached(),heldScope?.isOwnerCurrent()==true else{return}
                            switch result {
                            case .success:store.message="uBlock Origin is enabled for this private window group."
                            case .failure(.cancelled):store.message=nil
                            case .failure(.engine(let text)):store.message=text
                            case .failure(.busy):store.message="An extension installation is already running for this private window group."
                            case .failure(.timedOut):store.message="The browser couldn’t confirm private access in time. Try again in this private window."
                            case .failure:store.message="Couldn’t install uBlock Origin for this private window. Try again when its profile is ready."
                            }
                        }
                    }
                    if entry.privateExtensionID==id{entry.privateExtensionCancellation=cancel;entry.privateExtensionTask=nil}
                    else{cancel()}
                }catch{
                    guard entry.privateExtensionID==id else{return}
                    let notify=current();self.cancelPrivateExtensions(in:entry)
                    if notify,entry.privateExtensionID==nil,cached(){store.message=error is CancellationError ? nil:"Couldn’t prepare private extensions. Try again when this private window is ready."}
                }
            }
            return true
        })
    }
    /// Revocation is immediate even if native UI cleanup must leave a callback.
    private func cancelPrivateExtensions(in entry:Entry) {
        entry.privateExtensionID=nil;entry.privateExtensionLifetime?.invalidate();entry.privateExtensionLifetime=nil
        let task=entry.privateExtensionTask;entry.privateExtensionTask=nil;task?.cancel()
        let observation=entry.privateExtensionObservation;entry.privateExtensionObservation=nil;observation?()
        let cancellation=entry.privateExtensionCancellation;entry.privateExtensionCancellation=nil
        if let cancellation{EngineNativeEvents.scheduleAfterDelivery(cancellation)}
        let clearNotice:@MainActor()->Void = {[weak entry] in
            guard let entry,entry.privateExtensionID==nil,
                  entry.store.message=="Preparing uBlock Origin for this private window…" else{return}
            entry.store.message=nil
        }
        if EngineNativeEvents.isDelivering{EngineNativeEvents.scheduleAfterDelivery(clearNotice)}else{clearNotice()}
    }
    func receiveExtensionShortcut(_ payload:[String:Any],page:ArdiaCoreTab)->Bool {
        guard !stopped else{return false};return extensionControls.receiveShortcut(payload,page:page)
    }
    func receiveExtensionPopup(_ payload:[String:Any],page:ArdiaCoreTab)->Bool {
        guard !stopped else{return false};return extensionControls.receivePopup(payload,page:page)
    }
    func receiveExtensionSidePanel(_ payload:[String:Any],page:ArdiaCoreTab)->Bool {
        guard let request=EngineExtensionSidePanelRequest(payload),let source=extensionPopupSource(page:page,anchorForStore:{[weak self] store in
            self?.entries.values.first(where:{$0.store === store})?.presentation?.host.extensionShortcutAnchor
        }) else{return false}
        return requestExtensionSidePanel(source:source,extensionID:request.extensionID,open:request.open)
    }
    func requestExtensionSidePanel(source:ChromiumExtensionControlSource,extensionID:String,open:Bool?)->Bool {
        extensionSidePanels.request(source:source,extensionID:extensionID,open:open)
    }
    func extensionControlSource(store:BrowserStore,anchor:NSView)->ChromiumExtensionControlSource? {
        guard !EngineNativeEvents.isDelivering,let window=anchor.window,let entry=entries[window],entry.store === store,
              let tabID=store.focusedID,let source=store.pageSource as? ChromiumStoredPages,
              let page=source.cachedExtensionPage(tabID:tabID,ownerID:entry.runtime.session.pageBackendOwnerID) else{return nil}
        return controlSource(window:window,entry:entry,page:page,anchor:anchor)
    }
    /// This path is safe on the native callback stack: only registered model
    /// identities and Swift-owned window references are read, never SDK getters.
    func extensionPopupSource(page:ArdiaCoreTab,anchorForStore:@MainActor(BrowserStore)->NSView?)->ChromiumExtensionControlSource? {
        guard !stopped,runtime.application.engineIsReady else{return nil}
        for(window,entry) in entries {
            guard let tabID=entry.store.focusedID,let source=entry.store.pageSource as? ChromiumStoredPages,
                  source.cachedExtensionPage(tabID:tabID,ownerID:entry.runtime.session.pageBackendOwnerID) === page,
                  let anchor=anchorForStore(entry.store) else{continue}
            return controlSource(window:window,entry:entry,page:page,anchor:anchor)
        }
        return nil
    }
    private func controlSource(window:NSWindow,entry:Entry,page:ArdiaCoreTab,anchor:NSView)->ChromiumExtensionControlSource? {
        let store=entry.store
        guard !stopped,runtime.application.engineIsReady,!store.isPrivate,!entry.confirmedClosed,
              entry.runtime.session.phase == .open,let source=store.pageSource as? ChromiumStoredPages,
              let attachment=store.pageSourceAttachmentID,let tabID=store.focusedID,
              let ticket=source.permissionTicket(for:page,ownerID:entry.runtime.session.pageBackendOwnerID),ticket.binding.tabID==tabID,
              let locate=extensionCatalogLocator(for:page) else{return nil}
        let identity=BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:ticket.binding)
        guard let originalMount=NativePageHost.cachedPermissionLease(identity:identity,window:window) else{return nil}
        let current:@MainActor()->Bool = {[weak self,weak entry,weak source,weak store,weak page,weak window,weak anchor] in
            guard let self,let entry,let source,let store,let page,let window,anchor != nil,
                  !self.stopped,self.runtime.application.engineIsReady,self.entries[window] === entry,!entry.confirmedClosed,
                  entry.runtime.session.phase == .open,entry.store === store,!store.isPrivate,store.acceptsNewRuntimeWork,
                  store.focusedID==tabID,store.pageSource === source,store.pageSourceAttachmentID==attachment,
                  source.permissionTicketIsCurrent(ticket,page:page),originalMount.isCurrent() else{return false}
            return !self.stopped && self.runtime.application.engineIsReady && self.entries[window] === entry &&
                !entry.confirmedClosed && store.focusedID==tabID && store.pageSource === source && store.pageSourceAttachmentID==attachment && originalMount.isCurrent()
        }
        guard current() else{return nil}
        let writer=store.metadataWriter,lease=writer.metadataOwnership,profileID=ticket.binding.context.profileID
        let hadLease=lease != nil
        let displayCurrent:@MainActor()->Bool = {[weak self,weak entry,weak source,weak store,weak writer,weak lease,weak window] in
            guard let self,let entry,let source,let store,let writer,let window,
                  !self.stopped,self.runtime.application.engineIsReady,self.entries[window] === entry,!entry.confirmedClosed,
                  entry.runtime.session.phase == .open,entry.store === store,!store.isPrivate,store.acceptsNewRuntimeWork,
                  store.activeProfileID==profileID,store.pageSource === source,store.pageSourceAttachmentID==attachment,
                  store.nativeProfileAuthorityValid,store.nativeProfileBindingReady,writer.acceptsNewRuntimeWork,
                  writer.savingEnabled,!writer.awaitingInitialMetadata,!writer.profileInUse,
                  store.metadataWriter === writer,(!hadLease || lease != nil),writer.metadataOwnership === lease,
                  !store.profileUnavailable(profileID),BrowserNativeWindowHost.currentOwner(for:store)==entry.runtime.session.pageBackendOwnerID else{return false}
            return true
        }
        return ChromiumExtensionControlSource(window:window,anchor:anchor,page:page,nativeWindow:entry.runtime.session.surface.owner,
                                             store:store,locate:locate,cacheCurrent:current,captureMount:{[weak page,weak window,weak source] in
            guard !EngineNativeEvents.isDelivering,current(),let page,let window,let source else{return nil}
            let view=page.view
            guard current(),let mount=NativePageHost.permissionLease(view,identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:ticket.binding),window:window),current() else{return nil}
            return mount
        },displayCacheCurrent:displayCurrent)
    }
    private func pageConsentLocator(for page:ArdiaCoreTab,normalProfile:ArdiaCoreProfile?) -> ChromiumPermissionRequests.Locator? {
        guard !stopped, runtime.application.engineIsReady else { return nil }
        let profileScope = normalProfile.map { EngineExtensionConsentProfileScope(expected:$0) }
        for (window,entry) in entries {
            guard normalProfile == nil || !entry.store.isPrivate,
                  !entry.confirmedClosed, let source = entry.store.pageSource as? ChromiumStoredPages,
                  let attachment = entry.store.pageSourceAttachmentID,
                  let ticket = source.permissionTicket(for:page,ownerID:entry.runtime.session.pageBackendOwnerID) else { continue }
            let identity = BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:ticket.binding)
            guard let originalMount = NativePageHost.cachedPermissionLease(identity:identity,window:window) else { continue }
            let writerID = ObjectIdentifier(entry.store.metadataWriter)
            return { [weak self,weak entry,weak source,weak page,weak window] in
                guard let self,let entry,let source,let page,let window,
                      !EngineNativeEvents.isDelivering, self.entries[window] === entry, originalMount.isCurrent(),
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
                        (profileScope == nil || store.metadataWriter.profiles.first(where:{$0.id == ticket.binding.context.profileID})?.name == profileName) && originalMount.isCurrent() && !self.stopped &&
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
        let supplied = reserved.removeValue(forKey: ObjectIdentifier(store))
        let native = try supplied?.runtime ?? runtime.createStartupWindow(isPrivate: store.isPrivate,
            contentRect: NSRect(x: 0, y: 0, width: compact ? 760 : 1260, height: compact ? 600 : 820))
        let window = native.window, entry = Entry(runtime: native, store: store, callbacks: callbacks)
        entries[window] = entry
        native.session.surface.autofillPromptReceived = { [weak self,weak owner = native.session.surface.owner] payload,page in
            guard let owner else{return}
            self?.autofillPrompts.receive(payload,tab:page,window:owner)
        }
        store.nativeExtensionControls=extensionControls
        native.session.surface.shouldClose = { [weak self, weak entry] window in
            guard let self, let entry, self.entries[window] === entry, !entry.confirmedClosed else { return false }
            return entry.callbacks.shouldClose(window)
        }
        let events: [(Notification.Name, BrowserPrimaryWindowEvent)] = [
            (NSWindow.didBecomeKeyNotification, .becameKey), (NSWindow.didResignKeyNotification, .resignedKey),
            (NSWindow.didMoveNotification, .moved), (NSWindow.didResizeNotification, .resized),
            (NSWindow.willCloseNotification, .closed)]
        for (name, event) in events {
            entry.observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak entry] _ in
                MainActor.assumeIsolated {
                    guard let entry else { return }
                    if name == NSWindow.willCloseNotification { entry.confirmedClosed = true }
                    entry.callbacks.changed(entry.runtime.window, event)
                    if name == NSWindow.willCloseNotification, !entry.hostRegistered {
                        EngineNativeEvents.scheduleAfterDelivery { [weak self, weak entry] in
                            guard let self, let entry, self.entries[window] === entry else { return }
                            self.retireWindow(window)
                        }
                    }
                }
            })
        }
        do {
            native.session.surface.developerToolsChanged = {[weak store] page in
                (store?.pageSource as? ChromiumStoredPages)?.developerToolsChanged(for:page)
            }
            try callbacks.register(window)
            entry.hostRegistered = true
            if supplied == nil, !compact {
                entry.ordinaryTabs = ChromiumNativeTabAdoption(store: store, native: native, ownsWindow: { [weak self, weak entry] in
                    guard let self, let entry else { return false }
                    return !self.stopped && self.entries[window] === entry && !entry.confirmedClosed &&
                        self.runtime.application.engineIsReady && entry.presentation?.host.isMounted == true
                }, controlsPending: { [weak self] in
                    self?.nativeProfileControls.isPending(ownerID: native.session.pageBackendOwnerID) == true
                }, detachedFromOtherOwner: { [weak self] page in
                    self?.detachedModeledTabs.contains(page) == true
                })
            }
            native.session.surface.nativeTabChanged = { [weak self, weak entry] change in
                guard let self, let entry, self.entries[window] === entry, !entry.confirmedClosed else { return }
                // A native move can retire the old window's binding before the
                // destination receives its insert. Keep only the weak identity.
                if case .removed(let page) = change,
                   (entry.store.pageSource as? ChromiumStoredPages)?.knownTabID(for: page) != nil {
                    self.detachedModeledTabs.add(page)
                }
                entry.ordinaryTabs?.receive(change)
            }
            entry.retryAttachment = { [weak self, weak entry] in
                guard let self, let entry, self.entries[window] === entry else { throw BrowserPrimaryWindowError.unavailable }
                if entry.presentation == nil { entry.presentation = try ChromiumWindowPresentation(runtime: native, store: store, updates: updates) }
                guard self.owns(window, store: store), entry.presentation?.host.isMounted == true else { throw BrowserPrimaryWindowError.unavailable }
                if let anchor = entry.presentation?.host.extensionShortcutAnchor { self.extensionControls.registerShortcut(anchor: anchor, store: store) }
                if !entry.profilesRegistered {
                    try self.profiles.register(store: store, ownerID: native.session.pageBackendOwnerID,
                        nativePrivateBinding: supplied?.binding.key.isPrivate == true ? supplied?.binding : nil,
                        prepareSource: supplied?.prepareSource)
                    entry.profilesRegistered = true
                }
                if store.chromiumDownloads == nil {
                    store.chromiumDownloads = ChromiumDownloads(runtime: self.runtime, session: native.session, store: store,
                        privateNamespace: { [weak profiles = self.profiles] owner, profile in profiles?.privateDownloadsNamespace(ownerID: owner, profileID: profile) })
                }
            }
            try entry.retryAttachment?()
            return window
        } catch {
            if !entry.hostRegistered { native.session.surface.shouldClose = nil }
            if native.session.phase == .closed || native.session.phase == .stopped { retireWindow(window) }
            else if supplied == nil { _ = native.session.requestClose() }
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
    func requestProfileControl(_ control: ChromiumProfileControl, from panel: BrowserPanel, sheet: NSWindow,
                               window: NSWindow, store: BrowserStore, host: AppDelegate) -> Bool {
        guard !stopped, let entry = entries[window], entry.store === store, !entry.confirmedClosed,
              entry.presentation?.host.isMounted == true else { return false }
        return nativeProfileControls.open(control, from: panel, sheet: sheet, window: window, store: store,
                                          host: host, runtime: runtime, native: entry.runtime,
                                          completed: { [weak entry] in entry?.ordinaryTabs?.resume() }) { [weak self, weak entry, weak window] in
            guard let self, let entry, let window else { return false }
            return !self.stopped && self.entries[window] === entry && !entry.confirmedClosed &&
                entry.presentation?.host.isMounted == true
        }
    }
    func hasConfirmedClose(_ window: NSWindow) -> Bool { entries[window]?.confirmedClosed == true }
    func retireWindow(_ window: NSWindow) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        entry.runtime.session.surface.nativeTabChanged = nil
        entry.ordinaryTabs?.stop()
        entry.store.chromiumDownloads?.stop();entry.store.chromiumDownloads=nil
        if entry.store.nativeExtensionControls === extensionControls{entry.store.nativeExtensionControls=nil}
        extensionSidePanels.retire(window:window)
        extensionControls.retire(window:window)
        extensionManagers.retire(window:window)
        cancelPrivateExtensions(in:entry)
        privateUBlock.retire(window:window)
        profiles.retire(store: entry.store, ownerID: entry.runtime.session.pageBackendOwnerID)
        if !entry.profilesRegistered {
            let adapter = profileRuntime, ownerID = entry.runtime.session.pageBackendOwnerID
            if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery { adapter.releaseSource(ownerID: ownerID) } }
            else { adapter.releaseSource(ownerID: ownerID) }
        }
        entry.observations.forEach(NotificationCenter.default.removeObserver); entry.observations.removeAll()
        entry.runtime.session.surface.shouldClose = nil
        entry.retryAttachment = nil
        entry.runtime.session.surface.developerToolsChanged=nil
        entry.runtime.session.surface.autofillPromptReceived=nil
        entry.presentation?.unmount(); entry.presentation = nil
    }
    func shutdown() {
        guard !stopped else { return }; stopped = true
        autofillPrompts.stop()
        extensionSidePanels.stop()
        extensionControls.stop()
        extensionManagers.stop()
        privateUBlock.stop()
        extensionCatalog.stop()
        for compact in Array(quickWindows.values) { compact.engineStopping() }
        profiles.stop()
        reserved.removeAll()
        for window in Array(entries.keys) { retireWindow(window) }
    }
}
#endif
