import AppKit
import SwiftUI
import CryptoKit
import BrowserCore

/// The application, BrowserStore and generation wrapper are real. Only the
/// vendor page/source boundary is controlled; no vendor runtime is loaded.
@MainActor private final class AudioBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView()
    let context: PageContext
    var available = true
    var audible = true, muted = false
    var audioReads = 0
    var writes: [Bool] = []
    var onAudioRead: (() -> Void)?
    var onCommandInspection: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    // Independently declared so the fixture compiles before protocol additions.
    var tabAudioState: (audible: Bool, muted: Bool)? {
        audioReads += 1
        let callback = onAudioRead; onAudioRead = nil; callback?()
        return available ? (audible, muted) : nil
    }
    func setTabMuted(_ muted: Bool, expectedContext: PageContext, validating: @MainActor () -> Bool) -> Bool {
        let callback = onCommandInspection; onCommandInspection = nil; callback?()
        guard available, expectedContext == context, validating() else { return false }
        self.muted = muted; writes.append(muted); return true
    }
}

@MainActor private final class AudioBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID()
    let isPrivate: Bool
    var presentationVersion: UInt64 = 0
    var current = true
    var bindings: [UUID: StoredPageBinding] = [:]
    var pages: [UUID: AudioBoundaryPage] = [:]
    private var identities: [UUID: NSObject] = [:]
    var callbacks: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    var onCurrentRead: (() -> Void)?
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate; _ = add(tabID)
    }
    @discardableResult func add(_ tabID: UUID) -> AudioBoundaryPage {
        let pageIdentity = NSObject()
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
                                  pageID: ObjectIdentifier(pageIdentity), isPrivate: isPrivate)
        identities[tabID] = pageIdentity
        let page = AudioBoundaryPage(context)
        pages[tabID] = page; bindings[tabID] = StoredPageBinding(tabID: tabID, context: context)
        return page
    }
    func replaceGeneration(_ tabID: UUID) {
        guard let binding = bindings[tabID] else { return }
        bindings[tabID] = StoredPageBinding(tabID: tabID, context: binding.context)
        presentationVersion &+= 1
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && ownerID == self.ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        guard let binding = bindings[tabID], binding.context.profileID == profileID else { return .unavailable }
        return current ? .prepared(binding) : .unavailable
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), let binding = bindings[tabID], binding.context.profileID == profileID,
              let page = pages[tabID] else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: "Native audio", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool {
        let callback = onCurrentRead; onCurrentRead = nil; callback?()
        return current && bindings[binding.tabID] == binding && pages[binding.tabID]?.context == binding.context
    }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); callbacks[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { callbacks.removeValue(forKey: token) }
    func refresh() { for binding in bindings.values { emit(binding) } }
    func emit(_ binding: StoredPageBinding) {
        for callback in Array(callbacks.values) { callback(binding, .state) }
    }
}

private enum AudioCheckError: Error { case missingWindow }

