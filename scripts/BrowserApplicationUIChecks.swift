import AppKit
import CryptoKit
import BrowserCore

private enum ApplicationUITestError: Error { case expected, missing }
@MainActor private final class ApplicationFormerDelegate: NSObject, NSApplicationDelegate {}

@MainActor final class ApplicationUIFixture {
    let root: URL, key: SymmetricKey, role: EngineProcessRole
    let provider = PrimaryFixtureProvider()
    var ready = true, failFactory = false, stopInsideFactory = false
    var factoryCalls = 0, factoryInsideDelivery = false, quitConsiderations = 0, menuChanges = 0
    var failures: [Error] = [], URLBatches: [[URL]] = [], arguments: [[String]] = []
    var callbacksInsideDelivery = false
    var onFactory: (() -> Void)?, onMakeStore: ((BrowserStore) -> Void)?
    var createdHost: AppDelegate?
    var output: PageOutputCoordinator?, presenter: PageOutputQuitPresenter?
    init(root: URL, key: SymmetricKey, role: EngineProcessRole = .browser) {
        self.root = root; self.key = key; self.role = role
    }
    lazy var ui: BrowserApplicationUI = BrowserApplicationUI(role: role, isReady: { [weak self] in self?.ready == true }, makeHost: { [weak self] in
        guard let self else { throw ApplicationUITestError.missing }
        factoryCalls += 1; factoryInsideDelivery = EngineNativeEvents.isDelivering
        onFactory?()
        if failFactory { throw ApplicationUITestError.expected }
        let root = root, key = key
        let host = AppDelegate(pageOutput: output, quitPresenter: presenter, primaryWindows: provider, makeStore: { [weak self] isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private-" + UUID().uuidString : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
            self?.onMakeStore?(store)
            return store
        })
        createdHost = host
        if stopInsideFactory { ui.engineWillShutDown() }
        return host
    }, consideringQuit: { [weak self] in self?.quitConsiderations += 1 }, failed: { [weak self] in self?.failures.append($0) },
        openURLs: { [weak self] urls, _ in
            self?.callbacksInsideDelivery = EngineNativeEvents.isDelivering; self?.URLBatches.append(urls)
        }, launchArguments: ["https://launch.example/", "--retained-user-argument"], openArguments: { [weak self] args, _ in
            self?.callbacksInsideDelivery = EngineNativeEvents.isDelivering; self?.arguments.append(args)
        }, menusChanged: { [weak self] in self?.menuChanges += 1 })
    func close() {
        ui.engineRunReturned(); provider.closeAll()
        createdHost?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }
}

@MainActor func runBrowserApplicationUIChecks(root: URL, key: SymmetricKey,
                                             check: (Bool, String) -> Void) async throws {
    let menu = NSApp.mainMenu, windowsMenu = NSApp.windowsMenu
    let provider = PrimaryFixtureProvider()
    let app = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
        let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
            dataRoot: root.appendingPathComponent(UUID().uuidString), keyProvider: { _ in key })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        store.preferences.automaticUpdateChecks = false; store.preferences.quickBrowseArchiveHours = 0
        _ = try! store.openQuickPage()
        return store
    })
    defer {
        for quick in Array(app.quickWindows.values) { quick.window?.close() }
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        provider.closeAll(); NSApp.mainMenu = menu; NSApp.windowsMenu = windowsMenu
    }
    app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    check(provider.creationCount == 1 && app.windows.count == 1,
          "Native application startup presents primary UI for a saved Quick-only session")
    check(app.quickWindows.isEmpty,
          "Native application startup never creates a fallback WebKit Quick window")
    check(app.normalOwner?.store.allQuickPages.count == 1,
          "Native startup preserves saved Quick metadata while its native service is pending")
    check(app.normalOwner?.store.views.isEmpty == true && app.normalOwner?.store.namedDataStores.isEmpty == true,
          "Native application startup allocates no fallback WebKit page or website store")
    // Finish the existing-API regression before testing the new application proxy.
    for quick in Array(app.quickWindows.values) { quick.window?.close() }
    app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll()
    NSApp.mainMenu = menu; NSApp.windowsMenu = windowsMenu
    try await runApplicationProxyChecks(root: root.appendingPathComponent("proxy"), key: key, check: check)
    try await runApplicationUIReviewChecks(root: root.appendingPathComponent("review"), key: key, check: check)
}

