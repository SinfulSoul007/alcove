import AppKit
import CryptoKit
import BrowserCore

/// Real app/store/wrapper, controlled vendor boundary. No vendor runtime loads.
@MainActor private final class FindBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView()
    let context: PageContext
    var document = UUID()
    var available = true
    var requests: [(String, Bool)] = []
    var replies: [@MainActor (Int, Int, Bool) -> Void] = []
    var stops = 0
    var onDocumentRead: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    // Independently declared so this fixture compiles before protocol additions.
    var findDocumentID: UUID? {
        let action = onDocumentRead; onDocumentRead = nil; action?()
        return available ? document : nil
    }
    func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
              completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        guard available, document == expectedDocument, context == expectedContext else { return false }
        requests.append((query, backwards)); replies.append(completion); return true
    }
    func stopFinding(expectedDocument: UUID, expectedContext: PageContext) -> Bool {
        guard available, document == expectedDocument, context == expectedContext else { return false }
        stops += 1; return true
    }
}
@MainActor private final class FindBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: FindBoundaryPage
    var binding: StoredPageBinding
    var presentationVersion: UInt64 = 0
    var current = true
    var callbacks: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID, pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = FindBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && ownerID == self.ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page, metadata: BrowserPageMetadata(title: "Find document", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && binding == self.binding && binding.context == page.context }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); callbacks[token] = callback; return token
    }
    func removeObserver(_ token: UUID) { callbacks.removeValue(forKey: token) }
    func refresh() {}
    func emit() { for callback in Array(callbacks.values) { callback(binding, .state) } }
}
private enum FindCheckError: Error { case missingWindow, focusTimeout }
@main struct BrowserPageFindChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside qualified disposable runner\n", stderr); exit(78) }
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
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 {
                if NSApp.isRunning && NSApp.isActive && window.isVisible && NSApp.keyWindow === window { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            print("FOCUS_PRECONDITION", NSApp.isRunning, NSApp.isActive, window.isVisible, NSApp.keyWindow === window)
            throw FindCheckError.focusTimeout
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-find-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        let formerMenu = NSApp.mainMenu, formerWindowsMenu = NSApp.windowsMenu
        let app = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer {
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll()
            NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
        }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }), let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw FindCheckError.missingWindow }
        let source = FindBoundarySource(tabID: normal.store.selectedID!, isPrivate: false)
        let privateSource = FindBoundarySource(tabID: privateEntry.store.selectedID!, isPrivate: true)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try await focus(normal.window)
        let menu = NSMenuItem(title: "Find in Page…", action: #selector(AppDelegate.find), keyEquivalent: "f")
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium, "Find begins in actual registered native window with no WK page")
        check(app.validateMenuItem(menu), "Find menu permits the owned native Chromium page")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
        check(NSApp.mainMenu?.performKeyEquivalent(with: event) == true && normal.store.findVisible, "Actual Cmd-F opens Find for a native Chromium page")
        app.find(); normal.store.findText = "needle"
        check(source.page.requests.count == 1 && source.page.requests.last?.0 == "needle", "Typing a native Find query starts real backend search")
        source.page.replies.last?(3, 1, false)
        check(normal.store.findResult == "1 of 3", "Native progressive match count and active ordinal reach Find UI state")
        normal.store.findNext(); source.page.replies.last?(3, 2, true)
        check(source.page.requests.last?.1 == false && normal.store.findResult == "2 of 3", "Next match advances forward and reports its ordinal")
        normal.store.findNext(backwards: true); source.page.replies.last?(3, 1, true)
        check(source.page.requests.last?.1 == true && normal.store.findResult == "1 of 3", "Previous match searches backwards")
        let oldReply = source.page.replies.last
        normal.store.findText = "missing"; oldReply?(99, 99, true)
        check(normal.store.findResult.isEmpty, "An obsolete query callback cannot publish a previous match count")
        source.page.replies.last?(0, 0, true)
        check(normal.store.findResult == "No matches", "A completed native search with no matches reports no matches")
        let beforeClear = source.page.stops; normal.store.findText = ""
        check(source.page.stops == beforeClear + 1 && normal.store.findResult.isEmpty, "Clearing native Find removes highlights and result state")
        normal.store.findText = "again"; let closeReply = source.page.replies.last
        let beforeClose = source.page.stops; normal.store.findVisible = false; closeReply?(7, 2, true)
        check(source.page.stops == beforeClose + 1 && normal.store.findResult.isEmpty, "Closing native Find stops original document search and fences late callbacks")
        app.find(); normal.store.findNext(); let committedReply = source.page.replies.last
        source.page.document = UUID(); source.emit(); committedReply?(10, 2, true)
        check(normal.store.findResult.isEmpty, "Document navigation fences the old native match result")
        normal.store.findVisible = false; app.find(); normal.store.findNext()
        let beforePrivate = source.page.requests.count
        try await focus(privateEntry.window); app.find(); privateEntry.store.findText = "private-only"
        check(privateSource.page.requests.last?.0 == "private-only" && source.page.requests.count == beforePrivate, "Private window Find stays on its original profile and page")
        privateSource.page.replies.last?(1, 1, true)
        check(privateEntry.store.findResult == "1 of 1" && normal.store.findResult.isEmpty, "Private match counts remain scoped to the requesting window")
        let privateRequests = privateSource.page.requests.count
        privateEntry.store.clearingProfileID = BrowserProfile.defaultID
        check(!app.validateMenuItem(menu), "Profile data operations revoke native Find menu authority")
        privateEntry.store.findNext()
        check(privateSource.page.requests.count == privateRequests, "Retained Find controls cannot bypass revoked native profile authority")
        privateEntry.store.clearingProfileID = nil; privateEntry.store.findVisible = false
        app.find(); privateEntry.store.findText = "replace"
        let replacedReply = privateSource.page.replies.last
        privateSource.binding = StoredPageBinding(tabID: privateSource.binding.tabID, context: privateSource.binding.context)
        replacedReply?(12, 3, true)
        check(privateEntry.store.findResult.isEmpty, "Replaced stored-page generation rejects stale native match data")
        privateEntry.store.findVisible = false
        privateSource.page.available = false
        check(!app.validateMenuItem(menu), "Native page without Find capability disables the menu")
        check(normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil, "Find creates no WebKit pages or profile stores")
        print("\(checks) browser Find checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
