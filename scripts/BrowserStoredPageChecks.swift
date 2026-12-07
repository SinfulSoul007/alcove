import AppKit
import CryptoKit
import BrowserCore

@main struct BrowserStoredPageChecks {
    @MainActor static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run() } catch { print("FAIL: \(error)"); exit(1) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value:Bool,_ name:String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func refused(_ name:String,_ action:@MainActor () throws -> Void) { do { try action(); check(false,name) } catch { check(true,name) } }
        let files = FileManager.default, root = files.temporaryDirectory.appendingPathComponent("alcove-source-"+UUID().uuidString)
        defer { try? files.removeItem(at:root) }
        let key = SymmetricKey(size:.bits256)
        let store = BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("regular"),keyProvider:{_ in key})
        defer { store.shutdown() }
        let id = store.selectedID!, profile = BrowserProfile.defaultID, home = "https://saved.example/"
        store.update(id) { $0.url = home; $0.title = "Saved title"; $0.pinned = true; $0.pinnedTitle = "My pin"; $0.homeURL = home; $0.folder = "Docs"; $0.favorite = true }
        let source = SourceFixture(tabID:id,profileID:profile)
        let wrongPrivate = SourceFixture(tabID:id,profileID:profile,isPrivate:true)
        refused("A regular store refuses a private page source") { try store.attachPageSource(wrongPrivate,ownerID:wrongPrivate.ownerID) }
        refused("A source cannot attach to an unknown native owner") { try store.attachPageSource(source,ownerID:UUID()) }
        check(source.callbacks.isEmpty,"Rejected attachment does not register metadata observers")
        try store.attachPageSource(source,ownerID:source.ownerID)
        check(source.callbacks.count == 1 && source.refreshes == 1,"A valid source attaches one observer and requests current state")
        try store.attachPageSource(source,ownerID:source.ownerID)
        check(source.callbacks.count == 1,"Repeated source attachment is idempotent")
        check(store.pageBackend(forTabID:id)?.engine == .chromium && store.primaryPageBackend?.navigationSnapshot?.context == source.binding.context,
              "Stored tab and primary navigation resolve through the configured native source")
        check(store.primaryPageView(for:id) == nil && store.views.isEmpty,"Native source resolution never creates a fallback WebKit page")
        source.emit([.title,.address])
        check(store.tab(id)?.url == home && store.tab(id)?.title == "Saved title","An uncommitted blank native page cannot erase a saved destination or title")
        source.metadata = BrowserPageMetadata(title:"  Observed title  ",committedURL:"https://committed.example/path",favicon:NSImage(size:NSSize(width:2,height:2)),progress:0.75)
        source.emit([.title,.address,.favicon,.state])
        let updated = store.tab(id)!
        check(updated.title == "Observed title" && updated.url == "https://committed.example/path","Current committed native metadata updates the actual browser model")
        check(updated.pinnedTitle == "My pin" && updated.homeURL == home && updated.folder == "Docs" && updated.favorite == true,
              "Native metadata preserves custom pin names, home addresses, folders and favorites")
        check(store.siteIcons[id] === source.metadata.favicon && store.primaryLoadingProgress == 0.75,"Favicon and loading progress use the exact current stored page")
        check(store.library.history.isEmpty, "Native URL and title metadata alone cannot add an Alcove history visit")
        source.documentEpoch += 1
        let visit = BrowserPageHistoryVisit(url:"https://committed.example/path",title:"Committed history entry",documentGeneration:source.documentEpoch)
        source.pendingHistoryVisit = visit
        source.emit(.historyVisit)
        store.flush()
        let recordedHistory = store.library.history
        let savedHistory = try MetadataStore(url:store.sessionURL,key:key).load(BrowserDocument.self)?.library(for:profile).history
        check(recordedHistory.count == 1 && recordedHistory.first?.url == visit.url &&
              recordedHistory.first?.title == visit.title && savedHistory == recordedHistory,
              "An authoritative committed native visit adds exact title and URL to the owned durable Alcove history")
        source.emit(.historyVisit)
        source.emit([.title,.address,.state])
        check(store.library.history == recordedHistory, "Repeat delivery without a visit and ordinary native metadata preserve the original history row")
        source.pendingHistoryVisit = visit
        source.onIsCurrent = { source.documentEpoch += 1 }
        source.emit(.historyVisit)
        check(store.library.history == recordedHistory, "Replacing the committed document during the native authority check prevents a stale history write")
        source.pendingHistoryVisit = BrowserPageHistoryVisit(url:"chrome://history/",title:"Internal",documentGeneration:source.documentEpoch)
        source.emit(.historyVisit)
        check(store.library.history == recordedHistory, "An internal Chromium URL never enters Alcove website history")
        source.metadata.committedURL = "https://committed.example/path#section"; source.emit(.address)
        check(store.tab(id)?.url == "https://committed.example/path#section" && store.tab(id)?.title == "Observed title" && store.tab(id)?.homeURL == home,
              "Same-document committed address changes preserve the saved tab and pin home")
        source.metadata.title = "Provisional title"; source.metadata.committedURL = "https://provisional.example/"
        source.emit(.state)
        check(store.tab(id)?.title == "Observed title" && store.tab(id)?.url == "https://committed.example/path#section","State-only updates cannot overwrite stored title or address")
        let retained = store.primaryPageBackend!, old = source.binding
        source.binding = StoredPageBinding(tabID:id,context:old.context)
        source.emit([.title,.address],binding:old)
        check(store.tab(id)?.title == "Observed title","A late metadata callback from an old generation is ignored")
        check(retained.navigationSnapshot == nil && retained.nativeView == nil && !retained.navigate(.reload) && source.page.calls.isEmpty,
              "Retained UI backends lose all authority after their stored generation changes")
        source.pendingHistoryVisit = BrowserPageHistoryVisit(url:"https://stale-binding.example/",title:"Stale binding",documentGeneration:source.documentEpoch)
        source.emit(.historyVisit,binding:old)
        source.pendingHistoryVisit = nil
        check(store.library.history == recordedHistory, "A retired native binding cannot publish a visit into the surviving profile")
        source.metadata.title = "Reopened title"; source.emit(.title)
        check(store.tab(id)?.title == "Reopened title" && store.primaryPageBackend?.navigate(.back) == true && source.page.calls == [.back],
              "The new generation can publish metadata and route actual navigation")
        let valid = source.binding
        for (name,context) in [
            ("owner",PageContext(ownerID:UUID(),profileID:profile,pageID:valid.context.pageID,isPrivate:false)),
            ("profile",PageContext(ownerID:source.ownerID,profileID:UUID(),pageID:valid.context.pageID,isPrivate:false)),
            ("private scope",PageContext(ownerID:source.ownerID,profileID:profile,pageID:valid.context.pageID,isPrivate:true))] {
            source.replaceContext(context); source.metadata.title = "Wrong scope"; source.emit(.title)
            check(store.tab(id)?.title == "Reopened title" && store.primaryPageBackend == nil,"A changed \(name) cannot publish or resolve another stored page")
        }
        source.binding = valid; source.page.context = valid.context
        let privateStore = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("private"),keyProvider:{_ in key})
        defer { privateStore.shutdown() }
        privateStore.session = store.session
        let privateSource = SourceFixture(tabID:id,profileID:profile,isPrivate:true)
        try privateStore.attachPageSource(privateSource,ownerID:privateSource.ownerID)
        privateSource.metadata.title = "Private title"; privateSource.emit(.title)
        check(privateStore.tab(id)?.title == "Private title" && store.tab(id)?.title == "Reopened title",
              "Independent private models can reuse saved IDs without changing the regular model")
        privateSource.documentEpoch += 1
        privateSource.pendingHistoryVisit = BrowserPageHistoryVisit(url:"https://private.example/",title:"Private visit",documentGeneration:privateSource.documentEpoch)
        privateSource.emit(.historyVisit)
        check(privateStore.library.history.isEmpty && store.library.history == recordedHistory &&
              !files.fileExists(atPath:privateStore.sessionURL.path),
              "A private native visit adds no private or normal Alcove history and creates no metadata document")
        let withWebKit = BrowserStore(isPrivate:true,pageEngine:.webKit,dataRoot:root.appendingPathComponent("webkit"),keyProvider:{_ in key})
        let webID = withWebKit.selectedID!; _ = withWebKit.view(for:webID)
        let webSource = SourceFixture(tabID:webID,profileID:profile,isPrivate:true)
        refused("A store with existing WebKit pages cannot silently switch native sources") { try withWebKit.attachPageSource(webSource,ownerID:webSource.ownerID) }
        check(withWebKit.primaryPageBackend?.engine == .webKit && webSource.callbacks.isEmpty,"Rejected source switching preserves the current WebKit page")
        withWebKit.shutdown()
        let captured = source.callbacks.values.first!, active = store.primaryPageBackend!
        source.onResolve = { store.shutdown() }; source.metadata.title = "Too late"; source.emit(.title)
        check(store.tab(id)?.title == "Reopened title" && source.callbacks.isEmpty,"Shutdown during source resolution prevents a late metadata write and removes its observer")
        captured(valid,.title)
        check(active.navigationSnapshot == nil && !active.navigate(.reload),"A retained native source cannot navigate a shut down browser model")
        let registering = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("registration"),keyProvider:{_ in key})
        let registeringSource = SourceFixture(tabID:registering.selectedID!,profileID:profile,isPrivate:true)
        registeringSource.onObserve = { registering.shutdown() }
        refused("Shutdown during observer registration cannot report successful attachment") { try registering.attachPageSource(registeringSource,ownerID:registeringSource.ownerID) }
        check(registeringSource.callbacks.isEmpty,"Reentrant registration cleanup does not leak a metadata observer")
        let reconnecting = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("reconnecting"),keyProvider:{_ in key})
        let reconnectingSource = SourceFixture(tabID:reconnecting.selectedID!,profileID:profile,isPrivate:true)
        reconnectingSource.onObserve = {
            reconnecting.detachPageSource()
            try! reconnecting.attachPageSource(reconnectingSource,ownerID:reconnectingSource.ownerID)
        }
        refused("An outer registration cannot claim success after a new attachment replaces it") {
            try reconnecting.attachPageSource(reconnectingSource,ownerID:reconnectingSource.ownerID)
        }
        check(reconnectingSource.callbacks.count == 1 && reconnecting.primaryPageBackend != nil,
              "Reentrant reconnection keeps only the new observer and its usable attachment")
        reconnecting.shutdown()
        check(reconnectingSource.callbacks.isEmpty,"Shutdown removes the surviving reentrant observer")
        let reattached = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("reattached"),keyProvider:{_ in key})
        defer { reattached.shutdown() }
        let reattachedID = reattached.selectedID!, reattachedSource = SourceFixture(tabID:reattachedID,profileID:profile,isPrivate:true)
        try reattached.attachPageSource(reattachedSource,ownerID:reattachedSource.ownerID)
        let staleBackend = reattached.primaryPageBackend!, staleCallback = reattachedSource.callbacks.values.first!
        reattached.detachPageSource()
        try reattached.attachPageSource(reattachedSource,ownerID:reattachedSource.ownerID)
        let dispatched = staleBackend.performNavigation(.reload,expectedContext:reattachedSource.binding.context)
        check(!dispatched && staleBackend.navigationSnapshot == nil && reattachedSource.page.calls.isEmpty,
              "Reattaching an identical source cannot revive a retained old backend")
        let beforeStaleCallback = reattached.tab(reattachedID)!.title
        reattachedSource.metadata.title = "Detached callback"; staleCallback(reattachedSource.binding,.title)
        check(reattached.tab(reattachedID)?.title == beforeStaleCallback,
              "A callback from a detached observer cannot write through an identical new attachment")
        let dispatching = reattached.primaryPageBackend!
        reattachedSource.page.calls.removeAll()
        reattachedSource.onIsCurrent = { reattached.detachPageSource() }
        let afterDetach = dispatching.performNavigation(.reload,expectedContext:reattachedSource.binding.context)
        check(!afterDetach && reattachedSource.page.calls.isEmpty,
              "Detachment during the final source query revokes direct navigation dispatch")
        let displaying = BrowserStore(isPrivate:true,pageEngine:.chromium,dataRoot:root.appendingPathComponent("displaying"),keyProvider:{_ in key})
        defer { displaying.shutdown() }
        let displayID = displaying.selectedID!, displaySource = SourceFixture(tabID:displayID,profileID:profile,isPrivate:true)
        try displaying.attachPageSource(displaySource,ownerID:displaySource.ownerID)
        let displayed = displaying.pagePresentation(forTabID:displayID)!
        check(displayed.nativeView === displaySource.page.view && displayed.binding == displaySource.binding,
              "An existing model presentation resolves the exact bound native view")
        displaySource.onPresentation = { displaySource.presentable = false; displaySource.presentable = true }
        check(displaying.pagePresentation(forTabID:displayID) == nil,
              "A transient source display revision during view lookup rejects its stale result")
        displaySource.active = false
        check(displayed.nativeView === displaySource.page.view && displaying.primaryPageBackend == nil,
              "A page can stay visible while its source rejects command resolution")
        displaySource.presentable = false
        check(displayed.nativeView == nil && displaying.pagePresentation(forTabID:displayID) == nil,
              "Revoking display authority also revokes retained model presentations")
        displaySource.presentable = true; displaySource.active = true
        let oldDisplayCallback = displayed
        displaying.detachPageSource(); try displaying.attachPageSource(displaySource,ownerID:displaySource.ownerID)
        check(oldDisplayCallback.nativeView == nil && displaying.pagePresentation(forTabID:displayID)?.nativeView === displaySource.page.view,
              "Reattaching an identical source cannot revive an old presentation")
        let previousDisplay = displaying.pagePresentation(forTabID:displayID)!
        displaySource.binding = StoredPageBinding(tabID:displayID,context:displaySource.binding.context)
        check(previousDisplay.nativeView == nil && displaying.pagePresentation(forTabID:displayID) != nil,
              "A new physical binding generation revokes the retained old presentation")
        let scopedDisplay = displaySource.binding
        for context in [PageContext(ownerID:UUID(),profileID:profile,pageID:scopedDisplay.context.pageID,isPrivate:true),
                        PageContext(ownerID:displaySource.ownerID,profileID:UUID(),pageID:scopedDisplay.context.pageID,isPrivate:true),
                        PageContext(ownerID:displaySource.ownerID,profileID:profile,pageID:scopedDisplay.context.pageID,isPrivate:false)] {
            displaySource.replaceContext(context)
            check(displaying.pagePresentation(forTabID:displayID) == nil,"Presentation rejects changed native owner/profile/private scope")
        }
        displaySource.binding = scopedDisplay; displaySource.page.context = scopedDisplay.context
        displaySource.onPresentation = { displaying.detachPageSource() }
        check(displaying.pagePresentation(forTabID:displayID) == nil,"Reentrant detachment during presentation resolution cannot return a view")
        try displaying.attachPageSource(displaySource,ownerID:displaySource.ownerID)
        let finalDisplay = displaying.pagePresentation(forTabID:displayID)!
        displaySource.onPresentable = { displaying.shutdown() }
        check(finalDisplay.nativeView == nil,"The final display-authority query cannot publish a view after model shutdown")
        try runNativePageHostChecks(root:root.appendingPathComponent("native-host"),key:key,check:check)
        try await runBrowserNativeRootChecks(root:root.appendingPathComponent("native-root"),key:key,check:check)
        try await runNativeWindowRootReviewChecks(root:root.appendingPathComponent("native-root-review"),key:key,check:check)
        try await runBrowserNativeTabChecks(root:root.appendingPathComponent("native-tabs"),key:key,check:check)
        try await runBrowserNativePrimaryWindowChecks(root:root.appendingPathComponent("native-primary-windows"),key:key,check:check)
        try await runBrowserApplicationUIChecks(root:root.appendingPathComponent("native-application-ui"),key:key,check:check)
        try runProfileShutdownBoundaryChecks(root: root.appendingPathComponent("profile-shutdown"), key: key, check: check)
        try runBrowserProfileStateChecks(root: root.appendingPathComponent("profile-state"), key: key, check: check)
        try await runBrowserProfileBindingChecks(root: root.appendingPathComponent("profile-bindings"), key: key, check: check)
        try await runBrowserTabAdoptionChecks(root:root.appendingPathComponent("tab-adoption"),key:key,check:check)
        try await runBrowserPermissionChecks(root:root.appendingPathComponent("permissions"),key:key,check:check)
        try await runBrowserExtensionConsentChecks(check:check)
        print("\(checks) browser-source checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
