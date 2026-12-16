import Foundation
import BrowserCore

@main struct EngineExtensionSidePanelChecks {
    @MainActor static func main() {
        var checks=0,failures=0
        func check(_ condition:Bool,_ name:String){checks+=1;if !condition{failures+=1};print((condition ? "PASS: ":"FAIL: ")+name)}
        let id=String(repeating:"a",count:32),other=String(repeating:"b",count:32)
        check(EngineExtensionSidePanelRequest(["extensionId":id,"open":true])?.open==true,"Pinned open callback is accepted")
        check(EngineExtensionSidePanelRequest(["extensionId":id,"open":false])?.open==false,"Pinned close callback retains its original extension")
        for row:[String:Any] in [["extensionId":id,"open":1],["extensionId":other],["extensionId":"../panel","open":true],["extensionId":id,"open":"true"]] {
            check(EngineExtensionSidePanelRequest(row)==nil,"Malformed callback cannot open or close a panel")
        }
        check(EngineExtensionSidePanelSizing.width(preferred:360,available:1000)==360,"Ordinary pane keeps its chosen width")
        check(EngineExtensionSidePanelSizing.width(preferred:900,available:700)==380,"Narrow window preserves 320 points for its website")
        check(EngineExtensionSidePanelSizing.width(preferred:0,available:1000)==240,"Resizing respects the panel minimum")
        check(EngineExtensionSidePanelSizing.width(preferred:.nan,available:1000)==360,"Invalid saved width uses the usable default")
        check(EngineExtensionSidePanelSizing.width(preferred:360,available:300)==0,"Insufficient space never creates a negative website frame")
        let panelURL="chrome-extension://"+id+"/panel.html"
        check(EngineExtensionSidePanelRefresh.decide(currentURL:panelURL,effectiveURL:panelURL,extensionID:id) == .keep,"Global panel survives a new tab with the same effective resource")
        check(EngineExtensionSidePanelRefresh.decide(currentURL:panelURL,effectiveURL:"chrome-extension://"+id+"/other.html",extensionID:id) == .replace("chrome-extension://"+id+"/other.html"),"Per-tab resource change replaces the extension view")
        check(EngineExtensionSidePanelRefresh.decide(currentURL:panelURL,effectiveURL:nil,extensionID:id) == .close,"Disabled per-tab panel closes")
        final class ActivePage {var url:String?;init(_ url:String?){self.url=url}}
        final class WindowOwner {let root=NSObject();var active:ActivePage;init(_ page:ActivePage){active=page}}
        final class WeakButton {weak var value:NSObject?;init(_ value:NSObject?){self.value=value}}
        var toolbarButton:NSObject?=NSObject();let initiatingButton=WeakButton(toolbarButton)
        let owner=WindowOwner(ActivePage(panelURL))
        let resolver=EngineExtensionSidePanelSourceResolver<WindowOwner,NSObject,ActivePage>(rootAnchor:{$0.root},locate:{owner,anchor in anchor === owner.root ? owner.active:nil})
        var visibleURL:String?=panelURL,renewals=0,displayIdentity=UUID()
        let originalDisplay=displayIdentity
        func refreshActivePage(){
            guard let current=visibleURL,let page=resolver.resolve(owner:owner) else{return}
            switch EngineExtensionSidePanelRefresh.decide(currentURL:current,effectiveURL:page.url,extensionID:id){
            case .keep:break
            case .replace(let url):visibleURL=url;renewals+=1;displayIdentity=UUID()
            case .close:visibleURL=nil
            }
        }
        toolbarButton=nil
        check(initiatingButton.value==nil && resolver.resolve(owner:owner) === owner.active,"Post-admission source survives destruction of the initiating toolbar button")
        owner.active=ActivePage(panelURL);refreshActivePage()
        check(visibleURL==panelURL && displayIdentity==originalDisplay && renewals==0,"Fresh active page with same URL preserves the existing panel after toolbar replacement")
        owner.active=ActivePage("chrome-extension://"+id+"/per-tab.html");refreshActivePage()
        check(visibleURL=="chrome-extension://"+id+"/per-tab.html" && displayIdentity != originalDisplay && renewals==1,"Fresh active page with changed URL renews the panel after toolbar replacement")
        owner.active=ActivePage(nil);refreshActivePage()
        check(visibleURL==nil,"Fresh active page disabling its panel closes it after toolbar replacement")

        final class Resource {var dismissed=0,retired=0}
        var queue:[@MainActor()->Void]=[]
        func drain(){while !queue.isEmpty{queue.removeFirst()()}}
        func catalog(enabled:Bool=true)->EngineExtensionCatalog {
            let row:[String:Any] = ["id":id,"name":"Research Panel","version":"1","description":"","state":"enabled","location":"internal","enabled":enabled,"incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":true,"blockedByPolicy":false,"permissions":[],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
            return try! EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":[row]]))
        }
        var current=true,created:[String]=[],shown=0,closed=0,cancelled=0
        var answer:(@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void)?
        var observer:(@MainActor()->Void)?
        let resource=Resource()
        let session=EngineExtensionSidePanelSession<Resource>(extensionID:id,isCurrent:{current},cacheCurrent:{current},observe:{observer=$0;return{}},load:{gate,complete in answer=complete;return{cancelled+=1}},resolveURL:{"chrome-extension://"+$0+"/panel.html"},create:{url,gate,onClose in created.append(url);return resource},show:{_,name in shown+=1;return name=="Research Panel"},dismiss:{$0.dismissed+=1},retire:{$0.retired+=1},schedule:{queue.append($0)},closed:{closed+=1})
        session.start();check(created.isEmpty,"Callback captures no extension resource synchronously");drain()
        answer?(.success(catalog()));drain()
        check(created==["chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/panel.html"] && shown==1,"Catalog approval opens the exact extension resource")
        observer?();drain();check(!session.isClosed && resource.retired==0,"Benign owner notifications preserve an active panel")
        current=false;observer?();check(session.isClosed,"Cached owner revocation closes immediately before queued work")
        drain();session.close();drain()
        check(resource.dismissed==1 && resource.retired==1 && closed==1,"Source revocation dismisses and retires its resource once")
        check(cancelled==1,"Registry request cancellation is consumed once")

        func rejected(_ name:String,enabled:Bool=true,url:String?=nil,revokeInCreate:Bool=false){
            var live=true,count=0,display=0;let item=Resource()
            let job=EngineExtensionSidePanelSession<Resource>(extensionID:id,isCurrent:{live},cacheCurrent:{live},observe:{_ in{}},load:{_,done in done(.success(catalog(enabled:enabled)));return{}},resolveURL:{_ in url ?? "chrome-extension://"+id+"/panel.html"},create:{_,_,_ in count+=1;if revokeInCreate{live=false};return item},show:{_,_ in display+=1;return true},dismiss:{$0.dismissed+=1},retire:{$0.retired+=1},schedule:{queue.append($0)},closed:{})
            job.start();drain()
            check(job.isClosed && display==0 && (revokeInCreate ? (count==1 && item.retired==1):count==0),name)
        }
        rejected("Disabled registry entry cannot create a side panel",enabled:false)
        rejected("Foreign extension resource cannot create a side panel",url:"chrome-extension://"+other+"/panel.html")
        rejected("A resource returned after reentrant revocation is retired without display",revokeInCreate:true)

        current=true;var staleCreates=0
        let stale=EngineExtensionSidePanelSession<Resource>(extensionID:id,isCurrent:{current},cacheCurrent:{current},observe:{_ in{}},load:{_,done in answer=done;return{}},resolveURL:{_ in "chrome-extension://"+id+"/panel.html"},create:{_,_,_ in staleCreates+=1;return Resource()},show:{_,_ in true},dismiss:{_ in},retire:{_ in},schedule:{queue.append($0)},closed:{})
        stale.start();drain();stale.close();answer?(.success(catalog()));drain()
        check(staleCreates==0,"Late catalog completion cannot reopen a closed request")
        print("\(checks) side panel checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
