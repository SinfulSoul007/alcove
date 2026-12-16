import AppKit
import BrowserCore

@MainActor private func consentAwait(_ predicate:() -> Bool) async throws -> Bool {
    for _ in 0..<150 {if predicate(){return true};try await Task.sleep(for:.milliseconds(10))};return predicate()
}
@MainActor func runBrowserExtensionConsentChecks(check:(Bool,String)->Void) async throws {
    let payload:[String:Any] = ["requestId":"install1","id":String(repeating:"b",count:32),"name":"Example Extension","version":"1.2.3","type":"install","permissions":["Read and change your data\non all websites","Read browsing history","Read browsing history"]]
    let request=EngineExtensionConsentRequest(dictionary:payload)!
    let alert=BrowserExtensionConsentPrompt.makeAlert(request,profileName:"Work")
    check(alert.buttons.map(\.title) == ["Cancel","Add Extension"],"Native extension installation requires an explicit Add action with Cancel available")
    check(alert.buttons.first?.keyEquivalent == "\u{1b}" && alert.buttons.last?.keyEquivalent != "\r","Escape cancels and Return cannot silently add an extension")
    let details=(alert.accessoryView as? NSScrollView)?.documentView as? NSTextView
    check(details?.string.contains(request.name) == true && details?.string.contains(request.extensionID) == true && details?.string.contains(request.version) == true,"The review shows exact extension name, id and version without a publisher trust claim")
    check(details?.string.contains(request.warnings[0]) == true && details?.string.components(separatedBy:"Read browsing history").count == 3,"The native review preserves complete multiline and duplicate warning entries")
    check(details?.string.contains("Profile: \u{2068}Work\u{2069}") == true,"Profile-wide consent explicitly names the exact normal target profile")
    check(details?.isEditable == false && details?.isSelectable == true && (alert.accessoryView as? NSScrollView)?.hasVerticalScroller == true,"All permission warnings remain inspectable in a selectable scroll area")
    let labels:[EngineExtensionConsentKind:String] = [.install:"Add Extension",.reEnable:"Enable Extension",.permissions:"Allow Access",.remote:"Add Extension",.repair:"Repair Extension"]
    for kind in EngineExtensionConsentKind.allCases {
        var typed=payload;typed["type"]=kind.rawValue
        let value=BrowserExtensionConsentPrompt.makeAlert(EngineExtensionConsentRequest(dictionary:typed)!,profileName:"Work")
        check(value.buttons.last?.title == labels[kind],"The native action matches actual consent mode \(kind.rawValue)")
    }
    var none=payload;none["permissions"]=[]
    let noWarnings=BrowserExtensionConsentPrompt.makeAlert(EngineExtensionConsentRequest(dictionary:none)!,profileName:"Work")
    let noDetails=(noWarnings.accessoryView as? NSScrollView)?.documentView as? NSTextView
    check(noDetails?.string.contains("No permission warnings") == true && noDetails?.string.contains("no access") == false,"Warning-free review does not invent a claim that the extension has no access")
    let window=NSWindow(contentRect:NSRect(x:180,y:140,width:580,height:380),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.title="Alcove Extension Consent QA";window.orderFront(nil)
    defer{window.close()}
    var valid=true,answers:[EngineExtensionConsentChoice]=[]
    let target=EnginePermissionTarget(surface:window,isPrivate:false,profileName:"Work",isCurrent:{valid},canPresent:{window.attachedSheet == nil},observe:{callback in
        let token=NotificationCenter.default.addObserver(forName:NSWindow.didEndSheetNotification,object:window,queue:.main){_ in MainActor.assumeIsolated{callback()}}
        return {NotificationCenter.default.removeObserver(token)}
    })
    let cancel=BrowserExtensionConsentPrompt.live.present(request,target){answers.append($0)}
    check(try await consentAwait{window.attachedSheet != nil} && cancel != nil,"The production extension consent presenter opens a real native sheet")
    cancel?()
    check(try await consentAwait{answers.count == 1 && window.attachedSheet == nil} && answers == [.cancel],"Cancelling the owned native sheet returns Cancel and leaves no sheet behind")
    let privateTarget=EnginePermissionTarget(surface:window,isPrivate:true,isCurrent:{true},observe:{_ in {}})
    check(BrowserExtensionConsentPrompt.live.present(request,privateTarget){_ in} == nil,"A retained presenter cannot show private-profile installation UI")
    let unnamed=EnginePermissionTarget(surface:window,isPrivate:false,isCurrent:{true},observe:{_ in {}})
    check(BrowserExtensionConsentPrompt.live.present(request,unnamed){_ in} == nil,"An unnamed profile target cannot render an ambiguous persistent extension approval")
    valid=false
    check(BrowserExtensionConsentPrompt.live.present(request,target){_ in} == nil,"A revoked exact page cannot present installation consent")
    valid=true
    var validationReads=0
    let deliveryTarget=EnginePermissionTarget(surface:window,isPrivate:false,isCurrent:{validationReads += 1;return true},observe:{_ in {}})
    EngineNativeEvents.perform {
        check(BrowserExtensionConsentPrompt.live.present(request,deliveryTarget){_ in} == nil && validationReads == 0,"Native callback delivery performs no synchronous consent target/window query")
    }
    var permissionReplies:[EnginePermissionChoice]=[],installReplies:[Bool]=[]
    let permissions=EnginePermissionRequests<NSWindow>(isReady:{true},isAlive:{true},schedule:EngineNativeEvents.scheduleAfterDelivery,present:BrowserPermissionPrompt.live.present,resolve:{_,choice,_ in permissionReplies.append(choice)})
    let installs=EngineExtensionConsentRequests<NSWindow>(isReady:{true},isAlive:{true},schedule:EngineNativeEvents.scheduleAfterDelivery,present:BrowserExtensionConsentPrompt.live.present,resolve:{_,accepted in installReplies.append(accepted)})
    defer{permissions.stop();installs.stop()}
    permissions.receive(["id":"site1","origin":"https://site.test/","permissions":["camera"]]){target}
    check(try await consentAwait{window.attachedSheet != nil},"A real website-permission sheet can occupy the shared native window")
    let original=window.attachedSheet
    installs.receive(payload){target}
    try await Task.sleep(for:.milliseconds(30))
    check(window.attachedSheet === original && installs.pendingCount == 1 && installReplies.isEmpty,"An install waits behind the actual website-permission sheet without replacing or answering it")
    permissions.dismiss("site1")
    check(try await consentAwait{window.attachedSheet != nil && window.attachedSheet !== original},"Ending the website sheet resumes the original extension install review")
    check(permissionReplies.isEmpty,"Engine dismissal of the website sheet produces no redundant website answer")
    if let sheet=window.attachedSheet {window.endSheet(sheet,returnCode:.alertSecondButtonReturn)}
    check(try await consentAwait{installReplies == [true] && window.attachedSheet == nil},"An explicit native Add result reaches the install broker as accepted=true once")
    check(installs.pendingCount == 0,"The accepted real install sheet releases its queue slot")
}
