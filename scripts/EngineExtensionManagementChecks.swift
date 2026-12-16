import Foundation
import CoreFoundation
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id=String(repeating:"a",count:32)
    static func catalog(enabled:Bool=true,modifiable:Bool=true,blocked:Bool=false,userScriptsAvailable:Bool=false,userScripts:Bool=false,
                        fileAccess:Bool=false,privateAccess:Bool=false,path:String?=nil,version:String="1") throws -> EngineExtensionCatalog {
        let row:[String:Any] = ["id":id,"name":"Sample","version":version,"description":"Test extension","state":enabled ? "enabled":"disabled","location":"internal","enabled":enabled,"incognito":privateAccess,"fileAccess":fileAccess,"userScriptsAvailable":userScriptsAvailable,"userScripts":userScripts,"pinned":false,"mayModify":modifiable,"blockedByPolicy":blocked,"permissions":["tabs"],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":path as Any? ?? NSNull()]
        return try EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":[row]]))
    }
    @MainActor final class Profile {}
    @MainActor final class Fixture {
        let profile=Profile()
        var valid=true,ready=true,queue:[@MainActor()->Void]=[],deadlines:[@MainActor()->Void]=[]
        var loads=0,mutations:[EngineExtensionManagementCommand]=[],cancels=0,changes=0
        var loadReply:EngineExtensionManagementSession<Profile>.CatalogCompletion?
        var mutationReply:EngineExtensionManagementSession<Profile>.MutationCompletion?
        var loadGate:(@MainActor()->Bool)?,mutationGate:(@MainActor()->Bool)?
        var managementLifetime:EngineExtensionManagementLifetime?
        var onChange:(@MainActor()->Void)?,syncLoad:EngineExtensionCatalog?,syncMutation=false,reenterOnCancel=false
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original/profile",isCurrent:{[weak self] in guard let self else{return false};return self.managementLifetime?.isCurrent({self.valid}) ?? self.valid})!
        lazy var session=EngineExtensionManagementSession(scope:scope,isReady:{[weak self] in self?.ready==true},schedule:{[weak self] in self?.queue.append($0)},startTimeout:{[weak self] expiry in self?.deadlines.append(expiry);return {}},load:{[weak self] scope,gate,answer in
            guard let self else{return {}};precondition(scope.profile === self.profile && scope.directory=="/original/profile")
            self.loads+=1;self.loadReply=answer;self.loadGate=gate
            if let value=self.syncLoad{answer(.success(value))}
            return{[weak self] in self?.cancels+=1}
        },mutate:{[weak self] scope,command,gate,answer in
            guard let self else{return {}};precondition(scope.profile === self.profile)
            self.mutations.append(command);self.mutationReply=answer;self.mutationGate=gate
            if self.syncMutation{answer(.success(()))}
            return{[weak self] in guard let self else{return};self.cancels+=1;if self.reenterOnCancel{answer(.success(()))}}
        },changed:{[weak self] in guard let self else{return};self.changes+=1;self.onChange?()})
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
        func load(_ value:EngineExtensionCatalog){session.refresh();flush();loadReply?(.success(value))}
    }
    @MainActor static func main() async throws {
        let commands:[(EngineExtensionManagementCommand,String)]=[(.setEnabled(id,false),"enabled"),(.setPinned(id,true),"options"),(.reload(id),"id"),(.uninstall(id),"id")]
        for(command,key) in commands {
            let payload=command.argumentsJSON.flatMap{$0.data(using:.utf8)}.flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:Any]}
            check(payload?["id"] as? String==id && payload?[key] != nil,"Typed command carries its exact installed ID and operation arguments")
        }
        check(EngineExtensionManagementCommand.reload("../bad").argumentsJSON==nil,"Malformed extension IDs never become native arguments")
        check(EngineExtensionManagementCommand.uninstall(String(repeating:"q",count:32)).argumentsJSON==nil,"Non-Chromium ID alphabet is refused")
        for raw in ["{}","{\"ok\":1}","{\"ok\":false}","[]"] {
            check((try? EngineExtensionManagementCommand.validateAcknowledgement(Data(raw.utf8)))==nil,"A non-acknowledgement cannot report a successful mutation")
        }
        do {try EngineExtensionManagementCommand.validateAcknowledgement(Data("{\"ok\":true}".utf8));check(true,"Actual engine success acknowledgement is accepted")}catch{check(false,"Actual engine success acknowledgement is accepted")}
        do {try EngineExtensionManagementCommand.validateAcknowledgement(Data("{\"error\":\"Policy refused\"}".utf8));check(false,"Native error is surfaced")}catch{check(error as? EngineExtensionCatalogFailure == .engine("Policy refused"),"Native error is surfaced")}
        let value=try catalog()
        do {let f=Fixture();f.session.refresh();check(f.session.busy && f.loads==0,"Refresh defers native invocation");f.flush();check(f.loads==1 && f.loadGate?()==true,"Refresh targets the original live scope");f.loadReply?(.success(value));check(f.session.catalog==value && !f.session.busy,"Registry result becomes the displayed snapshot")}
        do {let f=Fixture();f.load(value);f.session.perform(.setEnabled(id,false));f.session.perform(.uninstall(id));f.flush();check(f.mutations==[.setEnabled(id,false)] && f.session.catalog==value,"Concurrent click cannot queue a second mutation or optimistically edit registry");let answer=f.mutationReply!;answer(.success(()));answer(.success(()));f.flush();check(f.loads==2 && f.session.busy,"One acknowledgement starts exactly one registry reload");let updated=try catalog(enabled:false);f.loadReply?(.success(updated));check(f.session.catalog==updated && !f.session.busy,"Only the actual refreshed registry changes enabled state")}
        do {let f=Fixture();f.load(value);f.session.perform(.reload(String(repeating:"b",count:32)));f.flush();check(f.mutations.isEmpty && !f.session.busy && f.session.error != nil,"An unknown installed ID cannot invoke a management service")}
        for row in [try catalog(modifiable:false),try catalog(blocked:true)] {
            let f=Fixture();f.load(row);f.session.perform(.uninstall(id));f.flush();check(f.mutations.isEmpty && f.session.error != nil,"Policy-controlled extensions refuse modification")
        }
        do {let f=Fixture();f.load(value);f.session.perform(.uninstall(id));f.valid=false;f.flush();check(f.mutations.isEmpty && f.session.isClosed,"Revoked original scope refuses deferred mutation")}
        do {let f=Fixture();f.load(value);f.session.perform(.reload(id));f.flush();let reply=f.mutationReply!;f.session.close();reply(.success(()));f.flush();check(f.mutations.count==1 && f.loads==1 && !f.session.busy && f.session.isClosed && f.mutationGate?()==false,"Closed manager cannot use a late reply to start another load")}
        do {let f=Fixture();f.load(value);f.session.perform(.uninstall(id));f.flush();let late=f.mutationReply!;f.deadlines.last?();check(f.session.error == .timedOut && !f.session.busy,"Timeout surfaces without claiming rollback");late(.success(()));f.flush();check(f.loads==1 && f.mutations.count==1,"Timed-out destructive command is never replayed or silently refreshed");f.session.refresh();f.flush();check(f.loads==2,"Explicit refresh works after a timeout")}
        do {let f=Fixture();f.syncLoad=value;f.syncMutation=true;f.load(value);f.session.perform(.setPinned(id,true));f.flush();check(!f.session.busy && f.loads==2 && f.mutations==[.setPinned(id,true)] && f.cancels==3,"Synchronous completions retire all returned cancellation handles")}
        do {let f=Fixture();f.onChange={[weak f] in if f?.session.busy==true{f?.session.close()}};f.session.refresh();f.flush();check(f.loads==0 && f.session.isClosed,"Reentrant close from the loading notification prevents dispatch")}
        do {let f=Fixture();f.session.refresh();f.flush();let late=f.loadReply!;f.deadlines.last?();f.session.refresh();f.flush();late(.success(value));check(f.session.catalog==nil && f.session.busy,"Stale previous-load reply cannot complete the next request");f.loadReply?(.success(value));check(f.session.catalog==value && !f.session.busy,"Current load still completes after an old duplicate")}
        do {let f=Fixture();f.ready=false;f.session.refresh();f.flush();check(f.loads==0 && f.session.isClosed,"Unavailable engine refuses all management work")}
        do {let f=Fixture();f.load(try catalog(modifiable:false));f.session.perform(.setPinned(id,true));f.flush();check(f.mutations==[.setPinned(id,true)],"An enabled policy-installed extension can reach native pin configuration");f.mutationReply?(.success(()));f.flush();f.session.perform(.setEnabled(id,false));f.flush();check(f.mutations==[.setPinned(id,true)],"Pin eligibility never grants enable or disable authority")}
        do {let f=Fixture();f.load(value);f.reenterOnCancel=true;f.session.perform(.reload(id));f.flush();f.mutationReply?(.success(()));f.flush();check(f.loads==2 && f.mutations==[.reload(id)] && f.session.busy,"Old mutation reply from its cancellation handle cannot consume the new refresh");f.loadReply?(.success(value));check(!f.session.busy && f.session.catalog==value,"New refresh completes after synchronous cancellation reentry")}
        do {let f=Fixture();let lifetime=EngineExtensionManagementLifetime(cachedCurrent:{[weak f] in f?.valid==true});f.managementLifetime=lifetime;f.load(value);f.session.perform(.uninstall(id));f.valid=false;lifetime.authorityChanged();f.valid=true;f.flush();check(f.mutations.isEmpty && f.session.isClosed,"Suspend and restore before queue drain cannot revive the pending original-profile mutation")}
        do {var available=true,nativeChecks=0;let lifetime=EngineExtensionManagementLifetime(cachedCurrent:{available});available=false;lifetime.authorityChanged();available=true;check(!lifetime.isCurrent({nativeChecks+=1;return true}) && nativeChecks==0,"Callback-safe revocation is permanent and refuses deferred native validation")}
        do {let lifetime=EngineExtensionManagementLifetime(cachedCurrent:{true});lifetime.authorityChanged();check(lifetime.isCurrent({true}),"An unrelated authority notification keeps an available original profile usable")}
        for allowed in [true,false] {
            let command=EngineExtensionManagementCommand.setUserScripts(id,allowed)
            let payload=try JSONSerialization.jsonObject(with:Data(command.argumentsJSON!.utf8)) as! [String:Any]
            let options=payload["options"] as? [String:Any],flag=options?["userScripts"] as? NSNumber
            check(payload.count==2 && payload["id"] as? String==id && options?.count==1 && flag?.boolValue==allowed && flag.map{CFGetTypeID($0)==CFBooleanGetTypeID()}==true,"User-script opt-in and revocation send only the exact installed ID and strict Boolean option")
        }
        check(EngineExtensionManagementCommand.setUserScripts("../bad",true).argumentsJSON==nil,"User-script access cannot turn an arbitrary path into native command authority")
        do {let f=Fixture();f.load(value);f.session.perform(.setUserScripts(id,true));f.flush();check(f.mutations.isEmpty && f.session.catalog==value && f.session.error == .engine("User scripts are unavailable for this extension."),"An extension without available user-scripts support refuses the grant truthfully")}
        for row in [try catalog(modifiable:false,userScriptsAvailable:true),try catalog(blocked:true,userScriptsAvailable:true)] {
            let f=Fixture();f.load(row);f.session.perform(.setUserScripts(id,true));f.flush();check(f.mutations.isEmpty && f.session.error != nil,"User-script availability never grants policy or modification authority")
        }
        do {
            let off=try catalog(userScriptsAvailable:true),on=try catalog(userScriptsAvailable:true,userScripts:true)
            let f=Fixture();f.load(off);f.session.perform(.setUserScripts(id,true));f.flush()
            check(f.mutations==[.setUserScripts(id,true)] && f.session.catalog==off,"Opt-in starts one exact-profile mutation and preserves actual access state while pending")
            f.mutationReply?(.success(()));f.flush()
            check(f.loads==2 && f.session.catalog==off && f.session.busy,"An acknowledgement alone never claims that user scripts became enabled")
            f.loadReply?(.success(on));check(f.session.catalog==on && !f.session.busy,"Only refreshed native registry state confirms the user-script grant")
            f.session.perform(.setUserScripts(id,false));f.flush();f.mutationReply?(.success(()));f.flush();f.loadReply?(.success(off))
            check(f.mutations==[.setUserScripts(id,true),.setUserScripts(id,false)] && f.session.catalog==off && !f.session.busy,"The same explicit control can revoke user-script access and confirm its actual off state")
        }
        do {let f=Fixture();let off=try catalog(userScriptsAvailable:true);f.load(off);f.session.perform(.setUserScripts(id,true));f.flush();f.mutationReply?(.failure(.engine("Permission refused")));f.flush();check(f.session.catalog==off && f.loads==1 && f.session.error == .engine("Permission refused"),"Native grant refusal stays visible without claiming an enabled state or refreshing optimistically")}
        do {let f=Fixture();f.load(try catalog(userScriptsAvailable:true));f.session.perform(.setUserScripts(id,true));f.valid=false;f.flush();check(f.mutations.isEmpty && f.session.isClosed,"Revoking the exact normal-profile scope before dispatch prevents a user-script grant")}
        do {let f=Fixture();f.load(try catalog(userScriptsAvailable:true));f.session.perform(.setUserScripts(id,true));f.flush();let reply=f.mutationReply!;f.session.close();reply(.success(()));f.flush();check(f.loads==1 && f.session.catalog==nil && f.session.isClosed,"A late user-script acknowledgement cannot revive a closed original-profile manager")}
        try revocations()
        try await profileScopes()
        print("Extension management: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
    @MainActor static func revocations() throws {
        let path = "/fixture/extension/1"
        let enabled = try catalog(fileAccess:true,privateAccess:true,path:path)
        for (permission,key,after) in [
            (EngineExtensionRevocablePermission.fileAccess,"fileAccess",try catalog(privateAccess:true,path:path)),
            (.privateAccess,"incognito",try catalog(fileAccess:true,path:path))
        ] {
            let command = EngineExtensionManagementCommand.revokePermission(id,permission)
            let payload = try JSONSerialization.jsonObject(with:Data(command.argumentsJSON!.utf8)) as! [String:Any]
            let flags = payload["options"] as? [String:Any]
            let allowed = flags?[key] as? NSNumber
            check(payload.count==2 && payload["id"] as? String==id && flags?.count==1 && allowed?.boolValue==false &&
                  allowed.map{CFGetTypeID($0)==CFBooleanGetTypeID()}==true,
                  "Only a strict false for the named permission crosses the fixed configure boundary")

            let f = Fixture();f.load(enabled);f.session.perform(command);f.flush()
            check(f.loads==2 && f.mutations.isEmpty && f.session.catalog==enabled && f.session.busy,
                  "Revocation reads the current owned registry before the single permission write")
            f.loadReply?(.success(enabled));f.flush()
            check(f.mutations==[command] && f.session.catalog==enabled,"Current authority allows one nonoptimistic revocation")
            let acknowledge = f.mutationReply
            acknowledge?(.success(()));acknowledge?(.success(()));f.flush()
            check(f.loads==3 && f.session.busy && f.session.catalog==enabled,"An acknowledgement only starts one independent permission readback")
            f.loadReply?(.success(after))
            check(f.session.catalog==after && !f.session.busy && f.session.error==nil,"The fresh exact row confirms only the targeted permission was removed")
        }

        let file = EngineExtensionManagementCommand.revokePermission(id,.fileAccess)
        check(EngineExtensionManagementCommand.revokePermission("../bad",.fileAccess).argumentsJSON==nil,
              "Permission removal never accepts an arbitrary path as an extension ID")
        for unavailable in [try catalog(path:path),try catalog(modifiable:false,fileAccess:true,path:path),try catalog(blocked:true,fileAccess:true,path:path)] {
            let f=Fixture();f.load(unavailable);f.session.perform(file);f.flush()
            check(f.loads==1 && f.mutations.isEmpty && f.session.error != nil,"Inactive and policy-managed permissions cannot be changed")
        }
        for invalidated in [try catalog(modifiable:false,fileAccess:true,path:path),try catalog(fileAccess:true,path:"/fixture/extension/2")] {
            let f=Fixture();f.load(enabled);f.session.perform(file);f.flush();f.loadReply?(.success(invalidated));f.flush()
            check(f.mutations.isEmpty && f.session.catalog==invalidated && f.session.error != nil,
                  "A fresh ownership or policy change prevents a queued revocation")
        }
        do {
            let packed=try catalog(fileAccess:true),updated=try catalog(fileAccess:true,version:"2")
            let f=Fixture();f.load(packed);f.session.perform(file);f.flush();f.loadReply?(.success(updated));f.flush()
            check(f.mutations.isEmpty && f.session.catalog==updated && f.session.error != nil,
                  "A packed extension whose reported version changed cannot borrow the earlier row's action")
        }
        do {
            let f=Fixture();f.load(enabled);f.session.perform(file);f.flush();f.loadReply?(.success(enabled));f.flush()
            f.mutationReply?(.success(()));f.flush();f.loadReply?(.success(enabled));f.flush()
            check(f.mutations==[file] && f.session.catalog==enabled && !f.session.busy && f.session.error != nil,
                  "An unchanged native grant is shown as unconfirmed and never triggers another write")
        }
        do {
            let absent=try EngineExtensionCatalog(data:Data("{\"extensions\":[]}".utf8))
            let f=Fixture();f.load(enabled);f.session.perform(file);f.flush();f.loadReply?(.success(enabled));f.flush()
            f.mutationReply?(.success(()));f.flush();f.loadReply?(.success(absent));f.flush()
            check(f.mutations==[file] && f.loads==3 && f.session.catalog==absent && !f.session.busy && f.session.error != nil,
                  "An absent reload row cannot confirm removal or trigger an automatic permission write")
        }
        do {
            let f=Fixture();f.load(enabled);f.session.perform(file);f.flush()
            let preflight=f.loadReply;f.valid=false;preflight?(.success(enabled));f.flush()
            check(f.mutations.isEmpty && f.session.isClosed,"Lost original-profile authority cannot dispatch after a late preflight read")
        }
    }
    @MainActor static func profileScopes() async throws {
        typealias Session=EngineWindowSession<WindowProfiles,WindowSurface>
        let root=URL(fileURLWithPath:"/tmp/alcove-management-scope",isDirectory:true)
        let key=EngineProfileKey(storageID:UUID(),isPrivate:false),other=EngineProfileKey(storageID:UUID(),isPrivate:false),privateKey=EngineProfileKey(storageID:key.storageID,isPrivate:true)
        let provider=WindowProfiles(root),authority=WindowAuthority();authority.allowed=[key,other,privateKey]
        let pool=try EngineProfilePool(provider:provider,authority:authority,root:root);defer{pool.shutdown()}
        let binding=EngineWindowBinding(profileID:UUID(),key:key),second=EngineWindowBinding(profileID:UUID(),key:other)
        let surface=WindowSurface(),session=try await Session.create(initialBinding:binding,pool:pool){surface}
        let original=session.extensionManagementScope(profileID:binding.profileID)
        check(original != nil && original?.isCurrent()==true && surface.nativePages.isEmpty,"Profile management works with zero tabs using the held normal-profile lease")
        check(session.extensionManagementScope(profileID:UUID())==nil,"An unbound profile is never guessed or loaded")
        try await session.bind(second);_ = session.createBlank(profileID:second.profileID,foreground:true)
        check(original?.isCurrent()==true && original?.profile !== surface.activeProfile,"Changing the selected profile preserves the manager's exact original profile")
        authority.allowed.remove(key);check(original?.isCurrent()==false,"Storage revocation invalidates the held manager capability");authority.allowed.insert(key)
        original?.profile.engineProfileState.isDestroyed=true;check(original?.isCurrent()==false,"Destroyed profile refuses management even while window survives");original?.profile.engineProfileState.isDestroyed=false
        session.requestClose();check(original?.isCurrent()==false,"Original window close request revokes management")
        let privateBinding=EngineWindowBinding(profileID:UUID(),key:privateKey),privateSession=try await Session.create(initialBinding:privateBinding,pool:pool){WindowSurface()}
        check(privateSession.extensionManagementScope(profileID:privateBinding.profileID)==nil,"Private profiles never expose a normal extension-manager capability")
    }
}
