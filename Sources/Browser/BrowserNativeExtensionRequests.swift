import AppKit
import BrowserCore

/// Engine operations sit behind this boundary; request ownership, scheduling,
/// menu presentation and resource lifetime are shared by production and QA.
@MainActor final class BrowserNativeExtensionHostedView {
    let show:@MainActor(NSView)->Bool,dismiss:@MainActor()->Void,retire:@MainActor()->Void
    init(show:@escaping @MainActor(NSView)->Bool,dismiss:@escaping @MainActor()->Void,retire:@escaping @MainActor()->Void){self.show=show;self.dismiss=dismiss;self.retire=retire}
}
@MainActor final class BrowserNativeExtensionAuthority {
    typealias Cancel=@MainActor()->Void
    typealias Current=@MainActor()->Bool
    typealias Completion=EngineExtensionCatalogRequests<NSObject>.Completion
    let isCurrent:Current,cacheCurrent:Current
    let observe:@MainActor(@escaping CurrentChange)->Cancel
    typealias CurrentChange=@MainActor()->Void
    let catalog:@MainActor(@escaping Current,@escaping Completion)->Cancel
    let states:@MainActor([String],@escaping Current)->[String:EngineExtensionActionState]?
    let execute:@MainActor(String,@escaping Current)->String?
    let create:@MainActor(String,String,@escaping Current,@escaping Current,@escaping CurrentChange)->BrowserNativeExtensionHostedView?
    let sidePanel:(@MainActor(String,Bool?)->Bool)?
    typealias Review = (listing: ExtensionStoreLocation, action: @MainActor () -> Void)
    let listingReview: @MainActor (EngineExtensionCatalog) -> Review?
    let installedListingIsCurrent: @MainActor (ExtensionStoreLocation) -> Bool
    init(isCurrent:@escaping Current,cacheCurrent:@escaping Current,observe:@escaping @MainActor(@escaping CurrentChange)->Cancel,
         catalog:@escaping @MainActor(@escaping Current,@escaping Completion)->Cancel,
         states:@escaping @MainActor([String],@escaping Current)->[String:EngineExtensionActionState]?,
         execute:@escaping @MainActor(String,@escaping Current)->String?,
         create:@escaping @MainActor(String,String,@escaping Current,@escaping Current,@escaping CurrentChange)->BrowserNativeExtensionHostedView?,
         sidePanel:(@MainActor(String,Bool?)->Bool)?=nil,
         listingReview: @escaping @MainActor (EngineExtensionCatalog) -> Review? = { _ in nil },
         installedListingIsCurrent: @escaping @MainActor (ExtensionStoreLocation) -> Bool = { _ in false }) {
        self.listingReview = listingReview
        self.installedListingIsCurrent = installedListingIsCurrent
        self.isCurrent=isCurrent;self.cacheCurrent=cacheCurrent;self.observe=observe;self.catalog=catalog;self.states=states;self.execute=execute;self.create=create;self.sidePanel=sidePanel
    }
}
@MainActor final class BrowserNativeExtensionSource {
    let windowID:ObjectIdentifier
    weak var window:NSWindow?,anchor:NSView?,store:BrowserStore?
    let locate:@MainActor()->BrowserNativeExtensionAuthority?,cacheCurrent:@MainActor()->Bool
    init(window:NSWindow,anchor:NSView,store:BrowserStore,locate:@escaping @MainActor()->BrowserNativeExtensionAuthority?,cacheCurrent:@escaping @MainActor()->Bool){
        windowID=ObjectIdentifier(window);self.window=window;self.anchor=anchor;self.store=store;self.locate=locate
        let selection=store.tabSelectionGeneration,writer=store.metadataWriter,lease=writer.metadataOwnership
        self.cacheCurrent={ [weak store,weak writer,weak lease] in
            guard let store,let writer,store.tabSelectionGeneration==selection,store.metadataWriter === writer,
                  writer.metadataOwnership === lease,cacheCurrent() else{return false}
            return store.tabSelectionGeneration==selection && store.metadataWriter === writer && writer.metadataOwnership === lease
        }
    }
}

