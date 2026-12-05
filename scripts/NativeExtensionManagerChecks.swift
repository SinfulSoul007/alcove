import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id=String(repeating:"a",count:32)
    static func catalog(empty:Bool=false) throws -> EngineExtensionCatalog {
        let row:[String:Any]=["id":id,"name":"uBlock sample","version":"1.0","description":"Sample blocker","state":"enabled","location":"internal","enabled":true,"incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":true,"blockedByPolicy":false,"permissions":["tabs"],"sites":["https://example.com/*"],"errors":["Sample issue"],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
        return try EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":empty ? []:[row]]))
    }
    @MainActor final class Profile {}
    @MainActor final class Fixture {
        let profile=Profile(),profileID=UUID()
        var valid=true,catalog:EngineExtensionCatalog,interactive=false
        var queue:[@MainActor()->Void]=[],mutations:[EngineExtensionManagementCommand]=[]
        var reply:EngineExtensionManagementSession<Profile>.MutationCompletion?
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/profile/one",isCurrent:{[weak self] in self?.valid==true})!
        lazy var model=BrowserNativeExtensionManagerModel(profileID:profileID,profileName:"Personal",makeSession:{[unowned self] changed in
            EngineExtensionManagementSession(scope:scope,isReady:{true},schedule:{[weak self] work in if self?.interactive==true{Task{@MainActor in work()}}else{self?.queue.append(work)}},startTimeout:{_ in {}},load:{[weak self] _,gate,answer in
                if let self,gate(){answer(.success(self.catalog))};return {}
            },mutate:{[weak self] _,command,gate,answer in
                if let self,gate(){self.mutations.append(command);self.reply=answer;if self.interactive{answer(.failure(.unavailable))}};return {}
            },changed:changed)
        })
        init(_ catalog:EngineExtensionCatalog){self.catalog=catalog}
        func flush(){var n=0;while !queue.isEmpty{queue.removeFirst()();n+=1;precondition(n<100)}}
        func start(){model.refresh();flush()}
    }
    @MainActor static func main() throws {
        _ = NSApplication.shared;NSApp.setActivationPolicy(.accessory)
        var current=true,managed=0
        let menu=BrowserNativeExtensionMenu.make(catalog:try catalog(empty:true),states:[:],isCurrent:{current},perform:{_ in},manage:{managed+=1})
        check(menu.items.count==3 && menu.items.last?.title=="Manage Extensions…" && menu.items.last?.isEnabled==true,"Empty native registry still offers the actual manager")
        menu.performActionForItem(at:2);menu.performActionForItem(at:2);check(managed==1,"Manage menu item consumes its original invocation exactly once")
        let stale=BrowserNativeExtensionMenu.make(catalog:try catalog(empty:true),states:[:],isCurrent:{current},perform:{_ in},manage:{managed+=1})
        current=false;stale.performActionForItem(at:2);current=true;stale.performActionForItem(at:2);check(managed==1,"A stale manager menu capability cannot revive")
        let f=Fixture(try catalog());f.start()
        check(f.model.profileID==f.profileID && f.model.profileName=="Personal","Manager exposes the fixed original profile")
        check(f.model.filteredEntries.count==1 && !f.model.busy && f.model.error==nil,"Actual registry snapshot populates the manager")
        f.model.query="BLOCK";check(f.model.filteredEntries.count==1,"Installed search is case insensitive")
        f.model.query="missing";check(f.model.filteredEntries.isEmpty && f.model.catalog?.entries.count==1,"Search does not erase or rewrite registry entries");f.model.query=""
        f.model.perform(.setEnabled(id,false));check(f.model.busy && !f.model.canModify(f.catalog.entries[0]),"Pending transaction disables repeat row actions");f.flush();check(f.mutations==[.setEnabled(id,false)],"Enable switch emits its exact native command")
        f.reply?(.failure(.engine("Policy refused")));check(f.model.error == .engine("Policy refused") && !f.model.busy && f.model.filteredEntries.count==1,"Native failure is visible and preserves the last actual snapshot")
        f.model.refresh();f.flush();check(f.model.error==nil && !f.model.busy,"Explicit refresh recovers after native failure")
        var confirmations=0,cancels=0,answer:(@MainActor(Bool)->Void)?
        f.model.requestRemoval(id,confirm:{entry,complete in confirmations+=1;check(entry.id==id && entry.name=="uBlock sample","Removal confirmation names the actual installed extension");answer=complete;return{cancels+=1}})
        answer?(false);f.flush();check(f.mutations.count==1 && confirmations==1,"Cancel removal never reaches native uninstall")
        f.model.requestRemoval(id,confirm:{_,complete in answer=complete;return{cancels+=1}});answer?(true);answer?(true);f.flush();check(f.mutations==[.setEnabled(id,false),.uninstall(id)],"Confirmed removal sends one uninstall despite duplicate completion")
        f.reply?(.success(()));f.flush()
        f.model.requestRemoval(id,confirm:{_,complete in answer=complete;return{cancels+=1}});let staleAnswer=answer;f.model.refresh();f.flush();staleAnswer?(true);f.flush();check(f.mutations.count==2 && cancels>=3,"Registry refresh retires an old removal confirmation")
        f.model.requestRemoval(id,confirm:{_,complete in answer=complete;return{cancels+=1}});f.model.close();answer?(true);f.flush();check(f.model.isClosed && f.mutations.count==2,"Closed manager refuses a pending confirmation")
        let empty=Fixture(try catalog(empty:true));empty.start();check(empty.model.filteredEntries.isEmpty && empty.model.catalog?.entries.isEmpty==true && !empty.model.busy,"Empty installed registry is a successful actionable state")
        let windowFixture=Fixture(try catalog());windowFixture.start();let source=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        var closed=0
        let controller=BrowserNativeExtensionManagerWindow(model:windowFixture.model,sourceWindow:source,closed:{closed+=1})
        check(controller.window?.minSize==NSSize(width:560,height:400) && controller.window?.styleMask.contains(.resizable)==true,"Manager window retains usable native minimum size and resizing")
        check(controller.window?.title.contains("Personal")==true,"Window title keeps the named original profile")
        controller.surface();source.performClose(nil)
        check(windowFixture.model.isClosed && closed==1,"Original source-window close tears down its manager")
        print("Native extension manager: \(count) checks, \(failures) failures")
        if failures==0,CommandLine.arguments.contains("--showcase") {
            let visual=Fixture(try catalog());visual.interactive=true;visual.model.refresh()
            let visualSource=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            visualSource.isReleasedWhenClosed=false
            let visualWindow=BrowserNativeExtensionManagerWindow(model:visual.model,sourceWindow:visualSource,closed:{NSApp.stop(nil)})
            visualWindow.surface();NSApp.activate(ignoringOtherApps:true)
            withExtendedLifetime((visual,visualSource,visualWindow)){NSApp.run()}
            visualSource.close()
        }
        exit(failures==0 ? 0:1)
    }
}
