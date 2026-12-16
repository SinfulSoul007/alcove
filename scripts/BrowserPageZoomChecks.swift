import AppKit
import CryptoKit
import BrowserCore

/// The real application menus, stores and stored-page wrapper run here. Only
/// the vendor page/window boundary is controlled; no Chromium runtime is loaded.
@MainActor private final class ZoomBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView()
    var context: PageContext
    var scale = 1.0
    var available = true
    var writes: [Double] = []
    var onZoomRead: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    // These members deliberately compile before the protocol learns zoom.
    var zoomFactor: Double? {
        let callback = onZoomRead; onZoomRead = nil; callback?()
        return available ? scale : nil
    }
    func setZoomFactor(_ factor: Double, expectedContext: PageContext) -> Bool {
        guard available, expectedContext == context else { return false }
        scale = factor; writes.append(factor); return true
    }
}

@MainActor private final class ZoomBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID()
    let isPrivate: Bool
    let identity = NSObject()
    var binding: StoredPageBinding
    let page: ZoomBoundaryPage
    var presentationVersion: UInt64 = 0
    var current = true
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID, pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = ZoomBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && ownerID == self.ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page, metadata: BrowserPageMetadata(title: "Zoom document", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && binding == self.binding && binding.context == page.context }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { UUID() }
    func removeObserver(_ token: UUID) {}
    func refresh() {}
}

private enum ZoomCheckError: Error { case missingWindow, focusTimeout }

@main struct BrowserPageZoomChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native checks outside the qualified disposable runner\n", stderr); exit(78) }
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
        func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 0.000001 }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 {
                if NSApp.isRunning && NSApp.isActive && window.isVisible && NSApp.keyWindow === window { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            print("FOCUS_PRECONDITION", "running", NSApp.isRunning, "active", NSApp.isActive,
                  "visible", window.isVisible, "canBecomeKey", window.canBecomeKey,
                  "keyMatches", NSApp.keyWindow === window)
            throw ZoomCheckError.focusTimeout
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-page-zoom-" + UUID().uuidString)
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
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw ZoomCheckError.missingWindow }
        let normalSource = ZoomBoundarySource(tabID: normal.store.selectedID!, isPrivate: false)
        let privateSource = ZoomBoundarySource(tabID: privateEntry.store.selectedID!, isPrivate: true)
        try normal.store.attachPageSource(normalSource, ownerID: normalSource.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try await focus(normal.window)
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium,
              "Zoom starts from a registered native page without a fallback WebKit view")
        for (title, action) in [("Zoom In", #selector(AppDelegate.zoomIn)), ("Zoom Out", #selector(AppDelegate.zoomOut)), ("Actual Size", #selector(AppDelegate.resetZoom))] {
            check(app.validateMenuItem(NSMenuItem(title: title, action: action, keyEquivalent: "")),
                  "\(title) is available for an owned native Chromium page")
        }
        let zoomEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24)!
        let accepted = NSApp.mainMenu?.performKeyEquivalent(with: zoomEvent) == true
        check(accepted && near(normalSource.page.scale, 1.1) && normalSource.page.writes.count == 1,
              "The real Cmd= menu command increases the active native page factor")
        app.zoomOut()
        check(near(normalSource.page.scale, 1), "Zoom Out decreases the active native page factor")
        normalSource.page.scale = 2; app.resetZoom()
        check(near(normalSource.page.scale, 1), "Actual Size restores the active native page to 100 percent")
        normalSource.page.scale = 2.95; app.zoomIn()
        check(near(normalSource.page.scale, 3), "Native Zoom In respects the browser maximum")
        normalSource.page.scale = 0.55; app.zoomOut()
        check(near(normalSource.page.scale, 0.5), "Native Zoom Out respects the browser minimum")
        try await focus(privateEntry.window); app.zoomIn()
        check(near(privateSource.page.scale, 1.1) && near(normalSource.page.scale, 0.5),
              "A private native window changes only its own page zoom")
        let writes = privateSource.page.writes.count
        privateEntry.store.clearingProfileID = BrowserProfile.defaultID
        check(!app.validateMenuItem(NSMenuItem(title: "Zoom In", action: #selector(AppDelegate.zoomIn), keyEquivalent: "")),
              "A native profile operation disables its zoom menu")
        app.zoomIn(); app.resetZoom()
        check(privateSource.page.writes.count == writes, "Direct zoom actions cannot bypass a pending native profile operation")
        privateEntry.store.clearingProfileID = nil
        privateSource.page.available = false
        check(!app.validateMenuItem(NSMenuItem(title: "Zoom In", action: #selector(AppDelegate.zoomIn), keyEquivalent: "")),
              "A native backend without zoom capability disables its zoom menu")
        app.zoomIn(); app.resetZoom()
        check(privateSource.page.writes.count == writes, "A backend without zoom capability receives no zoom write")
        privateSource.page.available = true
        privateSource.page.onZoomRead = {
            privateSource.binding = StoredPageBinding(tabID: privateSource.binding.tabID, context: privateSource.binding.context)
        }
        app.zoomIn()
        check(privateSource.page.writes.count == writes,
              "A stored-page generation replaced during zoom resolution receives no stale zoom write")
        check(normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Native zoom commands allocate no WebKit pages or website stores")
        print("\(checks) browser zoom checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
