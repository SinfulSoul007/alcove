import AppKit
import ArdiaCore
import BrowserCore
import CryptoKit
import Darwin
import Foundation

private struct SmokeFailure: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}

private func require(_ condition: Bool, _ detail: String) throws {
    if !condition { throw SmokeFailure(detail) }
}

private struct SmokeLocation {
    let root: URL
    let input: URL
    var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    private var product: URL { support.appendingPathComponent(EngineDerivedIdentity.productDirectory, isDirectory: true) }
    var engine: URL {
        product.appendingPathComponent(EngineDerivedIdentity.namespaceDirectory, isDirectory: true)
            .appendingPathComponent("Chromium", isDirectory: true)
    }
    var metadata: URL { product.appendingPathComponent("Metadata", isDirectory: true) }
    var report: URL { root.appendingPathComponent("native-core-smoke.json") }

    // Helpers compute the exact owned engine root before entering Ardia.
    // Reading input.json and creating metadata is exclusive to the browser role.
    static func inherited(_ environment: [String: String]) throws -> Self {
        #if ALCOVE_DISPOSABLE_MAC
        let scratchRoot = DisposableMacRuntime.ownedRoot(in: environment)
        #else
        let scratchRoot = environment["RUNNER_TEMP"]
        #endif
        guard let path = environment["ALCOVE_CORE_SMOKE_INPUT"], let runner = scratchRoot,
              path.hasPrefix("/"), runner.hasPrefix("/"), !path.utf8.contains(0), !runner.utf8.contains(0) else {
            throw SmokeFailure("Missing owned core smoke input")
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let root = file.deletingLastPathComponent()
        let runnerRoot = URL(fileURLWithPath: runner, isDirectory: true).resolvingSymlinksInPath()
        try require(file.path == path && file.lastPathComponent == "input.json" &&
                    root.deletingLastPathComponent().path == runnerRoot.path &&
                    root.lastPathComponent.hasPrefix("alcove-core-smoke-") &&
                    root.path == root.resolvingSymlinksInPath().path, "Invalid owned core smoke path")
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        try require((attributes[.type] as? FileAttributeType) == .typeDirectory &&
                    (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() &&
                    (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700, "Invalid owned core smoke directory")
        return Self(root: root, input: file)
    }
}

private struct SmokeInput: Decodable {
    let root: URL
    let origin: URL
    let token: String

    static func read(_ location: SmokeLocation) throws -> Self {
        let file = location.input
        try require(file.path == file.resolvingSymlinksInPath().path, "Invalid core smoke input file path")
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...4096).contains(size) else {
            throw SmokeFailure("Invalid core smoke input file")
        }
        let bytes = try Data(contentsOf: file)
        try require(bytes.count == size, "Core smoke input changed while reading")
        let input = try JSONDecoder().decode(Self.self, from: bytes)
        guard input.root.isFileURL, input.root.path == location.root.path,
              !FileManager.default.fileExists(atPath: location.report.path),
              input.origin.scheme == "http", input.origin.host == "127.0.0.1",
              let port = input.origin.port, (1...65535).contains(port),
              input.origin.query == nil, input.origin.fragment == nil,
              input.origin.user == nil, input.origin.password == nil,
              input.origin.path.isEmpty || input.origin.path == "/",
              input.token.utf8.count == 32,
              input.token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw SmokeFailure("Invalid loopback origin, run token or reused core smoke paths")
        }
        try FileManager.default.createDirectory(at: location.support, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return input
    }

    func url(_ step: String) -> URL {
        // Origin and token validation precede all uses. Step names are fixture literals.
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = "127.0.0.1"
        parts.port = origin.port
        parts.path = "/smoke/" + step
        parts.queryItems = [URLQueryItem(name: "run", value: token)]
        return parts.url!
    }
}

private struct SmokeReport: Encodable {
    struct Check: Encodable {
        let id: String
        let passed: Bool
    }
    struct MenuKey: Encodable {
        let command: String
        let windowNumber: Int
        let enabled: Bool
        let deliveries: Int
    }
    struct Page: Encodable {
        let step: String
        let owner: UUID
        let profile: UUID
        let profileDirectory: String
        let isPrivate: Bool
        let windowNumber: Int
        let tab: Int32
        let document: Int32
        let title: String
        let status: Int
        let serial: Int
        let cookie: String
        let localStorage: String
        let draft: String
    }
    let pid = getpid()
    let origin: URL
    let token: String
    let productQualified = false
    var nativePassed = false
    var error: String?
    var checks: [Check] = []
    var keys: [MenuKey] = []
    var pages: [Page] = []
    var draftMouseDeliveries = 0
    var draftKeyDeliveries = 0
}

@MainActor private final class CoreSmoke {
    private struct Browser {
        let window: NSWindow
        let store: BrowserStore
        let session: ChromiumWindowRuntime.Session
        let profile: UUID
    }

    let key = SymmetricKey(size: .bits256)
    private let input: SmokeInput
    private let location: SmokeLocation
    private(set) var report: SmokeReport

    init(input: SmokeInput, location: SmokeLocation) {
        self.input = input
        self.location = location
        report = SmokeReport(origin: input.origin, token: input.token)
    }

    func run(_ runtime: ChromiumApplicationRuntime, _ events: ChromiumApplicationUIEvents) async {
        do {
            let host: AppDelegate = try await wait("normal-ready", seconds: 40) {
                guard events.ui.phase == .running, runtime.application.engineIsReady,
                      let host = events.ui.host, host.windows.keys.contains(where: host.canPresentPrimaryWindow) else { return nil }
                return host
            }
            try await exercise(host, runtime, events.ui)
            report.nativePassed = true
        } catch {
            report.error = error.localizedDescription
            fputs("Derived Chromium core smoke: \(error.localizedDescription)\n", stderr)
        }
        do {
            try saveReport()
        } catch {
            report.nativePassed = false
            fputs("Derived Chromium core smoke report: \(error.localizedDescription)\n", stderr)
        }
        if !runtime.requestQuit() {
            report.nativePassed = false
            report.error = report.error ?? "Engine refused orderly quit"
            do { try saveReport() }
            catch { fputs("Derived Chromium core smoke report: \(error.localizedDescription)\n", stderr) }
        }
    }

    private func exercise(_ host: AppDelegate, _ runtime: ChromiumApplicationRuntime, _ ui: BrowserApplicationUI) async throws {
        let app = NSApplication.shared
        let normal = try await browser(host, runtime, isPrivate: false)
        try check("normal-ready", host.windows.count == 1 && !normal.store.awaitingInitialMetadata && normal.store.views.isEmpty)

        normal.store.navigate(input.url("first").absoluteString)
        let first = try await page("first", in: normal, cookie: "empty", local: "normal", draft: "empty")
        guard let firstTab = normal.store.focusedID, let firstPage = normal.session.activePage else {
            throw SmokeFailure("First native document lost its exact selected tab")
        }
        try check("first-rendered", first.serial == 1 && first.document > 0)

        try await typeDraft(in: firstPage, browser: normal)
        let draft = try await page("first", in: normal, cookie: "empty", local: "normal", draft: "k")
        try check("native-draft-input", normal.session.activePage === firstPage && draft.document == first.document &&
                  draft.serial == first.serial && report.draftMouseDeliveries == 1 && report.draftKeyDeliveries == 1)

        let secondURL = input.url("second").absoluteString
        normal.store.navigate(secondURL)
        let second = try await page("second", in: normal, cookie: "normal", local: "normal", after: first.document)
        let committedURL = firstPage.navigationEntries.first { $0["committed"] as? Bool == true }?["url"] as? String
        let normalHistoryRecorded = (try? await wait("committed native URL in Alcove Library", seconds: 4) {
            normal.store.library(for: second.profile).history.contains { $0.url == secondURL } ? true : nil
        }) == true
        print("Alcove Library normal history: committedURLMatches=\(committedURL == secondURL) visitRecorded=\(normalHistoryRecorded)")
        try check("navigate-in-tab", normal.store.focusedID == firstTab && normal.session.activePage === firstPage &&
                  firstPage.committedDocumentCount == second.document && second.serial == 1 &&
                  committedURL == secondURL && normalHistoryRecorded)
        try await menu(host, "back", key: "[", code: 33, in: normal.window)
        let back = try await page("first", in: normal, local: "normal", after: second.document)
        try check("history-back", normal.store.focusedID == firstTab && normal.session.activePage === firstPage &&
                  (back.cookie == "normal" || (back.serial == first.serial && back.cookie == "empty")))
        try await menu(host, "forward", key: "]", code: 30, in: normal.window)
        let forward = try await page("second", in: normal, cookie: "normal", local: "normal", after: back.document)
        try check("history-forward", normal.store.focusedID == firstTab && normal.session.activePage === firstPage)
        try await menu(host, "reload", key: "r", code: 15, in: normal.window)
        let reload = try await page("second", in: normal, cookie: "normal", local: "normal", after: forward.document,
                                    freshServerSerialAfter: max(forward.serial, second.serial))
        try check("reload-network", normal.store.focusedID == firstTab && normal.session.activePage === firstPage &&
                  reload.serial > forward.serial && reload.serial > second.serial)

        let backgroundAdoption = await exerciseNativeBackgroundTab(in: normal, selectedID: firstTab, selectedPage: firstPage)
        try await menu(host, "new-tab", key: "t", code: 17, in: normal.window)
        try await waitFor("Cmd-T opened the native new-tab command") {
            normal.store.commandVisible && normal.store.commandOpensNewTab
        }
        normal.store.navigate(input.url("extra").absoluteString)
        let extra = try await page("extra", in: normal, cookie: "normal", local: "normal")
        guard let extraTab = normal.store.focusedID, let extraPage = normal.session.activePage else {
            throw SmokeFailure("Second native tab lost selection")
        }
        try check("second-tab", backgroundAdoption && extraTab != firstTab && extra.tab != first.tab && extraPage !== firstPage &&
                  normal.store.tab(firstTab) != nil && normal.session.context(for: firstPage) != nil)
        try await menu(host, "close-tab", key: "w", code: 13, in: normal.window)
        try await waitFor("selected native tab closed and the first tab remained") {
            extraPage.closed && normal.store.tab(extraTab) == nil && normal.session.context(for: extraPage) == nil &&
                normal.store.focusedID == firstTab && normal.session.activePage === firstPage &&
                normal.window.isVisible && host.windows[normal.window] === normal.store &&
                normal.session.phase == .open
        }
        try check("closes-selected-tab", true)

        try await menu(host, "close-tab", key: "w", code: 13, in: normal.window)
        try await waitFor("actual final native tab and window retirement") {
            firstPage.closed && self.retired(normal, host, runtime)
        }
        try check("closes-last-window", host.windows.isEmpty && runtime.application.windows.isEmpty)
        try await waitFor("no browser window remains key or main") {
            NSApp.keyWindow == nil && host.activeBrowserWindow == nil
        }
        try await Task.sleep(for: .milliseconds(120))
        try check("app-alive-no-window", NSApp === app && runtime.application.engineIsReady &&
                  NSApp.delegate === ui && ui.phase == .running && ui.host === host &&
                  NSApp.mainMenu === host.builtMainMenu && host.windows.isEmpty && runtime.application.windows.isEmpty)
        try await menu(host, "new-window", key: "n", code: 45, in: nil)
        let reopened = try await browser(host, runtime, isPrivate: false)
        try check("new-window-command", reopened.window !== normal.window && reopened.session !== normal.session &&
                  reopened.session.pageBackendOwnerID != normal.session.pageBackendOwnerID && reopened.profile == normal.profile)
        reopened.store.navigate(input.url("normal-read").absoluteString)
        let normalState = try await page("normal-read", in: reopened, cookie: "normal", local: "normal")
        try check("normal-storage-reopened", normalState.profileDirectory == first.profileDirectory)

        try await menu(host, "new-private", key: "N", code: 45, in: reopened.window)
        let privateBrowser = try await browser(host, runtime, isPrivate: true)
        privateBrowser.store.navigate(input.url("private-read").absoluteString)
        let privateState = try await page("private-read", in: privateBrowser, cookie: "empty", local: "empty")
        try check("private-storage-initially-empty", privateState.profileDirectory != normalState.profileDirectory &&
                  privateState.owner != normalState.owner && privateState.isPrivate)
        privateBrowser.store.navigate(input.url("private-write").absoluteString)
        let privateWrite = try await page("private-write", in: privateBrowser, cookie: "empty", local: "private", after: privateState.document)
        privateBrowser.store.navigate(input.url("private-check").absoluteString)
        let privateCheck = try await page("private-check", in: privateBrowser, cookie: "private", local: "private", after: privateWrite.document)
        try check("private-storage-local", privateState.tab == privateCheck.tab &&
                  privateState.profileDirectory == privateWrite.profileDirectory &&
                  privateState.profileDirectory == privateCheck.profileDirectory)

        try await focus(reopened.window)
        reopened.store.navigate(input.url("normal-after").absoluteString)
        let normalAfter = try await page("normal-after", in: reopened, cookie: "normal", local: "normal", after: normalState.document)
        let privateURLs = Set(["private-read", "private-write", "private-check"].map { input.url($0).absoluteString })
        let privateHistoryEmpty = privateBrowser.store.profileLibraries.allSatisfy { $0.library.history.isEmpty }
        let normalHistoryIsolated = reopened.store.library(for: normalAfter.profile).history.allSatisfy { !privateURLs.contains($0.url) }
        print("Alcove Library private history: privateLibraryEmpty=\(privateHistoryEmpty) normalLibraryIsolated=\(normalHistoryIsolated)")
        try check("normal-storage-unaffected", normalAfter.profileDirectory == normalState.profileDirectory &&
                  normalAfter.owner == normalState.owner && normalAfter.tab == normalState.tab && !normalAfter.isPrivate &&
                  privateHistoryEmpty && normalHistoryIsolated)
        try await focus(privateBrowser.window)
        try await menu(host, "close-tab", key: "w", code: 13, in: privateBrowser.window)
        try await waitFor("old private owner fully retired") {
            self.retired(privateBrowser, host, runtime) && host.windows.values.allSatisfy { !$0.isPrivate } &&
                runtime.application.windows.allSatisfy { !$0.isPrivate }
        }
        try check("private-owner-retired", host.windows[reopened.window] === reopened.store && reopened.session.phase == .open)

        try await focus(reopened.window)
        try await menu(host, "new-private", key: "N", code: 45, in: reopened.window)
        let fresh = try await browser(host, runtime, isPrivate: true)
        fresh.store.navigate(input.url("private-fresh").absoluteString)
        let freshState = try await page("private-fresh", in: fresh, cookie: "empty", local: "empty")
        try check("private-group-reset", fresh.window !== privateBrowser.window && fresh.session !== privateBrowser.session &&
                  freshState.owner != privateState.owner && freshState.profileDirectory != privateState.profileDirectory &&
                  freshState.profileDirectory != normalState.profileDirectory)
    }

    private func browser(_ host: AppDelegate, _ runtime: ChromiumApplicationRuntime, isPrivate: Bool) async throws -> Browser {
        try await wait("exact \(isPrivate ? "private" : "normal") native window") {
            guard let window = NSApp.keyWindow, host.activeBrowserWindow === window, window.isVisible,
                  let store = host.windows[window], store.pageEngine == .chromium && store.isPrivate == isPrivate,
                  host.canPresentPrimaryWindow(window), !store.awaitingInitialMetadata, store.views.isEmpty,
                  let session = runtime.application.windows.first(where: {
                      $0.surface.nativeWindow === window && $0.phase == .open && $0.isPrivate == isPrivate
                  }), session.pageBackendOwnerID == store.pageSourceOwnerID else { return nil }
            return Browser(window: window, store: store, session: session, profile: store.activeProfileID)
        }
    }

    private func retired(_ browser: Browser, _ host: AppDelegate, _ runtime: ChromiumApplicationRuntime) -> Bool {
        browser.session.phase == .closed && browser.session.surface.isClosed && !browser.window.isVisible &&
            host.windows[browser.window] == nil && !runtime.application.windows.contains { $0 === browser.session }
    }

    private func exerciseNativeBackgroundTab(in browser: Browser, selectedID: UUID, selectedPage: ArdiaCoreTab) async -> Bool {
        let store = browser.store, session = browser.session, owner = session.surface.owner
        let ownerID = session.pageBackendOwnerID
        guard !EngineNativeEvents.isDelivering, !store.isPrivate,
              let source = store.pageSource as? ChromiumStoredPages, let attachment = store.pageSourceAttachmentID,
              let profile = selectedPage.profile, !profile.offTheRecord, !profile.destroyed,
              session.context(for: selectedPage)?.profileID == browser.profile else {
            print("Native background tab: exact normal window or profile unavailable")
            return false
        }
        let spaceID = store.space.id, document = selectedPage.committedDocumentCount
        func ownsWindow() -> Bool {
            !EngineNativeEvents.isDelivering && session.phase == .open && session.surface.isAvailable &&
                session.surface.nativeWindow === browser.window && !profile.destroyed
        }
        func selectionPreserved() -> Bool {
            ownsWindow() && session.activePage === selectedPage && selectedPage.committedDocumentCount == document &&
                store.pageSource === source && store.pageSourceAttachmentID == attachment && store.pageSourceOwnerID == ownerID &&
                store.activeProfileID == browser.profile && store.space.id == spaceID &&
                store.selectedID == selectedID && store.focusedID == selectedID
        }
        guard selectionPreserved() else {
            print("Native background tab: original selection unavailable")
            return false
        }
        let originalRows = Set(store.session.spaces.flatMap(\.tabs).map(\.id))
        let originalPages = Set(owner.tabs(for: profile).map(ObjectIdentifier.init))
        // Enter through the actual engine surface so this insertion starts without an Alcove model row.
        let opened: ArdiaCoreTab? = owner.openTab("", profile: profile, foreground: false)
        guard let blank = opened,
              !originalPages.contains(ObjectIdentifier(blank)), blank !== selectedPage else {
            print("Native background tab: no new native page")
            return false
        }
        let binding: StoredPageBinding? = try? await wait("adopted native background blank", seconds: 5) {
            guard selectionPreserved(),
                  !blank.closed, blank.profile === profile, blank.url.isEmpty || blank.url == "about:blank",
                  let id = source.knownTabID(for: blank), !originalRows.contains(id),
                  let binding = source.cachedNativeTabBinding(for: blank, ownerID: ownerID), binding.tabID == id,
                  binding.context.pageID == ObjectIdentifier(blank), binding.context.profileID == browser.profile,
                  !binding.context.isPrivate, session.context(for: blank) == binding.context,
                  store.space.tabs.contains(where: { $0.id == id && $0.url == "about:blank" }),
                  source.resolve(tabID: id, profileID: browser.profile, ownerID: ownerID)?.binding == binding,
                  selectionPreserved() else { return nil }
            return binding
        }
        if ownsWindow(), !blank.closed, blank.profile === profile,
           owner.tabs(for: profile).contains(where: { $0 === blank }) {
            blank.close()
        }
        let removed = (try? await wait("native background blank and exact model removal", seconds: 5) {
            guard selectionPreserved(), blank.closed, session.context(for: blank) == nil,
                  source.knownTabID(for: blank) == nil,
                  binding.map({ store.tab($0.tabID) == nil }) ?? true,
                  Set(store.session.spaces.flatMap(\.tabs).map(\.id)) == originalRows,
                  Set(owner.tabs(for: profile).map(ObjectIdentifier.init)) == originalPages,
                  selectionPreserved() else { return nil }
            return true
        }) == true
        print("Native background tab: adopted=\(binding != nil) removed=\(removed)")
        return binding != nil && removed
    }

    private func page(_ step: String, in browser: Browser, cookie: String? = nil, local: String,
                      draft: String? = nil, after document: Int32 = 0,
                      freshServerSerialAfter previousSerial: Int = 0) async throws -> SmokeReport.Page {
        let url = input.url(step).absoluteString
        let prefix = "Alcove Smoke \(input.token) \(step) #"
        let observed: SmokeReport.Page = try await wait("rendered \(step) with exact native owner and document") {
            guard browser.session.phase == .open, browser.window.isVisible,
                  let tab = browser.session.activePage, tab.view.window === browser.window, !tab.view.visibleRect.isEmpty,
                  let selected = browser.store.focusedID, browser.store.profileID(for: selected) == browser.profile,
                  let context = browser.session.context(for: tab), context.ownerID == browser.session.pageBackendOwnerID,
                  let mounted = browser.store.pagePresentation(forTabID: selected)?.resolve(),
                  mounted.binding.context == context, mounted.view === tab.view, mounted.window === browser.window,
                  browser.session.phase == .open, browser.session.activePage === tab, browser.store.focusedID == selected,
                  browser.store.activeProfileID == browser.profile, browser.store.views.isEmpty,
                  browser.store.pageSourceOwnerID == browser.session.pageBackendOwnerID,
                  tab.url == url, !tab.loading, tab.committedHTTPStatus == 200, tab.committedDocumentCount > document,
                  let profile = tab.profile, profile.offTheRecord == browser.store.isPrivate,
                  tab.title.hasPrefix(prefix) else { return nil }
            let fields = tab.title.dropFirst(prefix.count).split(separator: " ")
            let path = URL(fileURLWithPath: profile.path)
            guard fields.count == 4, let serial = Int(fields[0]), (1...100).contains(serial), serial > previousSerial,
                  fields[1].hasPrefix("cookie="), fields[2].hasPrefix("local="), fields[3].hasPrefix("draft="),
                  path.deletingLastPathComponent().path == self.location.engine.path,
                  let storage = EngineProfileDirectories.storageID(for: path.lastPathComponent),
                  browser.store.isPrivate ? storage != browser.profile : storage == browser.profile else { return nil }
            let incoming = String(fields[1].dropFirst(7)), stored = String(fields[2].dropFirst(6)), text = String(fields[3].dropFirst(6))
            guard ["empty", "normal", "private"].contains(incoming), ["empty", "normal", "private"].contains(stored),
                  text == "empty" || text == "k", draft == nil || text == draft else { return nil }
            return SmokeReport.Page(step: step, owner: browser.session.pageBackendOwnerID, profile: browser.profile,
                                    profileDirectory: path.lastPathComponent, isPrivate: browser.store.isPrivate,
                                    windowNumber: browser.window.windowNumber,
                                    tab: tab.tabId, document: tab.committedDocumentCount, title: tab.title, status: Int(tab.committedHTTPStatus),
                                    serial: serial, cookie: incoming, localStorage: stored, draft: text)
        }
        report.pages.append(observed)
        try require((cookie == nil || observed.cookie == cookie) && observed.localStorage == local,
                    "Storage differs at \(step). See actual renderer title and independent HTTP record")
        return observed
    }

    private func focus(_ window: NSWindow) async throws {
        window.makeKeyAndOrderFront(nil)
        try await waitFor("exact owned key window") { window.isKeyWindow && NSApp.keyWindow === window }
    }

    private func menu(_ host: AppDelegate, _ name: String, key: String, code: UInt16, in window: NSWindow?) async throws {
        guard let main = NSApp.mainMenu, main === host.builtMainMenu else {
            throw SmokeFailure("Lost the production menu for \(name)")
        }
        let modifiers: NSEvent.ModifierFlags = key == "N" ? [.command, .shift] : .command
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        func matchingItem(in menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                var flags = item.keyEquivalentModifierMask.intersection(relevant)
                if item.keyEquivalent.utf8.count == 1,
                   let character = item.keyEquivalent.utf8.first, (65...90).contains(character) { flags.insert(.shift) }
                if item.target === host && item.action != nil &&
                    item.keyEquivalent.lowercased() == key.lowercased() && flags == modifiers {
                    return item
                }
                if let submenu = item.submenu, let found = matchingItem(in: submenu) { return found }
            }
            return nil
        }
        guard let item = matchingItem(in: main) else { throw SmokeFailure("No production menu item for \(name)") }
        try await waitFor("production menu enabled for \(name)") { host.validateMenuItem(item) }
        item.menu?.update()
        try require(item.isEnabled && NSApp.keyWindow === window && NSApp.mainMenu === main &&
                    (window == nil || window?.isVisible == true), "Lost enabled menu or exact key window for \(name)")
        let number = window?.windowNumber ?? 0
        let time = ProcessInfo.processInfo.systemUptime
        var deliveries = 0
        guard let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            if event.window === window && event.windowNumber == number && event.timestamp == time &&
                event.characters == key && event.keyCode == code &&
                event.modifierFlags.intersection(.deviceIndependentFlagsMask) == modifiers {
                deliveries += 1
            }
            return event
        }) else { throw SmokeFailure("Could not install owned key observation") }
        defer {
            NSEvent.removeMonitor(monitor)
            report.keys.append(SmokeReport.MenuKey(command: name, windowNumber: number, enabled: true, deliveries: deliveries))
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: time,
                                               windowNumber: number, context: nil, characters: key,
                                               charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else {
                throw SmokeFailure("AppKit refused \(name) key event")
            }
            NSApp.postEvent(event, atStart: false)
        }
        try await waitFor("owned key delivery for \(name)") { deliveries > 0 }
        try require(deliveries == 1, "Duplicate owned key delivery for \(name)")
    }

    private func typeDraft(in page: ArdiaCoreTab, browser: Browser) async throws {
        try require(NSApp.keyWindow === browser.window && page.view.window === browser.window &&
                    browser.session.activePage === page, "Draft lost exact native page ownership")
        let center = NSPoint(x: page.view.bounds.midX, y: page.view.bounds.midY)
        try require(page.view.visibleRect.contains(center), "Draft input center is clipped")
        let whereInWindow = page.view.convert(center, to: nil)
        let mouseTime = ProcessInfo.processInfo.systemUptime
        var keyTime: Double = -1
        guard let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown], handler: { event in
            if event.window === browser.window {
                if event.type == .leftMouseDown && event.timestamp == mouseTime && event.locationInWindow == whereInWindow {
                    self.report.draftMouseDeliveries += 1
                }
                if event.type == .keyDown && event.timestamp == keyTime && event.characters == "k" &&
                    event.keyCode == 40 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                    self.report.draftKeyDeliveries += 1
                }
            }
            return event
        }) else { throw SmokeFailure("Could not install owned input observation") }
        defer { NSEvent.removeMonitor(monitor) }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: whereInWindow, modifierFlags: [], timestamp: mouseTime,
                                                 windowNumber: browser.window.windowNumber, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: 1) else { throw SmokeFailure("Could not create owned pointer event") }
            NSApp.postEvent(event, atStart: false)
        }
        try await waitFor("owned pointer delivery") { self.report.draftMouseDeliveries > 0 }
        try require(NSApp.keyWindow === browser.window && page.view.window === browser.window &&
                    browser.session.activePage === page, "Draft focus moved after pointer delivery")
        keyTime = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: keyTime,
                                                windowNumber: browser.window.windowNumber, context: nil, characters: "k",
                                                charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40) else {
                throw SmokeFailure("Could not create owned draft key")
            }
            NSApp.postEvent(event, atStart: false)
        }
        try await waitFor("owned draft key delivery") { self.report.draftKeyDeliveries > 0 }
    }

    private func check(_ id: String, _ passed: Bool) throws {
        report.checks.append(SmokeReport.Check(id: id, passed: passed))
        print("\(passed ? "PASS" : "FAIL"): \(id)")
        try require(passed, id)
    }

    private func wait<T>(_ label: String, seconds: Int = 12, _ observe: () -> T?) async throws -> T {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while clock.now < deadline {
            if let value = observe() { return value }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw SmokeFailure("Timed out waiting for \(label)")
    }

    private func waitFor(_ label: String, _ ready: () -> Bool) async throws {
        _ = try await wait(label) { ready() ? true : nil }
    }

    private func saveReport() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: location.report, options: [.atomic])
    }
}

