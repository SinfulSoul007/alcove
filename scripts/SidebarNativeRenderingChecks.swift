import AppKit
import SwiftUI
import BrowserCore
import CryptoKit

private struct SidebarRenderFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor private final class SidebarRenderWindow: NSWindow {
    var pointer = NSPoint(x:-1000,y:-1000)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}

/// An actual mounted native surface, with ordinary AppKit drawing and input.
/// This checks the shared composition; it does not stand in for Chromium paint.
@MainActor private final class SidebarRenderPage: NSView {
    let draft = NSTextField(string:"Unsaved native draft")
    override init(frame:NSRect) {
        super.init(frame:frame)
        draft.frame = NSRect(x:24,y:24,width:250,height:28)
        addSubview(draft)
    }
    required init?(coder:NSCoder) { fatalError("Use init(frame:)") }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(srgbRed:24/255,green:205/255,blue:120/255,alpha:1).setFill(); bounds.fill()
        NSColor(srgbRed:234/255,green:46/255,blue:172/255,alpha:1).setFill()
        NSRect(x:bounds.maxX-20,y:bounds.height*0.35,width:8,height:bounds.height*0.3).fill()
        NSColor(srgbRed:1,green:153/255,blue:0,alpha:1).setFill()
        NSRect(x:bounds.width*0.35,y:12,width:bounds.width*0.3,height:8).fill()
    }
}

