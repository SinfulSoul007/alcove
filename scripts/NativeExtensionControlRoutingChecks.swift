import AppKit
import CryptoKit
import BrowserCore

@MainActor final class RoutingProvider:NSObject,BrowserNativeExtensionControlling {
    var registrations=0,opens=0,cancels=0
    var onRegister:(@MainActor()->Void)?,onCancel:(@MainActor()->Void)?
    weak var lastAnchor:NSView?,lastStore:BrowserStore?,privateOwner:BrowserStore?
    var onPrivateEligibility:(@MainActor(BrowserStore)->Void)?
    func canManagePrivateExtensions(in store:BrowserStore)->Bool {onPrivateEligibility?(store);return privateOwner === store}
    func register(anchor:NSView,store:BrowserStore){registrations+=1;lastAnchor=anchor;lastStore=store;onRegister?()}
    func open(from anchor:NSView,store:BrowserStore){opens+=1;lastAnchor=anchor;lastStore=store}
    func cancel(from anchor:NSView){cancels+=1;lastAnchor=anchor;onCancel?()}
}
@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func main(){
        guard CaptureRuntime.qualified() else{fputs("Requires qualified disposable macOS26 ARM/Xcode26.5 runner\n",stderr);exit(78)}
        setbuf(stdout,nil)
        DispatchQueue.global().asyncAfter(deadline:.now()+60){fputs("FAIL: native extension routing watchdog\n",stderr);_exit(124)}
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
        let privateProvider=RoutingProvider(),foreignProvider=RoutingProvider(),normalProbe=RoutingProvider()
        let privateCoordinator=ExtensionControls.Coordinator()
        privateProvider.privateOwner=privateStore;privateStore.nativeExtensionControls=privateProvider
        privateCoordinator.bind(store:privateStore,web:nil,profileID:nil,button:button)
        privateCoordinator.open(button)
        check(privateProvider.registrations==1 && privateProvider.opens==1 && privateProvider.lastStore === privateStore,
              "An explicit exact-owner private provider receives its own toolbar action before a website exists")
        privateProvider.privateOwner=nil;privateCoordinator.open(button)
        check(privateProvider.opens==1,"Revoking private eligibility blocks a still-bound toolbar before SwiftUI rebinding")
        privateProvider.privateOwner=privateStore
        EngineNativeEvents.perform{privateCoordinator.open(button)}
        check(privateProvider.opens==1,"Private toolbar UI never dispatches on the engine delivery stack")
        privateCoordinator.open(replacement)
        check(privateProvider.opens==1,"A foreign private toolbar sender cannot use the current owner's capability")
        privateProvider.onPrivateEligibility={_ in
            privateProvider.onPrivateEligibility=nil
            native.nativeExtensionControls=normalProbe
            privateCoordinator.bind(store:native,web:nil,profileID:nil,button:replacement)
        }
        privateCoordinator.bind(store:privateStore,web:nil,profileID:nil,button:button)
        privateCoordinator.open(replacement)
        check(normalProbe.registrations==1 && normalProbe.opens==1 && privateProvider.opens==1,
              "A reentrant eligibility query preserves the newer original normal binding")
        privateCoordinator.open(button)
        check(privateProvider.opens==1 && normalProbe.opens==1,"A private outgoing sender cannot revive after a reentrant capability query")
        privateCoordinator.bind(store:privateStore,web:nil,profileID:nil,button:button)
        privateProvider.onPrivateEligibility={_ in privateStore.nativeExtensionControls=foreignProvider}
        privateCoordinator.open(button);privateProvider.onPrivateEligibility=nil
        check(privateProvider.opens==1 && foreignProvider.opens==0,
              "Provider replacement during private capability validation authorizes neither old nor foreign provider")
        privateStore.nativeExtensionControls=privateProvider
        privateCoordinator.bind(store:privateStore,web:nil,profileID:nil,button:button)
        privateCoordinator.unbindNativeControls(from:button)
        privateCoordinator.open(button)
        check(privateProvider.opens==1,"Private view teardown revokes the captured native provider")
        privateCoordinator.bind(store:privateStore,web:nil,profileID:nil,button:button)
        privateProvider.onPrivateEligibility={_ in window.orderOut(nil)}
        privateCoordinator.open(button);privateProvider.onPrivateEligibility=nil
        check(privateProvider.opens==1,"A private capability query cannot dispatch after hiding its source window")
        window.makeKeyAndOrderFront(nil)
        privateProvider.onPrivateEligibility={_ in privateStore.isShuttingDown=true}
        privateCoordinator.open(button);privateProvider.onPrivateEligibility=nil
        check(privateProvider.opens==1,"Shutdown during private capability validation prevents toolbar dispatch")
        privateStore.isShuttingDown=false
        let movedWindow=NSWindow(contentRect:NSRect(x:820,y:100,width:400,height:300),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        movedWindow.isReleasedWhenClosed=false;defer{movedWindow.close()}
        privateProvider.onPrivateEligibility={_ in movedWindow.contentView!.addSubview(button)}
        privateCoordinator.open(button);privateProvider.onPrivateEligibility=nil
        check(privateProvider.opens==1,"Moving a private toolbar anchor during validation cannot transfer its source authority")
        window.contentView!.addSubview(button)
        print("Native extension control routing: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
