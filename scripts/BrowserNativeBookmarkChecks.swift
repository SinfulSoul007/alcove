import AppKit
import CryptoKit
import BrowserCore

/// Real menus, controller, metadata writer and bookmark-to-Pinned transaction.
/// The native page boundary owns an actual AppKit draft field; no vendor loads.
@MainActor private final class BookmarkBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let context: PageContext
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    let draft = NSTextField(string: "Unsaved native document draft")
    var navigation: [PageNavigationOperation] = []
    init(_ context: PageContext) {
        self.context = context; draft.frame = NSRect(x: 20, y: 20, width: 400, height: 28); view.addSubview(draft)
    }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: true))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        guard expectedContext == context else { return false }; navigation.append(operation); return true
    }
}

@MainActor private final class BookmarkBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: BookmarkBoundaryPage
    var presentationVersion: UInt64 = 0
    var document: UInt64 = 1
    var binding: StoredPageBinding { didSet { presentationVersion &+= 1 } }
    var current = true
    var metadata = BrowserPageMetadata(title: "Committed native title", committedURL: "https://committed.example/document", favicon: nil, progress: 0.4)
    var onResolve: (() -> Void)?
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = BookmarkBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && self.ownerID == ownerID }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? { isCurrent(binding) ? document : nil }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        current && binding.tabID == tabID && binding.context.profileID == profileID ? .prepared(binding) : .unavailable
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), binding.tabID == tabID, binding.context.profileID == profileID else { return nil }
        let original = binding, originalMetadata = metadata
        let callback = onResolve; onResolve = nil; callback?()
        return BrowserBoundPage(binding: original, backend: page, metadata: originalMetadata)
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && self.binding == binding && binding.context == page.context }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { UUID() }
    func removeObserver(_ token: UUID) {}
    func refresh() {}
}

private enum BookmarkCheckError: Error { case missingWindow, missingMenu, focusTimeout }

@main struct BrowserNativeBookmarkChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native checks outside qualified disposable runner\n", stderr); exit(78)
        }
        setbuf(stdout, nil)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) {
            fputs("FAIL: Native bookmark fixture timeout after 90 seconds\n", stderr); fflush(stderr); _exit(124)
        }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: Native bookmark fixture precondition:", error); exit(2) }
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
            throw BookmarkCheckError.focusTimeout
        }
        func item(_ action: Selector, in menu: NSMenu?) -> NSMenuItem? {
            for child in menu?.items ?? [] {
                if child.action == action { return child }
                if let found = item(action, in: child.submenu) { return found }
            }
            return nil
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-bookmark-" + UUID().uuidString)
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
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw BookmarkCheckError.missingWindow }
        let id = normal.store.selectedID!, privateID = privateEntry.store.selectedID!
        normal.store.update(id) { $0.url = "https://provisional.example/uncommitted"; $0.title = "Provisional destination" }
        let alternate = BrowserCore.Tab(title: "Other document", url: "https://other.example/document")
        normal.store.session.spaces[normal.store.spaceIndex].tabs.append(alternate)
        let source = BookmarkBoundarySource(tabID: id, isPrivate: false)
        let privateSource = BookmarkBoundarySource(tabID: privateID, isPrivate: true)
        privateSource.metadata.committedURL = "https://private.example/document"
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try normal.store.commitQuickDocument(normal.store.makeDocument())
        try await focus(normal.window)
        guard let menu = item(#selector(AppDelegate.bookmark), in: NSApp.mainMenu),
              let copyMenu = item(#selector(AppDelegate.copyCurrentURL), in: NSApp.mainMenu) else { throw BookmarkCheckError.missingMenu }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func checkRejectedCopy(_ name: String, _ copy: () -> Bool) {
            let previous = board.string(forType: .string), revision = board.changeCount
            let accepted = copy()
            check(!accepted && previous != nil && board.changeCount == revision && board.string(forType: .string) == previous, name)
        }
        let originalBinding = source.binding, originalTabs = normal.store.space.tabs.map(\.id)
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium,
              "Bookmark starts in an actual registered native page without a WebKit view")
        let beforeMenu = normal.store.library.bookmarks, beforeCiphertext = try Data(contentsOf: normal.store.sessionURL)
        check(app.validateMenuItem(menu), "Bookmark This Page enables an owned committed native website")
        let afterMenuCiphertext = try Data(contentsOf: normal.store.sessionURL)
        check(normal.store.library.bookmarks == beforeMenu && afterMenuCiphertext == beforeCiphertext,
              "Bookmark menu validation never changes saved metadata")
        let shiftedCopy = (copyMenu.keyEquivalent == "C" && copyMenu.keyEquivalentModifierMask == .command) ||
            (copyMenu.keyEquivalent == "c" && copyMenu.keyEquivalentModifierMask == [.command, .shift])
        check(copyMenu.target === app && copyMenu.title == "Copy Current URL" && shiftedCopy && app.validateMenuItem(copyMenu),
              "Copy Current URL has its own Shift-Cmd-C menu action for the focused native page")
        check(normal.store.tab(id)?.url == "https://provisional.example/uncommitted" &&
              app.activeAddressForCopy?.absoluteString == "https://committed.example/document" &&
              app.copyActiveAddress(to: board) && board.string(forType: .string) == "https://committed.example/document",
              "An in-flight navigation copies the last committed website and leaves the pending destination out")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        print("BOOKMARK_STAGE before-cmd-d")
        let accepted = NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        print("BOOKMARK_STAGE after-cmd-d")
        check(accepted && normal.store.library.bookmarks.contains { $0.url == "https://committed.example/document" },
              "Actual Cmd-D bookmarks the native page's committed URL")
        check(normal.store.library.bookmarks.first?.title == "Committed native title" &&
              !normal.store.library.bookmarks.contains { $0.url == "https://provisional.example/uncommitted" },
              "Native bookmarking uses committed title and URL rather than provisional sidebar metadata")
        check(normal.store.tab(id)?.pinned == true && normal.store.tab(id)?.homeURL == "https://committed.example/document",
              "Native bookmarking saves the existing tab to Pinned using the committed home URL")
        check(source.binding == originalBinding && normal.store.space.tabs.map(\.id) == originalTabs &&
              source.page.view.window === normal.window && source.page.draft.stringValue == "Unsaved native document draft" && source.page.navigation.isEmpty,
              "Bookmarking preserves the original native tab, page, draft and navigation")
        let persisted = try normal.store.vault?.load(BrowserDocument.self)
        check(persisted?.library(for: BrowserProfile.defaultID).bookmarks.contains { $0.url == "https://committed.example/document" } == true &&
              persisted?.session.spaces.flatMap(\.tabs).first(where: { $0.id == id })?.pinned == true,
              "The existing metadata transaction persists both the native bookmark and Pinned tab")
        app.bookmark()
        check(normal.store.library.bookmarks.filter { $0.url == "https://committed.example/document" }.count == 1 && normal.store.space.tabs.map(\.id) == originalTabs,
              "Repeated native bookmarking creates no duplicate bookmark or tab")
        source.metadata = BrowserPageMetadata(title: "Later committed title", committedURL: "https://committed.example/later", favicon: nil, progress: 1)
        app.bookmark()
        check(normal.store.library.bookmarks.first?.url == "https://committed.example/later" && normal.store.library.bookmarks.first?.title == "Later committed title",
              "Direct Bookmark resolves current committed metadata rather than reusing a previous menu snapshot")
        let sidebarURL = "https://committed.example/sidebar?view=compact#reader"
        source.metadata = BrowserPageMetadata(title: "Sidebar article", committedURL: sidebarURL, favicon: nil, progress: 1)
        normal.store.addBookmark()
        check(normal.store.library.bookmarks.first?.url == sidebarURL && normal.store.library.bookmarks.first?.title == "Sidebar article" &&
              normal.store.tab(id)?.homeURL == "https://committed.example/document" && source.page.navigation.isEmpty,
              "The sidebar bookmarks the current native address while preserving the pin's saved home")
        app.location()
        check(normal.store.commandVisible && normal.store.availableCommands.contains(.copyURL),
              "The native command palette offers Copy Current URL for a committed page")
        _ = app.handleEscape(in: normal.window)
        check(normal.store.copyPrimaryAddress(to: board) && board.string(forType: .string) == sidebarURL,
              "The sidebar and palette copy the latest URL including its query and fragment")
        source.metadata.committedURL = "https://committed.example/blocked"
        let prior = normal.store.library.bookmarks
        normal.store.clearingProfileID = BrowserProfile.defaultID
        check(!app.validateMenuItem(menu), "A pending native profile operation disables Bookmark")
        app.bookmark(); check(normal.store.library.bookmarks == prior, "Direct Bookmark cannot bypass a profile operation")
        normal.store.clearingProfileID = nil; normal.store.savingEnabled = false
        check(!app.validateMenuItem(menu), "Locked native metadata disables Bookmark")
        app.bookmark(); check(normal.store.library.bookmarks == prior, "Direct Bookmark cannot bypass locked metadata")
        normal.store.savingEnabled = true
        for invalid in [nil, "javascript:alert(1)"] as [String?] {
            source.metadata.committedURL = invalid
            check(!app.validateMenuItem(menu), "A missing or non-website committed URL disables native Bookmark")
            app.bookmark(); check(normal.store.library.bookmarks == prior, "Invalid committed metadata creates no bookmark or pin")
            check(!app.validateMenuItem(copyMenu) && !normal.store.availableCommands.contains(.copyURL),
                  "Missing or non-website native metadata disables both Copy Current URL entry points")
            checkRejectedCopy("An invalid commit cannot replace the previous pasteboard contents") { app.copyActiveAddress(to: board) }
        }
        source.metadata.committedURL = "https://user@example.com/account"
        checkRejectedCopy("An address with embedded user information leaves the pasteboard untouched") { normal.store.copyPrimaryAddress(to: board) }
        source.metadata.committedURL = "https://committed.example/blocked"
        let overlays: [(String, @MainActor (Bool) -> Void)] = [
            ("command palette", { normal.store.commandVisible = $0 }),
            ("onboarding", { normal.store.onboardingVisible = $0 }),
            ("browser panel", { normal.store.presentedPanel = $0 ? .library : nil }),
        ]
        for (label, show) in overlays {
            show(true); let enabled = app.validateMenuItem(menu); app.bookmark()
            check(!enabled && normal.store.library.bookmarks == prior, "An open \(label) blocks native Bookmark behind the overlay")
            show(false)
        }
        EngineNativeEvents.perform { app.bookmark() }
        check(normal.store.library.bookmarks == prior, "Bookmark does not resolve or commit inside native engine callback delivery")
        source.onResolve = { source.binding = StoredPageBinding(tabID: id, context: source.binding.context) }
        app.bookmark(); source.onResolve = nil
        check(normal.store.library.bookmarks == prior, "A stored generation replaced during metadata resolution cannot commit a stale bookmark")
        source.onResolve = { normal.store.clearingProfileID = BrowserProfile.defaultID }
        app.bookmark(); source.onResolve = nil
        check(normal.store.library.bookmarks == prior, "A profile operation begun during native resolution prevents the final bookmark commit")
        normal.store.clearingProfileID = nil
        source.onResolve = { normal.store.session.spaces[normal.store.spaceIndex].selected = alternate.id }
        app.bookmark(); source.onResolve = nil
        check(normal.store.library.bookmarks == prior, "A native selection changed during metadata resolution cannot bookmark the previous page")
        normal.store.session.spaces[normal.store.spaceIndex].selected = id
        source.onResolve = { privateEntry.window.makeKeyAndOrderFront(nil) }
        app.bookmark(); source.onResolve = nil
        check(normal.store.library.bookmarks == prior && privateEntry.store.library.bookmarks.isEmpty,
              "A window changed during native metadata resolution cannot commit to either window")
        try await focus(normal.window)
        source.current = false; let retiredEnabled = app.validateMenuItem(menu); app.bookmark()
        check(!retiredEnabled && normal.store.library.bookmarks == prior, "A retired native source cannot create a bookmark")
        checkRejectedCopy("A retired native source cannot copy stale sidebar metadata") { normal.store.copyPrimaryAddress(to: board) }
        source.current = true
        source.onResolve = { source.document += 1 }
        checkRejectedCopy("Replacing the document during resolution cancels copying without clearing the pasteboard") {
            app.copyActiveAddress(to: board)
        }
        check(source.document == 2, "The copy request resolved the native page before its document changed")
        source.onResolve = { privateEntry.window.makeKeyAndOrderFront(nil) }
        checkRejectedCopy("Moving focus to another window during resolution cancels the original sidebar copy") {
            normal.store.copyPrimaryAddress(to: board)
        }
        check(NSApp.keyWindow === privateEntry.window, "The second window gained focus during URL resolution")
        source.onResolve = nil
        try await focus(privateEntry.window)
        check(!app.validateMenuItem(menu), "Private native pages keep Bookmark unavailable")
        app.bookmark()
        privateEntry.store.addBookmark()
        normal.store.addBookmark()
        checkRejectedCopy("A background store cannot copy the private window's URL") { normal.store.copyPrimaryAddress(to: board) }
        check(app.validateMenuItem(copyMenu) && privateEntry.store.copyPrimaryAddress(to: board) &&
              board.string(forType: .string) == "https://private.example/document",
              "An explicit private-window copy uses only that window's committed page")
        check(privateEntry.store.library.bookmarks.isEmpty && privateEntry.store.tab(privateID)?.pinned != true && normal.store.library.bookmarks == prior,
              "Private Bookmark changes neither private metadata nor the normal profile")
        check(normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Native Bookmark allocates no fallback WebKit page or website store")
        // Preserve the existing shifted Split shortcut.
        try await focus(normal.window)
        let bookmarksBeforeSplit = normal.store.library.bookmarks
        let shiftedSplit = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "D", charactersIgnoringModifiers: "D", isARepeat: false, keyCode: 2)!
        let acceptedSplit = NSApp.mainMenu?.performKeyEquivalent(with: shiftedSplit) == true
        check(acceptedSplit && normal.store.splitLayout?.tabIDs == [id, alternate.id],
              "Actual Shift-Cmd-D retains Toggle Split View for the original and alternate native tabs")
        check(normal.store.library.bookmarks == bookmarksBeforeSplit,
              "Actual Shift-Cmd-D adds no bookmark while toggling Split View")
        normal.store.focusPane(id)
        source.onResolve = { normal.store.focusPane(alternate.id) }
        checkRejectedCopy("Switching split panes mid-copy preserves the previous pasteboard contents") {
            app.copyActiveAddress(to: board)
        }
        check(normal.store.focusedID == alternate.id && !app.validateMenuItem(copyMenu),
              "A focused pane without a committed native page cannot borrow its neighbor's address")
        print("\(checks) native bookmark checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
