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
        guard let menu = item(#selector(AppDelegate.bookmark), in: NSApp.mainMenu) else { throw BookmarkCheckError.missingMenu }
        let originalBinding = source.binding, originalTabs = normal.store.space.tabs.map(\.id)
        func diagnostic(_ label: String, actionAvailable: Bool? = nil) {
            let store = normal.store, writer = normal.store.metadataWriter
            let values: [String: Any] = [
                "stage": label, "message": store.message ?? "<nil>",
                "actionAvailable": actionAvailable.map(String.init) ?? "not-probed",
                "bookmarkURLs": store.library.bookmarks.map(\.url),
                "pinned": store.tab(id)?.pinned == true, "homeURL": store.tab(id)?.homeURL ?? "<nil>",
                "activeWindowMatches": app.activeBrowserWindow === normal.window,
                "keyWindowMatches": NSApp.keyWindow === normal.window,
                "windowVisible": normal.window.isVisible, "attachedSheet": normal.window.attachedSheet != nil,
                "keySheetParent": NSApp.keyWindow?.sheetParent != nil,
                "callbackDelivery": EngineNativeEvents.isDelivering, "terminalCleanup": app.terminalCleanupComplete,
                "savingEnabled": store.savingEnabled, "writerSavingEnabled": writer.savingEnabled,
                "writerVaultPresent": writer.vault != nil, "writerIsStore": writer === store,
                "acceptsRuntime": store.acceptsNewRuntimeWork, "writerAcceptsRuntime": writer.acceptsNewRuntimeWork,
                "profileUnavailable": store.profileUnavailable(store.activeProfileID),
                "profileOperation": store.profileDataOperationInProgress,
                "profileInUse": store.profileInUse, "writerProfileInUse": writer.profileInUse,
                "awaitingMetadata": store.awaitingInitialMetadata, "writerAwaitingMetadata": writer.awaitingInitialMetadata,
                "nativeAuthority": store.nativeProfileAuthorityValid,
                "commandVisible": store.commandVisible, "onboardingVisible": store.onboardingVisible,
                "panel": store.presentedPanel?.rawValue ?? "<nil>",
                "focusedMatches": store.focusedID == id, "sourceMatches": store.pageSource === source,
                "ownerMatches": store.pageSourceOwnerID == source.ownerID,
                "attachmentPresent": store.pageSourceAttachmentID != nil,
                "sourceVersion": source.presentationVersion, "sourceCurrent": source.isCurrent(source.binding),
                "sourceLocationMatches": source.pageLocation(tabID: id, profileID: store.activeProfileID) == .prepared(source.binding),
                "selection": store.tabSelectionGeneration.uuidString,
                "space": store.space.id.uuidString,
                "groupRevision": store.windowGroup?.revision.uuidString ?? "<nil>",
                "presentationOwned": (store.windowGroup?.presentation(tabID: id, in: store) ?? .owned) == .owned,
                "selectedMatches": store.selectedID == id,
                "activePaneMatches": store.activePaneID == id,
                "splitPaneCount": store.splitLayout?.tabIDs.count ?? 0,
                "nativeViewMounted": source.page.view.window === normal.window,
            ]
            let data = try! JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            print("BOOKMARK_DIAGNOSTIC", String(decoding: data, as: UTF8.self)); fflush(stdout)
        }
        diagnostic("initial-model")
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium,
              "Bookmark starts in an actual registered native page without a WebKit view")
        let beforeMenu = normal.store.library.bookmarks, beforeCiphertext = try Data(contentsOf: normal.store.sessionURL)
        check(app.validateMenuItem(menu), "Bookmark This Page enables an owned committed native website")
        let afterMenuCiphertext = try Data(contentsOf: normal.store.sessionURL)
        check(normal.store.library.bookmarks == beforeMenu && afterMenuCiphertext == beforeCiphertext,
              "Bookmark menu validation never changes saved metadata")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        func dItems(_ menu: NSMenu?) -> [[String: Any]] {
            (menu?.items ?? []).flatMap { child in
                var found = child.submenu.map { dItems($0) } ?? []
                if child.keyEquivalent.lowercased() == "d" {
                    found.append(["title": child.title, "key": child.keyEquivalent,
                        "mask": child.keyEquivalentModifierMask.rawValue,
                        "userKey": child.userKeyEquivalent,
                        "selector": child.action.map(NSStringFromSelector) ?? "<nil>"])
                }
                return found
            }
        }
        print("BOOKMARK_MENU_ITEMS", String(decoding: try JSONSerialization.data(withJSONObject: dItems(NSApp.mainMenu), options: [.sortedKeys]), as: UTF8.self))
        print("BOOKMARK_EVENT", event.modifierFlags.rawValue, event.characters ?? "<nil>", event.charactersIgnoringModifiers ?? "<nil>")
        let menuObservers = [NSMenu.willSendActionNotification, NSMenu.didSendActionNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    let chosen = notification.userInfo?["MenuItem"] as? NSMenuItem
                    print("BOOKMARK_MENU_ACTION", name.rawValue, chosen?.title ?? "<nil>",
                        chosen?.action.map(NSStringFromSelector) ?? "<nil>",
                        "focusedMatches", normal.store.focusedID == id,
                        "splitPanes", normal.store.splitLayout?.tabIDs.count ?? 0)
                    fflush(stdout)
                }
            }
        }
        defer { menuObservers.forEach(NotificationCenter.default.removeObserver) }
        diagnostic("before-cmd-d")
        print("BOOKMARK_STAGE before-cmd-d")
        let accepted = NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        print("BOOKMARK_STAGE after-cmd-d accepted=\(accepted)")
        diagnostic("after-cmd-d")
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
        diagnostic("before-direct-repeat")
        app.bookmark()
        diagnostic("after-direct-repeat")
        check(normal.store.library.bookmarks.filter { $0.url == "https://committed.example/document" }.count == 1 && normal.store.space.tabs.map(\.id) == originalTabs,
              "Repeated native bookmarking creates no duplicate bookmark or tab")
        source.metadata = BrowserPageMetadata(title: "Later committed title", committedURL: "https://committed.example/later", favicon: nil, progress: 1)
        diagnostic("before-direct-later-metadata")
        app.bookmark()
        diagnostic("after-direct-later-metadata")
        check(normal.store.library.bookmarks.first?.url == "https://committed.example/later" && normal.store.library.bookmarks.first?.title == "Later committed title",
              "Direct Bookmark resolves current committed metadata rather than reusing a previous menu snapshot")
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
        }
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
        source.current = true
        try await focus(privateEntry.window)
        check(!app.validateMenuItem(menu), "Private native pages keep Bookmark unavailable")
        app.bookmark()
        check(privateEntry.store.library.bookmarks.isEmpty && privateEntry.store.tab(privateID)?.pinned != true && normal.store.library.bookmarks == prior,
              "Private Bookmark changes neither private metadata nor the normal profile")
        check(normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Native Bookmark allocates no fallback WebKit page or website store")
        // All original assertions are complete. These diagnostic-only probes
        // cannot change their count or turn their prior failures into passes.
        try await focus(normal.window)
        source.metadata = BrowserPageMetadata(title: "Committed native title", committedURL: "https://committed.example/document", favicon: nil, progress: 1)
        diagnostic("before-prepared-action")
        let preparedAction = app.nativeBookmarkAction(in: normal.window)
        diagnostic("prepared-action-returned", actionAvailable: preparedAction != nil)
        print("BOOKMARK_STAGE before-prepared-action-execution"); fflush(stdout)
        preparedAction?()
        print("BOOKMARK_STAGE after-prepared-action-execution"); fflush(stdout)
        diagnostic("after-prepared-action", actionAvailable: preparedAction != nil)
        print("BOOKMARK_STAGE before-direct-transaction-probe"); fflush(stdout)
        do {
            try normal.store.saveSidebarBookmark(title: source.metadata.title, url: "https://committed.example/document",
                profileID: source.binding.context.profileID, spaceID: normal.store.space.id, existingTabID: id)
            print("BOOKMARK_TRANSACTION_PROBE success")
        } catch {
            print("BOOKMARK_TRANSACTION_PROBE error-type=\(String(reflecting: type(of: error))) error=\(String(reflecting: error)) description=\(error.localizedDescription)")
        }
        fflush(stdout)
        diagnostic("after-direct-transaction-probe")
        print("\(checks) native bookmark checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
