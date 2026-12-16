#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore
import Foundation

extension EngineExtensionCatalogEntry: UBlockCatalogRow {}

/// A separate lane for the actual signed/disposable diagnostic host. It uses
/// Alcove's normal installer and private opt-in while leaving the payload intact.
@MainActor enum DerivedChromiumNativeExtensionLane {
    struct Report: Encodable {
        let process = getpid()
        let release = EngineOriginalUBlockRelease.version
        let releaseArchiveBytes = EngineOriginalUBlockRelease.archiveBytes
        let releaseSHA256 = EngineOriginalUBlockRelease.sha256
        var extensionID: String?
        var consentActions: [String] = []
        var catalogTransitions: [String] = []
        var probes: [Probe] = []
        var failure: String?
    }

    struct Probe: Encodable {
        let step: String
        let token: String
        let owner: UUID
        let privateWindow: Bool
        let profile: UUID
        let profileDirectory: String
        let tab: Int32
        let document: Int32
        let title: String
        let allowedExpected: Bool
        let requests: RequestCounts
    }

    struct RequestCounts: Codable, Equatable {
        let token: String
        let page: Int
        let control: Int
        let ad: Int
    }

    private struct FixtureError: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { detail }
    }

    private struct Browser {
        let window: NSWindow
        let store: BrowserStore
        let session: ChromiumApplicationRuntime.Application.Session
        let profileID: UUID
    }

    static func run(host: AppDelegate, runtime: ChromiumApplicationRuntime,
                    ownedOrigin: URL, evidence: URL) async throws -> Report {
        var report = Report()
        do {
            #if ALCOVE_DISPOSABLE_MAC
            try require(DisposableMacRuntime.uBlock.qualified(), "Invalid disposable Mac uBlock runtime")
            #else
            try require(CaptureRuntime.qualified(), "Requires qualified disposable macOS ARM64 and Xcode 26.5")
            #endif
            // official-filter-source.json attests the bundled rule in this release.
            try require(EngineOriginalUBlockRelease.version == "1.77.0" &&
                        EngineOriginalUBlockRelease.archiveBytes == 6_225_338 &&
                        EngineOriginalUBlockRelease.sha256 == "914f33995161f6c931a07390cd8d5985bf23f10299369c642a8bfb8e298ec8ab",
                        "The original uBlock Origin release changed. Verify the new bundled rule and update this diagnostic's source receipt.")
            let origin = try loopbackOrigin(ownedOrigin)
            try await exercise(host: host, runtime: runtime, origin: origin, report: &report)
        } catch {
            report.failure = error.localizedDescription
            try JSONEncoder().encode(report).write(to: evidence, options: .withoutOverwriting)
            throw error
        }
        try JSONEncoder().encode(report).write(to: evidence, options: .withoutOverwriting)
        return report
    }

    private static func exercise(host: AppDelegate, runtime: ChromiumApplicationRuntime,
                                 origin: URL, report: inout Report) async throws {
        guard runtime.application.engineIsReady, host.pageEngine == .chromium,
              let provider = host.primaryWindows as? ChromiumPrimaryWindows,
              let normal = host.windows.keys.lazy.compactMap({ browser(in: $0, host: host, runtime: runtime) })
                .first(where: { !$0.store.isPrivate && $0.store.extensionPopupProfileID == nil }) else {
            throw FixtureError("Missing real owned Chromium primary")
        }
        try require(runtime.application.windows.allSatisfy { !$0.isPrivate },
                    "Fixture must start without any existing private group")
        _ = try await probe("normal initially allowed", allow: true, browser: normal, origin: origin,
                            host: host, runtime: runtime, report: &report)
        let firstPrivate = try await openPrivate(host: host, runtime: runtime)
        let firstParent = try await probe("private before either install", allow: true, browser: firstPrivate,
                                         origin: origin, host: host, runtime: runtime, report: &report)

        normal.window.makeKeyAndOrderFront(nil)
        let manager = try await openManager(normal, provider: provider)
        let model = manager.model
        guard try readback(model)?.absent() == true else {
            throw FixtureError("Expected a normal registry without uBlock Origin")
        }
        report.catalogTransitions.append("normal initially absent")
        guard let managerWindow = manager.window else { throw FixtureError("Missing normal manager window") }
        model.installOriginalUBlock(from: managerWindow)
        try await confirm(in: managerWindow, message: "Install uBlock Origin?", button: "Install uBlock Origin",
                          monitoring: model)
        report.consentActions.append("normal reviewer pressed Install uBlock Origin")
        try await wait("normal uBlock installed and enabled", seconds: 90) {
            try readback(model)?.installed(enabled: true) != nil
        }
        guard let entry = try readback(model)?.installed(enabled: true) else {
            throw FixtureError("Missing approved normal catalog row")
        }
        report.extensionID = entry.id
        report.catalogTransitions.append("normal enabled, private access off")
        _ = try await probe("normal enabled blocks the script", allow: false, browser: normal, origin: origin,
                            host: host, runtime: runtime, report: &report)
        _ = try await probe("private still allowed after normal install", allow: true, browser: firstPrivate,
                            origin: origin, host: host, runtime: runtime, report: &report)

        firstPrivate.window.makeKeyAndOrderFront(nil)
        try require(provider.manageExtensions(from: firstPrivate.window, store: firstPrivate.store,
                                             profileID: firstPrivate.store.activeProfileID),
                    "The real private opt-in action refused its owned window")
        try await confirm(in: firstPrivate.window, message: "Install uBlock Origin?",
                          button: "Install and Allow Private Access")
        report.consentActions.append("private reviewer pressed Install and Allow Private Access")
        try await wait("private activation verified by the actual profile catalog", seconds: 90) {
            firstPrivate.store.message == "uBlock Origin is enabled for this private window group."
        }
        _ = try await probe("explicitly opted-in private blocks the script", allow: false, browser: firstPrivate,
                            origin: origin, host: host, runtime: runtime, report: &report)
        guard try readback(model) != nil else {
            throw FixtureError("Normal manager was unavailable before the post-opt-in refresh")
        }
        model.refresh()
        try require(model.busy, "The normal manager did not start a fresh registry read after private opt-in")
        try await wait("normal registry private access remains off after private opt-in") {
            try readback(model)?.installed(id: entry.id, enabled: true) != nil
        }
        report.catalogTransitions.append("normal private access still off after private opt-in")

        try await setEnabled(false, id: entry.id, manager: manager)
        report.catalogTransitions.append("normal disabled")
        _ = try await probe("normal disabled allows the script again", allow: true, browser: normal, origin: origin,
                            host: host, runtime: runtime, report: &report)
        _ = try await probe("private remains blocked when normal is disabled", allow: false, browser: firstPrivate,
                            origin: origin, host: host, runtime: runtime, report: &report)
        try await setEnabled(true, id: entry.id, manager: manager)
        report.catalogTransitions.append("normal re-enabled before removal")
        _ = try await probe("normal re-enabled blocks again", allow: false, browser: normal, origin: origin,
                            host: host, runtime: runtime, report: &report)

        manager.surface()
        model.query = "uBlock Origin"
        try await pressManagerButton("Remove…", in: managerWindow)
        try await confirm(in: managerWindow, message: "Remove “uBlock Origin”?", button: "Remove")
        report.consentActions.append("normal manager reviewer pressed Remove")
        try await wait("normal registry confirms the exact extension is absent") {
            try readback(model)?.absent(id: entry.id) == true
        }
        report.catalogTransitions.append("normal uninstalled")
        _ = try await probe("normal uninstall restores the script", allow: true, browser: normal, origin: origin,
                            host: host, runtime: runtime, report: &report)
        _ = try await probe("private remains blocked after normal uninstall", allow: false, browser: firstPrivate,
                            origin: origin, host: host, runtime: runtime, report: &report)

        firstPrivate.window.makeKeyAndOrderFront(nil)
        firstPrivate.window.performClose(nil)
        try await wait("every old private native owner has retired") {
            firstPrivate.session.phase == .closed && firstPrivate.session.surface.isClosed &&
                runtime.application.windows.allSatisfy { !$0.isPrivate } &&
                host.windows.values.allSatisfy { !$0.isPrivate }
        }
        let freshPrivate = try await openPrivate(host: host, runtime: runtime)
        let freshParent = try await probe("fresh private group starts without inherited filtering", allow: true,
                                         browser: freshPrivate, origin: origin, host: host, runtime: runtime, report: &report)
        try require(freshPrivate.session !== firstPrivate.session && firstParent != freshParent,
                    "The new private probe did not use a distinct private profile group")
    }

    private static func readback(_ model: BrowserNativeExtensionManagerModel) throws
        -> UBlockCatalogReadback<EngineExtensionCatalogEntry>? {
        try UBlockCatalogReadback(rows: model.catalog?.entries, version: EngineOriginalUBlockRelease.version,
                                  isClosed: model.isClosed, busy: model.busy,
                                  error: model.error, installationError: model.installationError)
    }

    private static func browser(in window: NSWindow, host: AppDelegate,
                                runtime: ChromiumApplicationRuntime) -> Browser? {
        guard let store = host.windows[window], store.pageEngine == .chromium,
              host.canPresentPrimaryWindow(window),
              let session = runtime.application.windows.first(where: {
                  $0.surface.nativeWindow === window && $0.phase == .open && $0.isPrivate == store.isPrivate
              }) else { return nil }
        return Browser(window: window, store: store, session: session, profileID: store.activeProfileID)
    }

    private static func openPrivate(host: AppDelegate, runtime: ChromiumApplicationRuntime) async throws -> Browser {
        try require(runtime.application.windows.allSatisfy { !$0.isPrivate }, "A previous private group is still live")
        host.openWindow(isPrivate: true)
        try await wait("fresh real private owner") {
            guard let window = host.activeBrowserWindow, let owned = browser(in: window, host: host, runtime: runtime)
            else { return false }
            return owned.store.isPrivate && window.isVisible
        }
        guard let window = host.activeBrowserWindow, let owned = browser(in: window, host: host, runtime: runtime),
              owned.store.isPrivate else { throw FixtureError("Fresh private window disappeared") }
        return owned
    }

    private static func openManager(_ browser: Browser, provider: ChromiumPrimaryWindows) async throws
        -> BrowserNativeExtensionManagerWindow {
        try require(provider.manageExtensions(from: browser.window, store: browser.store,
                                             profileID: browser.store.activeProfileID),
                    "Normal extension manager refused the exact owned profile")
        try await wait("authoritative normal manager catalog") {
            guard let manager = BrowserNativeExtensionManagerWindow.active,
                  manager.model.profileID == browser.store.activeProfileID else { return false }
            return try readback(manager.model) != nil
        }
        guard let manager = BrowserNativeExtensionManagerWindow.active,
              manager.model.profileID == browser.store.activeProfileID else { throw FixtureError("Normal manager disappeared") }
        return manager
    }

    private static func setEnabled(_ enabled: Bool, id: String, manager: BrowserNativeExtensionManagerWindow) async throws {
        manager.surface()
        guard let row = try readback(manager.model)?.installed(id: id, enabled: !enabled),
              manager.model.canModify(row) else {
            throw FixtureError("Normal manager did not expose the exact actionable row")
        }
        manager.model.perform(.setEnabled(id, enabled))
        try await wait("confirmed enabled=\(enabled) registry readback") {
            try readback(manager.model)?.installed(id: id, enabled: enabled) != nil
        }
    }

    private static func probe(_ step: String, allow: Bool, browser owned: Browser, origin: URL,
                              host: AppDelegate, runtime: ChromiumApplicationRuntime,
                              report: inout Report) async throws -> String {
        let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let pageURL = try route("/ubo-probe", token: token, origin: origin)
        let proofURL = try route("/ubo-proof", token: token, origin: origin)
        owned.window.makeKeyAndOrderFront(nil)
        try require(browser(in: owned.window, host: host, runtime: runtime)?.session === owned.session &&
                    owned.store.activeProfileID == owned.profileID, "Probe lost the exact owned window or profile")
        let profileID = owned.profileID
        let id = owned.store.newTab(url: pageURL)
        let titlePrefix = "Alcove uBlock \(token) control="
        try await wait(step) {
            guard let page = owned.session.activePage, page.view.window === owned.window, owned.store.focusedID == id,
                  page.url == pageURL.absoluteString, page.committedHTTPStatus == 200, page.committedDocumentCount > 0,
                  page.title.hasPrefix(titlePrefix), page.profile?.offTheRecord == owned.store.isPrivate,
                  owned.store.pageSourceOwnerID == owned.session.pageBackendOwnerID else { return false }
            return owned.store.profileID(for: id) == profileID
        }
        guard let page = owned.session.activePage, let nativeProfile = page.profile else {
            throw FixtureError("Renderer probe lost its native page")
        }
        let document = page.committedDocumentCount, title = page.title
        let parent = URL(fileURLWithPath: nativeProfile.path).lastPathComponent
        guard let storageID = EngineProfileDirectories.storageID(for: parent),
              owned.store.isPrivate ? storageID != profileID : storageID == profileID else {
            throw FixtureError("Renderer used the wrong physical profile directory")
        }
        let request = URLRequest(url: proofURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        let (data, response) = try await URLSession.shared.data(for: request)
        try require((response as? HTTPURLResponse)?.statusCode == 200 && response.url == proofURL && data.count <= 4096,
                    "Owned loopback request receipt is invalid")
        let counts = try JSONDecoder().decode(RequestCounts.self, from: data)
        try require(owned.session.activePage === page && page.view.window === owned.window && page.committedDocumentCount == document &&
                    page.url == pageURL.absoluteString && page.title == title && owned.store.activeProfileID == profileID &&
                    browser(in: owned.window, host: host, runtime: runtime)?.session === owned.session,
                    "Renderer probe changed before receipt readback")
        report.probes.append(Probe(step: step, token: token, owner: owned.session.pageBackendOwnerID,
                                   privateWindow: owned.store.isPrivate, profile: profileID, profileDirectory: parent,
                                   tab: page.tabId, document: document, title: title, allowedExpected: allow, requests: counts))
        let expectedTitle = titlePrefix + "loaded ad=" + (allow ? "loaded" : "error")
        let expectedRequests = RequestCounts(token: token, page: 1, control: 1, ad: allow ? 1 : 0)
        try require(title == expectedTitle && counts == expectedRequests,
                    "Filtering evidence differed for \(step). See actual title and server counts in the report")
        return parent
    }

    private static func confirm(in parent: NSWindow, message: String, button title: String,
                                monitoring model: BrowserNativeExtensionManagerModel? = nil) async throws {
        try await wait("owned sheet approval: \(title)", seconds: 90) {
            if let model {
                _ = try readback(model)
                try require(model.busy, "Normal uBlock installation ended before the review sheet appeared")
            }
            guard let sheet = parent.attachedSheet, sheet.sheetParent === parent, NSApp.keyWindow === sheet,
                  let view = sheet.contentView else { return false }
            return elements(view, type: NSTextField.self).contains { $0.stringValue == message } &&
                elements(view, type: NSButton.self).contains { $0.title == title && $0.isEnabled }
        }
        guard let sheet = parent.attachedSheet, sheet.sheetParent === parent, NSApp.keyWindow === sheet,
              let view = sheet.contentView else { throw FixtureError("Owned confirmation sheet changed") }
        let buttons = elements(view, type: NSButton.self).filter { $0.title == title && $0.isEnabled }
        try require(buttons.count == 1 && elements(view, type: NSTextField.self).contains { $0.stringValue == message },
                    "Native confirmation no longer matches the reviewed action")
        buttons[0].performClick(nil)
    }

    private static func elements<T: NSView>(_ root: NSView, type: T.Type) -> [T] {
        var available = [root]
        var matches: [T] = []
        var visited = 0
        while let node = available.popLast(), visited < 1024 {
            visited += 1
            if let item = node as? T { matches.append(item) }
            available.append(contentsOf: node.subviews)
        }
        return matches
    }

    private static func pressManagerButton(_ title: String, in window: NSWindow) async throws {
        try await wait("owned manager button: \(title)") {
            guard NSApp.keyWindow === window, window.attachedSheet == nil, let root = window.contentView else { return false }
            return accessibilityButtons(title, in: root).count == 1
        }
        guard NSApp.keyWindow === window, window.attachedSheet == nil, let root = window.contentView else {
            throw FixtureError("Manager button lost its exact window")
        }
        let matches = accessibilityButtons(title, in: root)
        guard matches.count == 1, let button = matches.first else { throw FixtureError("Manager button became ambiguous") }
        if let appKit = button as? NSButton, appKit.isEnabled {
            appKit.performClick(nil)
        } else {
            try require(button.accessibilityPerformPress?() == true, "Extension manager did not deliver its owned Remove action")
        }
    }

    private static func accessibilityButtons(_ title: String, in root: NSView) -> [AnyObject] {
        var pending: [AnyObject] = [root]
        var seen: Set<ObjectIdentifier> = []
        var results: [AnyObject] = []
        while let node = pending.popLast(), seen.count < 1500 {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            let role = node.accessibilityRole?()
            if role == .button && (node.accessibilityLabel?() == title || node.accessibilityTitle?() == title) {
                results.append(node)
            }
            pending.append(contentsOf: (node.accessibilityChildren?() ?? []).map { $0 as AnyObject })
        }
        return results
    }

    private static func loopbackOrigin(_ url: URL) throws -> URL {
        guard url.scheme == "http", url.host == "127.0.0.1", let port = url.port, (1...65535).contains(port),
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              url.path.isEmpty || url.path == "/" else { throw FixtureError("Use the exact owned IPv4 loopback origin") }
        return url
    }

    private static func route(_ path: String, token: String, origin: URL) throws -> URL {
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            throw FixtureError("Invalid loopback address")
        }
        components.path = path
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components.url else { throw FixtureError("Invalid loopback probe URL") }
        return url
    }

    private static func wait(_ description: String, seconds: Int = 25,
                             _ condition: () throws -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while clock.now < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw FixtureError("Timed out waiting for \(description)")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw FixtureError(message) }
    }
}

