import AppKit
import BrowserCore
import CryptoKit

/// The engine boundary is controlled; the menu, stored wrapper, window and
/// NativePageHost below are the actual production implementations.
@MainActor private final class ToolsBoundaryPage:BrowserPageBackend {
    let engine=BrowserPageEngine.chromium
    let view=NSView()
    let context:PageContext
    var commands:[BrowserDeveloperToolsCommand]=[]
    var beforeDispatch:(@MainActor()->Void)?
    var changed:(@MainActor(BrowserDeveloperToolsCommand)->Void)?
    init(_ context:PageContext){self.context=context}
    var nativeView:NSView?{view}
    var navigationSnapshot:PageNavigationSnapshot?{PageNavigationSnapshot(context:context,state:PageNavigationState(canGoBack:false,canGoForward:false,isLoading:false))}
    func performNavigation(_ operation:PageNavigationOperation,expectedContext:PageContext)->Bool{false}
    var canShowDeveloperTools:Bool{true}
    func performDeveloperTools(_ command:BrowserDeveloperToolsCommand,expectedContext:PageContext,validating:@MainActor()->Bool)->Bool {
        let before=beforeDispatch;beforeDispatch=nil;before?()
        guard context==expectedContext,validating() else{return false}
        commands.append(command);changed?(command);return true
    }
}
@MainActor private final class ToolsBoundarySource:BrowserPageSource {
    let engine=BrowserPageEngine.chromium
    let isPrivate:Bool
    let ownerID=UUID()
    let physical=NSObject()
    let binding:StoredPageBinding
    let page:ToolsBoundaryPage
    var tools:NSView?
    var dockRight=false,validGeometry=true,hidePage=false
    var nativeWindow:NSWindow?,initialParent:NSView?
    var live=true
    var presentationVersion:UInt64=0
    var callbacks:[UUID:@MainActor(StoredPageBinding,BrowserPageFields)->Void]=[:]
    init(tabID:UUID,isPrivate:Bool){
        self.isPrivate=isPrivate
        let context=PageContext(ownerID:ownerID,profileID:BrowserProfile.defaultID,pageID:ObjectIdentifier(physical),isPrivate:isPrivate)
        binding=StoredPageBinding(tabID:tabID,context:context);page=ToolsBoundaryPage(context)
        page.changed={[weak self] command in
            guard let self else{return}
            switch command {
            case .show,.console:if tools==nil{tools=NSView()}
            case .close:tools=nil
            }
            changed()
        }
    }
    func changed(){presentationVersion &+= 1;for reply in Array(callbacks.values){reply(binding,.presentation)}}
    func hasOwner(_ ownerID:UUID)->Bool{live && self.ownerID==ownerID}
    func pageLocation(tabID:UUID,profileID:UUID)->BrowserPageLocation{live && tabID==binding.tabID && profileID==binding.context.profileID ? .prepared(binding):.unavailable}
    func resolve(tabID:UUID,profileID:UUID,ownerID:UUID)->BrowserBoundPage?{
        guard hasOwner(ownerID),tabID==binding.tabID,profileID==binding.context.profileID else{return nil}
        return BrowserBoundPage(binding:binding,backend:page,metadata:BrowserPageMetadata(title:"Tools",committedURL:nil,favicon:nil,progress:1))
    }
    func isCurrent(_ binding:StoredPageBinding)->Bool{live && self.binding==binding}
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID)->BrowserBoundPagePresentation?{
        guard hasOwner(ownerID),tabID==binding.tabID,profileID==binding.context.profileID else{return nil}
        let display=tools.map{view in BrowserNativeDeveloperToolsPresentation(view:view,initialParent:initialParent,layout:{[weak self,weak view] size in
            guard let self,live,view === tools,validGeometry else{return nil}
            let size=NSSize(width:size.width.rounded(.towardZero),height:size.height.rounded(.towardZero))
            if hidePage{return(.zero,NSRect(origin:.zero,size:size))}
            if dockRight{return(NSRect(x:0,y:0,width:size.width*0.6,height:size.height),NSRect(origin:.zero,size:size))}
            return(NSRect(x:0,y:0,width:size.width,height:size.height*0.6),NSRect(origin:.zero,size:size))
        })}
        return BrowserBoundPagePresentation(binding:binding,view:page.view,window:nativeWindow,initialParent:initialParent,developerTools:display)
    }
    func observe(_ callback:@escaping @MainActor(StoredPageBinding,BrowserPageFields)->Void)->UUID{let id=UUID();callbacks[id]=callback;return id}
    func removeObserver(_ token:UUID){callbacks.removeValue(forKey:token)}
    func refresh(){}
}

