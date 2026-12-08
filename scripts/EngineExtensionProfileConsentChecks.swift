import Foundation
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    @MainActor final class Profile{}
    @MainActor final class Surface{}
    @MainActor final class Fixture {
        let profile=Profile(),other=Profile(),surface=Surface(),owners=EngineExtensionProfileConsentOwners<Profile,Surface>()
        var valid=true,reads=0,queue:[@MainActor()->Void]=[],shown:[EngineExtensionConsentRequest]=[],answers:[@MainActor(EngineExtensionConsentChoice)->Void]=[],replies:[Bool]=[]
        var observers:[UUID:@MainActor()->Void]=[:]
        lazy var target=EnginePermissionTarget(surface:surface,isPrivate:false,profileName:"Original Profile",isCurrent:{[unowned self] in reads+=1;return valid},observe:{[unowned self] changed in let id=UUID();observers[id]=changed;return{[weak self] in self?.observers.removeValue(forKey:id)}})
        lazy var broker=EngineExtensionConsentRequests<Surface>(isReady:{true},isAlive:{true},schedule:{[unowned self] in queue.append($0)},present:{[unowned self] request,target,answer in
            check(target.surface === surface && target.profileName=="Original Profile","Profile-only consent stays on the exact named operation window")
            shown.append(request);answers.append(answer);return{}
        },resolve:{[unowned self] _,accepted in replies.append(accepted)})
        func request(_ id:String="one",kind:String="install",extensionID:String=String(repeating:"b",count:32))->EngineExtensionConsentRequest {
            EngineExtensionConsentRequest(dictionary:["requestId":id,"id":extensionID,"name":"Native Extension","version":"1.2.3","type":kind,"permissions":["Read and change all data\non all websites","Read history","Read history"]])!
        }
        func receive(_ request:EngineExtensionConsentRequest,profile:Profile?=nil){
            let locator=owners.capture(profile:profile ?? self.profile,request:request)
            broker.receive(["requestId":request.requestID,"id":request.extensionID,"name":request.name,"version":request.version,"type":request.kind.rawValue,"permissions":request.warnings],locate:locator ?? {nil})
        }
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
        func changed(){for changed in Array(observers.values){changed()}}
    }
    @MainActor static func main(){
        do{let f=Fixture();f.receive(f.request());f.flush();check(f.shown.isEmpty && f.replies==[false],"Unowned profile-only callback is refused without finding a focused window")}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);let r=f.request();let reads=f.reads;f.receive(r);check(f.reads==reads && f.shown.isEmpty && f.replies.isEmpty,"Native callback capture reads no SDK, window or target getters");f.flush();check(f.shown==[r] && f.replies.isEmpty && cancel != nil,"Explicit original-profile operation presents exact native identity and complete warnings");f.answers.first?(.install);f.answers.first?(.cancel);f.flush();check(f.replies==[true],"Explicit native Add resolves the profile-only request exactly once");cancel?()}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);f.receive(f.request(),profile:f.other);f.flush();check(f.shown.isEmpty && f.replies==[false],"Another profile cannot borrow a pending installation owner");f.receive(f.request("own"));f.flush();check(f.shown.count==1,"Rejected foreign callback leaves the original operation usable");cancel?();f.flush()}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);let second=f.owners.register(profile:f.profile,target:f.target,kind:.install);check(cancel != nil && second==nil,"Two simultaneous profile-only operations cannot create ambiguous ownership");cancel?()}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);f.receive(f.request());f.flush();f.receive(f.request("second"));f.flush();check(f.shown.count==1 && f.replies==[false],"One explicit operation cannot lend its window to a second native request");cancel?();f.flush();check(f.replies==[false,false] && f.observers.isEmpty,"Operation cancellation revokes its sheet, reply and observations");f.answers.first?(.install);f.flush();check(f.replies==[false,false],"A late Add after operation cancellation cannot install")}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);let locator=f.owners.capture(profile:f.profile,request:f.request());cancel?();let replacement=f.owners.register(profile:f.profile,target:f.target,kind:.install);check(locator?()==nil && replacement != nil,"A stale captured locator never rebinds to a later installation");replacement?()}
        do{let f=Fixture();let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.install);f.receive(f.request());f.flush();f.valid=false;f.changed();f.flush();check(f.replies==[false] && f.observers.isEmpty,"Original-profile authority loss cancels profile-only consent");cancel?()}
        do{let f=Fixture();let id=String(repeating:"b",count:32);let cancel=f.owners.register(profile:f.profile,target:f.target,kind:.reEnable,extensionID:id);f.receive(f.request(kind:"re-enable",extensionID:String(repeating:"c",count:32)));f.flush();check(f.shown.isEmpty && f.replies==[false],"A re-enable owner cannot approve a different extension");f.receive(f.request("right",kind:"re-enable"));f.flush();check(f.shown.count==1,"The exact re-enable request uses its original operation owner");cancel?();f.flush()}
        do{let f=Fixture();let privateTarget=EnginePermissionTarget(surface:f.surface,isPrivate:true,profileName:"Private",isCurrent:{true},observe:{_ in {}});check(f.owners.register(profile:f.profile,target:privateTarget,kind:.install)==nil,"Private profile operations cannot own persistent installation consent");let unnamed=EnginePermissionTarget(surface:f.surface,isPrivate:false,isCurrent:{true},observe:{_ in {}});check(f.owners.register(profile:f.profile,target:unnamed,kind:.install)==nil,"An unnamed owner cannot create ambiguous persistent consent")}
        print("Profile-only extension consent: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
