import AppKit
import CryptoKit
import BrowserCore
import UniformTypeIdentifiers

private enum LocalFileOpenCheckError: Error { case missingWindow, focusTimeout }

/// Baseline RED fixture: uses the real AppDelegate, menus, window ownership and
/// NSOpenPanel. Only the external Chromium primary-window boundary is controlled.
/// Compile anywhere; run only in the qualified disposable native runner.
@main struct BrowserLocalFileOpenNativeChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native checks outside the qualified disposable runner\n", stderr)
            exit(78)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) {
            fputs("FAIL: Native Open File fixture timeout after 90 seconds\n", stderr); fflush(stderr); _exit(124)
        }
        NSApplication.shared.setActivationPolicy(.regular)
        setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: \(error)"); exit(1) }
        }
        NSApp.run()
    }

    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }
        func focus(_ window: NSWindow) async throws {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<300 {
                if NSApp.isRunning, NSApp.isActive, window.isVisible, NSApp.keyWindow === window { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw LocalFileOpenCheckError.focusTimeout
        }
        func settle() async {
            for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(10)) }
        }
        func commandOpen(in window: NSWindow) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "o", charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-local-file-open-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256), provider = PrimaryFixtureProvider()
        let formerMenu = NSApp.mainMenu, formerWindowsMenu = NSApp.windowsMenu
        let app = AppDelegate(primaryWindows: provider, makeStore: { isPrivate, engine in
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(isPrivate ? "private" : "normal"), keyProvider: { _ in key })
            store.preferences.onboardingCompleted = true
            store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false
            store.preferences.quickBrowseArchiveHours = 0
            return store
        })
        defer {
            for entry in provider.history { (entry.window.attachedSheet as? NSOpenPanel)?.cancel(nil) }
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            provider.closeAll()
            NSApp.mainMenu = formerMenu; NSApp.windowsMenu = formerWindowsMenu
        }
        app.openWindow(isPrivate: false); app.openWindow(isPrivate: true); app.buildMenu()
        guard let normal = provider.history.first(where: { !$0.store.isPrivate }),
              let privateEntry = provider.history.first(where: { $0.store.isPrivate }) else {
            throw LocalFileOpenCheckError.missingWindow
        }
        let action = NSSelectorFromString("openLocalFile")
        let fileMenu = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu
        let openItem = fileMenu?.items.first(where: { $0.action == action && $0.keyEquivalent == "o" })
        check(openItem?.keyEquivalentModifierMask == .command,
              "File menu exposes Open File with the standard Cmd+O shortcut")

        for entry in [normal, privateEntry] {
            let store = entry.store, window = entry.window
            let source = SourceFixture(tabID: store.selectedID!, profileID: BrowserProfile.defaultID, isPrivate: store.isPrivate)
            entry.content.addSubview(source.page.view)
            try store.attachPageSource(source, ownerID: source.ownerID)
            try await focus(window)
            let originalSelection = store.focusedID, originalTabs = store.space.tabs
            let originalProfile = store.activeProfileID, originalSource = store.pageSourceAttachmentID
            check(commandOpen(in: window), "Cmd+O is consumed for an owned \(store.isPrivate ? "private" : "normal") Chromium window")
            await settle()
            guard let panel = window.attachedSheet as? NSOpenPanel else {
                check(false, "Cmd+O presents an NSOpenPanel sheet on its original browser window")
                continue
            }
            check(panel.sheetParent === window && panel.canChooseFiles && !panel.canChooseDirectories && !panel.allowsMultipleSelection,
                  "Open File owns one file choice in its original window")
            let types = Set(panel.allowedContentTypes)
            check(types == Set([UTType.html, UTType.pdf, UTType.plainText]) && !panel.allowsOtherFileTypes,
                  "Open File offers only HTML, PDF and plain text choices")
            check(store.focusedID == originalSelection && store.space.tabs == originalTabs && store.views.isEmpty,
                  "Showing the native file choice preserves the current tabs and allocates no WebKit page")
            let samePanel = panel
            _ = commandOpen(in: window)
            await settle()
            check(window.attachedSheet === samePanel, "A second Cmd+O cannot replace an active file-choice sheet")
            panel.cancel(nil)
            await settle()
            check(window.attachedSheet == nil && store.focusedID == originalSelection && store.space.tabs == originalTabs &&
                  store.activeProfileID == originalProfile && store.pageSourceAttachmentID == originalSource,
                  "Cancelling the native file choice leaves the original tab, selection, profile and source intact")
        }
        print("\(checks) checks; \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
