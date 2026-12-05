import AppKit
import CryptoKit
import BrowserCore

@MainActor final class RequestFixture {
    final class Page {}
    let root=FileManager.default.temporaryDirectory.appendingPathComponent("AlcoveExtensionRequests-"+UUID().uuidString)
    let id=String(repeating:"a",count:32)
    var queue:[@MainActor()->Void]=[],waits:[(@MainActor()->Bool,EngineExtensionCatalogRequests<NSObject>.Completion)]=[]
    var windows:[NSWindow]=[],stores:[BrowserStore]=[],anchors:[NSButton]=[],pages:[Page]=[]
    var sources:[ObjectIdentifier:BrowserNativeExtensionSource]=[:],otherTabs:[UUID]=[]
    var events:[String]=[]
    var nativeChecks=0,creates=0,shows=0,retires=0,cancels=0,executes=0,menus:[NSMenu]=[]
    var onNativeCheck:(@MainActor()->Void)?,onCreate:(@MainActor()->Void)?
    var sourceAvailable=true,canResolve=true,valid=true,actionEnabled=true
    var popup:String,foreground=true
    lazy var requests=BrowserNativeExtensionRequests(isReady:{true},isDelivering:{false},isProvider:{_ in true},
        source:{[weak self] store,_ in guard let self,self.sourceAvailable else{return nil};return self.sources[ObjectIdentifier(store)]},
        popupSource:{[weak self] page,_ in guard let self else{return nil};return self.pages.firstIndex(where:{$0 === page}).flatMap{self.sources[ObjectIdentifier(self.stores[$0])] }},
        schedule:{[weak self] in self?.queue.append($0)},startTimeout:{_,_ in {}},isForeground:{[weak self] _ in self?.events.append("foreground");return self?.foreground==true},
        present:{[weak self] menu,_ in self?.events.append("menu");self?.menus.append(menu)})
    init(){popup="chrome-extension://"+String(repeating:"a",count:32)+"/popup.html"}
    func addWindow()->Int {
        let n=stores.count,key=SymmetricKey(data:Data(repeating:72,count:32))
        let store=BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent(String(n)),keyProvider:{_ in key})
        let window=NSWindow(contentRect:NSRect(x:100+n*30,y:100,width:700,height:500),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.title="Alcove Extension Requests QA"
        let anchor=NSButton(title:"Extensions",target:nil,action:nil);anchor.frame=NSRect(x:20,y:400,width:120,height:30)
        window.contentView!.addSubview(anchor);window.makeKeyAndOrderFront(nil)
        let page=Page();otherTabs.append(store.newTab(activate:false));windows.append(window);stores.append(store);anchors.append(anchor);pages.append(page)
        let authority=BrowserNativeExtensionAuthority(isCurrent:{[weak self] in
            guard let self else{return false};self.nativeChecks+=1;self.events.append("native");self.onNativeCheck?();return self.valid
        },cacheCurrent:{[weak self] in self?.valid==true},observe:{_ in {}},catalog:{[weak self] gate,done in
            self?.waits.append((gate,done));return{[weak self] in self?.cancels+=1}
        },states:{[weak self] ids,_ in
            guard let self else{return nil};return try? EngineExtensionActionState.decode([self.id:["title":"Owned action","badgeText":"","popup":self.popup,"enabled":self.actionEnabled]],extensionIDs:ids)
        },execute:{[weak self] _,_ in self?.executes+=1;return "popup"},create:{[weak self] _,_,_,_,_ in
            guard let self else{return nil};self.creates+=1;self.onCreate?()
            return BrowserNativeExtensionHostedView(show:{[weak self] _ in self?.shows+=1;return true},dismiss:{},retire:{[weak self] in self?.retires+=1})
        })
        sources[ObjectIdentifier(store)]=BrowserNativeExtensionSource(window:window,anchor:anchor,store:store,locate:{[weak self] in self?.canResolve==true ? authority:nil},cacheCurrent:{[weak self] in self?.valid==true})
        requests.register(anchor:anchor,store:store);return n
    }
    func popup(_ n:Int,id:String?=nil)->Bool {requests.receivePopup(["extensionId":id ?? self.id],page:pages[n])}
    func open(_ n:Int){requests.open(from:anchors[n],store:stores[n])}
    func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<500)}}
    func reply(_ index:Int=0){
        let row:[String:Any]=["id":id,"name":"Owned action","version":"1","description":"","state":"enabled","location":"internal","enabled":true,
            "incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":true,"blockedByPolicy":false,
            "permissions":[],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
        let catalog=try! EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":[row]]))
        waits[index].1(.success(catalog))
    }
    func cleanup(){requests.stop();flush();for window in windows{window.close()};for store in stores{store.shutdown()};try? FileManager.default.removeItem(at:root)}
}
@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func run(_ body:(RequestFixture)->Void){let f=RequestFixture();body(f);f.cleanup()}
    @MainActor static func main(){
        _=NSApplication.shared;NSApp.setActivationPolicy(.regular)
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();_ = f.popup(b);f.flush();f.reply();f.flush();check(f.creates==0,"New popup in another window revokes the previous unhanded native request")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();_ = f.popup(a,id:"invalid");f.reply();f.flush();check(f.creates==0,"Rejected newer callback still revokes the engine's previous global promise")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.flush();_ = f.popup(b);f.flush();check(f.shows==1 && f.retires==0,"Already handed popup survives a newer pending request in another window")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();f.onCreate={f.onCreate=nil;_ = f.popup(b)};f.reply();f.flush();check(f.shows==0 && f.retires==1 && f.waits.count==2,"Reentrant newer callback retires the old create result exactly once");f.reply(1);f.flush();check(f.shows==1 && f.creates==2,"Old create cannot clear the reentrant newer pending identity")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.reply();f.flush();let lastFocus=f.events.lastIndex(of:"foreground"),lastQuery=f.events.lastIndex(of:"native");check(f.menus.count==1 && lastFocus != nil && lastQuery != nil && lastQuery! < lastFocus!,"Final foreground authority follows every reentrant native getter at menu handoff")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();let original=f.stores[a].focusedID!;f.stores[a].select(f.otherTabs[a]);f.stores[a].select(original);f.reply();f.flush();check(f.creates==0,"Tab selection A to B to A cannot resurrect the original request")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.stores[a].metadataOwnership=try! MetadataOwnership.acquire(for:f.stores[a].sessionURL);f.reply();f.flush();check(f.creates==0,"Replacing the metadata lease cannot restore an old request's authority")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.onNativeCheck={f.anchors[a].isHidden=true};f.reply();f.flush();check(f.menus.isEmpty,"Native getter hiding original anchor cannot authorize a menu handoff")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.onNativeCheck={f.foreground=false};f.reply();f.flush();check(f.menus.isEmpty,"Final native getter changing foreground cannot authorize a menu handoff")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.popup="chrome-extension://"+f.id+"/replacement.html";f.flush();check(f.creates==0,"Popup URL changed before deferred create refuses the previous resource")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.popup="";f.flush();check(f.creates==0,"Popup removed before deferred create refuses native creation")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.actionEnabled=false;f.flush();check(f.creates==0,"Action disabled before deferred create refuses native creation")}
        run{f in let a=f.addWindow();f.sourceAvailable=false;f.open(a);f.flush();check(f.menus.count==1 && f.menus[0].items.allSatisfy{!$0.isEnabled} && f.waits.isEmpty,"Missing focused source presents unavailable feedback without registry access")}
        run{f in let a=f.addWindow();f.canResolve=false;f.open(a);f.flush();check(f.menus.count==1 && f.waits.isEmpty,"Unprepared mount presents unavailable feedback without registry access")}
        run{f in let a=f.addWindow();f.open(a);f.flush();check(f.anchors[a].subviews.contains{$0 is NSProgressIndicator} && f.anchors[a].isEnabled,"Slow catalog shows actual loading indicator and keeps second-click cancellation enabled");f.open(a);f.flush();check(!f.anchors[a].subviews.contains{$0 is NSProgressIndicator} && f.waits.count==1,"Second click cancels pending loading without starting another lookup")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.open(a);f.flush();f.open(a);f.flush();f.reply();f.flush();check(f.anchors[a].subviews.filter{$0 is NSProgressIndicator}.count==1,"Old completion cannot clear a newer request's loading indicator");f.reply(1);f.flush();check(f.menus.count==1 && !f.anchors[a].subviews.contains{$0 is NSProgressIndicator},"Current completion alone retires its own loading indicator")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.windows[a].orderOut(nil);f.reply();f.flush();check(f.menus.isEmpty && !f.anchors[a].subviews.contains{$0 is NSProgressIndicator},"Departed window stays silent and releases its loading indicator")}
        print("Native extension requests: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
