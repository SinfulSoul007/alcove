import AppKit
import BrowserCore

/// The real mount registry and request coordinator run here. Only engine page,
/// catalog and action transport use the existing external-boundary fixtures.
@MainActor func runNativeExtensionMountReceiptChecks(check:(Bool,String)->Void) throws {
    let labels=[
        "Cached callback mount stays live across ordinary layout and dispatches once",
        "Unmounting and remounting the same page before delivery revokes its queued action",
        "A replacement representable owner cannot revive an original queued shortcut",
        "Moving the original page host out and back revokes its queued shortcut",
        "Hiding and revealing the original page host revokes its queued shortcut",
        "A page first mounted after receipt cannot gain the earlier shortcut's authority",
        "An unrelated window's remount preserves the original physical page capability",
        "A foreign presentation identity cannot authorize a native shortcut",
        "A matching presentation in the wrong window cannot authorize a native shortcut"
    ]
    for scenario in labels.indices {
        let f=RequestFixture(),a=f.addWindow();defer{f.cleanup()}
        let store=f.stores[a],window=f.windows[a],root=window.contentView!,owner=UUID(),replacementOwner=UUID()
        let source=SourceFixture(tabID:store.selectedID!,profileID:BrowserProfile.defaultID)
        source.presentationWindow=window;try store.attachPageSource(source,ownerID:source.ownerID)
        let presentation=store.pagePresentation(forTabID:store.selectedID!)!
        let host=NativePageHost(frame:NSRect(x:0,y:0,width:600,height:380));root.addSubview(host)
        defer{host.unbind(ownerID:owner);host.unbind(ownerID:replacementOwner)}
        if scenario != 5{_ = host.bind(presentation,ownerID:owner)}
        var otherWindow:NSWindow?,otherHost:NativePageHost?,otherPresentation:BrowserPagePresentation?
        let otherOwner=UUID()
        if scenario==6 || scenario==8 {
            let b=f.addWindow();otherWindow=f.windows[b]
            if scenario==6 {
                let otherStore=f.stores[b],otherSource=SourceFixture(tabID:f.stores[b].selectedID!,profileID:BrowserProfile.defaultID)
                otherSource.presentationWindow=f.windows[b];try otherStore.attachPageSource(otherSource,ownerID:otherSource.ownerID)
                otherPresentation=otherStore.pagePresentation(forTabID:otherStore.selectedID!)!
                let other=NativePageHost(frame:host.frame);f.windows[b].contentView!.addSubview(other)
                _ = other.bind(otherPresentation!,ownerID:otherOwner);otherHost=other
            }
        }
        window.makeKeyAndOrderFront(nil)
        let marker=NSObject(),identity=scenario==7 ? BrowserPagePresentationIdentity(source:ObjectIdentifier(marker),attachment:presentation.identity.attachment,binding:presentation.binding):presentation.identity
        let captureWindow=scenario==8 ? otherWindow!:window
        let key=ObjectIdentifier(store),locate=f.shortcutSources[key]!.locate,queries=source.presentationQueries
        var accepted=false
        f.delivering=true
        EngineNativeEvents.perform {
            if let mount=NativePageHost.cachedPermissionLease(identity:identity,window:captureWindow) {
                f.shortcutSources[key]=BrowserNativeExtensionSource(window:window,anchor:f.shortcutAnchors[a],store:store,locate:locate,cacheCurrent:{[weak f] in f?.valid==true && mount.isCurrent()})
            } else {f.shortcutSources.removeValue(forKey:key)}
            accepted=f.shortcut(a)
        }
        f.delivering=false
        let cachedReceipt=f.nativeChecks==0 && source.presentationQueries==queries
        switch scenario {
        case 0:host.layout()
        case 1:host.unbind(ownerID:owner);_ = host.bind(presentation,ownerID:owner)
        case 2:_ = host.bind(presentation,ownerID:replacementOwner)
        case 3:host.removeFromSuperview();root.addSubview(host)
        case 4:host.isHidden=true;host.isHidden=false
        case 5:_ = host.bind(presentation,ownerID:owner)
        case 6:otherHost!.unbind(ownerID:otherOwner);_ = otherHost!.bind(otherPresentation!,ownerID:otherOwner)
        default:break
        }
        f.flush();if !f.waits.isEmpty{f.reply()};f.flush()
        let expectedAccept=scenario != 5 && scenario != 7 && scenario != 8
        let expectedActions=scenario==0 || scenario==6 ? 1:0
        check(cachedReceipt && accepted==expectedAccept && f.executes==expectedActions && (expectedActions==1 ? f.shows==1:f.waits.isEmpty),labels[scenario])
        otherHost?.unbind(ownerID:otherOwner)
    }
}
