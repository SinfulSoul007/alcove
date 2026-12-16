import Foundation
import BrowserCore

@main struct EngineStoredOwnerChecks {
    struct Record { let binding: StoredPageBinding; let page: WindowPage }
    @MainActor static func main() async throws {
        var count = 0, failures = 0
        func check(_ value: Bool, _ name: String) { count += 1; if !value { failures += 1 }; print("\(value ? "PASS" : "FAIL"): \(name)") }
        let root = URL(fileURLWithPath: "/tmp/Alcove.OwnerRecords/Chromium"), storage = UUID(), profile = UUID()
        let app = try EngineApplication<WindowProfiles, WindowSurface>(root: root), provider = WindowProfiles(root)
        provider.authority = app; try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
        try app.engineDidStart { try EngineProfilePool(provider: provider, authority: $0, root: root) }
        defer { app.runReturned() }
        let binding = EngineWindowBinding(profileID: profile, key: EngineProfileKey(storageID: storage, isPrivate: false))
        let first = try await app.createWindow(binding: binding, makeSurface: WindowSurface.init)
        let second = try await app.createWindow(binding: binding, makeSurface: WindowSurface.init)
        let table = EngineStoredPages(application: app, isPrivate: false)
        let records = EngineStoredPageRecords<Record>(binding: { $0.binding })
        let firstID = UUID(), siblingID = UUID()
        let firstPage = first.createBlank(profileID: profile, foreground: true)!, siblingPage = second.createBlank(profileID: profile, foreground: true)!
        let old = try table.bind(tabID: firstID, page: firstPage, in: first), sibling = try table.bind(tabID: siblingID, page: siblingPage, in: second)
        records[firstID] = Record(binding: old, page: firstPage); records[siblingID] = Record(binding: sibling, page: siblingPage)
        first.surface.confirmClose()
        let reads = firstPage.enginePageReadCount + siblingPage.enginePageReadCount
        let removed = records.retireOwner(first.pageBackendOwnerID), detached = table.retireOwner(first.pageBackendOwnerID)
        check(removed.map(\.binding) == [old] && detached == [old] && records[firstID] == nil,
              "Confirmed owner retirement removes its exact source and table records")
        check(firstPage.enginePageReadCount + siblingPage.enginePageReadCount == reads,
              "Owner record retirement calls no closed or surviving native page getter")
        check(records[siblingID]?.binding == sibling && table.binding(for: siblingID) == sibling,
              "One closed owner does not invalidate its surviving family's records")
        let replacement = second.createBlank(profileID: profile, foreground: false)!
        let reopened = try table.bind(tabID: firstID, page: replacement, in: second)
        records[firstID] = Record(binding: reopened, page: replacement)
        check(reopened.id != old.id && table.page(for: reopened) === replacement,
              "A surviving normal window can prepare the closed window's same saved tab")
        check(records.retireOwner(first.pageBackendOwnerID).isEmpty && table.retireOwner(first.pageBackendOwnerID).isEmpty && records[firstID]?.binding == reopened && !table.unbind(old),
              "Late retirement for the old owner cannot remove the replacement generation")
        app.runReturned()
        let stoppedReads = replacement.enginePageReadCount
        _ = records.retireOwner(second.pageBackendOwnerID); _ = table.retireOwner(second.pageBackendOwnerID)
        check(records.values.isEmpty && replacement.enginePageReadCount == stoppedReads,
              "Terminal owner cleanup remains cache-only after engine stop")
        print("\(count) stored-owner checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
