import AppKit
import BrowserCore

/// Execute only on the qualified disposable runner. The sheet, table, popup
/// menu and buttons are production controls; only the engine transport is fake.
@MainActor private final class CastNativeFixture {
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    let owner=NSObject()
    var valid=true,queue:[@MainActor()->Void]=[],callbacks:[UUID:@MainActor()->Void]=[:]
    var started:[String]=[],stopped:[String]=[],closed:[Int32]=[]
    lazy var requests=EngineCastDialogRequests<NSWindow>(isReady:{true},isAlive:{true},schedule:{[unowned self] in queue.append($0)},
        present:BrowserCastDialog.present,start:{[unowned self] in started.append("\($0):\($1):\($2)")},
        stopRoute:{[unowned self] in stopped.append("\($0):\($1)")},close:{[unowned self] in closed.append($0)})
    func receive(_ payload:[String:Any]) {
        EngineNativeEvents.perform {
            requests.receive(payload,owner:ObjectIdentifier(owner)){[unowned self] in
                precondition(!EngineNativeEvents.isDelivering)
                return EnginePermissionTarget(surface:window,isPrivate:true,isCurrent:{[unowned self] in valid},
                    canPresent:{[unowned self] in window.attachedSheet==nil},observe:{[unowned self] changed in
                        let id=UUID();callbacks[id]=changed;return{[unowned self] in callbacks[id]=nil}
                    })
            }
        }
    }
    func flush(){var n=0;while !queue.isEmpty{queue.removeFirst()();n += 1;precondition(n<100)}}
    func revoke(){valid=false;for callback in Array(callbacks.values){callback()};flush()}
    func view<T:NSView>(_ id:String,as type:T.Type)->T? {
        guard let root=window.attachedSheet?.contentView else{return nil}
        func search(_ view:NSView)->T? {
            if view.accessibilityIdentifier()==id,let result=view as? T{return result}
            for child in view.subviews {if let result=search(child){return result}};return nil
        }
        return search(root)
    }
    var diagnostics:String {"pending=\(requests.pendingCount) sheet=\(window.attachedSheet != nil) queued=\(queue.count) start=\(started) stop=\(stopped) close=\(closed)"}
}
@main struct BrowserCastDialogNativeChecks {
    static func sink(_ id:String,state:String="available",modes:Int=15,route:String="",issue:String="")->[String:Any] {
        ["id":id,"name":id=="living-room" ? "Living Room":"Office","status":state.capitalized,"state":state,"icon":0,"modes":modes,"routeId":route,"issue":issue]
    }
    static func payload(_ id:Int=19,sinks:[[String:Any]]?=nil,denied:Bool=false,started:Bool=false)->[String:Any] {
        ["id":id,"open":true,"header":"Cast fixture page","permissionRejected":denied,"castingStarted":started,"sinks":sinks ?? [sink("living-room"),sink("office")]]
    }
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else{fputs("Requires qualified disposable macOS 26 ARM / Xcode 26.5 runner.\n",stderr);exit(78)}
        setbuf(stdout,nil)
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+60){fputs("FAIL: Native Cast controls watchdog expired\n",stderr);_exit(124)}
        NSApplication.shared.setActivationPolicy(.regular)
        Task{@MainActor in do{exit(try await run())}catch{print("FAIL: Native Cast controls precondition",error);exit(2)}}
        NSApp.run()
    }
    @MainActor static func run() async throws->Int32 {
        var checks=0,failures=0
        func check(_ value:Bool,_ name:String){checks += 1;if !value{failures += 1};print("\(value ? "PASS":"FAIL"): \(name)")}
        func wait(_ stage:String,diagnostics:@MainActor()->String,_ condition:@MainActor()->Bool) async throws {
            let deadline=ContinuousClock.now.advanced(by:.seconds(5))
            while !condition(),ContinuousClock.now<deadline{try await Task.sleep(for:.milliseconds(20))}
            guard condition() else{print("TRACE: wait timeout stage=\(stage) \(diagnostics())");throw CocoaError(.userCancelled)}
        }
        let f=CastNativeFixture();f.window.isReleasedWhenClosed=false;f.window.makeKeyAndOrderFront(nil)
        defer{f.requests.stop();f.flush();f.window.orderOut(nil)}
        f.receive(payload());check(f.window.attachedSheet==nil,"Engine delivery creates no native sheet synchronously");f.flush()
        try await wait("initial Cast sheet",diagnostics:{f.diagnostics}){f.window.attachedSheet?.isVisible==true}
        guard let table=f.view("alcove.cast.devices",as:NSTableView.self),let source=f.view("alcove.cast.source",as:NSPopUpButton.self),
              let start=f.view("alcove.cast.start",as:NSButton.self),let stop=f.view("alcove.cast.stop",as:NSButton.self),
              let done=f.view("alcove.cast.done",as:NSButton.self) else{throw CocoaError(.coderValueNotFound)}
        print("DIAGNOSTIC: Cast accessibility", "table", String(describing:table.accessibilityRole()), "source", String(describing:source.accessibilityRole()), "actions", [start,stop,done].map { String(describing:$0.accessibilityRole()) })
        check(table.accessibilityRole() == .table && source.accessibilityRole() == .popUpButton &&
              [start,stop,done].allSatisfy { $0.accessibilityRole() == .button },
              "Cast table, source picker and actions expose their native accessibility roles")
        check(table.numberOfRows==2 && source.numberOfItems==4 && start.isEnabled && !stop.isEnabled,"Actual native table and source controls expose the current engine snapshot")
        f.receive(payload(sinks:[sink("office"),sink("living-room")]));f.flush()
        check(table.selectedRow==1,"Native selection follows stable sink ID through a full row reorder")
        source.selectItem(withTag:8);_ = NSApp.sendAction(source.action!,to:source.target,from:source)
        start.performClick(nil);start.performClick(nil);f.flush()
        check(f.started == ["19:living-room:8"] && !start.isEnabled,"Actual source chooser and repeated Cast button dispatch the exact original device once")
        f.receive(payload(sinks:[sink("living-room",state:"connecting"),sink("office")]));f.flush()
        check(!start.isEnabled && !stop.isEnabled && f.window.attachedSheet != nil,"Connecting state remains visible until the engine confirms casting")
        f.receive(payload(started:true));f.flush()
        try await wait("confirmed Cast closes sheet",diagnostics:{f.diagnostics}){f.window.attachedSheet==nil}
        check(f.closed == [19] && f.callbacks.isEmpty,"Confirmed casting closes only this dialog and releases its observer")
        f.receive(payload(20,sinks:[sink("living-room",state:"connected",route:"profile-owned-route")]));f.flush()
        try await wait("reopen connected route",diagnostics:{f.diagnostics}){f.view("alcove.cast.stop",as:NSButton.self)?.isEnabled==true}
        let stopAgain=f.view("alcove.cast.stop",as:NSButton.self)!
        stopAgain.performClick(nil);stopAgain.performClick(nil);f.flush()
        check(f.stopped == ["20:profile-owned-route"] && !stopAgain.isEnabled,"Reopened native dialog stops its connected route once through the dialog-bound transport")
        f.receive(payload(20,sinks:[sink("living-room",state:"disconnecting",route:"profile-owned-route")]));f.flush()
        check(!stopAgain.isEnabled,"Native Stop remains disabled while disconnecting")
        f.view("alcove.cast.done",as:NSButton.self)!.performClick(nil);f.flush()
        try await wait("Done closes reopened dialog",diagnostics:{f.diagnostics}){f.window.attachedSheet==nil}
        f.receive(payload(21,denied:true));f.flush()
        try await wait("permission denied sheet",diagnostics:{f.diagnostics}){f.view("alcove.cast.message",as:NSTextField.self)?.stringValue.contains("denied")==true}
        check(f.view("alcove.cast.start",as:NSButton.self)?.isEnabled==false,"Native permission rejection is visible and cannot start casting")
        f.receive(payload(21,sinks:[sink("living-room",issue:"Fixture device connection failed")]));f.flush()
        check(f.view("alcove.cast.message",as:NSTextField.self)?.stringValue=="Fixture device connection failed","Native device issue is visible without claiming a connection")
        f.revoke()
        try await wait("scope revocation ends sheet",diagnostics:{f.diagnostics}){f.window.attachedSheet==nil}
        check(f.closed == [19,20,21] && f.callbacks.isEmpty,"Revoking the original scope closes its native sheet and observer")
        f.valid=true;f.receive(payload(22));f.flush()
        try await wait("cancel queued start sheet",diagnostics:{f.diagnostics}){f.view("alcove.cast.start",as:NSButton.self)?.isEnabled==true}
        f.view("alcove.cast.start",as:NSButton.self)!.performClick(nil)
        f.view("alcove.cast.done",as:NSButton.self)!.performClick(nil);f.flush()
        check(f.started == ["19:living-room:8"] && f.closed.last==22,"Actual Done button revokes a queued native Cast action")
        _=done
        print("Native Cast controls: \(checks) checks, \(failures) failures");return failures==0 ? 0:1
    }
}
