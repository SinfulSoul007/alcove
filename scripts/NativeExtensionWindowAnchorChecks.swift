import AppKit
import BrowserCore

/// Real native window host + real request coordinator. Only the absent installed
/// engine operations use the shared, source-bound transport fixture.
@MainActor func runNativeExtensionWindowAnchorChecks(check:(Bool,String)->Void) async throws {
    let f=RequestFixture(),a=f.addWindow();defer{f.cleanup()}
    let window=f.windows[a],store=f.stores[a],container=window.contentView!
    let updates=UpdateController(installedTag:"v0.0.0-preview.1",trustedSigningKey:nil,transport:{_ in throw CancellationError()})
    let host=try BrowserNativeWindowHost(window:window,container:container,ownerID:UUID(),store:store,updates:updates)
    defer{host.unmount()}
    func settle() async throws {for _ in 0..<12{window.contentView?.layoutSubtreeIfNeeded();window.displayIfNeeded();try await Task.sleep(for:.milliseconds(20))}}
    try await settle()
    guard let anchor=host.extensionShortcutAnchor else{check(false,"Mounted native window supplies an independent extension anchor");return}
    check(anchor.window === window && anchor.bounds.size==NSSize(width:1,height:1) && !anchor.isHiddenOrHasHiddenAncestor,"Mounted native window supplies a visible minimal extension anchor")
    check(anchor.window === window && anchor.bounds.size==NSSize(width:1,height:1) && anchor.hitTest(NSPoint(x:0.5,y:0.5))==nil,"Window extension anchor does not intercept browser pointer input")
    store.sidebarVisible=false;try await settle()
    let old=f.shortcutSources[ObjectIdentifier(store)]!
    f.shortcutAnchors[a]=anchor
    f.shortcutSources[ObjectIdentifier(store)]=BrowserNativeExtensionSource(window:window,anchor:anchor,store:store,locate:old.locate,cacheCurrent:{[weak f] in f?.valid==true})
    f.requests.registerShortcut(anchor:anchor,store:store)
    let accepted=f.shortcut(a);f.flush();if !f.waits.isEmpty{f.reply()};f.flush()
    check(accepted && f.executes==1 && f.shows==1 && host.extensionShortcutAnchor === anchor,"Actual native host keeps keyboard popup ownership when its sidebar is hidden")
    window.setContentSize(NSSize(width:840,height:620));host.layout();try await settle()
    let parent=anchor.superview
    check(parent != nil && host.extensionShortcutAnchor === anchor && abs(anchor.frame.minX-(parent!.bounds.maxX-24))<0.5 && abs(anchor.frame.minY-(parent!.bounds.maxY-24))<0.5,"Native window layout keeps the same popup anchor at its top trailing inset")
    let b=f.addWindow();_ = f.popup(b);f.flush();if f.waits.count>1{f.reply(1)};f.flush()
    host.unmount();f.flush()
    check(host.extensionShortcutAnchor==nil && anchor.superview==nil && f.retires==1,"Native root teardown cancels and retires its hosted popup before fixture cleanup")
    check(f.shows==2 && f.retires==1 && f.lifetimes.count==2 && f.lifetimes[1](),"One native root teardown preserves another window's independently hosted popup")
}
