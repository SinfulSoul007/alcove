import Foundation
import BrowserCore

private func catalogID(_ number:Int) -> String {
    var value=number,bytes=[UInt8](repeating:97,count:32)
    for index in 0..<32 {bytes[index]=97+UInt8(value%16);value/=16}
    return String(bytes:bytes,encoding:.utf8)!
}
private func catalogEntry(_ number:Int=1) -> [String:Any] {
    ["id":catalogID(number),"name":"Example Extension","version":"1.2.3","description":"Description\nwith details","enabled":true,"state":"ENABLED","location":"FROM_STORE","incognito":false,"fileAccess":false,"userScriptsAvailable":true,"userScripts":false,"pinned":true,"pinnedIndex":0,"mayModify":true,"blockedByPolicy":false,"permissions":["Read data\non websites","Repeated","Repeated"],"sites":["https://example.test/*"],"errors":[],"siteAccess":"ON_CLICK","optionsUrl":"chrome-extension://"+catalogID(number)+"/options.html","homepageUrl":NSNull(),"path":NSNull(),"icon":["ignored":"not decoded"]]
}
private func catalogData(_ rows:[[String:Any]]) -> Data {try! JSONSerialization.data(withJSONObject:["extensions":rows])}
private final class CatalogCounter:@unchecked Sendable {
    private let lock=NSLock();private var values:[Result<Data,EngineExtensionCatalogFailure>]=[]
    func append(_ value:Result<Data,EngineExtensionCatalogFailure>) {lock.lock();values.append(value);lock.unlock()}
    var results:[Result<Data,EngineExtensionCatalogFailure>] {lock.lock();defer{lock.unlock()};return values}
}
private func raceCatalogToken(_ tokens:EngineServiceReplyTokens,_ token:UInt,cancelling:Bool=false) {
    let group=DispatchGroup()
    for index in 0..<100 {
        group.enter();DispatchQueue.global().async {
            if cancelling && index%2 == 0 {tokens.cancel(token)} else {tokens.take(token)?(.success(Data()))}
            group.leave()
        }
    }
    group.wait()
}
private func deliverCatalogOffThread(_ tokens:EngineServiceReplyTokens,_ token:UInt) {
    let group=DispatchGroup();group.enter()
    DispatchQueue.global().async {"{\"extensions\":[]}".withCString{tokens.receive(token,bytes:$0)};group.leave()}
    group.wait()
}
@MainActor private func decodeCatalogNow(_ data:Data,_ reply:@escaping @MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void) -> @MainActor()->Void {
    do{reply(.success(try EngineExtensionCatalog(data:data)))}catch{reply(.failure(error as? EngineExtensionCatalogFailure ?? .invalidReply))}
    return {}
}
@MainActor private func catalogEventually(_ predicate:()->Bool) async -> Bool {
    for _ in 0..<1000 {if predicate(){return true};try? await Task.sleep(for:.milliseconds(5))}
    return predicate()
}
@MainActor private final class CatalogProfile {}
@MainActor private final class CatalogFixture {
    var ready=true,valid=true,scopeValid=true,canPresent=true,isPrivate=false,transportMissing=false,lookups=0,cleanups=0,deadlinesCancelled=0
    var actions:[@MainActor()->Void]=[],deadlines:[@MainActor()->Void]=[]
    var observers:[UUID:@MainActor()->Void]=[:]
    var calls:[(EngineExtensionCatalogScope<CatalogProfile>,@MainActor(EngineExtensionCatalogReply)->Void)]=[]
    var outputs:[Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>]=[]
    var pauseDecode=false,decodeCancels=0
    var decoding:[@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void]=[]
    var onInvoke:(@MainActor()->Void)?,onCleanup:(@MainActor()->Void)?,onValidate:(@MainActor()->Void)?,onReady:(@MainActor()->Void)?
    let profile=CatalogProfile()
    lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/profiles/exact",isCurrent:{[weak self] in self?.scopeValid == true})!
    lazy var requests=EngineExtensionCatalogRequests<CatalogProfile>(isReady:{self.onReady?();return self.ready},schedule:{self.actions.append($0)},startTimeout:{callback in
        self.deadlines.append(callback);return{self.deadlinesCancelled += 1}
    },invoke:{scope,reply in
        if self.transportMissing{return nil}
        self.calls.append((scope,reply));self.onInvoke?();return{self.cleanups += 1;self.onCleanup?()}
    },decode:{data,reply in
        if self.pauseDecode{self.decoding.append(reply)}else{_ = decodeCatalogNow(data,reply)}
        return{self.decodeCancels += 1}
    })
    func target() -> EngineExtensionCatalogRequests<CatalogProfile>.Target {
        EnginePermissionTarget(surface:scope,isPrivate:isPrivate,isCurrent:{self.onValidate?();return self.valid},canPresent:{self.canPresent},observe:{callback in
            let id=UUID();self.observers[id]=callback;return{self.observers.removeValue(forKey:id)}
        })
    }
    @discardableResult func load() -> @MainActor()->Void {requests.load(locate:{self.lookups += 1;return self.target()},complete:{self.outputs.append($0)})}
    func drain(){var count=0;while !actions.isEmpty && count<1000 {count += 1;actions.removeFirst()()};precondition(actions.isEmpty)}
    func changed(){for callback in Array(observers.values){callback()}}
}
@main struct EngineExtensionCatalogChecks {
    @MainActor static func main() async {
        var checks=0,failures=0
        func check(_ pass:Bool,_ name:String){checks += 1;if !pass{failures += 1};print("\(pass ? "PASS":"FAIL"): \(name)")}
        func invalid(_ data:Data)->Bool {(try? EngineExtensionCatalog(data:data)) == nil}
        let row=catalogEntry(),data=catalogData([row]),catalog=try? EngineExtensionCatalog(data:data),entry=catalog?.entries.first
        check(entry?.id == catalogID(1) && entry?.name == "Example Extension" && entry?.version == "1.2.3","Native catalog identity/version remain exact")
        check(entry?.enabled == true && entry?.state == "ENABLED" && entry?.location == "FROM_STORE" && entry?.pinned == true && entry?.pinnedIndex == 0,"Native state and pin order are represented directly")
        check(entry?.incognito == false && entry?.fileAccess == false && entry?.userScriptsAvailable == true && entry?.userScripts == false && entry?.mayModify == true && entry?.blockedByPolicy == false,"Private/access/policy metadata preserves every boolean")
        check(entry?.permissions == ["Read data\non websites","Repeated","Repeated"] && entry?.sites == ["https://example.test/*"] && entry?.errors == [] && entry?.description == "Description\nwith details","Multiline/duplicate metadata arrays and description preserve exact order/text")
        check(entry?.optionsURL == "chrome-extension://"+catalogID(1)+"/options.html" && entry?.homepageURL == nil && entry?.path == nil && entry?.siteAccess == "ON_CLICK","Nullable optional metadata stays distinct from supplied text")
        var other=catalogEntry(2);other["pinnedIndex"]=5;other["state"]="FUTURE_STATE";other["location"]="FUTURE_LOCATION";other["siteAccess"]="FUTURE_ACCESS"
        check((try? EngineExtensionCatalog(data:catalogData([other,row])))?.entries.map(\.id) == [catalogID(2),catalogID(1)],"Native row order and unknown state/location/access values survive without inventing enabled status")
        other["pinned"]=false;other.removeValue(forKey:"pinnedIndex");other["enabled"]=false;other["path"]="/an/opaque/path";other["homepageUrl"]="https://example.test/"
        check((try? EngineExtensionCatalog(data:catalogData([other])))?.entries.first?.path == "/an/opaque/path","Unpinned disabled entries and nonnull opaque paths remain inspectable")
        check((try? EngineExtensionCatalog(data:catalogData([])))?.entries.isEmpty == true,"An actually empty installed registry is accepted")
        for key in ["id","name","version","description","enabled","state","location","incognito","fileAccess","userScriptsAvailable","userScripts","pinned","mayModify","blockedByPolicy","permissions","sites","errors","siteAccess","optionsUrl","homepageUrl","path"] {
            var broken=row;broken.removeValue(forKey:key)
            check(invalid(catalogData([broken])),"Missing field \(key) cannot produce a partial installed registry")
        }
        for (key,value) in [("id",String(repeating:"q",count:32)),("name","Name\u{2028}forged row"),("name","\u{2066}\u{2069}"),("version","1.0\nForged identity row"),("name",String(repeating:"n",count:1025)),("description",String(repeating:"d",count:65537)),("state",String(repeating:"s",count:129)),("optionsUrl",String(repeating:"u",count:8193)),("path",String(repeating:"p",count:32769))] {
            var broken=row;broken[key]=value;check(invalid(catalogData([broken])),"Unsafe or excessive \(key) rejects the complete catalog")
        }
        for key in ["enabled","incognito","fileAccess","userScriptsAvailable","userScripts","pinned","mayModify","blockedByPolicy"] {
            var broken=row;broken[key]=1;check(invalid(catalogData([broken])),"JSON number cannot impersonate boolean \(key)")
        }
        for value:Any in [true,-1,4096,0.5,"0",NSNull()] {
            var broken=row;broken["pinnedIndex"]=value;check(invalid(catalogData([broken])),"Pin order must be a bounded JSON integer")
        }
        var broken=row;broken["pinned"]=false
        check(invalid(catalogData([broken])),"An unpinned row cannot carry an ambiguous pin index")
        broken=row;broken.removeValue(forKey:"pinnedIndex")
        check(invalid(catalogData([broken])),"Pinned rows require their actual pin index")
        check(invalid(catalogData([row,row])),"Duplicate extension identities cannot be merged or dropped")
        other=catalogEntry(2)
        check(invalid(catalogData([row,other])),"Duplicate pin indexes cannot imply a fabricated native toolbar order")
        for key in ["permissions","sites","errors"] {
            broken=row;broken[key]=Array(repeating:"x",count:2049);check(invalid(catalogData([broken])),"Excess \(key) entries reject without truncation")
            broken=row;broken[key]=[String(repeating:"x",count:16385)];check(invalid(catalogData([broken])),"Excess \(key) text rejects without truncation")
            broken=row;broken[key]=[42];check(invalid(catalogData([broken])),"Nontext \(key) entries cannot disappear")
        }
        var many=(0..<4096).map{number -> [String:Any] in var value=catalogEntry(number);value["pinned"]=false;value.removeValue(forKey:"pinnedIndex");return value}
        check((try? EngineExtensionCatalog(data:catalogData(many)))?.entries.count == 4096,"The4096-entry boundary retains every installed extension")
        many.append(catalogEntry(4096));check(invalid(catalogData(many)),"An excessive catalog rejects as a whole")
        for raw in ["[]","{}","{\"extensions\":{}}","{\"extensions\":[{}]}","{\"extensions\":[],\"error\":true}"] {check(invalid(Data(raw.utf8)),"Malformed top-level reply \(raw) cannot mean an empty registry")}
        check(invalid(Data([0xff,0xfe,0xfd])),"Invalid wire UTF8 is not repaired into trusted metadata")
        do { _ = try EngineExtensionCatalog(data:Data("{\"error\":\"profile not loaded\"}".utf8));check(false,"Native service failures remain errors") }
        catch {check(error as? EngineExtensionCatalogFailure == .engine("profile not loaded"),"Native service failures remain errors")}
        for path in ["","relative","/has\u{0}nul",String(repeating:"/",count:32769)] {check(EngineExtensionCatalogScope(profile:CatalogProfile(),directory:path,isCurrent:{true}) == nil,"Invalid service scope directories never reach a native function")}
        do {
            let f=CatalogFixture();_ = f.load();check(f.calls.isEmpty && f.lookups == 0 && f.outputs.isEmpty,"Receiving a query performs no synchronous native lookup/invoke/result")
            f.drain();check(f.calls.count == 1 && f.calls[0].0.profile === f.profile && f.observers.count == 1,"A deferred query uses the exact profile object and observes its original scope")
            f.calls[0].1(.data(data));f.calls[0].1(.failure(.unavailable));check(f.outputs.isEmpty,"Even a synchronous native result leaves its callback stack")
            f.drain();check(f.outputs.count == 1 && (try? f.outputs[0].get())?.entries.first?.id == catalogID(1),"The first current native result completes exactly once")
            check(f.cleanups == 1 && f.deadlinesCancelled == 1 && f.observers.isEmpty && f.requests.pendingCount == 0,"Success removes deadline, native token and observation")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.isPrivate=true;_ = f.load();f.drain();check(f.calls.isEmpty && f.outputs == [.failure(.cancelled)],"Private sources cannot query a normal-profile extension registry")
            _ = f.requests.load(locate:{nil},complete:{f.outputs.append($0)});f.drain();check(f.calls.isEmpty && f.outputs.count == 2,"An unbound source cannot borrow a default profile")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();let cancel=f.load();cancel();f.drain();check(f.lookups == 0 && f.calls.isEmpty && f.outputs == [.failure(.cancelled)],"Cancellation before lookup reports once and performs no native work")
            cancel();f.drain();check(f.outputs.count == 1,"Repeated caller cancellation cannot complete twice")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();let cancel=f.load();f.drain();cancel();f.drain();f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.cleanups == 1 && f.observers.isEmpty,"A late native reply after cancellation cannot restore a retired result")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.valid=false;f.changed();f.drain();f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.cleanups == 1,"Source replacement/window close/profile revocation cancels an outstanding query")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.onCleanup={f.valid=false};f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)],"Native cleanup cannot publish metadata after revoking the original source")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.deadlines[0]();f.drain();f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.timedOut)] && f.cleanups == 1 && f.observers.isEmpty,"A deadline retires native work and rejects a later reply")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.onInvoke={f.requests.stop()};_ = f.load();f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.cleanups == 1 && f.observers.isEmpty,"Reentrant shutdown during native invocation cleans its returned cancellation handle")
        }
        do {
            let f=CatalogFixture();for _ in 0..<65{_ = f.load()};f.drain()
            check(f.outputs == [.failure(.busy)] && f.requests.pendingCount == 64,"The query budget rejects excess before retaining an unbounded completion table")
            f.ready=false;f.requests.stop();f.drain();check(f.outputs.count == 65 && f.outputs.filter{$0 == .failure(.cancelled)}.count == 64 && f.observers.isEmpty,"Engine shutdown still completes host UI cancellations and releases all64 requests")
            _ = f.load();f.drain();check(f.outputs.last == .failure(.unavailable) && f.calls.count == 64,"A stopped catalog service performs no new native call")
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.calls[0].1(.data(Data("{}".utf8)));f.drain()
            check(f.outputs == [.failure(.invalidReply)],"A malformed native result cannot appear as successful empty metadata")
            f.requests.stop();f.drain()
        }
        do {
            var queue:[@MainActor()->Void]=[],calls:[@MainActor(EngineExtensionCatalogReply)->Void]=[],cleaned=0,results:[Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>]=[]
            let scope=EngineExtensionCatalogScope(profile:CatalogProfile(),directory:"/exact",isCurrent:{true})!
            var client:EngineExtensionCatalogRequests<CatalogProfile>?=EngineExtensionCatalogRequests(isReady:{true},schedule:{queue.append($0)},startTimeout:{_ in {}},invoke:{_,answer in calls.append(answer);return{cleaned += 1}},decode:decodeCatalogNow)
            weak var observed=client
            _ = client?.load(locate:{EnginePermissionTarget(surface:scope,isPrivate:false,isCurrent:{true},observe:{_ in {}})},complete:{results.append($0)})
            while !queue.isEmpty{queue.removeFirst()()};client=nil
            for _ in 0..<100 {await Task.yield();while !queue.isEmpty{queue.removeFirst()()};if !results.isEmpty{break}}
            check(observed == nil && cleaned == 1 && results == [.failure(.cancelled)],"Dropping the client schedules independent terminal cleanup and UI cancellation");observed=nil
        }
        do {
            let f=CatalogFixture();f.ready=false;_ = f.load();f.drain()
            check(f.calls.isEmpty && f.outputs == [.failure(.cancelled)],"A not-ready engine never receives a catalog call")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.onInvoke={f.calls.last?.1(.data(data))};_ = f.load();f.drain()
            check(f.outputs.count == 1 && f.cleanups == 1 && f.deadlinesCancelled == 1,"A synchronous native reply is safe before its cancellation handle returns")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();let cancel=f.load();f.drain();f.onValidate={cancel()};f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.cleanups == 1,"Caller cancellation from final scope validation revokes the outgoing UI result")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.onCleanup={f.onCleanup=nil;_ = f.load()};f.calls[0].1(.data(data));f.drain()
            check(f.outputs.count == 1 && f.calls.count == 2 && f.requests.pendingCount == 1,"Native teardown can submit a new query without replacing the retiring completion")
            f.calls[1].1(.failure(.unavailable));f.drain()
            check(f.outputs.count == 2 && f.outputs.last == .failure(.unavailable),"The reentrant query retains its independent exact result")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.scopeValid=false;_ = f.load();f.drain()
            check(f.calls.isEmpty && f.outputs == [.failure(.cancelled)],"A revoked native profile capability cannot borrow a still-current window target")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();let cancel=f.load();var wouldInvoke=false
            f.onInvoke={cancel();wouldInvoke=f.calls[0].0.isCurrent()};f.drain()
            check(!wouldInvoke && f.outputs == [.failure(.cancelled)] && f.cleanups == 1,"Per-query authority becomes false when cancellation reenters native argument preparation")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.scopeValid=false;f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)],"A revoked native profile capability cannot publish data through an otherwise-current target")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.canPresent=false;_ = f.load();f.drain()
            check(f.calls.count == 1 && f.deadlines.count == 1,"A metadata read starts its own deadline without waiting for a window sheet")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.transportMissing=true;_ = f.load();f.drain()
            check(f.calls.isEmpty && f.outputs == [.failure(.unavailable)] && f.deadlines.isEmpty && f.observers.isEmpty,"A missing native service export fails once without retaining a token or deadline")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();f.calls[0].1(.data(Data("{\"error\":\"profile not loaded\"}".utf8)));f.drain()
            check(f.outputs == [.failure(.engine("profile not loaded"))],"A scoped native registry error reaches its own UI request without becoming an empty success")
            f.requests.stop();f.drain()
        }
        do {
            var display=catalogEntry(2);display["version"]="1.0 beta";display["pinnedIndex"]=1
            check((try? EngineExtensionCatalog(data:catalogData([row,display])))?.entries.map(\.version) == ["1.2.3","1.0 beta"],"One valid manifest version_name cannot hide a profile's entire catalog")
        }
        for rawNumber in ["1.00000000000000001","1e-999"] {
            let normal=String(data:catalogData([row]),encoding:.utf8)!
            precondition(normal.contains("\"pinnedIndex\":0"))
            let wire=normal.replacingOccurrences(of:"\"pinnedIndex\":0",with:"\"pinnedIndex\":"+rawNumber)
            check(invalid(Data(wire.utf8)),"A raw fractional/exponent pin number cannot round into a native integer index")
        }
        do {
            var actions:[@MainActor()->Void]=[],answer:(@MainActor(EngineExtensionCatalogReply)->Void)?,results:[Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>]=[]
            let scope=EngineExtensionCatalogScope(profile:CatalogProfile(),directory:"/exact",isCurrent:{true})!
            var owner:EngineExtensionCatalogRequests<CatalogProfile>?=EngineExtensionCatalogRequests(isReady:{true},schedule:{actions.append($0)},startTimeout:{_ in {}},invoke:{_,reply in answer=reply;return {}},decode:decodeCatalogNow)
            weak var observed=owner
            _ = owner?.load(locate:{EnginePermissionTarget(surface:scope,isPrivate:false,isCurrent:{true},observe:{_ in {}})},complete:{results.append($0)})
            while !actions.isEmpty{actions.removeFirst()()}
            answer?(.data(data));owner=nil
            check(observed == nil,"The queued-result regression actually releases its last client reference");observed=nil
            while !actions.isEmpty{actions.removeFirst()()}
            check(results == [.failure(.cancelled)],"A result queued before client deinit cannot publish success after its owner is gone")
        }
        do {
            let f=CatalogFixture();_ = f.load();f.drain();var finalReads=0
            f.onCleanup={f.onReady={finalReads += 1;if finalReads == 4{f.requests.stop()}}}
            f.calls[0].1(.data(data));f.drain()
            check(f.outputs == [.failure(.cancelled)],"Stop reentering the last readiness read revokes the catalog handoff")
        }
        do {
            var actions:[@MainActor()->Void]=[],answer:(@MainActor(Bool)->Void)?,results:[Bool]=[],retired=false,readyReads=0
            var broker:EngineConsentRequests<Bool,NSObject>!
            broker=EngineConsentRequests(cancellation:false,isReady:{if retired{readyReads += 1;if readyReads == 2{broker.stop()}};return true},isAlive:{true},schedule:{actions.append($0)},resolve:{_,choice,_ in results.append(choice)})
            let surface=NSObject()
            broker.receive(id:"late-stop",presentation:{_,reply in answer=reply;return{retired=true}},locate:{EnginePermissionTarget(surface:surface,isPrivate:false,isCurrent:{true},observe:{_ in {}})})
            while !actions.isEmpty{actions.removeFirst()()};answer?(true)
            while !actions.isEmpty{actions.removeFirst()()}
            check(results == [false],"Shared consent cannot accept when its final ready query synchronously stops the broker")
            broker.stop();broker=nil
        }
        do {
            let f=CatalogFixture();f.pauseDecode=true;let cancel=f.load();f.drain();f.calls[0].1(.data(data));f.drain()
            check(f.outputs.isEmpty && f.observers.count == 1 && f.cleanups == 0 && f.deadlinesCancelled == 0,"A decoding query retains source observation, native cleanup and its deadline until terminal delivery")
            cancel();f.drain();f.decoding[0](.success(try! EngineExtensionCatalog(data:data)));f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.decodeCancels == 1 && f.cleanups == 1 && f.observers.isEmpty,"Cancellation during background decoding retires the original query before a late parsed result")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.pauseDecode=true;_ = f.load();f.drain();f.calls[0].1(.data(data));f.drain()
            f.valid=false;f.changed();f.drain();f.decoding[0](.success(try! EngineExtensionCatalog(data:data)));f.drain()
            check(f.outputs == [.failure(.cancelled)] && f.decodeCancels == 1,"Page/profile replacement during decoding cannot publish to the old browser target")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.pauseDecode=true;_ = f.load();f.drain();f.calls[0].1(.data(data));f.drain();f.deadlines[0]();f.drain()
            f.decoding[0](.success(try! EngineExtensionCatalog(data:data)));f.drain()
            check(f.outputs == [.failure(.timedOut)] && f.decodeCancels == 1,"The native query deadline remains effective throughout decoding")
            f.requests.stop();f.drain()
        }
        do {
            let f=CatalogFixture();f.pauseDecode=true;_ = f.load();f.drain();f.calls[0].1(.data(data));f.drain();f.decoding[0](.success(try! EngineExtensionCatalog(data:data)));f.valid=false;f.drain()
            check(f.outputs == [.failure(.cancelled)],"Scope is rechecked after parsing and before queued UI publication")
            f.requests.stop();f.drain()
        }
        do {
            let gate=DispatchSemaphore(value:0),started=CatalogCounter(),finished=CatalogCounter()
            let decoder=EngineExtensionCatalogDecoder(maximumPending:2,workers:1,parse:{input in
                started.append(.success(Data([Thread.isMainThread ? 1:0])));gate.wait()
                defer{finished.append(.success(Data()))}
                return try EngineExtensionCatalog(data:input)
            })
            var results:[Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>]=[]
            let first=decoder.decode(data:data){results.append($0)}
            let didStart=await catalogEventually{started.results.count == 1}
            let second=decoder.decode(data:data){results.append($0)}
            _ = decoder.decode(data:data){results.append($0)}
            check(didStart && started.results == [.success(Data([0]))],"Actual decoding work starts off MainActor while the browser actor remains responsive")
            check(decoder.pendingCount == 2 && results == [.failure(.busy)],"The background decoder bounds queued/running/completed work instead of spawning unbounded tasks")
            first();second();gate.signal()
            let didFinish=await catalogEventually{finished.results.count == 1}
            check(didFinish && decoder.pendingCount == 0 && results == [.failure(.busy)],"Cancelling queued/running decode work releases callback state and suppresses stale publication")
            var success:Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>?,onMain=false
            _ = decoder.decode(data:data){success=$0;onMain=Thread.isMainThread};gate.signal()
            let delivered=await catalogEventually{success != nil}
            check(delivered && onMain && (try? success?.get())?.entries.count == 1 && decoder.pendingCount == 0,"The real decoder returns typed metadata on MainActor after background parsing")
        }
        do {
            var actions:[@MainActor()->Void]=[],answer:(@MainActor(Bool)->Void)?,results:[Bool]=[],retired=false,reads=0
            var broker:EngineConsentRequests<Bool,NSObject>!
            broker=EngineConsentRequests(cancellation:false,isReady:{true},isAlive:{if retired{reads += 1;if reads == 2{broker.stop()}};return true},schedule:{actions.append($0)},resolve:{_,choice,_ in results.append(choice)})
            let surface=NSObject()
            broker.receive(id:"last-alive",presentation:{_,reply in answer=reply;return{retired=true}},locate:{EnginePermissionTarget(surface:surface,isPrivate:false,isCurrent:{true},observe:{_ in {}})})
            while !actions.isEmpty{actions.removeFirst()()};answer?(true);while !actions.isEmpty{actions.removeFirst()()}
            check(results == [false],"Shared consent cannot accept when the resolver's final alive query synchronously stops the broker")
            broker.stop();broker=nil
        }
        let tokens=EngineServiceReplyTokens.shared,counter=CatalogCounter()
        check(tokens.pendingCount == 0,"Native callback token table starts without retained work")
        let token=tokens.register{counter.append($0)}!
        data.withUnsafeBytes {buffer in
            var bytes=Array(buffer.bindMemory(to:UInt8.self));bytes.append(0)
            bytes.withUnsafeBufferPointer{pointer in tokens.receive(token,bytes:UnsafeRawPointer(pointer.baseAddress!).assumingMemoryBound(to:CChar.self))}
        }
        tokens.receive(token,bytes:nil)
        check(counter.results == [.success(data)] && tokens.pendingCount == 0,"A native C reply copies its ephemeral bytes once and ignores duplicate callbacks")
        let cancelled=tokens.register{counter.append($0)}!;tokens.cancel(cancelled)
        let next=tokens.register{counter.append($0)}!
        tokens.receive(cancelled,bytes:nil)
        check(next != cancelled && tokens.pendingCount == 1 && counter.results.count == 1,"Retired context integers are never recycled into another request")
        tokens.cancel(next)
        let nilToken=tokens.register{counter.append($0)}!;tokens.receive(nilToken,bytes:nil)
        check(counter.results.last == .failure(.invalidReply),"A null native reply remains an explicit wire failure")
        let emptyToken=tokens.register{counter.append($0)}!;"".withCString{tokens.receive(emptyToken,bytes:$0)}
        check(counter.results.last == .failure(.invalidReply),"An empty native C reply is not an empty registry")
        var huge=[CChar](repeating:97,count:32*1024*1024+2);huge[32*1024*1024]=0
        let boundary=tokens.register{counter.append($0)}!;huge.withUnsafeBufferPointer{tokens.receive(boundary,bytes:$0.baseAddress)}
        check((try? counter.results.last?.get())?.count == 32*1024*1024,"The32MiB native reply boundary is copied in full")
        huge[32*1024*1024]=97;huge[32*1024*1024+1]=0
        let excess=tokens.register{counter.append($0)}!;huge.withUnsafeBufferPointer{tokens.receive(excess,bytes:$0.baseAddress)}
        check(counter.results.last == .failure(.tooLarge),"An oversized C reply fails before allocating a partial result")
        let raceCounter=CatalogCounter(),race=tokens.register{raceCounter.append($0)}!
        raceCatalogToken(tokens,race)
        check(raceCounter.results.count == 1 && tokens.pendingCount == 0,"Concurrent native callbacks atomically consume one exact reply token")
        let cancellationRace=CatalogCounter(),racing=tokens.register{cancellationRace.append($0)}!
        raceCatalogToken(tokens,racing,cancelling:true)
        check(cancellationRace.results.count <= 1 && tokens.pendingCount == 0,"Concurrent cancellation and reply take cannot consume a later context or complete twice")
        let reentrant=CatalogCounter(),reentrantToken=tokens.register{value in
            reentrant.append(value)
            if let nested=tokens.register({reentrant.append($0)}) {tokens.take(nested)?(.success(Data([1])))}
        }!
        tokens.take(reentrantToken)?(.success(Data([0])))
        check(reentrant.results == [.success(Data([0])),.success(Data([1]))] && tokens.pendingCount == 0,"Native reply handlers can synchronously register another query outside the token lock")
        let offThread=CatalogCounter(),offThreadToken=tokens.register{offThread.append($0)}!
        deliverCatalogOffThread(tokens,offThreadToken)
        check(offThread.results == [.success(Data("{\"extensions\":[]}".utf8))] && tokens.pendingCount == 0,"An off-thread native callback copies its temporary C buffer before returning")
        var held:[UInt]=[];for _ in 0..<64{held.append(tokens.register({_ in})!)}
        check(tokens.register{_ in} == nil && tokens.pendingCount == 64,"Raw native callback retention is globally bounded at64")
        held.forEach(tokens.cancel)
        check(tokens.pendingCount == 0,"Cancelling every raw call leaves no native context allocation behind")
        print("Extension catalog: \(checks) checks, \(failures) failures")
        if failures != 0 {exit(1)}
    }
}
