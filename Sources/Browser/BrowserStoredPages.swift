import AppKit
import BrowserCore

enum BrowserPageSourceError: Error { case unavailable, wrongScope, busy }

/// A retained UI action must retain neither its model nor permission to a tab
/// whose stored generation has changed, even if the physical context is reused.
@MainActor private final class BrowserStoredPageBackend: BrowserPageBackend {
    private weak var store: BrowserStore?
    private weak var source: (any BrowserPageSource)?
    private let binding: StoredPageBinding
    private let inner: any BrowserPageBackend
    var engine: BrowserPageEngine { inner.engine }
    init(store:BrowserStore,source:any BrowserPageSource,binding:StoredPageBinding,inner:any BrowserPageBackend) {
        self.store = store; self.source = source; self.binding = binding; self.inner = inner
    }
    private var current: Bool {
        guard let store, let source else { return false }
        return store.matchesPageSource(source,binding:binding) && source.isCurrent(binding)
    }
    var nativeView: NSView? { guard current, let view = inner.nativeView, current else { return nil }; return view }
    var navigationSnapshot: PageNavigationSnapshot? {
        guard current, let snapshot = inner.navigationSnapshot, snapshot.context == binding.context, current else { return nil }; return snapshot
    }
    func performNavigation(_ operation:PageNavigationOperation,expectedContext:PageContext) -> Bool {
        guard expectedContext == binding.context, current else { return false }
        return inner.performNavigation(operation,expectedContext:expectedContext)
    }
}

extension BrowserStore {
    func attachPageSource(_ source:any BrowserPageSource,ownerID:UUID) throws {
        guard source.isPrivate == isPrivate, source.engine == .chromium else { throw BrowserPageSourceError.wrongScope }
        guard !isShuttingDown, !awaitingInitialMetadata, !profileInUse, isPrivate || savingEnabled,
              views.isEmpty, peekPages.isEmpty, source.hasOwner(ownerID) else { throw BrowserPageSourceError.unavailable }
        if let pageSource {
            guard pageSource === source, pageSourceOwnerID == ownerID else { throw BrowserPageSourceError.busy }; return
        }
        pageSource = source; pageSourceOwnerID = ownerID
        let token = source.observe { [weak self, weak source] binding,fields in
            guard let self, let source else { return }; self.consumePageChange(source,binding:binding,fields:fields)
        }
        guard pageSource === source, pageSourceOwnerID == ownerID, !isShuttingDown else {
            source.removeObserver(token); throw BrowserPageSourceError.unavailable
        }
        pageSourceObservation = token; source.refresh()
        guard pageSource === source, pageSourceOwnerID == ownerID, !isShuttingDown else { throw BrowserPageSourceError.unavailable }
        revision += 1
    }
    func detachPageSource() {
        let previous = pageSource, token = pageSourceObservation
        pageSource = nil; pageSourceOwnerID = nil; pageSourceObservation = nil
        if let previous, let token { previous.removeObserver(token) }
    }
    fileprivate func matchesPageSource(_ source:any BrowserPageSource,binding:StoredPageBinding) -> Bool {
        guard !isShuttingDown, pageSource === source, source.isPrivate == isPrivate,
              source.engine == .chromium, binding.context.isPrivate == isPrivate,
              pageSourceOwnerID == binding.context.ownerID, source.hasOwner(binding.context.ownerID),
              profileID(for:binding.tabID) == binding.context.profileID,
              !profileUnavailable(binding.context.profileID), tab(binding.tabID) != nil else { return false }
        return windowGroup.map { $0.presentation(tabID:binding.tabID,in:self) == .owned } ?? true
    }
    private func resolvedStoredPage(_ tabID:UUID) -> BrowserBoundPage? {
        guard let source = pageSource, let owner = pageSourceOwnerID,
              !isShuttingDown, let profile = profileID(for:tabID), !profileUnavailable(profile),
              let page = source.resolve(tabID:tabID,profileID:profile,ownerID:owner),
              page.binding.tabID == tabID, matchesPageSource(source,binding:page.binding),
              page.backend.engine == source.engine, page.backend.navigationSnapshot?.context == page.binding.context,
              source.isCurrent(page.binding), matchesPageSource(source,binding:page.binding) else { return nil }
        return page
    }
    func pageBackend(forTabID tabID:UUID) -> (any BrowserPageBackend)? {
        if let source = pageSource {
            guard let page = resolvedStoredPage(tabID) else { return nil }
            return BrowserStoredPageBackend(store:self,source:source,binding:page.binding,inner:page.backend)
        }
        return views[tabID].flatMap { pageBackend(for:$0) }
    }
    var primaryPageBackend: (any BrowserPageBackend)? {
        if pageSource != nil { return focusedID.flatMap { pageBackend(forTabID:$0) } }
        return primaryWebsiteView.flatMap { pageBackend(for:$0) }
    }
    var primaryLoadingProgress: Double? {
        if pageSource != nil {
            guard let id = focusedID, let page = resolvedStoredPage(id), page.backend.navigationSnapshot?.state.isLoading == true else { return nil }
            return page.metadata.progress.isFinite ? min(1,max(0,page.metadata.progress)) : 0
        }
        guard let web = currentView, web.isLoading else { return nil }; return web.estimatedProgress
    }
    private func consumePageChange(_ source:any BrowserPageSource,binding:StoredPageBinding,fields:BrowserPageFields) {
        guard matchesPageSource(source,binding:binding), let page = resolvedStoredPage(binding.tabID), page.binding == binding,
              source.isCurrent(binding), matchesPageSource(source,binding:binding) else { return }
        let metadata = page.metadata
        if fields.contains(.title) || fields.contains(.address) {
            update(binding.tabID) { tab in
                if fields.contains(.address), let address = metadata.committedURL, !address.isEmpty { tab.url = address }
                if fields.contains(.title) {
                    let title = metadata.title.trimmingCharacters(in:.whitespacesAndNewlines)
                    if !title.isEmpty || metadata.committedURL != nil {
                        let host = metadata.committedURL.flatMap { URL(string:$0)?.host }
                        tab.title = title.isEmpty ? (host ?? URL(string:tab.url)?.host ?? "Page") : title
                        if tab.pinned && (tab.pinnedTitle == nil || tab.pinnedTitle == host) { tab.pinnedTitle = tab.title }
                    }
                }
            }
        }
        guard matchesPageSource(source,binding:binding), source.isCurrent(binding) else { return }
        if fields.contains(.favicon) { siteIcons[binding.tabID] = metadata.favicon }
        revision += 1
    }
}
