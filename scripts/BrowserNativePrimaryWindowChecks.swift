import AppKit
import CryptoKit
import BrowserCore

@MainActor final class PrimaryFixtureWindowDelegate: NSObject, NSWindowDelegate {
    var shouldClose: (@MainActor (NSWindow) -> Bool)?
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        EngineNativeEvents.perform { shouldClose?(sender) ?? true }
    }
}

@MainActor func runBrowserNativePrimaryWindowChecks(root: URL, key: SymmetricKey,
                                                   check: (Bool, String) -> Void) async throws {
    try await runSharedWriterCloseChecks(root: root.appendingPathComponent("shared-writer"), key: key, check: check)
    try await runPrimaryProviderChecks(root: root.appendingPathComponent("provider"), key: key, check: check)
}

@MainActor private func runSharedWriterCloseChecks(root: URL, key: SymmetricKey,
                                                  check: (Bool, String) -> Void) async throws {
    let store = BrowserStore(pageEngine: .chromium, dataRoot: root,
                             keyProvider: { _ in key })
    let app = AppDelegate(), owner = app.makeOwner(store)
    let closing = try owner.acquirePrimaryStore()
    let surviving = try owner.acquirePrimaryStore(copying: store, focus: false, claimSelection: false)
    let closingLease = closing.lease, survivingLease = surviving.lease
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = NSView(frame: window.contentView!.bounds), foreign = NSView(frame: NSRect(x: 4, y: 4, width: 20, height: 20))
    content.addSubview(foreign); window.contentView = content
    let nativeDelegate = PrimaryFixtureWindowDelegate(); window.delegate = nativeDelegate
    let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                               styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    otherWindow.isReleasedWhenClosed = false; otherWindow.delegate = nativeDelegate
    app.windows[window] = store; app.primaryOwners[window] = owner; app.primaryLeases[window] = closingLease
    app.windows[otherWindow] = surviving.store; app.primaryOwners[otherWindow] = owner; app.primaryLeases[otherWindow] = survivingLease
    let source = SourceFixture(tabID: store.selectedID!, profileID: BrowserProfile.defaultID)
    try store.attachPageSource(source, ownerID: source.ownerID)
    defer {
        app.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: otherWindow))
        owner.shutdown(); store.shutdown()
        window.contentView = nil; window.close(); otherWindow.contentView = nil; otherWindow.close()
        withExtendedLifetime(nativeDelegate) {}
    }

    app.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
    check(app.windows[window] == nil && app.primaryLeases[window] == nil && app.windows[otherWindow] === surviving.store && owner.leaseCount == 1 && !store.isShuttingDown,
          "Native primary close removes one logical registration while its shared writer survives")
    check(window.contentView === content && window.delegate === nativeDelegate && foreign.superview === content,
          "Native primary close preserves the engine's content, delegate and foreign subviews")
    check(store.pageSource == nil && source.callbacks.isEmpty,
          "Confirmed native primary close detaches its source even while the writer survives")
}

private enum PrimaryFixtureError: Error { case requested, missingWindow, focusTimeout }

