import AppKit
import WebKit

@MainActor private final class ReentrantWebView: WKWebView {
    var whenResized: (() -> Void)?
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); whenResized?() }
}

@MainActor private final class InputReceiver: NSView {
    var receive: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { receive?(event) }
    override func mouseUp(with event: NSEvent) { receive?(event) }
    override func keyUp(with event: NSEvent) { receive?(event) }
    override func flagsChanged(with event: NSEvent) { receive?(event) }
}

@MainActor private final class NativeFixture {
    let window: NSWindow
    let root: NSView
    let view: NSView
    let sourceID=UUID(),profileID=UUID(),mountID=UUID()
    var documentID=UUID(),epoch=UUID()
    var time=1_000_000.0
    var captures:[CGRect]=[]
    var replies:[@MainActor (CGImage?) -> Void]=[]
    var scheduled:[@MainActor () -> Void]=[]
    var controller: FrameCompositor!
    init(window: NSWindow, initial: CGRect, view supplied: NSView? = nil,
         inputMonitor: @escaping FrameCompositor.InputMonitor = { mask, handler in NSEvent.addLocalMonitorForEvents(matching:mask) { handler($0) } }) {
        self.window=window;root=NSView(frame:window.contentView?.bounds ?? CGRect(x:0,y:0,width:1000,height:650))
        view=supplied ?? NSView(frame:.zero);window.contentView=root
        let revokedEpoch=UUID()
        controller=FrameCompositor(root:root,web:view,initial:initial,context:{ [weak self] in
            guard let self else { return nil }
            return FrameScope(sourceID:self.sourceID,documentID:self.documentID,profileID:self.profileID,mountID:self.mountID,
                windowID:window.windowNumber,windowFrame:window.frame,scale:Double(window.backingScaleFactor),isPrivate:true)
        },ownerRevision:{ [weak self] in self?.epoch ?? revokedEpoch },capture:{ [weak self] _,_,rect,reply in
            guard let self else { return false };self.captures.append(rect);self.replies.append(reply);return true
        },now:{ [weak self] in self?.time ?? 0 },inputMonitor:inputMonitor,schedule:{ [weak self] _,work in self?.scheduled.append(work) })
    }
    @discardableResult func deliver(_ image:(CGRect)->CGImage) -> Bool {
        guard let rect=captures.last,let reply=replies.last else { return false }
        time += 0.01;reply(image(rect));return true
    }
}

