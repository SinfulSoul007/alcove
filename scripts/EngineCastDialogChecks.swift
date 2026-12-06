import Foundation
#if canImport(BrowserCore)
import BrowserCore
#endif

@MainActor private final class CastSurface {
    var valid=true,available=true
    var callbacks:[UUID:@MainActor()->Void]=[:]
    func changed(){for callback in Array(callbacks.values){callback()}}
}
@MainActor private final class CastFixture {
    let surface=CastSurface(),owner=NSObject()
    var queue:[@MainActor()->Void]=[],ready=true,alive=true,locates=0
    var states:[Int32:EngineCastDialogViewState]=[:]
    var actions:[Int32:@MainActor(EngineCastDialogActionToken)->Void]=[:],dismiss:[Int32:@MainActor()->Void]=[:]
    var started:[String]=[],stopped:[String]=[],closed:[Int32]=[],cancelled:[Int32]=[]
    var onLocate:(@MainActor()->Void)?,onPresent:(@MainActor()->Void)?,onObserve:(@MainActor()->Void)?,onValidate:(@MainActor()->Void)?
    lazy var requests=EngineCastDialogRequests<CastSurface>(isReady:{[unowned self] in ready},isAlive:{[unowned self] in alive},
        schedule:{[unowned self] in queue.append($0)},present:{[unowned self] state,_,action,cancel in
            let id=state.snapshot.id;states[id]=state;actions[id]=action;dismiss[id]=cancel;onPresent?()
            return EngineCastDialogPresentation(update:{[unowned self] in states[id]=$0},cancel:{[unowned self] in cancelled.append(id);states[id]=nil})
        },start:{[unowned self] in started.append("\($0):\($1):\($2)")},stopRoute:{[unowned self] in stopped.append("\($0):\($1)")},close:{[unowned self] in closed.append($0)})
    func receive(_ payload:[String:Any],otherOwner:NSObject?=nil) {
        requests.receive(payload,owner:ObjectIdentifier(otherOwner ?? owner)){[unowned self] in
            locates += 1;onLocate?()
            return EnginePermissionTarget(surface:surface,isPrivate:true,isCurrent:{[unowned self] in onValidate?();return surface.valid},
                canPresent:{[unowned self] in surface.available},observe:{[unowned self] callback in
                    let id=UUID();surface.callbacks[id]=callback;onObserve?();return{[unowned self] in surface.callbacks[id]=nil}
                })
        }
    }
    func flush(){var n=0;while !queue.isEmpty{queue.removeFirst()();n += 1;precondition(n<100,"Cast queue spun without external progress")}}
    func send(_ action:EngineCastDialogAction,id:Int32=19){actions[id]?(EngineCastDialogActionToken(revision:states[id]!.revision,action:action))}
}

