#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// One normal-window panel. The originating page authorizes initial admission;
/// subsequent active pages use Chromium's effective per-tab side-panel options.
@MainActor final class ChromiumExtensionSidePanels {
    @MainActor private final class Entry {
        let source:ChromiumExtensionControlSource,target:ChromiumExtensionCatalog.Requests.Target
        let extensionID:String,requestID:UUID
        weak var model:BrowserNativeExtensionSidePanelModel?
        var session:EngineExtensionSidePanelSession<BrowserNativeExtensionSidePanelResource>?
        weak var resource:BrowserNativeExtensionSidePanelResource?
        var url:String?,shown=false,refreshScheduled=false
        init(source:ChromiumExtensionControlSource,target:ChromiumExtensionCatalog.Requests.Target,extensionID:String,requestID:UUID,model:BrowserNativeExtensionSidePanelModel){self.source=source;self.target=target;self.extensionID=extensionID;self.requestID=requestID;self.model=model}
    }
    private weak var runtime:ChromiumApplicationRuntime?
    private let activeSource:EngineExtensionSidePanelSourceResolver<BrowserStore,NSView,ChromiumExtensionControlSource>
    private let load:@MainActor(ChromiumExtensionCatalog.Requests.Target,@escaping @MainActor()->Bool,@escaping ChromiumExtensionCatalog.Requests.Completion)->ChromiumExtensionCatalog.Cancel
    private var entries:[ObjectIdentifier:Entry]=[:],latest:[ObjectIdentifier:UUID]=[:]
    private var stopped=false
    init(runtime:ChromiumApplicationRuntime,rootAnchor:@escaping @MainActor(BrowserStore)->NSView?,activeSource:@escaping @MainActor(BrowserStore,NSView)->ChromiumExtensionControlSource?,load:@escaping @MainActor(ChromiumExtensionCatalog.Requests.Target,@escaping @MainActor()->Bool,@escaping ChromiumExtensionCatalog.Requests.Completion)->ChromiumExtensionCatalog.Cancel){self.runtime=runtime;self.activeSource=EngineExtensionSidePanelSourceResolver(rootAnchor:rootAnchor,locate:activeSource);self.load=load}
    /// Safe on engine delivery: capture only Swift-owned identities and defer
    /// every native getter, resource creation and presentation operation.
    @discardableResult func request(source:ChromiumExtensionControlSource,extensionID:String,open:Bool?)->Bool {
        guard !stopped,runtime?.application.engineIsReady==true,source.cacheCurrent(),
              extensionID.utf8.count==32,extensionID.utf8.allSatisfy({(97...112).contains($0)}) else{return false}
        let token=UUID();latest[source.windowID]=token
        EngineNativeEvents.scheduleAfterDelivery{[weak self] in self?.dispatch(source:source,id:extensionID,open:open,token:token)}
        return true
    }
    private func dispatch(source:ChromiumExtensionControlSource,id:String,open:Bool?,token:UUID){
        guard !stopped,!EngineNativeEvents.isDelivering,latest[source.windowID]==token,source.cacheCurrent(),
              let target=source.locate(),source.cacheCurrent(),!target.isPrivate,
              let store=source.store,let model=BrowserNativeWindowHost.extensionSidePanel(for:store),
              target.isCurrent(),source.cacheCurrent(),latest[source.windowID]==token else{return}
        if let old=entries[source.windowID],old.extensionID==id {
            if open==false || open==nil{old.session?.close();return}
            if old.shown{refresh(old);return}
        }
        if open==false{return}
        if let old=entries[source.windowID]{
            old.session?.close()
            if let resource=old.resource{model.remove(resource)}
        }
        guard latest[source.windowID]==token,source.cacheCurrent(),target.isCurrent(),source.cacheCurrent() else{return}
        let entry=Entry(source:source,target:target,extensionID:id,requestID:token,model:model)
        entries[source.windowID]=entry
        let session=EngineExtensionSidePanelSession<BrowserNativeExtensionSidePanelResource>(extensionID:id,
            isCurrent:{[weak self,weak entry] in guard let self,let entry else{return false};return self.current(entry)},
            cacheCurrent:{[weak self,weak entry] in guard let self,let entry else{return false};return self.cached(entry)},
            observe:{[weak self,weak entry] changed in
                guard let self,let entry else{changed();return{}}
                return target.observe{[weak self,weak entry] in
                    changed()
                    guard let self,let entry,entry.shown else{return};self.scheduleRefresh(entry)
                }
            },load:{[weak self,weak entry] gate,complete in
                guard let self,let entry,self.current(entry) else{complete(.failure(.cancelled));return{}}
                return self.load(entry.target,gate,complete)
            },resolveURL:{[weak self,weak entry] id in
                guard let self,let entry,self.current(entry),let page=entry.source.page else{return nil}
                let value=page.sidePanelURL(forExtension:id)
                guard self.current(entry) else{return nil};entry.url=value;return value
            },create:{[weak self,weak entry] url,gate,closed in
                guard let self,let entry,let runtime=self.runtime,let window=entry.source.nativeWindow,
                      self.current(entry),gate(),let page=window.openExtensionView(url,profile:target.surface.profile,kind:"sidePanel") else{return nil}
                let hosted=ChromiumExtensionSidePanelView(page:page,profile:target.surface.profile,runtime:runtime,extensionID:id,isCurrent:gate,closed:closed)
                guard gate(),hosted.attach(),gate() else{hosted.retire();return nil}
                let view=page.view
                guard gate(),view.superview==nil,gate() else{hosted.retire();return nil}
                return BrowserNativeExtensionSidePanelResource(view:view,retire:{hosted.retire()})
            },show:{[weak self,weak entry] resource,name in
                guard let self,let entry,self.current(entry),let model=entry.model else{return false}
                entry.resource=resource
                let shown=model.present(resource,title:name,close:{[weak entry] in entry?.session?.close()})
                guard shown,self.current(entry) else{model.remove(resource);return false}
                entry.shown=true
                return self.current(entry)
            },dismiss:{[weak model] resource in model?.remove(resource)},retire:{$0.retire()},
            schedule:EngineNativeEvents.scheduleAfterDelivery,closed:{[weak self,weak entry] in
                guard let self,let entry,self.entries[entry.source.windowID] === entry else{return}
                self.entries.removeValue(forKey:entry.source.windowID)
            })
        entry.session=session;session.start()
    }
    private func cached(_ entry:Entry)->Bool {
        guard !stopped,runtime?.application.engineIsReady==true,entries[entry.source.windowID] === entry,
              entry.source.displayCacheCurrent(),entry.model != nil else{return false}
        if entry.shown{return entry.model?.resource === entry.resource && entry.resource != nil}
        return latest[entry.source.windowID]==entry.requestID && entry.source.cacheCurrent()
    }
    private func current(_ entry:Entry)->Bool {
        guard !EngineNativeEvents.isDelivering,cached(entry) else{return false}
        if !entry.shown{return entry.target.isCurrent() && entry.target.surface.isCurrent() && cached(entry)}
        // Once admitted, the extension document belongs to this profile/window.
        // A newly selected website may still be waiting for its physical mount.
        let profile=entry.target.surface.profile
        return !profile.destroyed && !profile.offTheRecord && profile.path==entry.target.surface.directory && cached(entry)
    }
    private func displaySource(_ entry:Entry)->ChromiumExtensionControlSource? {
        guard cached(entry),let store=entry.source.store,
              let source=activeSource.resolve(owner:store),source.windowID==entry.source.windowID,source.cacheCurrent(),
              let target=source.locate(),!target.isPrivate,
              target.surface.profile === entry.target.surface.profile,
              target.surface.directory==entry.target.surface.directory,
              target.isCurrent(),source.cacheCurrent(),cached(entry) else{return nil}
        return source
    }
    private func scheduleRefresh(_ entry:Entry){
        guard !entry.refreshScheduled,entries[entry.source.windowID] === entry else{return};entry.refreshScheduled=true
        EngineNativeEvents.scheduleAfterDelivery{[weak self,weak entry] in guard let self,let entry else{return};entry.refreshScheduled=false;self.refresh(entry)}
    }
    private func refresh(_ entry:Entry){
        guard entry.shown,current(entry),let currentURL=entry.url else{entry.session?.close();return}
        guard let source=displaySource(entry),let page=source.page else{
            // Keep an admitted global panel while a new selected website is
            // preparing. Its mount/source notifications retry this lookup.
            if entry.source.store?.focusedID==nil{entry.session?.close()}
            return
        }
        let effective=page.sidePanelURL(forExtension:entry.extensionID)
        guard source.cacheCurrent(),cached(entry),source.locate()?.surface.profile === entry.target.surface.profile,
              source.cacheCurrent(),cached(entry) else{entry.session?.close();return}
        switch EngineExtensionSidePanelRefresh.decide(currentURL:currentURL,effectiveURL:effective,extensionID:entry.extensionID){
        case .keep:break
        case .close:entry.session?.close()
        case .replace:
            entry.session?.close()
            if let resource=entry.resource{entry.model?.remove(resource)}
            _=request(source:source,extensionID:entry.extensionID,open:true)
        }
    }
    func retire(window:NSWindow){let id=ObjectIdentifier(window);latest.removeValue(forKey:id);entries[id]?.session?.close()}
    func stop(){guard !stopped else{return};stopped=true;latest.removeAll();for entry in Array(entries.values){entry.session?.close()};entries.removeAll()}
}

