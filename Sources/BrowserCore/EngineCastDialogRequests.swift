import Foundation

@MainActor public final class EngineCastDialogPresentation {
    public let update:@MainActor(EngineCastDialogViewState)->Void
    public let cancel:@MainActor()->Void
    public init(update:@escaping @MainActor(EngineCastDialogViewState)->Void,cancel:@escaping @MainActor()->Void) {
        self.update=update;self.cancel=cancel
    }
}

/// Dialogs are scoped to their first physical page and permission locator.
/// The transport uses dialog-bound selectors; no global route watcher is used.
@MainActor public final class EngineCastDialogRequests<Surface:AnyObject> {
    public typealias Target=EnginePermissionTarget<Surface>
    public typealias Cancel=@MainActor()->Void
    public typealias Present=@MainActor(EngineCastDialogViewState,Target,@escaping @MainActor(EngineCastDialogActionToken)->Void,@escaping Cancel)->EngineCastDialogPresentation?
    @MainActor private final class Entry {
        let owner:ObjectIdentifier,state:EngineCastDialogState,locate:@MainActor()->Target?
        var target:Target?,unobserve:Cancel?,presentation:EngineCastDialogPresentation?
        var locating=false,presenting=false
        init(owner:ObjectIdentifier,snapshot:EngineCastDialogSnapshot,locate:@escaping @MainActor()->Target?) {
            self.owner=owner;state=EngineCastDialogState(snapshot);self.locate=locate
        }
    }
    private var entries:[Int32:Entry]=[:],order:[Int32]=[]
    private var retired:Set<Int32>=[]
    private var stopped=false,scheduled=false
    private let isReady:@MainActor()->Bool,isAlive:@MainActor()->Bool
    private let schedule:@MainActor(@escaping Cancel)->Void,present:Present
    private let start:@MainActor(Int32,String,Int32)->Void,stopRoute:@MainActor(Int32,String)->Void,close:@MainActor(Int32)->Void
    public var pendingCount:Int {entries.count}
    public init(isReady:@escaping @MainActor()->Bool,isAlive:@escaping @MainActor()->Bool,
                schedule:@escaping @MainActor(@escaping Cancel)->Void,present:@escaping Present,
                start:@escaping @MainActor(Int32,String,Int32)->Void,
                stopRoute:@escaping @MainActor(Int32,String)->Void,close:@escaping @MainActor(Int32)->Void) {
        self.isReady=isReady;self.isAlive=isAlive;self.schedule=schedule;self.present=present
        self.start=start;self.stopRoute=stopRoute;self.close=close
    }
    /// Payload decoding, identity capture and revision invalidation only.
    /// A locator must be captured cache-only by the caller on native delivery.
    public func receive(_ payload:[String:Any],owner:ObjectIdentifier,locate:@escaping @MainActor()->Target?) {
        guard let id=EngineCastDialogSnapshot.dialogID(payload),!retired.contains(id) else{return}
        if let entry=entries[id],entry.owner != owner{return}
        guard let snapshot=EngineCastDialogSnapshot(payload) else{retire(id,closeNative:true);return}
        guard snapshot.open else{retire(id,closeNative:false);return}
        guard !stopped else{retire(id,closeNative:true);return}
        if let entry=entries[id]{entry.state.receive(snapshot)}
        else {
            guard entries.count<32 else{retire(id,closeNative:true);return}
            entries[id]=Entry(owner:owner,snapshot:snapshot,locate:locate);order.append(id)
        }
        reconcile()
    }
    public func reconcile() {
        guard !scheduled else{return};scheduled=true
        schedule{[weak self] in
            guard let self else{return};self.scheduled=false
            for id in self.order {if let entry=self.entries[id]{self.refresh(id,entry)}}
        }
    }
    public func stop() {
        guard !stopped else{return};stopped=true
        for id in order {retire(id,closeNative:true)}
    }
    private func current(_ id:Int32,_ entry:Entry)->Bool {entries[id] === entry && !stopped}
    private func refresh(_ id:Int32,_ entry:Entry) {
        guard current(id,entry),isReady() else{retire(id,closeNative:true);return}
        if entry.target==nil {
            guard !entry.locating else{return};entry.locating=true
            let target=entry.locate();entry.locating=false
            guard current(id,entry) else{return}
            guard let target else{retire(id,closeNative:true);return};entry.target=target
            let unobserve=target.observe{[weak self] in self?.reconcile()}
            guard current(id,entry) else{unobserve();return};entry.unobserve=unobserve
        }
        guard let target=entry.target,target.isCurrent(),current(id,entry),isReady() else{retire(id,closeNative:true);return}
        if entry.state.shouldCloseAfterStart {retire(id,closeNative:true);return}
        if let presentation=entry.presentation {presentation.update(entry.state.view);return}
        guard !entry.presenting,target.canPresent(),current(id,entry),
              !entries.values.contains(where:{$0 !== entry && ($0.presenting || $0.presentation != nil) && $0.target?.surface === target.surface}),
              target.isCurrent(),current(id,entry),isReady() else{return}
        entry.presenting=true
        let offered=entry.state.view
        let presentation=present(offered,target,{[weak self,weak entry] token in
            guard let self,let entry else{return};self.perform(token,id:id,entry:entry)
        },{[weak self] in self?.retire(id,closeNative:true)})
        entry.presenting=false
        guard current(id,entry) else{presentation?.cancel();return}
        guard let presentation else{retire(id,closeNative:true);return}
        entry.presentation=presentation
        if entry.state.revision != offered.revision {presentation.update(entry.state.view)}
        // Presentation can synchronously receive a newer engine snapshot.
        reconcile()
    }
    private func perform(_ token:EngineCastDialogActionToken,id:Int32,entry:Entry) {
        schedule{[weak self,weak entry] in
            guard let self,let entry,self.current(id,entry),self.isReady(),self.isAlive(),
                  let target=entry.target,target.isCurrent(),self.isReady(),self.isAlive(),self.current(id,entry),
                  entry.state.claim(token) else{return}
            // Claim is pure stored-state work and the final revision fence.
            // No presentation or SDK getter occurs before this exact dispatch.
            switch token.action {
            case let .start(sinkID,mode):self.start(id,sinkID,mode.rawValue)
            case let .stop(_,routeID):self.stopRoute(id,routeID)
            }
            self.reconcile()
        }
    }
    private func retire(_ id:Int32,closeNative:Bool) {
        guard retired.insert(id).inserted else{return}
        let entry=entries.removeValue(forKey:id);order.removeAll{$0==id}
        // Ownership is revoked above, including queued row actions. Retain
        // cleanup through delegate release, engine shutdown and reentrant close.
        schedule{
            let unobserve=entry?.unobserve;entry?.unobserve=nil;unobserve?()
            let presentation=entry?.presentation;entry?.presentation=nil;presentation?.cancel()
            entry?.target=nil
            if closeNative,self.isAlive(){self.close(id)}
            self.reconcile()
        }
    }
}
