#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// The owning Chromium runtime creates and retains the tab, profile and window.
/// This adapter grants no authority after their engine ownership changes.
@MainActor final class ChromiumPageBackend: BrowserPageBackend {
    private weak var tab: ArdiaCoreTab?
    private weak var profile: ArdiaCoreProfile?
    private weak var owner: ArdiaCoreWindow?
    private let context: PageContext
    private weak var authority: (any PageBackendOwner)?
    let engine = BrowserPageEngine.chromium

    init?(tab: ArdiaCoreTab, profile: ArdiaCoreProfile, owner: ArdiaCoreWindow,
          authority: any PageBackendOwner, profileID: UUID) {
        self.tab = tab; self.profile = profile; self.owner = owner
        self.authority = authority
        context = PageContext(ownerID: authority.pageBackendOwnerID, profileID: profileID,
                              pageID: ObjectIdentifier(tab), isPrivate: profile.offTheRecord)
        guard ownedTab() != nil else { return nil }
    }
    private func permits(_ authority:any PageBackendOwner,presentation:Bool) -> Bool {
        if presentation, let presenter = authority as? any PagePresentationOwner { return presenter.isPageContextPresentable(context) }
        return authority.isPageContextAvailable(context)
    }
    private func ownedTab(presentation:Bool = false) -> ArdiaCoreTab? {
        guard let authority, authority.pageBackendOwnerID == context.ownerID, permits(authority,presentation:presentation),
              let tab, let profile, let owner,
              !tab.closed, !profile.destroyed, tab.profile === profile,
              profile.offTheRecord == context.isPrivate, ObjectIdentifier(tab) == context.pageID,
              owner.tabs(for: profile).contains(where: { $0 === tab }), permits(authority,presentation:presentation) else { return nil }
        return tab
    }
    var nativeView: NSView? { ownedTab(presentation:true)?.view }
    var navigationSnapshot: PageNavigationSnapshot? {
        guard let tab = ownedTab() else { return nil }
        return PageNavigationSnapshot(context: context,
            state: PageNavigationState(canGoBack: tab.canGoBack, canGoForward: tab.canGoForward, isLoading: tab.loading))
    }
    @discardableResult func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        guard expectedContext == context, let tab = ownedTab() else { return false }
        switch operation {
        case .back: guard tab.canGoBack else { return false }; tab.goBack()
        case .forward: guard tab.canGoForward else { return false }; tab.goForward()
        case .reload: tab.reload()
        case .stop: tab.stop()
        case .reloadIgnoringCache: tab.reloadIgnoringCache()
        }
        return true
    }
}
#endif
