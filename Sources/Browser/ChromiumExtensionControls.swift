#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Captured from registered cached page/window identities. Native getters are
/// confined to the locator and never run on the synchronous popup callback stack.
@MainActor final class ChromiumExtensionControlSource {
    typealias Target=ChromiumExtensionCatalog.Requests.Target
    let windowID:ObjectIdentifier
    weak var window:NSWindow?,anchor:NSView?,page:ArdiaCoreTab?,nativeWindow:ArdiaCoreWindow?,store:BrowserStore?
    let locate:ChromiumExtensionCatalog.Locator,cacheCurrent:@MainActor()->Bool,displayCacheCurrent:@MainActor()->Bool
    let captureMount:@MainActor()->NativePageHost.PermissionLease?
    init(window:NSWindow,anchor:NSView,page:ArdiaCoreTab,nativeWindow:ArdiaCoreWindow,store:BrowserStore,
         locate:@escaping ChromiumExtensionCatalog.Locator,cacheCurrent:@escaping @MainActor()->Bool,captureMount:@escaping @MainActor()->NativePageHost.PermissionLease?,displayCacheCurrent:(@MainActor()->Bool)?=nil){
        windowID=ObjectIdentifier(window);self.window=window;self.anchor=anchor;self.page=page;self.nativeWindow=nativeWindow;self.store=store
        self.locate=locate;self.cacheCurrent=cacheCurrent;self.captureMount=captureMount;self.displayCacheCurrent=displayCacheCurrent ?? cacheCurrent
    }
}

