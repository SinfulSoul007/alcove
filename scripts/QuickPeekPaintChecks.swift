import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CryptoKit
import BrowserCore

private enum QuickPeekFailure: Error { case environment, timeout(String) }

@main struct QuickPeekPaintChecks {
    @MainActor static func wait(_ name:String,_ condition:() async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(12))
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw QuickPeekFailure.timeout(name)
    }
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout,nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Quick Peek native setup:",error); exit(2) }
        }
        NSApp.run(); exit(2)
    }
    @MainActor static func run() async throws -> Int32 {
        guard #available(macOS 15.4,*),
              let address = ProcessInfo.processInfo.environment["ALCOVE_PAPER_FIXTURE"],
              let base = URL(string:address),base.scheme == "http",base.host == "127.0.0.1",
              let directory = ProcessInfo.processInfo.environment["ALCOVE_PAPER_OUTPUT"] else { throw QuickPeekFailure.environment }
        let output = URL(fileURLWithPath:directory,isDirectory:true)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.QuickPeek."+UUID().uuidString)
        var keyReads = 0,checks = 0,failures = 0
        let store = BrowserStore(isPrivate:true,dataRoot:root,keyProvider:{ _ in keyReads += 1; return SymmetricKey(size:.bits256) })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        store.preferences.automaticUpdateChecks = false; store.preferences.suspendTabs = false
        store.preferences.archiveAfterDays = 0
        let anchorID = store.newTab(url:base.appendingPathComponent("page")),anchor = store.view(for:anchorID)
        let app = AppDelegate(),owner = app.makeOwner(store)
        app.openPrimary(owner)
        guard let primary = app.primaryOwners.first(where:{$0.value === owner})?.key else { throw QuickPeekFailure.environment }
        defer {
            store.closeAllPeeks()
            for controller in Array(app.quickWindows.values) where controller.windowOwner === owner { controller.window?.close() }
            primary.close(); owner.shutdown(); store.shutdown(); try? FileManager.default.removeItem(at:root)
        }
        primary.setFrame(NSRect(x:primary.frame.minX,y:primary.frame.maxY-650,width:1000,height:650),display:true)
        primary.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
        let pid = ProcessInfo.processInfo.processIdentifier,permissionBefore = CGPreflightScreenCaptureAccess()
        let paintProbe = QuickPaintProbe()
        var images:[[String:Any]] = [],staleUpdates = 0,manualStaleUpdates = 0,borrowedKVOUpdates = 0,exitKVOUpdates = 0
        var exitRequested = false,kvoReplayStates:[Int] = []
        func check(_ value:Bool,_ label:String) {
            checks += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(label)")
        }
        func persist(complete:Bool = false) throws {
            let record:[String:Any] = ["checks":checks,"failures":failures,"images":images,"ownedProcessID":pid,
                "completeQuickPeekFlow":complete,"staleBorrowedUpdates":staleUpdates,
                "manualStaleUpdates":manualStaleUpdates,"borrowedKVOUpdates":borrowedKVOUpdates,
                "exitKVOUpdates":exitKVOUpdates,"kvoReplayStates":kvoReplayStates,"contentScope":"currentProcess",
                "permissionsRequested":false,"screenRecordingStateUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,
                "scope":"Shown production private BrowserUI and Quick Browse, actual promotion and native fullscreen; obsolete renderer mount is an explicit component-boundary stressor. Three literal-blue pixel witnesses characterize promotion; fresh browser frames are not a compositor fence. No physical input, cross-store, full-motion or release qualification."]
            try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys])
                .write(to:output.appendingPathComponent(complete ? "quick-peek.json" : "quick-peek-progress.json"),options:.atomic)
        }
        func capture(_ name:String,_ web:WKWebView,freshToken:String? = nil) async throws {
            guard let window = web.window else { throw QuickPeekFailure.environment }
            let freshBefore:QuickPaintProbe.FreshFrames?
            if let freshToken { freshBefore = try await paintProbe.freshSnapshot(web,token:freshToken) }
            else { freshBefore = nil }
            guard freshToken == nil || freshBefore != nil else { throw QuickPeekFailure.environment }
            let paintContext = paintProbe.freeze(web,window)
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where:{$0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid}) else { throw QuickPeekFailure.environment }
            let config = SCStreamConfiguration(); config.width = 600
            config.height = Int((600*target.frame.height/target.frame.width).rounded()); config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:target),configuration:config)
            guard image.width == config.width,image.height == config.height,
                  let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw QuickPeekFailure.environment }
            let file = name+".png"; try png.write(to:output.appendingPathComponent(file),options:.atomic)
            let imageIndex = images.count
            images.append(["file":file,"sha256":SHA256.hash(data:png).map{String(format:"%02x",$0)}.joined(),
                "width":image.width,"height":image.height,"ownedWindowID":target.windowID,"ownedProcessID":pid,
                "webBounds":NSStringFromRect(web.bounds),"windowFrame":NSStringFromRect(window.frame),
                "fullscreenState":web.fullscreenState.rawValue,"method":"SCScreenshotManager.desktopIndependentWindow",
                "contentScope":"currentProcess","permissionsRequested":false,"inspectionPending":true])
            // Retain the real image and its ownership/hash before any post-image DOM inspection can fail.
            try persist()
            let paintDetails = try await paintProbe.inspect(name,image:image,web:web,window:window,targetSize:target.frame.size,before:paintContext,freshBefore:freshBefore)
            images[imageIndex]["paintProbe"] = paintDetails
            images[imageIndex]["inspectionPending"] = false
            try persist()
        }
        func checkPaint(_ name:String,_ label:String) {
            check(paintProbe.painted[name] == true,paintProbe.calibrated[name] == true ? label : "Paint capture calibration is valid for "+name)
        }
        let documentState = "JSON.stringify({token:paperToken,draft:document.getElementById('draft').value,dirty:document.getElementById('draft').value!==document.getElementById('draft').defaultValue,href:location.href,history:history.length})"
        func prepare(_ web:WKWebView,_ text:String) async throws -> String {
            try await wait("Shown actual document") {
                guard web.window != nil,!web.isLoading else { return false }
                return (try? await web.evaluateJavaScript("typeof paperToken==='string'&&!!document.getElementById('draft')")) as? Bool == true
            }
            _ = try await web.callAsyncJavaScript("document.getElementById('draft').value=text;scrollTo(0,0);return true;",arguments:["text":text],contentWorld:.page)
            guard let state = try await web.evaluateJavaScript(documentState) as? String else { throw QuickPeekFailure.environment }; return state
        }
        _ = try await prepare(anchor,"Anchor draft")
        guard let content = primary.contentView else { throw QuickPeekFailure.environment }
        let expectedMain = content.convert(anchor.bounds,from:anchor), initialContentSize = content.bounds.size
        func inMain(_ web:WKWebView) -> Bool {
            guard web.window === primary,primary.isVisible else { return false }
            let r = content.convert(web.bounds,from:web)
            // Fixed sidebar and chrome consume the same insets if AppKit resizes the source window.
            // The independent anchor measurement plus native content delta identifies its main role.
            let width = expectedMain.width+content.bounds.width-initialContentSize.width
            let height = expectedMain.height+content.bounds.height-initialContentSize.height
            return abs(r.minX-expectedMain.minX)<=1 && abs(r.minY-expectedMain.minY)<=1 &&
                abs(r.width-width)<=1 && abs(r.height-height)<=1 && r.width>0 && r.height>0
        }
        func awaitMain(_ web:WKWebView) async throws -> Bool {
            let deadline = ContinuousClock.now.advanced(by:.seconds(12))
            while ContinuousClock.now < deadline {
                if inMain(web) { return true }; try await Task.sleep(for:.milliseconds(25))
            }
            return false
        }
        let quickID = try store.openQuickPage(url:base.appendingPathComponent("page"))
        guard let compact = app.quickWindows.values.first(where:{$0.pageID == quickID && $0.windowOwner === owner}),
              let quickWindow = compact.window else { throw QuickPeekFailure.environment }
        compact.surface()
        let parent = store.view(for:quickID),parentState = try await prepare(parent,"Unsaved compact parent")
        check(quickWindow.isVisible && parent.window === quickWindow && primary.isVisible,"Uses actual shown primary and compact browser windows")
        store.openPeek(base.appendingPathComponent("page"),from:parent)
        try await wait("Actual Quick Peek is visible") { store.quickPeekView(quickID)?.window === quickWindow }
        guard let peek = store.quickPeekView(quickID),let retiredHost = peek.superview as? EdgeToEdgeWebHost else { throw QuickPeekFailure.environment }
        let edited = try await prepare(peek,"Keep this genuinely unsaved Quick Peek draft"),identity = store.documentIdentity(for:peek)
        check(store.peekContext(for:peek) == .quick(quickID) && peek.navigationDelegate === store,"Quick Peek has its actual compact context and data owner")
        check((try await peek.evaluateJavaScript("document.getElementById('draft').value!==document.getElementById('draft').defaultValue")) as? Bool == true,"Quick Peek begins with genuinely edited form data")
        try await paintProbe.prepare(peek)
        try await capture("quick-peek",peek)
        checkPaint("quick-peek","Actual Quick Peek baseline paints the independent blue witness")
        paintProbe.promotionBegan = ProcessInfo.processInfo.systemUptime
        compact.promotePeek()
        let promoted = try await awaitMain(peek)
        check(promoted,"Quick Peek promotion occupies the actual main browser viewport")
        try persist(); guard promoted else { return 1 }
        guard let promotedID = store.views.first(where:{$0.value === peek})?.key,let mainHost = peek.superview as? EdgeToEdgeWebHost else { throw QuickPeekFailure.environment }
        let promotedState = try await peek.evaluateJavaScript(documentState) as? String
        check(store.selectedID == promotedID && store.documentIdentity(for:peek) === identity && promotedState == edited,"Quick Peek promotion preserves selection, document identity and the real unsaved draft")
        let parentAfterPromotion = try await parent.evaluateJavaScript(documentState) as? String
        check(store.quickPage(quickID) != nil && parent.window === quickWindow && parentAfterPromotion == parentState,"Promoting the Peek preserves its compact parent and edited document")
        check(store.quickPeekView(quickID) == nil && store.primaryPeekView == nil && store.peekContext(for:peek) == nil,"The promoted page leaves no active Peek context")
        try await capture("main-promoted",peek)
        checkPaint("main-promoted","Immediate Quick Peek promotion paints live page content in the main viewport")
        let freshToken = try await paintProbe.beginFreshFrames(peek)
        do {
            try await wait("Promoted document reports two fresh frames and the actual native viewport") {
                guard inMain(peek) else { return false }
                return try await paintProbe.hasFreshMatchingFrames(peek,token:freshToken)
            }
            try await capture("main-promoted-fresh-frames",peek,freshToken:freshToken)
        } catch {
            try? await paintProbe.stopFreshFrames(peek,token:freshToken)
            throw error
        }
        try await paintProbe.stopFreshFrames(peek,token:freshToken)
        checkPaint("main-promoted-fresh-frames","Promoted page paints live content after fresh viewport-matched frames")

        primary.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); primary.makeFirstResponder(peek)
        _ = try await peek.evaluateJavaScript("document.getElementById('enter-element').focus()")
        try await wait("Actual fullscreen button has native and document keyboard focus") {
            guard primary.isKeyWindow,NSApp.isActive,peek.window === primary else { return false }
            return (try? await peek.evaluateJavaScript("document.hasFocus()&&document.activeElement?.id==='enter-element'")) as? Bool == true
        }
        let time = ProcessInfo.processInfo.systemUptime
        for (kind,stamp) in [(NSEvent.EventType.keyDown,time),(.keyUp,time+0.01)] {
            guard let event = NSEvent.keyEvent(with:kind,location:.zero,modifierFlags:[],timestamp:stamp,
                windowNumber:primary.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36) else { throw QuickPeekFailure.environment }
            NSApp.postEvent(event,atStart:false)
        }
        do {
            try await wait("Actual trusted keyboard activation of fullscreen control") { (try? await peek.evaluateJavaScript("window.paperClick?.trusted===true&&window.paperClick?.active===true&&window.paperClick?.target==='element'")) as? Bool == true }
        } catch {
            print("QUICK_FULLSCREEN_INPUT_FAILURE",(try? await peek.evaluateJavaScript("JSON.stringify({click:window.paperClick,result:window.paperFullscreenResult,focused:document.hasFocus(),activeElement:document.activeElement?.id})")) ?? "unavailable")
            throw error
        }
        check(true,"Native keyboard input activates the promoted Quick Peek fullscreen control")
        try await wait("Genuine WebKit fullscreen borrow") { peek.fullscreenState == .inFullscreen && (peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true }
        let presentation = peek.window
        check(presentation != nil && presentation !== primary && peek.superview !== mainHost,"WebKit genuinely borrows the same promoted Quick Peek")
        func replayObsoleteRenderer(fromKVO:Bool) {
            guard (peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true else { return }
            staleUpdates += 1
            if fromKVO {
                borrowedKVOUpdates += 1; kvoReplayStates.append(Int(peek.fullscreenState.rawValue))
                if exitRequested && (peek.fullscreenState == .exitingFullscreen || peek.fullscreenState == .notInFullscreen) { exitKVOUpdates += 1 }
            } else { manualStaleUpdates += 1 }
            WebPane(webView:peek,store:store,expectedPeekContext:.quick(quickID)).mount(in:retiredHost)
        }
        let staleObservation = peek.observe(\.fullscreenState,options:[.new]) { _,_ in
            MainActor.assumeIsolated { replayObsoleteRenderer(fromKVO:true) }
        }
        defer { staleObservation.invalidate() }
        replayObsoleteRenderer(fromKVO:false)
        check(staleUpdates>0 && peek.window === presentation && peek.fullscreenState == .inFullscreen,"Obsolete Quick renderer update preserves the actual borrowed presentation")
        try await capture("fullscreen-after-obsolete-update",peek)
        exitRequested = true
        _ = try await peek.callAsyncJavaScript("if(document.fullscreenElement)await Document.prototype.exitFullscreen.call(document);return true;",contentWorld:.defaultClient)
        try await wait("Native fullscreen presentation retires") { peek.fullscreenState == .notInFullscreen && presentation?.isVisible != true && (peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == false }
        check(presentation?.isVisible == false,"Fullscreen return retires the actual native presentation window")
        let returned = try await awaitMain(peek)
        check(returned && peek.superview !== retiredHost && exitKVOUpdates>0,"Obsolete Quick renderer cannot redirect fullscreen restoration into its retired host")
        try persist(); guard returned else { return 1 }
        let returnedState = try await peek.evaluateJavaScript(documentState) as? String
        check(store.views[promotedID] === peek && store.documentIdentity(for:peek) === identity && returnedState == edited,"Fullscreen return retains the promoted document and unsaved form")
        let parentAfterFullscreen = try await parent.evaluateJavaScript(documentState) as? String
        check(parent.window === quickWindow && parentAfterFullscreen == parentState,"Fullscreen and obsolete updates preserve the independent compact parent")
        try await capture("main-returned",peek)
        store.close(promotedID)
        try await wait("Actual promoted tab closes") { store.views[promotedID] == nil && store.tab(promotedID) == nil && peek.superview == nil }
        check(store.views[anchorID] === anchor && store.quickPage(quickID) != nil,"Closing the promoted tab preserves its source tab and compact parent")
        quickWindow.performClose(nil)
        try await wait("Actual compact window closes") { store.quickPage(quickID) == nil && !quickWindow.isVisible && !app.quickWindows.values.contains(where:{$0 === compact}) }
        check(!owner.isClosed && primary.isVisible,"Closing the compact window preserves the live primary owner")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath:root.path),"Private Quick Peek flow never requests a saved-data key or normal metadata")
        check(CGPreflightScreenCaptureAccess()==permissionBefore,"Owned-window captures leave screen recording permission unchanged")
        try persist(complete:true)
        print("QUICK_PEEK_NATIVE",checks,"CHECKS",failures,"FAILURES")
        return failures == 0 ? 0 : 1
    }
}