@main struct BrowserNativeDeveloperToolsChecks {
    @MainActor static func main(){
        guard CaptureRuntime.qualified() else{fputs("Refusing native Developer Tools checks outside qualified disposable runner\n",stderr);exit(78)}
        setbuf(stdout,nil)
        DispatchQueue.global().asyncAfter(deadline:.now()+60){fputs("FAIL: Native Developer Tools fixture timeout\n",stderr);_exit(124)}
        NSApplication.shared.setActivationPolicy(.regular)
        Task{@MainActor in do{exit(try await run())}catch{print("FAIL: Native Developer Tools precondition",error);exit(2)}}
        NSApp.run()
    }
    @MainActor static func run() async throws->Int32 {
        var count=0,failures=0
        func check(_ condition:Bool,_ name:String){count+=1;if !condition{failures+=1};print("\(condition ? "PASS":"FAIL"): \(name)")}
        func settle(_ condition:()->Bool) async throws->Bool{for _ in 0..<300{if condition(){return true};try await Task.sleep(for:.milliseconds(10))};return condition()}
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("alcove-native-tools-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:root)}
        let key=SymmetricKey(size:.bits256),provider=PrimaryFixtureProvider()
        let app=AppDelegate(primaryWindows:provider,makeStore:{isPrivate,engine in
            let store=BrowserStore(isPrivate:isPrivate,pageEngine:engine,dataRoot:root.appendingPathComponent(isPrivate ? "private":"normal"),keyProvider:{_ in key})
            store.preferences.onboardingCompleted=true;store.onboardingVisible=false;store.preferences.automaticUpdateChecks=false;store.preferences.quickBrowseArchiveHours=0
            return store
        })
        defer{app.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification));provider.closeAll()}
        app.openWindow(isPrivate:true);app.buildMenu()
        guard let entry=provider.history.first,let tabID=entry.store.selectedID else{throw CocoaError(.fileNoSuchFile)}
        entry.store.update(tabID){$0.url="https://example.com/tools"}
        let source=ToolsBoundarySource(tabID:tabID,isPrivate:true)
        source.nativeWindow=entry.window;source.initialParent=entry.content
        source.page.view.frame=entry.content.bounds;entry.content.addSubview(source.page.view)
        try entry.store.attachPageSource(source,ownerID:source.ownerID)
        let host=NativePageHost(frame:entry.content.bounds),owner=UUID();entry.content.addSubview(host)
        func mount()->Bool{guard let presentation=entry.store.pagePresentation(forTabID:tabID) else{return false};return host.bind(presentation,ownerID:owner)}
        guard mount() else{throw CocoaError(.userCancelled)}
        defer{host.unbind(ownerID:owner);host.removeFromSuperview()}
        entry.window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        guard try await settle({NSApp.isActive && NSApp.keyWindow === entry.window}) else{throw CocoaError(.userCancelled)}
        func item(_ selector:Selector,in menu:NSMenu?)->NSMenuItem?{for candidate in menu?.items ?? []{if candidate.action==selector{return candidate};if let found=item(selector,in:candidate.submenu){return found}};return nil}
        guard let menu=item(#selector(AppDelegate.showDeveloperTools),in:NSApp.mainMenu) else{throw CocoaError(.fileNoSuchFile)}
        check(menu.keyEquivalent=="i" && menu.keyEquivalentModifierMask.contains([.command,.option]),"The Develop menu exposes the standard native inspection shortcut")
        check(app.validateMenuItem(menu) && source.page.commands.isEmpty,"Inspection availability does not dispatch or create a developer surface")
        app.showDeveloperTools();check(source.page.commands.count==1 && source.tools != nil,"Show Developer Tools dispatches once through the original stored-page wrapper")
        guard mount(),let tools=source.tools else{throw CocoaError(.userCancelled)}
        check(source.page.view.superview === host && tools.superview === host,"Website and developer views stay direct siblings in the original native host")
        check(source.page.view.frame==NSRect(x:0,y:host.bounds.height*0.4,width:host.bounds.width,height:host.bounds.height*0.6) && tools.frame==host.bounds && host.subviews.firstIndex(of:tools)! < host.subviews.firstIndex(of:source.page.view)!,"The real host overlays the bottom-docked page above the full developer viewport")
        source.dockRight=true;source.changed();guard mount() else{throw CocoaError(.userCancelled)}
        host.frame.size=NSSize(width:700,height:480);host.layout()
        check(source.page.view.frame==NSRect(x:0,y:0,width:420,height:480) && tools.frame==host.bounds && host.subviews.firstIndex(of:tools)! < host.subviews.firstIndex(of:source.page.view)!,"A right dock resizes both actual native sibling views")
        host.frame.size=NSSize(width:700.5,height:480.5);host.layout()
        check(source.page.view.frame==NSRect(x:0,y:0.5,width:420,height:480) && tools.frame==NSRect(x:0,y:0.5,width:700,height:480),"Fractional pane resizing follows the public adapter's integral native viewport")
        let oldPage=source.page.view.frame,oldTools=tools.frame
        EngineNativeEvents.perform{source.dockRight=false;source.changed();host.layout()}
        check(tools.superview === host && source.page.view.frame==oldPage && tools.frame==oldTools,"Temporary engine callback delivery preserves the mounted developer composition")
        check(try await settle({tools.superview === host && source.page.view.frame != oldPage}),"A dock callback applies its new geometry after native delivery completes")
        app.showJavaScriptConsole();check(source.page.commands.count==2,"The Console command uses the same currently selected native page")
        guard mount() else{throw CocoaError(.userCancelled)}
        let captured=app.nativeDeveloperToolsTarget(in:entry.window),before=source.page.commands.count
        source.live=false;source.changed()
        let accepted=captured?.backend.performDeveloperTools(.show,expectedContext:source.binding.context,validating:captured!.isCurrent) ?? false
        check(!accepted && source.page.commands.count==before,"A retained action cannot dispatch after its exact source is revoked")
        host.layout()
        check(tools.superview==nil && source.page.view.superview==nil,"Revocation removes both owned native surfaces")
        source.live=true;source.changed();entry.content.addSubview(source.page.view)
        guard mount() else{throw CocoaError(.userCancelled)}
        let foreignWindow=NSWindow(contentRect:NSRect(x:0,y:0,width:200,height:200),styleMask:[.titled],backing:.buffered,defer:false)
        foreignWindow.isReleasedWhenClosed=false;defer{foreignWindow.close()}
        let foreign=NSView();foreignWindow.contentView?.addSubview(foreign)
        source.tools=foreign;source.changed();guard mount() else{throw CocoaError(.userCancelled)}
        check(foreign.window === foreignWindow && foreign.superview === foreignWindow.contentView && source.page.view.frame==host.bounds,"A foreign developer view remains in its original window and cannot shrink this page")
        source.tools=tools;source.changed();guard mount() else{throw CocoaError(.userCancelled)}
        source.validGeometry=false;host.layout()
        check(tools.superview==nil && source.page.view.frame==host.bounds,"Invalid native geometry restores the website without mounting an unsafe developer view")
        source.validGeometry=true;source.changed();guard mount() else{throw CocoaError(.userCancelled)}
        source.hidePage=true;source.changed();guard mount() else{throw CocoaError(.userCancelled)}
        check(source.page.view.frame.isEmpty && tools.superview === host && app.nativeDeveloperToolsTarget(in:entry.window) != nil,"A valid page-hidden SDK layout keeps Developer Tools and its Close action usable")
        source.page.view.isHidden=true
        check(app.nativeDeveloperToolsTarget(in:entry.window) != nil,"An active owned inspector keeps its Close action usable while Reader covers the inspected page")
        app.closeDeveloperTools();guard mount() else{throw CocoaError(.userCancelled)}
        check(source.page.commands.count==before+1 && source.tools==nil && tools.superview==nil && source.page.view.frame==host.bounds,"Close Developer Tools releases only its pane and restores the full website")
        check(app.nativeDeveloperToolsTarget(in:entry.window)==nil,"A hidden website without a visible owned inspector cannot dispatch developer commands")
        source.page.view.isHidden=false
        print("BROWSER_NATIVE_DEVELOPER_TOOLS_CHECKS",count,"FAILURES",failures)
        return failures==0 ? 0:1
    }
}