@MainActor final class BrowserNativeExtensionRequests:BrowserNativeExtensionControlling {
    private final class Registration {
        weak var anchor:NSView?,store:BrowserStore?
        init(anchor:NSView,store:BrowserStore){self.anchor=anchor;self.store=store}
    }
    private enum Request {
        case menu, popup(String, ContinuousClock.Instant), shortcut(String, ContinuousClock.Instant)
        case review(ExtensionStoreLocation, UUID, ContinuousClock.Instant)
    }
    @MainActor private final class Entry {
        let source:BrowserNativeExtensionSource,request:Request
        let manager:BrowserNativeExtensionManagerAction?
        var valid=true,reconciling=false
        var target:BrowserNativeExtensionAuthority?
        var cancel:BrowserNativeExtensionAuthority.Cancel?,observation:(@MainActor()->Void)?
        var deadline:EngineExtensionPopupDeadline?,timer:BrowserNativeExtensionAuthority.Cancel?
        var departureObservations:[any NSObjectProtocol]=[]
        var loading:NSProgressIndicator?
        var showsProgress: Bool {
            switch request {
            case .menu, .review: return true
            case .popup, .shortcut: return false
            }
        }
        var menu:NSMenu?,session:EngineExtensionViewSession<BrowserNativeExtensionHostedView>?
        init(source:BrowserNativeExtensionSource,request:Request,manager:BrowserNativeExtensionManagerAction?){self.source=source;self.request=request;self.manager=manager
            switch request {
            case .popup(_,let started),.shortcut(_,let started),.review(_,_,let started):
                deadline=EngineExtensionPopupDeadline(startedAt:started)
            case .menu:break
            }
        }
    }
    private final class Slot {weak var session:EngineExtensionViewSession<BrowserNativeExtensionHostedView>?}
    private let isReady:@MainActor()->Bool,isDelivering:@MainActor()->Bool
    private let isProvider:@MainActor(BrowserStore)->Bool
    private let source:@MainActor(BrowserStore,NSView)->BrowserNativeExtensionSource?
    private let popupSource:@MainActor(AnyObject,@MainActor(BrowserStore)->NSView?)->BrowserNativeExtensionSource?
    private let managerSource:(@MainActor(BrowserStore,NSView)->BrowserNativeExtensionManagerAction?)?
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(ContinuousClock.Instant,@escaping @MainActor()->Void)->BrowserNativeExtensionAuthority.Cancel
    private let now:@MainActor()->ContinuousClock.Instant
    private let isForeground:@MainActor(NSWindow)->Bool
    private let presentMenu:@MainActor(NSMenu,NSView)->Void
    private var registrations:[ObjectIdentifier:Registration]=[:],entries:[ObjectIdentifier:Entry]=[:]
    private weak var pendingPopup:Entry?
    private var shortcutRegistrations:[ObjectIdentifier:Registration]=[:]
    private var queued:Set<UUID>=[]
    private var stopped=false
    init(isReady:@escaping @MainActor()->Bool,isDelivering:@escaping @MainActor()->Bool,
         isProvider:@escaping @MainActor(BrowserStore)->Bool,
         source:@escaping @MainActor(BrowserStore,NSView)->BrowserNativeExtensionSource?,
         popupSource:@escaping @MainActor(AnyObject,@MainActor(BrowserStore)->NSView?)->BrowserNativeExtensionSource?,
         managerSource:(@MainActor(BrowserStore,NSView)->BrowserNativeExtensionManagerAction?)?=nil,
         schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
         startTimeout:@escaping @MainActor(ContinuousClock.Instant,@escaping @MainActor()->Void)->BrowserNativeExtensionAuthority.Cancel,
         now:@escaping @MainActor()->ContinuousClock.Instant={.now},
         isForeground:@escaping @MainActor(NSWindow)->Bool={NSApp.isActive && $0.isKeyWindow},
         present:@escaping @MainActor(NSMenu,NSView)->Void={menu,anchor in menu.popUp(positioning:nil,at:NSPoint(x:anchor.bounds.minX,y:anchor.bounds.maxY),in:anchor)}) {
        self.isReady=isReady;self.isDelivering=isDelivering;self.isProvider=isProvider;self.source=source;self.popupSource=popupSource
        self.managerSource=managerSource;self.schedule=schedule;self.startTimeout=startTimeout;self.now=now;self.isForeground=isForeground;self.presentMenu=present
    }
    func register(anchor:NSView,store:BrowserStore){register(anchor:anchor,store:store,windowAnchor:false)}
    func registerShortcut(anchor:NSView,store:BrowserStore){register(anchor:anchor,store:store,windowAnchor:true)}
    private func register(anchor:NSView,store:BrowserStore,windowAnchor:Bool){
        guard !stopped,store.pageEngine == .chromium,!store.isPrivate,store.acceptsNewRuntimeWork else{return}
        registrations=registrations.filter{$0.value.anchor != nil && $0.value.store != nil}
        shortcutRegistrations=shortcutRegistrations.filter{$0.value.anchor != nil && $0.value.store != nil}
        if let old=self.anchor(for:store,windowAnchor:windowAnchor),old !== anchor {
            for entry in Array(entries.values) where entry.source.anchor === old{invalidate(entry)}
        }
        let row=Registration(anchor:anchor,store:store)
        if windowAnchor{shortcutRegistrations[ObjectIdentifier(store)]=row}else{registrations[ObjectIdentifier(store)]=row}
    }
    private func anchor(for store:BrowserStore,windowAnchor:Bool=false)->NSView? {
        let rows=windowAnchor ? shortcutRegistrations:registrations
        guard let row=rows[ObjectIdentifier(store)],row.store === store else{return nil};return row.anchor
    }
    private func registered(_ anchor:NSView,store:BrowserStore)->Bool {
        self.anchor(for:store) === anchor || self.anchor(for:store,windowAnchor:true) === anchor
    }
    func receiveShortcut(_ payload:[String:Any],page:AnyObject)->Bool {
        guard let (id,source)=captureCallback(payload,page:page,requiresWindowAnchor:true) else{return false}
        return enqueue(source:source,request:.shortcut(id,now()))
    }
    private func captureCallback(_ payload:[String:Any],page:AnyObject,requiresWindowAnchor:Bool)->(String,BrowserNativeExtensionSource)? {
        guard !stopped,isReady(),queued.count<64,
              let id=payload["extensionId"] as? String,id.utf8.count==32,id.utf8.allSatisfy({(97...112).contains($0)}),
              let source=popupSource(page,{[weak self] store in
                  self?.anchor(for:store,windowAnchor:true) ?? (requiresWindowAnchor ? nil:self?.anchor(for:store))
              }),let store=source.store,let anchor=source.anchor,
              store.pageEngine == .chromium,!store.isPrivate,store.acceptsNewRuntimeWork,isProvider(store),registered(anchor,store:store),
              !requiresWindowAnchor || self.anchor(for:store,windowAnchor:true) === anchor,source.cacheCurrent(),
              !stopped,isReady(),queued.count<64 else{return nil}
        return (id,source)
    }
    func reviewListing(_ listing: ExtensionStoreLocation, store: BrowserStore) -> Bool {
        guard !stopped, !isDelivering(), isReady(), store.pageEngine == .chromium,
              !store.isPrivate, store.acceptsNewRuntimeWork, isProvider(store),
              EngineExtensionStoreListing.permitsPackage(listing),
              let anchor = anchor(for: store), let window = anchor.window, isForeground(window),
              window.attachedSheet == nil, let captured = source(store, anchor),
              captured.anchor === anchor, captured.window === window, captured.store === store else { return false }
        return enqueue(source: captured, request: .review(listing, store.activeProfileID, now()))
    }
    func open(from anchor:NSView,store:BrowserStore){
        guard !stopped,!isDelivering(),self.anchor(for:store) === anchor,let window=anchor.window else{return}
        if let old=entries[ObjectIdentifier(window)],old.source.anchor === anchor,old.loading != nil{
            invalidate(old);return
        }
        let manager=managerSource?(store,anchor)
        let captured=source(store,anchor) ?? BrowserNativeExtensionSource(window:window,anchor:anchor,store:store,locate:{nil},cacheCurrent:{true})
        enqueue(source:captured,request:.menu,manager:manager)
    }
    func receivePopup(_ payload:[String:Any],page:AnyObject)->Bool {
        // The engine supersedes its single pending promise before delivering
        // every callback, including one this provider will decline.
        if let previous=pendingPopup {pendingPopup=nil;invalidate(previous)}
        guard let (id,source)=captureCallback(payload,page:page,requiresWindowAnchor:false) else{return false}
        return enqueue(source:source,request:.popup(id,now()))
    }
    @discardableResult private func enqueue(source:BrowserNativeExtensionSource,request:Request,manager:BrowserNativeExtensionManagerAction?=nil)->Bool {
        guard !stopped,queued.count<64,source.cacheCurrent(),!stopped,queued.count<64 else{return false}
        if let old=entries[source.windowID]{invalidate(old)}
        let entry=Entry(source:source,request:request,manager:manager),token=UUID()
        entries[source.windowID]=entry;queued.insert(token)
        watchDeparture(entry)
        if case .popup=entry.request{pendingPopup=entry}
        if entry.showsProgress,buttonCurrent(entry),let anchor=entry.source.anchor{
            let spinner=NSProgressIndicator(frame:NSRect(x:max(0,anchor.bounds.maxX-16),y:anchor.bounds.midY-6,width:12,height:12))
            spinner.style = .spinning;spinner.controlSize = .small;spinner.isDisplayedWhenStopped=false
            spinner.autoresizingMask=[.minXMargin,.minYMargin,.maxYMargin]
            anchor.addSubview(spinner);spinner.startAnimation(nil);entry.loading=spinner
        }
        schedule{[weak self,weak entry] in
            guard let self else{return};defer{self.queued.remove(token)}
            guard let entry else{return}
            guard self.cached(entry) else{self.unavailable(entry);return};self.begin(entry)
        }
        return true
    }
    /// Record departure while an explicit action is queued or waiting for its catalog.
    /// Observing these notifications needs only the original stored window.
    private func watchDeparture(_ entry:Entry){
        switch entry.request {
        case .shortcut, .review: break
        case .popup, .menu: return
        }
        guard let window=entry.source.window else{return}
        let departed:@Sendable(Notification)->Void = {[weak self,weak entry] _ in
            MainActor.assumeIsolated{guard let self,let entry else{return};self.invalidate(entry)}
        }
        entry.departureObservations=[
            NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,object:window,queue:.main,using:departed),
            NotificationCenter.default.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:.main,using:departed)
        ]
    }
    private static func finishDepartureWatch(_ entry:Entry){
        let observations=entry.departureObservations;entry.departureObservations=[]
        observations.forEach(NotificationCenter.default.removeObserver)
    }
    /// Stop watching only after the last live foreground check and immediately
    /// before the native action. Its own popup may subsequently take key focus.
    private func actionHandoff(_ entry:Entry, installedListing: ExtensionStoreLocation? = nil)->Bool {
        if let installedListing {
            guard current(entry), entry.target?.installedListingIsCurrent(installedListing) == true,
                  buttonCurrent(entry, foreground: true) else { return false }
        } else {
            guard foreground(entry) else{return false}
        }
        Self.finishDepartureWatch(entry)
        return cached(entry) && (entry.target?.cacheCurrent() ?? false) && cached(entry)
    }
    private func cached(_ entry:Entry)->Bool {
        guard !stopped,entry.valid,entries[entry.source.windowID] === entry,isReady(),
              let store=entry.source.store,let anchor=entry.source.anchor,store.pageEngine == .chromium,!store.isPrivate,store.acceptsNewRuntimeWork,isProvider(store),
              registered(anchor,store:store),entry.source.cacheCurrent() else{return false}
        return !stopped && entry.valid && entries[entry.source.windowID] === entry && isReady() &&
            isProvider(store) && registered(anchor,store:store)
    }
    /// End on actual UI authority and pure original identity after the last
    /// reentrant engine query. Never call native validation after foreground.
    private func buttonCurrent(_ entry:Entry,foreground:Bool=false)->Bool {
        buttonSourceVisible(entry, foreground: foreground) && (entry.deadline?.allows(at:now()) ?? true)
    }
    private func buttonSourceVisible(_ entry:Entry,foreground:Bool)->Bool {
        guard cached(entry),let anchor=entry.source.anchor,let window=entry.source.window,anchor.window === window,
              window.isVisible,!window.isMiniaturized,window.attachedSheet==nil,!anchor.isHiddenOrHasHiddenAncestor,
              !anchor.visibleRect.intersection(anchor.bounds).isEmpty else{return false}
        guard !foreground || isForeground(window) else{return false}
        return cached(entry) && (entry.target?.cacheCurrent() ?? true)
    }
    private func managerCurrent(_ entry:Entry,foreground:Bool=false)->Bool {
        guard !isDelivering(),!stopped,entry.valid,entries[entry.source.windowID] === entry,isReady(),
              let manager=entry.manager,!manager.consumed,let store=entry.source.store,let anchor=entry.source.anchor,let window=entry.source.window,
              !store.isPrivate,store.acceptsNewRuntimeWork,isProvider(store),registered(anchor,store:store),manager.isCurrent,
              anchor.window === window,window.isVisible,!window.isMiniaturized,window.attachedSheet==nil,!anchor.isHiddenOrHasHiddenAncestor,
              !anchor.visibleRect.intersection(anchor.bounds).isEmpty else{return false}
        guard !foreground || isForeground(window) else{return false}
        return !stopped && entry.valid && entries[entry.source.windowID] === entry && !manager.consumed && isProvider(store) && registered(anchor,store:store)
    }
    private func managerAction(_ entry:Entry)->(@MainActor()->Void)? {
        guard entry.manager != nil else{return nil}
        return{[weak self,weak entry] in guard let self,let entry,self.managerCurrent(entry,foreground:true) else{return};entry.manager?.invoke()}
    }
    private func current(_ entry:Entry,foreground:Bool=false)->Bool {
        guard !isDelivering(),cached(entry),entry.deadline?.allows(at:now()) ?? true,
              let target=entry.target,target.isCurrent() else{return false}
        return buttonCurrent(entry,foreground:foreground)
    }
    private static func finishLoading(_ entry:Entry){
        let spinner=entry.loading;entry.loading=nil;spinner?.stopAnimation(nil);spinner?.removeFromSuperview()
    }
    private func expire(_ entry: Entry) {
        // A timeout can only display a notice. Handing off an installation
        // still requires the live deadline in buttonCurrent.
        defer { invalidate(entry) }
        guard case .review(let listing, let profile, _) = entry.request,
              !isDelivering(), cached(entry), let store = entry.source.store,
              store.activeProfileID == profile, let target = entry.target,
              target.isCurrent(), cached(entry), target.installedListingIsCurrent(listing),
              buttonSourceVisible(entry, foreground: true), store.activeProfileID == profile,
              store.message == nil else { return }
        store.message = "Checking installed extensions took too long. Try again."
    }
    private func unavailable(_ entry:Entry){
        Self.finishLoading(entry)
        if case .review = entry.request, entry.deadline?.allows(at:now()) == false {
            expire(entry)
            return
        }
        if case .review = entry.request, buttonCurrent(entry, foreground: true) {
            entry.source.store?.message = "Couldn’t check installed extensions. Try again."
        }
        guard case .menu=entry.request,let anchor=entry.source.anchor else{invalidate(entry);return}
        let managerAllowed=managerCurrent(entry,foreground:true)
        guard managerAllowed || buttonCurrent(entry,foreground:true) else{invalidate(entry);return}
        let menu=BrowserNativeExtensionMenu.unavailable(isCurrent:{[weak self,weak entry] in guard let self,let entry else{return false};return self.managerCurrent(entry)},manage:managerAllowed ? managerAction(entry):nil)
        entry.menu=menu;presentMenu(menu,anchor);entry.menu=nil
    }
    private func begin(_ entry:Entry){
        guard cached(entry),entry.deadline?.allows(at:now()) ?? true,!isDelivering(),
              let target=entry.source.locate(),cached(entry) else{unavailable(entry);return}
        entry.target=target
        guard current(entry) else{unavailable(entry);return}
        let observation=target.observe{[weak self,weak entry] in
            guard let self,let entry,!self.stopped,entry.valid,self.entries[entry.source.windowID] === entry,!entry.reconciling else{return};entry.reconciling=true
            schedule{[weak self,weak entry] in
                guard let self,let entry else{return};entry.reconciling=false
                if !self.current(entry){self.invalidate(entry)}
            }
        }
        guard current(entry) else{observation();invalidate(entry);return};entry.observation=observation
        if let expiry=entry.deadline?.expiresAt {
            entry.timer=startTimeout(expiry){[weak self,weak entry] in
                guard let self,let entry,entry.valid,self.entries[entry.source.windowID] === entry,entry.deadline?.allows(at:self.now())==false else{return}
                self.expire(entry)
            }
        }
        guard current(entry) else{invalidate(entry);return}
        let cancel=target.catalog({[weak self,weak entry] in
            guard let self,let entry else{return false};return self.current(entry)
        }){[weak self,weak entry] result in
            guard let self,let entry else{return}
            guard self.current(entry) else{self.unavailable(entry);return}
            Self.finishLoading(entry);entry.cancel=nil
            switch result {
            case .failure:
                self.unavailable(entry)
            case .success(let catalog):self.loaded(catalog,entry:entry)
            }
        }
        if cached(entry){entry.cancel=cancel}else{cancel()}
    }
    private func states(_ ids:[String],entry:Entry)->[String:EngineExtensionActionState]? {
        guard current(entry),let target=entry.target else{return nil}
        let result=target.states(ids,{[weak self,weak entry] in guard let self,let entry else{return false};return self.current(entry)})
        guard current(entry) else{return nil}
        return result
    }
    private func loaded(_ catalog:EngineExtensionCatalog,entry:Entry){
        guard current(entry) else{invalidate(entry);return}
        let enabled=catalog.entries.filter{$0.enabled && !$0.blockedByPolicy}.map{$0.id}
        switch entry.request {
        case .menu:
            guard let states=states(enabled,entry:entry) else{unavailable(entry);return}
            let review = entry.target?.listingReview(catalog).map { review in
                { @MainActor [weak self, weak entry] in
                    guard let self, let entry, self.actionHandoff(entry) else { return }
                    review.action()
                }
            }
            let menu=BrowserNativeExtensionMenu.make(catalog:catalog,states:states,isCurrent:{[weak self,weak entry] in
                guard let self,let entry else{return false};return self.current(entry)
            },perform:{[weak self,weak entry] id in guard let self,let entry else{return};self.perform(id,entry:entry)},manage:managerAction(entry),managerIsCurrent:{[weak self,weak entry] in guard let self,let entry else{return false};return self.managerCurrent(entry)},reviewListing:review)
            present(menu,entry:entry)
        case .review(let expected, let profile, _):
            defer { invalidate(entry) }
            guard let store = entry.source.store, store.activeProfileID == profile else { return }
            if let installed = catalog.entries.first(where: { $0.id == expected.id }) {
                // Disabled and policy-managed extensions are installed too.
                // Never fall through to the package installer for these IDs.
                guard let anchor = entry.source.anchor, let window = entry.source.window else { return }
                let manager = managerSource?(store, anchor)
                guard actionHandoff(entry, installedListing: expected), store.activeProfileID == profile else { return }
                guard manager?.invoke() == true else {
                    if buttonCurrent(entry, foreground: true) {
                        store.message = "Couldn’t open Manage Extensions for this profile."
                    }
                    return
                }
                BrowserNativeExtensionManagerWindow.focusInstalled(installed, from: window, profileID: profile)
                return
            }
            guard let review = entry.target?.listingReview(catalog), review.listing == expected,
                  actionHandoff(entry) else { return }
            review.action()
        case .shortcut(let id,_):
            guard enabled.contains(id) else{invalidate(entry);return}
            perform(id,entry:entry)
        case .popup(let id,_):
            guard enabled.contains(id),let state=states([id],entry:entry)?[id],state.enabled,let url=state.popupURL else{invalidate(entry);return}
            showPopup(id:id,url:url,entry:entry)
        }
    }
    private func foreground(_ entry:Entry)->Bool {current(entry,foreground:true)}
    private func present(_ menu:NSMenu,entry:Entry){
        guard let anchor=entry.source.anchor,foreground(entry) else{invalidate(entry);return}
        entry.menu=menu;presentMenu(menu,anchor);entry.menu=nil
    }
    private func perform(_ id:String,entry:Entry){
        guard let state=states([id],entry:entry)?[id],state.enabled,foreground(entry),let target=entry.target else{invalidate(entry);return}
        let outcome=target.execute(id,{[weak self,weak entry] in guard let self,let entry else{return false};return self.actionHandoff(entry)})
        guard current(entry) else{return}
        switch outcome {
        case "popup":
            guard let state=states([id],entry:entry)?[id],state.enabled,let url=state.popupURL else{invalidate(entry);return}
            showPopup(id:id,url:url,entry:entry)
        case "none":invalidate(entry)
        case "sidePanel":
            if target.sidePanel?(id,nil) != true{entry.source.store?.message="The extension side panel could not open on this page."}
            invalidate(entry)
        default:entry.source.store?.message="The extension couldn’t open its action.";invalidate(entry)
        }
    }
    private func showPopup(id:String,url:String,entry:Entry){
        guard current(entry),EngineExtensionActionState.popupURL(url,extensionID:id)==url else{invalidate(entry);return}
        entry.session?.close()
        let slot=Slot()
        let session=EngineExtensionViewSession<BrowserNativeExtensionHostedView>(isCurrent:{[weak self,weak entry] in
            guard let self,let entry else{return false};return self.current(entry)
        },observe:{[weak entry] changed in entry?.target?.observe(changed) ?? {}},create:{[weak self,weak entry,slot] in
            guard let self,let entry else{return nil}
            guard let state=self.states([id],entry:entry)?[id],state.enabled,state.popupURL==url,
                  let target=entry.target,self.foreground(entry) else{self.invalidate(entry);return nil}
            let resource=target.create(id,url,{[weak self,weak entry] in
                guard let self,let entry else{return false};return self.foreground(entry)
            },{[weak self,weak entry] in
                guard let self,let entry else{return false};return self.current(entry)
            },{[weak self,weak entry,weak slot] in
                guard let session=slot?.session else{return};session.resourceClosed()
                if let self,let entry,entry.session === session{self.invalidate(entry)}
            })
            guard let resource else{self.invalidate(entry);return nil}
            if self.pendingPopup === entry{self.pendingPopup=nil}
            return resource
        },show:{[weak self,weak entry] resource in
            guard let self,let entry,self.foreground(entry),let anchor=entry.source.anchor,resource.show(anchor),self.current(entry) else{return false}
            if entry.deadline != nil {guard entry.deadline?.markPresented(at:self.now())==true else{return false};entry.timer?();entry.timer=nil}
            return self.current(entry)
        },dismiss:{$0.dismiss()},retire:{$0.retire()},schedule:schedule)
        slot.session=session;entry.session=session;session.start()
    }
    private func invalidate(_ entry:Entry){
        guard entry.valid else{return};entry.valid=false
        if pendingPopup === entry{pendingPopup=nil}
        if entries[entry.source.windowID] === entry{entries.removeValue(forKey:entry.source.windowID)}
        entry.session?.close()
        schedule{Self.cleanup(entry)}
    }
    private static func cleanup(_ entry:Entry){
        finishDepartureWatch(entry)
        finishLoading(entry)
        let cancel=entry.cancel,observation=entry.observation,menu=entry.menu
        entry.cancel=nil;entry.observation=nil;entry.menu=nil;entry.timer?();entry.timer=nil
        entry.session?.close();entry.session=nil;menu?.cancelTracking();cancel?();observation?()
    }
    func cancel(from anchor:NSView){
        registrations=registrations.filter{$0.value.anchor !== anchor && $0.value.anchor != nil && $0.value.store != nil}
        shortcutRegistrations=shortcutRegistrations.filter{$0.value.anchor !== anchor && $0.value.anchor != nil && $0.value.store != nil}
        for entry in Array(entries.values) where entry.source.anchor === anchor{invalidate(entry)}
    }
    func retire(window:NSWindow){
        if let entry=entries[ObjectIdentifier(window)]{invalidate(entry)}
    }
    func stop(){guard !stopped else{return};stopped=true;registrations.removeAll();shortcutRegistrations.removeAll();for entry in Array(entries.values){invalidate(entry)}}
    deinit {
        let entries=Array(entries.values),schedule=schedule
        Task{@MainActor in schedule{for entry in entries{entry.valid=false;Self.cleanup(entry)}}}
    }
}
