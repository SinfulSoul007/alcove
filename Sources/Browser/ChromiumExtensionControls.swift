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
    private lazy var requests=BrowserNativeExtensionRequests(isReady:{[weak runtime] in runtime?.application.engineIsReady==true},isDelivering:{EngineNativeEvents.isDelivering},
        isProvider:{[weak self] store in store.nativeExtensionControls === self},
        source:{[weak self] store,anchor in self?.wrap(self?.windows?.extensionControlSource(store:store,anchor:anchor))},
        popupSource:{[weak self] page,anchor in guard let page=page as? ArdiaCoreTab else{return nil};return self?.wrap(self?.windows?.extensionPopupSource(page:page,anchorForStore:anchor))},
        managerSource:{[weak self] store,anchor in guard let window=anchor.window else{return nil};return self?.windows?.extensionManagerAction(from:window,store:store,profileID:store.activeProfileID)},
        schedule:EngineNativeEvents.scheduleAfterDelivery,startTimeout:{expiry,expired in
            let task=Task{@MainActor in do{try await Task.sleep(until:expiry,clock:ContinuousClock());expired()}catch{}}
            return{task.cancel()}
        })
    init(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows){self.runtime=runtime;self.windows=windows}
    func register(anchor:NSView,store:BrowserStore){requests.register(anchor:anchor,store:store)}
    func registerShortcut(anchor:NSView,store:BrowserStore){requests.registerShortcut(anchor:anchor,store:store)}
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
    func retire(window:NSWindow){requests.retire(window:window)}
    func stop(){requests.stop()}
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
                })
        },cacheCurrent:source.cacheCurrent)
    }
}
#endif
