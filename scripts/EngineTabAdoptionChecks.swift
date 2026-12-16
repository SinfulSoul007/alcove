import Foundation
import BrowserCore

@main struct EngineTabAdoptionChecks {
    typealias Application = EngineApplication<WindowProfiles, WindowSurface>
    typealias Session = Application.Session
    typealias Table = EngineStoredPages<WindowProfiles, WindowSurface>
    @MainActor static func main() async throws {
        var count = 0, failures = 0
        func check(_ value: Bool, _ name: String) { count += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)") }
        func refused(_ name: String, _ operation: () throws -> Void) {
            do { try operation(); check(false, name) } catch { check(true, name) }
        }
        func setup() async throws -> (Application, WindowProfiles, UUID, EngineWindowBinding, Session, Session, Table, WindowPage, StoredPageBinding) {
            let root = URL(fileURLWithPath: "/tmp/Alcove.Adoption." + UUID().uuidString + "/Chromium")
            let storage = UUID(), logical = UUID(), app = try Application(root: root), provider = WindowProfiles(root)
            provider.authority = app; try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
            try app.engineDidStart { try EngineProfilePool(provider: provider, authority: $0, root: root) }
            let binding = EngineWindowBinding(profileID: logical, key: EngineProfileKey(storageID: storage, isPrivate: false))
            let from = try await app.createWindow(binding: binding, makeSurface: WindowSurface.init)
            let to = try app.createStartupWindow(isPrivate: false, makeSurface: WindowSurface.init)
            let table = Table(application: app, isPrivate: false), page = from.createBlank(profileID: logical, foreground: true)!
            let saved = try table.bind(tabID: UUID(), page: page, in: from)
            return (app, provider, storage, binding, from, to, table, page, saved)
        }
        do {
            let (app, provider, _, binding, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            check(table.canTransfer(saved, to: to) && to.surface.nativePages.isEmpty && provider.regular.count == 1,
                  "Adoption preflight changes no profile load, renderer or saved binding")
            let moved = try table.transfer(saved, to: to)
            check(moved.tabID == saved.tabID && moved.id != saved.id && moved.context.ownerID == to.pageBackendOwnerID && moved.context.profileID == binding.profileID,
                  "A transfer preserves its saved UUID and creates the exact destination owner generation")
            check(table.page(for: moved) === page && from.context(for: page) == nil && to.context(for: page) == moved.context && page.inputSentinel == "dirty document",
                  "A normal-window transfer preserves the physical page, account and unsaved document sentinel")
            check(provider.regular.count == 1 && from.surface.blankCreations + to.surface.blankCreations == 1,
                  "An unbound destination borrows the existing exact native profile without loading or recreating a page")
            check(table.page(for: saved) == nil && !table.unbind(saved) && table.binding(for: saved.tabID) == moved,
                  "An old owner ticket cannot access or detach the adopted page")
            let operations = to.surface.adoptCalls
            check(try table.transfer(moved, to: to) == moved && to.surface.adoptCalls == operations,
                  "Claiming the current physical owner is idempotent and invokes no native adoption")
            let returned = try table.transfer(moved, to: from)
            check(table.page(for: returned) === page && returned.context.ownerID == from.pageBackendOwnerID && table.page(for: moved) == nil,
                  "A page can move back through the same shared model with a fresh generation")
            to.surface.canAdoptResult = .busy
            refused("A busy native preflight preserves the old owner") { _ = try table.transfer(returned, to: to) }
            check(table.binding(for: saved.tabID) == returned && from.context(for: page) == returned.context,
                  "Native busy leaves the physical presenter and saved binding unchanged")
            to.surface.canAdoptResult = .adopted; to.surface.adoptResult = .refused
            refused("A native refusal never becomes a metadata-only successful transfer") { _ = try table.transfer(returned, to: to) }
            check(table.binding(for: saved.tabID) == returned && to.surface.nativePages.isEmpty,
                  "A refused adoption does not manufacture a destination renderer")
            to.surface.adoptResult = .adopted
            let pageReads = page.enginePageReadCount, queries = to.surface.canAdoptCalls, adopts = to.surface.adoptCalls
            EngineNativeEvents.perform {
                check(!table.canTransfer(returned, to: to), "Native callback delivery cannot perform adoption preflight")
                refused("Native callback delivery cannot mutate page ownership") { _ = try table.transfer(returned, to: to) }
            }
            check(page.enginePageReadCount == pageReads && to.surface.canAdoptCalls == queries && to.surface.adoptCalls == adopts,
                  "Rejected native-delivery transfer performs no page or surface query")
            _ = from.requestClose()
            refused("A cancellably closing source cannot transfer its page") { _ = try table.transfer(returned, to: to) }
            from.surface.eventHandler?(.closeCancelled)
            check(table.binding(for: saved.tabID) == returned, "Cancelled source closure keeps the same saved generation")
        }
        do {
            let (app, _, storage, binding, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            let otherStorage = UUID(); try app.setRegisteredStorage([storage, otherStorage])
            try await to.bind(EngineWindowBinding(profileID: binding.profileID, key: EngineProfileKey(storageID: otherStorage, isPrivate: false)))
            refused("A conflicting physical account under the same logical ID cannot adopt a page") { _ = try table.transfer(saved, to: to) }
            check(from.context(for: page) == saved.context && to.surface.adoptCalls == 0,
                  "A rejected account mismatch leaves its original page usable")
            let privateWindow = try app.createStartupWindow(isPrivate: true, makeSurface: WindowSurface.init)
            refused("A normal page cannot enter an independent private window") { _ = try table.transfer(saved, to: privateWindow) }
            let privateBinding = EngineWindowBinding(profileID: binding.profileID, key: EngineProfileKey(storageID: storage, isPrivate: true))
            let privateSource = try await app.createWindow(binding: privateBinding, makeSurface: WindowSurface.init)
            let privatePage = privateSource.createBlank(profileID: binding.profileID, foreground: true)!
            let privateTable = Table(application: app, isPrivate: true)
            let privateSaved = try privateTable.bind(tabID: UUID(), page: privatePage, in: privateSource)
            check(!privateTable.canTransfer(privateSaved, to: privateWindow), "Independent private windows cannot share a parent by tab adoption")
            refused("Private-to-private adoption cannot borrow a different window's cookie context") { _ = try privateTable.transfer(privateSaved, to: privateWindow) }
            let (otherApp, _, _, _, _, foreign, _, _, _) = try await setup()
            defer { otherApp.runReturned() }
            check(!table.canTransfer(saved, to: foreign), "A different engine application cannot borrow this page's profile")
            refused("A foreign application cannot adopt a saved tab through a shared UUID") { _ = try table.transfer(saved, to: foreign) }
        }
        do {
            let (app, _, storage, _, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            to.surface.onCanAdopt = { _ = app.requestQuit() }
            refused("A quit during native preflight prevents adoption") { _ = try table.transfer(saved, to: to) }
            check(to.surface.adoptCalls == 0, "A stale readiness check never reaches native adoption")
            _ = app.quitCancelled()
            to.surface.onCanAdopt = { try? app.setStorageSuspended(storage, true) }
            refused("Reentrant account revocation during preflight prevents adoption") { _ = try table.transfer(saved, to: to) }
            try app.setStorageSuspended(storage, false)
            check(to.surface.adoptCalls == 0 && table.page(for: saved) === page && from.context(for: page) == saved.context,
                  "Restoring account authority cannot revive a rejected adoption attempt")
        }
        do {
            let (app, provider, _, _, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            from.surface.closeOnLastRemoval = true
            _ = from.observe { [weak from, weak table] in if let from, from.phase == .closed { table?.retireOwner(from.pageBackendOwnerID) } }
            let moved = try table.transfer(saved, to: to)
            check(from.phase == .closed && table.page(for: moved) === page && moved.context.ownerID == to.pageBackendOwnerID,
                  "Moving the final source tab survives confirmed source-window retirement during native callbacks")
            check(table.knownTabID(for: page) == saved.tabID && provider.regular.count == 1,
                  "Source-window retirement cannot erase the moved saved identity or force another profile load")
        }
        do {
            let (app, _, storage, _, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            var revokedReads = 0
            to.surface.onAdopt = { try? app.setStorageSuspended(storage, true); revokedReads = page.enginePageReadCount }
            let pending = try table.transfer(saved, to: to)
            check(table.binding(for: saved.tabID) == nil && table.page(for: saved) == nil && table.page(for: pending) == nil,
                  "Post-mutation account revocation grants no page access through either generation")
            check(page.enginePageReadCount == revokedReads,
                  "A pending transfer identity can be retained without querying a revoked page")
            try app.setStorageSuspended(storage, false)
            check(table.binding(for: saved.tabID) == pending && table.page(for: pending) === page && from.context(for: page) == nil,
                  "Restored authority recovers the exact adopted page without a reload or another transfer")
        }
        do {
            let (app, _, _, _, _, to, table, page, saved) = try await setup()
            var stoppedReads = 0
            to.surface.onAdopt = { app.runReturned(); stoppedReads = page.enginePageReadCount }
            refused("Terminal shutdown during adoption cannot publish a new owner binding") { _ = try table.transfer(saved, to: to) }
            check(page.enginePageReadCount == stoppedReads && table.page(for: saved) == nil,
                  "A stopped adoption issues no later native page query")
        }
        do {
            let (app, _, _, _, _, to, table, _, saved) = try await setup()
            defer { app.runReturned() }
            to.surface.onAdopt = { to.surface.confirmClose() }
            refused("A destination closed during adoption cannot receive a saved binding") { _ = try table.transfer(saved, to: to) }
            check(table.binding(for: saved.tabID) == nil, "Closed destination cleanup cannot resurrect the old physical page")
        }
        do {
            let (app, _, _, binding, _, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            var winner: StoredPageBinding?
            to.surface.onAdopt = {
                _ = table.unbind(saved)
                if let newer = to.createBlank(profileID: binding.profileID, foreground: false) { winner = try? table.bind(tabID: saved.tabID, page: newer, in: to) }
            }
            refused("A competing saved generation created during adoption cannot be overwritten") { _ = try table.transfer(saved, to: to) }
            check(winner != nil && table.binding(for: saved.tabID) == winner && table.page(for: winner!) !== page,
                  "The newer generation wins after a reentrant native mutation")
        }
        do {
            let (app, _, _, _, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            var replacement: StoredPageBinding?
            from.surface.onPagesRead = {
                from.surface.onPagesRead = nil; _ = table.unbind(saved)
                replacement = try? table.bind(tabID: saved.tabID, page: page, in: from)
            }
            refused("A generation replaced during ownership validation never reaches adoption") { _ = try table.transfer(saved, to: to) }
            check(replacement != nil && table.binding(for: saved.tabID) == replacement && to.surface.adoptCalls == 0,
                  "A preflight generation change preserves the replacement and original physical owner")
        }
        do {
            let (app, _, _, binding, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            try await to.bind(binding)
            let current = to.createBlank(profileID: binding.profileID, foreground: true)!
            let moved = try table.transfer(saved, to: to)
            check(to.activePage === current && table.page(for: moved) === page,
                  "Adoption into a populated destination does not steal its active-page selection")
            let returned = try table.transfer(moved, to: from)
            to.surface.onAdopt = { _ = to.select(current) }
            _ = try table.transfer(returned, to: to)
            check(to.activePage === current, "A newer destination selection made during native callbacks wins")
        }
        do {
            let (app, _, _, _, _, to, table, _, saved) = try await setup()
            defer { app.runReturned() }
            to.surface.onAdopt = { table.invalidate() }
            refused("Model invalidation during native adoption cannot publish a replacement binding") { _ = try table.transfer(saved, to: to) }
            check(table.binding(for: saved.tabID) == nil, "An invalidated model stays empty after native adoption returns")
        }
        do {
            let (app, _, _, _, from, to, table, page, saved) = try await setup()
            defer { app.runReturned() }
            var replacement: StoredPageBinding?
            to.surface.onCanAdopt = {
                _ = table.unbind(saved)
                replacement = try? table.bind(tabID: saved.tabID, page: page, in: from)
            }
            refused("A replaced generation during surface preflight cancels the adoption") { _ = try table.transfer(saved, to: to) }
            check(replacement != nil && table.page(for: replacement!) === page && to.surface.adoptCalls == 0,
                  "Surface preflight cannot move the replacement generation out from under its model")
        }
        do {
            let (app, _, _, _, _, to, table, _, saved) = try await setup()
            defer { app.runReturned() }
            var invalidated = false
            _ = to.observe { [weak table] in if !invalidated { invalidated = true; table?.invalidate() } }
            refused("Model invalidation during profile borrowing cancels the adoption") { _ = try table.transfer(saved, to: to) }
            check(to.surface.adoptCalls == 0 && table.binding(for: saved.tabID) == nil,
                  "A borrowed-profile notification cannot revive an invalidated transfer intent")
        }
        do {
            let (app, _, _, _, from, _, table, page, saved) = try await setup()
            defer { app.runReturned() }
            let queries = from.surface.canAdoptCalls, calls = from.surface.adoptCalls
            check(from.canAdopt(page, from: from, expected: saved.context) && from.adopt(page, from: from, expected: saved.context) == .adopted && from.surface.canAdoptCalls == queries && from.surface.adoptCalls == calls,
                  "Direct same-owner session adoption is idempotent without surface calls")
            check(table.binding(for: saved.tabID) == saved, "An idempotent session claim preserves the saved generation")
        }
        print("\(count) tab-adoption checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
