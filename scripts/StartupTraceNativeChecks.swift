import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CryptoKit
import BrowserCore

private enum AdoptionFailure: Error { case environment, timeout(String) }

@main struct StartupTraceNativeChecks {
    @MainActor static func wait(_ label:String,_ test:() async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(12))
        while ContinuousClock.now < deadline {
            if try await test() { return }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw AdoptionFailure.timeout(label)
    }
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout,nil)
        Task { @MainActor in
            do {
                let owned = try OwnedWebsiteStores()
                if CommandLine.arguments.contains("--cleanup-owned-stores") { exit(await owned.cleanup() ? 0 : 1) }
                guard await owned.cleanup() else { exit(2) }
                exit(try await run(owned))
            } catch { print("FAIL: Shown Quick adoption setup:",error); exit(2) }
        }
        NSApp.run(); exit(2)
    }
    @MainActor static func run(_ owned:OwnedWebsiteStores) async throws -> Int32 {
        guard #available(macOS 15.4,*),
              let address = ProcessInfo.processInfo.environment["ALCOVE_PAPER_FIXTURE"],let base = URL(string:address),
              base.scheme == "http",base.host == "127.0.0.1",
              let directory = ProcessInfo.processInfo.environment["ALCOVE_PAPER_OUTPUT"] else { throw AdoptionFailure.environment }
        let output = URL(fileURLWithPath:directory,isDirectory:true)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let startupTrace = StartupTrace(); StartupTrace.current = startupTrace
        defer { startupTrace.stop() }
        let pid = ProcessInfo.processInfo.processIdentifier,permissionBefore = CGPreflightScreenCaptureAccess()
        var checks = 0,failures = 0,images:[[String:Any]] = [],finished:[String] = [],handoffs:[[String:Any]] = []
        func check(_ value:Bool,_ name:String) {
            checks += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        func persist(complete:Bool = false) throws {
            let record:[String:Any] = ["checks":checks,"failures":failures,"images":images,"finishedCases":finished,
                "completeQuickAdoptionFlow":complete,"ownedProcessID":pid,"contentScope":"currentProcess","nativeHandoffs":handoffs,"startupTrace":startupTrace.records,"startupTraceDropped":startupTrace.dropped,
                "permissionsRequested":false,"screenRecordingStateUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,
                "scope":"Actual shown private and normal same-store/cross-presenter compact parent+Peek adoption, unsaved forms, obsolete renderer, replacement and close ownership. No physical input, fullscreen, pixel-content, motion, Chromium or release qualification."]
            try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys])
                .write(to:output.appendingPathComponent(complete ? "quick-adoption.json" : "quick-adoption-progress.json"),options:.atomic)
        }
        func capture(_ name:String,_ web:WKWebView) async throws {
            guard let window = web.window else { throw AdoptionFailure.environment }
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where:{$0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid}) else { throw AdoptionFailure.environment }
            let config = SCStreamConfiguration();config.width = 600;config.height = Int((600*target.frame.height/target.frame.width).rounded());config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:target),configuration:config)
            guard image.width == config.width,image.height == config.height,
                  let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw AdoptionFailure.environment }
            let file = name+".png";try png.write(to:output.appendingPathComponent(file),options:.atomic)
            images.append(["file":file,"sha256":SHA256.hash(data:png).map{String(format:"%02x",$0)}.joined(),
                "width":image.width,"height":image.height,"ownedWindowID":target.windowID,"ownedProcessID":pid,
                "windowFrame":NSStringFromRect(window.frame),"webBounds":NSStringFromRect(web.bounds),
                "method":"SCScreenshotManager.desktopIndependentWindow","contentScope":"currentProcess","permissionsRequested":false])
            try persist()
        }
        let documentState = "JSON.stringify({token:paperToken,draft:document.getElementById('draft').value,dirty:document.getElementById('draft').value!==document.getElementById('draft').defaultValue,href:location.href,history:history.length})"
        func prepare(_ web:WKWebView,_ draft:String) async throws -> String {
            try await wait("Shown actual owned adoption document") {
                guard web.window != nil,!web.isLoading else { return false }
                return (try? await web.evaluateJavaScript("typeof paperToken==='string'&&!!document.getElementById('draft')")) as? Bool == true
            }
            _ = try await web.callAsyncJavaScript("document.getElementById('draft').value=draft;scrollTo(0,0);return true;",arguments:["draft":draft],contentWorld:.page)
            guard let state = try await web.evaluateJavaScript(documentState) as? String else { throw AdoptionFailure.environment };return state
        }
        func matches(_ web:WKWebView,window:NSWindow,content:NSView,rect:NSRect) -> Bool {
            guard window.isVisible,web.window === window,content.window === window else { return false }
            let actual = content.convert(web.bounds,from:web)
            return abs(actual.minX-rect.minX)<=1 && abs(actual.minY-rect.minY)<=1 && abs(actual.width-rect.width)<=1 && abs(actual.height-rect.height)<=1 && actual.width>0 && actual.height>0
        }
        func placement(_ web:WKWebView,window:NSWindow,content:NSView) -> [String:Any] {
            let sharedWindow = web.window === window && content.window === window
            return ["rectInPrimary":sharedWindow ? NSStringFromRect(content.convert(web.bounds,from:web)) : "unavailable: detached or different window",
                "localFrame":NSStringFromRect(web.frame),"localBounds":NSStringFromRect(web.bounds),"windowID":web.window?.windowNumber ?? -1]
        }
        func awaitHandoff(_ test:() -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now.advanced(by:.seconds(12))
            while ContinuousClock.now < deadline {
                if test() { return true }
                try await Task.sleep(for:.milliseconds(25))
            }
            return false
        }
        for mode in ["private","normal-root","normal-secondary"] {
            let isPrivate = mode == "private",secondary = mode == "normal-secondary"
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.Adoption."+UUID().uuidString)
            let key = SymmetricKey(size:.bits256);var keyReads = 0
            startupTrace.enter(mode+":create-store")
            let store = BrowserStore(isPrivate:isPrivate,dataRoot:root,keyProvider:{ _ in keyReads += 1;return key })
            startupTrace.observe(store,label:"BrowserStore")
            startupTrace.enter(mode+":configure-store")
            store.preferences.onboardingCompleted = true;store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false;store.preferences.suspendTabs = false;store.preferences.archiveAfterDays = 0
            let profile:UUID
            if isPrivate { profile = BrowserProfile.defaultID }
            else { profile = try store.createProfile(name:"Owned adoption "+mode);try owned.register(profile) }
            startupTrace.enter(mode+":make-owner")
            let app = AppDelegate(),owner = app.makeOwner(store)
            if !isPrivate { app.normalOwner = owner }
            startupTrace.enter(mode+":open-primary")
            app.openPrimary(owner)
            startupTrace.enter(mode+":primary-created")
            guard let original = app.primaryOwners.first(where:{$0.value === owner})?.key else { throw AdoptionFailure.environment }
            defer {
                for s in Array(app.windows.values) { s.closeAllPeeks() }
                store.closeAllPeeks()
                for c in Array(app.quickWindows.values) { c.window?.close() }
                for window in Array(app.primaryOwners.keys) { window.close() }
                owner.shutdown();store.shutdown();try? FileManager.default.removeItem(at:root)
            }
            if secondary { app.newBrowserWindow() }
            guard let primary = (secondary ? app.primaryOwners.first(where:{$0.value === owner && $0.key !== original})?.key : original),
                  let presenter = app.windows[primary],let content = primary.contentView else { throw AdoptionFailure.environment }
            startupTrace.enter(mode+":set-frame")
            primary.setFrame(NSRect(x:primary.frame.minX,y:primary.frame.maxY-650,width:1000,height:650),display:true)
            startupTrace.enter(mode+":focus-primary")
            primary.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
            try await wait(mode+": actual primary focus") { primary.isKeyWindow && (isPrivate || store.windowGroup?.focusedPrimary === presenter) }
            startupTrace.enter(mode+":open-anchor")
            let anchorID = presenter.newTab(url:base.appendingPathComponent("page")),anchor = presenter.view(for:anchorID)
            try await wait(mode+": anchor is in the actual primary") { anchor.window === primary }
            startupTrace.enter(mode+":prepare-anchor")
            _ = try await prepare(anchor,mode+" anchor")
            let expectedMain = content.convert(anchor.bounds,from:anchor)
            guard expectedMain.width>0,expectedMain.height>0 else { throw AdoptionFailure.environment }
            check(primary.isVisible && (secondary ? presenter !== store : presenter === store) && (!secondary || presenter.metadataWriter === store),mode+": uses the actual shown same-store or distinct normal presenter")
            if mode == "private" { startupTrace.stop() }
            presenter.openPeek(base.appendingPathComponent("page"),from:anchor)
            try await wait(mode+": existing primary Peek") { presenter.primaryPeekView?.window === primary }
            guard let oldPrimaryPeek = presenter.primaryPeekView else { throw AdoptionFailure.environment }
            _ = try await prepare(oldPrimaryPeek,mode+" previous primary Peek")
            let expectedPeek = content.convert(oldPrimaryPeek.bounds,from:oldPrimaryPeek)
            guard expectedPeek.width>0,expectedPeek.height>0 else { throw AdoptionFailure.environment }
            let originalPrimaryFrame = primary.frame
            try await capture(mode+"-primary-before",oldPrimaryPeek)
            let quickID = try store.openQuickPage(url:base.appendingPathComponent("page"),profileID:profile)
            guard let compact = app.quickWindows.values.first(where:{$0.pageID == quickID && $0.windowOwner === owner}),let quickWindow = compact.window else { throw AdoptionFailure.environment }
            compact.surface()
            let parent = store.view(for:quickID),parentState = try await prepare(parent,mode+" retained parent draft")
            let parentIdentity = store.documentIdentity(for:parent),dataStore = parent.configuration.websiteDataStore
            store.openPeek(base.appendingPathComponent("page"),from:parent)
            try await wait(mode+": compact Peek") { store.quickPeekView(quickID)?.window === quickWindow }
            guard let child = store.quickPeekView(quickID),let retiredQuickHost = child.superview as? EdgeToEdgeWebHost else { throw AdoptionFailure.environment }
            let childState = try await prepare(child,mode+" retained genuinely unsaved Peek draft")
            let childIdentity = store.documentIdentity(for:child),childDataStore = child.configuration.websiteDataStore
            check(quickWindow.isVisible && child.window === quickWindow && parent.window === quickWindow && primary.isVisible,mode+": compact parent and independent Peek are genuinely shown")
            check((try await child.evaluateJavaScript("document.getElementById('draft').value!==document.getElementById('draft').defaultValue")) as? Bool == true,mode+": adopted Peek begins with genuinely edited form data")
            compact.promote()
            let reachedBoth = try await awaitHandoff {
                matches(child,window:primary,content:content,rect:expectedPeek) &&
                    matches(parent,window:primary,content:content,rect:expectedMain)
            }
            // Both roles must hold at the same current MainActor boundary, not at two cached times.
            let adopted = matches(child,window:primary,content:content,rect:expectedPeek)
            let parentInMain = matches(parent,window:primary,content:content,rect:expectedMain)
            let handoffIndex = handoffs.count
            handoffs.append(["case":mode,"expectedMain":NSStringFromRect(expectedMain),"expectedPeek":NSStringFromRect(expectedPeek),
                "actualParent":placement(parent,window:primary,content:content),
                "actualPeek":placement(child,window:primary,content:content),
                "primaryWindowID":primary.windowNumber,"parentWindowID":parent.window?.windowNumber ?? -1,
                "peekWindowID":child.window?.windowNumber ?? -1,
                "originalPrimaryFrame":NSStringFromRect(originalPrimaryFrame),"currentPrimaryFrame":NSStringFromRect(primary.frame),
                "peekInRetiredQuickHost":child.superview === retiredQuickHost,
                "presenterIsWriter":presenter === store])
            check(reachedBoth && adopted && parentInMain,mode+": actual adoption occupies the independent primary Peek and main viewports")
            try persist();guard reachedBoth && adopted && parentInMain else { return 1 }
            check(store.quickPage(quickID) == nil && !quickWindow.isVisible && !app.quickWindows.values.contains(where:{$0 === compact}),mode+": successful adoption retires its actual compact window and record")
            let afterParent = try await parent.evaluateJavaScript(documentState) as? String
            check(presenter.selectedID == quickID && presenter.views[quickID] === parent && presenter.documentIdentity(for:parent) === parentIdentity && afterParent == parentState && parent.configuration.websiteDataStore === dataStore,mode+": adopted parent retains its selected live document, edits and website store")
            let afterChild = try await child.evaluateJavaScript(documentState) as? String
            check(presenter.primaryPeekView === child && presenter.peekContext(for:child) == .primary && store.quickPeekView(quickID) == nil && presenter.documentIdentity(for:child) === childIdentity && afterChild == childState && child.configuration.websiteDataStore === childDataStore && presenter.profileID(for:child) == profile && child.navigationDelegate === presenter,mode+": adopted Peek retains document, edits and captured profile under its actual new owner")
            try await wait(mode+": previous primary Peek retires") { oldPrimaryPeek.navigationDelegate == nil && oldPrimaryPeek.window == nil }
            check(oldPrimaryPeek.navigationDelegate == nil && oldPrimaryPeek.window == nil,mode+": adoption retires the unrelated previous primary Peek")
            guard let adoptedHost = child.superview as? EdgeToEdgeWebHost else { throw AdoptionFailure.environment }
            try await capture(mode+"-adopted",child)
            WebPane(webView:child,store:store,expectedPeekContext:.quick(quickID)).mount(in:retiredQuickHost)
            let staleSafe = child.superview === adoptedHost && matches(child,window:primary,content:content,rect:expectedPeek)
            handoffs[handoffIndex]["afterObsoleteQuickMount"] = ["safe":staleSafe,
                "windowID":child.window?.windowNumber ?? -1,"inRetiredQuickHost":child.superview === retiredQuickHost,
                "actualPeek":placement(child,window:primary,content:content)]
            check(staleSafe,mode+": obsolete compact renderer cannot steal the adopted primary Peek")
            try persist();guard staleSafe else { return 1 }
            presenter.openPeek(base.appendingPathComponent("page"),from:parent)
            try await wait(mode+": replacement primary Peek") { presenter.primaryPeekView !== child && presenter.primaryPeekView?.window === primary }
            guard let replacement = presenter.primaryPeekView,let replacementHost = replacement.superview as? EdgeToEdgeWebHost else { throw AdoptionFailure.environment }
            let replacementState = try await prepare(replacement,mode+" replacement Peek draft")
            check(child.navigationDelegate == nil && child.window == nil && presenter.primaryPeekView === replacement && matches(replacement,window:primary,content:content,rect:expectedPeek),mode+": replacing the adopted Peek retires its original document and shows the new one")
            WebPane(webView:child,store:store,expectedPeekContext:.quick(quickID)).mount(in:retiredQuickHost)
            WebPane(webView:child,store:presenter,expectedPeekContext:.primary).mount(in:adoptedHost)
            let replacementAfter = try await replacement.evaluateJavaScript(documentState) as? String
            check(replacement.superview === replacementHost && matches(replacement,window:primary,content:content,rect:expectedPeek) && replacementAfter == replacementState && child.window == nil,mode+": obsolete compact and primary cleanup preserve the live replacement")
            presenter.closePrimaryPeek()
            try await wait(mode+": replacement closes") { presenter.primaryPeekView == nil && replacement.window == nil && replacement.navigationDelegate == nil }
            WebPane(webView:replacement,store:presenter,expectedPeekContext:.primary).mount(in:replacementHost)
            check(replacement.window == nil && child.window == nil && matches(parent,window:primary,content:content,rect:expectedMain),mode+": closing and obsolete updates preserve the real main parent")
            presenter.close(quickID)
            try await wait(mode+": adopted parent tab closes") { presenter.views[quickID] == nil && parent.superview == nil }
            check(presenter.views[anchorID] === anchor && !owner.isClosed && primary.isVisible && (!secondary || original.isVisible),mode+": closing the adopted tab preserves the independent anchor and other windows")
            check(isPrivate ? keyReads == 0 && !FileManager.default.fileExists(atPath:root.path) : keyReads == 1 && FileManager.default.fileExists(atPath:store.sessionURL.path),mode+": private handoff stays keyless while normal handoff uses only its owned encrypted metadata")
            primary.performClose(nil)
            try await wait(mode+": primary window closes") { !primary.isVisible && app.primaryOwners[primary] == nil }
            check(secondary ? !owner.isClosed && original.isVisible && !store.isShuttingDown : owner.isClosed && store.isShuttingDown,mode+": native primary close preserves the surviving owner or disposes the final one")
            finished.append(mode);try persist()
        }
        check(CGPreflightScreenCaptureAccess()==permissionBefore,"Owned adoption captures leave screen recording permission unchanged")
        try persist(complete:true)
        print("QUICK_ADOPTION_NATIVE",checks,"CHECKS",failures,"FAILURES")
        return failures == 0 ? 0 : 1
    }
}