/// A real AppKit window with opaque engine-owned content/delegate. No Chromium.
@MainActor final class PrimaryFixtureProvider: BrowserPrimaryWindowProviding {
    @MainActor final class Entry {
        let window: NSWindow, store: BrowserStore, content: NSView, foreign: NSView
        let updates: UpdateController
        let delegate = PrimaryFixtureWindowDelegate()
        let callbacks: BrowserPrimaryWindowCallbacks
        var observations: [NSObjectProtocol] = []
        var closed = false, cancelClose = false, closeWasInDelivery = false, presentationReady = false
        init(window: NSWindow, store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) {
            self.window = window; self.store = store; self.updates = updates; self.callbacks = callbacks
            content = NSView(frame: window.contentView!.bounds)
            foreign = NSView(frame: NSRect(x: 3, y: 3, width: 24, height: 24))
            content.addSubview(foreign); window.contentView = content; window.delegate = delegate
            delegate.shouldClose = { [weak self] window in
                guard let self else { return true }
                closeWasInDelivery = EngineNativeEvents.isDelivering
                return callbacks.shouldClose(window) && !cancelClose
            }
        }
    }
    let engine = BrowserPageEngine.chromium
    var entries: [NSWindow: Entry] = [:], history: [Entry] = []
    var creationCount = 0, failBefore: Int?, failAfter: Int?
    var stopped = false, shutdownCount = 0, queriesAfterShutdown = 0
    var onCreate: ((NSWindow) -> Void)?, onCanPresent: (() -> Void)?
    func createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow {
        creationCount += 1
        if creationCount == failBefore { throw PrimaryFixtureError.requested }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let entry = Entry(window: window, store: store, updates: updates, callbacks: callbacks)
        entries[window] = entry; history.append(entry)
        let events: [(Notification.Name, BrowserPrimaryWindowEvent)] = [
            (NSWindow.didBecomeKeyNotification, .becameKey), (NSWindow.didResignKeyNotification, .resignedKey),
            (NSWindow.didMoveNotification, .moved), (NSWindow.didResizeNotification, .resized),
            (NSWindow.willCloseNotification, .closed)]
        for (name, event) in events {
            entry.observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak entry] _ in
                MainActor.assumeIsolated {
                    guard let entry else { return }
                    if name == NSWindow.willCloseNotification { entry.closed = true }
                    entry.callbacks.changed(entry.window, event)
                }
            })
        }
        try callbacks.register(window)
        if creationCount == failAfter { throw PrimaryFixtureError.requested }
        entry.presentationReady = true
        let action = onCreate; onCreate = nil; action?(window)
        return window
    }
    func owns(_ window: NSWindow, store: BrowserStore) -> Bool {
        if stopped { queriesAfterShutdown += 1; return false }
        return entries[window].map { $0.store === store && !$0.closed } ?? false
    }
    func canPresent(_ window: NSWindow, store: BrowserStore) -> Bool {
        let action = onCanPresent; onCanPresent = nil; action?()
        return owns(window, store: store) && entries[window]?.presentationReady == true
    }
    func hasConfirmedClose(_ window: NSWindow) -> Bool { entries[window]?.closed == true }
    func retireWindow(_ window: NSWindow) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        entry.observations.forEach(NotificationCenter.default.removeObserver); entry.observations.removeAll()
        entry.delegate.shouldClose = nil
    }
    func shutdown() {
        guard !stopped else { return }; stopped = true; shutdownCount += 1
        for window in Array(entries.keys) { retireWindow(window) }
    }
    func closeAll() {
        shutdown()
        for entry in history { entry.window.contentView = nil; entry.window.close() }
        history.removeAll()
    }
}

