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
        var phase = "initial-window-sizing", tracedWeb:WKWebView = primary
        let traceBegan = ProcessInfo.processInfo.systemUptime
        var windowEvents:[[String:Any]] = [], droppedWindowEvents = 0, stackCount = 0
        var previousFrame = window.frame
        var borderResizeBegan = false, borderResizeEnded = false, borderChangedWhileLive = false
        var borderInputFrame:NSRect?
        func recordWindowEvent(_ name:String,stack:Bool = false) {
            guard windowEvents.count<256 else { droppedWindowEvents += 1; return }
            let frame = window.frame, changed = frame != previousFrame
            if let beforeInput = borderInputFrame {
                if name == NSWindow.willStartLiveResizeNotification.rawValue { borderResizeBegan = true }
                if borderResizeBegan && window.inLiveResize && frame != beforeInput { borderChangedWhileLive = true }
                if name == NSWindow.didEndLiveResizeNotification.rawValue && borderResizeBegan && borderChangedWhileLive {
                    borderResizeEnded = true
                }
            }
            var event:[String:Any] = ["name":name,"phase":phase,"seconds":ProcessInfo.processInfo.systemUptime-traceBegan,
                "windowFrame":NSStringFromRect(frame),"windowMinSize":NSStringFromSize(window.minSize),
                "windowContentMinSize":NSStringFromSize(window.contentMinSize),"windowMaxSize":NSStringFromSize(window.maxSize),
                "contentFrame":window.contentView.map {NSStringFromRect($0.frame)} ?? "none",
                "borderInputArmed":borderInputFrame != nil,"borderResizeBegan":borderResizeBegan,
                "borderFrameChangedWhileLive":borderChangedWhileLive,"borderResizeEnded":borderResizeEnded,
                "windowStyleMask":window.styleMask.rawValue,"windowVisible":window.isVisible,"inLiveResize":window.inLiveResize,
                "webFrame":NSStringFromRect(tracedWeb.frame),"webBounds":NSStringFromRect(tracedWeb.bounds),
                "webWindowID":tracedWeb.window?.windowNumber ?? -1,"fullscreenState":tracedWeb.fullscreenState.rawValue,
                "borrowed":(tracedWeb as? SplitDropWebView)?.websiteFullscreen?.isBorrowed ?? false,
                "hostClass":tracedWeb.superview.map {String(describing:type(of:$0))} ?? "none"]
            if stack && changed && stackCount<6 { event["stack"] = Thread.callStackSymbols; stackCount += 1 }
            windowEvents.append(event); previousFrame = frame
        }
        func persistWindowTrace() throws {
            let record:[String:Any] = ["events":windowEvents,"dropped":droppedWindowEvents,"stackCount":stackCount,
                "scope":"Exact owned primary window notifications and public fullscreen state; no method replacement or geometry mutation"]
            try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys])
                .write(to:output.appendingPathComponent("window-trace.json"),options:.atomic)
        }
        let eventNames:[NSNotification.Name] = [NSWindow.didResizeNotification,NSWindow.didMoveNotification,
            NSWindow.willStartLiveResizeNotification,NSWindow.didEndLiveResizeNotification,
            NSWindow.willEnterFullScreenNotification,NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,NSWindow.didExitFullScreenNotification]
        let eventTokens = eventNames.map { name in
            NotificationCenter.default.addObserver(forName:name,object:window,queue:.main) { note in
                MainActor.assumeIsolated { recordWindowEvent(note.name.rawValue,stack:true) }
            }
        }
        defer { eventTokens.forEach(NotificationCenter.default.removeObserver); try? persistWindowTrace() }
        recordWindowEvent("baseline-before-native-border-resize")
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
        try await eventually("Actual owned window active before native border resize") { NSApp.isActive && window.isKeyWindow && window.isVisible }
        guard window.frame.width>1000,window.frame.height>650 else { throw PaperSurfaceFailure.oracle("The controlled screen must expose both initial native resize deltas") }
        for edge in ["right","bottom"] {
            let beforeResize = window.frame
            let desiredResize = edge == "right" ? NSRect(x:beforeResize.minX,y:beforeResize.minY,width:1000,height:beforeResize.height) :
                NSRect(x:beforeResize.minX,y:beforeResize.maxY-650,width:beforeResize.width,height:650)
            let down = edge == "right" ? NSPoint(x:beforeResize.width-2,y:beforeResize.height/2) : NSPoint(x:beforeResize.width/2,y:2)
            let dragged = edge == "right" ? NSPoint(x:down.x+1000-beforeResize.width,y:down.y) :
                NSPoint(x:down.x,y:down.y+beforeResize.height-650)
            let resizeTime = ProcessInfo.processInfo.systemUptime
            borderResizeBegan = false; borderResizeEnded = false; borderChangedWhileLive = false
            borderInputFrame = window.frame
            phase = "owned-native-" + edge + "-edge-drag"; recordWindowEvent("before-native-resize-events")
            // Queue the entire owned mouse sequence before AppKit starts its local tracking loop.
            for (kind,point,stamp,pressure) in [(NSEvent.EventType.leftMouseDown,down,resizeTime,1.0),
                (.leftMouseDragged,dragged,resizeTime+0.02,1.0),(.leftMouseUp,dragged,resizeTime+0.04,0.0)] {
                guard let event = NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],timestamp:stamp,
                    windowNumber:window.windowNumber,context:nil,eventNumber:kind == .leftMouseDown ? 1 : 2,clickCount:1,pressure:Float(pressure)) else { throw PaperSurfaceFailure.environment }
                NSApp.postEvent(event,atStart:false)
            }
            try await eventually("Actual native " + edge + " edge resize began, changed frame while live and ended") {
                borderResizeBegan && borderChangedWhileLive && borderResizeEnded && !window.inLiveResize
            }
            check(borderResizeBegan,edge + ": owned native edge drag enters AppKit live resize")
            check(borderChangedWhileLive && borderResizeEnded,edge + ": owned native edge drag changes frame while live and completes")
            let resized = window.frame
            let nativeResizeMatches = abs(resized.minX-desiredResize.minX)<=1 && abs(resized.minY-desiredResize.minY)<=1 &&
                abs(resized.width-desiredResize.width)<=1 && abs(resized.height-desiredResize.height)<=1
            check(nativeResizeMatches,edge + ": actual native edge drag sets the controlled browser frame")
            print("PAPER_NATIVE_BORDER_RESIZE",edge,"initial",beforeResize,"requested",desiredResize,"actual",resized)
            borderInputFrame = nil
            guard nativeResizeMatches else { try persistWindowTrace(); return 1 }
            phase = "native-" + edge + "-resize-completed"; recordWindowEvent("after-native-edge-resize")
        }
        let permissionBefore = CGPreflightScreenCaptureAccess()
        let pid = ProcessInfo.processInfo.processIdentifier
        var images: [[String: Any]] = []
        var pixelWitnesses = 0, pixelFailures = 0
        func pixelCheck(_ value: Bool, _ label: String) {
            pixelWitnesses += 1; if !value { pixelFailures += 1 }; check(value,label)
        }
        func persistProgress() throws {
            try persistWindowTrace()
            let record: [String:Any] = ["checks":checks,"failures":failures,"images":images,"ownedProcessID":pid,
                "pixelWitnesses":pixelWitnesses,"pixelFailures":pixelFailures,
                "independentFullscreenPixelsQualified":pixelWitnesses == 11 && pixelFailures == 0,
                "contentScope":"currentProcess","permissionsRequested":false,
                "screenRecordingStateUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,"completeSurfaceFlow":false]
            try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys])
                .write(to:output.appendingPathComponent("surfaces-progress.json"),options:.atomic)
        }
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
            _ = try await web.callAsyncJavaScript("document.documentElement.style.background='#18cd78';document.body.style.background='#18cd78';return true;", contentWorld: .page)
            try await eventually(label + " capture background") {
                guard let c = web.underPageBackgroundColor.usingColorSpace(.sRGB) else { return false }
                return abs(c.redComponent-24.0/255)<0.01 && abs(c.greenComponent-205.0/255)<0.01 && abs(c.blueComponent-120.0/255)<0.01
            }
        }
        func capture(_ name: String, web: WKWebView, fullscreenTarget: String? = nil) async throws {
            guard let actual = web.window else { throw PaperSurfaceFailure.oracle("Missing actual page window") }
            func pointInWindow(_ x:CGFloat,_ y:CGFloat)->NSPoint {
                let local=NSPoint(x:web.bounds.minX+x,y:web.isFlipped ? web.bounds.minY+y : web.bounds.maxY-y)
                return web.convert(local,to:nil)
            }
            func nativeGeometry() -> [String:Any] {
                func point(_ x:CGFloat,_ y:CGFloat)->String { NSStringFromPoint(pointInWindow(x,y)) }
                return ["windowID":actual.windowNumber,"windowFrame":NSStringFromRect(actual.frame),
                    "contentFrame":actual.contentView.map {NSStringFromRect($0.frame)} ?? "none",
                    "contentLayoutRect":NSStringFromRect(actual.contentLayoutRect),
                    "webFrame":NSStringFromRect(web.frame),"webBounds":NSStringFromRect(web.bounds),
                    "webVisibleRect":NSStringFromRect(web.visibleRect),"webFlipped":web.isFlipped,
                    "cssOriginInWindow":point(0,0),"cssUnitXInWindow":point(1,0),"cssUnitYInWindow":point(0,1),
                    "webZoom":web.pageZoom,"webMagnification":web.magnification,
                    "webWindowID":web.window?.windowNumber ?? -1,"hostClass":web.superview.map {String(describing:type(of:$0))} ?? "none"]
            }
            let nativeBeforeDOM = nativeGeometry()
            let pageScript = """
            (()=>{const v=document.getElementById('video'),r=document.fullscreenElement?.getBoundingClientRect(),vr=v.getBoundingClientRect(),c=getComputedStyle(v);return {paused:v.paused,seeking:v.seeking,
                time:v.currentTime,videoWidth:v.videoWidth,videoHeight:v.videoHeight,
                fullscreenElement:document.fullscreenElement?.id ?? '',innerWidth,innerHeight,
                clientWidth:document.documentElement.clientWidth,clientHeight:document.documentElement.clientHeight,
                visualViewport:visualViewport ? {width:visualViewport.width,height:visualViewport.height,offsetLeft:visualViewport.offsetLeft,offsetTop:visualViewport.offsetTop,scale:visualViewport.scale} : null,
                videoRect:{x:vr.x,y:vr.y,width:vr.width,height:vr.height},videoClientWidth:v.clientWidth,videoClientHeight:v.clientHeight,
                borderLeft:parseFloat(c.borderLeftWidth),borderRight:parseFloat(c.borderRightWidth),
                borderTop:parseFloat(c.borderTopWidth),borderBottom:parseFloat(c.borderBottomWidth),
                objectFit:c.objectFit,objectPosition:c.objectPosition,boxSizing:c.boxSizing,controls:v.controls,
                fullscreenRect:r ? {x:r.x,y:r.y,width:r.width,height:r.height} : null,
                paddingLeft:parseFloat(c.paddingLeft),paddingRight:parseFloat(c.paddingRight),
                paddingTop:parseFloat(c.paddingTop),paddingBottom:parseFloat(c.paddingBottom),
                htmlBackground:getComputedStyle(document.documentElement).backgroundColor,
                bodyBackground:getComputedStyle(document.body).backgroundColor};})()
            """
            guard let pageState = try await web.evaluateJavaScript(pageScript) as? [String:Any], pageState["paused"] as? Bool == true,
                  pageState["seeking"] as? Bool == false, let videoTime = pageState["time"] as? Double,
                  abs(videoTime-0.12)<0.001 else { throw PaperSurfaceFailure.oracle("Capture requires the actual paused deterministic video frame") }
            if let fullscreenTarget, pageState["fullscreenElement"] as? String != fullscreenTarget {
                throw PaperSurfaceFailure.oracle("Capture requires the actual requested fullscreen DOM element")
            }
            let nativeAfterDOM = nativeGeometry()
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where: { $0.windowID == CGWindowID(actual.windowNumber) && $0.owningApplication?.processID == pid }) else {
                throw PaperSurfaceFailure.oracle("Actual page window is not owned by this process")
            }
            let config = SCStreamConfiguration(); config.width = 600
            config.height = Int((600*target.frame.height/target.frame.width).rounded())
            config.showsCursor = false
            let nativeBeforeImage = nativeGeometry(), capturedWindowFrame = actual.frame
            let origin = pointInWindow(0,0), unitX = pointInWindow(1,0), unitY = pointInWindow(0,1)
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow:target), configuration:config)
            let nativeAfterImage = nativeGeometry()
            let pageStateAfter = (try await web.evaluateJavaScript(pageScript)) as? [String:Any] ?? [:]
            let nativeAfterSecondDOM = nativeGeometry()
            guard image.width == config.width, image.height == config.height,
                  let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
                throw PaperSurfaceFailure.oracle("Actual owned-window PNG dimensions changed")
            }
            let file = name + ".png", sha = SHA256.hash(data:png).map { String(format:"%02x",$0) }.joined()
            try png.write(to:output.appendingPathComponent(file),options:.atomic)
            let imageIndex = images.count
            images.append(["file":file,"sha256":sha,"width":image.width,"height":image.height,
                "ownedWindowID":target.windowID,"ownedProcessID":pid,"fullscreenState":web.fullscreenState.rawValue,
                "nativeWindowClass":String(describing:type(of:actual)),"webBounds":NSStringFromRect(web.bounds),"pageState":pageState,
                "pageStateAfter":pageStateAfter,"nativeBeforeDOM":nativeBeforeDOM,"nativeAfterDOM":nativeAfterDOM,
                "nativeBeforeImage":nativeBeforeImage,"nativeAfterImage":nativeAfterImage,"nativeAfterSecondDOM":nativeAfterSecondDOM,
                "shareableWindowFrame":NSStringFromRect(target.frame),"sourceBrowserWindowFrame":NSStringFromRect(window.frame),
                "method":"SCScreenshotManager.desktopIndependentWindow","contentScope":"currentProcess","permissionsRequested":false])
            try persistProgress()
            if let fullscreenTarget {
                let nativeBracket = [nativeAfterDOM,nativeBeforeImage,nativeAfterImage,nativeAfterSecondDOM]
                    .allSatisfy { NSDictionary(dictionary:nativeBeforeDOM).isEqual(NSDictionary(dictionary:$0)) }
                let domBracket = NSDictionary(dictionary:pageState).isEqual(NSDictionary(dictionary:pageStateAfter))
                let captureSizeMatches = abs(target.frame.width-capturedWindowFrame.width)<0.01 && abs(target.frame.height-capturedWindowFrame.height)<0.01
                images[imageIndex]["geometryBracketStable"] = nativeBracket && domBracket && captureSizeMatches
                try persistProgress()
                guard nativeBracket,domBracket,captureSizeMatches,web.window === actual else {
                    throw PaperSurfaceFailure.oracle("Fullscreen DOM/native/window geometry changed around the actual screenshot; pixels are not qualified")
                }
                guard web.pageZoom == 1, web.magnification == 1,
                      let iw = pageState["innerWidth"] as? Double, let ih = pageState["innerHeight"] as? Double,
                      let rect = pageState["fullscreenRect"] as? [String:Double],
                      let x = rect["x"], let y = rect["y"], let rw = rect["width"], let rh = rect["height"],
                      abs(iw-web.bounds.width)<1, abs(ih-web.bounds.height)<1,
                      abs(x)<1, abs(y)<1, abs(rw-iw)<1, abs(rh-ih)<1 else {
                    throw PaperSurfaceFailure.oracle("Fullscreen CSS/native coordinate calibration must match the literal full-viewport fixture")
                }
                let bitmap = NSBitmapImageRep(cgImage:image)
                var sampleRecords:[[String:Any]] = []
                func sample(_ x: Double, _ y: Double, matches: (NSColor)->Bool) -> Bool {
                    let windowPoint = NSPoint(x:origin.x+x*(unitX.x-origin.x)+y*(unitY.x-origin.x),
                                              y:origin.y+x*(unitX.y-origin.y)+y*(unitY.y-origin.y))
                    let px = Int((windowPoint.x/capturedWindowFrame.width*Double(image.width)).rounded())
                    let py = Int(((capturedWindowFrame.height-windowPoint.y)/capturedWindowFrame.height*Double(image.height)).rounded())
                    var colors:[[Double]] = [], passed = px>0 && py>0 && px<image.width-1 && py<image.height-1
                    if passed {
                        for dy in -1...1 { for dx in -1...1 {
                            if let color = bitmap.colorAt(x:px+dx,y:py+dy)?.usingColorSpace(.sRGB) {
                                colors.append([color.redComponent,color.greenComponent,color.blueComponent,color.alphaComponent])
                                if !matches(color) { passed = false }
                            } else { passed = false }
                        } }
                    }
                    sampleRecords.append(["cssX":x,"cssY":y,"windowPoint":NSStringFromPoint(windowPoint),
                        "pixelX":px,"pixelY":py,"sRGB3x3":colors,"passed":passed,"nativeAtSample":nativeGeometry()])
                    return passed
                }
                if fullscreenTarget == "element" {
                    pixelCheck(sample(iw*0.5,ih*0.5) { $0.blueComponent>0.55 && $0.redComponent<0.3 && $0.greenComponent<0.4 },"Actual fullscreen panel paints its literal blue center")
                    pixelCheck(sample(iw*0.3,ih*0.3) { $0.redComponent>0.85 && $0.greenComponent>0.85 && $0.blueComponent>0.85 },"Actual fullscreen panel paints the independent white witness")
                    pixelCheck(sample(iw*0.7,ih*0.7) { $0.redComponent>0.7 && $0.greenComponent>0.35 && $0.greenComponent<0.8 && $0.blueComponent<0.25 },"Actual fullscreen panel paints the independent orange witness")
                } else if fullscreenTarget == "video" {
                    guard pageState["videoWidth"] as? Int == 320,pageState["videoHeight"] as? Int == 240,
                          ["paddingLeft","paddingRight","paddingTop"].allSatisfy({ pageState[$0] as? Double == 48 }),
                          pageState["paddingBottom"] as? Double == 192,
                          ["borderLeft","borderRight","borderTop","borderBottom"].allSatisfy({ pageState[$0] as? Double == 0 }),
                          pageState["objectFit"] as? String == "contain",pageState["objectPosition"] as? String == "50% 50%",
                          pageState["boxSizing"] as? String == "border-box",iw>96,ih>240 else {
                        throw PaperSurfaceFailure.oracle("Pinned320x240frame, literal48/48/192/48padding, no border and centered contain fit are required")
                    }
                    // Hand-checked points in independently decoded WebKit frame0.12:
                    // white clock face(238,120), yellow(33,215),green(65,215),red(97,215).
                    // The controlled bottom padding keeps every known reference point above the normal native media HUD.
                    // Object-fit uses the asymmetric content box; all4source points and RGB thresholds are unchanged.
                    let contentWidth = iw-96, contentHeight = ih-240
                    let scale = min(contentWidth/320,contentHeight/240)
                    let left = 48+(contentWidth-320*scale)/2, top = 48+(contentHeight-240*scale)/2
                    let right = left+320*scale, bottom = top+240*scale
                    let contentMidX = 48+contentWidth/2, contentMidY = 48+contentHeight/2
                    func framePoint(_ x: Double,_ y: Double,matches:(NSColor)->Bool)->Bool { sample(left+x*scale,top+y*scale,matches:matches) }
                    pixelCheck(framePoint(238,120) { $0.redComponent>0.75 && $0.greenComponent>0.75 && $0.blueComponent>0.75 },"Actual pinned video paints its known white clock face")
                    pixelCheck(framePoint(33,215) { $0.redComponent>0.35 && $0.greenComponent>0.35 && $0.blueComponent<0.25 },"Actual pinned video paints its known yellow bar")
                    pixelCheck(framePoint(65,215) { $0.greenComponent>0.35 && $0.redComponent<0.25 && $0.blueComponent<0.25 },"Actual pinned video paints its known green bar")
                    pixelCheck(framePoint(97,215) { $0.redComponent>0.35 && $0.greenComponent<0.25 && $0.blueComponent<0.25 },"Actual pinned video paints its known red bar")
                    pixelCheck(sample(24,ih*0.5) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its black left CSS padding")
                    pixelCheck(sample(iw-24,ih*0.5) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its black right CSS padding")
                    if left-48>2 {
                        pixelCheck(sample((48+left)/2,contentMidY) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its natural left aspect-ratio letterbox")
                        pixelCheck(sample((right+iw-48)/2,contentMidY) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its natural right aspect-ratio letterbox")
                    } else if top-48>2 {
                        pixelCheck(sample(contentMidX,(48+top)/2) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its natural top aspect-ratio letterbox")
                        pixelCheck(sample(contentMidX,(bottom+ih-192)/2) { $0.redComponent<0.12 && $0.greenComponent<0.12 && $0.blueComponent<0.12 },"Actual video preserves its natural bottom aspect-ratio letterbox")
                    } else { throw PaperSurfaceFailure.oracle("The controlled fullscreen fixture must expose natural aspect-ratio letterboxing") }
                } else { throw PaperSurfaceFailure.oracle("Unexpected fullscreen pixel target") }
                images[imageIndex]["pixelSamples"] = sampleRecords
                try persistProgress()
            }

        }

        try await prepare(primary,label:"Registered page")
        check(window.isVisible && window.isKeyWindow && primary.window === window, "Uses the shown production private BrowserUI")
        check((try await primary.evaluateJavaScript("document.getElementById('draft').value!==document.getElementById('draft').defaultValue")) as? Bool == true, "Registered page begins with a genuinely dirty form")
        try await paper(primary,label:"Registered page")
        try await capture("registered",web:primary)

        store.openPeek(base.appendingPathComponent("page"),from:primary)
        try await eventually("Production Peek is mounted") { store.primaryPeekView?.window === window }
        guard let peek = store.primaryPeekView else { throw PaperSurfaceFailure.environment }
        tracedWeb = peek
        try await prepare(peek,label:"Peek")
        let document = store.documentIdentity(for:peek), state = try await peek.evaluateJavaScript(stateScript) as? String
        check(peek.navigationDelegate === store && store.profileID(for:peek) == BrowserProfile.defaultID, "Peek has its actual captured private owner")
        try await paper(peek,label:"Peek")
        try await capture("peek",web:peek)

        guard let content = window.contentView else { throw PaperSurfaceFailure.environment }
        let expectedPrimaryRect = content.convert(primary.bounds,from:primary)
        func hasPrimaryViewport(_ web: WKWebView) -> Bool {
            guard web.window === window else { return false }
            let r = content.convert(web.bounds,from:web)
            return abs(r.minX-expectedPrimaryRect.minX)<=1 && abs(r.minY-expectedPrimaryRect.minY)<=1 &&
                abs(r.width-expectedPrimaryRect.width)<=1 && abs(r.height-expectedPrimaryRect.height)<=1
        }
        let formerPeekHost = peek.superview.map(ObjectIdentifier.init)
        let formerPrimaryHost = primary.superview.map(ObjectIdentifier.init)
        let promotedID = try store.promotePeek(in:.primary)
        var lastBoundary = ""
        func promotionBoundary(_ phase: String) {
            let r = peek.window === window ? content.convert(peek.bounds,from:peek) : .zero
            let signature = "\(store.selectedID == promotedID) \(store.views[promotedID] === peek) \(peek.superview.map(ObjectIdentifier.init) == formerPeekHost) \(peek.window === window) \(NSStringFromRect(r))"
            if phase == "native-update",signature == lastBoundary { return }; lastBoundary = signature
            print("PAPER_PROMOTION_BOUNDARY",phase,
                "selected",store.selectedID == promotedID,"registered",store.views[promotedID] === peek,
                "current",store.currentView === peek,"hasPeek",store.primaryPeekView != nil,
                "correctWindow",peek.window === window,"anyWindow",peek.window != nil,"primaryViewport",hasPrimaryViewport(peek),
                "actualRect",NSStringFromRect(r),"expectedRect",NSStringFromRect(expectedPrimaryRect),
                "isEdgeHost",peek.superview is EdgeToEdgeWebHost,
                "oldPeekHost",peek.superview.map(ObjectIdentifier.init) == formerPeekHost,
                "oldPrimaryHost",peek.superview.map(ObjectIdentifier.init) == formerPrimaryHost,
                "windowVisible",window.isVisible,"shuttingDown",store.isShuttingDown,
                "fullscreen",peek.fullscreenState.rawValue,"borrowed",(peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed ?? false,
                "frame",NSStringFromRect(peek.frame),"bounds",NSStringFromRect(peek.bounds))
        }
        let wasPosting = peek.postsFrameChangedNotifications; peek.postsFrameChangedNotifications = true
        let frameObservation = NotificationCenter.default.addObserver(forName:NSView.frameDidChangeNotification,object:peek,queue:.main) { _ in
            MainActor.assumeIsolated { promotionBoundary("native-frame") }
        }
        let windowObservation = NotificationCenter.default.addObserver(forName:NSWindow.didUpdateNotification,object:window,queue:.main) { _ in
            MainActor.assumeIsolated { promotionBoundary("native-update") }
        }
        defer {
            NotificationCenter.default.removeObserver(frameObservation); NotificationCenter.default.removeObserver(windowObservation)
            peek.postsFrameChangedNotifications = wasPosting
        }
        promotionBoundary("immediate")
        var mounted = false
        do {
            try await eventually("Promoted page occupies the actual selected main viewport") {
                store.selectedID == promotedID && store.views[promotedID] === peek && hasPrimaryViewport(peek)
            }
            mounted = true
        } catch { promotionBoundary("timeout") }
        promotionBoundary(mounted ? "mounted" : "failed")
        var promotedState: String?
        if mounted { promotedState = try await peek.evaluateJavaScript(stateScript) as? String }
        check(mounted && store.primaryPeekView == nil && store.documentIdentity(for:peek) === document && promotedState == state,
              "Peek promotion preserves the live document in the actual selected main viewport")
        try persistProgress()
        guard mounted else { return 1 }
        try await paper(peek,label:"Promoted page")
        try await capture("promoted",web:peek)

        guard let host = peek.superview as? EdgeToEdgeWebHost else { throw PaperSurfaceFailure.environment }
        let fullscreenObservation = peek.observe(\.fullscreenState,options:[.new]) { _,_ in
            MainActor.assumeIsolated { recordWindowEvent("public-fullscreen-state-changed") }
        }
        defer { fullscreenObservation.invalidate() }
        for target in ["element", "video"] {
            phase = target + "-input-readiness"; recordWindowEvent("before-input-readiness")
            let browserFrameBeforeInputReadiness = window.frame
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); window.makeFirstResponder(peek)
            var lastInputBoundary = ""
            try await eventually("Fullscreen button is the actual active native hit target") {
                guard window.isKeyWindow,peek.window === window,
                      let point = try? await peek.evaluateJavaScript("(()=>{const r=document.getElementById('enter-\(target)').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2};})()") as? [String:Double],
                      let x = point["x"],let y = point["y"],let root = window.contentView else { return false }
                let local = NSPoint(x:peek.bounds.minX+x,y:peek.isFlipped ? peek.bounds.minY+y : peek.bounds.maxY-y)
                let location = peek.convert(local,to:nil)
                // NSView.hitTest receives its superview's coordinates.
                let hitPoint = root.superview?.convert(location,from:nil) ?? root.convert(location,from:nil)
                let hit = root.hitTest(hitPoint)
                let hitsPage = hit.map { $0 === peek || $0.isDescendant(of:peek) } ?? false
                let focused = (try? await peek.evaluateJavaScript("document.visibilityState==='visible'&&document.hasFocus()")) as? Bool == true
                let signature = "\(NSApp.isActive) \(focused) \(hitsPage) \(hit.map {String(describing:type(of:$0))} ?? "none")"
                if signature != lastInputBoundary {
                    lastInputBoundary = signature
                    print("PAPER_FULLSCREEN_INPUT_BOUNDARY",target,"appActive",NSApp.isActive,"documentFocused",focused,
                          "hitsPage",hitsPage,"hit",hit.map {String(describing:type(of:$0))} ?? "none",
                          "cssPoint",x,y,"windowPoint",location,"webFlipped",peek.isFlipped)
                }
                return NSApp.isActive && focused && hitsPage && x>0 && y>0 && x<peek.bounds.width && y<peek.bounds.height
            }
            guard let point = try await peek.evaluateJavaScript("(()=>{const r=document.getElementById('enter-\(target)').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2};})()") as? [String:Double],
                  let x = point["x"], let y = point["y"], x>0,y>0,x<peek.bounds.width,y<peek.bounds.height else { throw PaperSurfaceFailure.oracle("Fullscreen button geometry") }
            let local = NSPoint(x:peek.bounds.minX+x,y:peek.isFlipped ? peek.bounds.minY+y : peek.bounds.maxY-y)
            let location = peek.convert(local,to:nil), time = ProcessInfo.processInfo.systemUptime
            let browserFrameBeforeFullscreen = window.frame
            phase = target + "-trusted-click-posting"; recordWindowEvent("before-trusted-click")
            for (kind,stamp,pressure) in [(NSEvent.EventType.leftMouseDown,time,1.0),(NSEvent.EventType.leftMouseUp,time+0.01,0.0)] {
                guard let event = NSEvent.mouseEvent(with:kind,location:location,modifierFlags:[],timestamp:stamp,windowNumber:window.windowNumber,context:nil,eventNumber:kind == .leftMouseDown ? 1 : 2,clickCount:1,pressure:Float(pressure)) else { throw PaperSurfaceFailure.environment }
                NSApp.postEvent(event,atStart:false)
            }
            do {
                try await eventually("Actual trusted activating fullscreen click") { (try? await peek.evaluateJavaScript("window.paperClick?.trusted===true&&window.paperClick?.active===true&&window.paperClick?.target==='\(target)'")) as? Bool == true }
            } catch {
                let trace = try? await peek.evaluateJavaScript("JSON.stringify({click:window.paperClick,last:window.paperLastClick,result:window.paperFullscreenResult,focused:document.hasFocus(),visibility:document.visibilityState})")
                print("PAPER_FULLSCREEN_CLICK_FAILURE",target,"windowPoint",location,"appActive",NSApp.isActive,"trace",trace ?? "unavailable")
                throw error
            }
            phase = target + "-trusted-click-received"; recordWindowEvent("trusted-click-received")
            check(true,target + ": owned page receives an actual trusted activating click")
            try await eventually(target + " genuine element fullscreen") { peek.fullscreenState == .inFullscreen }
            phase = target + "-in-fullscreen"; recordWindowEvent("entered-fullscreen")
            let presentation = peek.window
            check(presentation != nil && presentation !== window && peek.superview !== host, target + ": WebKit genuinely borrows the same page into its fullscreen window")
            peek.needsDisplay = true; peek.displayIfNeeded()
            try await capture(target + "-fullscreen-redraw",web:peek,fullscreenTarget:target)
            phase = target + "-exit-requesting"; recordWindowEvent("before-exit-script")
            _ = try await peek.callAsyncJavaScript("if(document.fullscreenElement) await Document.prototype.exitFullscreen.call(document);return true;",contentWorld:.defaultClient)
            phase = target + "-exit-script-returned"; recordWindowEvent("exit-script-returned")
            try await eventually("Fullscreen restoration and native presentation retirement") {
                peek.fullscreenState == .notInFullscreen && (peek as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true && peek.window === window && peek.superview === host
            }
            phase = target + "-host-restored"; recordWindowEvent("host-restored")
            check(presentation?.isVisible == false,target + ": fullscreen return retires WebKit's actual presentation window")
            let immediateReturnedFrame = window.frame
            func frameRestored() -> Bool {
                let returned = window.frame
                return abs(returned.minX-browserFrameBeforeFullscreen.minX)<=1 && abs(returned.minY-browserFrameBeforeFullscreen.minY)<=1 &&
                    abs(returned.width-browserFrameBeforeFullscreen.width)<=1 && abs(returned.height-browserFrameBeforeFullscreen.height)<=1
            }
            let returnDeadline = ContinuousClock.now.advanced(by:.seconds(12))
            var matchingSince:ContinuousClock.Instant?, settled = false
            while ContinuousClock.now < returnDeadline {
                if frameRestored() && !window.inLiveResize {
                    if matchingSince == nil { matchingSince = ContinuousClock.now }
                    if let matchingSince, matchingSince.duration(to:ContinuousClock.now) >= .milliseconds(100) { settled = true; break }
                } else { matchingSince = nil }
                try await Task.sleep(for:.milliseconds(25))
            }
            phase = target + "-return-check"; recordWindowEvent("return-frame-check-ended"); try persistWindowTrace()
            check(settled,target + ": fullscreen return preserves the browser window frame without any user resize")
            print("PAPER_FULLSCREEN_WINDOW_RETURN",target,"beforeReadiness",browserFrameBeforeInputReadiness,
                  "beforeTrustedClick",browserFrameBeforeFullscreen,"immediateReturn",immediateReturnedFrame,"settledReturn",window.frame,"matched",settled)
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
        let record: [String:Any] = ["checks":checks,"failures":failures,"images":images,"ownedProcessID":pid,"completeSurfaceFlow":true,
            "pixelWitnesses":pixelWitnesses,"pixelFailures":pixelFailures,"independentFullscreenPixelsQualified":pixelWitnesses == 11 && pixelFailures == 0,
            "contentScope":"currentProcess","permissionsRequested":false,"screenRecordingStateUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,
            "scope":"Actual source-built private BrowserUI, Peek promotion and genuine contrasting-element/paused-video fullscreen with native redraw; no host desktop input, normal profile, extension or motion certification."]
        try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("surfaces.json"),options:.atomic)
        print("PAGE_PAPER_SURFACES",checks,"CHECKS",failures,"FAILURES")
        return failures == 0 ? 0 : 1
    }
}
