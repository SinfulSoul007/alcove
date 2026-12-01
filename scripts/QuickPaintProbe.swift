import AppKit
import WebKit
import CryptoKit

private enum QuickPaintProbeError: Error { case invalidFixture }

/// Test-only observations of an owned fixture. No page style, native frame or layer is mutated.
@MainActor final class QuickPaintProbe {
    struct NativeContext {
        let frame:NSRect
        let bounds:NSRect
        let windowID:Int
        let point:NSPoint?
        let began:TimeInterval
    }
    struct FreshFrames {
        let token:String
        let frames:Int
        let width:Double
        let height:Double
        let generation:Int
        var record:[String:Any] { ["token":token,"frames":frames,"width":width,"height":height,"generation":generation] }
        func matches(_ bounds:NSRect) -> Bool {
            frames>=2 && abs(width-bounds.width)<1 && abs(height-bounds.height)<1
        }
    }
    var point:NSPoint?
    var promotionBegan:TimeInterval?
    private(set) var painted:[String:Bool] = [:]
    private(set) var calibrated:[String:Bool] = [:]

    func prepare(_ web:WKWebView) async throws {
        guard let r = try await web.evaluateJavaScript("""
            (()=>{const e=document.getElementById('element'),r=e.getBoundingClientRect();
              return {x:r.x,y:r.y,width:r.width,height:r.height,color:getComputedStyle(e).backgroundColor};})()
            """) as? [String:Any],let x=r["x"] as? Double,let y=r["y"] as? Double,
              r["width"] as? Double == 160,r["height"] as? Double == 96,
              r["color"] as? String == "rgb(34, 68, 204)",web.pageZoom == 1,web.magnification == 1 else {
            throw QuickPaintProbeError.invalidFixture
        }
        // Literal center of the controlled160x96blue panel; avoid its white/orange corner witnesses.
        point = NSPoint(x:x+80,y:y+48)
    }
    private func windowPoint(_ web:WKWebView)->NSPoint? {
        guard let point else { return nil }
        return web.convert(NSPoint(x:web.bounds.minX+point.x,y:web.isFlipped ? web.bounds.minY+point.y : web.bounds.maxY-point.y),to:nil)
    }
    func freeze(_ web:WKWebView,_ window:NSWindow)->NativeContext {
        NativeContext(frame:window.frame,bounds:web.bounds,windowID:window.windowNumber,point:windowPoint(web),began:ProcessInfo.processInfo.systemUptime)
    }
    private func publicViewTree(_ web:WKWebView)->[[String:Any]] {
        var records:[[String:Any]] = []
        func visit(_ view:NSView,_ depth:Int) {
            guard records.count<24 else { return }
            var r:[String:Any] = ["class":String(describing:type(of:view)),"depth":depth,
                "frame":NSStringFromRect(view.frame),"bounds":NSStringFromRect(view.bounds),
                "alpha":view.alphaValue,"hidden":view.isHidden,"hiddenByAncestor":view.isHiddenOrHasHiddenAncestor,
                "safeAreaTop":view.safeAreaInsets.top,"safeAreaBottom":view.safeAreaInsets.bottom,
                "windowID":view.window?.windowNumber ?? -1,"subviewCount":view.subviews.count]
            if let layer = view.layer {
                r["layer"] = ["class":String(describing:type(of:layer)),"bounds":NSStringFromRect(layer.bounds),
                    "position":NSStringFromPoint(layer.position),"opacity":layer.opacity,"hidden":layer.isHidden,
                    "sublayerCount":layer.sublayers?.count ?? 0,"animations":layer.animationKeys() ?? [],
                    "presentationBounds":layer.presentation().map{NSStringFromRect($0.bounds)} ?? "none",
                    "presentationOpacity":layer.presentation()?.opacity ?? -1]
            }
            if let scroll = view as? NSScrollView {
                r["scrollInsets"] = [scroll.contentInsets.top,scroll.contentInsets.left,scroll.contentInsets.bottom,scroll.contentInsets.right]
                r["automaticallyAdjustsContentInsets"] = scroll.automaticallyAdjustsContentInsets
            }
            records.append(r)
            if depth<3 { for child in view.subviews.prefix(8) { visit(child,depth+1) } }
        }
        visit(web,0)
        var parent = web.superview,depth = -1
        while let view = parent,depth >= -5,records.count<24 {
            records.append(["class":String(describing:type(of:view)),"depth":depth,
                "frame":NSStringFromRect(view.frame),"bounds":NSStringFromRect(view.bounds),
                "alpha":view.alphaValue,"hidden":view.isHidden,"layerOpacity":view.layer?.opacity ?? -1,
                "layerAnimations":view.layer?.animationKeys() ?? []])
            parent = view.superview; depth -= 1
        }
        return records
    }
    func inspect(_ name:String,image:CGImage,web:WKWebView,window:NSWindow,targetSize:NSSize,before:NativeContext,freshBefore:FreshFrames? = nil) async throws -> [String:Any] {
        let afterPoint = windowPoint(web)
        let stable = web.window === window && window.windowNumber == before.windowID && window.frame == before.frame && web.bounds == before.bounds && afterPoint == before.point &&
            abs(targetSize.width-before.frame.width)<0.01 && abs(targetSize.height-before.frame.height)<0.01
        var r:[String:Any] = ["nativeGeometryStable":stable,"captureBeganUptime":before.began,
            "captureCompletedUptime":ProcessInfo.processInfo.systemUptime,"windowKey":window.isKeyWindow,
            "windowVisible":window.isVisible,"windowOcclusion":window.occlusionState.rawValue,
            "viewTreeAfterImage":publicViewTree(web)]
        if let promotionBegan { r["millisecondsSincePromotion"] = (before.began-promotionBegan)*1000 }
        var rawBlue = false,witness:[String:Any] = [:]
        if let point,let mapped = before.point {
            let px = Int((mapped.x/before.frame.width*Double(image.width)).rounded())
            let py = Int(((before.frame.height-mapped.y)/before.frame.height*Double(image.height)).rounded())
            let bitmap = NSBitmapImageRep(cgImage:image)
            var colors:[[Double]] = [],valid = stable && px>0 && py>0 && px<image.width-1 && py<image.height-1
            if valid {
                for dy in -1...1 { for dx in -1...1 {
                    if let c = bitmap.colorAt(x:px+dx,y:py+dy)?.usingColorSpace(.sRGB) {
                        colors.append([c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent])
                        // Independent literal#2244cc blue, allowing captured display color conversion.
                        if !(c.blueComponent>0.55 && c.redComponent<0.3 && c.greenComponent<0.4) { valid = false }
                    } else { valid = false }
                } }
            }
            rawBlue = valid
            witness = ["cssX":point.x,"cssY":point.y,"windowPoint":NSStringFromPoint(mapped),
                "pixelX":px,"pixelY":py,"sRGB3x3":colors,"rawPixelsMatchLiteralBlue":valid]
        }
        // Query only after retaining the original screenshot, so this layout read cannot prepare its pixels.
        let dom = (try await web.evaluateJavaScript("""
            (()=>{const e=document.getElementById('element'),r=e.getBoundingClientRect();return {
              width:innerWidth,height:innerHeight,visibility:document.visibilityState,focused:document.hasFocus(),
              fullscreen:document.fullscreenElement?.id ?? '',panel:{x:r.x,y:r.y,width:r.width,height:r.height},
              color:getComputedStyle(e).backgroundColor};})()
            """)) as? [String:Any] ?? [:]
        r["domAfterImage"] = dom
        var calibrationValid = false
        if let point,let panel = dom["panel"] as? [String:Any],
           let x = panel["x"] as? Double,let y = panel["y"] as? Double,
           let width = panel["width"] as? Double,let height = panel["height"] as? Double {
            let marginX = 2*before.frame.width/Double(image.width)
            let marginY = 2*before.frame.height/Double(image.height)
            // Check the frozen CSS point against the post-image literal panel, including sampling margin.
            // The controlled central band also excludes its text and white/orange corner witnesses.
            calibrationValid = stable && dom["color"] as? String == "rgb(34, 68, 204)" &&
                abs(width-160)<0.1 && abs(height-96)<0.1 &&
                point.x>x+marginX && point.x<x+width-marginX &&
                point.y>y+marginY && point.y<y+height-marginY &&
                abs((point.x-x)/width-0.5)<0.1 && abs((point.y-y)/height-0.5)<0.1
        }
        if let freshBefore {
            let freshAfter = try await freshSnapshot(web,token:freshBefore.token)
            let freshValid = freshBefore.matches(before.bounds) && freshAfter?.matches(before.bounds) == true &&
                freshAfter?.generation == freshBefore.generation && freshAfter?.width == freshBefore.width && freshAfter?.height == freshBefore.height
            r["freshFramesBeforeImage"] = freshBefore.record
            r["freshFramesAfterImage"] = freshAfter?.record ?? [:]
            r["freshFramesStableThroughImage"] = freshValid
            calibrationValid = calibrationValid && freshValid
        }
        calibrated[name] = calibrationValid
        painted[name] = rawBlue && calibrationValid
        witness["calibrationValid"] = calibrationValid
        witness["calibrationFailure"] = calibrationValid ? "none" : "Native geometry, controlled panel point or fresh-frame bracket changed; pixel result is not a qualified paint oracle"
        witness["paintsLiteralBlue"] = painted[name] == true
        r["witness"] = witness
        return r
    }
    func beginFreshFrames(_ web:WKWebView) async throws -> String {
        let token = UUID().uuidString
        _ = try await web.callAsyncJavaScript("""
            window.alcovePaintProbeStop?.();
            const p={token,frames:0,width:innerWidth,height:innerHeight,generation:0};window.alcovePaintProbe=p;
            let scheduled=false,stopped=false;
            function schedule(){if(!scheduled&&!stopped){scheduled=true;requestAnimationFrame(step);}}
            function step(){scheduled=false;if(stopped||window.alcovePaintProbe!==p)return;
              if(p.width===innerWidth&&p.height===innerHeight)p.frames++;
              else{p.frames=1;p.width=innerWidth;p.height=innerHeight;p.generation++;}
              if(p.frames<2)schedule();
            }
            function resized(){p.frames=0;p.generation++;schedule();}
            window.addEventListener('resize',resized);
            window.alcovePaintProbeStop=()=>{stopped=true;window.removeEventListener('resize',resized);};
            schedule();return true;
            """,arguments:["token":token],contentWorld:.defaultClient)
        return token
    }
    func freshSnapshot(_ web:WKWebView,token:String) async throws -> FreshFrames? {
        guard let p = try await web.callAsyncJavaScript("const p=window.alcovePaintProbe;return p ? {token:p.token,frames:p.frames,width:p.width,height:p.height,generation:p.generation} : null;",contentWorld:.defaultClient) as? [String:Any],
              p["token"] as? String == token,let frames = p["frames"] as? Int,
              let width = p["width"] as? Double,let height = p["height"] as? Double,let generation = p["generation"] as? Int else { return nil }
        return FreshFrames(token:token,frames:frames,width:width,height:height,generation:generation)
    }
    func hasFreshMatchingFrames(_ web:WKWebView,token:String) async throws -> Bool {
        try await freshSnapshot(web,token:token)?.matches(web.bounds) == true
    }
    func stopFreshFrames(_ web:WKWebView,token:String) async throws {
        _ = try await web.callAsyncJavaScript("if(window.alcovePaintProbe?.token===token)window.alcovePaintProbeStop?.();return true;",arguments:["token":token],contentWorld:.defaultClient)
    }
}
