import AppKit
import BrowserCore
import CryptoKit

@MainActor func runBrowserPermissionChecks(root:URL,key:SymmetricKey,check:(Bool,String)->Void) async throws {
    let request = EnginePermissionRequest(dictionary:["id":"p1","origin":"https://requesting-frame.example:8443/","permissions":["camera","microphone","clipboard"]])!
    let normal = BrowserPermissionPrompt.makeAlert(request,isPrivate:false)
    check(normal.buttons.map(\.title) == ["Not Now","Allow for This Site","Block for This Site"],"Normal permission buttons explicitly distinguish saved site decisions and dismissal")
    check(normal.buttons.first?.keyEquivalent == "\u{1b}","Escape dismisses a permission without granting access")
    let details = (normal.accessoryView as? NSScrollView)?.documentView as? NSTextView
    check(details?.string.contains(request.origin) == true && details?.string.contains("camera") == true && details?.string.contains("microphone") == true && details?.string.contains("clipboard") == true,"The real sheet displays the exact requesting-frame origin and every requested capability")
    check(details?.isEditable == false && details?.isSelectable == true,"Permission details can be inspected and copied without becoming editable")
    let restored = EnginePermissionRequest(dictionary:["id":"r1","origin":"https://site.test/","permissions":["fileSystem"]])!
    let restoreAlert = BrowserPermissionPrompt.makeAlert(restored,isPrivate:false)
    check(!restoreAlert.informativeText.contains("are saved") && !restoreAlert.buttons.map(\.title).contains("Allow for This Site"),"File restoration never promises a persistent grant when the pinned engine grants once")
    let privateAlert = BrowserPermissionPrompt.makeAlert(request,isPrivate:true)
    check(privateAlert.buttons.map(\.title) == ["Not Now","Allow","Block"] && privateAlert.informativeText.contains("private"),"Private copy makes no saved normal-site decision or universal one-time promise")
    let window = NSWindow(contentRect:NSRect(x:120,y:120,width:520,height:340),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false; window.title="Alcove Permission QA"; window.orderFront(nil)
    defer { window.close() }
    var valid=true, answers:[EnginePermissionChoice]=[]
    let target = EnginePermissionTarget(surface:window,isPrivate:false,isCurrent:{valid},observe:{ _ in {} })
    let firstCancel = BrowserPermissionPrompt.live.present(request,target) { answers.append($0) }
    for _ in 0..<30 where window.attachedSheet == nil { try await Task.sleep(for:.milliseconds(10)) }
    check(firstCancel != nil && window.attachedSheet != nil,"The production permission presenter opens an actual native sheet on the owning window")
    firstCancel?()
    for _ in 0..<30 where answers.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
    check(answers == [.dismiss] && window.attachedSheet == nil,"Cancelling the actual sheet completes as dismissal and leaves no orphaned sheet")
    let unrelated = NSAlert(); unrelated.messageText="Unrelated chooser"; unrelated.addButton(withTitle:"Close")
    unrelated.beginSheetModal(for:window) { _ in }
    let refused = BrowserPermissionPrompt.live.present(request,target) { answers.append($0) }
    check(refused == nil && unrelated.window.sheetParent === window,"Permission presentation refuses an unrelated sheet without ending it")
    window.endSheet(unrelated.window,returnCode:.cancel)
    for _ in 0..<30 where window.attachedSheet != nil { try await Task.sleep(for:.milliseconds(10)) }
    valid=false
    check(BrowserPermissionPrompt.live.present(request,target) { answers.append($0) } == nil,"A revoked target cannot present even through a retained prompt action")
    let store = BrowserStore(pageEngine:.chromium,dataRoot:root,keyProvider:{_ in key})
    defer { store.shutdown() }
    let tab=store.selectedID!, source=SourceFixture(tabID:tab,profileID:store.activeProfileID)
    source.presentationWindow=window
    let pageHost=NativePageHost(frame:NSRect(x:0,y:0,width:440,height:280)), mountOwner=UUID()
    window.contentView?.addSubview(pageHost)
    try store.attachPageSource(source,ownerID:source.ownerID)
    let attachment=store.pageSourceAttachmentID!, binding=source.binding
    store.nativeProfileBindingReady=true
    check(pageHost.bind(store.pagePresentation(forTabID:tab)!,ownerID:mountOwner),"Permission model fixture mounts its exact source page in the owning native host")
    func authorized() -> Bool { store.authorizesNativePermission(source:source,attachmentID:attachment,binding:binding) }
    check(authorized(),"An exact visible native pane can authorize its bound permission target")
    pageHost.isHidden=true
    check(!authorized(),"A selected pane with a hidden actual native host cannot prompt or grant access")
    pageHost.isHidden=false
    source.page.view.removeFromSuperview()
    check(!authorized(),"A detached native document cannot prompt merely because its tab remains selected")
    _=pageHost.bind(store.pagePresentation(forTabID:tab)!,ownerID:mountOwner)
    pageHost.frame.origin.x=10000
    check(!authorized(),"An offscreen native pane cannot authorize access in a visible outer window")
    pageHost.frame.origin.x=0

    store.nativeProfileBindingReady=false; check(!authorized(),"An account still binding cannot authorize permissions"); store.nativeProfileBindingReady=true
    store.savingEnabled=false; check(!authorized(),"Unavailable normal metadata revokes permissions before any engine answer"); store.savingEnabled=true
    store.nativeProfileAuthorityValid=false; check(!authorized(),"Native authority loss revokes permission access immediately"); store.nativeProfileAuthorityValid=true
    check(!store.authorizesNativePermission(source:source,attachmentID:UUID(),binding:binding),"A replaced source attachment cannot reuse a permission ticket")
    source.binding=StoredPageBinding(tabID:binding.tabID,context:binding.context)
    check(!authorized(),"A new saved binding generation revokes its old permission ticket"); source.binding=binding
    source.onIsCurrent={store.detachPageSource()}
    check(!authorized(),"Reentrant source detachment during permission validation cannot authorize a grant")
    let before=source.callbacks.count
    try store.attachPageSource(source,ownerID:source.ownerID)
    let latest=store.pageSourceAttachmentID!
    EngineNativeEvents.perform {
        let token=store.pageSourceAttachmentID
        check(!store.authorizesNativePermission(source:source,attachmentID:latest,binding:binding) && token == store.pageSourceAttachmentID,"Native callback delivery refuses permission validation without changing its attachment")
    }
    check(source.callbacks.count == before+1,"The permission validation helper allocates no additional source observers")
    store.shutdown()
    check(!store.authorizesNativePermission(source:source,attachmentID:latest,binding:binding),"Shut down stores cannot authorize a retained permission target")
    try runPermissionReviewModelChecks(root:root.appendingPathComponent("review"),key:key,check:check)
}

@MainActor func runPermissionReviewModelChecks(root:URL,key:SymmetricKey,check:(Bool,String)->Void) throws {
    let window=NSWindow(contentRect:NSRect(x:120,y:120,width:520,height:340),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false; window.orderFront(nil)
    defer {window.close()}
    func mount(_ store:BrowserStore,_ source:SourceFixture) throws -> NativePageHost {
        source.presentationWindow=window
        let host=NativePageHost(frame:NSRect(x:0,y:0,width:440,height:280));window.contentView?.addSubview(host)
        try store.attachPageSource(source,ownerID:source.ownerID);store.nativeProfileBindingReady=true
        _=host.bind(store.pagePresentation(forTabID:source.binding.tabID)!,ownerID:UUID());return host
    }
    do {
        let store=BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("lease"),keyProvider:{_ in key})
        defer{store.shutdown()}
        let source=SourceFixture(tabID:store.selectedID!,profileID:store.activeProfileID), host=try mount(store,source)
        defer {host.removeFromSuperview()}
        let attachment=store.pageSourceAttachmentID!
        check(store.authorizesNativePermission(source:source,attachmentID:attachment,binding:source.binding),"The lease regression starts with actual mounted page authority")
        store.metadataOwnership?.release()
        check(!store.authorizesNativePermission(source:source,attachmentID:attachment,binding:source.binding),"A released metadata lease revokes Allow even while cached flags and lease property stay unchanged")
    }
    do {
        let writer=BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("writer"),keyProvider:{_ in key})
        let group=try BrowserWindowGroup(root:writer)
        _=try group.openPrimary(copying:nil,claimSelection:false)
        let child=try group.openPrimary(copying:writer,claimSelection:false)
        defer {child.windowGroup=group;group.closePrimary(child);group.closePrimary(writer);writer.shutdown()}
        let tab=child.selectedID!; _=group.claimPresentation(tabID:tab,in:child)
        let source=SourceFixture(tabID:tab,profileID:child.activeProfileID), host=try mount(child,source)
        defer{host.removeFromSuperview()}
        child.vault=writer.vault;child.metadataOwnership=try MetadataOwnership.acquire(for:child.sessionURL)
        let attachment=child.pageSourceAttachmentID!
        check(child.authorizesNativePermission(source:source,attachmentID:attachment,binding:source.binding),"The replacement-writer regression begins with valid shared model authority")
        source.onIsCurrent={child.windowGroup=nil}
        check(!child.authorizesNativePermission(source:source,attachmentID:attachment,binding:source.binding),"A valid replacement writer during the final native query cannot authorize the original permission ticket")
    }
}
