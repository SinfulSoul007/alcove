import AppKit
import BrowserCore
import CryptoKit

/// The slow external boundary is the engine. The BrowserStore and its saved
/// models below are the production implementations used by the application.
@MainActor private final class NativeTabBoundary: BrowserPageSource {
    @MainActor private final class Record {
        let identity = NSObject()
        let binding: StoredPageBinding
        let page: SourceFixturePage
        init(tabID: UUID, profileID: UUID, ownerID: UUID, isPrivate: Bool) {
            let context = PageContext(ownerID:ownerID,profileID:profileID,pageID:ObjectIdentifier(identity),isPrivate:isPrivate)
            binding = StoredPageBinding(tabID:tabID,context:context); page = SourceFixturePage(context)
        }
    }
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID()
    let isPrivate: Bool
    var presentationVersion: UInt64 = 0
    var alive = true
    private var records: [UUID:Record] = [:]
    private var callbacks: [UUID:@MainActor (StoredPageBinding,BrowserPageFields) -> Void] = [:]
    private var retirements: [UUID:@MainActor (PageRetirementResult) -> Void] = [:]
    var onPrepare: (@MainActor () -> Void)?
    var onRetire: (@MainActor () -> Void)?
    private(set) var selections: [UUID] = []
    private(set) var preparations = 0
    private(set) var blankPreparations = 0
    private(set) var loadRequests = 0
    var preparedIDs: Set<UUID> { Set(records.keys) }
    var pendingIDs: Set<UUID> { Set(retirements.keys) }
    var observerCount: Int { callbacks.count }
    init(isPrivate: Bool) { self.isPrivate = isPrivate }
    func seed(_ tabID: UUID, profileID: UUID = BrowserProfile.defaultID) {
        records[tabID] = Record(tabID:tabID,profileID:profileID,ownerID:ownerID,isPrivate:isPrivate)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { alive && ownerID == self.ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        guard alive, retirements[tabID] == nil else { return .unavailable }
        guard let record = records[tabID] else { return .unprepared }
        guard record.binding.context.profileID == profileID else { return .unavailable }
        return .prepared(record.binding)
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), let record = records[tabID], record.binding.context.profileID == profileID else { return nil }
        return BrowserBoundPage(binding:record.binding,backend:record.page,
                                metadata:BrowserPageMetadata(title:"",committedURL:nil,favicon:nil,progress:0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { alive && records[binding.tabID]?.binding == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); callbacks[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { callbacks.removeValue(forKey:token) }
    func refresh() {}
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        preparations += 1
        let action = onPrepare; onPrepare = nil; action?()
        guard hasOwner(ownerID) else { throw StoredPageError.unavailable }
        if records[tabID] == nil { seed(tabID,profileID:profileID) }
        guard let record = records[tabID], record.binding.context.profileID == profileID else { throw StoredPageError.wrongScope }
        return record.binding
    }
    func selectPage(_ binding: StoredPageBinding) -> Bool {
        guard isCurrent(binding) else { return false }; selections.append(binding.tabID); return true
    }
    func prepareBlankPage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        blankPreparations += 1
        return try preparePage(tabID: tabID, profileID: profileID, ownerID: ownerID)
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool,
                     validating: @MainActor () -> Bool) -> Bool {
        loadRequests += 1
        return false
    }
    func retirePage(tabID: UUID, profileID: UUID, ownerID: UUID,
                    completion: @escaping @MainActor (PageRetirementResult) -> Void) -> Bool {
        let action = onRetire; onRetire = nil; action?()
        guard hasOwner(ownerID), retirements[tabID] == nil else { return false }
        guard let record = records[tabID] else { completion(.closed); return true }
        guard record.binding.context.profileID == profileID else { return false }
        retirements[tabID] = completion; return true
    }
    func answer(_ tabID: UUID, _ result: PageRetirementResult) {
        guard let callback = retirements.removeValue(forKey:tabID) else { return }
        if result == .closed { records.removeValue(forKey:tabID); presentationVersion &+= 1 }
        callback(result)
    }
}

@MainActor func runBrowserNativeTabChecks(root: URL, key: SymmetricKey, check: (Bool,String) -> Void) async throws {
    func settle() async { for _ in 0..<6 { try? await Task.sleep(for:.milliseconds(2)) } }
    func setup(_ name: String, isPrivate: Bool = true, target: String = "https://saved.example/document") throws -> (BrowserStore,NativeTabBoundary,UUID) {
        let store = BrowserStore(isPrivate:isPrivate,pageEngine:.chromium,dataRoot:root.appendingPathComponent(name),keyProvider:{_ in key})
        let id = store.selectedID!
        store.update(id) { $0.url = target; $0.title = "Saved document" }
        let source = NativeTabBoundary(isPrivate:isPrivate)
        try store.attachPageSource(source,ownerID:source.ownerID)
        return (store,source,id)
    }
    do {
        let (store,source,id) = try setup("restore"); defer { store.shutdown() }
        await settle()
        check(source.preparedIDs.contains(id) && source.selections.last == id && store.views.isEmpty,
              "Restoring a visible native tab prepares and selects its actual page without a WK fallback")
        check(store.tab(id)?.url == "https://saved.example/document" && store.tab(id)?.title == "Saved document",
              "Preparing a made-ahead native page preserves the saved target and title")
        let second = store.newTab(url:URL(string:"https://second.example/"))
        store.select(id); store.select(second); await settle()
        check(source.selections.last == second && store.focusedID == second,
              "Rapid selection prepares the final requested tab without activating a stale selection")
    }
    do {
        let (store,source,_) = try setup("blank",target:""); defer { store.shutdown() }; await settle()
        check(source.preparedIDs.isEmpty,"The empty new-tab interface does not allocate a native renderer")
    }
    do {
        let (store,source,id) = try setup("restored-native-blank",target:"about:blank"); defer { store.shutdown() }; await settle()
        check(source.preparations == 1 && source.blankPreparations == 1 && source.preparedIDs.contains(id) && source.selections.last == id &&
              source.loadRequests == 0 && store.tab(id)?.url == "about:blank",
              "A saved adopted blank prepares one empty native tab without requesting URL navigation")
    }
    do {
        let (store,source,id) = try setup("retained-native-blank",target:"about:blank"); defer { store.shutdown() }
        source.seed(id); await settle()
        check(source.preparations == 0 && source.blankPreparations == 0 && source.loadRequests == 0 && source.selections.last == id,
              "A live adopted blank keeps its existing native document instead of creating or loading a page")
    }
    do {
        let (store,source,id) = try setup("close"); defer { store.shutdown() }; source.seed(id); await settle()
        var completed = 0
        store.close(id,afterClosing:{ completed += 1 })
        check(store.tab(id) != nil && store.library.closedTabs.isEmpty && completed == 0 && source.pendingIDs.contains(id),
              "A native close keeps the saved tab and archive unchanged until real removal")
        source.answer(id,.cancelled)
        check(store.tab(id)?.url == "https://saved.example/document" && completed == 0,
              "Cancelling native before-unload keeps the same saved tab")
        store.close(id,afterClosing:{ completed += 1 }); source.answer(id,.closed)
        check(store.tab(id) == nil && completed == 1,"Confirmed native removal commits the model close and its completion once")
        check(store.library.closedTabs.first?.url == "https://saved.example/document",
              "A confirmed native close saves the original target for reopening")
        source.answer(id,.closed)
        check(completed == 1,"A duplicate native close answer cannot publish a second model close")
        store.reopenClosed(); await settle()
        check(store.selectedTab?.url == "https://saved.example/document" && store.selectedID != id && source.selections.last == store.selectedID,
              "Reopening a closed native tab creates a new saved identity and prepares its native page")
    }
    do {
        let (store,source,id) = try setup("pin"); defer { store.shutdown() }; source.seed(id)
        store.togglePin(id); store.update(id) { $0.url = "https://saved.example/navigated" }
        store.close(id)
        check(store.tab(id)?.url == "https://saved.example/navigated","A pinned tab is not reset while native leave consent is pending")
        source.answer(id,.closed)
        check(store.tab(id)?.pinned == true && store.tab(id)?.url == "https://saved.example/document" && store.library.closedTabs.isEmpty,
              "Confirmed pinned close keeps its sidebar home and avoids the ordinary closed-tab archive")
    }
    do {
        let (store,source,blank) = try setup("sleeping",target:""); defer { store.shutdown() }
        let sleeping = BrowserCore.Tab(title:"Sleeping",url:"https://sleeping.example/")
        store.session.spaces[store.spaceIndex].tabs.append(sleeping)
        var completed = 0; store.close(sleeping.id,afterClosing:{ completed += 1 })
        check(store.tab(sleeping.id) == nil && store.selectedID == blank && completed == 1 && source.preparedIDs.isEmpty,
              "An unopened native tab closes synchronously without allocating a page or losing the blank selection")
    }
    do {
        let (store,old,id) = try setup("replacement"); defer { store.shutdown() }; old.seed(id)
        var completed = 0; store.close(id,afterClosing:{ completed += 1 })
        store.detachPageSource(); let replacement = NativeTabBoundary(isPrivate:true)
        try store.attachPageSource(replacement,ownerID:replacement.ownerID); old.answer(id,.closed); await settle()
        check(store.tab(id)?.url == "https://saved.example/document" && completed == 0 && replacement.preparedIDs.contains(id),
              "A late removal from an old attachment cannot delete the replacement model's tab")
    }
    do {
        let (store,source,id) = try setup("shutdown"); source.seed(id)
        var completed = 0; store.close(id,afterClosing:{ completed += 1 }); store.shutdown(); source.answer(id,.closed); await settle()
        check(store.tab(id)?.url == "https://saved.example/document" && completed == 0 && source.observerCount == 0,
              "Shutdown revokes pending native close metadata writes and removes the source observer")
    }
    do {
        let (store,source,first) = try setup("reentrant-selection"); defer { store.shutdown() }
        let second = store.newTab(url:URL(string:"https://second.example/")); store.select(first)
        source.onPrepare = { store.select(second) }; await settle()
        check(source.selections.last == second && !source.selections.contains(first),
              "Selection changed inside native preparation prevents stale activation")
    }
    do {
        let (store,source,_) = try setup("reentrant-stop")
        source.onPrepare = { store.shutdown() }; await settle()
        check(store.shutdownStarted && source.selections.isEmpty && source.observerCount == 0,
              "Shutdown reentered during native preparation prevents activation and late observer work")
    }
    do {
        let (store,source,id) = try setup("close-during-preparation"); defer { store.shutdown() }
        source.onPrepare = { store.close(id) }; await settle()
        check(store.tab(id) != nil && source.pendingIDs.contains(id) && !source.selections.contains(id),
              "Closing during page creation waits for its binding and native confirmation without activating it")
    }
    do {
        let (store,source,id) = try setup("retire-reentry"); defer { store.shutdown() }; source.seed(id)
        let replacement = NativeTabBoundary(isPrivate:true)
        source.onRetire = { store.detachPageSource(); try! store.attachPageSource(replacement,ownerID:replacement.ownerID) }
        store.close(id); source.answer(id,.closed); await settle()
        check(store.tab(id) != nil && replacement.preparedIDs.contains(id),
              "Attachment replacement inside retirement registration cannot commit the old request")
    }
    do {
        let (store,source,id) = try setup("remove-pin"); defer { store.shutdown() }; source.seed(id); store.togglePin(id)
        store.removeFromSidebar(id)
        check(store.tab(id)?.pinned == true && store.tab(id)?.homeURL == "https://saved.example/document",
              "Removing a native pin preserves its saved definition until consent finishes")
        source.answer(id,.cancelled)
        check(store.tab(id)?.pinned == true && store.library.closedTabs.isEmpty,
              "Cancelling Remove from Sidebar keeps the native pin and its archive untouched")
        store.removeFromSidebar(id); source.answer(id,.closed)
        check(store.tab(id) == nil && store.library.closedTabs.first?.pinned == false,
              "Confirmed Remove from Sidebar deletes the native pin and archives an ordinary tab")
    }
    do {
        let writer = BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("remove-favorite"),keyProvider:{_ in key})
        let group = try BrowserWindowGroup(root:writer), store = try group.openPrimary(copying:nil)
        defer { store.shutdown(); writer.shutdown() }
        let source = NativeTabBoundary(isPrivate:false), id = store.selectedID!
        store.update(id) { $0.url = "https://favorite.example/"; $0.title = "Saved Favorite" }
        store.toggleFavorite(id); source.seed(id)
        let blank = BrowserCore.Tab(); var session = store.session
        session.spaces[store.spaceIndex].tabs = [blank]; session.spaces[store.spaceIndex].selected = blank.id; store.session = session
        try store.attachPageSource(source,ownerID:source.ownerID)
        store.removeFromSidebar(id)
        check(store.favorites.contains(where: { $0.id == id }) && !store.space.tabs.contains(where: { $0.id == id }) && source.pendingIDs.contains(id),
              "Removing an unmounted grouped Favorite leaves its shelf and space placement unchanged while consent waits")
        source.answer(id,.cancelled)
        check(store.favorites.contains(where: { $0.id == id }) && !store.space.tabs.contains(where: { $0.id == id }),
              "Cancelling Favorite removal does not materialize it or erase its saved sidebar definition")
        store.removeFromSidebar(id); source.answer(id,.closed)
        check(store.tab(id) == nil && !store.favorites.contains(where: { $0.id == id }) && store.library.closedTabs.first?.url == "https://favorite.example/",
              "Confirmed unmounted Favorite removal updates the shared library without inventing a space tab")
    }
    do {
        let (store,source,id) = try setup("profile-change",isPrivate:false); defer { store.shutdown() }; source.seed(id)
        store.close(id)
        let other = BrowserProfile(name:"Other"); store.profiles.append(other); store.persistedProfileIDs.insert(other.id)
        store.session.spaces[store.spaceIndex].profileID = other.id
        source.answer(id,.closed)
        check(store.tab(id)?.url == "https://saved.example/document" && store.library.closedTabs.isEmpty,
              "A changed logical profile cannot be deleted by the original profile's native removal")
    }
}
