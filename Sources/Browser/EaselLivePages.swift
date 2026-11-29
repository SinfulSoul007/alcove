import AppKit
import WebKit
import BrowserCore

struct EaselLivePageKey: Hashable { let tabID: UUID, itemID: UUID }

@MainActor final class EaselLivePageRecord {
    let key: EaselLivePageKey, profileID: UUID, generation: UUID
    var tab: BrowserCore.Tab
    var definition: EaselLiveCapture
    weak var web: WKWebView?
    weak var host: EaselLiveCardContent?
    var stopTask: Task<Bool, Never>?
    var isRetiring = false
    var initialScrollPending = true
    let id: UUID
    init(key: EaselLivePageKey, profileID: UUID, generation: UUID, definition: EaselLiveCapture) {
        self.key = key; self.profileID = profileID; self.generation = generation; self.definition = definition
        tab = BrowserCore.Tab(title: definition.sourceTitle, url: definition.sourceURL)
        id = tab.id
    }
    func matchesSource(_ value: EaselLiveCapture) -> Bool {
        definition.sourceURL == value.sourceURL && definition.viewport == value.viewport && definition.crop == value.crop
    }
}

private enum EaselLivePageError: LocalizedError {
    case unavailable, closing
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Bring this saved capture into its canvas before playing it."
        case .closing: return "This live page is still closing. Try again after it returns from fullscreen."
        }
    }
}

