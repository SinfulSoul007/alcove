import AppKit
import BrowserCore
import CryptoKit
import Combine

/// The real store controls routing and saved data. Only the external engine
/// boundary is controlled, including synchronous engine callbacks.
@MainActor private final class NativeURLBoundary: BrowserPageSource {
    @MainActor private final class Record {
        let identity = NSObject()
        let binding: StoredPageBinding
        let page: SourceFixturePage
        var initialRequested = false
        var committedURL: String?
        var title = ""
        init(tabID: UUID, profileID: UUID, ownerID: UUID, isPrivate: Bool) {
            let context = PageContext(ownerID:ownerID,profileID:profileID,pageID:ObjectIdentifier(identity),isPrivate:isPrivate)
            binding = StoredPageBinding(tabID:tabID,context:context); page = SourceFixturePage(context)
        }
    }
    struct Load {
        let binding: StoredPageBinding
        let url: String
        let userInitiated: Bool
        let onlyIfInitial: Bool
    }
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID()
    let isPrivate: Bool
    var presentationVersion: UInt64 = 0
    var acceptsLoad = true
    var preparableProfileIDs: Set<UUID>?
    var onPrepare: (@MainActor () -> Void)?
    var onBeforeLoad: (@MainActor () -> Void)?
    var onLoad: (@MainActor () -> Void)?
    private var records: [UUID:Record] = [:]
    private var callbacks: [UUID:@MainActor (StoredPageBinding,BrowserPageFields) -> Void] = [:]
    private(set) var loads: [Load] = []
    private(set) var selections: [UUID] = []
    var preparedIDs: Set<UUID> { Set(records.keys) }
    init(isPrivate: Bool) { self.isPrivate = isPrivate }
    func hasOwner(_ ownerID: UUID) -> Bool { ownerID == self.ownerID }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), let record = records[tabID], record.binding.context.profileID == profileID else { return nil }
        return BrowserBoundPage(binding:record.binding,backend:record.page,
            metadata:BrowserPageMetadata(title:record.title,committedURL:record.committedURL,favicon:nil,progress:0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { records[binding.tabID]?.binding == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); callbacks[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { callbacks.removeValue(forKey:token) }
    func refresh() {}
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        let action = onPrepare; onPrepare = nil; action?()
        guard hasOwner(ownerID),preparableProfileIDs.map({ $0.contains(profileID) }) ?? true else { throw StoredPageError.unavailable }
        if records[tabID] == nil { records[tabID] = Record(tabID:tabID,profileID:profileID,ownerID:ownerID,isPrivate:isPrivate) }
        guard let record = records[tabID], record.binding.context.profileID == profileID else { throw StoredPageError.wrongScope }
        return record.binding
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool,
                     validating: @MainActor () -> Bool) -> Bool {
        guard acceptsLoad, isCurrent(binding), let record = records[binding.tabID] else { return false }
        let before = onBeforeLoad; onBeforeLoad = nil; before?()
        guard validating(),isCurrent(binding) else { return false }
        if onlyIfInitial && record.initialRequested { return true }
        record.initialRequested = true
        loads.append(Load(binding:binding,url:url.absoluteString,userInitiated:userInitiated,onlyIfInitial:onlyIfInitial))
        let action = onLoad; onLoad = nil; action?()
        // Once recorded, the external SDK effect cannot be withdrawn by a
        // reentrant authority callback. Model the actual source's issued contract.
        return true
    }
    func selectPage(_ binding: StoredPageBinding) -> Bool {
        guard isCurrent(binding) else { return false }; selections.append(binding.tabID); return true
    }
    func commit(_ id: UUID, url: String, title: String) {
        guard let record = records[id] else { return }; record.committedURL = url; record.title = title
        for callback in Array(callbacks.values) { callback(record.binding,[.title,.address,.state]) }
    }
}

/// The production BrowserProfileBindings coordinator runs unchanged; only the
/// external profile/window services are controlled. No native profile exists
/// until that coordinator explicitly binds the exact requested account.
@MainActor private final class NativeURLBindingRuntime: BrowserProfileBindingRuntime {
    let source: NativeURLBoundary
    var isReady = true,isAlive = true
    let reservedPrivateStorage: Set<UUID> = []
    private var observers: [UUID:@MainActor () -> Void] = [:]
    private(set) var binds: [EngineWindowBinding] = []
    init(source:NativeURLBoundary) { self.source = source; source.preparableProfileIDs = [] }
    func observe(_ callback:@escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); observers[id] = callback; return id
    }
    func removeObserver(_ id:UUID) { observers.removeValue(forKey:id) }
    func publishStorage(_ ids:Set<UUID>) throws {}
    func normalStorageIsPresentable(_ profileID: UUID) -> Bool { false }
    func windowState(ownerID:UUID,isPrivate:Bool) -> BrowserProfileWindowState {
        ownerID == source.ownerID && isPrivate == source.isPrivate && isAlive ? .open : .unavailable
    }
    func bind(_ binding:EngineWindowBinding,ownerID:UUID) async throws {
        guard ownerID == source.ownerID,isReady,isAlive else { throw StoredPageError.unavailable }
        binds.append(binding); source.preparableProfileIDs?.insert(binding.profileID)
    }
    func source(ownerID:UUID,modelID:ObjectIdentifier,isPrivate:Bool) throws -> any BrowserPageSource {
        guard ownerID == source.ownerID,isPrivate == source.isPrivate,isReady,isAlive else { throw StoredPageError.unavailable }
        return source
    }
    func releaseSource(ownerID:UUID) {}
    func reservePrivateStorage(excluding:Set<UUID>) throws -> UUID { throw StoredPageError.unavailable }
    func retirePrivateStorage(_ id:UUID) {}
    func stop() { isAlive = false; isReady = false }
}

