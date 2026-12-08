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
    var saveRequests: [PageContext] = []
    var onCapabilityRead: (() -> Void)?
    var beforePrint: (() -> Void)?
    var afterPrintDispatch: (() -> Void)?
    var acceptsPrint = true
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
        requests.append(expectedContext)
        let dispatched = afterPrintDispatch; afterPrintDispatch = nil; dispatched?()
        return acceptsPrint
    }
    var canSavePage: Bool { available }
    func savePage(expectedContext: PageContext, validating: @MainActor () -> Bool) -> Bool {
        guard available, context == expectedContext, validating() else { return false }
        saveRequests.append(expectedContext); return true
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
        setbuf(stdout, nil)
        print("PRINT_STAGE watchdog-armed runtime-limit=90s"); fflush(stdout)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) {
            fputs("FAIL: Print fixture timeout after 90 seconds; inspect the last PRINT_STAGE marker\n", stderr)
            fflush(stderr)
            _exit(124)
        }
        print("PRINT_STAGE before-app-setup"); fflush(stdout)
        NSApplication.shared.setActivationPolicy(.regular)
        print("PRINT_STAGE after-app-setup"); fflush(stdout)
        Task { @MainActor in
            do { exit(try await run()) } catch { print("FAIL: Print fixture precondition:", error); exit(2) }
        }
        print("PRINT_STAGE before-app-run"); fflush(stdout)
        NSApp.run()
        print("PRINT_STAGE after-app-run"); fflush(stdout)
    }
    @MainActor static func run() async throws -> Int32 {
        func stage(_ value: String) { print("PRINT_STAGE", value); fflush(stdout) }
        stage("run-entered")
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name)
        }
        func focus(_ window: NSWindow, _ label: String) async throws {
            stage("before-focus " + label)
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 {
                if NSApp.isRunning && NSApp.isActive && window.isVisible && NSApp.keyWindow === window { stage("after-focus " + label); return }
                try await Task.sleep(for: .milliseconds(10))
            }
            print("FOCUS_PRECONDITION", NSApp.isRunning, NSApp.isActive, window.isVisible, NSApp.keyWindow === window)
            stage("focus-timeout " + label)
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
        func printAction(_ label: String) {
            stage("before-print-action " + label)
            app.printPage()
            stage("after-print-action " + label)
        }
        defer {
            stage("before-app-cleanup")
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); provider.closeAll()
            NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
            stage("after-app-cleanup")
        }
        stage("before-open-windows")
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        stage("after-open-windows")
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else { throw PrintCheckError.missingWindow }
        let source = PrintBoundarySource(tabID: normal.store.selectedID!, isPrivate: false)
        let privateSource = PrintBoundarySource(tabID: privateEntry.store.selectedID!, isPrivate: true)
        normal.content.addSubview(source.page.view); privateEntry.content.addSubview(privateSource.page.view)
        try normal.store.attachPageSource(source, ownerID: source.ownerID)
        try privateEntry.store.attachPageSource(privateSource, ownerID: privateSource.ownerID)
        try await focus(normal.window, "normal")
        guard let printItem = item(#selector(AppDelegate.printPage), in: NSApp.mainMenu) else { throw PrintCheckError.missingMenu }
        check(app.activeWebView == nil && app.activePageBackend?.engine == .chromium,
              "Print begins in an actual registered native window without a WebKit page")
        check(app.validateMenuItem(printItem), "Print menu enables an owned native Chromium page")
        check(source.page.requests.isEmpty, "Print menu validation never starts printing")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: normal.window.windowNumber,
            context: nil, characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!
        stage("before-cmd-p")
        let acceptedCmdP = NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        stage("after-cmd-p")
        check(acceptedCmdP && source.page.requests == [source.page.context],
              "Actual Cmd-P requests native printing on the focused normal page")
        let normalBefore = source.page.requests.count; printAction("normal")
        check(source.page.requests.count == normalBefore + 1, "Direct Print action uses the active native page")
        try await focus(privateEntry.window, "private"); printAction("private")
        check(privateSource.page.requests == [privateSource.page.context] && source.page.requests.count == normalBefore + 1,
              "Private Print requests only the exact private page")
        let before = privateSource.page.requests.count
        privateEntry.store.clearingProfileID = BrowserProfile.defaultID
        check(!app.validateMenuItem(printItem), "A native profile operation disables Print")
        printAction("profile-operation")
        check(privateSource.page.requests.count == before, "Direct Print cannot bypass a native profile operation")
        privateEntry.store.clearingProfileID = nil; privateSource.page.available = false
        check(!app.validateMenuItem(printItem), "A native page without Print capability disables Print")
        printAction("unsupported")
        check(privateSource.page.requests.count == before, "Unsupported native printing starts no request")
        privateSource.page.available = true
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        stage("before-begin-sheet")
        privateEntry.window.beginSheet(sheet, completionHandler: { _ in })
        stage("after-begin-sheet")
        check(!app.validateMenuItem(printItem), "An attached native sheet disables Print")
        printAction("attached-sheet")
        check(privateSource.page.requests.count == before, "Direct Print cannot start behind an attached native sheet")
        stage("before-end-sheet")
        privateEntry.window.endSheet(sheet)
        stage("after-end-sheet")
        sheet.orderOut(nil); sheet.close()
        stage("after-sheet-close")
        try await focus(privateEntry.window, "after-sheet")
        EngineNativeEvents.perform { printAction("native-delivery") }
        check(privateSource.page.requests.count == before, "Print does not execute inside native engine callback delivery")
        privateSource.page.onCapabilityRead = {
            privateSource.binding = StoredPageBinding(tabID: privateSource.binding.tabID, context: privateSource.binding.context)
        }
        printAction("stale-generation")
        check(privateSource.page.requests.count == before, "A stored generation replaced during Print resolution receives no stale print request")
        privateSource.page.beforePrint = { privateEntry.store.clearingProfileID = BrowserProfile.defaultID }
        printAction("profile-reentry")
        check(privateSource.page.requests.count == before, "Final native Print authorization fences a profile operation begun during SDK resolution")
        privateEntry.store.clearingProfileID = nil; privateSource.current = false
        check(!app.validateMenuItem(printItem), "A retired native source disables Print")
        printAction("retired-source")
        check(privateSource.page.requests.count == before, "A retired native page receives no print request")
        privateSource.current = true
        let pdf = NSMenuItem(title: "Export as PDF…", action: #selector(AppDelegate.exportPDF), keyEquivalent: "")
        let save = NSMenuItem(title: "Save Page As…", action: #selector(AppDelegate.savePage), keyEquivalent: "")
        check(!app.validateMenuItem(pdf) && app.validateMenuItem(save), "Native Save capability enables Save while unrelated native PDF output stays unavailable")
        stage("before-other-output-actions")
        app.exportPDF(); app.savePage()
        stage("after-other-output-actions")
        check(privateSource.page.requests.count == before && privateSource.page.saveRequests == [privateSource.page.context] &&
              normal.store.views.isEmpty && privateEntry.store.views.isEmpty && normal.store.namedDataStores.isEmpty && privateEntry.store.privateDataStore == nil,
              "Native Save leaves Print requests unchanged and creates no fallback WebKit page, website store, or fabricated PDF export")
        let overlays: [(String, @MainActor (Bool) -> Void)] = [
            ("command palette", { privateEntry.store.commandVisible = $0 }),
            ("onboarding", { privateEntry.store.onboardingVisible = $0 }),
            ("browser panel", { privateEntry.store.presentedPanel = $0 ? .library : nil }),
        ]
        for (label, show) in overlays {
            let beforeOverlay = privateSource.page.requests.count
            show(true)
            check(!app.validateMenuItem(printItem), "An open \(label) disables native Print")
            printAction("overlay " + label)
            check(privateSource.page.requests.count == beforeOverlay && privateSource.page.view.window === privateEntry.window,
                  "Direct Print is blocked while the \(label) covers a still-mounted native page")
            show(false)
        }
        let beforeOverlayReentry = privateSource.page.requests.count
        privateSource.page.beforePrint = { privateEntry.store.commandVisible = true }
        printAction("overlay-reentry")
        check(privateSource.page.requests.count == beforeOverlayReentry,
              "Final native Print authorization rejects an overlay opened during SDK resolution")
        privateEntry.store.commandVisible = false
        let beforeRestored = privateSource.page.requests.count
        printAction("overlays-dismissed")
        check(app.validateMenuItem(printItem) && privateSource.page.requests.count == beforeRestored + 1,
              "Dismissing overlays restores Print for the same mounted native page")
        let unrelatedNotice = "Existing notice in the normal window."
        normal.store.message = unrelatedNotice
        privateEntry.store.message = nil
        let beforeAccepted = privateSource.page.requests.count
        printAction("accepted-stays-quiet")
        check(privateSource.page.requests.count == beforeAccepted + 1 && privateEntry.store.message == nil &&
              normal.store.message == unrelatedNotice, "Accepted native Print leaves both windows' notices alone")

        privateSource.page.acceptsPrint = false
        let beforeRefusal = privateSource.page.requests.count
        printAction("native-refusal")
        check(privateSource.page.requests.count == beforeRefusal + 1 &&
              privateEntry.store.message == "Couldn’t print this page." && normal.store.message == unrelatedNotice,
              "A native Print refusal reports to the original private window")

        privateEntry.store.message = nil
        privateSource.page.afterPrintDispatch = { privateEntry.store.clearingProfileID = BrowserProfile.defaultID }
        let beforeRevocation = privateSource.page.requests.count
        printAction("refusal-after-profile-revocation")
        check(privateSource.page.requests.count == beforeRevocation + 1 &&
              privateEntry.store.clearingProfileID == BrowserProfile.defaultID &&
              privateEntry.store.message == nil && normal.store.message == unrelatedNotice,
              "Native Print refusal stays quiet when the original profile becomes unavailable")
        privateEntry.store.clearingProfileID = nil

        var focusChangedDuringDispatch = false
        privateSource.page.afterPrintDispatch = {
            normal.window.makeKeyAndOrderFront(nil)
            focusChangedDuringDispatch = app.activeBrowserWindow === normal.window
        }
        let beforeFocusChange = privateSource.page.requests.count
        printAction("refusal-after-window-focus-change")
        check(privateSource.page.requests.count == beforeFocusChange + 1 && focusChangedDuringDispatch &&
              privateEntry.store.message == nil && normal.store.message == unrelatedNotice,
              "Native Print refusal stays quiet after focus changes to another window")
        stage("all-assertions-completed")
        print("\(checks) native Print checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