@MainActor final class ChromiumExtensionControls:BrowserNativeExtensionControlling {
    private weak var runtime:ChromiumApplicationRuntime?,windows:ChromiumPrimaryWindows?
    private let storeInstaller: ChromiumExtensionInstallation
    private var listingReviews: [ObjectIdentifier: UUID] = [:]
    private lazy var requests=BrowserNativeExtensionRequests(isReady:{[weak runtime] in runtime?.application.engineIsReady==true},isDelivering:{EngineNativeEvents.isDelivering},
        isProvider:{[weak self] store in store.nativeExtensionControls === self},
        source:{[weak self] store,anchor in self?.wrap(self?.windows?.extensionControlSource(store:store,anchor:anchor))},
        popupSource:{[weak self] page,anchor in guard let page=page as? ArdiaCoreTab else{return nil};return self?.wrap(self?.windows?.extensionPopupSource(page:page,anchorForStore:anchor))},
        managerSource:{[weak self] store,anchor in guard let window=anchor.window else{return nil};return self?.windows?.extensionManagerAction(from:window,store:store,profileID:store.activeProfileID)},
        schedule:EngineNativeEvents.scheduleAfterDelivery,startTimeout:{expiry,expired in
            let task=Task{@MainActor in do{try await Task.sleep(until:expiry,clock:ContinuousClock());expired()}catch{}}
            return{task.cancel()}
        })
    init(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows){
        self.runtime=runtime;self.windows=windows
        storeInstaller = ChromiumExtensionInstallation(runtime: runtime)
    }
    func register(anchor:NSView,store:BrowserStore){requests.register(anchor:anchor,store:store)}
    func registerShortcut(anchor:NSView,store:BrowserStore){requests.registerShortcut(anchor:anchor,store:store)}
    func reviewListing(_ listing: ExtensionStoreLocation, store: BrowserStore) -> Bool {
        requests.reviewListing(listing, store: store)
    }
    func open(from anchor:NSView,store:BrowserStore){
        if store.isPrivate {
            guard !EngineNativeEvents.isDelivering,store.nativeExtensionControls === self,
                  let window=anchor.window,!anchor.isHiddenOrHasHiddenAncestor,
                  !anchor.visibleRect.intersection(anchor.bounds).isEmpty else{return}
            if !manage(from:window,store:store,profileID:store.activeProfileID){store.message="Private extensions aren’t available for this window right now."}
            return
        }
        requests.open(from:anchor,store:store)
    }
    func canManagePrivateExtensions(in store:BrowserStore)->Bool{store.nativeExtensionControls === self && windows?.privateExtensionHostAvailable(in:store)==true}
    func manage(from window:NSWindow,store:BrowserStore,profileID:UUID)->Bool{windows?.manageExtensions(from:window,store:store,profileID:profileID)==true}
    func cancel(from anchor:NSView){requests.cancel(from:anchor)}
    func retire(window:NSWindow){
        listingReviews.removeValue(forKey: ObjectIdentifier(window))
        requests.retire(window:window);storeInstaller.retire(window:window)
    }
    func stop(){listingReviews.removeAll();requests.stop();storeInstaller.stop()}
    func receivePopup(_ payload:[String:Any],page:ArdiaCoreTab)->Bool{requests.receivePopup(payload,page:page)}
    func receiveShortcut(_ payload:[String:Any],page:ArdiaCoreTab)->Bool{requests.receiveShortcut(payload,page:page)}
    private func wrap(_ source:ChromiumExtensionControlSource?)->BrowserNativeExtensionSource? {
        guard let source,let window=source.window,let anchor=source.anchor,let store=source.store else{return nil}
        return BrowserNativeExtensionSource(window:window,anchor:anchor,store:store,locate:{[weak self] in
            guard let self,let mount=source.captureMount(),let target=source.locate(),mount.isCurrent() else{return nil}
            return BrowserNativeExtensionAuthority(isCurrent:{target.isCurrent() && target.surface.isCurrent()},cacheCurrent:mount.isCurrent,observe:target.observe,
                catalog:{[weak self] gate,complete in guard let windows=self?.windows else{return {}};return windows.loadExtensionCatalog(target:target,isCurrent:gate,complete:complete)},
                states:{[weak page=source.page] ids,gate in
                    guard gate(),let page else{return nil};let values=page.actionStates(forExtensions:ids)
                    guard gate(),let result=try? EngineExtensionActionState.decode(values,extensionIDs:ids),gate() else{return nil};return result
                },execute:{[weak page=source.page] id,gate in guard let page,gate() else{return nil};return page.executeExtensionAction(id)},
                create:{[weak self,weak native=source.nativeWindow] id,url,handoff,lifetime,closed in
                    guard let self,let runtime=self.runtime,let native,handoff(),let page=native.openExtensionView(url,profile:target.surface.profile,kind:"popup") else{return nil}
                    let resource=ChromiumExtensionPopup(page:page,profile:target.surface.profile,runtime:runtime,extensionID:id,isCurrent:lifetime,closed:closed)
                    guard lifetime(),resource.attach() else{resource.retire();return nil}
                    return BrowserNativeExtensionHostedView(show:{resource.show(anchor:$0,canPresent:handoff)},dismiss:{resource.dismiss()},retire:{resource.retire()})
                },sidePanel:{[weak self] id,open in
                    guard target.isCurrent(),mount.isCurrent(),source.cacheCurrent() else{return false}
                    return self?.windows?.requestExtensionSidePanel(source:source,extensionID:id,open:open)==true
                },listingReview:{ [weak self] catalog in
                    self?.listingReview(source: source, target: target, catalog: catalog)
                }, installedListingIsCurrent: { [weak self] expected in
                    guard let self, let store = source.store, let page = source.page, !EngineNativeEvents.isDelivering,
                          !target.isPrivate, !store.isPrivate, store.nativeExtensionControls === self,
                          source.displayCacheCurrent(), store.chromiumMarketplaceListing == expected,
                          let visible = URL(string: page.url), ExtensionMarketplace.listing(at: visible) == expected,
                          !page.loading else { return false }
                    return source.cacheCurrent() && source.displayCacheCurrent() && mount.isCurrent()
                })
        },cacheCurrent:source.cacheCurrent)
    }

