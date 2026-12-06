import AppKit
import CryptoKit
import BrowserCore

@MainActor final class RoutingProvider:NSObject,BrowserNativeExtensionControlling {
    var registrations=0,opens=0,cancels=0
    var onRegister:(@MainActor()->Void)?,onCancel:(@MainActor()->Void)?
    weak var lastAnchor:NSView?,lastStore:BrowserStore?
    func register(anchor:NSView,store:BrowserStore){registrations+=1;lastAnchor=anchor;lastStore=store;onRegister?()}
    func open(from anchor:NSView,store:BrowserStore){opens+=1;lastAnchor=anchor;lastStore=store}
    func cancel(from anchor:NSView){cancels+=1;lastAnchor=anchor;onCancel?()}
}
@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func main(){
        _ = NSApplication.shared;NSApp.setActivationPolicy(.regular)
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("AlcoveNativeControlRouting-"+UUID().uuidString)
        let key=SymmetricKey(data:Data(repeating:71,count:32))
        let native=BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("native"),keyProvider:{_ in key})
        let privateStore=BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("private"),keyProvider:{_ in key})
        let wk=BrowserStore(pageEngine:.webKit,dataRoot:root.appendingPathComponent("webkit"),keyProvider:{_ in key})
        defer{native.shutdown();privateStore.shutdown();wk.shutdown();try? FileManager.default.removeItem(at:root)}
        let window=NSWindow(contentRect:NSRect(x:100,y:100,width:700,height:500),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.title="Alcove Native Extension Routing QA";defer{window.close()}
        let button=NSButton(title:"Extensions",target:nil,action:nil),replacement=NSButton(title:"Extensions",target:nil,action:nil)
        button.frame=NSRect(x:10,y:400,width:100,height:30);replacement.frame=NSRect(x:120,y:400,width:100,height:30)
        window.contentView!.addSubview(button);window.contentView!.addSubview(replacement);window.makeKeyAndOrderFront(nil)
        let first=RoutingProvider(),second=RoutingProvider(),other=RoutingProvider()
        native.nativeExtensionControls=first;privateStore.nativeExtensionControls=other;wk.nativeExtensionControls=other
        let coordinator=ExtensionControls.Coordinator()
        coordinator.bind(store:native,web:nil,profileID:nil,button:button)
        check(first.registrations==1 && first.lastAnchor === button && first.lastStore === native,"Binding registers the original native store and toolbar anchor")
        coordinator.open(button)
        check(first.opens==1 && first.lastAnchor === button && first.lastStore === native,"Native toolbar dispatches to its actual provider without a WK view")
        native.isShuttingDown=true;coordinator.open(button);check(first.opens==1,"Shutdown prevents native toolbar requests");native.isShuttingDown=false
        window.orderOut(nil);coordinator.open(button);check(first.opens==1,"Hidden window cannot dispatch a native action menu");window.makeKeyAndOrderFront(nil)
        native.nativeExtensionControls=second;coordinator.open(button)
        check(first.opens==1 && second.opens==0,"Provider replacement revokes an old button binding before rebinding")
        coordinator.bind(store:native,web:nil,profileID:nil,button:replacement)
        check(first.cancels==1 && first.lastAnchor === button,"Rebinding cancels the exact old native anchor")
        check(second.registrations==1 && second.lastAnchor === replacement,"Replacement provider receives the new anchor")
        coordinator.open(button);check(second.opens==0,"An old sender cannot invoke a newly bound native provider")
        coordinator.open(replacement);check(second.opens==1,"Current replacement sender invokes its own provider")
        coordinator.unbindNativeControls(from:button);check(second.cancels==0,"Stale view teardown cannot cancel a replacement anchor")
        coordinator.unbindNativeControls(from:replacement);coordinator.unbindNativeControls(from:replacement)
        check(second.cancels==1 && second.lastAnchor === replacement,"Exact view teardown cancels once")
        coordinator.open(replacement);check(second.opens==1,"A dismantled native binding cannot open a menu")
        coordinator.bind(store:privateStore,web:nil,profileID:nil,button:button);coordinator.open(button)
        check(other.registrations==0 && other.opens==0,"Private native controls do not borrow normal-profile providers")
        coordinator.bind(store:wk,web:nil,profileID:nil,button:button)
        check(other.registrations==0 && other.cancels==0,"WK binding never registers with a native Chromium provider")
        coordinator.unbindNativeControls(from:button)
        check(other.cancels==0,"WK teardown never retires a native Chromium provider")
        native.nativeExtensionControls=first;coordinator.bind(store:native,web:nil,profileID:nil,button:button)
        first.onCancel={native.nativeExtensionControls=second;coordinator.bind(store:native,web:nil,profileID:nil,button:replacement)}
        coordinator.bind(store:wk,web:nil,profileID:nil,button:button);first.onCancel=nil
        coordinator.open(replacement);check(second.opens==2,"A bind reentering old cancellation retains its newer source")
        coordinator.open(button);check(second.opens==2,"Reentrant rebinding does not authorize the outgoing sender")
        second.onRegister={coordinator.unbindNativeControls(from:button)}
        coordinator.bind(store:native,web:nil,profileID:nil,button:button);second.onRegister=nil
        coordinator.open(button);check(second.opens==2,"Cancellation inside provider registration revokes the published binding")
        print("Native extension control routing: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