@MainActor private func runApplicationProxyChecks(root: URL, key: SymmetricKey,
                                                 check: (Bool, String) -> Void) async throws {
    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else { throw ApplicationUITestError.expected }
    }
    let formerDelegate = NSApp.delegate, formerMenu = NSApp.mainMenu, formerWindowsMenu = NSApp.windowsMenu
    defer { NSApp.delegate = formerDelegate; NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("helper"), key: key, role: .helper)
        defer { f.close() }
        f.ui.engineDidStart(); try await Task.sleep(for: .milliseconds(30))
        check(f.factoryCalls == 0 && f.createdHost == nil && f.provider.history.isEmpty && NSApp.mainMenu === formerMenu,
              "Engine helper role never creates application UI or changes native menus")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("readiness"), key: key)
        defer { f.close() }; f.ready = false
        EngineNativeEvents.perform { f.ui.engineDidStart() }
        check(f.factoryCalls == 0, "Native engine startup does not create UI inside its callback")
        try await wait { f.ui.phase == .idle }
        check(f.factoryCalls == 0 && f.ui.host == nil, "Queued application startup revalidates actual engine readiness")
        f.ready = true; f.ui.engineQuitCancelled(); try await wait { f.ui.phase == .running }
        let timer = f.createdHost?.updateTimer
        f.ui.engineDidStart(); f.createdHost?.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        check(f.factoryCalls == 1 && f.provider.creationCount == 1 && f.createdHost?.updateTimer === timer && f.menuChanges == 1,
              "Native application host and launch resources initialize exactly once")
        check(!f.factoryInsideDelivery && !f.callbacksInsideDelivery && f.arguments == [["https://launch.example/", "--retained-user-argument"]],
              "Deferred launch arguments retain exact order outside native delivery")
        let beforeSidebar = f.createdHost?.normalOwner?.store.sidebarVisible
        check(f.ui.isReservedKey(key: "S", unshiftedKey: "s", modifiers: [.command, .capsLock]) &&
              f.ui.isReservedKey(key: "S", unshiftedKey: "s", modifiers: [.command, .shift]) &&
              !f.ui.isReservedKey(key: "c", unshiftedKey: "c", modifiers: .command) &&
              !f.ui.isReservedKey(key: "s", unshiftedKey: "s", modifiers: .option),
              "Native key reservation follows owned menu modifiers and preserves page editing shortcuts")
        check(f.createdHost?.normalOwner?.store.sidebarVisible == beforeSidebar && f.provider.creationCount == 1,
              "Classifying native shortcuts never executes their menu actions")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!
        check(f.ui.isReservedKeyEvent(event), "Native key-event reservation uses the actual owned menu")
        let host = f.createdHost!
        EngineNativeEvents.perform {
            f.ui.engineWillShutDown()
            check(!host.terminalCleanupComplete && f.ui.phase == .stopping,
                  "Engine shutdown revokes scheduled UI immediately but leaves native delivery before cleanup")
        }
        try await wait { f.ui.phase == .stopped }
        check(host.terminalCleanupComplete && f.provider.shutdownCount == 1 && NSApp.mainMenu === formerMenu &&
              (NSApp.delegate as AnyObject?) === (formerDelegate as AnyObject?),
              "Confirmed native shutdown cleans the host and restores owned application identities")
    }
    for reentrant in [false, true] {
        let f = ApplicationUIFixture(root: root.appendingPathComponent(reentrant ? "reentrant" : "preempted"), key: key)
        defer { f.close() }; f.stopInsideFactory = reentrant
        f.ui.engineDidStart()
        if !reentrant { f.ui.engineWillShutDown() }
        try await wait { f.ui.phase == .stopped }
        check(f.provider.history.isEmpty && f.ui.host == nil && (f.createdHost?.terminalCleanupComplete ?? true),
              "Shutdown racing queued or reentrant UI creation cannot publish an application host")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("URLs"), key: key)
        defer { f.close() }
        let a = URL(string: "https://first.example/path")!, b = URL(string: "https://second.example/path")!
        f.ui.application(NSApp, open: [a]); f.ui.application(NSApp, open: [b]); f.ui.engineDidStart()
        try await wait { f.ui.phase == .running && !f.URLBatches.isEmpty }
        check(f.URLBatches == [[a, b]] && !f.callbacksInsideDelivery,
              "Native URL events preserve pre-start order and leave native delivery before service routing")
        f.ui.application(NSApp, open: Array(repeating: a, count: 65))
        try await Task.sleep(for: .milliseconds(30))
        check(f.URLBatches.count == 1 && f.createdHost?.normalOwner?.store.message?.contains("Too many") == true,
              "Oversized native URL batches are rejected visibly rather than partially routed")
        f.ui.application(NSApp, open: [URL(string: "https://long.example/" + String(repeating: "a", count: 16384))!])
        try await Task.sleep(for: .milliseconds(30))
        check(f.URLBatches.count == 1, "Native URL delivery rejects a single overlong link")
        f.ready = false; f.ui.application(NSApp, open: [b])
        _ = f.ui.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try await Task.sleep(for: .milliseconds(30))
        check(f.URLBatches.count == 1 && f.provider.creationCount == 1,
              "Quit readiness gates defer URL and reopen actions without allocating windows")
        f.ready = true; f.ui.engineQuitCancelled(); try await wait { f.URLBatches.count == 2 }
        check(f.URLBatches[1] == [b] && f.provider.creationCount == 1,
              "Cancelled engine quit drains waiting application events once")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("closed-during-quit"), key: key)
        defer { f.close() }; f.ui.engineDidStart(); try await wait { f.ui.phase == .running }
        let host = f.createdHost!, entry = f.provider.history[0], owner = host.primaryOwners[f.provider.history[0].window]!
        check(f.ui.applicationShouldTerminate(NSApp) == .terminateNow && f.quitConsiderations == 1,
              "Application delegate forwards host quit checks and notifies engine lifetime without calling terminate")
        entry.window.close(); try await wait { host.windows[entry.window] == nil }
        check(owner.leaseCount == 1 && !owner.isClosed, "Closing during an accepted quit retains its saved-window lease until the engine decides")
        f.ui.engineQuitCancelled(); try await wait { owner.isClosed }
        check(owner.leaseCount == 0 && f.ui.phase == .running && !host.applicationShouldTerminateAfterLastWindowClosed(NSApp),
              "Engine quit cancellation retires already closed leases while retaining application lifetime")
        _ = f.ui.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try await wait { f.provider.creationCount == 2 }
        check(host.windows.count == 1 && host.normalOwner?.isClosed == false,
              "Native application reopens a normal writer after a cancelled last-window quit")
    }
    do {
        let item = try OutputFixture(); defer { item.close() }
        let boundary = OutputBoundaries(), quit = OutputQuitBoundary()
        boundary.deferWrite = true
        let output = PageOutputCoordinator(environment: boundary.environment)
        output.save(web: item.web, store: item.store, window: item.window, format: .pdf)
        boundary.captures[0].2(.success(Data("Accepted browser output".utf8))); boundary.choices[0].3(item.destination)
        let f = ApplicationUIFixture(root: root.appendingPathComponent("output-quit"), key: key)
        f.output = output; f.presenter = quit.presenter
        defer { f.close() }; f.ui.engineDidStart(); try await wait { f.ui.phase == .running }
        var replies: [Bool] = []
        check(f.createdHost!.applicationTerminationDecision(reply: { replies.append($0) }) == .terminateLater,
              "Native termination retains the existing accepted-output wait contract")
        try await wait { !quit.callbacks.isEmpty }
        quit.callbacks[0](.quitNow)
        EngineNativeEvents.perform { f.ui.engineQuitCancelled() }
        try await Task.sleep(for: .milliseconds(30))
        check(replies.isEmpty && quit.cancellations == 1 && output.pendingWriteCount == 1,
              "Native quit cancellation invalidates an already queued positive reply without discarding accepted IO")
        boundary.pendingWrites[0](); try await Task.sleep(for: .milliseconds(30)); quit.callbacks[0](.quitNow)
        check(replies.isEmpty && (try? Data(contentsOf: item.destination)) == Data("Accepted browser output".utf8),
              "Settled accepted output and stale choices cannot revive a cancelled native termination")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("failed"), key: key)
        defer { f.close() }; f.failFactory = true; f.ui.engineDidStart(); try await wait { f.ui.phase == .failed }
        check(f.failures.count == 1 && f.ui.startupFailure != nil && f.ui.host == nil && NSApp.mainMenu === formerMenu,
              "Application factory failure remains inspectable without publishing menus or windows")
        f.ui.engineRunReturned()
        check(f.ui.phase == .stopped, "A native run return finishes UI failure cleanup synchronously")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("partial-failure"), key: key)
        defer { f.close() }; f.provider.failAfter = 1
        f.ui.engineDidStart(); try await wait { f.ui.phase == .failed }
        let host = f.createdHost!, owner = host.normalOwner!
        check(f.ui.host === host && f.failures.count == 1 && host.windows.count == 1 && owner.leaseCount == 1 && !owner.isClosed && f.provider.shutdownCount == 0,
              "Failed native presentation retains its registered physical window and writer until actual shutdown")
        f.ui.engineRunReturned()
        let creations = f.provider.creationCount
        f.ui.application(NSApp, open: [URL(string: "https://stale.example/")!])
        _ = f.ui.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        f.ui.engineDidStart(); f.ui.engineQuitCancelled(); try await Task.sleep(for: .milliseconds(30))
        check(owner.isClosed && f.ui.host == nil && f.provider.shutdownCount == 1 && f.provider.creationCount == creations && f.URLBatches.isEmpty,
              "Terminal application state rejects stale start, cancellation, URL and reopen events")
    }
    do {
        let f = ApplicationUIFixture(root: root.appendingPathComponent("foreign"), key: key)
        defer { f.close() }; f.ui.engineDidStart(); try await wait { f.ui.phase == .running }
        let foreign = ApplicationFormerDelegate(), menu = NSMenu(title: "Foreign"), windowMenu = NSMenu(title: "Window")
        let appItem = NSMenuItem(); appItem.submenu = NSMenu(title: "Foreign"); menu.addItem(appItem)
        let windowItem = NSMenuItem(); windowItem.submenu = windowMenu; menu.addItem(windowItem)
        NSApp.delegate = foreign; NSApp.mainMenu = menu; NSApp.windowsMenu = windowMenu
        check(NSApp.delegate === foreign && NSApp.mainMenu === menu && NSApp.windowsMenu === windowMenu,
              "Foreign application identities are installed before native cleanup is exercised")
        f.ui.engineRunReturned(); f.ui.engineRunReturned()
        check(f.ui.phase == .stopped && f.provider.shutdownCount == 1 && f.provider.queriesAfterShutdown == 0,
              "Run return without native shutdown performs idempotent cleanup without a stopped provider query")
        check(NSApp.delegate === foreign && NSApp.mainMenu === menu && NSApp.windowsMenu === windowMenu,
              "Native UI cleanup never overwrites a foreign application delegate or menu")
        NSApp.delegate = formerDelegate; NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
    }
}