/// This controlled page is already prepared. Implement that boundary rather
/// than inheriting the general source fixture's unsupported-tab defaults.
@MainActor private final class SidebarRenderSource: BrowserPageSource {
    let fixture: SourceFixture
    init(_ fixture:SourceFixture) { self.fixture = fixture }
    var engine: BrowserPageEngine { fixture.engine }
    var isPrivate: Bool { fixture.isPrivate }
    var presentationVersion: UInt64 { fixture.presentationVersion }
    func hasOwner(_ ownerID:UUID) -> Bool { fixture.hasOwner(ownerID) }
    func pageLocation(tabID:UUID,profileID:UUID) -> BrowserPageLocation { fixture.pageLocation(tabID:tabID,profileID:profileID) }
    func resolve(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPage? { fixture.resolve(tabID:tabID,profileID:profileID,ownerID:ownerID) }
    func isCurrent(_ binding:StoredPageBinding) -> Bool { fixture.isCurrent(binding) }
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPagePresentation? { fixture.presentation(tabID:tabID,profileID:profileID,ownerID:ownerID) }
    func isPresentable(_ binding:StoredPageBinding) -> Bool { fixture.isPresentable(binding) }
    func observe(_ callback:@escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID { fixture.observe(callback) }
    func removeObserver(_ token:UUID) { fixture.removeObserver(token) }
    func refresh() { fixture.refresh() }
    func preparePage(tabID:UUID,profileID:UUID,ownerID:UUID) throws -> StoredPageBinding {
        guard ownerID == fixture.ownerID, tabID == fixture.binding.tabID,
              profileID == fixture.binding.context.profileID, fixture.isCurrent(fixture.binding) else { throw StoredPageError.unavailable }
        return fixture.binding
    }
    func loadPageURL(_ binding:StoredPageBinding,url:URL,userInitiated:Bool,onlyIfInitial:Bool,validating:@MainActor () -> Bool) -> Bool {
        !userInitiated && onlyIfInitial && url.absoluteString == "https://example.invalid/notes" && validating() && fixture.isCurrent(binding)
    }
    func selectPage(_ binding:StoredPageBinding) -> Bool { fixture.isCurrent(binding) }
}

@main struct SidebarNativeRenderingChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native rendering outside the qualified disposable runner\n",stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout,nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Native sidebar rendering:",error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        guard let output = ProcessInfo.processInfo.environment["ALCOVE_SIDEBAR_RENDER_DIR"] else { throw CocoaError(.fileNoSuchFile) }
        var checks = 0, failures = 0
        func check(_ value:Bool,_ name:String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func settle() async { try? await Task.sleep(for:.milliseconds(350)) }
        func descendants<T:NSView>(_ root:NSView,_ type:T.Type) -> [T] {
            (root as? T).map { [$0] } ?? root.subviews.flatMap { descendants($0,type) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.NativeSidebar."+UUID().uuidString)
        var keyReads = 0
        let store = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root,keyProvider:{_ in keyReads += 1; return SymmetricKey(size:.bits256) })
        store.onboardingVisible = false; store.preferences.automaticUpdateChecks = false
        var appearance = store.appearance; appearance.animationsEnabled = true; store.appearance = appearance
        let selected = store.selectedID!
        store.update(selected) { $0.title = "Project notes"; $0.url = "https://example.invalid/notes" }
        let suite = "Alcove.NativeSidebar."+UUID().uuidString, defaults = UserDefaults(suiteName:suite)!
        defaults.set(236.0,forKey:"sidebarWidth")
        let nominalWide = NSSize(width:1260,height:820)
        let window = SidebarRenderWindow(contentRect:NSRect(origin:.zero,size:nominalWide),
            styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        let fixture = SourceFixture(tabID:selected,profileID:BrowserProfile.defaultID,isPrivate:true)
        let page = SidebarRenderPage(frame:.zero); fixture.page.view = page; fixture.presentationWindow = window
        fixture.page.state = PageNavigationState(canGoBack:true,canGoForward:false,isLoading:false)
        let source = SidebarRenderSource(fixture)
        try store.attachPageSource(source,ownerID:fixture.ownerID)
        let hosting = NSHostingView(rootView:BrowserUI(store:store,sidebarDefaults:defaults).environmentObject(UpdateController(installedTag:"sidebar-render-fixture")))
        hosting.safeAreaRegions = []; hosting.sizingOptions = []; window.contentView = hosting
        defer {
            window.contentView = nil; window.close(); store.shutdown()
            defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:root)
        }
        window.initialFirstResponder = page.draft
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
        guard let screen = window.screen else { throw SidebarRenderFailure(description:"The owned window has no screen") }
        let chromeHeight = max(0,window.frame.height-hosting.bounds.height)
        let availableHeight = screen.visibleFrame.height-chromeHeight
        guard availableHeight > 0 else { throw SidebarRenderFailure(description:"The disposable screen has no usable content height") }
        let targetWide = NSSize(width:nominalWide.width,height:min(nominalWide.height,availableHeight))
        window.setContentSize(targetWide); window.makeFirstResponder(page.draft); await settle()
        let actualWide = hosting.bounds.size
        let wideViewport:[String:Any] = [
            "nominal":["width":Double(nominalWide.width),"height":Double(nominalWide.height)],
            "target":["width":Double(targetWide.width),"height":Double(targetWide.height)],
            "actual":["width":Double(actualWide.width),"height":Double(actualWide.height)],
            "screenVisibleFrame":NSStringFromRect(screen.visibleFrame),"windowChromeHeight":Double(chromeHeight),
            "heightPolicy":"min(nominal height, screen visible height minus window chrome)"]
        let directory = URL(fileURLWithPath:output,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:wideViewport,options:[.prettyPrinted,.sortedKeys])
            .write(to:directory.appendingPathComponent("wide-viewport.json"),options:.atomic)
        guard actualWide == targetWide else {
            throw SidebarRenderFailure(description:"The wide viewport target \(targetWide) was constrained to \(actualWide)")
        }
        var captures:[String] = []
        func capture(_ name:String,viewport:NSSize) async throws {
            hosting.layoutSubtreeIfNeeded(); await settle()
            guard hosting.bounds.size == viewport else {
                throw SidebarRenderFailure(description:"\(name) expected viewport \(viewport), received \(hosting.bounds.size)")
            }
            guard store.message == nil else {
                throw SidebarRenderFailure(description:"Unexpected controlled page preparation message: \(store.message!)")
            }
            let rootBounds = hosting.convert(hosting.bounds,to:nil)
            let menus = descendants(hosting,NSPopUpButton.self)
            let menuBounds = menus.map { $0.convert($0.bounds,to:nil) }
            check(menuBounds.count >= 2 && menuBounds.allSatisfy { rootBounds.insetBy(dx:-0.5,dy:-0.5).contains($0) && $0.width > 0 && $0.height > 0 },
                  "\(name) keeps its Space and footer menus inside the native viewport")
            let mounted = page.superview as? NativePageHost
            check(mounted != nil && page.window === window && page.frame == mounted?.bounds && page.draft.stringValue == "Unsaved native draft",
                  "\(name) preserves the same fitted native surface and unsaved input")
            check(store.views.isEmpty && store.privateDataStore == nil && store.namedDataStores.isEmpty,
                  "\(name) composes the Chromium page path without materializing WebKit")
            try await MiniPlayerOwnedWindowCapture.capture(window,kind:name,directory:output)
            captures.append(name)
            print("SIDEBAR_RENDER_GEOMETRY",name,"root",rootBounds,"page",page.convert(page.bounds,to:nil),"menus",menuBounds)
        }
        try await capture("wide-empty-236",viewport:targetWide)
        var library = store.library
        library.favoriteTabs = (0..<24).map { index in
            var tab = BrowserCore.Tab(title:"Favorite \(index+1)",url:"https://example.invalid/favorite/\(index)",pinned:true)
            tab.favorite = true; return tab
        }
        store.library = library
        let folder = try store.createTabFolder(name:"Research",in:store.space.id)
        store.session.spaces[store.spaceIndex].tabs += (0..<44).map { index in
            var tab = BrowserCore.Tab(title:"Project page \(index+1)",url:"https://example.invalid/page/\(index)",pinned:index < 14)
            if index < 8 { tab.folder = folder }; return tab
        }
        for name in ["Design","Research","Reading","Projects"] { store.session.spaces.append(Space(name:name)) }
        window.setContentSize(NSSize(width:960,height:494)); await settle()
        try await capture("medium-crowded-236",viewport:NSSize(width:960,height:494))
        appearance.textScale = 1.35; store.appearance = appearance
        window.setContentSize(NSSize(width:760,height:400)); defaults.set(196.0,forKey:"sidebarWidth"); await settle()
        try await capture("compact-crowded-196-large",viewport:NSSize(width:760,height:400))
        defaults.set(360.0,forKey:"sidebarWidth"); await settle()
        try await capture("compact-crowded-maximum-large",viewport:NSSize(width:760,height:400))
        defaults.set(236.0,forKey:"sidebarWidth"); await settle()
        guard let handle = descendants(hosting,SidebarResizeHandle.Handle.self).first else { throw CocoaError(.coderInvalidValue) }
        let start = handle.convert(NSPoint(x:handle.bounds.midX,y:handle.bounds.midY),to:nil)
        func mouse(_ kind:NSEvent.EventType,x:CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with:kind,location:NSPoint(x:x,y:start.y),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:0)!
        }
        handle.mouseDown(with:mouse(.leftMouseDown,x:start.x)); handle.mouseDragged(with:mouse(.leftMouseDragged,x:start.x+72))
        await settle(); try await capture("compact-during-native-drag",viewport:NSSize(width:760,height:400))
        handle.mouseUp(with:mouse(.leftMouseUp,x:start.x+72)); await settle()
        check(abs(defaults.double(forKey:"sidebarWidth")-308) < 0.5,"A native divider drag commits its displayed width")
        window.makeFirstResponder(nil); store.sidebarVisible = false; await settle()
        window.pointer = NSPoint(x:4,y:100)
        descendants(hosting,SidebarTracking.Host.self).forEach { $0.updateTrackingAreas() }
        await settle()
        try await capture("compact-floating-large",viewport:NSSize(width:760,height:400))
        guard let pin = descendants(hosting, NSButton.self).first(where: { $0.accessibilityLabel() == "Pin Sidebar" }),
              pin.isEnabled, !pin.isHiddenOrHasHiddenAncestor else {
            throw SidebarRenderFailure(description: "The floating sidebar has no active pin control")
        }
        pin.performClick(nil)
        window.pointer = NSPoint(x:600,y:100)
        descendants(hosting,SidebarTracking.Host.self).forEach { $0.updateTrackingAreas() }
        await settle()
        try await capture("compact-pinned-after-peek",viewport:NSSize(width:760,height:400))
        check(store.sidebarVisible && pin.window === window && pin.accessibilityLabel() == "Hide Sidebar" &&
              handle.convert(handle.bounds, to:nil).midX > 0 && abs(defaults.double(forKey:"sidebarWidth")-308) < 0.5,
              "Pinning the floating sidebar preserves its resized width, button and mounted content")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath:root.path),"Private sidebar rendering never requests a saved-data key or writes normal metadata")
        let record:[String:Any] = ["checks":checks,"failures":failures,"captures":captures,"wideViewport":wideViewport,"scope":"Actual BrowserUI and native AppKit surface; controlled Chromium source; genuine Chromium painting and temporal motion remain unqualified"]
        try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("sidebar-rendering.json"),options:.atomic)
        print("Native sidebar rendering: \(checks) checked, \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
