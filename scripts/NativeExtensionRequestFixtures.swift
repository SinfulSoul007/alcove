import AppKit
import CryptoKit
import BrowserCore

@MainActor final class RequestFixture {
    final class Page {}
    let root=FileManager.default.temporaryDirectory.appendingPathComponent("AlcoveExtensionRequests-"+UUID().uuidString)
    let id=String(repeating:"a",count:32)
    var queue:[@MainActor()->Void]=[],waits:[(@MainActor()->Bool,EngineExtensionCatalogRequests<NSObject>.Completion)]=[]
    var windows:[NSWindow]=[],stores:[BrowserStore]=[],anchors:[NSButton]=[],shortcutAnchors:[NSView]=[],pages:[Page]=[]
    var sources:[ObjectIdentifier:BrowserNativeExtensionSource]=[:],shortcutSources:[ObjectIdentifier:BrowserNativeExtensionSource]=[:],otherTabs:[UUID]=[]
    var events:[String]=[]
    var nativeChecks=0,creates=0,shows=0,retires=0,cancels=0,executes=0,menus:[NSMenu]=[]
    var onNativeCheck:(@MainActor()->Void)?,onCreate:(@MainActor()->Void)?
    var sourceAvailable=true,canResolve=true,valid=true,actionEnabled=true,hasActionState=true,statesAvailable=true
    var managerOpens=0,managerValid=true,managerEnabled=false,managerProfiles:[UUID]=[]
    var onManagerOpen: (@MainActor () -> Void)?
    var popup:String,foreground=true,outcome="popup",delivering=false
    var instant=ContinuousClock.now
    var lastTimeout: (@MainActor () -> Void)?
    var onPrepareExecute:(@MainActor()->Void)?,onExecute:(@MainActor()->Void)?
    var createdURLs:[String]=[],lifetimes:[BrowserNativeExtensionAuthority.Current]=[]
    var sidePanels:[(String,Bool?)]=[],sidePanelResult=true
    var listing: ExtensionStoreLocation?
    var reviews: [ExtensionStoreLocation] = []
    lazy var requests:BrowserNativeExtensionRequests=BrowserNativeExtensionRequests(isReady:{true},isDelivering:{[weak self] in self?.delivering==true},isProvider:{[weak self] store in store.nativeExtensionControls === self?.requests},
        source:{[weak self] store,_ in guard let self,self.sourceAvailable else{return nil};return self.sources[ObjectIdentifier(store)]},
        popupSource:{[weak self] page,anchorForStore in
            guard let self,self.sourceAvailable,let index=self.pages.firstIndex(where:{$0 === page}),let anchor=anchorForStore(self.stores[index]) else{return nil}
            let key=ObjectIdentifier(self.stores[index])
            if anchor === self.anchors[index]{return self.sources[key]}
            if anchor === self.shortcutAnchors[index]{return self.shortcutSources[key]}
            return nil
        },
        managerSource:{[weak self] store,_ in
            guard let self,self.managerEnabled else{return nil}
            let profile=store.activeProfileID
            return BrowserNativeExtensionManagerAction(isCurrent:{[weak self] in self?.managerValid==true},perform:{[weak self] in
                guard let self, self.managerValid else { return false }
                self.managerOpens += 1; self.managerProfiles.append(profile); self.onManagerOpen?()
                return true
            })
        },
        schedule:{[weak self] in self?.queue.append($0)},startTimeout:{ [weak self] _, fire in
            self?.lastTimeout = fire
            return {}
        },now:{[weak self] in self?.instant ?? .now},isForeground:{[weak self] _ in self?.events.append("foreground");return self?.foreground==true},
        present:{[weak self] menu,_ in self?.events.append("menu");self?.menus.append(menu)})
    init(){popup="chrome-extension://"+String(repeating:"a",count:32)+"/popup.html"}
    func addWindow(isPrivate:Bool=false)->Int {
        let n=stores.count,key=SymmetricKey(data:Data(repeating:72,count:32))
        let store=BrowserStore(isPrivate:isPrivate,pageEngine:.chromium,dataRoot:root.appendingPathComponent(String(n)),keyProvider:{_ in key})
        let window=NSWindow(contentRect:NSRect(x:100+n*30,y:100,width:700,height:500),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.title="Alcove Extension Requests QA"
        let anchor=NSButton(title:"Extensions",target:nil,action:nil);anchor.frame=NSRect(x:20,y:400,width:120,height:30)
        let shortcutAnchor=NSView(frame:NSRect(x:676,y:476,width:1,height:1))
        window.contentView!.addSubview(anchor);window.contentView!.addSubview(shortcutAnchor);window.makeKeyAndOrderFront(nil)
        let page=Page();otherTabs.append(store.newTab(activate:false));windows.append(window);stores.append(store);anchors.append(anchor);shortcutAnchors.append(shortcutAnchor);pages.append(page)
        let authority=BrowserNativeExtensionAuthority(isCurrent:{[weak self] in
            guard let self else{return false};self.nativeChecks+=1;self.events.append("native");self.onNativeCheck?();return self.valid
        },cacheCurrent:{[weak self] in self?.valid==true},observe:{_ in {}},catalog:{[weak self] gate,done in
            self?.waits.append((gate,done));return{[weak self] in self?.cancels+=1}
        },states:{[weak self] ids,gate in
            guard let self,gate(),self.statesAvailable else{return nil};if !self.hasActionState{return [:]};return try? EngineExtensionActionState.decode([self.id:["title":"Owned action","badgeText":"","popup":self.popup,"enabled":self.actionEnabled]],extensionIDs:ids)
        },execute:{[weak self] _,gate in
            guard let self else{return nil};self.onPrepareExecute?();guard gate() else{return nil}
            self.executes+=1;self.onExecute?();return self.outcome
        },create:{[weak self] _,url,handoff,lifetime,_ in
            guard let self,handoff() else{return nil};self.creates+=1;self.createdURLs.append(url);self.lifetimes.append(lifetime);self.onCreate?()
            return BrowserNativeExtensionHostedView(show:{[weak self] _ in guard let self,handoff() else{return false};self.shows+=1;return true},dismiss:{},retire:{[weak self] in self?.retires+=1})
        },sidePanel:{[weak self] id,open in
            guard let self else{return false};self.sidePanels.append((id,open));return self.sidePanelResult
        },listingReview:{ [weak self] catalog in
            guard let self, let listing = self.listing else { return nil }
            return (listing, { [weak self] in self?.reviews.append(listing) })
        }, installedListingIsCurrent: { [weak self] expected in self?.listing == expected })
        sources[ObjectIdentifier(store)]=BrowserNativeExtensionSource(window:window,anchor:anchor,store:store,locate:{[weak self] in self?.canResolve==true ? authority:nil},cacheCurrent:{[weak self] in self?.valid==true})
        shortcutSources[ObjectIdentifier(store)]=BrowserNativeExtensionSource(window:window,anchor:shortcutAnchor,store:store,locate:{[weak self] in self?.canResolve==true ? authority:nil},cacheCurrent:{[weak self] in self?.valid==true})
        store.nativeExtensionControls=requests;requests.register(anchor:anchor,store:store);requests.registerShortcut(anchor:shortcutAnchor,store:store);return n
    }
    func popup(_ n:Int,id:String?=nil)->Bool {requests.receivePopup(["extensionId":id ?? self.id],page:pages[n])}
    func shortcut(_ n:Int,id:String?=nil)->Bool {requests.receiveShortcut(["extensionId":id ?? self.id],page:pages[n])}
    func open(_ n:Int){requests.open(from:anchors[n],store:stores[n])}
    func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<500)}}
    func catalog(enabled:Bool=true,blocked:Bool=false,include:Bool=true,duplicateName:Bool=false) -> EngineExtensionCatalog {
        let row:[String:Any]=["id":id,"name":"Owned action","version":"1","description":"","state":"enabled","location":"internal","enabled":enabled,
            "incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":true,"blockedByPolicy":blocked,
            "permissions":[],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
        var rows = include ? [row] : []
        if duplicateName {
            var other = row; other["id"] = String(repeating:"b",count:32)
            rows.insert(other, at: 0)
        }
        return try! EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":rows]))
    }
    func reply(_ index:Int=0,enabled:Bool=true,blocked:Bool=false,include:Bool=true){
        waits[index].1(.success(catalog(enabled: enabled, blocked: blocked, include: include)))
    }
    func cleanup(){requests.stop();flush();for window in windows{window.close()};for store in stores{store.shutdown()};try? FileManager.default.removeItem(at:root)}
}
