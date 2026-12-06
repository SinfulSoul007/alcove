import AppKit
import CryptoKit
import BrowserCore

/// Real AppDelegate/menu/store/wrapper; only the unavailable vendor boundary
/// is controlled. A successful call is an accepted native print request, not
/// proof that Chromium rendered or spooled a document.
@MainActor private final class PrintBoundaryPage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    let view = NSView()
    let context: PageContext
    var available = true
    var requests: [PageContext] = []
    var onCapabilityRead: (() -> Void)?
    var beforePrint: (() -> Void)?
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { view }
    var navigationSnapshot: PageNavigationSnapshot? {
        PageNavigationSnapshot(context: context, state: PageNavigationState(canGoBack: false, canGoForward: false, isLoading: false))
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool { false }
    // Independently declared to compile before the production protocol changes.
    var canPrintPage: Bool {
        let action = onCapabilityRead; onCapabilityRead = nil; action?()
        return available
    }
    func printPage(expectedContext: PageContext, validating: @MainActor () -> Bool) -> Bool {
        let action = beforePrint; beforePrint = nil; action?()
        guard available, context == expectedContext, validating() else { return false }
        requests.append(expectedContext); return true
    }
}

@MainActor private final class PrintBoundarySource: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    let ownerID = UUID(), identity = NSObject()
    let isPrivate: Bool
    let page: PrintBoundaryPage
    var binding: StoredPageBinding
    var presentationVersion: UInt64 = 0
    var current = true
    init(tabID: UUID, isPrivate: Bool) {
        self.isPrivate = isPrivate
        let context = PageContext(ownerID: ownerID, profileID: BrowserProfile.defaultID,
            pageID: ObjectIdentifier(identity), isPrivate: isPrivate)
        binding = StoredPageBinding(tabID: tabID, context: context); page = PrintBoundaryPage(context)
    }
    func hasOwner(_ ownerID: UUID) -> Bool { current && self.ownerID == ownerID }
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        current && tabID == binding.tabID && profileID == binding.context.profileID ? .prepared(binding) : .unavailable
    }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), tabID == binding.tabID, profileID == binding.context.profileID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: "Print document", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { current && self.binding == binding && binding.context == page.context }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID { UUID() }
    func removeObserver(_ token: UUID) {}
    func refresh() {}
}

private enum PrintCheckError: Error { case missingWindow, missingMenu, focusTimeout }

@main struct BrowserPagePrintChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native checks outside qualified disposable runner\n", stderr); exit(78)
        }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: Print fixture precondition:", error); exit(2) }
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
            throw PrintCheckError.focusTimeout
        }
        func item(_ action: Selector, in menu: NSMenu?) -> NSMenuItem? {
            for child in menu?.items ?? [] {
                if child.action == action { return child }
                if let found = item(action, in: child.submenu) { return found }
            }
            return nil
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-print-" + UUID().uuidString)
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
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw PrintCheckError.missingWindow }
        let source = PrintBoundarySource(tabID: normal.store.selectedID!, isPrivate: false)
        let privateSource = PrintBoundarySource(tabID: privateEntry.store.selectedID!, isPrivate: true)
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try await focus(normal.window)
        guard let printItem = item(#selector(AppDelegate.printPage), in: NSApp.mainMenu) else { throw PrintCheckError.missingMenu }
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium,
              "Print begins in an actual registered native window without a WebKit page")
        check(app.validateMenuItem(printItem), "Print menu enables an owned native Chromium page")
        check(source.page.requests.isEmpty, "Print menu validation never starts printing")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!
        check(NSApp.mainMenu?.performKeyEquivalent(with: event) == true && source.page.requests == [source.page.context],
              "Actual Cmd-P requests native printing on the focused normal page")
        let normalBefore = source.page.requests.count; app.printPage()
        check(source.page.requests.count == normalBefore + 1, "Direct Print action uses the active native page")
        try await focus(privateEntry.window); app.printPage()
        check(privateSource.page.requests == [privateSource.page.context] && source.page.requests.count == normalBefore + 1,
              "Private Print requests only the exact private page")
        let before = privateSource.page.requests.count
        privateEntry.store.clearingProfileID = BrowserProfile.defaultID
        check(!app.validateMenuItem(printItem), "A native profile operation disables Print")
        app.printPage()
        check(privateSource.page.requests.count == before, "Direct Print cannot bypass a native profile operation")
        privateEntry.store.clearingProfileID = nil; privateSource.page.available = false
        check(!app.validateMenuItem(printItem), "A native page without Print capability disables Print")
        app.printPage()
        check(privateSource.page.requests.count == before, "Unsupported native printing starts no request")
        privateSource.page.available = true
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false; privateEntry.window.beginSheet(sheet)
        check(!app.validateMenuItem(printItem), "An attached native sheet disables Print")
        app.printPage()
        check(privateSource.page.requests.count == before, "Direct Print cannot start behind an attached native sheet")
        privateEntry.window.endSheet(sheet); sheet.orderOut(nil); sheet.close()
        try await focus(privateEntry.window)
        EngineNativeEvents.perform { app.printPage() }
        check(privateSource.page.requests.count == before, "Print does not execute inside native engine callback delivery")
        privateSource.page.onCapabilityRead = {
            privateSource.binding = StoredPageBinding(tabID: privateSource.binding.tabID, context: privateSource.binding.context)
        }
        app.printPage()
        check(privateSource.page.requests.count == before, "A stored generation replaced during Print resolution receives no stale print request")
        privateSource.page.beforePrint = { privateEntry.store.clearingProfileID = BrowserProfile.defaultID }
        app.printPage()
        check(privateSource.page.requests.count == before, "Final native Print authorization fences a profile operation begun during SDK resolution")
        privateEntry.store.clearingProfileID = nil; privateSource.current = false
        check(!app.validateMenuItem(printItem), "A retired native source disables Print")
        app.printPage()
        check(privateSource.page.requests.count == before, "A retired native page receives no print request")
        privateSource.current = true
        let pdf = NSMenuItem(title: "Export as PDF…", action: #selector(AppDelegate.exportPDF), keyEquivalent: "")
        let save = NSMenuItem(title: "Save Page As…", action: #selector(AppDelegate.savePage), keyEquivalent: "")
        check(!app.validateMenuItem(pdf) && !app.validateMenuItem(save), "Print capability does not enable unrelated native PDF or archive output")
        app.exportPDF(); app.savePage()
        check(privateSource.page.requests.count == before && normal.store.views.isEmpty && privateEntry.store.views.isEmpty &&
              normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Document commands create no fallback WebKit page, website store, or fabricated print export")
        print("\(checks) native Print checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