extension BrowserStore {
    func liveCapturePage(_ id: UUID) -> EaselLivePageRecord? { easelLivePages[id] }
    func liveCaptureID(for web: WKWebView) -> UUID? {
        easelLivePages.first { $0.value.web === web && views[$0.key] === web }?.key
    }
    func liveCapturePage(for key: EaselLivePageKey) -> EaselLivePageRecord? { easelLivePages.values.first { $0.key == key } }
    private func savedLiveCapture(_ key: EaselLivePageKey) -> (EaselTabContext, EaselLiveCapture)? {
        guard let context = easelContext(for: key.tabID),
              case .liveCapture(let value) = context.easel.items.first(where: { $0.id == key.itemID })?.content else { return nil }
        return (context, value)
    }
    func ownsLiveCapture(_ record: EaselLivePageRecord) -> Bool {
        guard !isShuttingDown, easelLivePages[record.id] === record, !profileUnavailable(record.profileID),
              easelImageGeneration(for: record.profileID) == record.generation,
              let (context, value) = savedLiveCapture(record.key), context.profileID == record.profileID else { return false }
        return record.matchesSource(value)
    }
    /// Recovery compares a child against its saved owner, never a nonexistent
    /// persistent sidebar entry for the child's deliberately transient UUID.
    func retainsLiveCapture(_ record: EaselLivePageRecord, in document: BrowserDocument) -> Bool {
        guard easelImageGeneration(for: record.profileID) == record.generation,
              (document.profiles ?? [.defaultProfile]).contains(where: {
                  $0.id == record.profileID && !$0.isPendingClear && !$0.isPendingDeletion
              }) else { return false }
        let parent: BrowserCore.Tab?
        if let space = document.session.spaces.first(where: { $0.tabs.contains(where: { $0.id == record.key.tabID }) }) {
            guard space.effectiveProfileID == record.profileID else { return false }
            parent = space.tabs.first(where: { $0.id == record.key.tabID })
        } else {
            parent = document.library(for: record.profileID).favoriteTabs?.first(where: { $0.id == record.key.tabID })
        }
        guard let parent, let route = EaselRoute.parse(parent.url),
              let board = document.library(for: record.profileID).easels?.first(where: { $0.id == route.id }),
              case .liveCapture(let value) = board.items.first(where: { $0.id == record.key.itemID })?.content else { return false }
        return record.matchesSource(value)
    }
    func isCurrentLiveCapture(_ web: WKWebView, focused: Bool) -> Bool {
        guard let id = liveCaptureID(for: web), let record = easelLivePages[id], !record.isRetiring, ownsLiveCapture(record),
              !onboardingVisible, !commandVisible, presentedPanel == nil, primaryPeekView == nil,
              visiblePaneIDs.contains(record.key.tabID), let host = record.host,
              host.isCurrentMount, !host.isHiddenOrHasHiddenAncestor, !host.visibleRect.isEmpty, let window = host.window,
              web.window === window || (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true else { return false }
        guard focused else { return true }
        guard focusedID == record.key.tabID, let responder = web.window?.firstResponder as? NSView else { return false }
        return responder === web || responder.isDescendant(of: web)
    }
    @discardableResult func playEaselCapture(_ key: EaselLivePageKey, in preferredCanvas: EaselCanvasView? = nil) throws -> WKWebView {
        guard metadataWriter.easelTabCloseRequests[key.tabID] == nil else { throw EaselLivePageError.closing }
        let canvases = (isPrivate ? self : metadataWriter).easelCanvasViews.allObjects
        func eligible(_ canvas: EaselCanvasView) -> Bool {
            canvas.store === self && canvas.tabID == key.tabID && canvas.isCurrentPresentation && canvas.window != nil
        }
        guard let (context, value) = savedLiveCapture(key), visiblePaneIDs.contains(key.tabID),
              let canvas = preferredCanvas ?? canvases.first(where: eligible), eligible(canvas),
              canvases.contains(where: { $0 === canvas }), let card = canvas.cards[key.itemID] else { throw EaselLivePageError.unavailable }
        if let record = liveCapturePage(for: key) {
            guard !record.isRetiring, ownsLiveCapture(record), let web = views[record.id] else { throw EaselLivePageError.closing }
            if web.fullscreenState != .notInFullscreen || (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true {
                guard let host = record.host, host === card.liveContent else { throw EaselLivePageError.closing }
            }
            card.mountLivePage(record, store: self)
            guard let host = record.host, host === card.liveContent else { throw EaselLivePageError.unavailable }
            return web
        }
        let record = EaselLivePageRecord(key: key, profileID: context.profileID,
            generation: easelImageGeneration(for: context.profileID), definition: value)
        easelLivePages[record.id] = record
        let web = view(for: record.id, deferringInitialNavigation: true)
        record.web = web; web.pageZoom = value.viewport.pageZoom
        // WebKit registers asynchronous text edits. They must not enter the
        // canvas's explicitly grouped document history, including in fullscreen
        // or during window handoff where the page can outlive its native card.
        (web as? SplitDropWebView)?.useLiveCaptureEditingHistory()
        card.mountLivePage(record, store: self)
        guard record.host?.window === canvas.window, ownsLiveCapture(record) else {
            discardView(record.id); throw EaselLivePageError.unavailable
        }
        loadWebsite(web, to: URL(string: value.sourceURL)!)
        revision += 1; extensionBrowserStateChanged()
        return web
    }
    @discardableResult func stopEaselCapture(_ key: EaselLivePageKey) async -> Bool {
        guard let record = liveCapturePage(for: key) else { return true }
        if let task = record.stopTask { return await task.value }
        record.isRetiring = true
        revision += 1
        let task = Task { @MainActor [weak self, weak record] in
            guard let self, let record, self.easelLivePages[record.id] === record else { return true }
            if let web = record.web, let fullscreen = (web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || web.fullscreenState != .notInFullscreen {
                self.cancelWebsitePrompts(for: web)
                let restored = await withCheckedContinuation { continuation in
                    fullscreen.exitForRetirement { continuation.resume(returning: $0) }
                }
                guard restored else {
                    record.isRetiring = false
                    self.message = "Couldn’t close this live page while it was in fullscreen. Exit fullscreen and try again."
                    return false
                }
            }
            guard self.easelLivePages[record.id] === record else { return true }
            self.discardView(record.id); self.revision += 1; self.extensionBrowserStateChanged()
            return true
        }
        record.stopTask = task
        let result = await task.value
        if easelLivePages[record.id] === record { record.stopTask = nil }
        return result
    }
    func retireEaselLivePages(profileID: UUID? = nil, tabID: UUID? = nil, itemID: UUID? = nil) async throws {
        for owner in pageStores {
            let keys = owner.easelLivePages.values.filter {
                (profileID == nil || $0.profileID == profileID) && (tabID == nil || $0.key.tabID == tabID) && (itemID == nil || $0.key.itemID == itemID)
            }.map(\.key)
            for key in keys { guard await owner.stopEaselCapture(key) else { throw ProfileError.pagesClosing } }
        }
    }
    func forgetEaselLivePage(_ id: UUID) {
        guard let record = easelLivePages.removeValue(forKey: id) else { return }
        record.stopTask?.cancel(); record.stopTask = nil
        record.web?.undoManager?.removeAllActions()
        record.host?.detach(pageID: id)
    }
    func reconcileEaselLivePages() {
        for record in Array(easelLivePages.values) where !ownsLiveCapture(record) && record.stopTask == nil {
            record.isRetiring = true
            Task { @MainActor [weak self] in _ = await self?.stopEaselCapture(record.key) }
        }
    }
    func restoreEaselLiveScroll(_ web: WKWebView) {
        guard let id = liveCaptureID(for: web), let record = easelLivePages[id], record.initialScrollPending, ownsLiveCapture(record) else { return }
        record.initialScrollPending = false
        let viewport = record.definition.viewport
        web.callAsyncJavaScript("window.scrollTo(x,y); return true;", arguments: ["x": viewport.scrollX, "y": viewport.scrollY], in: nil, in: .defaultClient) { _ in }
    }
    func canMoveEaselLivePages(tabID: UUID, profile: UUID, to destination: BrowserStore) -> Bool {
        guard !isPrivate, !destination.isPrivate, !isShuttingDown, !destination.isShuttingDown,
              let group = windowGroup, group === destination.windowGroup,
              !profileUnavailable(profile), !destination.profileUnavailable(profile),
              destination.profileID(for: tabID) == profile else { return false }
        let candidate = destination.makeDocument()
        return easelLivePages.values.filter { $0.key.tabID == tabID }.allSatisfy { record in
            guard record.profileID == profile, !record.isRetiring, record.stopTask == nil,
                  retainsLiveCapture(record, in: candidate), let web = record.web, views[record.id] === web,
                  viewProfileIDs[record.id] == profile, destination.views[record.id] == nil,
                  destination.liveCapturePage(for: record.key) == nil,
                  web.fullscreenState == .notInFullscreen, (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true else { return false }
            return destination.metadataWriter.matchesBoostWebsiteDataStore(web, profileID: profile)
        }
    }
    @discardableResult func moveEaselLivePages(tabID: UUID, profile: UUID, to destination: BrowserStore) -> Bool {
        guard canMoveEaselLivePages(tabID: tabID, profile: profile, to: destination) else { return false }
        let records = easelLivePages.values.filter { $0.key.tabID == tabID }
        var taken: [(record: EaselLivePageRecord, web: WKWebView, icon: NSImage?)] = []
        for record in records {
            // Keep the old runtime record until cancellation has restored any
            // warning's address. Transfer the common document bindings first.
            guard let page = takeRegisteredView(record.id, transferringTo: destination) else {
                for previous in taken {
                    destination.transferDocumentBindings(for: previous.web, to: self)
                    if let icon = previous.icon { siteIcons[previous.record.id] = icon }
                    registerView(previous.web, for: previous.record.id, profile: profile)
                    previous.record.host?.mount(previous.record, store: self)
                }
                return false
            }
            taken.append((record, page.web, page.icon))
        }
        for page in taken {
            let record = page.record
            record.host?.detach(pageID: record.id); record.host = nil
            easelLivePages.removeValue(forKey: record.id)
            destination.easelLivePages[record.id] = record
            if let icon = page.icon { destination.siteIcons[record.id] = icon }
            destination.registerView(page.web, for: record.id, profile: profile)
            extensionHosting?.sourceDocumentChanged(page.web)
        }
        revision += 1; destination.revision += 1
        return true
    }
}
