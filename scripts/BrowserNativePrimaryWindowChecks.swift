import AppKit
import CryptoKit
import BrowserCore

@MainActor private final class PrimaryFixtureWindowDelegate: NSObject, NSWindowDelegate {}

@MainActor func runBrowserNativePrimaryWindowChecks(root: URL, key: SymmetricKey,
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