@main struct BrowserNativeURLNavigationChecks {
    @MainActor static func main() async {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
        setbuf(stdout,nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run() } catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }; print(value ? "PASS: \(name)" : "FAIL: \(name)")
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("alcove-native-url-"+UUID().uuidString)
        defer { try? files.removeItem(at:root) }
        let key = SymmetricKey(size:.bits256)
        func settle() async { for _ in 0..<8 { try? await Task.sleep(for:.milliseconds(2)) } }
        func setup(_ name: String, target: String = "", isPrivate: Bool = true) throws -> (BrowserStore,NativeURLBoundary,UUID) {
            let store = BrowserStore(isPrivate:isPrivate,pageEngine:.chromium,dataRoot:root.appendingPathComponent(name),keyProvider:{_ in key})
            let id = store.selectedID!
            store.update(id) { $0.url = target; $0.title = "Saved document" }
            let source = NativeURLBoundary(isPrivate:isPrivate)
            try store.attachPageSource(source,ownerID:source.ownerID)
            return (store,source,id)
        }
        if ProcessInfo.processInfo.environment["ALCOVE_NATIVE_URL_RESTORE_ONLY"] != "1" {
            do {
                let (store,source,id) = try setup("normal-acceptance",isPrivate:false); defer { store.shutdown() }
                store.flush()
                var persistedAtLoad: String?
                source.onLoad = {
                    let saved = try? MetadataStore(url:store.sessionURL,key:key).load(BrowserDocument.self)
                    persistedAtLoad = saved?.session.spaces.flatMap(\.tabs).first(where: { $0.id == id })?.url
                }
                store.showCommand(); store.navigate("https://normal.example/accepted")
                let saved = try MetadataStore(url:store.sessionURL,key:key).load(BrowserDocument.self)
                check(source.loads.count == 1 && source.loads.first?.binding.context.isPrivate == false &&
                      store.tab(id)?.url == "https://normal.example/accepted" && persistedAtLoad == "https://normal.example/accepted" &&
                      saved?.session.spaces.flatMap(\.tabs).first(where: { $0.id == id })?.url == "https://normal.example/accepted",
                      "A normal native URL is encrypted and committed before the SDK load can run")
            }
            do {
                let (store,source,id) = try setup("normal-failed-write",isPrivate:false); defer { store.shutdown() }
                store.flush(); let oldBytes = try Data(contentsOf:store.sessionURL)
                let blocked = root.appendingPathComponent("normal-write-destination",isDirectory:true)
                try files.createDirectory(at:blocked,withIntermediateDirectories:true)
                store.vault = MetadataStore(url:blocked,key:key)
                let oldSelection = store.selectedID
                store.showCommand(); store.navigate("https://must-not-load.example/")
                let unchanged = try Data(contentsOf:store.sessionURL)
                check(source.loads.isEmpty && store.tab(id)?.url == "" && store.selectedID == oldSelection &&
                      store.commandVisible && store.commandError != nil && unchanged == oldBytes,
                      "A failed normal metadata write preserves the prior target, selection and encrypted data without loading")
            }
            do {
                let (store,source,id) = try setup("normal-new-tab-failed-write",isPrivate:false); defer { store.shutdown() }
                store.update(id) { $0.url = "https://prior.example/" }; store.flush()
                let oldBytes = try Data(contentsOf:store.sessionURL),oldIDs = store.space.tabs.map(\.id)
                let blocked = root.appendingPathComponent("normal-new-tab-write-destination",isDirectory:true)
                try files.createDirectory(at:blocked,withIntermediateDirectories:true)
                store.vault = MetadataStore(url:blocked,key:key)
                store.showCommand(new:true); store.navigate("https://must-not-open.example/")
                let unchanged = try Data(contentsOf:store.sessionURL)
                check(source.loads.isEmpty && source.preparedIDs.isEmpty && store.space.tabs.map(\.id) == oldIDs && store.selectedID == id &&
                      store.tab(id)?.url == "https://prior.example/" && store.commandVisible && store.commandError != nil && unchanged == oldBytes,
                      "A failed new-tab URL transaction preserves selection and the original tabs without allocating a native page")
            }
        }
        do {
            let (store,source,id) = try setup("restore",target:"https://saved.example/document"); defer { store.shutdown() }
            await settle()
            check(source.loads.count == 1 && source.loads.first?.url == "https://saved.example/document" &&
                  source.loads.first?.userInitiated == false && source.loads.first?.onlyIfInitial == true,
                  "Restoring a saved target loads its actual native page once without a user gesture")
            store.scheduleNativePages(); store.scheduleNativePages(); await settle()
            check(source.loads.count == 1 && store.views.isEmpty && source.selections.last == id,
                  "Repeated preparation selects the saved native page without reloading or creating WebKit")
            check(store.tab(id)?.title == "Saved document" && store.tab(id)?.url == "https://saved.example/document",
                  "A prepared blank page cannot erase the saved destination or title")
        }
        if ProcessInfo.processInfo.environment["ALCOVE_NATIVE_URL_RESTORE_ONLY"] == "1" {
            print("\(checks) checks; \(failures) failures"); exit(failures == 0 ? 0 : 1)
        }
        for isPrivate in [true,false] {
            let (store,source,id) = try setup("binding-pause-"+String(isPrivate),isPrivate:isPrivate); defer { store.shutdown() }
            let target = "https://first-url.example/"
            var pause = true
            let subscription = store.$session.sink { session in
                if pause,session.spaces.flatMap(\.tabs).contains(where: { $0.id == id && $0.url == target }) {
                    pause = false; store.nativeProfileBindingReady = false
                }
            }
            defer { subscription.cancel() }
            store.showCommand(); store.navigate(target)
            check(store.tab(id)?.url == target && !store.commandVisible && source.loads.isEmpty && source.preparedIDs.isEmpty,
                  "The first \(isPrivate ? "private" : "normal") URL accepts its model transaction while lazy profile binding pauses native preparation")
            store.nativeProfileBindingReady = true; store.scheduleNativePages(); await settle()
            check(source.loads.count == 1 && source.loads.first?.url == target && source.loads.first?.userInitiated == true &&
                  source.loads.first?.onlyIfInitial == false && source.loads.first?.binding.tabID == id,
                  "Resuming the exact \(isPrivate ? "private" : "normal") profile delivers the pending explicit URL once with its user intent")
            store.scheduleNativePages(); await settle()
            check(source.loads.count == 1,"A completed deferred explicit request cannot replay on subsequent preparation")
        }
        do {
            let (store,source,id) = try setup("pending-attachment-aba"); defer { store.shutdown() }
            var pause = true
            let subscription = store.$session.sink { session in
                if pause,session.spaces.flatMap(\.tabs).contains(where: { $0.id == id && !$0.url.isEmpty }) {
                    pause = false; store.nativeProfileBindingReady = false
                }
            }
            defer { subscription.cancel() }
            store.showCommand(); store.navigate("https://pending.example/")
            store.detachPageSource(); try store.attachPageSource(source,ownerID:source.ownerID)
            store.nativeProfileBindingReady = true; store.scheduleNativePages(); await settle()
            check(source.loads.count == 1 && source.loads.first?.userInitiated == false && source.loads.first?.onlyIfInitial == true,
                  "Reattaching the same source revokes the old explicit intent and only restores the saved target")
        }
        do {
            let (store,source,id) = try setup("pending-selection-aba"); defer { store.shutdown() }
            var pause = true
            let subscription = store.$session.sink { session in
                if pause,session.spaces.flatMap(\.tabs).contains(where: { $0.id == id && !$0.url.isEmpty }) {
                    pause = false; store.nativeProfileBindingReady = false
                }
            }
            defer { subscription.cancel() }
            store.showCommand(); store.navigate("https://pending.example/")
            let other = store.newTab(); store.select(id)
            store.nativeProfileBindingReady = true; store.scheduleNativePages(); await settle()
            check(other != id && source.loads.count == 1 && source.loads.first?.userInitiated == false,
                  "Selecting away and back cannot restore an earlier explicit request's user intent")
        }
        do {
            let (store,source,id) = try setup("entry"); defer { store.shutdown() }
            store.update(id) { $0.pinned = true; $0.favorite = true; $0.homeURL = "https://home.example/"; $0.pinnedTitle = "Pinned name"; $0.customTitle = "Manual name"; $0.folder = "Docs" }
            store.showCommand(); store.navigate("https://typed.example/path?q=1")
            let first = source.loads.first
            check(first?.binding.tabID == id && first?.binding.context.ownerID == source.ownerID &&
                  first?.binding.context.profileID == BrowserProfile.defaultID && first?.binding.context.isPrivate == true &&
                  first?.url == "https://typed.example/path?q=1" && first?.userInitiated == true && first?.onlyIfInitial == false,
                  "Address entry loads the exact native tab, owner, profile and private scope")
            check(!store.commandVisible && store.views.isEmpty && store.tab(id)?.url == "https://typed.example/path?q=1",
                  "Accepted native entry dismisses the command and updates the saved target without WebKit")
            let value = store.tab(id)!
            check(value.pinned && value.favorite == true && value.homeURL == "https://home.example/" && value.pinnedTitle == "Pinned name" &&
                  value.customTitle == "Manual name" && value.folder == "Docs",
                  "Native entry preserves manual titles, pin home, favorites and folders")
            source.commit(id,url:"https://redirect.example/final",title:"Committed title")
            check(store.tab(id)?.url == "https://redirect.example/final" && store.tab(id)?.title == "Committed title" && store.tab(id)?.customTitle == "Manual name",
                  "Committed metadata can replace the typed target while preserving custom titles")
            store.showCommand(); store.navigate("second.example/next"); await settle()
            check(source.loads.count == 2 && source.loads.last?.url == "https://second.example/next",
                  "A subsequent explicit URL entry navigates again after initial loading")
            store.showCommand(new:true); store.navigate("native search words"); await settle()
            check(store.selectedID != id && source.loads.last?.binding.tabID == store.selectedID &&
                  source.loads.last?.url == "https://duckduckgo.com/?q=native%20search%20words" && source.loads.count == 3,
                  "New-tab search resolves through existing address policy and loads only the new native tab")
        }
        do {
            let (store,source,id) = try setup("new-tab"); defer { store.shutdown() }
            let next = store.newTab(url:URL(string:"https://new.example/")); await settle()
            check(source.loads.count == 1 && source.loads.first?.binding.tabID == next && !source.preparedIDs.contains(id),
                  "A URL-bearing new tab loads while the original blank stays renderer-free")
        }
        for input in ["javascript:alert(1)","file:///etc/passwd","mailto:user@example.com","chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html"] {
            let (store,source,id) = try setup("unsafe-entry-"+UUID().uuidString); defer { store.shutdown() }
            store.showCommand(); store.navigate(input); await settle()
            check(source.loads.isEmpty && store.tab(id)?.url == "" && store.commandVisible && store.commandError != nil && store.views.isEmpty,
                  "Address entry retains its rejection of \(input)")
        }
        for target in ["javascript:alert(1)","file:///etc/passwd","mailto:user@example.com"] {
            let (store,source,id) = try setup("unsafe-restore-"+UUID().uuidString,target:target); defer { store.shutdown() }; await settle()
            check(source.loads.isEmpty && store.tab(id)?.url == target && store.message != nil,
                  "A saved \(target) cannot bypass native URL scheme restrictions")
        }
        do {
            let target = "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html"
            let (store,source,_) = try setup("extension",target:target); defer { store.shutdown() }; await settle()
            check(source.loads.first?.url == target,"A native extension page retains its engine URL route")
        }
        for condition in ["source","binding","authority"] {
            let (store,source,id) = try setup("not-ready-"+condition); defer { store.shutdown() }
            if condition == "source" { store.detachPageSource() }
            if condition == "binding" { store.nativeProfileBindingReady = false }
            if condition == "authority" { store.nativeProfileAuthorityValid = false }
            store.showCommand(); store.navigate("https://blocked.example/"); await settle()
            check(source.loads.isEmpty && store.tab(id)?.url == "" && store.commandVisible && store.commandError != nil && store.views.isEmpty,
                  "Entry fails visibly without changing the target when \(condition) is unavailable")
        }
        for mutation in ["detach","profile","target"] {
            let (store,source,id) = try setup("prepare-"+mutation); defer { store.shutdown() }
            source.onPrepare = {
                if mutation == "detach" { store.detachPageSource() }
                if mutation == "profile" { store.nativeProfileBindingReady = false }
                if mutation == "target" { store.update(id) { $0.url = "https://newer.example/" } }
            }
            store.showCommand(); store.navigate("https://stale.example/")
            check(source.loads.isEmpty && store.tab(id)?.url == (mutation == "target" ? "https://newer.example/" : "") && store.commandError != nil,
                  "A \(mutation) change during preparation prevents stale loading and saved-model writes")
        }
        do {
            let (store,source,id) = try setup("load-detach"); defer { store.shutdown() }
            source.onLoad = { store.detachPageSource(); store.update(id) { $0.url = "https://replacement.example/" } }
            store.showCommand(); store.navigate("https://started.example/")
            check(store.tab(id)?.url == "https://replacement.example/" && store.commandError != nil && store.views.isEmpty,
                  "Load reentrancy cannot overwrite the replacement model or claim command success")
        }
        do {
            let (store,source,id) = try setup("before-load-detach"); defer { store.shutdown() }
            source.onBeforeLoad = { store.detachPageSource(); store.update(id) { $0.url = "https://replacement.example/" } }
            store.showCommand(); store.navigate("https://must-not-start.example/")
            check(source.loads.isEmpty && store.tab(id)?.url == "https://replacement.example/" && store.commandError != nil,
                  "The final model fence prevents loading when the attachment changes inside source resolution")
        }
        do {
            let (store,source,id) = try setup("load-refused"); defer { store.shutdown() }; source.acceptsLoad = false
            store.showCommand(); store.navigate("https://refused.example/")
            check(store.tab(id)?.url == "" && store.commandVisible && store.commandError != nil && source.loads.isEmpty,
                  "Refused loading preserves the previous saved target and keeps the command available")
        }
        do {
            let (store,source,id) = try setup("new-tab-refusal-retry",target:"https://original.example/"); defer { store.shutdown() }
            source.acceptsLoad = false
            store.showCommand(new:true); store.navigate("https://refused.example/")
            source.acceptsLoad = true; store.navigate("https://retry.example/")
            check(store.tab(id)?.url == "https://original.example/" && store.selectedID != id && store.space.tabs.count == 2 &&
                  store.selectedTab?.url == "https://retry.example/" && source.loads.count == 1 &&
                  source.loads.first?.binding.tabID == store.selectedID,
                  "Retrying a refused new-tab command preserves its new-tab intent and original page")
        }
        do {
            let (store,source,id) = try setup("newer-command-reentry"); defer { store.shutdown() }
            source.onPrepare = {
                store.showCommand(new:true); store.navigate("https://newer.example/")
            }
            store.showCommand(); store.navigate("https://older.example/")
            check(store.selectedID != id && store.selectedTab?.url == "https://newer.example/" &&
                  source.loads.count == 1 && source.loads.first?.url == "https://newer.example/" &&
                  !store.commandVisible && store.commandError == nil,
                  "An older reentrant failure cannot reopen its command or overwrite the newer successful command")
        }
        for active in [true,false] {
            let (store,source,originalID) = try setup("public-url-durable-"+String(active),isPrivate:false); defer { store.shutdown() }
            var background = Space(name:"Background"); background.profileID = BrowserProfile.defaultID
            if !active { store.session.spaces.append(background) }
            store.flush()
            let target = active ? "https://public-active.example/" : "https://public-background.example/"
            var durableAtPublication = false
            let subscription = store.$session.sink { proposed in
                guard let tab = proposed.spaces.flatMap(\.tabs).first(where: { $0.url == target }) else { return }
                let saved = try? MetadataStore(url:store.sessionURL,key:key).load(BrowserDocument.self)
                durableAtPublication = saved?.session.spaces.flatMap(\.tabs).contains(where: { $0.id == tab.id && $0.url == target }) == true
            }
            defer { subscription.cancel() }
            let id = store.newTab(url:URL(string:target),in:active ? nil : background.id,activate:active)
            await settle()
            check(durableAtPublication && store.tab(id)?.url == target &&
                  (active ? (store.selectedID == id && source.loads.last?.url == target) : (store.selectedID == originalID && source.loads.isEmpty)),
                  "Public \(active ? "active" : "background") native URL tabs are durable before publication and native allocation")
        }
        for active in [true,false] {
            let (store,source,originalID) = try setup("public-url-failed-"+String(active),isPrivate:false); defer { store.shutdown() }
            var background = Space(name:"Background"); background.profileID = BrowserProfile.defaultID
            if !active { store.session.spaces.append(background) }
            store.flush(); let oldBytes = try Data(contentsOf:store.sessionURL),oldIDs = store.session.spaces.flatMap(\.tabs).map(\.id)
            let blocked = root.appendingPathComponent("public-url-write-destination-"+String(active),isDirectory:true)
            try files.createDirectory(at:blocked,withIntermediateDirectories:true); store.vault = MetadataStore(url:blocked,key:key)
            _ = store.newTab(url:URL(string:"https://must-not-publish.example/"),in:active ? nil : background.id,activate:active)
            let unchanged = try Data(contentsOf:store.sessionURL)
            check(store.session.spaces.flatMap(\.tabs).map(\.id) == oldIDs && store.selectedID == originalID &&
                  source.preparedIDs.isEmpty && source.loads.isEmpty && store.message != nil && unchanged == oldBytes,
                  "A failed public \(active ? "active" : "background") URL write preserves model, selection and disk without native allocation")
        }
        do {
            let (store,source,id) = try setup("authority-publication-aba",isPrivate:false); defer { store.shutdown() }
            store.flush(); var withdraw = true
            let subscription = store.$session.sink { proposed in
                if withdraw,proposed.spaces.flatMap(\.tabs).contains(where: { $0.id == id && $0.url == "https://revoked.example/" }) {
                    withdraw = false; store.nativeProfileAuthorityValid = false; store.nativeProfileAuthorityValid = true
                }
            }
            defer { subscription.cancel() }
            store.showCommand(); store.navigate("https://revoked.example/"); await settle()
            let saved = try MetadataStore(url:store.sessionURL,key:key).load(BrowserDocument.self)
            check(source.loads.isEmpty && source.preparedIDs.isEmpty && store.tab(id)?.url == "" &&
                  saved?.session.spaces.flatMap(\.tabs).first(where: { $0.id == id })?.url == "" && store.commandError != nil,
                  "Authority withdrawn and restored during publication cannot revive the not-yet-stored URL intent")
        }
        do {
            let (store,source,id) = try setup("authority-issued-aba"); defer { store.shutdown() }
            source.onLoad = { store.nativeProfileAuthorityValid = false; store.nativeProfileAuthorityValid = true }
            store.showCommand(); store.navigate("https://already-issued.example/")
            store.scheduleNativePages(); await settle()
            check(source.loads.count == 1 && store.tab(id)?.url == "https://already-issued.example/" && store.commandError != nil,
                  "An irrevocably issued URL survives authority loss without rollback, replay or stale success UI")
        }
        do {
            let (store,source,id) = try setup("failed-new-tab-recoverable",target:"https://original.example/"); defer { store.shutdown() }
            source.acceptsLoad = false
            store.showCommand(new:true); store.navigate("https://recoverable.example/")
            let physical = source.preparedIDs
            check(!physical.isEmpty && physical.allSatisfy({ store.tab($0) != nil }) && store.tab(id)?.url == "https://original.example/" &&
                  store.commandVisible && store.commandError != nil,
                  "A refused newly allocated native page keeps a recoverable model until physical retirement is confirmed")
        }
        do {
            let store = BrowserStore(pageEngine:.chromium,dataRoot:root.appendingPathComponent("manager-real-binder"),keyProvider:{_ in key})
            let id = store.selectedID!
            store.update(id) { $0.url = "https://original.example/" }; store.flush()
            let source = NativeURLBoundary(isPrivate:false),runtime = NativeURLBindingRuntime(source:source)
            let coordinator = BrowserProfileBindings(runtime:runtime)
            defer { coordinator.stop(); store.shutdown() }
            try coordinator.register(store:store,ownerID:source.ownerID)
            for _ in 0..<500 {
                if store.nativeProfileBindingReady && store.pageSource != nil { break }
                try? await Task.sleep(for:.milliseconds(2))
            }
            await settle()
            let before = source.loads.count
            let attachment = store.pageSourceAttachmentID!
            let accepted = store.browseNativeExtensionURL(URL(string:"https://chromewebstore.google.com/")!,
                profileID:BrowserProfile.defaultID,source:source,attachmentID:attachment,ownerID:source.ownerID,
                isCurrent:{ store.nativeProfileAuthorityValid && store.savingEnabled })
            await settle()
            check(accepted && store.selectedID != id && store.tab(id)?.url == "https://original.example/" &&
                  store.selectedTab?.url == "https://chromewebstore.google.com/" && source.loads.count == before+1 &&
                  source.loads.last?.url == "https://chromewebstore.google.com/" && source.loads.last?.userInitiated == true && runtime.binds.count == 1,
                  "Manager browsing uses one atomic URL transaction through the actual lazy profile coordinator")
            let optionsURL=URL(string:"chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html?mode=advanced#filters")!
            let optionsAccepted=store.browseNativeExtensionURL(optionsURL,profileID:BrowserProfile.defaultID,
                source:source,attachmentID:attachment,ownerID:source.ownerID,
                isCurrent:{store.nativeProfileAuthorityValid && store.savingEnabled})
            await settle()
            check(optionsAccepted && source.loads.count==before+2 && source.loads.last?.url==optionsURL.absoluteString &&
                  source.loads.last?.binding.context.profileID==BrowserProfile.defaultID && source.loads.last?.userInitiated==true &&
                  store.selectedTab?.url==optionsURL.absoluteString && runtime.binds.count==1,
                  "Native extension options use the real profile coordinator and preserve the exact resource URL in the original profile")
            let beforeRevocation=source.loads.count
            check(!store.browseNativeExtensionURL(optionsURL,profileID:BrowserProfile.defaultID,source:source,
                  attachmentID:attachment,ownerID:source.ownerID,isCurrent:{false}) && source.loads.count==beforeRevocation,
                  "Revoking the captured manager authority prevents an options page from reaching the native source")
        }
        print("\(checks) checks; \(failures) failures"); exit(failures == 0 ? 0 : 1)
    }
}
