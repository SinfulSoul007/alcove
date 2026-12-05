import AppKit
import CryptoKit
import BrowserCore

@MainActor private final class NativeFocusFixture: NSView {
    var moves = 0
    var resizes = 0
    var whenResized: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); moves += 1 }
    override var frame: NSRect {
        didSet {
            guard oldValue.size != frame.size else { return }
            resizes += 1
            let callback = whenResized; whenResized = nil; callback?()
        }
    }
}
@MainActor func runNativePageHostChecks(root:URL,key:SymmetricKey,check:(Bool,String) -> Void) throws {
    let store = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root,keyProvider:{_ in key})
    defer { store.shutdown() }
    let id = store.selectedID!, source = SourceFixture(tabID:id,profileID:BrowserProfile.defaultID,isPrivate:true)
    let page = NativeFocusFixture(); source.page.view = page
    try store.attachPageSource(source,ownerID:source.ownerID)
    let presentation = store.pagePresentation(forTabID:id)!, owner = UUID(), successor = UUID()
    let host = NativePageHost(frame:NSRect(x:0,y:0,width:640,height:480))
    check(host.bind(presentation,ownerID:owner) && page.superview === host && page.frame == host.bounds,
          "A native pane mounts the current page at its actual initial viewport bounds")
    let moves = page.moves, decoration = NSView(frame:.zero); host.addSubview(decoration)
    _ = host.bind(presentation,ownerID:owner)
    check(page.moves == moves && decoration.superview === host,"Repeated native mounting preserves the live view and unrelated subviews")
    host.setFrameSize(NSSize(width:372,height:211)); host.layout()
    check(page.frame == host.bounds,"Native page viewport follows host resizing immediately")
    let competitor = NativePageHost(frame:host.frame)
    check(!competitor.bind(presentation,ownerID:UUID()) && page.superview === host,"Another live host cannot steal the same native page")
    store.detachPageSource(); try store.attachPageSource(source,ownerID:source.ownerID)
    let renewed = store.pagePresentation(forTabID:id)!
    check(competitor.bind(renewed,ownerID:successor) && page.superview === competitor,"A new attachment can transfer the view after the old mount loses authority")
    host.unbind(ownerID:owner)
    check(page.superview === competitor && decoration.superview === host,"A stale host cleanup cannot remove the transferred page or unrelated decoration")
    let oldPage = page, replacement = NativeFocusFixture(); source.page.view = replacement
    _ = competitor.bind(renewed,ownerID:owner)
    competitor.unbind(ownerID:successor)
    check(replacement.superview === competitor && oldPage.superview == nil,"A stale representable owner cannot dismantle its replacement mount")
    source.presentable = false; competitor.layout()
    check(replacement.superview == nil,"Layout revokes the mounted view when display authority ends")
    source.presentable = true
    let foreignParent = NSView(), foreignView = NativeFocusFixture(); foreignParent.addSubview(foreignView); source.page.view = foreignView
    check(!host.bind(renewed,ownerID:owner) && foreignView.superview === foreignParent,"An unknown foreign parent cannot be stripped of its native view")
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:480),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    defer { window.contentView = nil; window.close() }
    let rootView = NSView(frame:NSRect(x:0,y:0,width:640,height:480)), engineContainer = NSView(frame:.zero)
    window.contentView = rootView; rootView.addSubview(engineContainer)
    source.presentationWindow = window; source.page.view = replacement
    source.authorizedParent = engineContainer
    engineContainer.addSubview(replacement)
    check(!host.bind(renewed,ownerID:owner) && replacement.superview === engineContainer,
          "An offscreen host defers a view belonging to an actual native window")
    rootView.addSubview(host)
    check(replacement.superview === host,"Entering the exact native owner window mounts its engine-managed page")
    check(BrowserPageHandoff.permits(replacement,binding:source.binding,from:window,engineParent:engineContainer),
          "A native tab can leave its exact current app-owned mount")
    let foreignBinding = StoredPageBinding(tabID:id,context:source.binding.context)
    check(!BrowserPageHandoff.permits(replacement,binding:foreignBinding,from:window,engineParent:engineContainer),
          "A different saved generation cannot authorize a mounted native page handoff")
    let borrowedParent = NSView(); rootView.addSubview(borrowedParent)
    let borrowed = NSView(); borrowedParent.addSubview(borrowed)
    check(!BrowserPageHandoff.permits(borrowed,binding:source.binding,from:window,engineParent:engineContainer),
          "A borrowed or unknown native parent cannot be detached by tab adoption")
    let focused = window.makeFirstResponder(replacement), beforeFocus = replacement.moves
    _ = host.bind(renewed,ownerID:owner)
    check(focused && window.firstResponder === replacement && replacement.moves == beforeFocus,
          "Routine native pane updates preserve the page's first responder and attachment")
    let beforeInput = source.presentationQueries
    for _ in 0..<5 { _ = host.hitTest(NSPoint(x:5,y:5)) }
    check(source.presentationQueries == beforeInput,"Routine hit testing uses a current mount ticket without repeated native resolution")
    let swapped = NativeFocusFixture()
    source.presentable = false; source.presentable = true
    source.onPresentable = { source.page.view = swapped }
    _ = host.hitTest(NSPoint(x:5,y:5))
    check(replacement.superview !== host,"A view swap during final authority validation cannot keep the old input target mounted")
    source.page.view = replacement; _ = host.bind(renewed,ownerID:owner)
    let unrelatedParent = NSView(), unrelatedView = NativeFocusFixture(); rootView.addSubview(unrelatedParent); unrelatedParent.addSubview(unrelatedView)
    source.page.view = unrelatedView; source.authorizedParent = nil
    check(!host.bind(renewed,ownerID:UUID()) && unrelatedView.superview === unrelatedParent,
          "A matching window alone cannot authorize stripping an unrelated presenter's child")
    source.page.view = replacement; _ = host.bind(renewed,ownerID:owner)
    let wrongWindow = NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:200),styleMask:[],backing:.buffered,defer:false)
    wrongWindow.isReleasedWhenClosed = false
    defer { wrongWindow.contentView = nil; wrongWindow.close() }
    wrongWindow.contentView = competitor
    check(!competitor.bind(renewed,ownerID:successor) && replacement.superview === host,
          "A different physical window cannot steal an engine-bound native view")
    source.page.view = rootView
    check(!host.bind(renewed,ownerID:owner) && window.contentView === rootView,"A native page payload cannot replace its host's ancestor hierarchy")
    source.page.view = replacement; _ = host.bind(renewed,ownerID:owner)
    source.presentable = false
    _ = host.hitTest(NSPoint(x:5,y:5))
    check(replacement.superview == nil,"Hit testing revokes an invalid page before it can receive new input")
    source.presentable = true; _ = host.bind(renewed,ownerID:owner)
    window.makeKeyAndOrderFront(nil);host.layout()
    let mountLease=NativePageHost.permissionLease(replacement,identity:renewed.identity,window:window)
    check(mountLease?.isCurrent()==true,"Original visible native mount supplies a permission lease")
    host.layout()
    check(mountLease?.isCurrent()==true,"Ordinary viewport layout preserves the original mount lease")
    host.unbind(ownerID:owner);_ = host.bind(renewed,ownerID:owner)
    check(mountLease?.isCurrent()==false,"Unmount and remount cannot resurrect an original permission lease")
    let beforeOwner=NativePageHost.permissionLease(replacement,identity:renewed.identity,window:window)
    _ = host.bind(renewed,ownerID:successor)
    check(beforeOwner?.isCurrent()==false,"Replacing the representable owner revokes the original mount lease")
    let beforeHide=NativePageHost.permissionLease(replacement,identity:renewed.identity,window:window)
    host.isHidden=true;host.isHidden=false
    check(beforeHide?.isCurrent()==false,"Hiding and revealing a native host cannot restore an original mount lease")
    let beforeMove=NativePageHost.permissionLease(replacement,identity:renewed.identity,window:window)
    host.removeFromSuperview();rootView.addSubview(host)
    check(beforeMove?.isCurrent()==false,"Moving a host out and back cannot restore its original mount lease")
    do {
        let resizing = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("resize-revocation"),keyProvider:{_ in key})
        defer { resizing.shutdown() }
        let resizeSource = SourceFixture(tabID:resizing.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
        let surface = NativeFocusFixture(); resizeSource.page.view = surface
        try resizing.attachPageSource(resizeSource,ownerID:resizeSource.ownerID)
        let resizeHost = NativePageHost(frame:NSRect(x:0,y:0,width:372,height:211))
        var revokedDuringResize = false
        surface.whenResized = { revokedDuringResize = true; resizeSource.presentable = false }
        let accepted = resizeHost.bind(resizing.pagePresentation(forTabID:resizing.selectedID!)!,ownerID:UUID())
        print("NATIVE_HOST_RESIZE_REVOCATION", "callback",revokedDuringResize,"accepted",accepted,"mounted",surface.superview != nil,"size",surface.frame.size)
        check(revokedDuringResize && !accepted && surface.superview == nil,
              "A native viewport resize that revokes display authority removes the retired surface before returning")
    }
    do {
        let swapping = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("resize-successor"),keyProvider:{_ in key})
        defer { swapping.shutdown() }
        let swapSource = SourceFixture(tabID:swapping.selectedID!,profileID:BrowserProfile.defaultID,isPrivate:true)
        let retired = NativeFocusFixture(), current = NativeFocusFixture(); swapSource.page.view = retired
        try swapping.attachPageSource(swapSource,ownerID:swapSource.ownerID)
        let swapPresentation = swapping.pagePresentation(forTabID:swapping.selectedID!)!
        let swapHost = NativePageHost(frame:NSRect(x:0,y:0,width:372,height:211)), successorOwner = UUID()
        var replaced = false
        var retiredResizesAtReplacement: Int?
        let observation = NotificationCenter.default.addObserver(forName:NativePageHost.permissionPresentationChanged,object:swapHost,queue:.main) { _ in
            MainActor.assumeIsolated {
                guard !replaced, retired.superview === swapHost else { return }
                replaced = true; retiredResizesAtReplacement = retired.resizes; swapSource.page.view = current
                _ = swapHost.bind(swapPresentation,ownerID:successorOwner)
            }
        }
        defer { NotificationCenter.default.removeObserver(observation); swapHost.unbind(ownerID:successorOwner) }
        let accepted = swapHost.bind(swapPresentation,ownerID:UUID())
        print("NATIVE_HOST_RESIZE_SUCCESSOR", "replaced",replaced,"accepted",accepted,"retiredResizes",retired.resizes,"resizesAtReplacement",retiredResizesAtReplacement as Any)
        check(!accepted && replaced && retired.resizes == retiredResizesAtReplacement && retired.superview == nil &&
              current.superview === swapHost && current.frame == swapHost.bounds,
              "A replacement mount published during layout fits only its successor's native surface")
    }
    store.shutdown(); host.layout()
    check(replacement.superview == nil && window.contentView === rootView,"Model shutdown clears only the native pane without replacing the engine window root")
}
