// THROWAWAY RESEARCH ONLY. Guarded before AppKit allocation. Host compile only.
import AppKit
import WebKit

@MainActor private final class Probe: NSObject, WKNavigationDelegate {
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1000,height:650),
        styleMask:[.titled,.closable],backing:.buffered,defer:false)
    let root = NSView(frame:NSRect(x:0,y:0,width:1000,height:650))
    let web: WKWebView
    var started = false, finished = false
    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame:NSRect(x:8,y:8,width:724,height:610),configuration:configuration)
        super.init()
        window.isReleasedWhenClosed=false;window.title="Alcove stable capture API comparison"
        window.contentView=root;root.addSubview(web);web.navigationDelegate=self
        window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        web.loadHTMLString("""
        <!doctype html><style>html,body{margin:0;min-height:3000px;background:#18cd78}input{margin:24px}
        #right{position:fixed;right:12px;top:35%;height:30%;width:8px;background:#ea2eac}
        #ruler{position:fixed;right:160px;top:35%;height:30%;width:8px;background:#245bff}
        #bottom{position:fixed;bottom:12px;left:35%;width:30%;height:8px;background:#ff9900}</style>
        <input id="draft" value="Initial"><canvas id="canvas" width="120" height="32"></canvas>
        <div id="right"></div><div id="ruler"></div><div id="bottom"></div><script>
        window.token=Date.now().toString(36)+Math.random();window.ticks=0;
        const canvas=document.getElementById('canvas'),ctx=canvas.getContext('2d');
        function tick(){ticks++;ctx.fillStyle=ticks%2?'black':'white';ctx.fillRect(0,0,120,32);
        ctx.fillStyle='red';ctx.fillText(String(ticks),8,20);requestAnimationFrame(tick)}tick();
        </script>
        """,baseURL:nil)
    }
    func state() async throws -> [String:Any] {
        guard let value=try await web.evaluateJavaScript("""
        ({token, ticks, dirty:document.getElementById('draft').value!==document.getElementById('draft').defaultValue,
        innerWidth,innerHeight,clientWidth:document.documentElement.clientWidth,
        right:document.getElementById('right').getBoundingClientRect().right,
        rulerRight:document.getElementById('ruler').getBoundingClientRect().right,
        bottom:document.getElementById('bottom').getBoundingClientRect().bottom})
        """) as? [String:Any] else { throw CocoaError(.coderReadCorrupt) }
        return value
    }
    let sourceID=UUID(),documentID=UUID(),profileID=UUID(),mountID=UUID()
    func scope() -> FrameScope {
        FrameScope(sourceID:sourceID,documentID:documentID,profileID:profileID,mountID:mountID,
            windowID:window.windowNumber,windowFrame:window.frame,scale:Double(window.backingScaleFactor),isPrivate:true)
    }
    func snapshot(_ provider:String) async throws -> CGImage {
        let original=scope(),rect=web.convert(web.bounds,to:nil),points=web.bounds.size
        let image:CGImage
        if provider=="own-window" {
            image=try await withCheckedThrowingContinuation { continuation in
                let accepted=OwnWindowFrameCapture.capture(web,original,rect) { image in
                    if let image { continuation.resume(returning:image) }
                    else { continuation.resume(throwing:CocoaError(.fileReadUnknown)) }
                }
                if !accepted { continuation.resume(throwing:CocoaError(.fileReadUnknown)) }
            }
        } else {
            let configuration=WKSnapshotConfiguration()
            configuration.rect=web.bounds;configuration.afterScreenUpdates=true
            let bitmap:NSImage=try await withCheckedThrowingContinuation { continuation in
                web.takeSnapshot(with:configuration) { image,error in
                    if let image { continuation.resume(returning:image) }
                    else { continuation.resume(throwing:error ?? CocoaError(.fileReadUnknown)) }
                }
            }
            guard bitmap.size==points else { throw CocoaError(.coderReadCorrupt) }
            var proposed=NSRect(origin:.zero,size:points)
            guard let cg=bitmap.cgImage(forProposedRect:&proposed,context:nil,hints:nil) else { throw CocoaError(.fileReadUnknown) }
            image=cg
        }
        guard scope()==original,web.window===window,web.superview===root,window.isKeyWindow,window.isVisible,
              web.convert(web.bounds,to:nil)==rect,web.bounds.size==points,
              Double(image.width)==(points.width*original.scale).rounded(),
              Double(image.height)==(points.height*original.scale).rounded() else { throw CocoaError(.coderReadCorrupt) }
        return image
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        guard !started else { return };started=true
        Task { @MainActor in
            do { try await run() } catch { print("FAIL: snapshot feasibility",error);finish(1) }
        }
    }
    func run() async throws {
        _ = try await web.evaluateJavaScript("document.getElementById('draft').value='Actual unsaved draft';true")
        try await Task.sleep(for:.milliseconds(600))
        let original=try await state(),fixedScope=scope(),fixedRect=web.convert(web.bounds,to:nil)
        let permissionBefore=CGPreflightScreenCaptureAccess()
        guard let output=ProcessInfo.processInfo.environment["ALCOVE_CAPTURE_COMPARISON_OUTPUT"] else { throw CocoaError(.fileWriteUnknown) }
        let directory=URL(fileURLWithPath:output,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var records:[[String:Any]]=[]
        // First call of each API is labeled cold; order then alternates.
        // Every request uses this same unmoved 724x610 viewport and dirty page.
        let order=[("own0","own-window"),("wk0","webkit"),("wk1","webkit"),("own1","own-window"),
                   ("own2","own-window"),("wk2","webkit"),("wk3","webkit"),("own3","own-window"),
                   ("own4","own-window"),("wk4","webkit"),("wk5","webkit"),("own5","own-window")]
        for (phase,provider) in order {
            guard scope()==fixedScope,web.convert(web.bounds,to:nil)==fixedRect else { throw CocoaError(.userCancelled) }
            let width=724.0,requestStart=ProcessInfo.processInfo.systemUptime
            // Include actual CGImage preparation, not just an NSImage callback.
            let cg=try await snapshot(provider),replyTime=ProcessInfo.processInfo.systemUptime
            let current=try await state()
            let bitmap=NSBitmapImageRep(cgImage:cg)
            guard let png=bitmap.representation(using:.png,properties:[:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to:directory.appendingPathComponent(phase+".png"),options:.atomic)
            var right = -1,ruler = -1
            for x in 0..<cg.width {
                guard let color=bitmap.colorAt(x:x,y:cg.height/2)?.usingColorSpace(.sRGB) else { continue }
                let r=color.redComponent*255,g=color.greenComponent*255,b=color.blueComponent*255
                if r>200 && g<90 && b>100 && b<220 { right=x }
                if b>210 && g>70 && g<130 && r<65 { ruler=x }
            }
            var bottom = -1
            for y in 0..<cg.height {
                guard let color=bitmap.colorAt(x:cg.width/2,y:y)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent*255>200 && color.greenComponent*255>100 && color.greenComponent*255<180 && color.blueComponent*255<50 { bottom=y }
            }
            let scale=Double(cg.width)/width
            let expectedBottom=(current["bottom"] as? Double ?? -1000)*scale-1
            let expectedRight=(current["right"] as? Double ?? -1000)*scale-1
            let expectedRuler=(current["rulerRight"] as? Double ?? -1000)*scale-1
            let valid=current["token"] as? String == original["token"] as? String &&
                current["dirty"] as? Bool == true && current["innerWidth"] as? Double == width &&
                current["innerHeight"] as? Double == 610 && web.bounds.width == width &&
                web.bounds.height == 610 && abs(Double(cg.height)/610-scale)<0.001 &&
                abs(Double(right)-expectedRight)<=2 && abs(Double(ruler)-expectedRuler)<=2 && abs(Double(bottom)-expectedBottom)<=2 &&
                web.superview===root && !web.configuration.websiteDataStore.isPersistent &&
                scope()==fixedScope && web.convert(web.bounds,to:nil)==fixedRect &&
                CGPreflightScreenCaptureAccess()==permissionBefore && (current["ticks"] as? Int ?? -1) >= (original["ticks"] as? Int ?? 0)
            let record:[String:Any]=["phase":phase,"provider":provider,"requestMs":(replyTime-requestStart)*1000,
                "cold":phase=="wk0" || phase=="own0","points":[web.bounds.width,web.bounds.height],
                "windowFrame":NSStringFromRect(window.frame),"windowID":window.windowNumber,"backingScale":window.backingScaleFactor,
                "bottom":bottom,"expectedBottom":expectedBottom,
                "pixels":[cg.width,cg.height],"pid":ProcessInfo.processInfo.processIdentifier,"permissionUnchanged":CGPreflightScreenCaptureAccess()==permissionBefore,
                "windowRect":NSStringFromRect(fixedRect),"right":right,"ruler":ruler,"expectedRight":expectedRight,
                "expectedRuler":expectedRuler,"valid":valid,"state":current]
            records.append(record)
            print("SNAPSHOT",String(data:try JSONSerialization.data(withJSONObject:record,options:.sortedKeys),encoding:.utf8)!)
        }
        try JSONSerialization.data(withJSONObject:records,options:[.prettyPrinted,.sortedKeys])
            .write(to:directory.appendingPathComponent("observations.json"),options:.atomic)
        print("Scope: throwaway same-page stable-viewport API comparison, six captures per provider; no motion, browser integration, performance guarantee or product qualification")
        let finalTicks=(records.last?["state"] as? [String:Any])?["ticks"] as? Int ?? -1
        finish(records.count==12 && finalTicks>(original["ticks"] as? Int ?? 0) && records.allSatisfy{$0["valid"] as? Bool == true} ? 0:1)
    }
    func finish(_ code:Int32) { finished=true;web.stopLoading();window.close();exit(code) }
}

@main private struct Main {
    @MainActor static func main() {
        setbuf(stdout,nil)
        guard CaptureRuntime.qualified(),ProcessInfo.processInfo.environment["ALCOVE_CAPTURE_COMPARISON_OUTPUT"] != nil else { print("Refusing GUI execution outside the qualified disposable runner");exit(78) }
        NSApplication.shared.setActivationPolicy(.regular)
        let probe=Probe()
        Task { @MainActor in
            try? await Task.sleep(for:.seconds(45))
            if !probe.finished { print("FAIL: bounded snapshot probe timed out");probe.finish(1) }
        }
        withExtendedLifetime(probe){NSApp.run()}
    }
}
