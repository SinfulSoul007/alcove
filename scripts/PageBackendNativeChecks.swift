import AppKit
import WebKit
import CryptoKit
import BrowserCore

@main struct PageBackendNativeChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let owned = try OwnedWebsiteStores()
        if ProcessInfo.processInfo.environment["ALCOVE_CHECK_STORE_RECOVERY"] == "1" {
            exit(await owned.cleanup() ? 0 : 1)
        }
        let failures = try await runChecks(owned)
        let cleaned = await owned.cleanup()
        exit(failures == 0 && cleaned ? 0 : 1)
    }
    @MainActor private static func runChecks(_ owned: OwnedWebsiteStores) async throws -> Int {
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print(value ? "PASS: \(name)" : "FAIL: \(name)")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256)
        let store = BrowserStore(dataRoot: root.appendingPathComponent("regular"), keyProvider: { _ in key })
        let destination = BrowserStore(dataRoot: root.appendingPathComponent("destination"), keyProvider: { _ in key })
        let privateStore = BrowserStore(isPrivate: true, dataRoot: root.appendingPathComponent("private"), keyProvider: { _ in key })
        defer { store.shutdown(); destination.shutdown(); privateStore.shutdown() }
        let id = store.selectedID!, web = store.view(for: id)
        let page = store.pageBackend(for: web)!
        let context = page.navigationSnapshot!.context
        check(page.nativeView === web && page.engine == .webKit, "The concrete WebKit adapter exposes only its owned native view")
        check(context.ownerID == store.pageBackendOwnerID && context.profileID == BrowserProfile.defaultID && !context.isPrivate,
              "Regular page authority identifies the actual owner and profile")
        let wrongContext = PageContext(ownerID: UUID(), profileID: context.profileID, pageID: context.pageID, isPrivate: context.isPrivate)
        check(!page.performNavigation(.stop, expectedContext: wrongContext), "A concrete adapter refuses a command carrying another owner")
        store.clearingProfileID = BrowserProfile.defaultID
        check(page.navigationSnapshot == nil && page.nativeView == nil, "A pending profile clear revokes an existing adapter")
        store.clearingProfileID = nil
        check(page.nativeView === web, "The unchanged registered page is available after the profile operation ends")

        let foreignID = UUID(); try owned.register(foreignID)
        let foreignConfig = WKWebViewConfiguration(); foreignConfig.websiteDataStore = WKWebsiteDataStore(forIdentifier: foreignID)
        let foreignTab = store.newTab(), foreign = WKWebView(frame: .zero, configuration: foreignConfig)
        store.registerView(foreign, for: foreignTab, profile: BrowserProfile.defaultID)
        check(store.pageBackend(for: foreign) == nil, "A regular registration cannot authorize another profile's actual data store")
        store.discardView(foreignTab)
        let temporaryConfig = WKWebViewConfiguration(); temporaryConfig.websiteDataStore = .nonPersistent()
        let temporaryTab = store.newTab(), temporary = WKWebView(frame: .zero, configuration: temporaryConfig)
        store.registerView(temporary, for: temporaryTab, profile: BrowserProfile.defaultID)
        check(store.pageBackend(for: temporary) == nil, "A regular persistent profile cannot authorize unrelated temporary storage")
        store.discardView(temporaryTab)

        let privateID = privateStore.selectedID!, privateWeb = privateStore.view(for: privateID)
        let privatePage = privateStore.pageBackend(for: privateWeb)!
        check(privatePage.nativeView === privateWeb && privatePage.navigationSnapshot?.context.isPrivate == true,
              "A private adapter uses its exact private website store")
        let otherPrivateConfig = WKWebViewConfiguration(); otherPrivateConfig.websiteDataStore = .nonPersistent()
        let otherPrivateID = privateStore.newTab(), otherPrivate = WKWebView(frame: .zero, configuration: otherPrivateConfig)
        privateStore.registerView(otherPrivate, for: otherPrivateID, profile: BrowserProfile.defaultID)
        check(privateStore.pageBackend(for: otherPrivate) == nil, "Another nonpersistent store cannot impersonate this private session")
        privateStore.discardView(otherPrivateID)
        let persistentConfig = WKWebViewConfiguration(); persistentConfig.websiteDataStore = .default()
        let persistentID = privateStore.newTab(), persistent = WKWebView(frame: .zero, configuration: persistentConfig)
        privateStore.registerView(persistent, for: persistentID, profile: BrowserProfile.defaultID)
        check(privateStore.pageBackend(for: persistent) == nil, "A private registration cannot authorize persistent website storage")
        privateStore.discardView(persistentID)

        _ = store.views.removeValue(forKey: id)
        check(page.navigationSnapshot == nil && page.nativeView == nil, "Removing a real registration invalidates a retained adapter")
        let destinationID = destination.selectedID!
        destination.registerView(web, for: destinationID, profile: BrowserProfile.defaultID)
        let moved = destination.pageBackend(for: web)!
        check(moved.nativeView === web && moved.navigationSnapshot?.context.ownerID != context.ownerID && page.nativeView == nil,
              "A page adopted by a new store has only the new owner's authority")
        let named = try store.createProfile(name: "Adapter account"); try owned.register(named)
        let namedWeb = store.view(for: store.selectedID!)
        check(store.pageBackend(for: namedWeb)?.navigationSnapshot?.context.profileID == named,
              "A named profile's matching real website store remains usable")
        var retainedAdapter: (any BrowserPageBackend)?
        weak var releasedOwner: BrowserStore?
        weak var releasedView: WKWebView?
        autoreleasepool {
            let retiring = BrowserStore(isPrivate: true, dataRoot: root.appendingPathComponent("release"), keyProvider: { _ in key })
            let retiringID = retiring.selectedID!, retiringView = retiring.view(for: retiringID)
            retainedAdapter = retiring.pageBackend(for: retiringView)
            releasedOwner = retiring; releasedView = retiringView
            retiring.discardView(retiringID); retiring.shutdown()
        }
        for _ in 0..<500 where releasedOwner != nil || releasedView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        check(retainedAdapter != nil && releasedOwner == nil && releasedView == nil && retainedAdapter?.nativeView == nil,
              "Retaining an adapter does not retain its closed native page or browser owner")
        destination.shutdown()
        check(moved.navigationSnapshot == nil && moved.nativeView == nil, "Shutdown revokes a retained concrete page adapter")
        print("\(checks) native checks, \(failures) failures")
        return failures
    }
}