    private func listingReview(source: ChromiumExtensionControlSource, target: ChromiumExtensionCatalog.Requests.Target,
                               catalog: EngineExtensionCatalog) -> BrowserNativeExtensionAuthority.Review? {
        guard !EngineNativeEvents.isDelivering, !target.isPrivate,
              let window = source.window, let store = source.store, !store.isPrivate,
              let page = source.page, !page.loading, let visible = URL(string: page.url),
              ExtensionMarketplace.listing(at: visible) != nil,
              let committed = store.focusedCommittedAddress(in: window),
              let listing = EngineExtensionStoreListing.reviewable(committed: committed, visible: visible,
                  loading: page.loading, isPrivate: store.isPrivate, catalog: catalog) else { return nil }
        let profile = store.activeProfileID, selection = store.tabSelectionGeneration
        guard let name = store.metadataWriter.profiles.first(where: { $0.id == profile })?.name else { return nil }
        let cached: @MainActor () -> Bool = { [weak self, weak store] in
            guard let self, let store, store.nativeExtensionControls === self,
                  !store.isPrivate, store.tabSelectionGeneration == selection, store.activeProfileID == profile,
                  store.metadataWriter.profiles.first(where: { $0.id == profile })?.name == name else { return false }
            return source.cacheCurrent() && source.displayCacheCurrent()
        }
        let current: @MainActor () -> Bool = { [weak page, weak window, weak store] in
            guard !EngineNativeEvents.isDelivering, cached(), let page, let window, let store,
                  target.isCurrent(), target.surface.isCurrent(),
                  let url = store.focusedCommittedAddress(in: window), ExtensionMarketplace.listing(at: url) == listing,
                  let visible = URL(string: page.url), ExtensionMarketplace.listing(at: visible) == listing,
                  !page.loading else { return false }
            return cached()
        }
        guard current() else { return nil }
        let action: @MainActor () -> Void = { [weak self, weak store, weak window] in
            guard let self, let store, let window, current(), window.isKeyWindow, window.attachedSheet == nil else { return }
            let owner = source.windowID, review = UUID()
            guard self.listingReviews[owner] == nil else { return }
            self.listingReviews[owner] = review
            let progress = "Checking the Chrome Web Store package…"
            store.message = progress
            self.storeInstaller.reviewStoreListing(listing, window: window, profileName: name, target: target,
                cachedCurrent: cached, isCurrent: current) { [weak self, weak store] result in
                guard let self, self.listingReviews[owner] == review else { return }
                self.listingReviews.removeValue(forKey: owner)
                guard let store else { return }
                guard cached() else {
                    if store.message == progress { store.message = nil }
                    return
                }
                switch result {
                case .success(let id):
                    guard current() else {
                        if store.message == progress { store.message = nil }
                        return
                    }
                    guard id == listing.id, let windows = self.windows else {
                        store.message = NativeExtensionInstallStatus.unconfirmed.message
                        return
                    }
                    let checking = "Confirming the extension in this profile…"
                    self.listingReviews[owner] = review
                    store.message = checking
                    // The same bounded catalog request used by the toolbar keeps
                    // its original tab, document, window and profile authority.
                    windows.loadExtensionCatalog(target: target, isCurrent: { [weak self] in
                        self?.listingReviews[owner] == review && current()
                    }) { [weak self, weak store] result in
                        guard let self, self.listingReviews[owner] == review else { return }
                        self.listingReviews.removeValue(forKey: owner)
                        guard let store, store.message == checking else { return }
                        guard current() else { store.message = nil; return }
                        store.message = NativeExtensionInstallStatus(id: id, catalog: try? result.get()).message
                    }
                case .failure(.cancelled): if store.message == progress { store.message = nil }
                case .failure(.busy): store.message = "An extension request is already in progress."
                case .failure(.timedOut): store.message = "Check Manage Extensions to see whether installation finished."
                case .failure(.engine(let text)): store.message = text
                case .failure: store.message = "Couldn’t install this extension. Try again or check Manage Extensions."
                }
            }
        }
        return (listing, action)
    }
}
#endif
