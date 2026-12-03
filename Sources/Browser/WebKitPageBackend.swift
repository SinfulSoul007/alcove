import AppKit
import WebKit
import BrowserCore

@MainActor final class WebKitPageBackend: BrowserPageBackend {
    private weak var store: BrowserStore?
    private weak var web: WKWebView?
    private let context: PageContext
    private let dataStoreID: ObjectIdentifier
    let engine = BrowserPageEngine.webKit

    init?(web: WKWebView, store: BrowserStore) {
        guard let profile = store.profileID(for: web), !store.isShuttingDown,
              !store.profileUnavailable(profile) else { return nil }
        self.web = web; self.store = store
        context = PageContext(ownerID: store.pageBackendOwnerID, profileID: profile,
                              pageID: ObjectIdentifier(web), isPrivate: store.isPrivate)
        dataStoreID = ObjectIdentifier(web.configuration.websiteDataStore)
        guard ownedView() != nil else { return nil }
    }
    private func ownedView() -> WKWebView? {
        guard let store, let web, !store.isShuttingDown,
              store.isPageContextAvailable(context, web: web),
              ObjectIdentifier(web) == context.pageID,
              ObjectIdentifier(web.configuration.websiteDataStore) == dataStoreID else { return nil }
        return web
    }
    var nativeView: NSView? { ownedView() }
    var navigationSnapshot: PageNavigationSnapshot? {
        guard let web = ownedView() else { return nil }
        return PageNavigationSnapshot(context: context,
            state: PageNavigationState(canGoBack: web.canGoBack, canGoForward: web.canGoForward, isLoading: web.isLoading))
    }
    @discardableResult func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        guard expectedContext == context, let web = ownedView() else { return false }
        switch operation {
        case .back: guard web.canGoBack else { return false }; web.goBack()
        case .forward: guard web.canGoForward else { return false }; web.goForward()
        case .reload: web.reload()
        case .stop: web.stopLoading()
        case .reloadIgnoringCache: web.reloadFromOrigin()
        }
        return true
    }
}

extension BrowserStore {
    func pageBackend(for web: WKWebView) -> (any BrowserPageBackend)? { WebKitPageBackend(web: web, store: self) }
    var primaryPageBackend: (any BrowserPageBackend)? { primaryWebsiteView.flatMap { pageBackend(for: $0) } }
}

@MainActor extension BrowserStore: PageBackendOwner {
    func isPageContextAvailable(_ context: PageContext) -> Bool {
        let page = views.values.first(where: { ObjectIdentifier($0) == context.pageID }) ??
            peekPages.values.first(where: { ObjectIdentifier($0.web) == context.pageID })?.web
        guard let page else { return false }
        return isPageContextAvailable(context, web: page)
    }
    func isPageContextAvailable(_ context: PageContext, web: WKWebView) -> Bool {
        guard !isShuttingDown, context.ownerID == pageBackendOwnerID,
              context.isPrivate == isPrivate, ObjectIdentifier(web) == context.pageID,
              profileID(for: web) == context.profileID, !profileUnavailable(context.profileID) else { return false }
        let storageOwner = isPrivate ? self : metadataWriter
        return storageOwner.matchesBoostWebsiteDataStore(web, profileID: context.profileID)
    }
}
