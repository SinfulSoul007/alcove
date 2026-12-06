import AppKit
import BrowserCore
import CryptoKit

/// Real owner, encrypted writer, native root, and AppDelegate composition;
/// only the SDK-facing window/page surface is controlled. No vendor runtime.
@MainActor private final class AdoptionFixtureWindows: BrowserPrimaryWindowProviding {
    @MainActor final class Entry {
        let store: BrowserStore, callbacks: BrowserPrimaryWindowCallbacks
        var root: BrowserNativeWindowHost?
        var observation: NSObjectProtocol?
        var closed = false
        init(_ store: BrowserStore, _ callbacks: BrowserPrimaryWindowCallbacks) { self.store = store; self.callbacks = callbacks }
    }
    let engine = BrowserPageEngine.chromium, ownerID = UUID()
    var entries: [NSWindow: Entry] = [:]
    var reserved: (NSWindow, BrowserStore)?
    var shouldCancelClose = false
    var nativeDelegate: AdoptionFixtureDelegate!
    init() {
        nativeDelegate = AdoptionFixtureDelegate { [weak self] window in
            guard let self, let entry = entries[window] else { return false }
            return entry.callbacks.shouldClose(window) && !shouldCancelClose
        }
    }
    func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.delegate = nativeDelegate
        return window
    }
    func createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow {
        let window: NSWindow
        if let next = reserved { guard next.1 === store else { throw BrowserPrimaryWindowError.registration }; window = next.0; reserved = nil }
        else { window = makeWindow() }
        let entry = Entry(store, callbacks); entries[window] = entry
        entry.observation = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak entry] _ in
            MainActor.assumeIsolated { entry?.closed = true; entry?.callbacks.changed(window, .closed) }
        }
        try callbacks.register(window)
        entry.root = try BrowserNativeWindowHost(window: window, container: window.contentView!, ownerID: ownerID, store: store, updates: updates)
        return window
    }
    func owns(_ window: NSWindow, store: BrowserStore) -> Bool { entries[window].map { $0.store === store && !$0.closed } ?? false }
    func canPresent(_ window: NSWindow, store: BrowserStore) -> Bool { owns(window, store: store) && entries[window]?.root?.isMounted == true }
    func hasConfirmedClose(_ window: NSWindow) -> Bool { entries[window]?.closed == true }
    func retireWindow(_ window: NSWindow) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        entry.root?.unmount(); if let token = entry.observation { NotificationCenter.default.removeObserver(token) }
    }
    func shutdown() { for window in Array(entries.keys) { retireWindow(window) } }
}
@MainActor private final class AdoptionFixtureDelegate: NSObject, NSWindowDelegate {
    let shouldClose: @MainActor (NSWindow) -> Bool
    init(_ shouldClose: @escaping @MainActor (NSWindow) -> Bool) { self.shouldClose = shouldClose }
    func windowShouldClose(_ sender: NSWindow) -> Bool { EngineNativeEvents.perform { shouldClose(sender) } }
}
@MainActor private final class AdoptionPageSource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let inner: SourceFixture
    var selections = 0, preparations = 0, loads = 0
    init(tabID: UUID, profileID: UUID, isPrivate: Bool, ownerID: UUID = UUID()) { inner = SourceFixture(tabID: tabID, profileID: profileID, isPrivate: isPrivate, ownerID: ownerID) }
    var isPrivate: Bool { inner.isPrivate }
    var ownerID: UUID { inner.ownerID }
    var binding: StoredPageBinding { inner.binding }
    var page: SourceFixturePage { inner.page }
    var presentationVersion: UInt64 { inner.presentationVersion }
    func hasOwner(_ ownerID: UUID) -> Bool { inner.hasOwner(ownerID) }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation { inner.pageLocation(tabID: tabID, profileID: profileID) }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? { inner.resolve(tabID: tabID, profileID: profileID, ownerID: ownerID) }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { inner.isCurrent(binding) }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { inner.observe(callback) }
    func removeObserver(_ token: UUID) { inner.removeObserver(token) }
    func refresh() { inner.refresh() }
    func presentation(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPagePresentation? { inner.presentation(tabID: tabID, profileID: profileID, ownerID: ownerID) }
    func selectPage(_ binding: StoredPageBinding) -> Bool { selections += 1; return inner.isCurrent(binding) }
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding { preparations += 1; return inner.binding }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool, validating: @MainActor () -> Bool) -> Bool { loads += 1; return false }
}

@main struct BrowserNativeWindowAdoptionChecks {
    @MainActor static func main() async {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        do { try await run() } catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-native-adoption-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), windows = AdoptionFixtureWindows()
        let host = AppDelegate(primaryWindows: windows, makeStore: { privateMode, engine in
            let store = BrowserStore(isPrivate: privateMode, pageEngine: engine, dataRoot: root, keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            return store
        })
        defer { host.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        let owner = host.ensureNormalOwner(), original = try owner.acquirePrimaryStore(focus: false, claimSelection: false)
        let parent = try host.makePrimaryWindow(original.store, owner: owner, lease: original.lease)
        let supplied = windows.makeWindow(), content = supplied.contentView, delegate = supplied.delegate
        defer { parent.close(); supplied.close() }
        let controller = BrowserNativeWindowAdoption(host: host)
        let request = BrowserNativeWindowAdoptionRequest(window: supplied,
            key: EngineProfileKey(storageID: BrowserProfile.defaultID, isPrivate: false), compact: false,
            isCurrent: { true }, prepare: { store, binding in
                guard binding.profileID == BrowserProfile.defaultID && binding.key.storageID == BrowserProfile.defaultID else { throw BrowserPrimaryWindowError.registration }
                windows.reserved = (supplied, store)
            })
        var adopted: NSWindow?
        do { adopted = try controller.adopt(request) } catch {}
        check(adopted === supplied && host.windows[supplied] != nil && host.primaryOwners[supplied] === owner,
              "Engine-created normal host joins the existing Alcove owner with the exact supplied window")
        check(adopted.map { host.canPresentPrimaryWindow($0) } == true && supplied.contentView === content && supplied.delegate === delegate,
              "Adoption mounts Alcove UI while retaining the native window content and delegate")
        if let child = host.windows[supplied] {
            host.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: parent))
            check(!owner.isClosed && !owner.store.isShuttingDown && host.windows[supplied] === child && owner.leaseCount == 1,
                  "The adopted child keeps its original durable writer after the parent closes")
            windows.shouldCancelClose = true; supplied.performClose(nil)
            check(host.windows[supplied] === child && host.primaryOwners[supplied] === owner && windows.canPresent(supplied, store: child),
                  "Cancelled native close preserves the same mounted child and primary lease")
        } else {
            check(false, "The adopted child keeps its original durable writer after the parent closes")
            check(false, "Cancelled native close preserves the same mounted child and primary lease")
        }

