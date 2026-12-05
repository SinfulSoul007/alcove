import AppKit
import BrowserCore

/// A transient native host for one newly owned extension view. It never takes
/// ownership of the source browser window, its delegate, or another view parent.
@MainActor final class BrowserExtensionPopup:NSObject,NSPopoverDelegate {
    private final class AnchorProbe:NSView {
        var changed:(@MainActor()->Void)?
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();changed?()}
        override func viewDidMoveToSuperview(){super.viewDidMoveToSuperview();changed?()}
        override func viewDidHide(){super.viewDidHide();changed?()}
        override func hitTest(_ point:NSPoint)->NSView?{nil}
    }
    private weak var anchor:NSView?,sourceWindow:NSWindow?
    private let content:NSView,onClose:@MainActor()->Void
    private let popover=NSPopover(),controller=NSViewController()
    private var probe:AnchorProbe?
    private var observations:[NSObjectProtocol]=[]
    private var escapeMonitor:Any?
    private var finished=false,resizing=false
    var isShown:Bool{!finished && popover.isShown}
    var contentSize:NSSize{popover.contentSize}
    init?(anchor:NSView,content:NSView,preferredSize:NSSize,onClose:@escaping @MainActor()->Void) {
        guard let window=anchor.window,window.isVisible,!window.isMiniaturized,
              !anchor.isHiddenOrHasHiddenAncestor,content.superview==nil else{return nil}
        self.anchor=anchor;sourceWindow=window;self.content=content;self.onClose=onClose
        super.init()
        popover.behavior = .transient;popover.animates=false;popover.delegate=self
        let size=fitted(preferredSize)
        controller.view=NSView(frame:NSRect(origin:.zero,size:size))
        popover.contentViewController=controller;popover.contentSize=size
        for name in [NSWindow.willCloseNotification,NSWindow.didMiniaturizeNotification] {
            observations.append(NotificationCenter.default.addObserver(forName:name,object:window,queue:.main){[weak self] _ in
                MainActor.assumeIsolated{self?.close()}
            })
        }
    }
    private var anchorIsCurrent:Bool {
        guard let anchor,let window=sourceWindow,anchor.window === window,window.isVisible,!window.isMiniaturized,
              !anchor.isHiddenOrHasHiddenAncestor,!anchor.visibleRect.intersection(anchor.bounds).isEmpty else{return false}
        return true
    }
    private func fitted(_ preferred:NSSize)->NSSize {
        let screen=sourceWindow?.screen?.visibleFrame
        let size=EngineExtensionPopupSize(preferredWidth:preferred.width,preferredHeight:preferred.height,
            availableWidth:screen.map{max(1,$0.width-32)} ?? 800,availableHeight:screen.map{max(1,$0.height-32)} ?? 600)
        return NSSize(width:size.width,height:size.height)
    }
    @discardableResult func show(canPresent:@MainActor()->Bool={true})->Bool {
        guard !finished else{return false}
        guard anchorIsCurrent,let anchor,
              content.superview==nil || content.superview === controller.view else{close();return false}
        if popover.isShown{return true}
        content.frame=controller.view.bounds;content.autoresizingMask=[.width,.height]
        controller.view.addSubview(content)
        let probe=AnchorProbe(frame:.zero);self.probe=probe
        probe.changed={[weak self] in guard let self,!self.finished else{return};if !self.anchorIsCurrent{self.close()}}
        anchor.addSubview(probe)
        guard !finished,canPresent(),!finished,anchorIsCurrent,content.superview === controller.view else{close();return false}
        popover.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:.minY)
        guard !finished,anchorIsCurrent,popover.isShown else{close();return false}
        escapeMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
            let consumed=MainActor.assumeIsolated { ()->Bool in
                guard let self,!self.finished,self.popover.isShown,
                      event.window === self.content.window,event.keyCode==53,
                      event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else{return false}
                self.close();return true
            }
            return consumed ? nil : event
        }
        return true
    }
    func resize(_ size:NSSize) {
        guard !finished,!resizing else{return}
        guard anchorIsCurrent else{close();return}
        resizing=true;defer{resizing=false}
        let size=fitted(size)
        if popover.contentSize != size{popover.contentSize=size}
        if controller.view.frame.size != size{controller.view.setFrameSize(size)}
        if content.superview === controller.view,content.frame != controller.view.bounds{content.frame=controller.view.bounds}
    }
    func popoverDidClose(_ notification:Notification){close()}
    func close() {
        guard !finished else{return};finished=true
        if let escapeMonitor{NSEvent.removeMonitor(escapeMonitor)};escapeMonitor=nil
        observations.forEach(NotificationCenter.default.removeObserver);observations.removeAll()
        probe?.changed=nil;probe?.removeFromSuperview();probe=nil
        popover.delegate=nil
        if popover.isShown{popover.performClose(nil)}
        if content.superview === controller.view{content.removeFromSuperview()}
        popover.contentViewController=nil
        onClose()
    }
    deinit {
        let popover=popover,controller=controller,content=content,probe=probe,observations=observations,monitor=escapeMonitor
        let notify=finished ? nil : onClose
        Task{@MainActor in
            if let monitor{NSEvent.removeMonitor(monitor)}
            observations.forEach(NotificationCenter.default.removeObserver)
            probe?.changed=nil;probe?.removeFromSuperview();popover.delegate=nil
            if popover.isShown{popover.performClose(nil)}
            if content.superview === controller.view{content.removeFromSuperview()}
            popover.contentViewController=nil;notify?()
        }
    }
}
