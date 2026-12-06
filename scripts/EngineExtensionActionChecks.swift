import Foundation
import BrowserCore

@main struct Checks {
    @MainActor static var count=0, failures=0
    @MainActor static func check(_ value:Bool,_ label:String) {
        count+=1; if !value {failures+=1}; print("\(value ? "PASS" : "FAIL"): \(label)")
    }
    static let a=String(repeating:"a",count:32),b=String(repeating:"b",count:32)
    static func row(_ changes:[String:Any]=[:])->[String:Any] {
        var r:[String:Any]=["title":"Blocker\nOptions", "badgeText":"12", "popup":"chrome-extension://\(a)/popup.html?mode=1#top", "enabled":true,
            "badgeColor":"#ff0000","badgeTextColor":NSNull(),"icon":"data:image/png;base64,ignored"]
        for(k,v) in changes {r[k]=v};return r
    }
    @MainActor static func rejects(_ r:[String:Any],_ label:String,ids:[String]?=nil) {
        do {_ = try EngineExtensionActionState.decode(r,extensionIDs:ids ?? [a]);check(false,label)}
        catch {check((error as? EngineExtensionCatalogFailure) == .invalidReply,label)}
    }
    @MainActor static func metadata() throws {
        let states=try EngineExtensionActionState.decode([a:row()],extensionIDs:[a,b])
        check(states.count==1 && states[b]==nil,"Missing native action remains absent")
        let state=states[a]!
        check(state.extensionID==a && state.title=="Blocker\nOptions" && state.badgeText=="12" && state.enabled,"Native action fields survive")
        check(state.popupURL=="chrome-extension://\(a)/popup.html?mode=1#top","Same-extension popup preserves query and fragment")
        check(state.menuTitle(fallback:"Catalog Name")=="Blocker Options","Multiline title becomes one menu line")
        let empty=try EngineExtensionActionState.decode([a:row(["title":" \n\t ","popup":"","enabled":false])],extensionIDs:[a])[a]!
        check(empty.menuTitle(fallback:"Catalog Name")=="Catalog Name" && empty.popupURL==nil && !empty.enabled,"Blank action title falls back and no-popup stays nil")
        check(try EngineExtensionActionState.decode([:],extensionIDs:[a]).isEmpty,"No native actions is a valid empty result")
        rejects([b:row()],"Unexpected native action ID rejects whole result")
        rejects([a:row()],"Duplicate request IDs reject",ids:[a,a])
        rejects([a:row()],"Malformed requested extension ID rejects",ids:["wrong"])
        rejects([a:"wrong"],"Non-dictionary action rejects")
        for key in ["title","badgeText","popup","enabled"] {var r=row();r.removeValue(forKey:key);rejects([a:r],"Missing \(key) rejects")}
        for value:Any in [1,0,"true",NSNull()] {rejects([a:row(["enabled":value])],"Non-Boolean enabled \(value) rejects")}
        rejects([a:row(["title":String(repeating:"x",count:16385)])],"Oversize action title rejects")
        rejects([a:row(["badgeText":String(repeating:"x",count:1025)])],"Oversize badge rejects")
        rejects([a:row(["title":"Bad\u{0}Title"])],"NUL title rejects")
        rejects([a:row(["badgeText":"12\n34"])],"Multiline badge rejects")
        let limit=try EngineExtensionActionState.decode([a:row(["title":String(repeating:"é",count:8192),"badgeText":String(repeating:"x",count:1024)])],extensionIDs:[a])[a]!
        check(limit.title.utf8.count==16384 && limit.badgeText.count==1024,"Exact title/badge byte limits survive")
        check(limit.menuTitle(fallback:"Catalog").count<=129,"Long menu title has bounded display length")
        let badURLs=["https://\(a)/popup.html","chrome-extension://\(b)/popup.html","chrome-extension://user@\(a)/x","chrome-extension://\(a):80/x",
            "chrome-extension://%61\(a.dropFirst())/x","chrome-extension://\(a).evil/x","chrome-extension://\(a)\\evil/x",
            "chrome-extension://\(a)/a b","chrome-extension://\(a)/a\n","chrome-extension://\(a)/%zz","chrome-extension://\(a)"]
        for url in badURLs {check(EngineExtensionActionState.popupURL(url,extensionID:a)==nil,"Unsafe popup URL rejects: \(url.debugDescription)")}
        check(EngineExtensionActionState.popupURL("chrome-extension://\(a)/%E2%9C%93.html",extensionID:a) != nil,"Canonical escaped resource path accepted")
        rejects([a:row(["popup":"https://example.test/"])],"Foreign popup rejects complete action result")
        rejects([a:row(["popup":"chrome-extension://\(a)/"+String(repeating:"x",count:8192)])],"Oversize popup rejects")
        rejects([a:row(),b:row(["enabled":1])],"One malformed row prevents partial native action menu",ids:[a,b])
        let many=(0...4096).map{_ in a}; rejects([:],"Request ID budget enforced",ids:many)
        let fallback=EngineExtensionPopupSize(preferredWidth:0,preferredHeight:.nan)
        check(fallback.width==360 && fallback.height==420,"Absent or invalid preferred size uses360x420")
        let clamped=EngineExtensionPopupSize(preferredWidth:9000,preferredHeight:9000)
        check(clamped.width==800 && clamped.height==600,"Popup maximum matches real engine800x600")
        let small=EngineExtensionPopupSize(preferredWidth:1,preferredHeight:1)
        check(small.width==25 && small.height==25,"Popup minimum matches real engine25x25")
        let screen=EngineExtensionPopupSize(preferredWidth:800,preferredHeight:600,availableWidth:500,availableHeight:300)
        check(screen.width==500 && screen.height==300,"Popup fits available screen")
        let tiny=EngineExtensionPopupSize(preferredWidth:1,preferredHeight:1,availableWidth:10,availableHeight:12)
        check(tiny.width==10 && tiny.height==12,"Physical bounds win over preferred minimum")
        let invalid=EngineExtensionPopupSize(preferredWidth:.infinity,preferredHeight:-1,availableWidth:.nan,availableHeight:0)
        check(invalid.width==360 && invalid.height==420,"Nonfinite screen/preferred sizes remain finite")
    }
    @MainActor final class Resource {var shown=0,dismissed=0,retired=0}
    @MainActor final class Fixture {
        var current=true, queue:[@MainActor()->Void]=[], observation:(@MainActor()->Void)?
        var observations=0,cancellations=0,created:[Resource]=[]
        var duringCurrent:(@MainActor()->Void)?,duringObserve:(@MainActor()->Void)?,duringCreate:(@MainActor()->Void)?,duringShow:(@MainActor()->Void)?,duringDismiss:(@MainActor()->Void)?
        var createNil=false,showResult=true
        var session:EngineExtensionViewSession<Resource>!
        init() {
            session=EngineExtensionViewSession(isCurrent:{[weak self] in guard let self else{return false}; self.duringCurrent?();return self.current},
                observe:{[weak self] callback in guard let self else{return {}};self.observations+=1;self.observation=callback;self.duringObserve?();return{[weak self] in self?.cancellations+=1;self?.observation=nil}},
                create:{[weak self] in guard let self else{return nil};self.duringCreate?();if self.createNil{return nil};let r=Resource();self.created.append(r);return r},
                show:{[weak self] r in guard let self else{return false};r.shown+=1;self.duringShow?();return self.showResult},
                dismiss:{[weak self] r in r.dismissed+=1;self?.duringDismiss?()},retire:{$0.retired+=1},
                schedule:{[weak self] work in self?.queue.append(work)})
        }
        func flush(){var limit=0;while !queue.isEmpty {let action=queue.removeFirst();action();limit+=1;precondition(limit<100,"Unbounded lifecycle scheduling")}}
    }
    @MainActor static func lifecycle() async {
        do {
            let f=Fixture();f.session.start();check(f.created.isEmpty,"Native view creation leaves the caller stack")
            f.flush();check(f.created.count==1 && f.created[0].shown==1 && !f.session.isClosed,"Current source shows one owned resource")
            f.session.start();f.flush();check(f.created.count==1,"Repeated start does not create a second resource")
            f.session.close();check(f.session.isClosed && f.created[0].retired==0,"Close revokes before deferred retirement")
            f.session.close();f.flush();check(f.created[0].dismissed==1 && f.created[0].retired==1 && f.cancellations==1,"Double close cleans content and observation exactly once")
        }
        do {let f=Fixture();f.session.start();f.current=false;f.flush();check(f.created.isEmpty && f.session.isClosed,"Source lost before deferred create opens nothing")}
        do {let f=Fixture();f.session.close();f.session.start();f.flush();check(f.created.isEmpty && f.observations==0,"Closed session cannot restart")}
        do {let f=Fixture();f.duringCurrent={[weak f] in f?.session.close()};f.session.start();f.flush();check(f.created.isEmpty && f.session.isClosed,"Reentrant close in current query prevents creation")}
        do {let f=Fixture();f.duringObserve={[weak f] in f?.session.close()};f.session.start();f.flush();check(f.created.isEmpty && f.cancellations==1,"Observer cancel handle arriving after close is still released")}
        do {let f=Fixture();f.duringObserve={[weak f] in f?.current=false;f?.observation?()};f.session.start();f.flush();check(f.created.isEmpty && f.cancellations==1,"Synchronous source observation invalidates before create")}
        do {let f=Fixture();f.duringCreate={[weak f] in f?.session.close()};f.session.start();f.flush();check(f.created.count==1 && f.created[0].shown==0 && f.created[0].retired==1,"Resource returned after reentrant close is retired without showing")}
        do {let f=Fixture();f.duringCreate={[weak f] in f?.current=false};f.session.start();f.flush();check(f.created[0].shown==0 && f.created[0].retired==1,"Source changed inside creation retires orphan")}
        do {let f=Fixture();f.createNil=true;f.session.start();f.flush();check(f.session.isClosed && f.cancellations==1,"Native creation refusal releases observation")}
        do {let f=Fixture();f.showResult=false;f.session.start();f.flush();check(f.session.isClosed && f.created[0].retired==1 && f.created[0].dismissed==1,"Failed presentation releases actual owned resource")}
        do {let f=Fixture();f.duringShow={[weak f] in f?.session.close()};f.session.start();f.flush();check(f.created[0].shown==1 && f.created[0].retired==1,"Reentrant dismiss while showing retires once")}
        do {let f=Fixture();f.duringShow={[weak f] in f?.current=false};f.session.start();f.flush();check(f.session.isClosed && f.created[0].retired==1,"Source change while showing closes popup")}
        do {let f=Fixture();f.session.start();f.flush();f.current=false;f.observation?();f.observation?();check(f.created[0].retired==0,"Source callbacks defer native cleanup");f.flush();check(f.session.isClosed && f.created[0].retired==1 && f.cancellations==1,"Coalesced stale-source validation retires popup once")}
        do {let f=Fixture();f.session.start();f.flush();f.session.resourceClosed();f.session.resourceClosed();f.flush();check(f.session.isClosed && f.created[0].dismissed==1 && f.created[0].retired==1,"Native view-close notification dismisses one host popup")}
        do {let f=Fixture();f.duringDismiss={[weak f] in f?.session.close();f?.session.reconcile()};f.session.start();f.flush();f.session.close();f.flush();check(f.created[0].retired==1 && f.cancellations==1,"Reentrant cleanup cannot retire twice")}
        do {let f=Fixture();f.session.start();weak var weakSession=f.session;f.session=nil;await Task.yield();f.flush();check(weakSession==nil && f.created.isEmpty,"Queued create does not retain a deinitialized owner");weakSession=nil}
        do {let f=Fixture();f.session.start();f.flush();let r=f.created[0];weak var weakSession=f.session;f.session=nil;for _ in 0..<5 {await Task.yield()};f.flush();check(weakSession==nil && r.retired==1 && r.dismissed==1 && f.cancellations==1,"Deinit cleanup independently retires the owned resource");weakSession=nil}
    }
    @MainActor static func deadlineChecks(){
        let start=ContinuousClock.now
        var deadline=EngineExtensionPopupDeadline(startedAt:start)
        check(deadline.allows(at:start.advanced(by:.seconds(7))),"Queued popup remains eligible before its host deadline")
        check(!deadline.allows(at:start.advanced(by:.seconds(8))),"Host popup expires before the native10s pending timer")
        check(!deadline.markPresented(at:start.advanced(by:.seconds(8))),"An expired popup cannot acquire presentation lifetime")
        var shown=EngineExtensionPopupDeadline(startedAt:start)
        check(shown.markPresented(at:start.advanced(by:.seconds(1))) && shown.allows(at:start.advanced(by:.seconds(60))),"Shown popup lifetime is independent of its initial request timer")
        check(!deadline.markPresented(at:start.advanced(by:.seconds(9))),"Late repeated presentation stays refused")
    }
    @MainActor static func main() async {
        do{try metadata()}catch{check(false,"Unexpected metadata error: \(error)")}
        deadlineChecks()
        await lifecycle()
        print("Extension actions: \(count) checks, \(failures) failures")
        if failures>0{exit(1)}
    }
}