@MainActor private func runPrimaryProviderChecks(root: URL, key: SymmetricKey,
                                                 check: (Bool, String) -> Void) async throws {
    func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
    let policy = NSApp.activationPolicy(), menu = NSApp.mainMenu
    NSApp.setActivationPolicy(.regular)
    defer { NSApp.mainMenu = menu; NSApp.setActivationPolicy(policy) }
    func creator(_ scope: String, preparing: Bool = false, restoring: Bool = false) -> @MainActor (Bool, BrowserPageEngine) -> BrowserStore {
        { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(scope + "-" + UUID().uuidString), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false
            if preparing { store.awaitingInitialMetadata = true; store.savingEnabled = false }
            if restoring {
                let ids = (0..<3).map { _ in UUID() }
                let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
                store.savedWindowRestore = BrowserWindowRestoreState(records: ids.enumerated().map { index, id in
                    BrowserWindowRestoreRecord(selection: BrowserWindowSelection(id: id, session: store.session),
                                               frame: BrowserWindowFrame(x: Double(visible.minX) + 20 + Double(index * 30),
                                                   y: Double(visible.minY) + 20 + Double(index * 30),
                                                   width: min(900, Double(visible.width) - 120), height: min(540, Double(visible.height) - 120)))
                }, focusedWindowID: ids[1], assignments: [:])
            }
            return store
        }
    }
    do {
        let create = creator("private-updates")
        let first = create(true, .chromium), second = create(true, .chromium)
        defer { first.shutdown(); second.shutdown() }
        var requests = 0
        let shared = UpdateController(installedTag: "v0.25.0", trustedSigningKey: Curve25519.Signing.PrivateKey().publicKey,
                                      product: .chromiumPreview, transport: { _ in
            requests += 1
            return (Data("[]".utf8), HTTPURLResponse(url: UpdateCatalog.apiURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let target = first.updateController(using: shared)
        let other = second.updateController(using: shared)
        first.preferences.updateChannel = UpdateChannel.stable.rawValue
        first.showUpdates(using: shared)
        let checked = await wait { target.result == .upToDate }
        check(checked && first.updatesVisible && target.checkedChannel == .stable && requests == 1 &&
              shared.checkedChannel == nil && other.checkedChannel == nil && !second.updatesVisible,
              "A private update command checks only its own panel and channel")
    }
    do {
        let provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("role"))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true)
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw PrimaryFixtureError.missingWindow }
        check(app.pageEngine == .chromium && provider.history.count == 2 && provider.history.allSatisfy { $0.store.pageEngine == .chromium },
              "New normal and private primary stores inherit one immutable application engine")
        check(normal.updates === app.updates && privateEntry.updates !== normal.updates &&
              privateEntry.updates === privateEntry.store.updateController(using: app.updates) &&
              privateEntry.updates.product == app.updates.product && privateEntry.updates.updatesEnabled == app.updates.updatesEnabled,
              "The native private window mounts its own updater with the same product and eligibility")
        check(provider.history.allSatisfy { $0.store.views.isEmpty && $0.store.namedDataStores.isEmpty && $0.store.privateDataStore == nil && $0.store.privateUserContentController == nil && $0.store.extensionHosting == nil },
              "Native primary creation allocates no fallback WK page, storage or controller")
        check(normal.window.delegate === normal.delegate && normal.window.contentView === normal.content && normal.foreign.superview === normal.content,
              "Native primary registration preserves the provider's delegate and content ownership")
        let id = normal.store.selectedID!
        normal.store.update(id) { $0.url = "https://owned-native.example/" }
        let source = SourceFixture(tabID: id, profileID: BrowserProfile.defaultID)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        normal.window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        guard await wait({ NSApp.keyWindow === normal.window }) else { throw PrimaryFixtureError.focusTimeout }
        app.back()
        check(app.activePageBackend?.engine == .chromium && source.page.calls == [.back],
              "Application navigation targets the registered native page backend")
        app.buildMenu()
        privateEntry.window.makeKeyAndOrderFront(nil)
        guard await wait({ NSApp.keyWindow === privateEntry.window }) else { throw PrimaryFixtureError.focusTimeout }
        let privateOwner = app.primaryOwners[privateEntry.window]!, lease = app.primaryLeases[privateEntry.window]!
        privateEntry.cancelClose = true; app.closeTab()
        check(privateEntry.window.isVisible && app.primaryLeases[privateEntry.window] == lease && !privateOwner.isClosed,
              "Cancelled native startup-window close retains its store and logical lease")
        check(privateEntry.closeWasInDelivery, "Native host close veto stays inside native delivery")
        privateEntry.cancelClose = false
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: privateEntry.window.windowNumber,
            context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!
        let accepted = NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        let closed = await wait { app.windows[privateEntry.window] == nil }
        check(accepted && closed && privateEntry.closed && privateOwner.isClosed,
              "Real CmdW menu closes an unbound native startup window without a page source")
        check(privateEntry.window.contentView === privateEntry.content && privateEntry.window.delegate === privateEntry.delegate,
              "Confirmed menu close leaves engine-owned AppKit content and delegate intact")
        check(app.windows[normal.window] === normal.store && !normal.store.isShuttingDown,
              "Closing a private native window preserves the normal writer")
        normal.window.close()
        _ = await wait { app.windows[normal.window] == nil }
        check(source.callbacks.isEmpty && normal.store.pageSource == nil,
              "Application close retires the closed native source attachment")
        check(!app.applicationShouldTerminateAfterLastWindowClosed(NSApp),
              "Closing the last native primary window retains application lifetime policy")
    }
    for after in [false, true] {
        let provider = PrimaryFixtureProvider()
        if after { provider.failAfter = 1 } else { provider.failBefore = 1 }
        let app = AppDelegate(primaryWindows: provider, makeStore: creator(after ? "after" : "before"))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        check(app.lastPrimaryWindowError != nil, "Primary creation errors remain available for startup handling")
        if after {
            guard let entry = provider.history.first, let owner = app.primaryOwners[entry.window] else { throw PrimaryFixtureError.missingWindow }
            check(owner.leaseCount == 1 && !owner.isClosed && app.windows[entry.window] === entry.store,
                  "A registered native window keeps its writer and lease when UI creation throws")
            entry.window.close(); _ = await wait { app.windows[entry.window] == nil }
            check(owner.isClosed && owner.leaseCount == 0, "Confirmed close releases a failed registered creation exactly once")
        } else {
            check(app.windows.isEmpty && app.primaryLeases.isEmpty && app.owners.isEmpty,
                  "A failure before native registration releases its unpresented writer lease")
        }
    }
    do {
        let provider = PrimaryFixtureProvider(); provider.failBefore = 2
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("restore", restoring: true))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        check(provider.creationCount == 3 && app.windows.count == 2 && app.normalOwner?.leaseCount == 2,
              "Restoration continues after one failed window without leaking unpresented leases")
        check(provider.history.count == 2 && provider.history.allSatisfy { $0.updates === app.updates },
              "Restored normal windows share one update offer and download")
        check(app.lastPrimaryWindowError != nil && app.windows.values.allSatisfy { $0.pageEngine == .chromium },
              "Partially successful native restoration retains the failure and exact engine role")
    }
    do {
        let provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("waiting", preparing: true))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        guard let entry = provider.history.first, let owner = app.primaryOwners[entry.window] else { throw PrimaryFixtureError.missingWindow }
        let lease = app.primaryLeases[entry.window]
        check(entry.store.awaitingInitialMetadata && entry.store.pageSource == nil && app.browserStore(in: entry.window) === entry.store,
              "Native primary UI can register while saved metadata and profiles are pending")
        entry.store.awaitingInitialMetadata = false; entry.store.savingEnabled = true
        app.metadataDidLoad(owner)
        check(provider.creationCount == 1 && app.windows[entry.window] === entry.store && app.primaryLeases[entry.window] == lease,
              "Metadata readiness adopts the same native startup window and lease")
    }
    do {
        let provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("stale"))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        let first = provider.history[0]
        first.window.close()
        check(app.browserStore(in: first.window) == nil,
              "Confirmed native closure revokes active-window lookup before queued model cleanup")
        app.openWindow(isPrivate: false)
        guard provider.history.count == 2 else { throw PrimaryFixtureError.missingWindow }
        let replacement = provider.history[1]
        _ = await wait { app.windows[first.window] == nil }
        first.callbacks.changed(replacement.window, .closed)
        first.callbacks.changed(first.window, .becameKey)
        try? await Task.sleep(for: .milliseconds(30))
        check(app.windows[replacement.window] === replacement.store && !replacement.store.isShuttingDown,
              "Stale native callbacks cannot close or reassign a replacement window")
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        _ = app.browserStore(in: replacement.window)
        check(provider.shutdownCount == 1 && provider.queriesAfterShutdown == 0,
              "Terminal cleanup is idempotent and lookup avoids a stopped native provider")
    }
    do {
        let provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("waiting-reopen", preparing: true))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        let first = provider.history[0], owner = app.primaryOwners[provider.history[0].window]!
        first.window.close()
        app.openWindow(isPrivate: false)
        guard provider.history.count == 2 else { throw PrimaryFixtureError.missingWindow }
        let replacement = provider.history[1]
        check(replacement.store === first.store && !owner.isClosed,
              "Reopening a metadata-waiting native primary retains the same live writer")
        replacement.store.awaitingInitialMetadata = false; replacement.store.savingEnabled = true
        let source = SourceFixture(tabID: replacement.store.selectedID!, profileID: BrowserProfile.defaultID)
        try replacement.store.attachPageSource(source, ownerID: source.ownerID)
        _ = await wait { app.windows[first.window] == nil }
        check(replacement.store.extensionWindows[.primary]?.window === replacement.window,
              "Old native close cleanup preserves the replacement primary registration")
        check(replacement.store.pageSource === source && !source.callbacks.isEmpty,
              "Old native close cleanup preserves the replacement source attachment")
        check(owner.leaseCount == 1 && app.windows[replacement.window] === replacement.store,
              "Reopen handoff retires only the old physical lease")
    }
    do {
        let provider = PrimaryFixtureProvider()
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("waiting-restore", preparing: true, restoring: true))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        let first = provider.history[0], owner = app.primaryOwners[provider.history[0].window]!
        let saved = first.store.savedWindowRestore!
        first.window.close()
        first.store.awaitingInitialMetadata = false; first.store.savingEnabled = true
        app.metadataDidLoad(owner)
        _ = await wait { app.windows[first.window] == nil }
        check(app.windows.count == 3 && owner.leaseCount == 3 && !owner.isClosed,
              "Metadata arriving before deferred native close restores all saved windows")
        let expectedIDs = Set(saved.records.map { $0.selection.id })
        check(Set(app.windows.values.compactMap(\.windowGroupID)) == expectedIDs && first.store.savedWindowRestore == nil,
              "Deferred-close restoration retains the exact saved window identities")
        check(app.normalWindow.flatMap { app.windows[$0]?.windowGroupID } == saved.focusedWindowID,
              "Deferred-close restoration preserves saved focus")
        check(saved.records.allSatisfy { record in
            guard let frame = record.frame, let window = app.windows.first(where: { $0.value.windowGroupID == record.selection.id })?.key else { return false }
            return abs(window.frame.minX - frame.x) <= 1 && abs(window.frame.minY - frame.y) <= 1 && abs(window.frame.width - frame.width) <= 1 && abs(window.frame.height - frame.height) <= 1
        }, "Deferred-close restoration preserves each saved frame")
    }
    do {
        let provider = PrimaryFixtureProvider(); provider.failAfter = 1
        let app = AppDelegate(primaryWindows: provider, makeStore: creator("failed-reopen"))
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll() }
        app.openWindow(isPrivate: false)
        let failed = provider.history[0], owner = app.primaryOwners[provider.history[0].window]!
        app.openWindow(isPrivate: false)
        check(provider.history.count == 2 && app.normalWindow !== failed.window && app.windows.count == 2,
              "Reopen creates usable primary UI after a registered presentation failure")
        check(owner.leaseCount == 2 && provider.entries[failed.window] != nil,
              "A failed native presentation retains physical ownership while its replacement opens")
    }
}
