import Foundation
import BrowserCore

@MainActor private final class ConsentProfile: NSObject {}

@MainActor private final class ConsentSurface {
    var valid=true, available=true, isPrivate=false
    var onValidate: (@MainActor () -> Void)?
    var observers: [UUID:@MainActor () -> Void]=[:]
    func changed() {for callback in Array(observers.values){callback()}}
}
@MainActor private final class ConsentFixture {
    var ready=true, alive=true
    var actions:[@MainActor () -> Void]=[]
    var shown:[(EngineExtensionConsentRequest,@MainActor (EngineExtensionConsentChoice) -> Void)]=[]
    var replies:[(String,Bool)]=[], cleaned:[String]=[]
    var onPresent:(@MainActor () -> Void)?, onCleanup:(@MainActor () -> Void)?, onResolve:(@MainActor () -> Void)?
    var lookups=0
    lazy var requests=EngineExtensionConsentRequests<ConsentSurface>(isReady:{self.ready},isAlive:{self.alive},schedule:{self.actions.append($0)},present:{ request,_,reply in
        self.shown.append((request,reply));self.onPresent?()
        return {self.cleaned.append(request.requestID);self.onCleanup?();reply(.install)}
    },resolve:{self.replies.append(($0,$1));self.onResolve?()})
    func payload(_ requestID:String,kind:String="install",warnings:[String]=["Read and change data on all websites","Read browsing history"]) -> [String:Any] {
        ["requestId":requestID,"id":String(repeating:"a",count:32),"name":"My Extension","version":"1.77.4","type":kind,"permissions":warnings,"icon":"unused"]
    }
    func target(_ surface:ConsentSurface) -> EnginePermissionTarget<ConsentSurface> {
        EnginePermissionTarget(surface:surface,isPrivate:surface.isPrivate,isCurrent:{surface.onValidate?();return surface.valid},canPresent:{surface.available},observe:{ callback in
            let id=UUID();surface.observers[id]=callback;return {surface.observers.removeValue(forKey:id)}
        })
    }
    func receive(_ id:String,surface:ConsentSurface) {requests.receive(payload(id)){self.lookups += 1;return self.target(surface)}}
    func drain() {var n=0;while !actions.isEmpty && n<1000{n += 1;actions.removeFirst()()};precondition(actions.isEmpty,"Unbounded consent scheduling")}
}
@main struct EngineExtensionConsentChecks {
    @MainActor static func main() {
        var checks=0,failures=0
        func check(_ result:Bool,_ name:String){checks += 1;if !result{failures += 1};print("\(result ? "PASS":"FAIL"): \(name)")}
        let f=ConsentFixture(), base=f.payload("install42")
        let parsed=EngineExtensionConsentRequest(dictionary:base)
        check(parsed?.requestID == "install42" && parsed?.extensionID == String(repeating:"a",count:32),"The actual SDK requestId remains distinct from the extension id")
        check(parsed?.name == "My Extension" && parsed?.version == "1.77.4" && parsed?.warnings == base["permissions"] as? [String],"Engine identity/version and every warning preserve exact value and order")
        for kind in EngineExtensionConsentKind.allCases {
            check(EngineExtensionConsentRequest(dictionary:f.payload("mode",kind:kind.rawValue))?.kind == kind,"Recognize actual native consent mode \(kind.rawValue)")
        }
        for kind in ["external","other","update","INSTALL",""] {
            check(EngineExtensionConsentRequest(dictionary:f.payload("bad-mode",kind:kind)) == nil,"Unsupported native mode \(kind.debugDescription) cannot become Add")
        }
        var noID=base;noID.removeValue(forKey:"requestId")
        check(EngineExtensionConsentRequest.requestID(in:noID) == nil,"Missing requestId never falls back to the extension id")
        for key in ["id","name","version","type","permissions"] {
            var candidate=base;candidate.removeValue(forKey:key)
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Missing metadata \(key) cancels an incomplete review")
        }
        for id:Any in [""," p1","install1\n",42,String(repeating:"x",count:129)] {
            var candidate=base;candidate["requestId"]=id
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Reject malformed request identity")
        }
        for id in [String(repeating:"a",count:31),String(repeating:"a",count:33),String(repeating:"q",count:32),String(repeating:"A",count:32)] {
            var candidate=base;candidate["id"]=id
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Reject a malformed extension id without silently rewriting it")
        }
        for version in ["","0","1..2","-1","65536","01.2","1.2.3.4.5","1.a"] {
            var candidate=base;candidate["version"]=version
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Reject unsupported extension version \(version.debugDescription)")
        }
        var candidate=base;candidate["version"]="65535.0.1.4"
        check(EngineExtensionConsentRequest(dictionary:candidate)?.version == "65535.0.1.4","Support the native numeric version boundary")
        for name in ["","   ","Name\nForged header","Name\u{2028}Extension ID: forged","Name\u{2029}Version: forged","\u{2066}\u{2067}\u{2068}\u{2069}","\u{200B}",String(repeating:"n",count:1025)] {
            candidate=base;candidate["name"]=name
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Reject empty/unsafe/oversized extension names")
        }
        candidate=base;candidate["name"]=String(repeating:"😀",count:256)
        check(EngineExtensionConsentRequest(dictionary:candidate) != nil,"Name limit counts UTF8 bytes and accepts its exact boundary")
        for name in ["حاجب الإعلانات","拡張機能","🧩 Extension"] {
            candidate=base;candidate["name"]=name
            check(EngineExtensionConsentRequest(dictionary:candidate)?.name == name,"Ordinary localized names remain exact and installable")
        }
        let warnings=["Read data on these sites:\nexample.test\tand another.test","تغيير بيانات الموقع","Duplicate","Duplicate"]
        check(EngineExtensionConsentRequest(dictionary:f.payload("warnings",warnings:warnings))?.warnings == warnings,"Localized multiline warnings and duplicate entries are never dropped or reordered")
        check(EngineExtensionConsentRequest(dictionary:f.payload("none",warnings:[]))?.warnings.isEmpty == true,"Warning-free requests retain their absence without inventing a permission claim")
        for values:Any in [[""],["   "],["hidden\u{0}warning"],Array(repeating:"warn",count:129),[String(repeating:"x",count:16385)],[1],"warn"] {
            candidate=base;candidate["permissions"]=values
            check(EngineExtensionConsentRequest(dictionary:candidate) == nil,"Reject invalid or excessive warning content instead of truncating it")
        }
        let full=Array(repeating:String(repeating:"x",count:2048),count:128)
        check(EngineExtensionConsentRequest(dictionary:f.payload("full",warnings:full))?.warnings == full,"The full262144-byte warning boundary is preserved")
        var tooMuch=full;tooMuch[0]+="x"
        check(EngineExtensionConsentRequest(dictionary:f.payload("large",warnings:tooMuch)) == nil,"The total warning budget rejects excess without partial review")
        candidate=base;candidate["icon"]=["not":"image data"]
        check(EngineExtensionConsentRequest(dictionary:candidate) != nil,"Unused icon metadata is never decoded as untrusted image input")
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("accept",surface:s)
            check(f.lookups == 0 && f.shown.isEmpty && f.replies.isEmpty,"Native callback receipt performs no synchronous target query/UI/reply")
            f.drain();check(f.shown.count == 1 && s.observers.count == 1,"A deferred exact target gets one observed install sheet")
            f.shown[0].1(.install);f.shown[0].1(.cancel)
            check(f.replies.isEmpty,"Install responses also leave native callback delivery")
            f.drain();check(f.replies.count == 1 && f.replies[0].0 == "accept" && f.replies[0].1,"Only an explicit current Install is accepted exactly once")
            check(f.requests.pendingCount == 0 && s.observers.isEmpty,"Accepted consent releases its queue slot and observer")
            f.receive("accept",surface:s);f.drain();check(f.shown.count == 1 && f.replies.count == 1,"Completed duplicate IDs cannot trigger a second installation")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("cancel",surface:s);f.drain();f.shown[0].1(.cancel);f.drain()
            check(f.replies.count == 1 && !f.replies[0].1,"Cancel sends accepted=false")
            s.isPrivate=true;f.receive("private",surface:s);f.drain()
            check(f.replies.last?.0 == "private" && f.replies.last?.1 == false && f.shown.count == 1 && s.observers.isEmpty,"A private page cannot authorize a normal-profile install even with a valid payload")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("early",surface:s);f.requests.dismiss("early");f.drain()
            check(f.lookups == 0 && f.shown.isEmpty && f.replies.isEmpty,"An engine-owned cancellation before lookup leaves no sheet or redundant response")
            f.requests.receive(f.payload("unbound")){nil};f.drain()
            check(f.replies.count == 1 && !f.replies[0].1,"Unanchored consent is cancelled without borrowing a default window/profile")
            f.requests.receive(f.payload("unknown",kind:"other")){f.target(s)};f.drain()
            check(f.replies.last?.0 == "unknown" && f.replies.last?.1 == false && f.shown.isEmpty,"Malformed known-ID requests are cancelled without partial consent UI")
        }
        do {
            let f=ConsentFixture(),a=ConsentSurface(),b=ConsentSurface();f.receive("a1",surface:a);f.receive("a2",surface:a);f.receive("b1",surface:b);f.drain()
            check(f.shown.map{$0.0.requestID} == ["a1","b1"],"Install sheets serialize per native surface while another window proceeds")
            f.shown[0].1(.cancel);f.drain();check(f.shown.map{$0.0.requestID} == ["a1","b1","a2"],"The next same-window review follows FIFO")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();s.available=false;f.receive("wait",surface:s);f.drain()
            check(f.shown.isEmpty && f.requests.pendingCount == 1,"An unrelated sheet queues consent without spinning or dismissing it")
            s.available=true;s.changed();f.drain();check(f.shown.count == 1,"Sheet end resumes the original queued review")
            s.valid=false;s.changed();f.drain();check(f.replies.count == 1 && !f.replies[0].1 && f.cleaned == ["wait"],"Lost page/profile/metadata scope cancels its owned review")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("stale",surface:s);f.drain();s.valid=false;f.shown[0].1(.install);f.drain()
            check(f.replies.count == 1 && !f.replies[0].1,"A stale Install cannot become accepted=true")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.onPresent={f.requests.dismiss("present")};f.receive("present",surface:s);f.drain()
            check(f.cleaned == ["present"] && f.replies.isEmpty && s.observers.isEmpty,"Reentrant dismissal during presenter construction cleans the returned handle")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("cleanup",surface:s);f.drain();f.onCleanup={f.requests.dismiss("cleanup")};f.shown[0].1(.install);f.drain()
            check(f.replies.isEmpty,"Engine dismissal during sheet teardown revokes the outgoing install token")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("query",surface:s);f.drain();var reads=0
            s.onValidate={reads += 1;if reads == 2 {f.requests.dismiss("query")}};f.shown[0].1(.install);f.drain()
            check(f.replies.isEmpty,"Engine dismissal inside final validation cancels the outgoing install token")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();for n in 0..<65{f.receive("cap\(n)",surface:s)}
            f.requests.dismiss("cap64");f.drain()
            check(f.requests.pendingCount == 64 && !f.replies.contains{$0.0 == "cap64"},"Overflow cancellation remains revocable before resolver handoff")
            f.requests.stop();f.drain();check(f.requests.pendingCount == 0 && s.observers.isEmpty && f.replies.count == 64,"Terminal shutdown cancels every accepted queue item and observer")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("dead",surface:s);f.drain();f.alive=false;f.requests.stop();f.drain()
            check(f.replies.isEmpty && f.cleaned == ["dead"],"Run return removes UI without calling a stopped native engine")
        }
        do {
            let f=ConsentFixture(),s=ConsentSurface();f.receive("first",surface:s);f.drain();f.onResolve={f.onResolve=nil;f.receive("second",surface:s)};f.shown[0].1(.install);f.drain()
            check(f.replies.count == 1 && f.shown.map{$0.0.requestID} == ["first","second"],"A synchronous native resolver may enqueue another request without reviving the consumed reply")
        }
        do {
            var actions:[@MainActor () -> Void]=[],visible=false,observing=false
            let surface=ConsentSurface()
            var broker:EngineConsentRequests<EngineExtensionConsentChoice,ConsentSurface>?=EngineConsentRequests(cancellation:.cancel,isReady:{true},isAlive:{true},schedule:{actions.append($0)},resolve:{_,_,_ in})
            broker?.receive(id:"retired",presentation:{_,_ in visible=true;return{visible=false}},locate:{
                EnginePermissionTarget(surface:surface,isPrivate:false,isCurrent:{true},observe:{_ in observing=true;return{observing=false}})
            })
            while !actions.isEmpty{actions.removeFirst()()};broker?.dismiss("retired");broker?.stop();broker=nil
            actions.removeLast()();while !actions.isEmpty{actions.removeFirst()()}
            check(!visible && !observing,"The shared broker independently retires a sheet after terminal drain releases its owner")
        }
        do {
            let expected=ConsentProfile(),other=ConsentProfile(),otr=ConsentProfile()
            let scope=EngineExtensionConsentProfileScope(expected:expected)
            check(scope.matches(page:expected,storeIsPrivate:false,pageIsPrivate:false,destroyed:false),"The exact callback normal profile authorizes the current normal presentation anchor")
            check(!scope.matches(page:other,storeIsPrivate:false,pageIsPrivate:false,destroyed:false),"A different valid normal profile cannot authorize the callback profile's install")
            check(!scope.matches(page:otr,storeIsPrivate:false,pageIsPrivate:true,destroyed:false),"An OTR page paired with its original callback profile is refused")
            check(!scope.matches(page:expected,storeIsPrivate:true,pageIsPrivate:false,destroyed:false),"A private store cannot authorize even an exact normal callback profile")
            check(!scope.matches(page:expected,storeIsPrivate:false,pageIsPrivate:true,destroyed:false),"A normal-looking original wrapper cannot hide private page status")
            check(!scope.matches(page:expected,storeIsPrivate:false,pageIsPrivate:false,destroyed:true) && !scope.matches(page:nil,storeIsPrivate:false,pageIsPrivate:false,destroyed:false),"Destroyed and absent page profiles are refused")
            let f=ConsentFixture(),surface=ConsentSurface()
            var page:ConsentProfile?=other
            f.requests.receive(f.payload("wrong-lookup")) {
                guard scope.matches(page:page,storeIsPrivate:false,pageIsPrivate:false,destroyed:false) else{return nil}
                return f.target(surface)
            }
            f.drain();check(f.shown.isEmpty && f.replies.last?.1 == false,"Production profile scope rejects a different normal profile before lookup publishes UI")
            page=expected
            surface.onValidate={surface.valid=scope.matches(page:page,storeIsPrivate:false,pageIsPrivate:false,destroyed:false)}
            f.receive("late-profile",surface:surface);f.drain();page=other;f.shown[0].1(.install);f.drain()
            check(f.replies.last?.0 == "late-profile" && f.replies.last?.1 == false,"Production profile scope rejects a normal-profile swap during final install validation")
            // The SDK may choose another visible tab of this same profile for a
            // profile-wide manager action; window identity is separately fenced.
            check(scope.matches(page:expected,storeIsPrivate:false,pageIsPrivate:false,destroyed:false),"A same-profile manager presentation anchor does not invent an initiating-document requirement")
        }
        print("Extension consent: \(checks) checks, \(failures) failures");if failures>0{exit(1)}
    }
}
