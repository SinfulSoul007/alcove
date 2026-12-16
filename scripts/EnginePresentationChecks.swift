import Foundation
import BrowserCore

@main struct EnginePresentationChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value:Bool,_ name:String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        let root = URL(fileURLWithPath:"/tmp/alcove-presentation/Chromium",isDirectory:true)
        let app = try Application(root:root), provider = WindowProfiles(root), storage = UUID(), profileID = UUID()
        try app.setRegisteredStorage([storage]); try app.begin(role:.browser)
        _ = try app.engineDidStart { authority in
            provider.authority = authority
            return try EngineProfilePool(provider:provider,authority:authority,root:root)
        }
        var changes = 0
        let observation = app.observe { changes += 1 }
        let key = EngineProfileKey(storageID:storage,isPrivate:false), privateKey = EngineProfileKey(storageID:storage,isPrivate:true)
        let surface = WindowSurface(), otherSurface = WindowSurface(), privateSurface = WindowSurface()
        let owner = try await app.createWindow(binding:EngineWindowBinding(profileID:profileID,key:key)) { surface }
        let other = try await app.createWindow(binding:EngineWindowBinding(profileID:profileID,key:key)) { otherSurface }
        let privateOwner = try await app.createWindow(binding:EngineWindowBinding(profileID:profileID,key:privateKey)) { privateSurface }
        let page = owner.createBlank(profileID:profileID,foreground:true)!, privatePage = privateOwner.createBlank(profileID:profileID,foreground:true)!
        let context = owner.context(for:page)!, privateContext = privateOwner.context(for:privatePage)!
        let table = EngineStoredPages(application:app,isPrivate:false), privateTable = EngineStoredPages(application:app,isPrivate:true), tabID = UUID()
        let ticket = try table.bind(tabID:tabID,page:page,in:owner)
        let privateTicket = try privateTable.bind(tabID:tabID,page:privatePage,in:privateOwner)
        check(changes >= 3,"Application observers see new native window ownership")
        let beforeClose = changes
        check(owner.presentationContext(for:page) == context && owner.isPageContextPresentable(context),"Open page presentation uses its exact existing command context")
        check(table.resolvePresentation(tabID:tabID)?.page === page && table.presentationBinding(for:tabID) == ticket,
              "Stored presentation resolves the actual existing physical page and generation")
        check(owner.isPageContextAvailable(context),"Open presentation does not revoke existing command authority")
        _ = owner.requestClose()
        check(changes > beforeClose,"Native close-state changes invalidate presentation observers")
        check(owner.phase == .closing && owner.presentationContext(for:page) == context,"A pending native close retains the page for display")
        check(!owner.isPageContextAvailable(context),"A closing window cannot grant navigation command authority")
        check(owner.createBlank(profileID:profileID,foreground:false) == nil && !owner.select(page),"A closing presentation cannot create or select native pages")
        check(owner.context(for:page) == context && table.presentationBinding(for:tabID) == ticket,
              "Closing preserves the owned lease and original stored generation")
        surface.eventHandler?(.closeCancelled)
        check(owner.isPageContextAvailable(context) && table.presentationBinding(for:tabID) == ticket,"Cancelled close restores commands without replacing presentation")
        _ = app.requestQuit()
        let duringQuit = changes
        check(duringQuit > beforeClose,"Quit readiness changes notify presentation observers")
        check(!app.engineIsReady && app.engineIsAlive && owner.context(for:page) == nil,"Pending quit still blocks the existing command lease")
        check(owner.presentationContext(for:page) == context && owner.isPageContextPresentable(context),"Pending quit preserves display of an already-owned normal page")
        check(privateOwner.presentationContext(for:privatePage) == privateContext && privateTable.presentationBinding(for:tabID) == privateTicket,
              "Pending quit preserves private display without sharing regular bindings")
        check(table.binding(for:tabID) == nil && table.presentationBinding(for:tabID) == ticket,
              "A presentation binding does not restore saved-page command resolution")
        check(owner.createBlank(profileID:profileID,foreground:false) == nil && !owner.select(page),"Quit-time presentation cannot create or activate a page")
        do { _ = try await app.createWindow(binding:EngineWindowBinding(profileID:profileID,key:key)) { WindowSurface() }; check(false,"Quit-time presentation cannot acquire a new window/profile") }
        catch { check(true,"Quit-time presentation cannot acquire a new window/profile") }
        try app.setStorageSuspended(storage,true)
        check(changes > duringQuit,"Storage scope changes notify presentation observers")
        check(owner.presentationContext(for:page) == nil && table.presentationBinding(for:tabID) == nil && privateTable.presentationBinding(for:tabID) == nil,
              "Suspended storage revokes regular and private presentation even during quit")
        try app.setStorageSuspended(storage,false)
        check(table.presentationBinding(for:tabID) == ticket && !owner.isPageContextAvailable(context),"Resuming storage restores display without authorizing quit-time commands")
        try app.setRegisteredStorage([])
        check(owner.presentationContext(for:page) == nil && privateOwner.presentationContext(for:privatePage) == nil,"Unregistered storage cannot remain visible through a presentation lease")
        try app.setRegisteredStorage([storage])
        let nativeProfile = page.enginePageProfile!
        nativeProfile.engineProfileState.isPrivate = true
        check(owner.presentationContext(for:page) == nil,"A changed native private descriptor cannot impersonate the registered profile")
        nativeProfile.engineProfileState.isPrivate = false
        check(owner.presentationContext(for:page) == context,"An unchanged valid normal page can be displayed after scope restoration")
        let releases = provider.released.count
        privateSurface.confirmClose()
        check(privateOwner.presentationContext(for:privatePage) == nil && privateTable.presentationBinding(for:tabID) == nil,"Confirmed private close ends presentation immediately")
        check(provider.released.count == releases,"Presentation does not release private data while engine command readiness is paused")
        _ = app.quitCancelled()
        check(owner.isPageContextAvailable(context) && table.presentationBinding(for:tabID) == ticket,"Cancelled quit restores normal commands and the same presentation generation")
        check(provider.released.count == releases+1 && privateTable.presentationBinding(for:tabID) == nil,"Retired private ownership is reconciled without reviving its presentation")
        let wrong = PageContext(ownerID:other.pageBackendOwnerID,profileID:profileID,pageID:context.pageID,isPrivate:false)
        check(!owner.isPageContextPresentable(wrong) && other.presentationContext(for:page) == nil,"Another owner cannot present a native page merely by its identity")
        var query = 0
        surface.onPagesRead = {
            query += 1
            if query == 2 {
                surface.onPagesRead = nil
                try! app.setStorageSuspended(storage,true); try! app.setStorageSuspended(storage,false)
            }
        }
        check(table.presentationBinding(for:tabID) == nil,"A transient storage revision during native presentation lookup rejects the stale result")
        check(table.presentationBinding(for:tabID) == ticket,"A fresh lookup after the revision sees the current original generation")
        surface.onPagesRead = { surface.onPagesRead = nil; surface.eventHandler?(.closeRequested) }
        check(!owner.isPageContextAvailable(context),"A close request inside the final native query cannot grant command authority")
        surface.eventHandler?(.closeCancelled)
        surface.onPagesRead = { surface.onPagesRead = nil; _ = app.requestQuit(); _ = app.quitCancelled() }
        check(!owner.isPageContextAvailable(context),"A transient quit inside the final native query invalidates command authority")
        surface.remove(page)
        check(owner.presentationContext(for:page) == nil && table.presentationBinding(for:tabID) == nil,"Native removal revokes both direct and saved presentation")
        otherSurface.nativePages.append(page); otherSurface.activeProfile = nativeProfile; otherSurface.eventHandler?(.inserted(page,opener:nil))
        let moved = try table.bind(tabID:tabID,page:page,in:other)
        check(moved.id != ticket.id && table.resolvePresentation(tabID:tabID)?.owner === other && !owner.isPageContextPresentable(context),
              "A real move grants only the new owner's presentation generation")
        let reads = page.enginePageReadCount
        let profileReads = nativeProfile.engineProfileReadCount
        app.runReturned()
        check(other.presentationContext(for:page) == nil && table.presentationBinding(for:tabID) == nil,"Terminal shutdown revokes direct and stored presentation")
        check(page.enginePageReadCount == reads,"Terminal presentation checks call no native page getters")
        check(nativeProfile.engineProfileReadCount == profileReads,"Terminal cleanup calls no native profile getters")
        table.invalidate()
        check(table.presentationBinding(for:tabID) == nil && page.enginePageReadCount == reads,"Invalidating the saved model performs no late native reads")
        app.removeObserver(observation)
        let afterRemoval = changes
        try app.setRegisteredStorage([storage])
        check(changes == afterRemoval,"Removing a presentation observer ends lifetime notifications")
        let lateApp = try Application(root:root), lateProvider = WindowProfiles(root)
        try lateApp.setRegisteredStorage([storage]); try lateApp.begin(role:.browser)
        _ = try lateApp.engineDidStart { authority in lateProvider.authority = authority; return try EngineProfilePool(provider:lateProvider,authority:authority,root:root) }
        lateProvider.delayed = true
        let opening = Task { try await lateApp.createWindow(binding:EngineWindowBinding(profileID:profileID,key:key)) { WindowSurface() } }
        while lateProvider.pending.isEmpty { await Task.yield() }
        let late = WindowProfile(try EngineProfileDirectories(root:root).url(for:key))
        lateApp.runReturned(); lateProvider.pending.removeFirst().1(.success(late))
        do { _ = try await opening.value; check(false,"A profile completion after terminal shutdown cannot create a window") }
        catch { check(true,"A profile completion after terminal shutdown cannot create a window") }
        check(late.engineProfileReadCount == 0,"A late profile completion after shutdown invokes no native descriptor getters")
        print("\(checks) presentation checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
