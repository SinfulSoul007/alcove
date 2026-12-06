import AppKit
import SwiftUI
import BrowserCore
import ApplicationServices

/// Run only on the qualified disposable runner. This uses the actual row views
/// and confirmation presenter, without launching a vendor engine or opening files.
@main struct NativeDownloadActionsChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native download action checks outside the qualified disposable runner\n",stderr);exit(78)
        }
        NSApplication.shared.setActivationPolicy(.regular);setbuf(stdout,nil)
        Task{@MainActor in
            do{exit(try await run())}catch{print("FAIL: Native download actions:",error);exit(2)}
        }
        NSApp.run()
    }
    @MainActor final class Fixture {
        var valid=true,commands:[EngineDownloadsRequest]=[],decisions:[Bool]=[],opens:[String]=[],reveals:[String]=[]
        var rows:[[String:Any]]
        var presenter:NativeDownloadDangerConfirmation?
        init(_ rows:[[String:Any]]){self.rows=rows}
        lazy var session=EngineDownloadsSession(isPrivate:false,isCurrent:{[weak self] in self?.valid==true},schedule:{$0()},invoke:{[weak self] request,gate,answer in
            guard let self,gate() else{return {}}
            switch request {
            case .list:answer(.success(try! JSONSerialization.data(withJSONObject:["downloads":self.rows])))
            case .command(let id,let command):
                self.commands.append(request)
                if command == .keep,let index=self.rows.firstIndex(where:{$0["id"] as? String==id}) {self.rows[index]["dangerous"]=false}
                answer(.success(Data("{\"ok\":true}".utf8)))
            }
            return {}
        },changed:{})
        func confirm(id:String,window:NSWindow,presentationWindow:NSWindow?=nil) {
            guard let approval=session.requestDangerousDownloadApproval(id:id) else{return}
            let presenter=NativeDownloadDangerConfirmation(approval:approval,window:window,presentationWindow:presentationWindow,isCurrent:{[weak self] in
                self?.valid==true && self?.session.isDangerousDownloadApprovalCurrent(approval)==true
            },complete:{[weak self] accepted in
                guard let self else{return};self.decisions.append(accepted)
                if accepted {_=self.session.confirmDangerousDownload(approval)}
                else {self.session.cancelDangerousDownloadApproval(approval)}
            })
            self.presenter=presenter;_ = presenter.present()
        }
    }
    @MainActor final class LibraryState:ObservableObject {@Published var visible=true}
    struct LibrarySheet:View {
        @ObservedObject var state:LibraryState
        let rows:NativeDownloadRows
        var body:some View {
            Color.clear.frame(width:900,height:500).sheet(isPresented:$state.visible) {
                VStack {Text("Your Library");rows}.frame(width:900,height:450)
            }
        }
    }
    static let safeID="11111111-1111-4111-8111-111111111111",unsafeID="22222222-2222-4222-8222-222222222222"
    static func row(id:String,dangerous:Bool)->[String:Any] {
        ["id":id,"url":"https://downloads.example/file","filename":dangerous ? "unsafe.txt":"saved.txt",
         "path":dangerous ? "/tmp/unsafe.txt":"/tmp/saved.txt","state":"finished","paused":false,
         "received":12.0,"total":12.0,"speed":0.0,"mimeType":"text/plain","dangerous":dangerous,
         "error":NSNull(),"offTheRecord":false,"startTime":1730000000000.0,"sha256":NSNull()]
    }
    @MainActor static func run() async throws->Int32 {
        var checks=0,failures=0
        func check(_ value:Bool,_ name:String){checks+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
        func wait(_ condition:()->Bool) async->Bool {
            let deadline=ContinuousClock.now.advanced(by:.seconds(3))
            while !condition(),ContinuousClock.now<deadline {try? await Task.sleep(for:.milliseconds(20))}
            return condition()
        }
        func attribute(_ node:AnyObject,_ name:NSAccessibility.Attribute)->Any? {
            let selector=NSSelectorFromString("accessibilityAttributeValue:")
            guard let object=node as? NSObject,object.responds(to:selector) else{return nil}
            return object.perform(selector,with:name.rawValue)?.takeUnretainedValue()
        }
        func elements(_ root:Any)->[AnyObject] {
            var result:[AnyObject]=[],visited:Set<ObjectIdentifier>=[]
            func walk(_ value:Any) {
                let node=value as AnyObject
                guard result.count<3000,visited.insert(ObjectIdentifier(node)).inserted else{return}
                result.append(node)
                ((attribute(node,.children) as? [Any] ?? [])+(node.accessibilityChildren?() ?? [])).forEach(walk)
            }
            walk(root);return result
        }
        func element(_ id:String,in view:NSView)->AnyObject? {
            elements(view).first{(attribute($0,.identifier) as? String ?? $0.accessibilityIdentifier?())==id}
        }
        func press(_ node:AnyObject?) {
            guard let node else{return}
            let names=NSSelectorFromString("accessibilityActionNames"),perform=NSSelectorFromString("accessibilityPerformAction:")
            if let object=node as? NSObject,object.responds(to:names),object.responds(to:perform),
               let actions=object.perform(names)?.takeUnretainedValue() as? [String],actions.contains(NSAccessibility.Action.press.rawValue) {
                _=object.perform(perform,with:NSAccessibility.Action.press.rawValue)
            } else {_=node.accessibilityPerformPress?()}
        }
        func button(_ title:String,in window:NSWindow?)->NSButton? {
            func find(_ view:NSView)->NSButton? {
                if let button=view as? NSButton,button.title==title {return button}
                return view.subviews.lazy.compactMap(find).first
            }
            return window?.contentView.flatMap(find)
        }
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        let other=NSWindow(contentRect:NSRect(x:0,y:0,width:400,height:300),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        for window in [window,other] {window.isReleasedWhenClosed=false;window.makeKeyAndOrderFront(nil)}
        defer{window.contentView=nil;window.close();other.close()}
        let fixture=Fixture([row(id:safeID,dangerous:false),row(id:unsafeID,dangerous:true)])
        fixture.session.refresh()
        let libraryState=LibraryState()
        var presentationWindow:NSWindow?
        let rows=NativeDownloadRows(entries:fixture.session.entries,busy:false,perform:{command,item,presentation in
            presentationWindow=presentation.window
            if command == .keep {fixture.confirm(id:item.id,window:window,presentationWindow:presentation.window)}
            else {_=fixture.session.perform(command,id:item.id)}
        },reveal:{fixture.reveals.append($0.id)},open:{fixture.opens.append($0.id)})
        let hosting=NSHostingView(rootView:LibrarySheet(state:libraryState,rows:rows))
        hosting.safeAreaRegions=[];hosting.sizingOptions=[];window.contentView=hosting
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        _=await Task.detached {
            var value:CFTypeRef?
            return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()),kAXWindowsAttribute as CFString,&value) == .success
        }.value
        check(await wait{window.attachedSheet?.contentView != nil},"The actual SwiftUI Library-style sheet occupies the physical owner's sheet slot")
        guard let libraryWindow=window.attachedSheet,let libraryContent=libraryWindow.contentView else {
            print("FAIL: SwiftUI Library sheet did not mount");return 1
        }
        func confirmationSheet()->NSWindow? {window.sheets.first{button("Keep Download",in:$0) != nil}}
        _=await wait{libraryContent.layoutSubtreeIfNeeded();return element("native-download-open-"+safeID,in:libraryContent) != nil}
        check(element("native-download-open-"+safeID,in:libraryContent) != nil,"Completed safe native row exposes explicit Open")
        check(element("native-download-open-"+unsafeID,in:libraryContent)==nil && element("native-download-reveal-"+unsafeID,in:libraryContent)==nil,"Unsafe native row exposes neither Open nor Finder")
        press(element("native-download-open-"+safeID,in:libraryContent))
        check(fixture.opens==[safeID] && fixture.commands.isEmpty,"Clicking actual Open routes only the selected completed row")
        let foreign=Fixture([row(id:unsafeID,dangerous:true)]);foreign.session.refresh()
        let foreignApproval=foreign.session.requestDangerousDownloadApproval(id:unsafeID)!
        let foreignPresenter=NativeDownloadDangerConfirmation(approval:foreignApproval,window:window,presentationWindow:other,isCurrent:{true},complete:{_ in})
        let foreignPresented=foreignPresenter.present()
        check(!foreignPresented,"A foreign presentation window cannot borrow the original Library's physical owner")
        if foreignPresented {foreignPresenter.cancel();_=await wait{confirmationSheet()==nil}}
        press(element("native-download-keep-"+unsafeID,in:libraryContent))
        check(await wait{confirmationSheet() != nil},"Keep presents a critical confirmation while the Library sheet remains open")
        check(presentationWindow === libraryWindow,"The row action captures the actual Library sheet's window")
        check(libraryState.visible && libraryWindow.sheetParent === window && !fixture.session.isStopped,"Critical confirmation retains the original Library and download session")
        check(other.attachedSheet==nil,"Unsafe-download confirmation never follows the other key window")
        check(confirmationSheet()?.defaultButtonCell?.title=="Cancel","Return defaults to cancellation, never unsafe approval")
        check(fixture.commands.isEmpty,"Presenting unsafe confirmation performs no native mutation")
        button("Cancel",in:confirmationSheet())?.performClick(nil)
        check(await wait{fixture.decisions==[false] && confirmationSheet()==nil && window.attachedSheet === libraryWindow},"Cancel dismisses the actual sheet and refuses unsafe approval")
        check(fixture.commands.isEmpty,"Cancel sends no native Keep command")
        press(element("native-download-keep-"+unsafeID,in:libraryContent))
        _=await wait{confirmationSheet() != nil}
        button("Keep Download",in:confirmationSheet())?.performClick(nil)
        check(await wait{fixture.commands==[.command(id:unsafeID,command:.keep)]},"Explicit Keep in actual sheet dispatches only the confirmed unsafe GUID")
        check(fixture.opens==[safeID],"Keeping an unsafe download does not open any file")
        check(libraryState.visible && libraryWindow.sheetParent === window && !fixture.session.isStopped,"Accepting Keep leaves the original Library session mounted")
        _=await wait{confirmationSheet()==nil && window.attachedSheet === libraryWindow}
        let revoked=Fixture([row(id:unsafeID,dangerous:true)]);revoked.session.refresh();revoked.confirm(id:unsafeID,window:window,presentationWindow:libraryWindow)
        _=await wait{confirmationSheet() != nil};revoked.valid=false
        button("Keep Download",in:confirmationSheet())?.performClick(nil)
        check(await wait{revoked.decisions==[false]},"Revocation while actual sheet is visible refuses approval")
        check(revoked.commands.isEmpty,"Revoked actual confirmation sends no native mutation")
        _=await wait{confirmationSheet()==nil && window.attachedSheet === libraryWindow}
        let cancelled=Fixture([row(id:unsafeID,dangerous:true)]);cancelled.session.refresh();cancelled.confirm(id:unsafeID,window:window,presentationWindow:libraryWindow)
        _=await wait{confirmationSheet() != nil}
        EngineNativeEvents.perform{cancelled.presenter?.cancel()}
        check(cancelled.decisions==[false],"Native-callback cancellation latches before deferred sheet cleanup")
        check(await wait{confirmationSheet()==nil && window.attachedSheet === libraryWindow},"Deferred cancellation removes only the confirmation and restores the Library sheet")
        check(cancelled.commands.isEmpty,"Native-callback cancellation never dispatches Keep")
        print("\(checks-failures)/\(checks) native download action checks passed")
        return failures==0 ? 0:1
    }
}
