import Foundation
import BrowserCore

@main struct EngineStoredPageChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)") }
        func refused(_ name: String, _ action: @MainActor () throws -> Void) {
            do { try action(); check(false,name) } catch { check(true,name) }
        }
        let root = URL(fileURLWithPath:"/tmp/alcove-stored-pages/Chromium",isDirectory:true)
        let storage = UUID(), profile = UUID()
        let key = EngineProfileKey(storageID:storage,isPrivate:false), privateKey = EngineProfileKey(storageID:storage,isPrivate:true)
        func setup() throws -> (Application,WindowProfiles) {
            let app = try Application(root:root), provider = WindowProfiles(root)
            try app.setRegisteredStorage([storage]); try app.begin(role:.browser)
            _ = try app.engineDidStart { authority in
                provider.authority = authority
                return try EngineProfilePool(provider:provider,authority:authority,root:root)
            }
            return (app,provider)
        }
        let (app,_) = try setup()
        let firstSurface = WindowSurface(), secondSurface = WindowSurface()
        let first = try await app.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { firstSurface }
        let second = try await app.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { secondSurface }
        let page = first.createBlank(profileID:profile,foreground:true)!, tabID = UUID()
        let pages = EngineStoredPages(application:app,isPrivate:false)
        let binding = try pages.bind(tabID:tabID,page:page,in:first)
        check(binding.tabID == tabID && binding.context == first.context(for:page),"A stored tab binds to its actual owned page context")
        check(pages.binding(for:tabID) == binding && pages.page(for:binding) === page && pages.owner(for:binding) === first,
              "A current binding resolves only its exact physical page and owner")
        check(try pages.bind(tabID:tabID,page:page,in:first) == binding,"Repeated binding of the same page and owner is idempotent")
        refused("An empty stored tab UUID is rejected") {
            _ = try pages.bind(tabID:UUID(uuidString:"00000000-0000-0000-0000-000000000000")!,page:page,in:first)
        }
        refused("One physical page cannot claim a second saved tab") { _ = try pages.bind(tabID:UUID(),page:page,in:first) }
        let otherPage = first.createBlank(profileID:profile,foreground:false)!
        refused("A second live physical page cannot replace a saved tab") { _ = try pages.bind(tabID:tabID,page:otherPage,in:first) }
        check(pages.binding(for:tabID) == binding,"A failed binding leaves the original generation intact")
        secondSurface.nativePages.append(page); secondSurface.activeProfile = page.enginePageProfile
        secondSurface.eventHandler?(.inserted(page,opener:nil))
        refused("A window cannot steal a physical page still owned by its original window") {
            _ = try pages.bind(tabID:tabID,page:page,in:second)
        }
        firstSurface.remove(page)
        check(pages.binding(for:tabID) == nil && pages.knownTabID(for:page) == tabID,
              "Moving revokes old authority while retaining a metadata-only saved identity")
        let moved = try pages.bind(tabID:tabID,page:page,in:second)
        check(moved.tabID == binding.tabID && moved.id != binding.id && moved.context.ownerID != binding.context.ownerID,
              "A real native move keeps the saved ID and creates a new owner generation")
        check(pages.page(for:binding) == nil && !pages.unbind(binding) && pages.page(for:moved) === page,
              "An old move ticket cannot access or remove the replacement binding")
        check(pages.knownTabID(for:page) == tabID,"The same physical page preserves its identity across windows")
        _ = second.requestClose()
        check(pages.binding(for:tabID) == moved,"Closing keeps an existing binding until actual native ownership ends")
        refused("A closing window cannot accept a new saved binding") {
            _ = try pages.bind(tabID:UUID(),page:otherPage,in:second)
        }
        secondSurface.eventHandler?(.closeCancelled)
        check(pages.binding(for:tabID) == moved,"Cancelled window closure preserves the same saved binding")

        let privateSurface = WindowSurface()
        let privateWindow = try await app.createWindow(binding:EngineWindowBinding(profileID:profile,key:privateKey)) { privateSurface }
        let privatePage = privateWindow.createBlank(profileID:profile,foreground:true)!
        refused("A regular model cannot bind a private native page") { _ = try pages.bind(tabID:UUID(),page:privatePage,in:privateWindow) }
        let privatePages = EngineStoredPages(application:app,isPrivate:true)
        let privateBinding = try privatePages.bind(tabID:tabID,page:privatePage,in:privateWindow)
        check(privateBinding.tabID == tabID && privateBinding.context.isPrivate && pages.page(for:moved) === page,
              "Independent private models can reuse a bookmark ID without sharing physical bindings")
        refused("A private model cannot bind a regular native page") { _ = try privatePages.bind(tabID:UUID(),page:page,in:second) }
        let (foreign,_) = try setup(), foreignSurface = WindowSurface()
        let foreignWindow = try await foreign.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { foreignSurface }
        let foreignPage = foreignWindow.createBlank(profileID:profile,foreground:true)!
        refused("A window from another engine application cannot supply a saved binding") { _ = try pages.bind(tabID:UUID(),page:foreignPage,in:foreignWindow) }
        foreignSurface.confirmClose(); foreign.runReturned()

        try app.setStorageSuspended(storage,true)
        check(pages.binding(for:tabID) == nil && pages.page(for:moved) == nil,"A suspended profile revokes saved-page access")
        refused("Suspended storage cannot replace a saved binding") { _ = try pages.bind(tabID:tabID,page:page,in:second) }
        try app.setStorageSuspended(storage,false)
        check(pages.binding(for:tabID) == moved,"Restoring profile access preserves the existing physical generation")
        _ = app.requestQuit()
        check(pages.binding(for:tabID) == nil,"Pending quit cannot grant navigation through a saved binding")
        _ = app.quitCancelled()
        check(pages.binding(for:tabID) == moved,"Cancelled quit restores the original saved-page authority")

        page.enginePageIsClosed = true; secondSurface.remove(page)
        check(pages.binding(for:tabID) == nil,"Actual physical page closure revokes its saved binding")
        let replacement = second.createBlank(profileID:profile,foreground:true)!
        let reopened = try pages.bind(tabID:tabID,page:replacement,in:second)
        check(reopened.id != moved.id && reopened.tabID == tabID && pages.page(for:moved) == nil,
              "Reopening a saved tab uses a fresh physical generation")
        check(!pages.unbind(moved) && pages.binding(for:tabID) == reopened,"A late old callback cannot detach the reopened page")
        check(pages.unbind(reopened) && pages.binding(for:tabID) == nil && !pages.unbind(reopened),
              "Only the current ticket can detach a binding once")
        weak var releasedPage: WindowPage?
        var temporary: WindowPage? = first.createBlank(profileID:profile,foreground:false)
        releasedPage = temporary
        let ephemeral = try pages.bind(tabID:UUID(),page:temporary!,in:first)
        temporary!.enginePageIsClosed = true; firstSurface.remove(temporary!); temporary = nil
        check(releasedPage == nil && pages.page(for:ephemeral) == nil,"Stored bindings do not retain a closed physical page")
        _ = try pages.bind(tabID:tabID,page:replacement,in:second)
        let reads = replacement.enginePageReadCount
        app.runReturned()
        check(pages.binding(for:tabID) == nil && pages.page(for:reopened) == nil,"Terminal shutdown revokes all saved-page authority")
        check(pages.knownTabID(for:replacement) == tabID && replacement.enginePageReadCount == reads,
              "Metadata-only identity lookup after shutdown calls no native page getters")
        pages.invalidate()
        check(pages.knownTabID(for:replacement) == nil && replacement.enginePageReadCount == reads,
              "Invalidating the model clears weak identity records without native calls")
        let (reentrantApp,_) = try setup(), reentrantSurface = WindowSurface()
        let reentrantWindow = try await reentrantApp.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { reentrantSurface }
        let reentrantPage = reentrantWindow.createBlank(profileID:profile,foreground:true)!
        let reentrantPages = EngineStoredPages(application:reentrantApp,isPrivate:false), reentrantID = UUID()
        let oldTicket = try reentrantPages.bind(tabID:reentrantID,page:reentrantPage,in:reentrantWindow)
        var queries = 0, newTicket: StoredPageBinding?
        reentrantSurface.onPagesRead = {
            queries += 1
            if queries == 2 {
                reentrantSurface.onPagesRead = nil
                _ = reentrantPages.unbind(oldTicket)
                newTicket = try? reentrantPages.bind(tabID:reentrantID,page:reentrantPage,in:reentrantWindow)
            }
        }
        check(reentrantPages.binding(for:reentrantID) == nil && newTicket != nil,
              "A generation replaced during the final native ownership read cannot escape as an old ticket")
        let nextPage = reentrantWindow.createBlank(profileID:profile,foreground:false)!
        let oldReads = reentrantPage.enginePageReadCount
        reentrantSurface.onPagesRead = { reentrantSurface.onPagesRead = nil; reentrantApp.runReturned() }
        refused("Shutdown during incoming ownership validation rejects a replacement binding") {
            _ = try reentrantPages.bind(tabID:reentrantID,page:nextPage,in:reentrantWindow)
        }
        check(reentrantPage.enginePageReadCount == oldReads,
              "Shutdown during binding validation prevents subsequent old native page getters")
        let (finalApp,_) = try setup(), finalSurface = WindowSurface()
        let finalWindow = try await finalApp.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { finalSurface }
        let finalPage = finalWindow.createBlank(profileID:profile,foreground:true)!
        let finalPages = EngineStoredPages(application:finalApp,isPrivate:false), outerID = UUID(), innerID = UUID()
        var finalReads = 0, innerTicket: StoredPageBinding?
        finalSurface.onPagesRead = {
            finalReads += 1
            if finalReads == 2 {
                finalSurface.onPagesRead = nil
                innerTicket = try? finalPages.bind(tabID:innerID,page:finalPage,in:finalWindow)
            }
        }
        refused("A newer binding created during final ownership validation cannot be overwritten") {
            _ = try finalPages.bind(tabID:outerID,page:finalPage,in:finalWindow)
        }
        check(innerTicket != nil && finalPages.binding(for:outerID) == nil && finalPages.binding(for:innerID) == innerTicket,
              "Reentrant final validation cannot bind one physical page to two stored tabs")
        finalPages.invalidate(); finalReads = 0
        finalSurface.onPagesRead = {
            finalReads += 1
            if finalReads == 2 { finalSurface.onPagesRead = nil; finalApp.runReturned() }
        }
        refused("Shutdown during the final ownership query cannot return a new binding") {
            _ = try finalPages.bind(tabID:outerID,page:finalPage,in:finalWindow)
        }
        let (epochApp,_) = try setup(), epochSurface = WindowSurface()
        let epochWindow = try await epochApp.createWindow(binding:EngineWindowBinding(profileID:profile,key:key)) { epochSurface }
        let epochPage = epochWindow.createBlank(profileID:profile,foreground:true)!
        let epochPages = EngineStoredPages(application:epochApp,isPrivate:false)
        var epochReads = 0
        epochSurface.onPagesRead = {
            epochReads += 1
            if epochReads == 2 {
                epochSurface.onPagesRead = nil
                try? epochApp.setStorageSuspended(storage,true); try? epochApp.setStorageSuspended(storage,false)
            }
        }
        refused("A transient authority change during final validation cancels a new binding") {
            _ = try epochPages.bind(tabID:UUID(),page:epochPage,in:epochWindow)
        }
        epochApp.runReturned()
        print("\(checks) stored-page checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
