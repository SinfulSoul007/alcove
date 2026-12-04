import AppKit
import CryptoKit
import BrowserCore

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
}