        if let child = host.windows[supplied] {
            let value = BrowserCore.Tab(title: "Engine-owned form", url: "https://native.example/form")
            let native = AdoptionPageSource(tabID: value.id, profileID: BrowserProfile.defaultID, isPrivate: false, ownerID: windows.ownerID)
            try child.attachPageSource(native, ownerID: native.ownerID)
            _ = try child.importNativeWindowPage(value, profileID: BrowserProfile.defaultID, source: native, ownerID: native.ownerID, selected: true, bind: { _ in native.binding })
            let disk = try MetadataStore(url: owner.store.sessionURL, key: key).load(BrowserDocument.self)
            check(disk?.session.spaces.flatMap(\.tabs).contains(where: { $0.id == value.id && $0.url == value.url }) == true && child.pagePresentation(forTabID: value.id) != nil,
                  "Normal native import commits its actual tab to the existing encrypted writer")
            let retry = try child.importNativeWindowPage(value, profileID: BrowserProfile.defaultID, source: native, ownerID: native.ownerID, selected: false, bind: { _ in native.binding })
            check(retry == native.binding && child.session.spaces.flatMap(\.tabs).filter { $0.id == value.id }.count == 1,
                  "Retrying an existing native import keeps one tab and the same live identity")
        } else {
            check(false, "Normal native import commits its actual tab to the existing encrypted writer")
            check(false, "Retrying an existing native import keeps one tab and the same live identity")
        }
        let privateWindow = windows.makeWindow(), privateStorage = UUID()
        defer { privateWindow.close() }
        var suppliedPrivateBinding: EngineWindowBinding?
        let privateRequest = BrowserNativeWindowAdoptionRequest(window: privateWindow,
            key: EngineProfileKey(storageID: privateStorage, isPrivate: true), compact: true,
            isCurrent: { true }, prepare: { store, binding in suppliedPrivateBinding = binding; windows.reserved = (privateWindow, store) })
        let privateAdopted = try controller.adopt(privateRequest)
        check(privateAdopted === privateWindow && host.windows[privateWindow]?.isPrivate == true &&
              host.primaryOwners[privateWindow] !== owner && suppliedPrivateBinding?.profileID == BrowserProfile.defaultID &&
              suppliedPrivateBinding?.key == EngineProfileKey(storageID: privateStorage, isPrivate: true),
              "Private adoption keeps the supplied storage key with an independent ephemeral model")
        check(host.primaryOwners[supplied] === owner && owner.leaseCount == 1,
              "A private native child does not acquire or modify the normal writer's leases")

        let imported = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("private"), keyProvider: { _ in key })
        defer { imported.shutdown() }
        let tab = BrowserCore.Tab(title: "Script-written blank", url: "about:blank")
        let source = AdoptionPageSource(tabID: tab.id, profileID: BrowserProfile.defaultID, isPrivate: true)
        try imported.attachPageSource(source, ownerID: source.ownerID)
        var binding: StoredPageBinding?
        do { binding = try imported.importNativeWindowPage(tab, profileID: BrowserProfile.defaultID, source: source, ownerID: source.ownerID, selected: true, bind: { id in
            guard id == tab.id else { throw StoredPageError.invalidTab }; return source.binding
        }) } catch {}
        check(binding == source.binding && imported.tab(tab.id)?.url == "about:blank" && imported.focusedID == tab.id && imported.pagePresentation(forTabID: tab.id) != nil,
              "Script-written about:blank imports as its exact selectable native page rather than a homepage")
        check(imported.views.isEmpty && imported.privateDataStore == nil && source.page.calls.isEmpty,
              "Existing-page import creates no WebKit surface and performs no replacement navigation")
        imported.scheduleNativePages()
        for _ in 0..<12 { try await Task.sleep(for: .milliseconds(5)) }
        check(source.selections > 0 && source.preparations == 0 && source.loads == 0 && imported.tab(tab.id)?.url == "about:blank",
              "Normal preparation selects the existing script-written blank without recreating or loading it")
        let another = BrowserCore.Tab(title: "Wrong scope", url: "https://foreign.example/")
        do {
            _ = try imported.importNativeWindowPage(another, profileID: UUID(), source: source, ownerID: source.ownerID, selected: true, bind: { _ in source.binding })
            check(false, "Cross-profile native import cannot publish a tab model")
        } catch { check(imported.tab(another.id) == nil, "Cross-profile native import cannot publish a tab model") }
        print("\(checks) composed native-window adoption checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
