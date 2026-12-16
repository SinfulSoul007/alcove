import AppKit
import Combine
import CryptoKit
import BrowserCore

@MainActor func runProfileShutdownBoundaryChecks(root: URL, key: SymmetricKey,
                                                 check: (Bool, String) -> Void) throws {
    let store = BrowserStore(pageEngine: .chromium, dataRoot: root, keyProvider: { _ in key })
    let source = SourceFixture(tabID: store.selectedID!, profileID: BrowserProfile.defaultID)
    try store.attachPageSource(source, ownerID: source.ownerID)
    let retained = store.pageBackend(forTabID: store.selectedID!)!
    var observed = false, revoked = false
    let subscription = store.objectWillChange.sink {
        guard store.shutdownStarted, !observed else { return }
        observed = true; revoked = retained.nativeView == nil
    }
    store.shutdown()
    check(observed && revoked, "Retained native page authority is revoked before the first shutdown publication")
    withExtendedLifetime(subscription) {}
}
