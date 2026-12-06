import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func pump(until condition:()->Bool) {
        let deadline=Date().addingTimeInterval(1)
        while !condition(),Date()<deadline {_ = RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.01))}
    }
    @MainActor final class Fixture {
        let window:NSWindow,anchor:NSButton,content=NSView(frame:.zero)
        var closed=0
        init(){
            let visible=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1280,height:800)
            let height=min(580,visible.height-80)
            window=NSWindow(contentRect:NSRect(x:visible.minX+80,y:visible.minY+40,width:500,height:height),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false;window.title="Alcove Extension Popup QA"
            anchor=NSButton(title:"Extensions",target:nil,action:nil);anchor.frame=NSRect(x:24,y:height-50,width:100,height:28)
            window.contentView!.addSubview(anchor);window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
        }
        func popup(_ size:NSSize=NSSize(width:200,height:160))->BrowserExtensionPopup? {
            BrowserExtensionPopup(anchor:anchor,content:content,preferredSize:size,onClose:{[weak self] in self?.closed+=1})
        }
        func finish(){window.close()}
    }
    @MainActor static func main(){
        _ = NSApplication.shared;NSApp.setActivationPolicy(.regular)
        do {
            let f=Fixture();defer{f.finish()};let popup=f.popup()!
            check(popup.show(),"Real NSPopover shows on its original visible anchor")
            pump{popup.isShown && f.content.window != nil}
            check(popup.isShown && f.content.superview != nil && f.content.window !== f.window,"Content is hosted in its own real popup window")
            let parent=f.content.superview
            check(popup.show() && f.content.superview === parent,"Repeated show retains one content mount")
            popup.resize(NSSize(width:250,height:180));pump{f.content.frame.size==popup.contentSize}
            check(popup.contentSize==NSSize(width:250,height:180) && f.content.frame.size==popup.contentSize,"Preferred-size change resizes owned content")
            popup.close();popup.close();pump{!popup.isShown}
            check(!popup.isShown && f.content.superview==nil && f.closed==1,"Close removes content and fires callback once")
            check(!popup.show() && f.closed==1,"Closed popup cannot reopen")
        }
        do {let f=Fixture();defer{f.finish()};let popup=f.popup(NSSize(width:0,height:CGFloat.nan))!;check(popup.contentSize==NSSize(width:360,height:420),"Invalid initial size uses bounded default");popup.resize(NSSize(width:9000,height:9000));check(popup.contentSize.width<=800 && popup.contentSize.height<=600 && popup.contentSize.width>0,"Large popup fits engine and physical screen caps");popup.resize(NSSize(width:1,height:1));check(popup.contentSize==NSSize(width:25,height:25),"Tiny popup respects native minimum");popup.close()}
        do {let f=Fixture();defer{f.finish()};f.window.contentView!.addSubview(f.content);check(f.popup()==nil && f.content.superview === f.window.contentView && f.closed==0,"Presenter refuses another parent's content without stealing it")}
        do {let f=Fixture();defer{f.finish()};let popup=f.popup()!;let foreign=NSView();foreign.addSubview(f.content);check(!popup.show() && f.content.superview === foreign && f.closed==1,"Content reparented before show is left with its new owner")}
        do {let f=Fixture();defer{f.finish()};let popup=f.popup()!;f.window.orderOut(nil);check(!popup.show() && f.closed==1 && f.content.superview==nil,"Hidden source window cannot open a popup")}
        do {let f=Fixture();defer{f.finish()};let popup=f.popup()!;f.anchor.isHidden=true;check(!popup.show() && f.closed==1,"Hidden anchor cannot open a popup")}
        do {let f=Fixture(),other=Fixture();defer{f.finish();other.finish()};let popup=f.popup()!;other.window.contentView!.addSubview(f.anchor);check(!popup.show() && f.closed==1 && f.content.superview==nil,"Moving anchor to another window cannot retarget popup")}
        do {let f=Fixture();defer{f.finish()};let popup=f.popup()!;check(popup.show(),"Anchor-loss fixture initially shown");f.anchor.removeFromSuperview();pump{!popup.isShown};check(!popup.isShown && f.content.superview==nil && f.closed==1,"Removing original anchor dismisses and unmounts popup")}
        do {let f=Fixture();let popup=f.popup()!;check(popup.show(),"Window-close fixture initially shown");f.finish();pump{!popup.isShown};check(!popup.isShown && f.content.superview==nil && f.closed==1,"Closing source window dismisses the owned popup")}
        do {let f=Fixture();defer{f.finish()};let popup=f.popup()!;check(popup.show(),"Escape fixture initially shown");pump{f.content.window != nil};if let window=f.content.window,let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53){NSApp.sendEvent(event)};pump{!popup.isShown};check(!popup.isShown && f.content.superview==nil && f.closed==1,"Escape in the actual popup window dismisses once")}
        do {let f=Fixture();defer{f.finish()};var popup=f.popup();check(popup?.show()==true,"Deinit fixture initially shown");weak var weakPopup=popup;popup=nil;pump{weakPopup==nil && f.content.superview==nil};check(weakPopup==nil && f.content.superview==nil && f.closed==1,"Presenter deinit releases its hosted content and callbacks");weakPopup=nil}
        print("Extension popup presenter: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