@main struct BrowserTabAudioChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78)
        }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: \(error)"); exit(1) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name)
        }
        /// The real sidebar context-menu target is absent on baseline. Use its
        /// Objective-C entry to keep this RED fixture production-change-free.
        func toggle(_ store: BrowserStore, _ tabID: UUID) -> Bool {
            let selector = NSSelectorFromString("toggleTabMuted:")
            guard store.responds(to: selector), let implementation = store.method(for: selector) else { return false }
            typealias Invoke = @convention(c) (AnyObject, Selector, NSUUID) -> Bool
            return unsafeBitCast(implementation, to: Invoke.self)(store, selector, tabID as NSUUID)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-tab-audio-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        let formerMenu = NSApp.mainMenu, formerWindowsMenu = NSApp.windowsMenu
        let app = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer {
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll()
            NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
        }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true)
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }),
              let normalID = normal.store.selectedID, let privateID = privateEntry.store.selectedID else {
            throw AudioCheckError.missingWindow
        }
        let normalSource = AudioBoundarySource(tabID: normalID, isPrivate: false)
        let privateSource = AudioBoundarySource(tabID: privateID, isPrivate: true)
        try normal.store.attachPageSource(normalSource, ownerID: normalSource.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        let normalPage = normalSource.pages[normalID]!, privatePage = privateSource.pages[privateID]!
        check(toggle(normal.store, normalID) && normalPage.muted && normalPage.writes == [true],
              "Sidebar mute command reaches the owned native Chromium page")
        normalSource.emit(normalSource.bindings[normalID]!)
        check(toggle(normal.store, normalID) && !normalPage.muted && normalPage.writes == [true, false],
              "The same native page can be unmuted without pausing playback")
        check(toggle(privateEntry.store, privateID) && privatePage.muted && !normalPage.muted,
              "Private-window mute changes only its own native page")
        let backgroundTab = BrowserCore.Tab(title: "Background audio", url: "https://background-audio.invalid")
        normal.store.session.spaces[normal.store.spaceIndex].tabs.append(backgroundTab)
        let background = normalSource.add(backgroundTab.id)
        normalSource.emit(normalSource.bindings[backgroundTab.id]!)
        let selection = normal.store.selectedID
        check(toggle(normal.store, backgroundTab.id) && background.muted && normal.store.selectedID == selection,
              "A sidebar command mutes its background tab without selecting another page")
        let normalWrites = normalPage.writes.count
        check(!toggle(normal.store, privateID) && privatePage.writes.count == 1 && normalPage.writes.count == normalWrites,
              "A normal-window control cannot mute a private-window tab")
        normal.store.clearingProfileID = BrowserProfile.defaultID
        check(!toggle(normal.store, normalID) && normalPage.writes.count == normalWrites,
              "Profile data operations revoke native mute authority")
        normal.store.clearingProfileID = nil
        normalSource.current = false
        check(!toggle(normal.store, normalID) && normalPage.writes.count == normalWrites,
              "A retired native source receives no mute command")
        normalSource.current = true
        normalPage.available = false
        check(!toggle(normal.store, normalID) && normalPage.writes.count == normalWrites,
              "A backend without native audio capability receives no mute write")
        normalPage.available = true
        normalPage.onCommandInspection = { normalSource.replaceGeneration(normalID) }
        check(!toggle(normal.store, normalID) && normalPage.writes.count == normalWrites,
              "Generation replacement during command inspection blocks the original native mute")
        normalPage.onCommandInspection = nil
        normalPage.onCommandInspection = { normal.store.clearingProfileID = BrowserProfile.defaultID }
        check(!toggle(normal.store, normalID) && normalPage.writes.count == normalWrites,
              "Profile revocation during native command inspection blocks the mute write")
        normal.store.clearingProfileID = nil; normalPage.onCommandInspection = nil
        let reads = normalPage.audioReads
        var notificationAccepted = false
        EngineNativeEvents.perform { notificationAccepted = toggle(normal.store, normalID) }
        check(!notificationAccepted && normalPage.writes.count == normalWrites && normalPage.audioReads == reads,
              "Synchronous native notification delivery cannot query or mutate tab audio")
        let rowReads = normalPage.audioReads
        let host = NSHostingView(rootView: SidebarTabRow(tab: normal.store.tab(normalID)!,
            spaceID: normal.store.space.id, store: normal.store, theme: normal.store.activeTheme,
            appearance: normal.store.appearance, motion: nil))
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        host.layoutSubtreeIfNeeded(); host.layoutSubtreeIfNeeded()
        check(normalPage.audioReads == rowReads,
              "Sidebar row rendering reads cached audio state without native audio queries")
        normalSource.emit(normalSource.bindings[normalID]!)
        check(toggle(normal.store, normalID) && normalPage.writes.count == normalWrites + 1,
              "A current audio callback restores usable controls after the scope is available")
        check(normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Native mute commands allocate no fallback WebKit pages or website stores")
        normal.store.isShuttingDown = true
        let finalWrites = normalPage.writes.count
        check(!toggle(normal.store, normalID) && normalPage.writes.count == finalWrites,
              "Shutdown revokes retained native mute controls")
        print("\(checks) browser tab audio checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
