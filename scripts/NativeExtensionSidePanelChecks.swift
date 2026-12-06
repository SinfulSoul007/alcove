import AppKit
import SwiftUI
import BrowserCore

@MainActor private final class SidePanelFixtureView:NSView {
    override var acceptsFirstResponder:Bool{true}
}
@MainActor private final class SidePanelWeakToolbar {weak var button:NSButton?;init(_ button:NSButton?){self.button=button}}
@MainActor private final class SidePanelActivePage {let url:String?;init(_ url:String?){self.url=url}}
private struct SidePanelFixturePane:NSViewRepresentable {
    let view:NSView
    func makeNSView(context:Context)->NSView{view}
    func updateNSView(_ view:NSView,context:Context){}
}
/// Actual pane/model/AppKit mounting and accessibility actions. Only the SDK
/// extension view creation boundary is controlled; no vendor engine is run.
@main struct NativeExtensionSidePanelChecks {
    @MainActor static func main() async {
        guard CaptureRuntime.qualified() else{fputs("Refusing native checks outside the qualified disposable runner\n",stderr);exit(78)}
        NSApplication.shared.setActivationPolicy(.prohibited)
        var count=0,failures=0
        func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print((value ? "PASS: ":"FAIL: ")+name)}
        func settle() async{for _ in 0..<12{try? await Task.sleep(for:.milliseconds(10))}}
        func descendants(_ view:NSView)->[NSView]{[view]+view.subviews.flatMap(descendants)}
        let model=BrowserNativeExtensionSidePanelModel(),website=SidePanelFixtureView(),extensionView=SidePanelFixtureView()
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:700),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let originalDelegate=window.delegate
        let hosting=NSHostingView(rootView:BrowserNativeExtensionSidePanelLayout(model:model){SidePanelFixturePane(view:website)})
        window.contentView=hosting;window.orderFront(nil)
        defer{model.close();window.close()}
        await settle();hosting.layoutSubtreeIfNeeded()
        let originalWidth=website.frame.width
        var closes=0,retirements=0
        let resource=BrowserNativeExtensionSidePanelResource(view:extensionView,retire:{retirements+=1})
        check(model.present(resource,title:"Research",close:{closes+=1;model.remove(resource);resource.retire()}),"The actual model accepts an unattached owned extension view")
        await settle();hosting.layoutSubtreeIfNeeded()
        check(extensionView.window === window && website.window === window,"Website and extension remain in the same actual browser window")
        check(website.frame.width<originalWidth-200 && extensionView.frame.width>=240,"Opening the panel reduces the actual website viewport")
        check(window.delegate === originalDelegate,"Inline presentation preserves the native window delegate")
        let hosts=descendants(hosting).compactMap{$0 as? BrowserNativeExtensionSidePanelContentHost}
        check(hosts.count==1 && extensionView.superview === hosts.first,"New extension view mounts only in its owned inline host")
        let handles=descendants(hosting).compactMap{$0 as? BrowserNativeExtensionSidePanelResizeView}
        let before=website.frame.width
        check(handles.count==1 && handles[0].accessibilityPerformIncrement(),"The actual resize divider exposes accessible width adjustment")
        await settle();hosting.layoutSubtreeIfNeeded()
        check(website.frame.width<before-15,"Resizing the right pane changes the actual website viewport")
        model.setWidth(900);await settle();hosting.layoutSubtreeIfNeeded()
        check(website.frame.width>=319 && extensionView.frame.width<=600,"Large pane requests preserve the website and panel limits")
        window.makeFirstResponder(website)
        let escape=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        check(hosts.first?.performKeyEquivalent(with:escape)==false && model.resource === resource,"Escape in the website does not steal focus or close its sibling")
        window.makeFirstResponder(extensionView)
        check(hosts.first?.performKeyEquivalent(with:escape)==true,"Escape in the extension content closes the actual pane")
        await settle();hosting.layoutSubtreeIfNeeded()
        check(closes==1 && retirements==1 && model.resource==nil && extensionView.superview==nil,"Keyboard close detaches and retires its exact extension resource once")
        check(website.frame.width>originalWidth-2,"Closing restores the original website viewport")
        let successor=BrowserNativeExtensionSidePanelResource(view:SidePanelFixtureView(),retire:{})
        _=model.present(successor,title:"Next",close:{model.remove(successor)})
        model.remove(resource)
        check(model.resource === successor,"Late cleanup of an old panel cannot remove its successor")
        model.close();await settle()
        let foreign=BrowserNativeExtensionSidePanelResource(view:website,retire:{})
        check(!model.present(foreign,title:"Wrong",close:{}),"Panel presentation cannot steal the mounted website view")
        do {
            let id=String(repeating:"a",count:32),url="chrome-extension://"+String(repeating:"a",count:32)+"/panel.html"
            let stableRootAnchor=NSView(frame:NSRect(x:980,y:680,width:1,height:1))
            hosting.addSubview(stableRootAnchor)
            var toolbar:NSButton?=NSButton(title:"Extensions",target:nil,action:nil)
            toolbar!.frame=NSRect(x:12,y:650,width:100,height:24);hosting.addSubview(toolbar!)
            let originalToolbar=SidePanelWeakToolbar(toolbar)
            let originalToolbarID=ObjectIdentifier(toolbar!)
            var activePage=SidePanelActivePage(url),displayedURL=url,renewals=0
            let resolver=EngineExtensionSidePanelSourceResolver<NSWindow,NSView,SidePanelActivePage>(rootAnchor:{owner in
                stableRootAnchor.window === owner ? stableRootAnchor:nil
            },locate:{owner,anchor in
                anchor === stableRootAnchor && anchor.window === owner ? activePage:nil
            })
            func showNewResource(){
                let next=BrowserNativeExtensionSidePanelResource(view:SidePanelFixtureView(),retire:{})
                _=model.present(next,title:"Responsive toolbar",close:{model.remove(next);next.retire()})
            }
            func refresh()->Bool {
                guard let page=resolver.resolve(owner:window) else{return false}
                switch EngineExtensionSidePanelRefresh.decide(currentURL:displayedURL,effectiveURL:page.url,extensionID:id){
                case .keep:break
                case .replace(let url):
                    if let old=model.resource{model.remove(old);old.retire()}
                    displayedURL=url;renewals+=1;showNewResource()
                case .close:model.close()
                }
                return true
            }
            showNewResource();let originalResource=model.resource
            toolbar?.removeFromSuperview();toolbar=nil
            let replacementToolbar=NSButton(title:"Extensions",target:nil,action:nil);hosting.addSubview(replacementToolbar)
            func identity(_ value:AnyObject?)->String{value.map{String(describing:ObjectIdentifier($0))} ?? "nil"}
            func diagnoseToolbar(_ phase:String){
                let weakGone=originalToolbar.button==nil
                let resolved=resolver.resolve(owner:window)
                let details:[String:Any]=[
                    "phase":phase,"originalID":String(describing:originalToolbarID),
                    "originalWeakGone":weakGone,"originalCurrentID":identity(originalToolbar.button),
                    "originalSuperviewID":identity(originalToolbar.button?.superview),
                    "originalWindowID":identity(originalToolbar.button?.window),
                    "originalIsFirstResponder":originalToolbar.button.map{window.firstResponder === $0} ?? false,
                    "rootAnchorID":identity(stableRootAnchor),"rootParentID":identity(stableRootAnchor.superview),
                    "rootWindowID":identity(stableRootAnchor.window),"expectedWindowID":identity(window),
                    "replacementID":identity(replacementToolbar),"replacementWindowID":identity(replacementToolbar.window),
                    "rootResolverMatchesActivePage":resolved === activePage,
                    "resolvedPageID":identity(resolved),"activePageID":identity(activePage)]
                let json=try! JSONSerialization.data(withJSONObject:details,options:.sortedKeys)
                print("SIDE_PANEL_TOOLBAR_DIAGNOSTIC "+String(data:json,encoding:.utf8)!)
            }
            diagnoseToolbar("immediately-after-replacement")
            // Detachment is synchronous; allow Cocoa's deferred references to
            // drain before asserting destruction of the removed NSButton.
            await settle()
            diagnoseToolbar("after-actor-yield")
            check(originalToolbar.button==nil && resolver.resolve(owner:window) === activePage,"Actual toolbar replacement leaves the stable window-root source available")
            activePage=SidePanelActivePage(url)
            check(refresh() && model.resource === originalResource && renewals==0,"New active tab with the same URL keeps its actual panel after toolbar replacement")
            activePage=SidePanelActivePage("chrome-extension://"+id+"/different.html")
            check(refresh() && model.resource != nil && model.resource !== originalResource && renewals==1,"New active tab with different options renews its actual panel after toolbar replacement")
            activePage=SidePanelActivePage(nil)
            check(refresh() && model.resource==nil,"New active tab disabling its panel closes the actual model after toolbar replacement")
            stableRootAnchor.removeFromSuperview();replacementToolbar.removeFromSuperview()
        }
        do {
            let f=RequestFixture();defer{f.cleanup()}
            let index=f.addWindow();f.outcome="sidePanel";f.open(index);f.flush();f.reply();f.flush()
            f.menus.first?.performActionForItem(at:0);f.flush()
            check(f.sidePanels.count==1 && f.sidePanels[0].0=="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" && f.sidePanels[0].1==nil && f.creates==0 && f.shows==0,"Actual native toolbar action routes the exact extension to the inline panel boundary")
        }
        do {
            let f=RequestFixture();defer{f.cleanup()}
            let index=f.addWindow();f.outcome="sidePanel";f.open(index);f.flush();f.reply();f.flush()
            f.stores[index].select(f.otherTabs[index]);f.menus.first?.performActionForItem(at:0);f.flush()
            check(f.sidePanels.isEmpty && f.executes==0,"A stale actual extension menu cannot open a panel on a newly selected tab")
        }
        do {
            let f=RequestFixture();defer{f.cleanup()}
            let index=f.addWindow();f.outcome="sidePanel";f.open(index);f.flush();f.reply();f.flush()
            let detachedOriginal=f.anchors[index]
            detachedOriginal.removeFromSuperview()
            let replacement=NSButton(title:"Extensions",target:nil,action:nil)
            f.windows[index].contentView!.addSubview(replacement)
            f.menus.first?.performActionForItem(at:0);f.flush()
            check(detachedOriginal.window==nil && replacement.window === f.windows[index] && f.sidePanels.isEmpty && f.executes==0,"Detached original toolbar anchor cannot authorize an actual side panel after replacement")
        }
        print("\(count) native side panel checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