let status: Int32 = MainActor.assumeIsolated {
    do {
        let location = try SmokeLocation.inherited(ProcessInfo.processInfo.environment)
        let launch = try EngineLaunchPlan(arguments: CommandLine.arguments, dataRoot: location.engine)
        if launch.role == .helper {
            return try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                   engineStorage: .alcoveDerivedV1) { _ in
                throw SmokeFailure("A helper attempted to initialize core smoke UI")
            }.run()
        }
        #if ALCOVE_DISPOSABLE_MAC
        try require(DisposableMacRuntime.coreSmoke.qualified(), "Invalid disposable Mac core smoke owner")
        #else
        try require(CaptureRuntime.qualified(), "Requires qualified hosted macOS 26 ARM64 and Xcode/SDK 26.5")
        #endif
        let smoke = try CoreSmoke(input: SmokeInput.read(location), location: location)
        let runtime = try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                       engineStorage: .alcoveDerivedV1) { runtime in
            let events = try ChromiumApplicationUIEvents(runtime: runtime,
                makeServices: { ChromiumPreviewServices(runtime: runtime, ui: $0) },
                openURLs: { ChromiumPreviewServices.open($0, in: $1) }, openArguments: { _, _ in },
                makeStore: { isPrivate, engine in
                    let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: location.metadata,
                                             keyProvider: { _ in smoke.key })
                    if !isPrivate {
                        store.preferences.onboardingCompleted = true
                        store.onboardingVisible = false
                    }
                    return store
                })
            Task { @MainActor in await smoke.run(runtime, events) }
            return events
        }
        let result = try runtime.run()
        return smoke.report.nativePassed ? result : 1
    } catch {
        fputs("Derived Chromium core smoke startup: \(error.localizedDescription)\n", stderr)
        return 1
    }
}
exit(status)