#endif

protocol UBlockCatalogRow {
    var id: String { get }
    var name: String { get }
    var version: String { get }
    var enabled: Bool { get }
    var incognito: Bool { get }
}

/// The manager retains its previous catalog when a refresh fails. Never use
/// that snapshot as evidence of the outcome of the requested operation.
struct UBlockCatalogReadback<Row: UBlockCatalogRow> {
    private let rows: [Row]
    private let version: String

    init?(rows: [Row]?, version: String, isClosed: Bool, busy: Bool,
          error: Error?, installationError: Error?) throws {
        guard !isClosed else { throw FixtureFailure("Normal extension manager closed during the diagnostic") }
        guard installationError == nil else { throw FixtureFailure("Normal uBlock installation failed") }
        guard error == nil else { throw FixtureFailure("Normal extension registry operation failed") }
        guard !busy, let rows else { return nil }
        self.rows = rows
        self.version = version
    }

    func installed(id: String? = nil, enabled: Bool) -> Row? {
        let matches = rows.filter { $0.name == "uBlock Origin" }
        guard matches.count == 1, let row = matches.first, row.version == version,
              id == nil || row.id == id, row.enabled == enabled, !row.incognito else { return nil }
        return row
    }

    func absent(id: String? = nil) -> Bool {
        !rows.contains { $0.name == "uBlock Origin" || $0.id == id }
    }
}
