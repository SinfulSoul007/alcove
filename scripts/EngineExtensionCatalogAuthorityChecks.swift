import Foundation
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    @MainActor final class Profile {}
    @MainActor final class Fixture {
        let profile=Profile()
        var queue:[@MainActor()->Void]=[],allowed=true,sourceValid=true,nativeCalls=0,invocations=0,replies=0,cancels=0
        var onSourceCheck:(@MainActor()->Void)?,onPrepare:(@MainActor()->Void)?
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original",isCurrent:{[weak self] in self?.sourceValid==true})!
        lazy var target=EnginePermissionTarget(surface:scope,isPrivate:false,isCurrent:{[weak self] in
            guard let self else{return false};self.onSourceCheck?();return self.sourceValid
        },observe:{_ in {}})
        lazy var client=EngineExtensionCatalogRequests<Profile>(isReady:{true},schedule:{[weak self] in self?.queue.append($0)},startTimeout:{_ in {}},invoke:{[weak self] scope,answer in
            guard let self else{return {}};self.invocations+=1;self.onPrepare?()
            // This is the production transport contract: validate its actual
            // scope capability after preparing C arguments and before dispatch.
            guard scope.isCurrent() else{answer(.failure(.cancelled));return {}}
            self.nativeCalls+=1;answer(.failure(.unavailable));return{[weak self] in self?.cancels+=1}
        })
        func start(){_ = client.load(target:target,isCurrent:{[weak self] in self?.allowed==true},complete:{[weak self] _ in self?.replies+=1})}
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
    }
    @MainActor static func main(){
        do {let f=Fixture();f.start();f.allowed=false;f.flush();check(f.nativeCalls==0 && f.invocations==0 && f.replies==1,"Expired original request refuses a delayed native broker drain")}
        do {let f=Fixture();f.onSourceCheck={[weak f] in f?.allowed=false};f.start();f.flush();check(f.nativeCalls==0 && f.replies==1,"Source getter returning true after anchor revocation cannot reach native dispatch")}
        do {let f=Fixture();f.onPrepare={[weak f] in f?.allowed=false};f.start();f.flush();check(f.invocations==1 && f.nativeCalls==0 && f.replies==1,"Final scope capability includes cancellation during native argument preparation")}
        do {let f=Fixture();f.start();f.sourceValid=false;f.flush();check(f.nativeCalls==0 && f.replies==1,"Original target is retained rather than recaptured from a later valid page")}
        do {let f=Fixture();f.start();f.flush();check(f.nativeCalls==1 && f.replies==1 && f.cancels==1,"A live original source dispatches once and retires its native handle")}
        print("Catalog action authority: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