@main struct EngineCastDialogChecks {
    static func payload(id:Int=19,open:Bool=true,sinks:[[String:Any]]?=nil,permissionRejected:Bool=false,castingStarted:Bool=false)->[String:Any] {
        ["id":id,"open":open,"header":"Cast this tab","permissionRejected":permissionRejected,"castingStarted":castingStarted,
         "sinks":sinks ?? [sink("living-room")]]
    }
    static func sink(_ id:String,state:String="available",modes:Int=15,route:String="",issue:String="")->[String:Any] {
        ["id":id,"name":"Living Room","status":"Ready","state":state,"icon":0,"modes":modes,"routeId":route,"issue":issue]
    }
    @MainActor static func main() {
        var checks=0,failures=0
        func check(_ condition:Bool,_ name:String){checks += 1;if !condition{failures += 1};print("\(condition ? "PASS":"FAIL"): \(name)")}
        guard let snapshot=EngineCastDialogSnapshot(payload()) else {
            print("FAIL: Complete pinned Cast payload decodes before it can be presented");exit(1)
        }
        check(snapshot.id == 19 && snapshot.sinks.first?.supportedModes == [.presentation,.tab,.desktop,.remotePlayback],"Complete pinned payload exposes only supported source choices")
        for bad:Any in [true,0,-1,1.5,Double.infinity,"19",Int64(Int32.max)+1] {
            var p=payload();p["id"]=bad;check(EngineCastDialogSnapshot(p)==nil,"Reject ambiguous or invalid numeric dialog identity")
        }
        for field in ["open","header","permissionRejected","castingStarted","sinks"] {
            var p=payload();p[field]=nil;check(EngineCastDialogSnapshot(p)==nil,"Reject incomplete full snapshot: \(field)")
        }
        check(EngineCastDialogSnapshot(payload(sinks:[sink("same"),sink("same")]))==nil,"Duplicate sink IDs cannot alias native row actions")
        check(EngineCastDialogSnapshot(payload(sinks:[sink("future",state:"future")]))==nil,"Unknown sink states never enable a control")
        check(EngineCastDialogSnapshot(payload(sinks:[sink("future",modes:16)]))==nil,"Unknown source bits never reach the native transport")
        do {
            let f=CastFixture();f.receive(payload())
            check(f.locates==0 && f.states.isEmpty && f.closed.isEmpty,"Receive leaves native lookup, presentation and transport off the callback stack")
            f.flush();check(f.locates==1 && f.states[19] != nil,"Original deferred target presents one observed dialog")
            f.send(.start(sinkID:"living-room",mode:.tab));f.send(.start(sinkID:"living-room",mode:.tab))
            check(f.started.isEmpty,"Native button action also leaves delivery before dispatch")
            f.flush();check(f.started == ["19:living-room:2"] && f.states[19]?.snapshot.sinks.first?.state == .available,"Repeated Start dispatches once without inventing a connected state")
            f.receive(payload());f.flush();f.send(.start(sinkID:"living-room",mode:.tab));f.flush()
            check(f.started.count==1,"Repeated available snapshots do not acknowledge or retry an unanswered Start")
            f.receive(payload(sinks:[sink("living-room",state:"connecting")]));f.flush()
            f.receive(payload(sinks:[sink("living-room",issue:"Connection failed")]));f.flush()
            check(f.states[19]?.snapshot.sinks.first?.issue == "Connection failed","Engine issue remains visible and is never optimistic success")
            f.receive(payload());f.flush();f.send(.start(sinkID:"living-room",mode:.presentation));f.flush()
            check(f.started.last == "19:living-room:1","A later usable snapshot allows an explicit retry using its selected mode")
            f.receive(payload(castingStarted:true));f.flush()
            check(f.closed == [19] && f.cancelled == [19] && f.surface.callbacks.isEmpty,"Only confirmed castingStarted after this dialog's Start closes its sheet and observation")
        }
        do {
            let f=CastFixture();f.receive(payload());f.flush();f.send(.start(sinkID:"living-room",mode:.desktop))
            f.receive(payload(sinks:[sink("bedroom")]))
            f.flush();check(f.started.isEmpty,"A full snapshot invalidates an already queued row action before UI delivery")
            f.send(.start(sinkID:"bedroom",mode:.desktop));f.flush()
            check(f.started == ["19:bedroom:4"],"A replacement device uses its stable sink ID and explicit desktop source")
        }
        do {
            let f=CastFixture();f.receive(payload(sinks:[sink("living-room",state:"connected",route:"owned-route")]));f.flush()
            f.send(.stop(sinkID:"living-room",routeID:"other-route"));f.flush()
            check(f.stopped.isEmpty,"A connected row cannot terminate an unlisted route")
            f.send(.stop(sinkID:"living-room",routeID:"owned-route"));f.send(.stop(sinkID:"living-room",routeID:"owned-route"));f.flush()
            check(f.stopped == ["19:owned-route"] && f.states[19]?.snapshot.sinks.first?.state == .connected,"Reopened dialog can stop its connected route once without optimistic disconnect")
            f.receive(payload(sinks:[sink("living-room",state:"disconnecting",route:"owned-route")]));f.flush()
            check(f.states[19]?.snapshot.sinks.first?.state == .disconnecting,"Native disconnecting state remains visible")
            f.receive(payload());f.flush();check(f.states[19]?.pending.isEmpty == true,"Engine acknowledgement releases the matching Stop operation")
        }
        do {
            let f=CastFixture();f.receive(payload(permissionRejected:true));f.flush();f.send(.start(sinkID:"living-room",mode:.remotePlayback));f.flush()
            check(f.started.isEmpty && f.states[19]?.snapshot.permissionRejected==true,"Permission rejection stays visible and prevents new casting")
            f.receive(payload(sinks:[sink("living-room",state:"unavailable")]));f.flush();f.send(.start(sinkID:"living-room",mode:.tab));f.flush()
            check(f.started.isEmpty,"Unavailable devices cannot be selected")
        }
        do {
            let f=CastFixture();f.receive(payload(sinks:[sink("living-room",modes:2)]));f.flush()
            f.send(.start(sinkID:"living-room",mode:.desktop));f.flush()
            check(f.started.isEmpty,"A device's unsupported source mode never reaches native transport")
        }
        do {
            let f=CastFixture();f.receive(payload(sinks:[sink("living-room",state:"connected",route:"old-route")]));f.flush()
            f.send(.stop(sinkID:"living-room",routeID:"old-route"))
            f.receive(payload(sinks:[sink("living-room",state:"connected",route:"replacement-route")]));f.flush()
            check(f.stopped.isEmpty,"A queued Stop cannot affect a replacement route on the same device")
        }
        do {
            let f=CastFixture();f.receive(payload(castingStarted:true));f.flush()
            check(f.states[19] != nil && f.closed.isEmpty,"An unsolicited castingStarted snapshot cannot close a dialog that never started casting")
        }
        do {
            let f=CastFixture();let p=payload(sinks:[sink("living-room",state:"connected",route:"owned")],permissionRejected:true)
            f.receive(p);f.flush();f.send(.stop(sinkID:"living-room",routeID:"owned"));f.flush()
            f.receive(p);f.flush();f.send(.stop(sinkID:"living-room",routeID:"owned"));f.flush()
            check(f.stopped == ["19:owned"],"Discovery permission rejection still permits one Stop for the dialog's already connected route")
        }
        do {
            let f=CastFixture();let p=payload(sinks:[sink("living-room",state:"connected",route:"owned",issue:"Existing device issue")])
            f.receive(p);f.flush();f.send(.stop(sinkID:"living-room",routeID:"owned"));f.flush()
            f.receive(p);f.flush();f.send(.stop(sinkID:"living-room",routeID:"owned"));f.flush()
            check(f.stopped == ["19:owned"],"An unchanged preexisting device issue cannot acknowledge or duplicate a pending Stop")
        }
        do {
            let f=CastFixture();f.receive(payload());f.receive(payload(id:20));f.flush()
            check(f.states[19] != nil && f.states[20]==nil,"Two Cast dialogs cannot overlay the same physical window")
            f.dismiss[19]?();f.flush();check(f.states[20] != nil,"Closing the first scoped sheet presents its queued same-window dialog")
        }
        do {
            let f=CastFixture();f.onPresent={f.onPresent=nil;f.receive(payload(sinks:[sink("updated-during-present")]))}
            f.receive(payload());f.flush()
            check(f.states[19]?.snapshot.sinks.first?.id == "updated-during-present","A reentrant full snapshot while presenting replaces the offered row snapshot before interaction")
        }
        do {
            let f=CastFixture();f.surface.available=false;f.receive(payload());f.flush()
            check(f.states.isEmpty && f.requests.pendingCount==1,"An unrelated sheet queues the scoped dialog without spinning")
            f.surface.available=true;f.surface.changed();f.flush();f.send(.start(sinkID:"living-room",mode:.tab))
            f.surface.valid=false;f.surface.changed();f.flush()
            check(f.started.isEmpty && f.closed == [19] && f.cancelled == [19],"Document, profile, mount or window revocation cancels queued Start and only its own dialog")
            f.receive(payload());f.flush();check(f.locates==1,"Late snapshots cannot resurrect a revoked dialog")
        }
        do {
            let f=CastFixture();f.receive(payload());f.receive(payload(open:false));f.flush()
            check(f.locates==0 && f.closed.isEmpty,"Engine closure before presentation prevents lookup and redundant close")
        }
        do {
            let f=CastFixture();f.receive(payload());f.flush();f.send(.start(sinkID:"living-room",mode:.tab));f.dismiss[19]?();f.flush()
            check(f.started.isEmpty && f.closed == [19],"Cancel revokes queued row actions immediately")
        }
        do {
            let f=CastFixture();f.receive(payload());f.flush();let other=NSObject()
            f.receive(payload(open:false),otherOwner:other);f.flush()
            check(f.states[19] != nil && f.closed.isEmpty,"A callback from another physical tab cannot replace or close the original dialog")
            f.onValidate={f.onValidate=nil;f.receive(payload(sinks:[sink("replacement")]))}
            f.send(.start(sinkID:"living-room",mode:.tab));f.flush()
            check(f.started.isEmpty,"Reentrant snapshot during final native validation revokes the outgoing action")
        }
        for phase in ["locate","observe","present"] {
            let f=CastFixture(),close={ [unowned f] in f.receive(payload(open:false)) }
            if phase=="locate"{f.onLocate=close};if phase=="observe"{f.onObserve=close};if phase=="present"{f.onPresent=close}
            f.receive(payload());f.flush()
            check(f.requests.pendingCount==0 && f.surface.callbacks.isEmpty && f.states.isEmpty && f.closed.isEmpty,"Reentrant engine closure during \(phase) releases late handles")
        }
        do {
            let f=CastFixture();f.receive(payload());f.flush();f.alive=false;f.requests.stop();f.flush()
            check(f.closed.isEmpty && f.cancelled == [19] && f.surface.callbacks.isEmpty,"Engine run return releases UI without calling the stopped engine")
        }
        print("Engine Cast dialogs: \(checks) checks, \(failures) failures");if failures>0{exit(1)}
    }
}
