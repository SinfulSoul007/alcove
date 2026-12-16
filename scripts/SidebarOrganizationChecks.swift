import AppKit
import WebKit
import CryptoKit
import BrowserCore

@MainActor final class OwnedSidebarApplication:NSApplication {
    var fixtureWindow:NSWindow?
    var quitRequests = 0
    override var keyWindow:NSWindow? {fixtureWindow}
    override var mainWindow:NSWindow? {fixtureWindow}
    override func terminate(_ sender:Any?) {quitRequests += 1}
}
@MainActor final class OwnedSidebarWindow:NSWindow {
    var closeRequests = 0
    // This fixture supplies its own key window and records Close without
    // presenting an OS window. Model the visible-window command precondition.
    override var isVisible: Bool { true }
    override func performClose(_ sender:Any?) {closeRequests += 1}
    override func makeKeyAndOrderFront(_ sender:Any?) {}
}
@main struct SidebarOrganizationChecks {
    @MainActor static func ready(_ web:WKWebView,url:URL) async throws {
        for _ in 0..<700 {
            if web.url == url,(try? await web.evaluateJavaScript("document.body?.dataset.ownedExtensionPage === 'ready'")) as? Bool == true {return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw CocoaError(.coderReadCorrupt)
    }
    @MainActor private static func checkMarkdownImport(_ application: OwnedSidebarApplication,
                                                       check: (Bool, String) -> Void) throws {
        let mail = "https://mail.invalid/inbox", shared = "https://shared.invalid/notes"
        let work = "https://work.invalid/projects", home = "https://home.invalid/photos"
        let later = "https://later.invalid/calendar", guide = "https://reference.invalid/guide"
        let markdown = """
        # Studio
        ## Favorites
        - \(mail)
        - \(shared)
        - \(work)
        - \(later)
        ## Other
        ### Reference
        - [Guide](<\(guide)>)
        - [Second copy](<\(guide)>)

        # Weekend
        ## Favorites
        - \(mail)
        - \(shared)
        - \(home)
        - \(later)
        """
        let imported = try SidebarMarkdownImport(data: Data(markdown.utf8))
        let window = OwnedSidebarWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let delegate = AppDelegate(), previousWindow = application.fixtureWindow, previousMenu = NSApp.mainMenu
        application.fixtureWindow = window
        defer { application.fixtureWindow = previousWindow; delegate.windows = [:]; NSApp.mainMenu = previousMenu }
        delegate.buildMenu()
        let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu
        let action = file?.items.first(where: { $0.action == #selector(AppDelegate.importSidebarMarkdown) })
        for promote in [false, true] {
            let mode = promote ? "shared Favorites" : "per-Space pins"
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.Markdown.\(UUID())")
            defer { try? FileManager.default.removeItem(at: directory) }
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(dataRoot: directory, keyProvider: { _ in key })
            defer { store.shutdown() }
            store.finishOnboarding()
            delegate.windows[window] = store
            let destination = store.activeProfileID
            var existing = BrowserCore.Tab(title: "My mail", url: mail, pinned: true)
            existing.favorite = true; existing.homeURL = mail; existing.pinnedTitle = existing.title
            store.library.favoriteTabs = [existing]
            store.library.bookmark(title: "My saved guide", url: guide)
            let originalGuide = store.library.bookmarks.first
            // Simulate changing profiles while the document is read.
            let other = try store.createProfile(name: "Unrelated")
            store.library.bookmark(title: "Unrelated page", url: "https://unrelated.invalid/")
            let otherBookmarks = store.library.bookmarks, original = store.session
            check(action.map(delegate.validateMenuItem) == true, "File offers Markdown import in a writable window (\(mode))")
            let ids = try store.importSidebarMarkdown(imported, into: destination, useSharedFavorites: promote)
            let spaces = Array(store.session.spaces.dropFirst(original.spaces.count))
            check(ids.count == 2 && Set(ids).count == 2 && spaces.map(\.id) == ids && spaces.map(\.name) == ["Studio", "Weekend"],
                  "Markdown creates a new Space per heading in document order (\(mode))")
            check(store.activeProfileID == other && store.session.selectedSpace == original.selectedSpace &&
                  Array(store.session.spaces.prefix(original.spaces.count)) == original.spaces &&
                  store.library.bookmarks == otherBookmarks && store.favorites.isEmpty && store.views.isEmpty,
                  "Markdown preserves the active profile, original Spaces and pages without navigating (\(mode))")
            guard spaces.count == 2 else { continue }
            let tabs = spaces.flatMap(\.tabs)
            check(spaces.allSatisfy { space in
                space.effectiveProfileID == destination && space.tabs.first?.url == "" &&
                    space.tabs.first?.pinned == false && space.selected == space.tabs.first?.id &&
                    space.tabs.dropFirst().allSatisfy { $0.pinned && $0.favorite != true && $0.homeURL == $0.url && $0.pinnedTitle != nil }
            }, "Each imported Space keeps a selected blank and saved pins in the chosen profile (\(mode))")
            let prefix = promote ? [] : [mail, shared]
            let studio = spaces[0], weekend = spaces[1]
            let studioPins = studio.tabs.filter(\.pinned), weekendPins = weekend.tabs.filter(\.pinned)
            check(studioPins.filter { $0.folder == "Favorites" }.map(\.url) == prefix + [work, later] &&
                  weekendPins.filter { $0.folder == "Favorites" }.map(\.url) == prefix + [home, later] &&
                  studioPins.count == prefix.count + 4 && weekendPins.count == prefix.count + 2,
                  "Only an opted-in leading run moves out of each Favorites folder (\(mode))")
            let nested = studioPins.filter { $0.folder == "Reference" }
            check(studio.folderNames == ["Favorites", "Other", "Reference"] && studio.folderParents?["Reference"] == "Other" &&
                  nested.map(\.url) == [guide, guide] && nested.map(\.sidebarTitle) == ["Guide", "Second copy"],
                  "Repeated links keep distinct titles under their nested Markdown heading (\(mode))")
            let shelf = store.favorites(for: destination)
            check(shelf.first == existing && shelf.map(\.url) == (promote ? [mail, shared] : [mail]) &&
                  shelf.allSatisfy { $0.favorite == true && $0.pinned && $0.homeURL == $0.url && $0.folder == nil },
                  "An existing Favorite keeps its identity and the common prefix is promoted at most once (\(mode))")
            let newIDs = Set(tabs.map(\.id))
            check(newIDs.count == tabs.count && newIDs.isDisjoint(with: shelf.map(\.id)) &&
                  newIDs.isDisjoint(with: original.spaces.flatMap(\.tabs).map(\.id)),
                  "Every Markdown pin and blank has a distinct fresh identity (\(mode))")
            let bookmarks = store.library(for: destination).bookmarks
            check(bookmarks.count == 6 && Set(bookmarks.map(\.url)) == Set([mail, shared, work, home, later, guide]) &&
                  bookmarks.first(where: { $0.url == guide }) == originalGuide,
                  "The flat library keeps one record per address and the original saved title (\(mode))")
            let bytes = try Data(contentsOf: store.sessionURL)
            store.savingEnabled = false
            let rejected = (try? store.importSidebarMarkdown(imported, into: destination, useSharedFavorites: promote)) == nil
            let after = try Data(contentsOf: store.sessionURL)
            check(action.map(delegate.validateMenuItem) == false && rejected && bytes == after &&
                  store.session.spaces == original.spaces + spaces,
                  "A locked store rejects Markdown import without changing memory or the encrypted file (\(mode))")
            store.shutdown()
            let reopened = BrowserStore(dataRoot: directory, keyProvider: { _ in key })
            defer { reopened.shutdown() }
            check(reopened.savingEnabled && reopened.session.spaces == original.spaces + spaces && reopened.activeProfileID == other &&
                  reopened.favorites(for: destination) == shelf && reopened.library(for: destination).bookmarks == bookmarks &&
                  reopened.library(for: other).bookmarks == otherBookmarks && reopened.views.isEmpty,
                  "Encrypted relaunch restores the committed Markdown collection and unrelated profile (\(mode))")
        }
        let privateStore = BrowserStore(isPrivate: true)
        defer { privateStore.shutdown() }
        delegate.windows[window] = privateStore
        let original = privateStore.session
        let rejected = (try? privateStore.importSidebarMarkdown(imported, into: privateStore.activeProfileID, useSharedFavorites: true)) == nil
        check(action.map(delegate.validateMenuItem) == false && rejected && privateStore.session == original &&
              privateStore.favorites.isEmpty && privateStore.library.bookmarks.isEmpty && privateStore.views.isEmpty,
              "Private windows disable and reject Markdown import without retaining any links")
    }
    @MainActor static func main() async throws {
        let application = OwnedSidebarApplication.shared as! OwnedSidebarApplication
        application.setActivationPolicy(.prohibited);setbuf(stdout,nil)
        var failures = 0
        func check(_ value:Bool,_ name:String) {print("\(value ? "PASS" : "FAIL"): \(name)");if !value {failures += 1}}
        func inWindow(_ body:(BrowserStore,OwnedSidebarWindow,AppDelegate)->Void) {
            let store = BrowserStore(isPrivate:true),delegate = AppDelegate()
            let window = OwnedSidebarWindow(contentRect:NSRect(x:0,y:0,width:900,height:600),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false;application.fixtureWindow = window;delegate.windows[window] = store
            defer {application.fixtureWindow = nil;delegate.windows = [:];store.shutdown()}
            body(store,window,delegate)
        }
        inWindow {store,window,delegate in
            delegate.closeTab()
            check(window.closeRequests == 1,"Cmd-W closes an initially blank browser window")
            check(!delegate.applicationShouldTerminateAfterLastWindowClosed(application) && application.quitRequests == 0,"Closing an empty browser window leaves the application running")
            delegate.buildMenu()
            check(NSApp.mainMenu?.items.first(where:{$0.title == "File"})?.submenu?.items.contains(where:{$0.action == #selector(AppDelegate.newFolder)}) == true && store.availableCommands.contains(.newFolder) && BrowserCommand.newFolder.matches("new fol"),"Folder creation is discoverable in the native File menu and command search")
        }
        do {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent("Alcove.Downloads." + UUID().uuidString)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: directory) }
            let destination = directory.appendingPathComponent("download.txt")
            let original = directory.appendingPathComponent("original.txt")
            let staged = try DownloadStaging(filename: destination.lastPathComponent)
            defer { staged.discard() }
            try Data("original".utf8).write(to: staged.fileURL)
            check(!files.fileExists(atPath: destination.path), "A partial download stays outside the user-selected destination")
            let exported = try staged.publish(to: destination)
            check(DownloadFileIdentity(destination) == exported && !files.fileExists(atPath: staged.fileURL.path),
                  "A complete staged download publishes to the chosen file")
            let competing = try DownloadStaging(filename: destination.lastPathComponent)
            defer { competing.discard() }
            try Data("competing download".utf8).write(to: competing.fileURL)
            let conflict = try? competing.publish(to: destination)
            let savedData = try Data(contentsOf: destination)
            check(conflict == nil && savedData == Data("original".utf8), "A finished download cannot overwrite a file at its destination")
            competing.discard()
            check(!files.fileExists(atPath: competing.fileURL.deletingLastPathComponent().path), "Discarding a download removes only its staging directory")
            guard let identity = DownloadFileIdentity(destination) else { throw CocoaError(.fileReadUnknown) }
            inWindow { store, _, delegate in
                let completed = DownloadItem(destination: destination, profileID: store.activeProfileID, state: .finished(identity))
                let otherProfile = DownloadItem(destination: destination, profileID: UUID(), state: .finished(identity))
                store.downloads = [otherProfile, completed]
                check(store.downloadsForActiveProfile.map(\.id) == [completed.id] && store.completedDownloadURL(otherProfile.id) == nil,
                      "The Downloads list and file actions respect the originating profile")
                check(store.completedDownloadURL(completed.id) == destination,
                      "A finished download can be opened at its saved destination")
                do {
                    try files.moveItem(at: destination, to: original)
                    try files.createSymbolicLink(at: destination, withDestinationURL: original)
                    check(store.completedDownloadURL(completed.id) == nil, "A symlink cannot replace the completed file for Open")
                    try files.removeItem(at: destination)
                    try Data("replacement".utf8).write(to: destination)
                    check(store.completedDownloadURL(completed.id) == nil, "A replacement at the old path is not opened")
                    store.removeDownloadRecord(otherProfile.id)
                    store.removeDownloadRecord(completed.id)
                    check(store.downloads.map(\.id) == [otherProfile.id] && files.fileExists(atPath: destination.path) && files.fileExists(atPath: original.path),
                          "Removing a visible download record keeps both files and leaves other profiles alone")
                } catch { check(false, "Owned download file operations: \(error.localizedDescription)") }
                delegate.buildMenu()
                store.runCommand(.downloads)
                check(store.libraryVisible && store.librarySection == .downloads && BrowserCommand.downloads.matches("downloads")
                      && NSApp.mainMenu?.items.first(where: { $0.title == "Library" })?.submenu?.items.contains(where: { $0.action == #selector(AppDelegate.showDownloads) }) == true,
                      "Show Downloads is available in the menu and command bar and selects the Downloads collection")
                let web = store.view(for: store.selectedTab!.id)
                store.message = "Before policy change"
                store.webView(web, didFailProvisionalNavigation: nil, withError: NSError(domain: "WebKitErrorDomain", code: 102))
                check(store.message == "Before policy change", "Switching from navigation to a download does not show a frame error")
                let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
                store.webView(web, didFailProvisionalNavigation: nil, withError: failure)
                check(store.message == failure.localizedDescription, "Ordinary navigation failures remain visible")
            }
        }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.BookmarkImport." + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = directory.appendingPathComponent("bookmarks.html")
            let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <TITLE>Bookmarks</TITLE><H1>Bookmarks</H1><DL><p>
                <DT><H3>Research</H3><DL><p>
                    <DT><A HREF="https://example.invalid/guide?q=one&amp;n=2" ADD_DATE="42">Guide &mdash; &amp; &#128640;</A>
                    <DT><H3>Sources</H3><DL><p>
                        <DT><A HREF="https://example.invalid/paper">Paper</A>
                    </DL><p>
                </DL><p>
                <DT><H3>research</H3><DL><p>
                    <DT><A HREF="https://example.invalid/guide?q=one&amp;n=2">Same link, another folder</A>
                </DL><p>
                <DT><H3>Empty</H3><DL><p></DL><p>
                <DT><A HREF="https://example.invalid/top">Top</A>
                <DT><A HREF="javascript:void(0)">Bookmarklet</A>
                <DT><A HREF="file:///tmp/demo.txt">File</A>
                <DT><A HREF="https://user:pass@example.invalid/secret">Credentials</A>
            </DL><p><a href="https://example.invalid/outside">Outside the export</a>
            """
            try Data(html.utf8).write(to: source)
            let imported = try BookmarkHTMLImport.read(from: source)
            check(imported.bookmarks.map(\.title) == ["Guide — & 🚀", "Paper", "Same link, another folder", "Top"]
                  && imported.bookmarks.first?.url == "https://example.invalid/guide?q=one&n=2"
                  && imported.bookmarks.first?.addedAt.timeIntervalSince1970 == 42 && imported.skippedLinkCount == 3,
                  "Bookmark HTML decoding keeps source order, title entities, query parameters and dates while skipping unsafe addresses")
            check(imported.folders.map(\.name) == ["Research", "Sources", "research (2)", "Empty"]
                  && imported.folders[1].parent == "Research" && imported.bookmarks.map(\.folder) == ["Research", "Sources", "research (2)", nil],
                  "Bookmark HTML decoding preserves nested and empty folders with distinct names")

            let key = SymmetricKey(size: .bits256)
            let normal = BrowserStore(dataRoot: directory.appendingPathComponent("profile"), keyProvider: { _ in key })
            defer { normal.shutdown() }
            let firstURL = "https://example.invalid/guide?q=one&n=2"
            normal.library.bookmark(title: "Keep my saved title", url: firstURL)
            let otherProfile = try normal.createProfile(name: "Separate profile")
            let activeSpace = normal.space.id
            let added = try normal.importBookmarkHTML(imported, into: BrowserProfile.defaultID)
            let saved = try MetadataStore(url: normal.sessionURL, key: key).load(BrowserDocument.self)
            let importedSpace = saved?.session.spaces.first(where: { $0.id == added })
            check(normal.space.id == activeSpace && normal.activeProfileID == otherProfile && normal.views.isEmpty
                  && importedSpace?.effectiveProfileID == BrowserProfile.defaultID && importedSpace?.tabs.first?.url == ""
                  && importedSpace?.tabs.filter(\.pinned).map(\.homeURL) == imported.bookmarks.map { Optional($0.url) },
                  "Bookmark HTML import adds pins to a separate Space without opening any imported address or changing the active profile")
            check(importedSpace?.folderParents == ["Sources": "Research"] && importedSpace?.folderNames == ["Research", "Sources", "research (2)", "Empty"]
                  && saved?.library(for: BrowserProfile.defaultID).bookmarks.map(\.title) == ["Keep my saved title", "Paper", "Top"]
                  && saved?.library(for: otherProfile).bookmarks.isEmpty == true,
                  "Bookmark HTML import commits folders and deduplicated records to the selected encrypted profile")

            let window = OwnedSidebarWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let delegate = AppDelegate()
            application.fixtureWindow = window
            delegate.windows[window] = normal
            defer { application.fixtureWindow = nil; delegate.windows = [:] }
            delegate.buildMenu()
            let action = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu?.items.first(where: { $0.action == #selector(AppDelegate.importBookmarks) })
            check(action.map(delegate.validateMenuItem) == true, "A normal window offers Import Bookmarks HTML in the native File menu")
            normal.savingEnabled = false
            let before = try Data(contentsOf: normal.sessionURL)
            let rejected = (try? normal.importBookmarkHTML(imported, into: otherProfile)) == nil
            let after = try Data(contentsOf: normal.sessionURL)
            check(action.map(delegate.validateMenuItem) == false && rejected && before == after,
                  "A read-only profile rejects bookmark import without modifying its document")
            let privateStore = BrowserStore(isPrivate: true)
            defer { privateStore.shutdown() }
            delegate.windows[window] = privateStore
            check(action.map(delegate.validateMenuItem) == false && (try? privateStore.importBookmarkHTML(imported, into: BrowserProfile.defaultID)) == nil,
                  "Private windows keep the bookmark import command disabled")
        } catch { check(false, "Bookmark HTML import fixture: \(error)") }
        do { try checkMarkdownImport(application, check: check) }
        catch { check(false, "Markdown import fixture: \(error)") }
        inWindow { store, _, _ in
            do {
                let originalSpace = store.space.id
                let pin = store.newTab(url: URL(string: "about:blank#pin"))
                store.togglePin(pin)
                let folder = try store.createTabFolder(name: "Research", in: originalSpace, adding: pin)
                let today = store.newTab(url: URL(string: "about:blank#today"))
                let initial = store.sidebarLists
                store.windowSidebarWidth = 326
                check(store.sidebarLists === initial && initial.today.map(\.id) == [today] && initial.saved.tabsByFolder[folder]?.map(\.id) == [pin],
                      "Width changes reuse the prepared Today list and pinned folders")

                try store.renameSidebarTab(store.beginSidebarRename(pin), to: "Reference")
                let renamed = store.sidebarLists
                check(renamed !== initial && renamed.saved.tabsByFolder[folder]?.first?.sidebarTitle == "Reference",
                      "Renaming a pin refreshes the prepared folder rows")
                try store.setTabFolderExpanded(folder, expanded: false, in: originalSpace)
                let collapsed = store.sidebarLists
                check(collapsed.saved.folders.first?.expanded == false && collapsed.saved.height(rowHeight: 30) < renamed.saved.height(rowHeight: 30),
                      "Collapsing a folder updates the prepared shelf height")

                let destination = try store.createSpace(name: "Another Space")
                store.selectSpace(destination)
                check(store.sidebarLists.space.id == destination && store.sidebarLists.today.isEmpty && store.sidebarLists.saved.folders.isEmpty,
                      "Switching Spaces replaces the prepared sidebar with its own contents")
                store.selectSpace(originalSpace)
                check(store.sidebarLists.saved.folders.first?.expanded == false && store.sidebarLists.today.map(\.id) == [today],
                      "Returning to a Space restores its prepared list and collapsed state")
            } catch { check(false, "Preparing sidebar lists through tab and folder changes: \(error)") }
        }
        inWindow { store, _, _ in
            let place = store.spaceIndex
            let spaceID = store.space.id
            store.session.spaces[place].folders = ["Research", "Sources", "Notes", "Unrelated", "Empty"]
            store.session.spaces[place].folderParents = ["Sources": "Research", "Notes": "Sources"]
            store.session.spaces[place].collapsedFolders = ["Research", "Sources"]
            func pin(_ title: String, _ address: String, in folder: String, home: String? = nil,
                     custom: String? = nil) -> BrowserCore.Tab {
                var pin = BrowserCore.Tab(title: title, url: address, pinned: true)
                pin.folder = folder
                pin.homeURL = home
                pin.customTitle = custom
                return pin
            }
            let saved = "https://example.invalid/collection?q=(test)"
            let nested = "https://example.invalid/paper"
            let deeper = "https://example.invalid/notes"
            var favorite = pin("Favorite", "https://example.invalid/favorite", in: "Research")
            favorite.favorite = true
            var today = pin("Today", "https://example.invalid/today", in: "Research")
            today.pinned = false
            store.session.spaces[place].tabs += [
                pin("Nested", nested, in: "Sources", custom: "Paper [draft]"),
                pin("Drifted", "https://example.invalid/current", in: "Research", home: saved, custom: "Search & notes"),
                pin("Deeper\nnotes", deeper, in: "Notes"),
                pin("Unrelated", "https://example.invalid/unrelated", in: "Unrelated"),
                pin("Credentials", "https://user:pass@example.invalid/login", in: "Research"),
                pin("Without a web URL", "about:blank", in: "Research"),
                favorite, today,
            ]
            let scratch = NSPasteboard(name: NSPasteboard.Name("AlcoveCopyFolderLinks.\(UUID())"))
            check(store.copyPinnedFolderLinks("Research", in: spaceID, format: .plainText, to: scratch)
                  && scratch.string(forType: .string) == [saved, nested, deeper].joined(separator: "\n"),
                  "Copy All Links uses the saved addresses in sidebar order, including collapsed descendants")
            let markdown = [
                "[Search \\& notes](<\(saved)>)",
                "[Paper \\[draft\\]](<\(nested)>)",
                "[Deeper notes](<\(deeper)>)",
            ].joined(separator: "\n")
            check(store.copyPinnedFolderLinks("Research", in: spaceID, format: .markdown, to: scratch)
                  && scratch.string(forType: .string) == markdown,
                  "Markdown copy preserves custom pin titles and escapes literal label punctuation")
            check(!store.copyPinnedFolderLinks("Empty", in: spaceID, format: .plainText, to: scratch)
                  && !store.copyPinnedFolderLinks("Missing", in: spaceID, format: .plainText, to: scratch)
                  && !store.copyPinnedFolderLinks("Research", in: UUID(), format: .plainText, to: scratch)
                  && scratch.string(forType: .string) == markdown,
                  "Empty, missing and stale folder requests leave the existing clipboard intact")
            check(store.copyPinnedFolderLinks("Sources", in: spaceID, format: .plainText, to: scratch)
                  && scratch.string(forType: .string) == [nested, deeper].joined(separator: "\n"),
                  "Copying a subfolder never includes its parent’s pins")
        }
        inWindow {store,window,delegate in
            let a = store.newTab(url: URL(string: "https://example.invalid/first-recent")!)
            let b = store.newTab(url: URL(string: "https://example.invalid/second-recent")!)
            let c = store.newTab(url: URL(string: "https://example.invalid/third-recent")!)
            store.select(b)
            store.select(c)
            store.select(a)
            delegate.nextTab()
            check(store.selectedID == c,
                  "Switching to the previous recent tab follows last use rather than sidebar order")
        }
        inWindow { store, window, delegate in
            let urls = (1...7).map { URL(string: "https://example.invalid/recent-\($0)")! }
            let ids = urls.map { store.newTab(url: $0) }
            let original = ids[6], previous = ids[5], earlier = ids[4]
            let view = store.view(for: original)
            @MainActor func key(_ code: UInt16, text: String, flags: NSEvent.ModifierFlags = .control,
                     type: NSEvent.EventType = .keyDown) -> NSEvent {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: text,
                                 charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            }
            let tab = key(48, text: "\t"), reverse = key(48, text: "\t", flags: [.control, .shift])
            let release = key(59, text: "", flags: [], type: .flagsChanged)
            check(delegate.handleRecentTabInput(tab) && store.visibleRecentTabSwitcher?.entries.map(\.id) == Array(ids.reversed().prefix(5)) &&
                  store.visibleRecentTabSwitcher?.selected.id == previous && store.selectedID == original && store.views[original] === view,
                  "Control-Tab highlights the previous of the five recent tabs and preserves the current live page")
            check(delegate.handleRecentTabInput(tab) && store.visibleRecentTabSwitcher?.selected.id == earlier &&
                  delegate.handleRecentTabInput(reverse) && store.visibleRecentTabSwitcher?.selected.id == previous,
                  "A held Control key cycles in both directions through the same five tabs")
            check(delegate.handleRecentTabInput(key(53, text: "\u{1b}")) && store.visibleRecentTabSwitcher == nil && store.selectedID == original,
                  "Escape cancels the recent-tab highlight without selecting its page")
            _ = delegate.handleRecentTabInput(tab)
            _ = delegate.handleRecentTabInput(release)
            check(store.selectedID == previous && store.visibleRecentTabSwitcher == nil && store.views[original] === view,
                  "Releasing Control selects the highlighted tab without replacing the original page")
            _ = delegate.handleRecentTabInput(tab)
            let highlighted = store.visibleRecentTabSwitcher?.selected.id
            check(highlighted == original && delegate.handleRecentTabInput(key(13, text: "w")) &&
                  store.tab(original) == nil && store.selectedID == previous && window.closeRequests == 0,
                  "Control-W closes the highlighted tab and leaves its browser window open")
            _ = delegate.handleRecentTabInput(tab)
            delegate.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            _ = delegate.handleRecentTabInput(release)
            check(store.selectedID == previous && store.recentTabSwitcher == nil,
                  "A former key window drops the highlight before Control is released")
            _ = delegate.handleRecentTabInput(tab)
            store.showCommand()
            check(!delegate.handleRecentTabInput(key(36, text: "\r", flags: [])) && store.commandVisible &&
                  store.recentTabSwitcher == nil, "A hidden recent switcher passes Return to the command field")
            store.dismissCommand()
            _ = delegate.handleRecentTabInput(tab)
            let other = try! store.createSpace(name: "Another Space")
            store.selectSpace(other)
            _ = delegate.handleRecentTabInput(release)
            check(store.space.id == other && store.recentTabSwitcher == nil,
                  "A Space change cancels an in-progress recent-tab selection")
        }
        inWindow { store, _, _ in
            let a = store.newTab(url: URL(string: "about:blank#primary"))
            let b = store.newTab(url: URL(string: "about:blank#split"))
            let c = store.newTab(url: URL(string: "about:blank#hidden"))
            store.update(b) { $0.lastAccessed = .distantPast }
            store.update(c) { $0.lastAccessed = Date(timeIntervalSinceNow: -30) }
            store.select(a)
            store.openInSplit(b)
            store.focusPane(b); store.focusPane(a)
            check(store.advanceRecentTab(1) && store.visibleRecentTabSwitcher?.selected.id == b,
                  "A focused split pane outranks an unvisited hidden tab")
            store.cancelRecentTabSwitcher()
            let firstSpace = store.space.id
            let secondSpace = try! store.createSpace(name: "Recent other")
            store.selectSpace(secondSpace)
            let restored = store.newTab(url: URL(string: "about:blank#restored"))
            store.update(restored) { $0.lastAccessed = .distantPast }
            store.selectSpace(firstSpace)
            store.selectSpace(secondSpace)
            store.selectSpace(firstSpace)
            check(store.advanceRecentTab(1) && store.visibleRecentTabSwitcher?.selected.id == restored,
                  "Returning from a Space ranks its remembered active tab by the actual visit")
        }
        inWindow {store,window,delegate in
            let id = store.newTab(url:URL(string:"https://example.invalid/last")!)
            delegate.closeTab()
            check(store.tab(id) == nil && window.closeRequests == 1,"Cmd-W closes the last regular tab and then its empty Space window")
        }
        inWindow {store,window,delegate in
            let first = store.newTab(url:URL(string:"https://example.invalid/first")!)
            let second = store.newTab(url:URL(string:"https://example.invalid/second")!)
            delegate.closeTab()
            check(store.tab(second) == nil && store.tab(first) != nil && window.closeRequests == 0,"Cmd-W keeps the window open when another regular tab remains")
        }
        inWindow {store,window,delegate in
            let id = store.newTab(url:URL(string:"https://example.invalid/pin")!);store.togglePin(id)
            delegate.closeTab()
            check(store.tab(id)?.pinned == true && store.tab(id)?.homeURL == "https://example.invalid/pin","Closing a saved page preserves its pinned definition and home address")
            check(window.closeRequests == 1,"Pinned definitions do not trap an otherwise empty window open")
        }
        inWindow {store,window,delegate in
            let parent = store.newTab(url:URL(string:"https://example.invalid/parent")!)
            let configuration = WKWebViewConfiguration();configuration.websiteDataStore = .nonPersistent()
            let preview = WKWebView(frame:.zero,configuration:configuration)
            store.peekPages[.primary] = PeekState(web:preview,profileID:BrowserProfile.defaultID,spaceID:store.space.id)
            delegate.closeTab()
            check(store.primaryPeekView == nil && store.tab(parent) != nil && window.closeRequests == 0,"Cmd-W closes the visible Peek while preserving its parent tab")
        }
        inWindow {store,window,delegate in
            store.presentedPanel = .settings;delegate.closeTab()
            check(store.presentedPanel == nil && window.closeRequests == 0,"Cmd-W dismisses the visible settings panel first")
        }
        inWindow {store,window,delegate in
            let first = store.newTab(url:URL(string:"https://example.invalid/main")!)
            let split = store.newTab(url:URL(string:"https://example.invalid/split")!)
            store.select(first);store.openInSplit(split);store.activePaneID = split;delegate.closeTab()
            check(store.tab(split) == nil && store.tab(first) != nil && window.closeRequests == 0,"Cmd-W closes the focused split without closing its other regular pane")
        }
        inWindow { store, window, delegate in
            let tabs = (0..<5).map { store.newTab(url: URL(string: "about:blank#pane-\($0)")) }
            store.select(tabs[0]); store.openInSplit(tabs[1]); store.openInSplit(tabs[2])
            check(store.focusedID == tabs[2], "Adding a pane routes commands to the newly added tab")
            store.focusPane(tabs[1])
            check(store.focusedID == tabs[1], "Adding a third pane preserves the earlier split pane and its focus")
            store.openInSplit(tabs[3]); store.openInSplit(tabs[4])
            check(store.focusedID == tabs[3], "Rejecting a fifth pane keeps focus on the fourth pane")
            store.focusPane(tabs[3])
            check(store.focusedID == tabs[3], "The four-pane limit leaves the existing fourth pane intact")
            delegate.closeTab()
            store.focusPane(tabs[2])
            check(store.tab(tabs[3]) == nil && store.focusedID == tabs[2] && window.closeRequests == 0,
                  "Cmd-W closes only the focused pane and leaves the other split pages available")
            store.openInSplit(tabs[4], at: .top)
            check(store.splitLayout?.axis == .rows && store.visiblePaneIDs == [tabs[0], tabs[1], tabs[4], tabs[2]],
                  "Adding a top split inserts before the focused page and stacks the panes")
            store.runCommand(.flipSplit)
            check(store.splitLayout?.axis == .columns && store.visiblePaneIDs == [tabs[0], tabs[1], tabs[4], tabs[2]],
                  "Flipping the split keeps the pane order")
            store.select(tabs[0]); delegate.closeTab()
            check(store.selectedID == tabs[1] && store.visiblePaneIDs == [tabs[1], tabs[4], tabs[2]] && window.closeRequests == 0,
                  "Closing the anchor promotes its neighboring pane and keeps the split")
            store.select(tabs[4]); store.separateSplit()
            check(store.splitLayout == nil && store.selectedID == tabs[4] && store.tab(tabs[1]) != nil,
                  "Separating a split keeps its focused page selected and leaves the other tabs open")
        }
        inWindow { store, window, delegate in
            let tabs = (0..<3).map { store.newTab(url: URL(string: "about:blank#split-with-pins-\($0)")) }
            store.togglePin(tabs[0]); store.togglePin(tabs[1])
            store.select(tabs[0]); store.openInSplit(tabs[1]); store.openInSplit(tabs[2]); store.select(tabs[2])
            delegate.closeTab()
            check(window.closeRequests == 0 && store.visiblePaneIDs == Array(tabs.prefix(2)),
                  "Cmd-W preserves the split window when two pinned panes are still open")
        }
        inWindow { store, _, delegate in
            let anchor = store.newTab(url: URL(string: "about:blank#command-anchor"))
            let pane = store.newTab(url: URL(string: "about:blank#command-pane"))
            store.select(anchor); store.openInSplit(pane)
            store.showCommand()
            let wasEditing = store.commandVisible && store.focusedID == pane
            delegate.closeTab()
            check(wasEditing && store.focusedID == anchor && !store.commandVisible,
                  "Closing a focused pane dismisses its command instead of retargeting the remaining page")
        }
        inWindow { store, _, _ in
            let original = store.space.id
            let tabs = (0..<5).map { store.newTab(url: URL(string: "about:blank#remembered-split-\($0)")) }
            store.select(tabs[0]); store.openInSplit(tabs[1], at: .bottom)
            store.select(tabs[2]); store.openInSplit(tabs[3]); store.select(tabs[4]); store.select(tabs[1])
            check(store.visiblePaneIDs == [tabs[0], tabs[1]] && store.focusedID == tabs[1] && store.splitLayout?.axis == .rows,
                  "Selecting a dormant split member restores its group and orientation")
            store.select(tabs[2])
            let otherSpace = try! store.createSpace(name: "Offscreen work")
            store.selectSpace(original)
            check(store.space.id != otherSpace && store.visiblePaneIDs == [tabs[2], tabs[3]] && store.focusedID == tabs[2],
                  "Returning from another Space restores the selected split group")
            store.select(tabs[4]); try! store.activateExtensionTab(tabs[3], profileID: BrowserProfile.defaultID)
            check(store.visiblePaneIDs == [tabs[2], tabs[3]] && store.focusedID == tabs[3],
                  "Extension activation focuses its requested tab when reopening a dormant split")
            store.openInSplit(tabs[0])
            store.select(tabs[1])
            check(store.visiblePaneIDs == [tabs[1]] && store.splitGroup(containing: tabs[0])?.tabIDs == [tabs[2], tabs[3], tabs[0]],
                  "Adding a tab from a dormant group dissolves the previous single-pane remnant")
        }
        inWindow { store, _, _ in
            let destination = Space(name: "Another Space")
            store.session.spaces.append(destination)
            let tabs = (0..<5).map { store.newTab(url: URL(string: "about:blank#split-move-\($0)")) }
            store.select(tabs[0]); for id in tabs[1...3] { store.openInSplit(id) }
            let movedUnrelated = store.requestMoveTab(tabs[4], to: destination.id)
            check(movedUnrelated && store.visiblePaneIDs == Array(tabs.prefix(4)),
                  "Moving an unrelated tab to a Space keeps all split panes open")
            let movedMember = store.requestMoveTab(tabs[2], to: destination.id)
            check(movedMember && store.visiblePaneIDs == [tabs[0], tabs[1], tabs[3]],
                  "Moving a split member to another Space keeps the other panes open")
            let movedAnchor = store.requestMoveTab(tabs[0], to: destination.id)
            check(movedAnchor && store.selectedID == tabs[1] && store.visiblePaneIDs == [tabs[1], tabs[3]],
                  "Moving a split anchor to another Space selects its neighbor and keeps the split")
            try! store.activateExtensionTab(tabs[3], profileID: BrowserProfile.defaultID)
            check(store.focusedID == tabs[3] && store.visiblePaneIDs == [tabs[1], tabs[3]],
                  "Activating an owned split pane through the extension adapter keeps the group open")
        }
        inWindow { store, _, _ in
            let tabs = (0..<6).map { store.newTab(url: URL(string: "about:blank#drag-split-\($0)")) }
            let current = tabs[5], target = tabs[1]
            let drag = store.sidebarTabDrag(tabs[0])!
            let destination = store.splitDropTarget(target)!
            check(store.focusedID == current && store.performSplitDrop(drag, onto: destination, edge: .left) &&
                  store.visiblePaneIDs == [tabs[0], target] && store.focusedID == tabs[0],
                  "A left sidebar split opens the actual target row and focuses the dragged tab")
            check(!store.performSplitDrop(drag, onto: destination, edge: .right) && store.visiblePaneIDs == [tabs[0], target],
                  "A drop captured before group creation cannot modify the new group")
            for id in tabs[2...3] { store.openInSplit(id) }
            let full = store.splitDropTarget(target)!
            check(!store.performSplitDrop(store.sidebarTabDrag(tabs[4])!, onto: full, edge: .top) && store.visiblePaneIDs.count == 4,
                  "Rejecting a fifth pane preserves the prior group")
            check(store.performSplitDrop(store.sidebarTabDrag(tabs[3])!, onto: full, edge: .bottom) &&
                  store.splitLayout?.axis == .rows && store.visiblePaneIDs == [tabs[0], target, tabs[3], tabs[2]],
                  "Dragging an existing pane can reorder a full split group")
            check(!store.performSplitDrop(store.sidebarTabDrag(target)!, onto: store.splitDropTarget(target)!, edge: .left),
                  "A tab cannot be split with itself")
            let foreign = BrowserStore(isPrivate: true)
            foreign.session = store.session
            defer { foreign.shutdown() }
            check(!store.performSplitDrop(foreign.sidebarTabDrag(tabs[4])!, onto: store.splitDropTarget(target)!, edge: .left),
                  "A private window cannot transfer sidebar tabs into another private window")
            check(BrowserSplitDropGeometry.sidebarEdge(at: 0, width: 240) == .left &&
                  BrowserSplitDropGeometry.sidebarEdge(at: 239, width: 240) == .right &&
                  BrowserSplitDropGeometry.sidebarEdge(at: 120, width: 240) == nil,
                  "Sidebar split zones leave the middle of the tab available for reordering")
            let bounds = CGRect(x: 0, y: 0, width: 720, height: 500)
            check(BrowserSplitDropGeometry.pageEdge(at: CGPoint(x: 360, y: 498), in: bounds) == .top &&
                  BrowserSplitDropGeometry.pageEdge(at: CGPoint(x: 360, y: 2), in: bounds) == .bottom &&
                  BrowserSplitDropGeometry.pageEdge(at: CGPoint(x: 2, y: 250), in: bounds) == .left &&
                  BrowserSplitDropGeometry.pageEdge(at: CGPoint(x: 718, y: 250), in: bounds) == .right,
                  "All four native page edges resolve to their matching split directions")
            check(BrowserSplitDropGeometry.pageEdge(at: CGPoint(x: 240, y: 70), in: CGRect(x: 0, y: 0, width: 1200, height: 300)) == .bottom,
                  "The drop chooses the physically nearest eligible edge in a wide pane")
        }
        inWindow { store, _, _ in
            let a = store.newTab(url: URL(string: "about:blank#drag-center-a"))
            let b = store.newTab(url: URL(string: "about:blank#drag-center-b"))
            let drop = TabDrop(store: store, section: .today, before: a)
            let accepted = drop.accept(store.sidebarTabDrag(b)!, in: store.space.id, profile: store.space.effectiveProfileID)
            let order = store.space.tabs.map(\.id)
            check(accepted && store.splitLayout == nil && order.firstIndex(of: b)! < order.firstIndex(of: a)!,
                  "The existing sidebar reorder accepts typed tab drags without creating a split")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:root)}
        let pending = BrowserStore(dataRoot:root,metadataKeyAccess:MetadataKeyAccess{_,_ in throw CocoaError(.fileReadNoPermission)})
        let pendingWindow = OwnedSidebarWindow(contentRect:NSRect(x:0,y:0,width:900,height:600),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        pendingWindow.isReleasedWhenClosed = false
        let pendingDelegate = AppDelegate();pendingDelegate.windows[pendingWindow] = pending;application.fixtureWindow = pendingWindow
        let item = NSMenuItem(title:"Close",action:#selector(AppDelegate.closeTab),keyEquivalent:"w")
        check(pendingDelegate.validateMenuItem(item),"Cmd-W remains available while saved data is waiting to unlock")
        pendingDelegate.closeTab()
        check(pendingWindow.closeRequests == 1,"Cmd-W closes a waiting startup window without touching protected tabs")
        pending.shutdown();pendingDelegate.windows = [:];application.fixtureWindow = nil
        check(application.quitRequests == 0,"Every native close route leaves NSApplication termination untouched")
        func rejects(_ name:String,_ body:() throws -> Void) {do {try body();check(false,name)} catch {check(true,name)}}
        let key = SymmetricKey(size:.bits256),savedRoot = root.appendingPathComponent("folders")
        let saved = BrowserStore(dataRoot:savedRoot,keyProvider:{_ in key}),savedSpace = saved.space.id
        let folder = try saved.createTabFolder(name:"  Research  ",in:savedSpace)
        check(folder == "Research" && saved.space.folderNames == ["Research"] && saved.space.tabs.allSatisfy(\.url.isEmpty),"Creating an empty folder makes no dummy website tab")
        _ = try saved.createTabFolder(name:"Travel",in:savedSpace)
        let anotherShelf = try saved.createSpace(name: "Parallel Shelf")
        saved.selectSpace(savedSpace)
        check(saved.availableCommands.contains(.collapsePinned) && !saved.availableCommands.contains(.expandPinned),
              "An expanded shelf offers only the Collapse Pinned command")
        saved.runCommand(.collapsePinned)
        check(saved.space.pinnedShelfCollapsed == true && saved.availableCommands.contains(.expandPinned) &&
              !saved.availableCommands.contains(.collapsePinned) && BrowserCommand.expandPinned.matches("expand pin"),
              "The command closes only the active Space's shelf and offers the matching command")
        saved.selectSpace(anotherShelf)
        check(saved.space.pinnedShelfCollapsed != true, "Another Space keeps its own Pinned disclosure state")
        saved.selectSpace(savedSpace)
        rejects("Folder names reject case-insensitive duplicates") {_ = try saved.createTabFolder(name:"research",in:savedSpace)}
        rejects("Folder names reject blank names") {_ = try saved.createTabFolder(name:" \n ",in:savedSpace)}
        rejects("Folder names reject control characters") {_ = try saved.createTabFolder(name:"Bad\u{0001}Name",in:savedSpace)}
        rejects("Folder names reject excessive length") {_ = try saved.createTabFolder(name:String(repeating:"a",count:81),in:savedSpace)}
        saved.shutdown()
        let reopened = BrowserStore(dataRoot:savedRoot,keyProvider:{_ in key})
        check(reopened.space.folderNames == ["Research","Travel"],"Empty folders survive encrypted relaunch in their original order")
        check(reopened.space.pinnedShelfCollapsed == true, "The collapsed Pinned shelf survives encrypted relaunch")
        reopened.runCommand(.expandPinned)
        check(reopened.space.pinnedShelfCollapsed != true && reopened.space.folderNames == ["Research", "Travel"],
              "Expanding exposes the original saved folders")
        let bytes = try Data(contentsOf:reopened.sessionURL)
        check(bytes.range(of:Data("Research".utf8)) == nil,"Saved folder names remain inside encrypted metadata")
        reopened.shutdown()
        let namedRoot = root.appendingPathComponent("sidebar-names")
        let named = BrowserStore(dataRoot: namedRoot, keyProvider: { _ in key })
        let namedID = named.newTab(url: URL(string: "about:blank#named-tab"))
        let namedWeb = named.view(for: namedID)
        let firstName = try named.beginSidebarRename(namedID)
        try named.renameSidebarTab(firstName, to: "  Project notes  ")
        named.update(namedID) { $0.title = "Updated website title" }
        check(named.tab(namedID)?.sidebarTitle == "Project notes" && named.tab(namedID)?.title == "Updated website title" &&
              named.views[namedID] === namedWeb, "A sidebar name survives a website title change and keeps the live page mounted")
        named.showCommand(new: true)
        named.command = "Project notes"
        check(CommandPanel.options(for: named).contains { $0.id == namedID.uuidString && $0.title == "Switch to Project notes" } &&
              named.availableCommands.contains(.renameTab) && BrowserCommand.renameTab.matches("rename tab"),
              "Command search recognizes user names and the keyboard-accessible rename action")
        named.dismissCommand()
        rejects("Sidebar labels cannot contain a line separator") {
            try named.renameSidebarTab(named.beginSidebarRename(namedID), to: "First\u{2028}Second")
        }
        rejects("A stale tab editor cannot overwrite a newer sidebar name") {
            try named.renameSidebarTab(firstName, to: "Stale")
        }
        let nameEdit = try named.beginSidebarRename(namedID)
        named.toggleFavorite(namedID)
        check(named.favorites.first(where: { $0.id == namedID })?.sidebarTitle == "Project notes", "Promoting a tab to Favorites retains its custom name")
        try named.renameSidebarTab(nameEdit, to: "Reference")
        check(named.tab(namedID)?.sidebarTitle == "Reference" && named.favorites.first(where: { $0.id == namedID })?.sidebarTitle == "Reference",
              "Renaming synchronizes the Space tab and Favorites entry")
        named.shutdown()
        let restoredName = BrowserStore(dataRoot: namedRoot, keyProvider: { _ in key })
        check(restoredName.tab(namedID)?.sidebarTitle == "Reference", "Encrypted metadata restores the tab name")
        try restoredName.renameSidebarTab(restoredName.beginSidebarRename(namedID), to: "")
        check(restoredName.tab(namedID)?.customTitle == nil && restoredName.tab(namedID)?.sidebarTitle == "Updated website title",
              "Clearing the custom name restores the original pinned title")
        restoredName.shutdown()
        var legacy = Space(name:"Legacy"),legacyTab = BrowserCore.Tab(title:"Legacy pin",url:"https://example.invalid/legacy",pinned:true)
        legacyTab.folder = "Imported";legacy.tabs = [legacyTab]
        let legacyRoundTrip = try JSONDecoder().decode(Space.self,from:JSONEncoder().encode(legacy))
        check(legacyRoundTrip.folderNames == ["Imported"],"Legacy tab memberships remain visible without explicit folder definitions")
        check(legacyRoundTrip.tabs.first?.sidebarTitle == "Legacy pin", "Legacy tabs use their website-derived titles without migration")
        check(legacyRoundTrip.pinnedShelfCollapsed != true, "Legacy Spaces start with Pinned expanded")
        let topologyFixture = Space(name: "Hierarchy")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(topologyFixture)) as! [String: Any]
        json["folders"] = ["Research", "Papers", "Drafts"]
        json["folderParents"] = ["Papers": "Research", "Drafts": "Papers"]
        let importedHierarchy = try JSONDecoder().decode(Space.self, from: JSONSerialization.data(withJSONObject: json))
        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(importedHierarchy)) as! [String: Any]
        check(reencoded["folderParents"] as? [String: String] == ["Papers": "Research", "Drafts": "Papers"],
              "Saving a Space round-trips its nested folder structure")
        let nestedRoot = root.appendingPathComponent("nested-folders")
        let nested = BrowserStore(dataRoot: nestedRoot, keyProvider: { _ in key })
        let nestedSpace = nested.space.id
        let pinned = nested.newTab(url: URL(string: "https://example.invalid/subfolder")!)
        let pinnedView = nested.view(for: pinned)
        try nested.createTabFolder(name: "Research", in: nestedSpace)
        try nested.createTabFolder(name: "Papers", in: nestedSpace, parent: "Research", adding: pinned)
        try nested.createTabFolder(name: "Drafts: Notes", in: nestedSpace, parent: "Papers")
        var tree = SidebarFolderTree(space: nested.space)
        check(tree.path(to: "Drafts: Notes") == ["Research", "Papers", "Drafts: Notes"] &&
              nested.tab(pinned)?.folder == "Papers" && nested.views[pinned] === pinnedView,
              "Subfolder creation puts the original tab in its nested destination without replacing its live page")
        check(tree.visibleFolders(collapsed: ["Research"]).map(\.name) == ["Research"],
              "Collapsing a folder hides its descendants from the saved-sidebar layout")
        rejects("A folder cannot be moved into its descendant") { try nested.moveTabFolder("Research", under: "Drafts: Notes", in: nestedSpace) }
        rejects("A subfolder cannot be created under a missing parent") { try nested.createTabFolder(name: "Orphan", in: nestedSpace, parent: "Missing") }
        try nested.setTabFolderExpanded("Papers", expanded: false, in: nestedSpace)
        try nested.renameTabFolder("Papers", to: "Reading", in: nestedSpace)
        tree = SidebarFolderTree(space: nested.space)
        check(nested.tab(pinned)?.folder == "Reading" && nested.space.collapsedFolders == ["Reading"] &&
              tree.path(to: "Drafts: Notes") == ["Research", "Reading", "Drafts: Notes"],
              "Renaming a nested folder updates its tabs, descendants and disclosure state together")
        let drag = SidebarFolderDrag(spaceID: nestedSpace, name: "Drafts: Notes")
        let rootDrop = TabDrop(store: nested, section: .pinned)
        check(SidebarFolderDrag(drag.text) == drag &&
              !rootDrop.accept(SidebarFolderDrag(spaceID: UUID(), name: drag.name).text, in: nestedSpace, profile: BrowserProfile.defaultID),
              "Folder drag payloads round-trip punctuation and reject moves from another Space")
        let nestedDrop = TabDrop(store: nested, section: .pinned, folder: "Reading")
        check(rootDrop.accept(drag.text, in: nestedSpace, profile: BrowserProfile.defaultID) &&
              SidebarFolderTree(space: nested.space).parents[drag.name] == nil &&
              nestedDrop.accept(drag.text, in: nestedSpace, profile: BrowserProfile.defaultID),
              "Pinned sidebar drop routing can move a folder to the top level and nest it again")
        let movingPin = nested.newTab(url: URL(string: "https://example.invalid/drag")!)
        let oldRowTarget = TabDrop(store: nested, section: .pinned, before: pinned, folder: "Reading")
        try nested.moveTabToFolder(pinned, folder: "Drafts: Notes", in: nestedSpace)
        check(!oldRowTarget.accept(movingPin.uuidString, in: nestedSpace, profile: BrowserProfile.defaultID) &&
              nested.tab(movingPin)?.pinned == false, "An asynchronous drop cannot reuse a tab anchor that moved to another folder")
        try nested.moveTabToFolder(pinned, folder: "Reading", in: nestedSpace)
        try nested.removeTabFolder("Reading", in: nestedSpace)
        check(nested.tab(pinned)?.folder == "Research" && nested.views[pinned] === pinnedView &&
              SidebarFolderTree(space: nested.space).parents[drag.name] == "Research",
              "Removing a nested folder promotes its pins and subfolders to the parent")
        var importedHierarchySession = Session()
        importedHierarchySession.spaces = [importedHierarchy]
        try nested.importSession(importedHierarchySession, into: BrowserProfile.defaultID)
        let importedTree = nested.session.spaces.first(where: { $0.name == "Imported Hierarchy" }).map(SidebarFolderTree.init(space:))
        check(importedTree?.path(to: "Drafts") == ["Research", "Papers", "Drafts"],
              "Session import preserves folder hierarchy")
        nested.shutdown()
        let reopenedHierarchy = BrowserStore(dataRoot: nestedRoot, keyProvider: { _ in key })
        check(reopenedHierarchy.tab(pinned)?.folder == "Research" &&
              SidebarFolderTree(space: reopenedHierarchy.space).path(to: drag.name) == ["Research", drag.name],
              "The nested folder and pin survive encrypted relaunch")
        reopenedHierarchy.shutdown()
        var broken = importedHierarchy
        broken.folderParents = ["Research": "Papers", "Papers": "Research", "Drafts": "Unknown"]
        let repairedTree = SidebarFolderTree(space: broken)
        check(Set(repairedTree.visibleFolders(collapsed: []).map(\.name)) == Set(broken.folderNames) &&
              repairedTree.parents["Drafts"] == nil && repairedTree.parents.count == 1,
              "Repair preserves every folder and removes cyclic and stale parent links")
        let legacyRoot = root.appendingPathComponent("legacy-folder")
        var legacyDocument = BrowserDocument();legacyDocument.session.spaces = [legacy];legacyDocument.session.selectedSpace = legacy.id
        try MetadataStore(url:legacyRoot.appendingPathComponent("session-v2.sealed"),key:key).save(legacyDocument)
        let legacyStore = BrowserStore(dataRoot:legacyRoot,keyProvider:{_ in key})
        try legacyStore.moveTabToFolder(legacyTab.id,folder:nil,in:legacy.id)
        check(legacyStore.space.folderNames == ["Imported"],"A migrated older folder stays visible after its last tab moves out")
        legacyStore.shutdown()
        var privateKeys = 0
        let privateRoot = root.appendingPathComponent("private-folders"),temporary = BrowserStore(isPrivate:true,dataRoot:privateRoot,keyProvider:{_ in privateKeys += 1;return key})
        let target = temporary.space.id,id = temporary.newTab(url:URL(string:"https://example.invalid/folder")!),web = temporary.view(for:id)
        try temporary.renameSidebarTab(temporary.beginSidebarRename(id), to: "Temporary notes")
        check(temporary.tab(id)?.sidebarTitle == "Temporary notes" && privateKeys == 0 &&
              !FileManager.default.fileExists(atPath: temporary.sessionURL.path), "Private sidebar names stay in memory")
        try temporary.setPinnedShelfCollapsed(true, in: target)
        check(temporary.space.pinnedShelfCollapsed == true && privateKeys == 0 && !FileManager.default.fileExists(atPath: temporary.sessionURL.path),
              "Private Pinned disclosure stays in memory")
        let collapsedDrop = TabDrop(store: temporary, section: .pinned)
        check(collapsedDrop.accept(id.uuidString, in: target, profile: BrowserProfile.defaultID) &&
              temporary.tab(id)?.pinned == true && temporary.views[id] === web && temporary.space.pinnedShelfCollapsed == true,
              "A tab can be pinned directly to a collapsed shelf without reloading the page or opening the list")
        _ = try temporary.createTabFolder(name:"Work",in:target)
        check(temporary.space.pinnedShelfCollapsed != true, "Creating a folder reveals the shelf so the new folder is visible")
        rejects("Creating a folder with a vanished tab fails atomically") {_ = try temporary.createTabFolder(name:"Phantom",in:target,adding:UUID())}
        check(!temporary.space.folderNames.contains("Phantom"),"Failed create-and-move leaves no phantom empty folder")
        try temporary.moveTabToFolder(id,folder:"Work",in:target)
        check(temporary.tab(id)?.pinned == true && temporary.tab(id)?.folder == "Work" && temporary.views[id] === web,"Moving Today into a folder pins the original tab without replacing its live view")
        temporary.session.spaces[temporary.spaceIndex].collapsedFolders = ["Work"]
        try temporary.renameTabFolder("Work",to:"Projects",in:target)
        check(temporary.space.folderNames == ["Projects"] && temporary.tab(id)?.folder == "Projects" && temporary.space.collapsedFolders == ["Projects"],"Renaming updates the folder, its tabs and disclosure state together")
        _ = try temporary.createTabFolder(name:"Other",in:target)
        rejects("Renaming cannot overwrite another folder") {try temporary.renameTabFolder("Projects",to:"OTHER",in:target)}
        try temporary.removeTabFolder("Projects",in:target)
        check(temporary.tab(id)?.folder == nil && temporary.tab(id)?.pinned == true && temporary.tab(id)?.url == "https://example.invalid/folder" && temporary.views[id] === web,"Removing a folder retains its saved tabs and live views")
        rejects("Moving into a removed folder cannot silently recreate it") {try temporary.moveTabToFolder(id,folder:"Projects",in:target)}
        try temporary.moveTabToFolder(id,folder:nil,in:target)
        check(temporary.tab(id)?.pinned == true,"Moving out of a folder keeps the tab pinned")
        check(privateKeys == 0 && temporary.vault == nil && !FileManager.default.fileExists(atPath:privateRoot.path),"Private folders use no Keychain key or persistent files")
        temporary.shutdown()
        rejects("A stale folder action cannot mutate a closed Store") {_ = try temporary.createTabFolder(name:"Stale",in:target)}
        let failed = BrowserStore(dataRoot:root.appendingPathComponent("failed-folder"),keyProvider:{_ in key}),failedSpace = failed.space.id
        _ = try failed.createTabFolder(name:"Keep",in:failedSpace)
        let failedTab = failed.newTab(url:URL(string:"https://example.invalid/failed-drop")!);failed.flush()
        let originalBytes = try Data(contentsOf:failed.sessionURL),obstruction = root.appendingPathComponent("not-directory")
        try Data().write(to:obstruction);failed.vault = MetadataStore(url:obstruction.appendingPathComponent("metadata.sealed"),key:key)
        rejects("A failed folder save is reported") {try failed.renameTabFolder("Keep",to:"Unsaved",in:failedSpace)}
        let failedBytes = try Data(contentsOf:failed.sessionURL)
        check(failed.space.folderNames == ["Keep"] && failedBytes == originalBytes,"Failed folder persistence leaves both live state and the original ciphertext intact")
        failed.savingEnabled = true
        check(!failed.placeTab(failedTab,in:failedSpace,section:.pinned,folder:"Keep") && failed.tab(failedTab)?.pinned == false,"A failed drag placement cannot publish an unsaved pin or folder membership")
        failed.shutdown()
        let accounts = BrowserStore(dataRoot:root.appendingPathComponent("accounts"),keyProvider:{_ in key}),personal = accounts.space.id
        let account = try accounts.createProfile(name:"Work"),otherSpace = accounts.space.id
        let otherTab = accounts.newTab(url:URL(string:"https://example.invalid/account")!)
        _ = try accounts.createTabFolder(name:"Personal only",in:personal)
        check(accounts.space.id == otherSpace && accounts.session.spaces.first(where:{$0.id == personal})?.folderNames == ["Personal only"],"A captured Space action stays with that Space after the selection changes")
        rejects("Folder moves cannot silently cross profile boundaries") {try accounts.moveTabToFolder(otherTab,folder:"Personal only",in:personal)}
        accounts.profiles[accounts.profiles.firstIndex(where:{$0.id == account})!].pendingDataClear = true
        rejects("An unavailable profile cannot acquire folder changes") {_ = try accounts.createTabFolder(name:"Blocked",in:otherSpace)}
        accounts.shutdown()
        guard let address = ProcessInfo.processInfo.environment["ALCOVE_EXTENSION_FIXTURE_URL"],let fixture = URL(string:address) else {throw CocoaError(.fileNoSuchFile)}
        let bookmarks = BrowserStore(dataRoot:root.appendingPathComponent("bookmarks"),keyProvider:{_ in key})
        let sourceProfile = try bookmarks.createProfile(name:"Owned source"),sourceSpace = bookmarks.space.id
        bookmarks.namedDataStores[sourceProfile] = .nonPersistent()
        let liveID = bookmarks.newTab(url:fixture),liveWeb = bookmarks.view(for:liveID)
        try await ready(liveWeb,url:fixture);_ = try await liveWeb.evaluateJavaScript("document.getElementById('owned-form').value='keep-form'")
        let otherProfile = try bookmarks.createProfile(name:"Owned other"),selectedSpace = bookmarks.space.id
        bookmarks.namedDataStores[otherProfile] = .nonPersistent()
        try bookmarks.bookmarkWebsite(liveWeb)
        let form = try await liveWeb.evaluateJavaScript("document.getElementById('owned-form').value") as? String
        check(bookmarks.tab(liveID)?.pinned == true && bookmarks.views[liveID] === liveWeb && form == "keep-form","Bookmarking pins the existing main tab without reloading its form")
        check(bookmarks.space.id == selectedSpace && bookmarks.library(for:sourceProfile).bookmarks.contains(where:{$0.url == fixture.absoluteString}) && bookmarks.library(for:otherProfile).bookmarks.isEmpty,"Bookmarking uses the source profile and Space even after another account is selected")
        try bookmarks.bookmarkWebsite(liveWeb)
        check(bookmarks.session.spaces.first(where:{$0.id == sourceSpace})!.tabs.filter({$0.url == fixture.absoluteString}).count == 1,"Repeated bookmarking does not duplicate the saved tab")
        let quickURL = fixture.appendingPathComponent("quick"),quick = try bookmarks.openQuickPage(url:quickURL,profileID:sourceProfile,intendedSpaceID:sourceSpace)
        let quickWeb = bookmarks.view(for:quick);try await ready(quickWeb,url:quickURL)
        _ = try await quickWeb.evaluateJavaScript("document.getElementById('owned-form').value='quick-form'")
        try bookmarks.bookmarkQuickPage(quick)
        let quickForm = try await quickWeb.evaluateJavaScript("document.getElementById('owned-form').value") as? String
        check(bookmarks.session.spaces.first(where:{$0.id == sourceSpace})!.tabs.contains(where:{$0.pinned && $0.url == quickURL.absoluteString}) && bookmarks.quickPage(quick) != nil && bookmarks.views[quick] === quickWeb && quickForm == "quick-form","Bookmarking Quick Browse adds a source-Space pin and preserves its compact page")
        let peekURL = fixture.appendingPathComponent("peek")
        bookmarks.openPeek(peekURL,from:quickWeb)
        let peekWeb = bookmarks.quickPeekView(quick)!;try await ready(peekWeb,url:peekURL)
        _ = try await peekWeb.evaluateJavaScript("document.getElementById('owned-form').value='peek-form'")
        try bookmarks.bookmarkWebsite(peekWeb)
        let peekForm = try await peekWeb.evaluateJavaScript("document.getElementById('owned-form').value") as? String
        check(bookmarks.session.spaces.first(where:{$0.id == sourceSpace})!.tabs.contains(where:{$0.pinned && $0.url == peekURL.absoluteString}) && bookmarks.quickPeekView(quick) === peekWeb && peekForm == "peek-form","Bookmarking Peek preserves its form and pins only in the captured source Space")
        bookmarks.closeQuickPeek(quick)
        let failureBefore = bookmarks.makeDocument(),bookmarkBytes = try Data(contentsOf:bookmarks.sessionURL)
        bookmarks.vault = MetadataStore(url:obstruction.appendingPathComponent("metadata.sealed"),key:key)
        let quick2URL = fixture.appendingPathComponent("unsaved")
        quickWeb.load(URLRequest(url:quick2URL));try await ready(quickWeb,url:quick2URL)
        rejects("A bookmark save failure does not publish a phantom pin") {try bookmarks.bookmarkWebsite(quickWeb)}
        let afterBookmarkBytes = try Data(contentsOf:bookmarks.sessionURL)
        check(!bookmarks.session.spaces.flatMap(\.tabs).contains(where:{$0.url == quick2URL.absoluteString}) && bookmarks.library(for:sourceProfile).bookmarks == failureBefore.library(for:sourceProfile).bookmarks && afterBookmarkBytes == bookmarkBytes && bookmarks.views[quick] === quickWeb,"Bookmark persistence failure keeps saved pins, Library, ciphertext and live views intact")
        bookmarks.shutdown()
        print("Sidebar organization checks: \(failures) failures");exit(failures == 0 ? 0 : 1)
    }
}
