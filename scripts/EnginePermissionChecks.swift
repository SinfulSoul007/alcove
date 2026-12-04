import Foundation
import BrowserCore

@MainActor private final class PermissionSurface {
    var valid = true, available = true
    var onValidate: (@MainActor () -> Void)?
    var observers: [UUID: @MainActor () -> Void] = [:]
    func changed() { for callback in Array(observers.values) { callback() } }
}
@MainActor private final class PermissionFixture {
    var ready = true, alive = true
    var actions: [@MainActor () -> Void] = []
    var shown: [(String, @MainActor (EnginePermissionChoice) -> Void)] = []
    var replies: [(String, EnginePermissionChoice, Bool)] = []
    var cancelled: [String] = [], lookups = 0
    var onCancel: (@MainActor () -> Void)?
    var onPresent: (@MainActor () -> Void)?, onObserve: (@MainActor () -> Void)?
    lazy var requests = EnginePermissionRequests<PermissionSurface>(isReady: { self.ready }, isAlive: { self.alive },
        schedule: { self.actions.append($0) }, present: { request,target,answer in
            self.shown.append((request.id,answer)); self.onPresent?()
            return { self.cancelled.append(request.id); self.onCancel?(); answer(.allow) }
        }, resolve: { self.replies.append(($0,$1,$2)) })
    func payload(_ id: String, origin: String = "https://frame.example/", kinds: [String] = ["camera","microphone"]) -> [String:Any] {
        ["id":id,"origin":origin,"permissions":kinds]
    }
    func target(_ surface: PermissionSurface, isPrivate: Bool = false) -> EnginePermissionTarget<PermissionSurface> {
        EnginePermissionTarget(surface:surface,isPrivate:isPrivate,isCurrent:{ surface.onValidate?(); return surface.valid },canPresent:{ surface.available },observe:{ callback in
            let id = UUID(); surface.observers[id] = callback; self.onObserve?()
            return { surface.observers.removeValue(forKey:id) }
        })
    }
    func receive(_ id: String, surface: PermissionSurface, isPrivate: Bool = false) {
        requests.receive(payload(id)) { self.lookups += 1; return self.target(surface,isPrivate:isPrivate) }
    }
    func drain() { var n=0; while !actions.isEmpty && n<1000 { n += 1; actions.removeFirst()() }; precondition(actions.isEmpty,"Unbounded permission scheduling") }
}
@main struct EnginePermissionChecks {
    @MainActor static func main() {
        var count=0, failures=0
        func check(_ result:Bool,_ name:String) { count += 1; if !result { failures += 1 }; print("\(result ? "PASS" : "FAIL"): \(name)") }
        let parsed = EnginePermissionRequest(dictionary:["id":"p1","origin":"https://frame.example:8443/","permissions":["camera","microphone","camera"]])
        check(parsed?.id == "p1" && parsed?.origin == "https://frame.example:8443" && parsed?.permissions.map(\.rawValue) == ["camera","microphone"],"Decode the actual engine payload with requesting-frame origin and stable capability deduplication")
        check(EnginePermissionKind.allCases.count == 25,"Every permission kind in the pinned engine has explicit UI coverage")
        for kind in EnginePermissionKind.allCases {
            check(EnginePermissionRequest(dictionary:["id":"p2","origin":"http://localhost/","permissions":[kind.rawValue]]) != nil,"Decode supported engine capability \(kind.rawValue)")
        }
        for bad in ["null","https://good.test@evil.test/","https://site.test/path","https://site.test/?x=1","https://site.test/#x","data:text/html,x","file:///tmp/x","javascript:alert(1)","https://site.test/\n","chrome-extension://bad/","https://site.test:99999/"] {
            check(EnginePermissionRequest(dictionary:["id":"p1","origin":bad,"permissions":["camera"]]) == nil,"Reject malformed or ambiguous requesting origin \(bad.debugDescription)")
        }
        check(EnginePermissionRequest(dictionary:["id":"r2","origin":"chrome-extension://"+String(repeating:"a",count:32)+"/","permissions":["fileSystem"]]) != nil,"An actual extension origin is explicit rather than confused with the page's site")
        for permissions:Any in [[],["unknown"],["camera","futureCapability"],[1],"camera"] {
            check(EnginePermissionRequest(dictionary:["id":"p1","origin":"https://site.test/","permissions":permissions]) == nil,"Reject incomplete or unknown access lists")
        }
        for id:Any in [""," p1","p1\n",42,String(repeating:"p",count:129)] {
            check(EnginePermissionRequest(dictionary:["id":id,"origin":"https://site.test/","permissions":["camera"]]) == nil,"Reject invalid request identity")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("p1",surface:s)
            check(f.lookups == 0 && f.shown.isEmpty && f.replies.isEmpty,"Receive performs no native lookup, presentation or answer synchronously")
            f.drain(); check(f.shown.map(\.0) == ["p1"] && s.observers.count == 1,"Deferred lookup presents exactly one observed request")
            f.shown[0].1(.allow); f.shown[0].1(.block)
            check(f.replies.isEmpty,"A sheet response also leaves native event delivery")
            f.drain(); check(f.replies.count == 1 && f.replies[0].1 == .allow && f.replies[0].2,"Normal Allow explicitly remembers the site decision exactly once")
            check(f.requests.pendingCount == 0 && s.observers.isEmpty,"Completion releases its request and observation")
            f.receive("p1",surface:s); f.drain(); check(f.shown.count == 1 && f.replies.count == 1,"Repeated completed engine IDs are inert")
        }
        for choice in [EnginePermissionChoice.allow,.block,.dismiss] {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("private",surface:s,isPrivate:true); f.drain(); f.shown[0].1(choice); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == choice && !f.replies[0].2,"A private \(choice) never requests persistence")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("gone",surface:s); f.requests.dismiss("gone"); f.drain()
            check(f.lookups == 0 && f.shown.isEmpty && f.replies.isEmpty,"Engine dismissal before deferred lookup performs no UI or redundant reply")
            f.receive("new",surface:s); f.drain(); f.requests.dismiss("new"); f.drain()
            check(f.cancelled == ["new"] && f.replies.isEmpty && s.observers.isEmpty,"Engine dismissal cancels only its owned sheet before reentrant completion")
        }
        do {
            let f=PermissionFixture(), a=PermissionSurface(), b=PermissionSurface()
            f.receive("a1",surface:a); f.receive("a2",surface:a); f.receive("b1",surface:b); f.drain()
            check(f.shown.map(\.0) == ["a1","b1"],"FIFO sheets serialize per physical window while another window proceeds")
            f.receive("a1",surface:a); f.drain(); check(f.shown.count == 2,"A duplicate live ID cannot resolve or overlay the original sheet")
            f.shown[0].1(.dismiss); f.drain(); check(f.shown.map(\.0) == ["a1","b1","a2"],"The next same-window request starts after the prior sheet ends")
            check(!f.replies[0].2,"Not Now never remembers a decision")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); s.available=false; f.receive("wait",surface:s); f.drain()
            check(f.shown.isEmpty && f.requests.pendingCount == 1,"An unrelated sheet leaves the permission queued without spinning")
            s.available=true; s.changed(); f.drain(); check(f.shown.count == 1,"Sheet-end notification resumes the exact queued request")
            s.valid=false; s.changed(); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss && f.cancelled == ["wait"],"Document or owner invalidation promptly dismisses with no grant")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("stale",surface:s); f.drain(); s.valid=false; f.shown[0].1(.allow); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss && !f.replies[0].2,"Allow cannot grant a changed document or replaced source")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.onPresent={ f.requests.dismiss("present") }; f.receive("present",surface:s); f.drain()
            check(f.cancelled == ["present"] && f.replies.isEmpty && s.observers.isEmpty,"Dismissal inside sheet creation cancels its late returned presentation handle")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.onObserve={ f.requests.dismiss("observe") }; f.receive("observe",surface:s); f.drain()
            check(f.shown.isEmpty && s.observers.isEmpty && f.replies.isEmpty,"Synchronous observer registration revocation removes its late handle")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.requests.receive(f.payload("locate")) { f.requests.dismiss("locate"); return f.target(s) }; f.drain()
            check(f.shown.isEmpty && f.replies.isEmpty,"Dismissal during target lookup cannot publish a stale target")
            f.requests.receive(f.payload("bad",kinds:["camera","unknown"])) { f.target(s) }; f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss,"Unknown combined access is dismissed without presenting partial capability copy")
            f.requests.receive(f.payload("unowned")) { nil }; f.drain()
            check(f.replies.last?.0 == "unowned" && f.replies.last?.1 == .dismiss,"Unowned pages cannot borrow another window for a prompt")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); for n in 0..<65 { f.receive("cap\(n)",surface:s) }; f.drain()
            check(f.requests.pendingCount == 64 && f.replies.count == 1 && f.replies[0].0 == "cap64" && f.replies[0].1 == .dismiss,"Bounded pending requests fail closed without dropping an accepted live request")
            f.requests.stop(); f.drain(); check(f.requests.pendingCount == 0 && f.replies.count == 65 && s.observers.isEmpty,"Stopping an alive engine drains every request and observation")
            f.receive("late",surface:s); f.drain(); check(f.shown.count == 1,"A stopped service cannot present again")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("shutdown",surface:s); f.drain(); f.alive=false; f.requests.stop(); f.drain()
            check(f.replies.isEmpty && f.cancelled == ["shutdown"],"Engine run return cancels UI without calling the stopped engine")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("pause",surface:s); f.drain(); f.ready=false; f.requests.reconcile(); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss,"Loss of engine readiness revokes an already visible request")
        }
        do {
            let f=PermissionFixture(), s=PermissionSurface(); f.receive("cleanup",surface:s); f.drain()
            f.onCancel={ s.valid=false }; f.shown[0].1(.allow); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss,"Sheet teardown cannot grant after synchronously revoking page authority")
        }
        do {
            let surface=PermissionSurface()
            var actions:[@MainActor () -> Void]=[], visible=false, replies=0
            var service:EnginePermissionRequests<PermissionSurface>?=EnginePermissionRequests(isReady:{true},isAlive:{true},schedule:{actions.append($0)},present:{_,_,_ in visible=true; return {visible=false}},resolve:{_,_,_ in replies += 1})
            weak var weakService=service
            defer { weakService=nil }
            service?.receive(["id":"lifetime","origin":"https://site.test/","permissions":["camera"]]) {
                EnginePermissionTarget(surface:surface,isPrivate:false,isCurrent:{true},observe:{_ in {}})
            }
            while !actions.isEmpty {actions.removeFirst()()}
            service?.stop(); service=nil
            while !actions.isEmpty {actions.removeFirst()()}
            check(!visible && replies == 1 && weakService == nil,"Terminal cleanup survives release of the application event delegate and then releases itself")
        }
        do {
            let f=PermissionFixture(), surface=PermissionSurface()
            f.receive("cancel-reply",surface:surface); f.drain()
            f.onCancel={f.requests.dismiss("cancel-reply")}
            f.shown[0].1(.allow); f.drain()
            check(f.replies.isEmpty,"Engine dismissal during sheet teardown revokes the outgoing Allow token")
        }
        do {
            let f=PermissionFixture(), surface=PermissionSurface()
            for n in 0..<65 {f.receive("overflow\(n)",surface:surface)}
            f.requests.dismiss("overflow64"); f.drain()
            check(!f.replies.contains(where:{$0.0 == "overflow64"}) && f.requests.pendingCount == 64,"Engine dismissal cancels a deferred overflow reply too")
        }
        do {
            let surface=PermissionSurface()
            var actions:[@MainActor () -> Void]=[], visible=false, observing=false
            var service:EnginePermissionRequests<PermissionSurface>?=EnginePermissionRequests(isReady:{true},isAlive:{true},schedule:{actions.append($0)},present:{_,_,_ in visible=true;return{visible=false}},resolve:{_,_,_ in})
            service?.receive(["id":"reordered","origin":"https://site.test/","permissions":["camera"]]) {
                EnginePermissionTarget(surface:surface,isPrivate:false,isCurrent:{true},observe:{_ in observing=true;return{observing=false}})
            }
            while !actions.isEmpty {actions.removeFirst()()}
            service?.dismiss("reordered"); service?.stop(); service=nil
            actions.removeLast()()
            while !actions.isEmpty {actions.removeFirst()()}
            check(!visible && !observing,"Retired sheet cleanup survives terminal drain running first and releasing its coordinator")
        }
        do {
            let f=PermissionFixture(), surface=PermissionSurface();f.receive("final-query",surface:surface);f.drain()
            var reads=0
            surface.onValidate={reads += 1;if reads == 2 {f.requests.dismiss("final-query")}}
            f.shown[0].1(.allow);f.drain()
            check(f.replies.isEmpty,"An engine dismissal inside final native validation cancels the outgoing reply token")
        }
        print("Engine permissions: \(count) checks, \(failures) failures"); if failures > 0 { exit(1) }
    }
}
