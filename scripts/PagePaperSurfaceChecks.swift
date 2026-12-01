import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CryptoKit
import BrowserCore

private enum PaperSurfaceFailure: Error { case environment, timeout(String), oracle(String) }

@main struct PagePaperSurfaceChecks {
    @MainActor static func eventually(_ name: String, _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw PaperSurfaceFailure.timeout(name)
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Page-paper surface setup:", error); exit(2) }
        }
        NSApp.run(); exit(2)
    }

    @MainActor static func run() async throws -> Int32 {
        guard #available(macOS 15.4, *),
              let address = ProcessInfo.processInfo.environment["ALCOVE_PAPER_FIXTURE"],
              let base = URL(string: address), base.scheme == "http", base.host == "127.0.0.1",
              let directory = ProcessInfo.processInfo.environment["ALCOVE_PAPER_OUTPUT"] else {
            throw PaperSurfaceFailure.environment
        }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.PaperSurfaces." + UUID().uuidString)
        var keyReads = 0
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in keyReads += 1; return SymmetricKey(size: .bits256) })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        store.preferences.automaticUpdateChecks = false; store.preferences.suspendTabs = false
        store.preferences.archiveAfterDays = 0
        let primaryID = store.newTab(url: base.appendingPathComponent("page")), primary = store.view(for: primaryID)
        let app = AppDelegate(), owner = app.makeOwner(store)
        app.openPrimary(owner)
        guard let window = app.primaryOwners.first(where: { $0.value === owner })?.key else { throw PaperSurfaceFailure.environment }
        defer {
            store.closeAllPeeks(); window.performClose(nil); window.contentView = nil; window.close()
            owner.shutdown(); store.shutdown(); try? FileManager.default.removeItem(at: root)
        }
        window.setContentSize(NSSize(width: 1000, height: 650)); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let permissionBefore = CGPreflightScreenCaptureAccess()
        let pid = ProcessInfo.processInfo.processIdentifier
        var images: [[String: Any]] = []
        let stateScript = "JSON.stringify({token:paperToken,draft:document.getElementById('draft').value,dirty:document.getElementById('draft').value!==document.getElementById('draft').defaultValue,scroll:scrollY,history:history.length,href:location.href})"

        func prepare(_ web: WKWebView, label: String) async throws {
            try await eventually(label + " actual document and decoded video") {
                guard !web.isLoading, web.window != nil else { return false }
                return (try? await web.evaluateJavaScript("!!document.getElementById('draft')&&document.getElementById('video').readyState>=2")) as? Bool == true
            }
            _ = try await web.callAsyncJavaScript("""
            const v=document.getElementById('video');v.pause();
            if(Math.abs(v.currentTime-0.12)>0.001) await new Promise(resolve=>{
                v.addEventListener('seeked',resolve,{once:true});v.currentTime=0.12;
            });
            document.getElementById('draft').value='Actual unsaved surface draft';scrollTo(0,0);return true;
            """, contentWorld: .page)
            try await eventually(label + " paused deterministic video frame") {
                (try? await web.evaluateJavaScript("(()=>{const v=document.getElementById('video');return v.paused&&!v.seeking&&v.readyState>=2&&Math.abs(v.currentTime-0.12)<0.001;})()")) as? Bool == true
            }
        }
        func paper(_ web: WKWebView, label: String) async throws {
            let colors: [(String, [Double])] = [
                ("#18cd78", [24.0/255,205.0/255,120.0/255]),
                ("#fafafa", [250.0/255,250.0/255,250.0/255]),
                ("#151515", [21.0/255,21.0/255,21.0/255])]
            for (css, rgb) in colors {
                _ = try await web.callAsyncJavaScript("document.documentElement.style.background=color;document.body.style.background=color;return true;", arguments: ["color":css], contentWorld: .page)
                func matches(_ color: NSColor?) -> Bool {
                    guard let c = color?.usingColorSpace(.sRGB) else { return false }
                    return abs(c.redComponent-rgb[0])<0.01 && abs(c.greenComponent-rgb[1])<0.01 && abs(c.blueComponent-rgb[2])<0.01 && abs(c.alphaComponent-1)<0.01
                }
                try await eventually(label + " public background " + css) { matches(web.underPageBackgroundColor) }
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
                while ContinuousClock.now < deadline {
                    if matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor:$0) }) { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                check(matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor:$0) }), label + " paper follows live " + css)
                web.needsDisplay = true; web.displayIfNeeded()
                check(matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor:$0) }), label + " paper survives native redraw " + css)
            }
            _ = try await web.callAsyncJavaScript("document.documentElement.style.background='#18cd78';document.body.style.background='#18cd78';await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);return true;", contentWorld: .page)
        }
        func capture(_ name: String, web: WKWebView, fullscreenTarget: String? = nil) async throws {
            guard let actual = web.window else { throw PaperSurfaceFailure.oracle("Missing actual page window") }
            guard let pageState = try await web.evaluateJavaScript("""
            (()=>{const v=document.getElementById('video');return {paused:v.paused,seeking:v.seeking,
                time:v.currentTime,videoWidth:v.videoWidth,videoHeight:v.videoHeight,
                fullscreenElement:document.fullscreenElement?.id ?? '',
                htmlBackground:getComputedStyle(document.documentElement).backgroundColor,
                bodyBackground:getComputedStyle(document.body).backgroundColor};})()
            """) as? [String:Any], pageState["paused"] as? Bool == true,
                  pageState["seeking"] as? Bool == false, let videoTime = pageState["time"] as? Double,
                  abs(videoTime-0.12)<0.001 else { throw PaperSurfaceFailure.oracle("Capture requires the actual paused deterministic video frame") }
            if let fullscreenTarget, pageState["fullscreenElement"] as? String != fullscreenTarget {
                throw PaperSurfaceFailure.oracle("Capture requires the actual requested fullscreen DOM element")
            }
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where: { $0.windowID == CGWindowID(actual.windowNumber) && $0.owningApplication?.processID == pid }) else {
                throw PaperSurfaceFailure.oracle("Actual page window is not owned by this process")
            }
            let config = SCStreamConfiguration(); config.width = 600
            config.height = Int((600*target.frame.height/target.frame.width).rounded())
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow:target), configuration:config)
            guard image.width == config.width, image.height == config.height,
                  let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
                throw PaperSurfaceFailure.oracle("Actual owned-window PNG dimensions changed")
            }
            let file = name + ".png", sha = SHA256.hash(data:png).map { String(format:"%02x",$0) }.joined()
            try png.write(to:output.appendingPathComponent(file),options:.atomic)
            images.append(["file":file,"sha256":sha,"width":image.width,"height":image.height,
                "ownedWindowID":target.windowID,"ownedProcessID":pid,"fullscreenState":web.fullscreenState.rawValue,
                "nativeWindowClass":String(describing:type(of:actual)),"webBounds":NSStringFromRect(web.bounds),"pageState":pageState,
                "method":"SCScreenshotManager.desktopIndependentWindow","contentScope":"currentProcess","permissionsRequested":false])
        }

        try await prepare(primary,label:"Registered page")
        check(window.isVisible && window.isKeyWindow && primary.window === window, "Uses the shown production private BrowserUI")
        check((try await primary.evaluateJavaScript("document.getElementById('draft').value!==document.getElementById('draft').defaultValue")) as? Bool == true, "Registered page begins with a genuinely dirty form")
        try await paper(primary,label:"Registered page")
        try await capture("registered",web:primary)

        store.openPeek(base.appendingPathComponent("page"),from:primary)
        try await eventually("Production Peek is mounted") { store.primaryPeekView?.window === window }
        guard let peek = store.primaryPeekView else { throw PaperSurfaceFailure.environment }
        try await prepare(peek,label:"Peek")
        let document = store.documentIdentity(for:peek), state = try await peek.evaluateJavaScript(stateScript) as? String
        check(peek.navigationDelegate === store && store.profileID(for:peek) == BrowserProfile.defaultID, "Peek has its actual captured private owner")
        try await paper(peek,label:"Peek")
        try await capture("peek",web:peek)

        let formerPeekHost = peek.superview.map(ObjectIdentifier.init)
        let formerPrimaryHost = primary.superview.map(ObjectIdentifier.init)
        let promotedID = try store.promotePeek(in:.primary)
        func promotionBoundary(_ phase: String) {
            print("PAPER_PROMOTION_BOUNDARY",phase,
                "selected",store.selectedID == promotedID,"registered",store.views[promotedID] === peek,
                "current",store.currentView === peek,"hasPeek",store.primaryPeekView != nil,
                "correctWindow",peek.window === window,"anyWindow",peek.window != nil,
                "isEdgeHost",peek.superview is EdgeToEdgeWebHost,
                "oldPeekHost",peek.superview.map(ObjectIdentifier.init) == formerPeekHost,
                "oldPrimaryHost",peek.superview.map(ObjectIdentifier.init) == formerPrimaryHost,
                "windowVisible",window.isVisible,"shuttingDown",store.isShuttingDown,
                "fullscreen",peek.fullscreenState.rawValue,"borrowed",(peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed ?? false,
                "frame",NSStringFromRect(peek.frame),"bounds",NSStringFromRect(peek.bounds))
        }
        promotionBoundary("immediate")
        do {
            try await eventually("Promoted page is mounted as selected tab") { store.selectedID == promotedID && store.views[promotedID] === peek && peek.window === window && peek.superview is EdgeToEdgeWebHost }
        } catch { promotionBoundary("timeout"); throw error }
        promotionBoundary("mounted")
        let promotedState = try await peek.evaluateJavaScript(stateScript) as? String
        check(store.primaryPeekView == nil && store.documentIdentity(for:peek) === document && promotedState == state,
              "Peek promotion preserves the same page, document and actual unsaved form")
        try await paper(peek,label:"Promoted page")
        try await capture("promoted",web:peek)

        guard let host = peek.superview as? EdgeToEdgeWebHost else { throw PaperSurfaceFailure.environment }
        for target in ["element", "video"] {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); window.makeFirstResponder(peek)
            try await eventually("Fullscreen click has visible owned page focus") {
                guard window.isKeyWindow, peek.window === window else { return false }
                return (try? await peek.evaluateJavaScript("document.visibilityState==='visible'&&document.hasFocus()")) as? Bool == true
            }
            guard let point = try await peek.evaluateJavaScript("(()=>{const r=document.getElementById('enter-\(target)').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2};})()") as? [String:Double],
                  let x = point["x"], let y = point["y"], x>0,y>0,x<peek.bounds.width,y<peek.bounds.height else { throw PaperSurfaceFailure.oracle("Fullscreen button geometry") }
            let local = NSPoint(x:peek.bounds.minX+x,y:peek.isFlipped ? peek.bounds.minY+y : peek.bounds.maxY-y)
            let location = peek.convert(local,to:nil), time = ProcessInfo.processInfo.systemUptime
            for (kind,stamp,pressure) in [(NSEvent.EventType.leftMouseDown,time,1.0),(NSEvent.EventType.leftMouseUp,time+0.01,0.0)] {
                guard let event = NSEvent.mouseEvent(with:kind,location:location,modifierFlags:[],timestamp:stamp,windowNumber:window.windowNumber,context:nil,eventNumber:kind == .leftMouseDown ? 1 : 2,clickCount:1,pressure:Float(pressure)) else { throw PaperSurfaceFailure.environment }
                NSApp.postEvent(event,atStart:false)
            }
            try await eventually("Actual trusted activating fullscreen click") { (try? await peek.evaluateJavaScript("window.paperClick?.trusted===true&&window.paperClick?.active===true&&window.paperClick?.target==='\(target)'")) as? Bool == true }
            check(true,target + ": owned page receives an actual trusted activating click")
            try await eventually(target + " genuine element fullscreen") { peek.fullscreenState == .inFullscreen }
            let presentation = peek.window
            check(presentation != nil && presentation !== window && peek.superview !== host, target + ": WebKit genuinely borrows the same page into its fullscreen window")
            peek.needsDisplay = true; peek.displayIfNeeded()
            try await capture(target + "-fullscreen-redraw",web:peek,fullscreenTarget:target)
            _ = try await peek.callAsyncJavaScript("if(document.fullscreenElement) await Document.prototype.exitFullscreen.call(document);return true;",contentWorld:.defaultClient)
            try await eventually("Fullscreen restoration and native presentation retirement") {
                peek.fullscreenState == .notInFullscreen && (peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true && peek.window === window && peek.superview === host
            }
            check(presentation?.isVisible == false,target + ": fullscreen return retires WebKit's actual presentation window")
            host.layoutSubtreeIfNeeded()
            check(peek.frame == host.bounds && peek.bounds.width>0 && peek.bounds.height>0,target + ": fullscreen returns a fitted nonzero native viewport")
            let restoredState = try await peek.evaluateJavaScript(stateScript) as? String
            check(store.views[promotedID] === peek && store.documentIdentity(for:peek) === document && restoredState == state,
                  target + ": fullscreen redraw and restoration retain the live document and actual unsaved form")
            try await paper(peek,label:target + " restored page")
            try await capture(target + "-restored",web:peek)
        }

        store.close(promotedID)
        try await eventually("Promoted page closes through the actual browser action") { store.tab(promotedID) == nil && store.views[promotedID] == nil && peek.superview == nil }
        check(store.views[primaryID] === primary && store.primaryPeekView == nil,"Closing the promoted page leaves its original source and no orphaned Peek")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath:root.path),"Private surface checks do not request a saved-data key or write normal metadata")
        check(CGPreflightScreenCaptureAccess() == permissionBefore,"Owned-window capture leaves screen-recording permission unchanged")
        let record: [String:Any] = ["checks":checks,"failures":failures,"images":images,"ownedProcessID":pid,
            "contentScope":"currentProcess","permissionsRequested":false,"screenRecordingStateUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,
            "scope":"Actual source-built private BrowserUI, Peek promotion and genuine contrasting-element/paused-video fullscreen with native redraw; no host desktop input, normal profile, extension or motion certification."]
        try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("surfaces.json"),options:.atomic)
        print("PAGE_PAPER_SURFACES",checks,"CHECKS",failures,"FAILURES")
        return failures == 0 ? 0 : 1
    }
}