@main struct NativeChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native execution outside the qualified disposable runner\n",stderr);exit(78) }
        NSApplication.shared.setActivationPolicy(.regular);setbuf(stdout,nil)
        Task { @MainActor in await run() }
        NSApp.run()
    }
    @MainActor static func run() async {
        var checks=0,failures=0
        func check(_ value:Bool,_ name:String) { checks += 1;if !value { failures += 1 };print("\(value ? "PASS" : "FAIL"): \(name)") }
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:650),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let root=NSView(frame:NSRect(x:0,y:0,width:1000,height:650));window.contentView=root
        let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:.zero,configuration:config)
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        let old=CGRect(x:268,y:8,width:724,height:610),target=CGRect(x:8,y:8,width:984,height:610)
        var time=10.0,document=UUID(),ownerEpoch=UUID()
        let source=UUID(),profile=UUID(),mount=UUID()
        var callbacks:[(CGImage?)->Void]=[]
        var requestedRects:[CGRect]=[]
        let controller=FrameCompositor(root:root,web:web,initial:old,context:{
            FrameScope(sourceID:source,documentID:document,profileID:profile,mountID:mount,
                windowID:window.windowNumber,windowFrame:window.frame,scale:Double(window.backingScaleFactor),isPrivate:true)
        },ownerRevision:{ownerEpoch},capture:{ _,_,rect,completion in requestedRects.append(rect);callbacks.append(completion);return true },now:{time})
        func image(_ rect:CGRect)->CGImage {
            let scale=window.backingScaleFactor
            let context=CGContext(data:nil,width:Int(rect.width*scale),height:Int(rect.height*scale),bitsPerComponent:8,
                bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(NSColor.systemGreen.cgColor);context.fill(CGRect(x:0,y:0,width:context.width,height:context.height))
            return context.makeImage()!
        }
        let parent=web.superview
        print("NATIVE_INITIAL", "window",NSStringFromRect(window.frame),"root",NSStringFromRect(root.frame),
              "clip",NSStringFromRect(controller.viewportRect),"web",NSStringFromRect(root.convert(web.bounds,from:web)),
              "windowID",window.windowNumber,"scale",window.backingScaleFactor,
              "reduceMotion",NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        controller.request(to:target)
        print("NATIVE_REQUEST", "rects",requestedRects.map(NSStringFromRect),"completion",controller.completionSource ?? "pending",
              "clip",NSStringFromRect(controller.viewportRect),"web",NSStringFromRect(root.convert(web.bounds,from:web)))
        guard !callbacks.isEmpty else {
            print("FAIL: Native fixture has no pending capture to exercise");controller.invalidate();window.close();exit(2)
        }
        check(requestedRects == [old] && root.convert(web.bounds,from:web) == old,"Pending capture leaves the original viewport mounted and unchanged")
        time=10.02;callbacks[0](image(old))
        check(controller.hasOverlay && controller.liveSizeChanges == 1,"A current accurate frame creates one overlay and one live viewport resize")
        controller.tick(at:10.16)
        check(abs(controller.viewportRect.minX-138)<0.000001 && abs(controller.viewportRect.width-854)<0.000001,
              "The actual native clipping view reaches literal halfway geometry")
        check(root.convert(web.bounds,from:web) == target && web.superview === parent,
              "The actual live web view stays at final window coordinates without reparenting")
        check(controller.overlayRect == old && controller.overlayIgnoresInput,
              "The unscaled old frame keeps its window coordinates and cannot intercept input")
        let event=NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:500,y:400),modifierFlags:[],timestamp:0,
            windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        check(controller.handle(event) === event && !controller.hasOverlay,"Input removes the frame before forwarding the original event unchanged")
        controller.tick(at:11)
        check(controller.viewportRect == target && !controller.hasOverlay,"An obsolete display callback cannot bring back the frame after input")
        time=20;controller.request(to:old);time=20.051;controller.checkDeadline()
        check(controller.viewportRect == old && !controller.hasOverlay && controller.fallback,
              "Preparation timeout reaches the real target without an animated success")
        controller.request(to:target)
        check(callbacks.count == 2 && controller.viewportRect == target,
              "A cancelled but outstanding physical capture prevents additional native work")
        callbacks[1](image(target))
        time=30;controller.request(to:old)
        check(callbacks.count == 3,"The actual old callback restores capture availability")
        callbacks[1](image(target))
        check(!controller.hasOverlay,"A duplicate old callback cannot attach an image to the current request")
        time=30.01;callbacks[2](image(target))
        check(controller.hasOverlay,"The newer callback remains usable after rejecting an old duplicate")
        ownerEpoch=UUID();document=UUID();controller.tick(at:30.1)
        check(!controller.hasOverlay,"A changed document identity cancels the actual native overlay")
        time=40;controller.request(to:target)
        let count=callbacks.count
        controller.invalidate()
        callbacks.last?(image(old))
        check(!controller.hasOverlay && web.superview === parent,"Teardown and a late native reply release image state while preserving live ownership")
        controller.request(to:target)
        check(callbacks.count == count && !controller.hasOverlay,"An invalidated controller cannot restart a native capture")

        let nextRoot=NSView(frame:root.frame);window.contentView=nextRoot
        let nextWeb=ReentrantWebView(frame:.zero,configuration:config)
        var reentrantCalls:[(CGRect,(CGImage?)->Void)]=[]
        let next=FrameCompositor(root:nextRoot,web:nextWeb,initial:old,context:{
            FrameScope(sourceID:source,documentID:document,profileID:profile,mountID:mount,
                windowID:window.windowNumber,windowFrame:window.frame,scale:Double(window.backingScaleFactor),isPrivate:true)
        },ownerRevision:{ownerEpoch},capture:{_,_,rect,callback in reentrantCalls.append((rect,callback));return true},now:{time})
        let alternate=CGRect(x:100,y:8,width:892,height:610)
        nextWeb.whenResized={ [weak nextWeb,weak next] in nextWeb?.whenResized=nil;next?.request(to:alternate) }
        time=50;next.request(to:target);time=50.01;reentrantCalls[0].1(image(old))
        check(reentrantCalls.count == 2,"A real WKWebView size callback can synchronously request a replacement transition")
        time=50.02;reentrantCalls[1].1(image(old))
        check(next.hasOverlay && nextRoot.convert(nextWeb.bounds,from:nextWeb) == alternate,
              "An older publication cannot cancel a successor requested reentrantly by native layout")
        next.invalidate();nextWeb.stopLoading()
        let lastRoot=NSView(frame:nextRoot.frame);window.contentView=lastRoot
        let lastWeb=ReentrantWebView(frame:.zero,configuration:config)
        var unexpectedCaptures=0
        let last=FrameCompositor(root:lastRoot,web:lastWeb,initial:old,context:{
            FrameScope(sourceID:source,documentID:document,profileID:profile,mountID:mount,
                windowID:window.windowNumber,windowFrame:window.frame,scale:Double(window.backingScaleFactor),isPrivate:true)
        },ownerRevision:{ownerEpoch},capture:{_,_,_,_ in unexpectedCaptures += 1;return false},now:{time})
        lastWeb.whenResized={ [weak lastWeb,weak last] in lastWeb?.whenResized=nil;last?.request(to:alternate,reducedMotion:true) }
        last.request(to:target,reducedMotion:true)
        check(lastRoot.convert(lastWeb.bounds,from:lastWeb) == alternate && last.viewportRect == alternate && unexpectedCaptures == 0,
              "A reduced-motion layout cannot overwrite a successor's origin after reentrant native resizing")
        last.invalidate();lastWeb.stopLoading()
        let reversal=NativeFixture(window:window,initial:old)
        reversal.controller.request(to:target);reversal.deliver(image)
        reversal.controller.request(to:old)
        check(reversal.controller.viewportRect == old && reversal.root.convert(reversal.view.bounds,from:reversal.view) == old,
              "Immediate reversal before the first display tick restores both clip and live viewport")
        reversal.controller.invalidate()

        let transferred=NativeFixture(window:window,initial:old)
        transferred.controller.request(to:target);transferred.deliver(image)
        let successor=NSView(frame:transferred.root.bounds);transferred.root.addSubview(successor);successor.addSubview(transferred.view)
        let successorFrame=CGRect(x:24,y:30,width:320,height:180);transferred.view.frame=successorFrame
        transferred.controller.tick(at:transferred.time+0.1)
        check(!transferred.controller.hasOverlay && transferred.view.superview === successor && transferred.view.frame == successorFrame,
              "Revoking a reparented mount releases its image without writing into the successor")
        transferred.controller.invalidate()

        let watchdog=NativeFixture(window:window,initial:old)
        watchdog.controller.request(to:target);watchdog.deliver(image)
        let delayedFinish=watchdog.scheduled.last
        watchdog.epoch=UUID();watchdog.documentID=UUID();delayedFinish?()
        check(!watchdog.controller.hasOverlay,"An offscreen watchdog releases the image when source context is lost")
        watchdog.controller.invalidate()

        let restored=NativeFixture(window:window,initial:old),originalDocument=UUID()
        restored.documentID=originalDocument;restored.controller.request(to:target)
        restored.epoch=UUID();restored.documentID=UUID()
        restored.epoch=UUID();restored.documentID=originalDocument
        restored.deliver(image)
        check(!restored.controller.hasOverlay && restored.root.convert(restored.view.bounds,from:restored.view) == old,
              "Source withdrawal and restoration before the first callback cannot revive the old image")
        restored.controller.invalidate()

        window.setContentSize(NSSize(width:4000,height:2400))
        let oversized=NativeFixture(window:window,initial:old)
        oversized.controller.request(to:target)
        let actualPixels=window.frame.width*window.frame.height*window.backingScaleFactor*window.backingScaleFactor
        check(actualPixels>8_000_000 && oversized.captures.isEmpty && oversized.controller.viewportRect == target &&
              oversized.root.convert(oversized.view.bounds,from:oversized.view) == target,
              "An actual window above the pixel budget still applies valid layout without capture")
        oversized.controller.invalidate();window.setContentSize(NSSize(width:1000,height:650))

        // These go through the installed local monitor and actual native event
        // queue/receiver, with a future fixture clock to prevent display ticks
        // from completing the image before the input event is observed.
        let inputTypes:[(NSEvent.EventType,String)]=[(.leftMouseDragged,"mouse drag"),(.leftMouseUp,"mouse release"),(.keyUp,"key release"),(.flagsChanged,"modifier change")]
        for (kind,label) in inputTypes {
            let receiver=InputReceiver(frame:.zero)
            var monitored=0,removedBeforeDispatch=false,forwardedOriginal=false
            weak var observedController:FrameCompositor?
            let input=NativeFixture(window:window,initial:old,view:receiver,inputMonitor:{ mask,handler in
                // Register the production-supplied mask with the actual AppKit
                // monitor. Observe its real handler return, before window-level
                // dispatch may discard an unpaired synthetic mouse event.
                NSEvent.addLocalMonitorForEvents(matching:mask) { event in
                    let forwarded=handler(event);monitored += 1
                    removedBeforeDispatch = observedController?.hasOverlay == false
                    forwardedOriginal = forwarded === event
                    return forwarded
                }
            })
            observedController=input.controller
            window.makeFirstResponder(receiver)
            if kind == .leftMouseDragged || kind == .leftMouseUp {
                let down=NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:300,y:100),modifierFlags:[],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:70,clickCount:1,pressure:1)!
                NSApp.sendEvent(down)
            }
            input.controller.request(to:target);input.deliver(image)
            let hadOverlay=input.controller.hasOverlay
            monitored=0;removedBeforeDispatch=false;forwardedOriginal=false
            var received=0
            var queued:NSEvent?
            receiver.receive={ _ in received += 1 }
            let event:NSEvent
            if kind == .keyUp || kind == .flagsChanged {
                event=NSEvent.keyEvent(with:kind,location:NSPoint(x:300,y:100),modifierFlags:kind == .flagsChanged ? .shift : [],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,characters:kind == .flagsChanged ? "" : "x",charactersIgnoringModifiers:kind == .flagsChanged ? "" : "x",isARepeat:false,keyCode:kind == .flagsChanged ? 56 : 7)!
            } else {
                event=NSEvent.mouseEvent(with:kind,location:NSPoint(x:300,y:100),modifierFlags:[],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,eventNumber:71,clickCount:1,pressure:0)!
            }
            NSApp.postEvent(event,atStart:true)
            queued=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.2),inMode:.default,dequeue:true)
            if let queued { NSApp.sendEvent(queued) }
            check(hadOverlay && monitored==1 && removedBeforeDispatch && forwardedOriginal,
                  "Installed input monitor revokes and forwards original \(label) once")
            print("INPUT_OBSERVATION",label,"overlayBefore",hadOverlay,"monitored",monitored,"received",received,"removed",removedBeforeDispatch,"original",forwardedOriginal)
            receiver.receive=nil;input.controller.invalidate()
        }
        web.stopLoading();window.contentView=nil;window.close()
        print("\(checks) native compositor checks, \(failures) failures");exit(failures == 0 ? 0:1)
    }
}
