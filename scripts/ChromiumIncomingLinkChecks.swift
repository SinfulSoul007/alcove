import AppKit
import CryptoKit
import BrowserCore

/// AppDelegate/owner/store are production objects. Only native windows/pages
/// are controlled; the executable requires the normal disposable runtime guard.
@MainActor private final class IncomingPageBoundary: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let isPrivate = false, ownerID = UUID()
    var presentationVersion: UInt64 = 0
    private var records: [UUID: (StoredPageBinding, SourceFixturePage, NSObject)] = [:]
    private var initial: Set<UUID> = []
    var loads: [(UUID, String)] = []
    func hasOwner(_ ownerID: UUID) -> Bool { ownerID == self.ownerID }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard ownerID == self.ownerID, let record = records[tabID], record.0.context.profileID == profileID else { return nil }
        return BrowserBoundPage(binding: record.0, backend: record.1, metadata: BrowserPageMetadata(title: "", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { records[binding.tabID]?.0 == binding }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { UUID() }
    func removeObserver(_ token: UUID) {}
    func refresh() {}
    func preparePage(tabID: UUID, profileID: UUID, ownerID: UUID) throws -> StoredPageBinding {
        guard hasOwner(ownerID) else { throw StoredPageError.unavailable }
        if let record = records[tabID] {
            guard record.0.context.profileID == profileID else { throw StoredPageError.wrongScope }
            return record.0
        }
        let page = NSObject()
        let context = PageContext(ownerID: ownerID, profileID: profileID, pageID: ObjectIdentifier(page), isPrivate: false)
        let binding = StoredPageBinding(tabID: tabID, context: context)
        records[tabID] = (binding, SourceFixturePage(context), page); return binding
    }
    func loadPageURL(_ binding: StoredPageBinding, url: URL, userInitiated: Bool, onlyIfInitial: Bool, validating: @MainActor () -> Bool) -> Bool {
        guard isCurrent(binding), validating() else { return false }
        if onlyIfInitial && initial.contains(binding.tabID) { return true }
        initial.insert(binding.tabID); loads.append((binding.context.profileID, url.absoluteString)); return true
    }
    func selectPage(_ binding: StoredPageBinding) -> Bool { isCurrent(binding) }
}

@main struct ChromiumIncomingLinkChecks {
    @MainActor static func main() async {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        do { try await run() } catch { print("FAIL: \(error)"); exit(1) }
    }
    @MainActor static func run() async throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        func settle() async { for _ in 0..<12 { try? await Task.sleep(for: .milliseconds(5)) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-incoming-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        var sources: [IncomingPageBoundary] = [], attachmentErrors: [Error] = []
        provider.onCreate = { window in
            guard let store = provider.entries[window]?.store else { return }
            let source = IncomingPageBoundary(); sources.append(source)
            do { try store.attachPageSource(source, ownerID: source.ownerID) } catch { attachmentErrors.append(error) }
        }
        let host = AppDelegate(primaryWindows: provider, makeStore: { privateMode, engine in
            let store = BrowserStore(isPrivate: privateMode, pageEngine: engine, dataRoot: root, keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = true; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer { host.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let owner = host.normalOwner else { throw BrowserWindowOwnerError.closed }
        let store = owner.store
        check(!host.updates.updatesEnabled && host.updateTimer == nil,
              "Native application startup has no WebKit update controller eligibility or periodic timer")
        let initial = URL(string: "https://incoming.example/fresh")!
        host.application(NSApp, open: [initial]); await settle()
        check(store.allQuickPages.isEmpty && store.session.spaces.flatMap(\.tabs).contains(where: { $0.url == initial.absoluteString }) &&
              host.windows.keys.contains(where: host.canPresentPrimaryWindow),
              "Actual incoming-link composition opens a fresh native default in a presentable normal Space")
        check(attachmentErrors.isEmpty && sources.contains(where: { $0.loads.contains(where: { $0.1 == initial.absoluteString }) }),
              "The incoming default target reaches the controlled native page without WebKit")
        let profile = try store.createProfile(name: "Explicit route")
        let target = store.session.spaces.first(where: { $0.effectiveProfileID == profile })!.id
        try store.saveLinkRule(LinkRule(pattern: "/named", destination: .space(target)))
        let beforeNamedQuick = store.allQuickPages.count
        let named = URL(string: "https://incoming.example/named")!
        host.application(NSApp, open: [named]); await settle()
        check(store.session.spaces.first(where: { $0.id == target })?.tabs.contains(where: { $0.url == named.absoluteString }) == true &&
              store.allQuickPages.count == beforeNamedQuick, "Explicit native incoming routes retain their named Space and profile")
        try store.saveLinkRule(LinkRule(pattern: "/quick", destination: .quickBrowse))
        let previousTabs = store.session.spaces.flatMap(\.tabs).map(\.id)
        let previousQuick = store.allQuickPages.count
        host.application(NSApp, open: [URL(string: "https://incoming.example/quick")!]); await settle()
        check(store.allQuickPages.count == previousQuick && store.session.spaces.flatMap(\.tabs).map(\.id) == previousTabs && store.message != nil,
              "An unsupported saved Quick route reports refusal without persisting an invisible page")
        store.awaitingInitialMetadata = true
        let queued = URL(string: "https://incoming.example/queued")!
        host.application(NSApp, open: [queued])
        check(owner.pendingExternalURLs == [queued], "Incoming links retain the existing metadata-startup queue")
        store.awaitingInitialMetadata = false; host.metadataDidLoad(owner); await settle()
        check(owner.pendingExternalURLs.isEmpty && store.allQuickPages.isEmpty && store.session.spaces.flatMap(\.tabs).contains(where: { $0.url == queued.absoluteString }),
              "Queued native incoming links drain into normal Spaces after metadata becomes ready")
        print("\(checks) incoming Chromium checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
