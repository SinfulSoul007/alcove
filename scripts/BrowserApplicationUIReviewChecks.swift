import AppKit
import CryptoKit
import BrowserCore

@MainActor private final class ReviewApplicationDelegate: NSObject, NSApplicationDelegate {}

@MainActor func runApplicationUIReviewChecks(root: URL, key: SymmetricKey, check: (Bool, String) -> Void) async throws {
    func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
    func foreignMenus() -> (NSMenu, NSMenu) {
        let main = NSMenu(title: "Foreign"), windows = NSMenu(title: "Window")
        let app = NSMenuItem(); app.submenu = NSMenu(title: "Foreign"); main.addItem(app)
        let item = NSMenuItem(); item.submenu = windows; main.addItem(item)
        return (main, windows)
    }
    let formerDelegate = NSApp.delegate, formerMenu = NSApp.mainMenu, formerWindows = NSApp.windowsMenu
    defer { NSApp.delegate = formerDelegate; NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindows }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("ingress"), key: key)
        defer { f.close() }
        let ui = f.ui
        NotificationCenter.default.post(name: NSApplication.willFinishLaunchingNotification, object: NSApp)
        check(NSApp.delegate === ui && f.factoryCalls == 0, "Review: bootstrap installs only the inert application delegate before engine readiness")
        let url = URL(string: "https://cold-launch.example/")!
        NSApp.delegate?.application?(NSApp, open: [url])
        f.onFactory = { _ = NSApp.delegate?.applicationShouldTerminate?(NSApp) }
        ui.engineDidStart(); _ = await wait { ui.phase == .running }
        check(f.URLBatches == [[url]] && f.quitConsiderations == 1, "Review: cold links and factory-time quit reach the proxy through the actual application delegate")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("launch-quit"), key: key)
        defer { f.close() }
        f.provider.onCreate = { _ in f.ready = false; _ = NSApp.delegate?.applicationShouldTerminate?(NSApp) }
        f.ui.engineDidStart(); _ = await wait { f.provider.creationCount == 1 }
        check(f.failures.isEmpty && f.ui.phase != .failed && f.ui.host === f.createdHost,
              "Review: a cancellable quit during native launch retains the pending host without fatal startup")
        f.ready = true; f.ui.engineQuitCancelled(); _ = await wait { f.ui.phase == .running }
        check(f.ui.phase == .running && f.factoryCalls == 1 && f.provider.creationCount == 1 && f.failures.isEmpty,
              "Review: cancelled launch-time quit resumes the same initialized application and physical window")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("query-shutdown"), key: key)
        defer { f.close() }
        // First check presents the window; the second is the proxy's startup query.
        f.provider.onCanPresent = { f.provider.onCanPresent = { f.ui.engineWillShutDown() } }
        f.ui.engineDidStart(); try await Task.sleep(for: .milliseconds(50))
        check(f.ui.phase == .stopped && f.createdHost?.terminalCleanupComplete == true,
              "Review: reentrant startup ownership queries cannot overwrite a confirmed shutdown")
    }
    do {
        let item = try OutputFixture(); defer { item.close() }
        let boundary = OutputBoundaries(), quit = OutputQuitBoundary(); boundary.deferWrite = true
        let output = PageOutputCoordinator(environment: boundary.environment)
        output.save(web: item.web, store: item.store, window: item.window, format: .pdf)
        let bytes = Data("Two browser quit attempts".utf8)
        boundary.captures[0].2(.success(bytes)); boundary.choices[0].3(item.destination)
        let f = ApplicationUIFixture(root: root.appendingPathComponent("two-quits"), key: key)
        f.output = output; f.presenter = quit.presenter
        defer { f.close() }; f.ui.engineDidStart(); _ = await wait { f.ui.phase == .running }
        var oldReplies: [Bool] = [], newReplies: [Bool] = []
        _ = f.createdHost!.applicationTerminationDecision { oldReplies.append($0) }
        _ = await wait { !quit.callbacks.isEmpty }
        EngineNativeEvents.perform { f.ui.engineQuitCancelled() }
        let decision = f.createdHost!.applicationTerminationDecision { newReplies.append($0) }
        try await Task.sleep(for: .milliseconds(30))
        boundary.pendingWrites[0](); _ = await wait { !newReplies.isEmpty }
        check(decision == .terminateLater && oldReplies.isEmpty && newReplies == [true] && (try? Data(contentsOf: item.destination)) == bytes,
              "Review: deferred cancellation retires its own attempt and cannot swallow the next quit reply")
    }
    for deferred in [false, true] {
        let dataRoot = root.appendingPathComponent(deferred ? "aged-deferred" : "aged-immediate")
        let seed = BrowserStore(pageEngine: .chromium, dataRoot: dataRoot, keyProvider: { _ in key })
        var document = seed.makeDocument(), library = seed.library(for: BrowserProfile.defaultID)
        let aged = Date().addingTimeInterval(-86400)
        let blank = QuickPage(tab: BrowserCore.Tab(title: "Saved blank", url: ""), openedAt: aged, lastActiveAt: aged)
        let link = QuickPage(tab: BrowserCore.Tab(title: "Saved link", url: "https://saved-quick.example/"), openedAt: aged, lastActiveAt: aged)
        library.quickPages = [blank, link]; document.setLibrary(library, for: BrowserProfile.defaultID)
        document.preferences.quickBrowseArchiveHours = 6; document.preferences.onboardingCompleted = true
        document.preferences.automaticUpdateChecks = false
        try seed.commitQuickDocument(document); seed.shutdown()
        let provider = PrimaryFixtureProvider()
        let host = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: dataRoot, keyProvider: { _ in key })
            if deferred { store.awaitingInitialMetadata = true; store.savingEnabled = false }
            return store
        })
        defer { host.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll(); NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindows }
        host.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let owner = host.normalOwner!
        if deferred { owner.store.awaitingInitialMetadata = false; owner.store.savingEnabled = true; host.metadataDidLoad(owner) }
        let expected = Set([blank.id, link.id])
        check(Set(owner.store.allQuickPages.map(\.id)) == expected && host.quickWindows.isEmpty && owner.store.views.isEmpty,
              "Review: aged blank and URL Quick records survive native \(deferred ? "deferred" : "immediate") startup without WK UI")
        let saved = try owner.store.vault!.load(BrowserDocument.self)!
        check(Set(saved.library(for: BrowserProfile.defaultID).quickPages?.map(\.id) ?? []) == expected,
              "Review: native \(deferred ? "deferred" : "immediate") startup does not durably archive saved Quick metadata")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("extensions"), key: key)
        defer { f.close() }; f.ui.engineDidStart(); _ = await wait { f.ui.phase == .running }
        let host = f.createdHost!, entry = f.provider.history[0]
        entry.store.requestExtensionManager(from: entry.window)
        check(entry.store.extensionManagers.isEmpty && entry.store.message?.contains("Extensions aren’t available") == true,
              "Review: native settings and sidebar extension entry cannot open a WebKit marketplace manager")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("launch-menus"), key: key)
        let (main, windows) = foreignMenus(); defer { f.close(); NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindows }
        f.provider.onCreate = { _ in NSApp.mainMenu = main; NSApp.windowsMenu = windows }
        f.ui.engineDidStart(); _ = await wait { f.ui.phase == .running }
        check(NSApp.mainMenu === main && NSApp.windowsMenu === windows, "Review: foreign menus are installed during native window launch")
        f.ui.engineRunReturned()
        check(NSApp.mainMenu === main && NSApp.windowsMenu === windows,
              "Review: cleanup does not claim menus replaced synchronously during host launch")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("closed-error"), key: key)
        defer { f.close() }; f.ui.engineDidStart(); _ = await wait { f.ui.phase == .running }
        let host = f.createdHost!, owner = host.normalOwner!
        f.provider.history[0].window.close(); _ = await wait { owner.isClosed }
        check(host.normalOwner == nil, "Review: URL rejection fixture has no surviving normal presenter")
        f.ui.application(NSApp, open: Array(repeating: URL(string: "https://overflow.example/")!, count: 65))
        _ = f.ui.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        _ = await wait { host.normalOwner != nil }
        check(host.normalOwner?.store.message?.contains("Too many") == true && host.windows.keys.contains(where: { $0.isVisible }),
              "Review: an oversized link batch remains visible after the last normal window closed")
    }
    NSApp.delegate = formerDelegate; NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindows
}
