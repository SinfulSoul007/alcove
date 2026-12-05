import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id=String(repeating:"a",count:32)
    static func catalog(empty:Bool=false,modifiable:Bool=true) throws -> EngineExtensionCatalog {
        let row:[String:Any]=["id":id,"name":"uBlock sample","version":"1.0","description":"Sample blocker","state":"enabled","location":"internal","enabled":true,"incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":modifiable,"blockedByPolicy":false,"permissions":["tabs"],"sites":["https://example.com/*"],"errors":["Sample issue"],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
        return try EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":empty ? []:[row]]))
    }
    @MainActor final class Profile {}
    @MainActor final class Fixture {
        let profile=Profile(),profileID=UUID()
        var valid=true,catalog:EngineExtensionCatalog,interactive=false
        var queue:[@MainActor()->Void]=[],mutations:[EngineExtensionManagementCommand]=[]
        var reply:EngineExtensionManagementSession<Profile>.MutationCompletion?
        var lifetime:EngineExtensionManagementLifetime?
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/profile/one",isCurrent:{[weak self] in guard let self else{return false};return self.lifetime?.isCurrent({self.valid}) ?? self.valid})!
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
    @MainActor static func main() {
        setbuf(stdout,nil);NSApplication.shared.setActivationPolicy(.regular)
        Task{@MainActor in do{try await run()}catch{print("FAIL: \(error)");exit(1)}}
        NSApp.run()
    }
    @MainActor static func run() async throws {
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
        for failure in [0,1,2] {
            let route=RequestFixture();let index=route.addWindow();route.managerEnabled=true;defer{route.cleanup()}
            check(route.stores[index].focusedID != nil,"Toolbar fixture has a selected tab identity even without a native page")
            if failure==0{route.sourceAvailable=false}
            if failure==2{route.statesAvailable=false}
            route.open(index);route.flush()
            if failure==1{route.waits.last?.1(.failure(.engine("Controlled catalog failure")))}
            if failure==2,!route.waits.isEmpty{route.reply()}
            route.flush()
            let menu=route.menus.last,managerIndex=menu?.items.firstIndex(where:{$0.title=="Manage Extensions…"})
            check(managerIndex != nil,"Actual toolbar keeps Manage for absent page, catalog error and action-state error")
            if let managerIndex{menu?.performActionForItem(at:managerIndex);menu?.performActionForItem(at:managerIndex)}
            check(route.managerOpens==1 && route.managerProfiles==[route.stores[index].activeProfileID],"Toolbar fallback consumes one original-profile manager action")
        }
        let policy=Fixture(try catalog(modifiable:false));policy.start()
        let pinOnly=policy.model.canPin(policy.catalog.entries[0]) && !policy.model.canModify(policy.catalog.entries[0])
        policy.model.perform(.setPinned(id,true));policy.flush()
        check(pinOnly && policy.mutations==[.setPinned(id,true)] && !policy.model.canPin(policy.catalog.entries[0]),"Policy-installed extension pinning stays separate from modify controls")
        let transient=Fixture(try catalog());let authority=EngineExtensionManagementLifetime(cachedCurrent:{[weak transient] in transient?.valid==true});transient.lifetime=authority;transient.start()
        var pendingApproval:(@MainActor(Bool)->Void)?
        transient.model.requestRemoval(id,confirm:{_,answer in pendingApproval=answer;return {}})
        transient.valid=false;authority.authorityChanged();transient.valid=true;pendingApproval?(true);transient.flush()
        check(transient.mutations.isEmpty && transient.model.isClosed,"Suspend and restore cannot revive an outstanding removal confirmation")
        try await applicationCommands()
        print("Native extension manager: \(count) checks, \(failures) failures")
        if failures==0,CommandLine.arguments.contains("--showcase") {
            let visual=Fixture(try catalog());visual.interactive=true;visual.model.refresh()
            let visualSource=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            visualSource.isReleasedWhenClosed=false
            let visualWindow=BrowserNativeExtensionManagerWindow(model:visual.model,sourceWindow:visualSource,closed:{})
            defer{withExtendedLifetime(visualWindow){}}
            visualWindow.surface();NSApp.activate(ignoringOtherApps:true)
            while !visual.model.isClosed{try await Task.sleep(for:.milliseconds(50))}
            visualSource.close()
        }
        exit(failures==0 ? 0:1)
    }
    @MainActor static func applicationCommands() async throws {
        func wait(_ condition:()->Bool) async throws->Bool {let end=ContinuousClock.now.advanced(by:.seconds(3));while !condition(),ContinuousClock.now<end{try await Task.sleep(for:.milliseconds(20))};return condition()}
        let f=Fixture(try catalog());f.start()
        let source=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false);source.isReleasedWhenClosed=false
        let controller=BrowserNativeExtensionManagerWindow(model:f.model,sourceWindow:source,closed:{})
        defer{controller.close();source.close()}
        let app=AppDelegate();controller.surface();NSApp.activate(ignoringOtherApps:true)
        guard try await wait({NSApp.keyWindow === controller.window}) else{check(false,"Manager must actually receive key focus for command checks");return}
        let close=NSMenuItem(title:"Close",action:#selector(AppDelegate.closeTab),keyEquivalent:"w"),extensions=NSMenuItem(title:"Extensions",action:#selector(AppDelegate.manageExtensions),keyEquivalent:"")
        check(app.validateMenuItem(close) && app.validateMenuItem(extensions),"Actual AppDelegate enables Close and Extensions for the frontmost native manager")
        let original=controller.window;app.manageExtensions();check(controller.window === original && NSApp.keyWindow === original,"Extensions command resurfaces the same named manager")
        let alert=NSAlert();alert.messageText="Controlled removal confirmation";alert.addButton(withTitle:"Remove");alert.addButton(withTitle:"Cancel")
        f.model.requestRemoval(id,confirm:{_,answer in alert.beginSheetModal(for:original!){answer($0 == .alertFirstButtonReturn)};return{if alert.window.sheetParent === original{original?.endSheet(alert.window,returnCode:.abort)}}})
        _ = try await wait({NSApp.keyWindow === alert.window})
        check(app.validateMenuItem(close),"Close remains available while the removal sheet owns key focus")
        app.closeTab();let cancelled=try await wait({original?.attachedSheet==nil})
        check(cancelled && !f.model.isClosed && f.mutations.isEmpty,"Command-W cancels a removal sheet without uninstalling or closing its manager")
        if let sheet=original?.attachedSheet{original?.endSheet(sheet,returnCode:.abort)}
        _ = try await wait({NSApp.keyWindow === original})
        app.closeTab();check(f.model.isClosed,"Command-W closes the native manager after its confirmation is dismissed")
    }

}
