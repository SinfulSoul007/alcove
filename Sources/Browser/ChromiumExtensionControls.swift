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
    let locate:ChromiumExtensionCatalog.Locator,cacheCurrent:@MainActor()->Bool
    init(window:NSWindow,anchor:NSView,page:ArdiaCoreTab,nativeWindow:ArdiaCoreWindow,store:BrowserStore,
         locate:@escaping ChromiumExtensionCatalog.Locator,cacheCurrent:@escaping @MainActor()->Bool){
        windowID=ObjectIdentifier(window);self.window=window;self.anchor=anchor;self.page=page;self.nativeWindow=nativeWindow;self.store=store
        self.locate=locate;self.cacheCurrent=cacheCurrent
    }
}

@MainActor final class ChromiumExtensionControls:BrowserNativeExtensionControlling {
    private final class Registration {
        weak var anchor:NSView?,store:BrowserStore?
        init(anchor:NSView,store:BrowserStore){self.anchor=anchor;self.store=store}
    }
    private enum Request {case menu,popup(String,ContinuousClock.Instant)}
    private final class Entry {
        let source:ChromiumExtensionControlSource,request:Request
        var valid=true,reconciling=false
        var target:ChromiumExtensionControlSource.Target?
        var cancel:ChromiumExtensionCatalog.Cancel?,observation:(@MainActor()->Void)?
        var deadline:EngineExtensionPopupDeadline?,timer:Task<Void,Never>?
        var menu:NSMenu?,session:EngineExtensionViewSession<ChromiumExtensionPopup>?
        init(source:ChromiumExtensionControlSource,request:Request){self.source=source;self.request=request
            if case .popup(_,let started)=request{deadline=EngineExtensionPopupDeadline(startedAt:started)}
        }
    }
    private final class Slot {weak var session:EngineExtensionViewSession<ChromiumExtensionPopup>?}
    private weak var runtime:ChromiumApplicationRuntime?,windows:ChromiumPrimaryWindows?
    private var registrations:[ObjectIdentifier:Registration]=[:],entries:[ObjectIdentifier:Entry]=[:]
    private var queued:Set<UUID>=[]
    private var stopped=false
    init(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows){self.runtime=runtime;self.windows=windows}
    func register(anchor:NSView,store:BrowserStore){
        guard !stopped,store.pageEngine == .chromium,!store.isPrivate,store.acceptsNewRuntimeWork else{return}
        registrations=registrations.filter{$0.value.anchor != nil && $0.value.store != nil}
        if let old=self.anchor(for:store),old !== anchor {
            for entry in Array(entries.values) where entry.source.anchor === old{invalidate(entry)}
        }
        registrations[ObjectIdentifier(store)]=Registration(anchor:anchor,store:store)
    }
    private func anchor(for store:BrowserStore)->NSView? {
        guard let row=registrations[ObjectIdentifier(store)],row.store === store else{return nil};return row.anchor
    }
    func open(from anchor:NSView,store:BrowserStore){
        guard !stopped,!EngineNativeEvents.isDelivering,self.anchor(for:store) === anchor,
              let source=windows?.extensionControlSource(store:store,anchor:anchor) else{return}
        enqueue(source:source,request:.menu)
    }
    func receivePopup(_ payload:[String:Any],page:ArdiaCoreTab)->Bool {
        guard !stopped,runtime?.application.engineIsReady==true,queued.count<64,
              let id=payload["extensionId"] as? String,id.utf8.count==32,id.utf8.allSatisfy({(97...112).contains($0)}),
              let source=windows?.extensionPopupSource(page:page,anchorForStore:{[weak self] in self?.anchor(for:$0)}),source.cacheCurrent() else{return false}
        return enqueue(source:source,request:.popup(id,ContinuousClock.now))
    }
    @discardableResult private func enqueue(source:ChromiumExtensionControlSource,request:Request)->Bool {
        guard !stopped,queued.count<64,source.cacheCurrent(),!stopped,queued.count<64 else{return false}
        if let old=entries[source.windowID]{invalidate(old)}
        let entry=Entry(source:source,request:request),token=UUID()
        entries[source.windowID]=entry;queued.insert(token)
        EngineNativeEvents.scheduleAfterDelivery{[weak self,weak entry] in
            guard let self else{return};defer{self.queued.remove(token)}
            guard let entry else{return}
            guard self.cached(entry) else{self.invalidate(entry);return};self.begin(entry)
        }
        return true
    }
    private func cached(_ entry:Entry)->Bool {
        guard !stopped,entry.valid,entries[entry.source.windowID] === entry,runtime?.application.engineIsReady==true,
              let store=entry.source.store,let anchor=entry.source.anchor,store.nativeExtensionControls === self,
              self.anchor(for:store) === anchor,entry.source.cacheCurrent() else{return false}
        return !stopped && entry.valid && entries[entry.source.windowID] === entry && runtime?.application.engineIsReady==true &&
            store.nativeExtensionControls === self && self.anchor(for:store) === anchor
    }
    private func current(_ entry:Entry)->Bool {
        guard !EngineNativeEvents.isDelivering,cached(entry),entry.deadline?.allows() ?? true,
              let anchor=entry.source.anchor,let window=entry.source.window,anchor.window === window,
              window.isVisible,!window.isMiniaturized,window.attachedSheet==nil,!anchor.isHiddenOrHasHiddenAncestor,
              !anchor.visibleRect.intersection(anchor.bounds).isEmpty,cached(entry),let target=entry.target,
              target.isCurrent(),cached(entry),target.surface.isCurrent() else{return false}
        return cached(entry) && (entry.deadline?.allows() ?? true)
    }
    private func begin(_ entry:Entry){
        guard cached(entry),entry.deadline?.allows() ?? true,!EngineNativeEvents.isDelivering,
              let target=entry.source.locate(),cached(entry) else{invalidate(entry);return}
        entry.target=target
        guard current(entry) else{invalidate(entry);return}
        let observation=target.observe{[weak self,weak entry] in
            guard let self,let entry,!self.stopped,entry.valid,self.entries[entry.source.windowID] === entry,!entry.reconciling else{return};entry.reconciling=true
            EngineNativeEvents.scheduleAfterDelivery{[weak self,weak entry] in
                guard let self,let entry else{return};entry.reconciling=false
                if !self.current(entry){self.invalidate(entry)}
            }
        }
        guard current(entry) else{observation();invalidate(entry);return};entry.observation=observation
        if let expiry=entry.deadline?.expiresAt {
            entry.timer=Task{@MainActor [weak self,weak entry] in
                do{try await Task.sleep(until:expiry,clock:ContinuousClock())}catch{return}
                guard let self,let entry,entry.valid,self.entries[entry.source.windowID] === entry,entry.deadline?.allows()==false else{return}
                self.invalidate(entry)
            }
        }
        guard let page=entry.source.page,let windows,current(entry) else{invalidate(entry);return}
        let cancel=windows.loadExtensionCatalog(for:page){[weak self,weak entry] result in
            guard let self,let entry else{return}
            guard self.current(entry) else{self.invalidate(entry);return}
            entry.cancel=nil
            switch result {
            case .failure:
                if case .menu=entry.request{self.present(BrowserNativeExtensionMenu.unavailable(),entry:entry)}else{self.invalidate(entry)}
            case .success(let catalog):self.loaded(catalog,entry:entry)
            }
        }
        if cached(entry){entry.cancel=cancel}else{cancel()}
    }
    private func states(_ ids:[String],entry:Entry)->[String:EngineExtensionActionState]? {
        guard current(entry),let page=entry.source.page else{return nil}
        let values=page.actionStates(forExtensions:ids)
        guard current(entry),let result=try? EngineExtensionActionState.decode(values,extensionIDs:ids),current(entry) else{return nil}
        return result
    }
    private func loaded(_ catalog:EngineExtensionCatalog,entry:Entry){
        guard current(entry) else{invalidate(entry);return}
        let enabled=catalog.entries.filter{$0.enabled && !$0.blockedByPolicy}.map{$0.id}
        switch entry.request {
        case .menu:
            guard let states=states(enabled,entry:entry) else{if current(entry){present(BrowserNativeExtensionMenu.unavailable(),entry:entry)};return}
            let menu=BrowserNativeExtensionMenu.make(catalog:catalog,states:states,isCurrent:{[weak self,weak entry] in
                guard let self,let entry else{return false};return self.current(entry)
            },perform:{[weak self,weak entry] id in guard let self,let entry else{return};self.perform(id,entry:entry)})
            present(menu,entry:entry)
        case .popup(let id,_):
            guard enabled.contains(id),let state=states([id],entry:entry)?[id],state.enabled,let url=state.popupURL else{invalidate(entry);return}
            showPopup(id:id,url:url,entry:entry)
        }
    }
    private func foreground(_ entry:Entry)->Bool {
        guard current(entry),NSApp.isActive,entry.source.window?.isKeyWindow==true else{return false}
        return current(entry)
    }
    private func present(_ menu:NSMenu,entry:Entry){
        guard foreground(entry),let anchor=entry.source.anchor else{invalidate(entry);return}
        let point=NSPoint(x:anchor.bounds.minX,y:anchor.bounds.maxY)
        guard current(entry) else{return};entry.menu=menu
        menu.popUp(positioning:nil,at:point,in:anchor)
        entry.menu=nil
    }
    private func perform(_ id:String,entry:Entry){
        guard let state=states([id],entry:entry)?[id],state.enabled,foreground(entry),let page=entry.source.page else{invalidate(entry);return}
        let outcome=page.executeExtensionAction(id)
        guard current(entry) else{return}
        switch outcome {
        case "popup":
            guard let state=states([id],entry:entry)?[id],state.enabled,let url=state.popupURL else{invalidate(entry);return}
            showPopup(id:id,url:url,entry:entry)
        case "none":invalidate(entry)
        case "sidePanel":entry.source.store?.message="This extension’s side panel isn’t available yet.";invalidate(entry)
        default:entry.source.store?.message="The extension couldn’t open its action.";invalidate(entry)
        }
    }
    private func showPopup(id:String,url:String,entry:Entry){
        guard current(entry),EngineExtensionActionState.popupURL(url,extensionID:id)==url else{invalidate(entry);return}
        entry.session?.close()
        let slot=Slot()
        let session=EngineExtensionViewSession<ChromiumExtensionPopup>(isCurrent:{[weak self,weak entry] in
            guard let self,let entry else{return false};return self.current(entry)
        },observe:{[weak entry] changed in entry?.target?.observe(changed) ?? {}},create:{[weak self,weak entry,slot] in
            guard let self,let entry else{return nil}
            guard self.foreground(entry),let native=entry.source.nativeWindow,
                  let profile=entry.target?.surface.profile,let runtime=self.runtime,self.foreground(entry) else{self.invalidate(entry);return nil}
            guard let page=native.openExtensionView(url,profile:profile,kind:"popup") else{self.invalidate(entry);return nil}
            let resource=ChromiumExtensionPopup(page:page,profile:profile,runtime:runtime,extensionID:id,isCurrent:{[weak self,weak entry] in
                guard let self,let entry else{return false};return self.current(entry)
            },closed:{[weak self,weak entry,weak slot] in
                guard let session=slot?.session else{return};session.resourceClosed()
                if let self,let entry,entry.session === session{self.invalidate(entry)}
            })
            guard self.current(entry),resource.attach() else{resource.retire();return nil}
            return resource
        },show:{[weak self,weak entry] resource in
            guard let self,let entry,self.foreground(entry),let anchor=entry.source.anchor,resource.show(anchor:anchor),self.current(entry) else{return false}
            if entry.deadline != nil {guard entry.deadline?.markPresented()==true else{return false};entry.timer?.cancel();entry.timer=nil}
            return self.current(entry)
        },dismiss:{$0.dismiss()},retire:{$0.retire()},schedule:EngineNativeEvents.scheduleAfterDelivery)
        slot.session=session;entry.session=session;session.start()
    }
    private func invalidate(_ entry:Entry){
        guard entry.valid else{return};entry.valid=false
        if entries[entry.source.windowID] === entry{entries.removeValue(forKey:entry.source.windowID)}
        entry.session?.close()
        EngineNativeEvents.scheduleAfterDelivery{Self.cleanup(entry)}
    }
    private static func cleanup(_ entry:Entry){
        let cancel=entry.cancel,observation=entry.observation,menu=entry.menu
        entry.cancel=nil;entry.observation=nil;entry.menu=nil;entry.timer?.cancel();entry.timer=nil
        entry.session?.close();entry.session=nil;menu?.cancelTracking();cancel?();observation?()
    }
    func cancel(from anchor:NSView){
        registrations=registrations.filter{$0.value.anchor !== anchor && $0.value.anchor != nil && $0.value.store != nil}
        for entry in Array(entries.values) where entry.source.anchor === anchor{invalidate(entry)}
    }
    func retire(window:NSWindow){
        if let entry=entries[ObjectIdentifier(window)]{invalidate(entry)}
    }
    func stop(){guard !stopped else{return};stopped=true;registrations.removeAll();for entry in Array(entries.values){invalidate(entry)}}
    deinit {
        let entries=Array(entries.values)
        Task{@MainActor in EngineNativeEvents.scheduleAfterDelivery{for entry in entries{entry.valid=false;Self.cleanup(entry)}}}
    }
}
#endif
