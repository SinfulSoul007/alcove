import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func run(_ body:(RequestFixture)->Void){let f=RequestFixture();body(f);f.cleanup()}
    @MainActor static func finish(_ f:RequestFixture,_ index:Int=0,enabled:Bool=true,blocked:Bool=false,include:Bool=true){
        f.flush();if f.waits.indices.contains(index){f.reply(index,enabled:enabled,blocked:blocked,include:include)};f.flush()
    }
    private enum WindowDepartureSetupError:Error {case initialFocus,otherFocus,returnedFocus}
    @MainActor static func realWindowDeparture() async throws {
        let f=RequestFixture(),a=f.addWindow(),b=f.addWindow();defer{f.cleanup()}
        func wait(_ condition:()->Bool) async throws->Bool {
            let deadline=ContinuousClock.now.advanced(by:.seconds(3))
            while !condition(),ContinuousClock.now<deadline{try await Task.sleep(for:.milliseconds(20))}
            return condition()
        }
        f.windows[a].makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        guard try await wait({NSApp.keyWindow === f.windows[a]}) else{throw WindowDepartureSetupError.initialFocus}
        let accepted=f.shortcut(a);f.flush()
        var departures=0
        let token=NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,object:f.windows[a],queue:.main){_ in MainActor.assumeIsolated{departures+=1}}
        defer{NotificationCenter.default.removeObserver(token)}
        f.windows[b].makeKeyAndOrderFront(nil)
        guard try await wait({NSApp.keyWindow === f.windows[b] && departures>0}) else{throw WindowDepartureSetupError.otherFocus}
        f.windows[a].makeKeyAndOrderFront(nil)
        guard try await wait({NSApp.keyWindow === f.windows[a]}) else{throw WindowDepartureSetupError.returnedFocus}
        if !f.waits.isEmpty{f.reply()};f.flush()
        print("Window departure probe: resign notifications=\(departures), actions=\(f.executes)")
        check(accepted && departures>0 && f.executes==0 && f.creates==0,"Real window departure and return cannot revive a waiting keyboard action")
    }
    @MainActor static func main() {
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task{@MainActor in do{try await run()}catch{print("FAIL: \(error)");exit(1)}}
        NSApp.run()
    }
    @MainActor static func run() async throws {
        try await runNativeExtensionWindowAnchorChecks(check:check)
        try runNativeExtensionMountReceiptChecks(check:check)
        run{f in let a=f.addWindow();f.delivering=true;let accepted=f.shortcut(a)
            check(accepted && f.nativeChecks==0 && f.waits.isEmpty && f.executes==0,"Shortcut receipt captures cached source without native work on callback stack")
            f.delivering=false;finish(f);check(f.executes==1 && f.shows==1 && f.menus.isEmpty,"Accepted action shortcut executes once and opens its owned popup directly")}
        run{f in let a=f.addWindow();f.popup="";f.outcome="none";let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.creates==0,"Action without popup still receives one actual user action")}
        run{f in let a=f.addWindow();let url="chrome-extension://"+f.id+"/changed.html";f.onExecute={f.popup=url};let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.createdURLs==[url],"Popup selection reads the state changed by executing the action")}
        run{f in let a=f.addWindow();f.actionEnabled=false;let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==0 && f.creates==0,"Disabled action cannot receive a shortcut user grant")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);finish(f,enabled:false);check(accepted && f.executes==0 && f.creates==0,"Disabled registry entry cannot execute a shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);finish(f,blocked:true);check(accepted && f.executes==0 && f.creates==0,"Policy-blocked extension cannot execute a shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);finish(f,include:false);check(accepted && f.executes==0 && f.creates==0,"Absent native catalog ID cannot execute a shortcut")}
        run{f in let a=f.addWindow();f.hasActionState=false;let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==0 && f.creates==0,"Absent action state cannot receive shortcut execution")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a,id:"invalid");f.flush();check(!accepted && f.waits.isEmpty && f.executes==0,"Malformed shortcut ID is declined without registry or native action")}
        run{f in let a=f.addWindow();f.requests.cancel(from:f.shortcutAnchors[a]);let accepted=f.shortcut(a);f.flush();check(!accepted && f.waits.isEmpty,"Unregistered callback source cannot borrow another toolbar anchor")}
        run{f in let a=f.addWindow(isPrivate:true);let accepted=f.shortcut(a);f.flush();check(!accepted && f.waits.isEmpty && f.executes==0,"Private shortcut source cannot borrow normal-profile controls")}
        run{f in let a=f.addWindow();f.sourceAvailable=false;let accepted=f.shortcut(a);f.flush();check(!accepted && f.waits.isEmpty,"Missing original source declines the synchronous shortcut acknowledgement")}
        run{f in let a=f.addWindow();f.anchors[a].isHidden=true;let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.shows==1,"Hidden sidebar toolbar does not disable a window-owned shortcut popup")}
        run{f in let a=f.addWindow();f.requests.cancel(from:f.anchors[a]);let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.shows==1,"Toolbar teardown preserves the independent window shortcut anchor")}
        run{f in let a=f.addWindow();f.anchors[a].isHidden=true;let accepted=f.popup(a);finish(f);check(accepted && f.executes==0 && f.shows==1,"Programmatic popup also uses the original visible window anchor with hidden sidebar")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);let replacement=NSView(frame:NSRect(x:650,y:476,width:1,height:1));f.windows[a].contentView!.addSubview(replacement);f.requests.registerShortcut(anchor:replacement,store:f.stores[a]);finish(f);check(accepted && f.executes==0 && f.waits.isEmpty,"Replacing the original window anchor revokes its queued shortcut")}
        run{f in let a=f.addWindow();f.stores[a].nativeExtensionControls=nil;let accepted=f.shortcut(a);f.flush();check(!accepted && f.waits.isEmpty,"Replaced native provider declines the original callback before acknowledgement")}
        run{f in let a=f.addWindow();f.requests.stop();let accepted=f.shortcut(a);f.flush();check(!accepted && f.waits.isEmpty,"Stopped provider cannot accept a native shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.windows[a].orderOut(nil);finish(f);check(accepted && f.waits.isEmpty && f.executes==0,"Window hidden before delivery cannot execute queued shortcut work")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a),original=f.stores[a].focusedID!;f.stores[a].select(f.otherTabs[a]);f.stores[a].select(original);finish(f);check(accepted && f.waits.isEmpty && f.executes==0,"A to B to A selection cannot restore an old shortcut's source")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.requests.cancel(from:f.shortcutAnchors[a]);finish(f);check(accepted && f.waits.isEmpty && f.executes==0,"Anchor cancellation revokes a shortcut before deferred lookup")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();f.foreground=false;finish(f);check(accepted && f.executes==0 && f.creates==0,"Foreground loss while catalog waits prevents shortcut execution")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.instant=f.instant.advanced(by:.seconds(8));finish(f);check(accepted && f.nativeChecks==0 && f.waits.isEmpty && f.executes==0,"Exact eight-second expiry refuses native work before deferred delivery")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();f.instant=f.instant.advanced(by:.seconds(8));finish(f);check(accepted && f.executes==0 && f.creates==0,"Expired catalog completion cannot execute or present a shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();f.instant=f.instant.advanced(by:.milliseconds(7999));finish(f);check(accepted && f.executes==1 && f.shows==1,"Live shortcut can execute immediately before its deadline")}
        run{f in let a=f.addWindow();let first=f.shortcut(a),second=f.shortcut(a);finish(f);check(first && second && f.waits.count==1 && f.executes==1,"Replacing queued shortcut consumes only the latest action once")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();let accepted=f.shortcut(b);f.flush();f.reply(0);f.flush();check(accepted && f.shows==1 && f.executes==0,"Shortcut in another window does not supersede a pending programmatic popup");f.reply(1);f.flush();check(f.shows==2 && f.executes==1,"Independent shortcut executes after the preserved programmatic popup")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();_ = f.shortcut(b);f.flush();if f.waits.count>1{f.reply(1)};f.flush();_ = f.popup(a,id:"invalid");f.reply(0);f.flush();check(f.shows==1 && f.executes==1 && f.retires==0,"Shortcut creation cannot clear the unrelated global programmatic promise slot")}
        run{f in let a=f.addWindow(),b=f.addWindow();let accepted=f.shortcut(a);f.flush();_ = f.popup(b);f.flush();f.reply(0);f.flush();check(accepted && f.executes==1 && f.shows==1,"New programmatic callback does not globally cancel an unrelated shortcut")}
        run{f in let a=f.addWindow();_ = f.popup(a);finish(f);check(f.executes==0 && f.shows==1,"Programmatic popup remains distinct and never grants another user action")}
        run{f in let a=f.addWindow();f.onPrepareExecute={f.foreground=false};let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==0 && f.creates==0,"Live handoff gate prevents action after native argument preparation loses foreground")}
        run{f in let a=f.addWindow();f.onExecute={f.requests.stop()};let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.creates==0,"Reentrant stop inside actual action prevents later popup creation")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);finish(f);f.foreground=false;f.instant=f.instant.advanced(by:.seconds(30));check(accepted && f.executes==1 && f.shows==1 && f.lifetimes.first?()==true,"Shown shortcut popup keeps its independent lifetime when it takes key focus")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();let accepted=f.shortcut(a,id:"invalid");f.reply(0);f.flush();check(!accepted && f.shows==1,"Declined shortcut does not supersede a programmatic native promise")}
        run{f in let a=f.addWindow();var accepted=0;for _ in 0..<65{if f.shortcut(a){accepted+=1}};finish(f);check(accepted==64 && f.executes==1 && f.waits.count==1,"Queue bound declines overflow without revoking its latest accepted shortcut")}
        run { f in
            let a=f.addWindow();f.outcome="sidePanel";f.popup=""
            let accepted=f.shortcut(a);finish(f)
            check(accepted && f.executes==1 && f.creates==0 && f.sidePanels.count==1 &&
                  f.sidePanels[0].0==f.id && f.sidePanels[0].1==nil && f.stores[a].message==nil,
                  "Successful side-panel shortcut delivers one exact request without a failure message")
        }
        run { f in
            let a=f.addWindow(),b=f.addWindow();f.outcome="sidePanel";f.popup="";f.sidePanelResult=false
            let accepted=f.shortcut(a);finish(f)
            check(accepted && f.executes==1 && f.creates==0 && f.sidePanels.count==1 &&
                  f.sidePanels[0].0==f.id && f.sidePanels[0].1==nil &&
                  f.stores[a].message=="The extension side panel could not open on this page." && f.stores[b].message==nil,
                  "Refused side-panel shortcut gives feedback only in its original window")
        }
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();if let done=f.waits.first?.1{done(.failure(.unavailable))};f.flush();check(accepted && f.executes==0 && f.creates==0,"Catalog failure retires accepted shortcut without native execution")}
        run{f in let a=f.addWindow();let rejected:[Any]=["",String(repeating:"a",count:31),String(repeating:"a",count:33),String(repeating:"A",count:32),String(repeating:"😀",count:8),NSNumber(value:1),NSNull()];let answers=rejected.map{f.requests.receiveShortcut(["extensionId":$0],page:f.pages[a])};f.flush();check(answers.allSatisfy{!$0} && f.waits.isEmpty,"Shortcut receipt rejects malformed native ID types and exact grammar boundaries")}
        // These catch lost foreground history, not merely a false foreground at delivery.
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a]);finish(f);check(accepted && f.waits.isEmpty && f.executes==0,"Original window departure before deferred delivery permanently retires its shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a]);f.foreground=true;finish(f);check(accepted && f.executes==0 && f.creates==0,"Returning to the original window cannot revive a catalog-waiting shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);f.flush();NotificationCenter.default.post(name:NSApplication.didResignActiveNotification,object:NSApp);f.foreground=true;finish(f);check(accepted && f.executes==0 && f.creates==0,"App departure and return cannot revive a waiting keyboard action")}
        run{f in let a=f.addWindow(),b=f.addWindow();let accepted=f.shortcut(a);f.flush();NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[b]);finish(f);check(accepted && f.executes==1 && f.shows==1,"An unrelated window's key departure preserves the original shortcut")}
        run{f in let a=f.addWindow();let accepted=f.shortcut(a);finish(f);NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a]);NotificationCenter.default.post(name:NSApplication.didResignActiveNotification,object:NSApp);f.foreground=false;f.flush();check(accepted && f.shows==1 && f.retires==0 && f.lifetimes.first?()==true,"Already shown shortcut popup preserves its own lifetime across key transfer")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(b);f.flush();let accepted=f.shortcut(a);f.flush();NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a]);f.reply(0);f.flush();if f.waits.count>1{f.reply(1)};f.flush();check(accepted && f.executes==0 && f.shows==1,"Keyboard departure cancels only its entry and preserves another window's programmatic promise")}
        run{f in let a=f.addWindow();f.onExecute={NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a])};let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==1 && f.shows==1,"Action's own key transfer after dispatch does not revoke its popup")}
        run{f in let a=f.addWindow();f.onPrepareExecute={NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:f.windows[a]);f.foreground=true};let accepted=f.shortcut(a);finish(f);check(accepted && f.executes==0 && f.creates==0,"Departure during native action preparation revokes the final user-action handoff")}
        try await realWindowDeparture()
        print("Native extension shortcuts: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
