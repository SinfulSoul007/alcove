import AppKit
import BrowserCore

extension AppDelegate {
    /// Shared receiver for LaunchServices and deferred Chromium CLI links.
    /// Ownership, metadata-startup queuing and explicit profile routes stay in
    /// the normal window owner/store transaction, independent of any SDK.
    func openIncomingHTTPLinks(_ urls: [URL]) {
        guard NSApp != nil else { return }
        let owner = ensureNormalOwner()
        if !owner.store.awaitingInitialMetadata, owner.store.savedWindowRestore != nil, owner.store.windowGroup == nil {
            openPrimary(owner, activate: false)
        }
        for url in urls where QuickBrowseRouting.host(for: url) != nil {
            do {
                switch try owner.dispatchExternal(url) {
                case .space: showExternalPresenter(of: owner)
                case .pending:
                    let temporary = temporaryStartupOwners.contains(owner.id) || !primaryOwners.values.contains { $0 === owner }
                    openPrimary(owner, startupPlaceholder: temporary)
                case .quick: break
                }
            } catch {
                openPrimary(owner)
                let message = "This link could not open. " + error.localizedDescription
                owner.store.message = message
                if let window = preferredPrimary(of: owner) { windows[window]?.message = message }
            }
        }
    }
}