/// Delegate/resource ownership of the SDK's new side-panel ExtensionViewHost.
@MainActor private final class ChromiumExtensionSidePanelView:NSObject,@preconcurrency ArdiaCoreTabDelegate {
    private let page:ArdiaCoreTab,profile:ArdiaCoreProfile,extensionID:String
    private weak var runtime:ChromiumApplicationRuntime?
    private let isCurrent:@MainActor()->Bool,closed:@MainActor()->Void
    private var retired=false,nativeClosed=false
    init(page:ArdiaCoreTab,profile:ArdiaCoreProfile,runtime:ChromiumApplicationRuntime,extensionID:String,isCurrent:@escaping @MainActor()->Bool,closed:@escaping @MainActor()->Void){self.page=page;self.profile=profile;self.runtime=runtime;self.extensionID=extensionID;self.isCurrent=isCurrent;self.closed=closed;super.init()}
    private var valid:Bool{!retired && !nativeClosed && !EngineNativeEvents.isDelivering && runtime?.application.engineIsReady==true && isCurrent() && !retired && !nativeClosed}
    func attach()->Bool {
        guard valid,!page.closed,valid,!profile.destroyed,valid,!profile.offTheRecord,valid,page.profile === profile,valid,page.delegate==nil,valid else{return false}
        page.delegate=self;return valid && page.delegate === self && valid
    }
    func retire(){
        guard !retired else{return};retired=true
        EngineNativeEvents.scheduleAfterDelivery{[self] in
            guard !nativeClosed,runtime?.application.engineIsAlive==true,!profile.destroyed,runtime?.application.engineIsAlive==true,
                  !page.closed,!nativeClosed,runtime?.application.engineIsAlive==true else{return}
            if page.delegate === self{page.delegate=nil}
            guard !nativeClosed,runtime?.application.engineIsAlive==true else{return};page.closeNow()
        }
    }
    func tabWillClose(_ tab:ArdiaCoreTab){guard tab === page else{return};EngineNativeEvents.perform{nativeClosed=true;closed()}}
    func tab(_ tab:ArdiaCoreTab,rendererGone status:String,code:Int32){guard tab === page else{return};EngineNativeEvents.perform{nativeClosed=true;closed()}}
    func tabDidCommitDocument(_ tab:ArdiaCoreTab){
        guard tab === page else{return}
        EngineNativeEvents.perform{EngineNativeEvents.scheduleAfterDelivery{[weak self] in
            guard let self,self.valid else{return};let url=self.page.url
            guard self.valid else{return};if EngineExtensionActionState.popupURL(url,extensionID:self.extensionID)==nil{self.closed()}
        }}
    }
}
#endif
