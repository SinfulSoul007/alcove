import AppKit
import WebKit
import BrowserCore

@MainActor final class EaselTabCloseRequest {
    var completions: [() -> Void] = []
}

@MainActor private struct ClosingEaselPage {
    let owner: BrowserStore
    let record: EaselLivePageRecord
    let web: WKWebView
    let document: NSUUID
    let presentation: NSUUID

    var isCurrent: Bool {
        owner.liveCapturePage(record.id) === record && record.web === web &&
            owner.views[record.id] === web && owner.ownsLiveCapture(record) &&
            owner.documentIdentity(for: web) === document &&
            owner.presentationIdentity(for: web) === presentation
    }
}

extension BrowserStore {
    /// A native parent has no WKWebView under its own UUID. Keep its child
    /// hosts alive through fullscreen return, then save before releasing any
    /// documents. The shared writer deduplicates requests from other windows.
    func beginEaselTabClose(_ id: UUID, afterClosing: (() -> Void)?, archiving: Bool = false,
                            whileEligible: @escaping @MainActor () -> Bool = { true }) -> Bool {
        guard whileEligible() else { return true }
        let writer = metadataWriter
        if let pending = writer.easelTabCloseRequests[id] {
            if let afterClosing { pending.completions.append(afterClosing) }
            return true
        }
        guard let original = tab(id), let route = EaselRoute.parse(original.url) else { return false }
        guard flushEaselDrafts(tabID: id) else { return true }
        guard !isShuttingDown, isPrivate || savingEnabled, let profile = profileID(for: id),
              !profileUnavailable(profile),
              let board = library(for: profile).easels?.first(where: { $0.id == route.id }) else {
            message = "Couldn’t close this Easel while its saved data is unavailable."
            return true
        }
        let source = pageStores.first { owner in
            owner.easelLivePages.values.contains { $0.key.tabID == id }
        } ?? pageStores.first { $0.windowGroup?.presentation(tabID: id, in: $0) == .owned } ?? self
        let spaceID = source.session.spaces.first { $0.tabs.contains { $0.id == id } }?.id
        var captured: [ClosingEaselPage] = []
        var stops: [(UUID, Task<Bool, Never>)] = []
        for owner in source.pageStores {
            for record in owner.easelLivePages.values where record.key.tabID == id {
                guard let web = record.web else { return true }
                if let task = record.stopTask { stops.append((record.id, task)) }
                else if record.isRetiring { return true }
                captured.append(ClosingEaselPage(owner: owner, record: record, web: web,
                    document: owner.documentIdentity(for: web), presentation: owner.presentationIdentity(for: web)))
            }
        }
        if captured.isEmpty {
            do {
                try source.commitQuickDocument(source.documentClosingEasel(original, profile: profile, archiving: archiving), discarding: [id])
                afterClosing?()
            } catch { message = error.localizedDescription }
            return true
        }
        let request = EaselTabCloseRequest()
        if let afterClosing { request.completions.append(afterClosing) }
        writer.easelTabCloseRequests[id] = request
        Task { @MainActor [weak self, weak writer] in
            guard let self, let writer else { return }
            var pages: [ClosingEaselPage] = []
            defer {
                for page in pages where page.owner.liveCapturePage(page.record.id) === page.record && page.record.stopTask == nil {
                    page.record.isRetiring = false
                    page.owner.revision += 1
                }
                if writer.easelTabCloseRequests[id] === request { writer.easelTabCloseRequests.removeValue(forKey: id) }
            }
            @MainActor func parentIsCurrent() -> Bool {
                whileEligible() && !self.isShuttingDown && !source.isShuttingDown && !writer.isShuttingDown &&
                    writer.easelTabCloseRequests[id] === request &&
                    self.pageStores.contains { $0 === source } &&
                    source.tab(id) == original && source.profileID(for: id) == profile &&
                    source.session.spaces.first(where: { $0.tabs.contains { $0.id == id } })?.id == spaceID &&
                    source.library(for: profile).easels?.first(where: { $0.id == route.id }) == board &&
                    !source.profileUnavailable(profile)
            }
            // An already requested Stop owns its own retirement. Let it finish
            // before freezing the close inventory; never cancel or revive it.
            for (_, stop) in stops { guard await stop.value else { return } }
            guard parentIsCurrent() else { return }
            let stopped = Set(stops.map(\.0))
            pages = captured.filter { !stopped.contains($0.record.id) }
            @MainActor func inventoryIsCurrent() -> Bool {
                let ids = Set(source.pageStores.flatMap { $0.easelLivePages.values }
                    .filter { $0.key.tabID == id }.map(\.id))
                return parentIsCurrent() && ids == Set(pages.map { $0.record.id }) && pages.allSatisfy { $0.isCurrent }
            }
            guard inventoryIsCurrent() else { return }
            for page in pages { page.record.isRetiring = true; page.owner.revision += 1 }
            for page in pages {
                guard inventoryIsCurrent() else { return }
                page.owner.cancelPendingFullscreenSelection(for: page.web)
                page.owner.cancelWebsitePrompts(for: page.web)
                if let fullscreen = (page.web as? SplitDropWebView)?.websiteFullscreen,
                   fullscreen.isBorrowed || page.web.fullscreenState != .notInFullscreen {
                    let restored = await withCheckedContinuation { continuation in
                        fullscreen.exitForRetirement { continuation.resume(returning: $0) }
                    }
                    guard restored else {
                        self.message = "Couldn’t leave fullscreen to close this Easel. Exit fullscreen and try again."
                        return
                    }
                }
            }
            guard inventoryIsCurrent(), pages.allSatisfy({
                $0.web.fullscreenState == .notInFullscreen &&
                    ($0.web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true
            }) else { return }
            do {
                try source.commitQuickDocument(source.documentClosingEasel(original, profile: profile, archiving: archiving), discarding: [id], beforePublish: {
                    // Saving has succeeded and no actor suspension can replace
                    // this validated inventory before common teardown runs.
                    for page in pages { page.owner.discardView(page.record.id); page.owner.revision += 1; page.owner.extensionBrowserStateChanged() }
                })
                writer.easelTabCloseRequests.removeValue(forKey: id)
                for completion in request.completions { completion() }
            } catch { self.message = error.localizedDescription }
        }
        return true
    }
    private func documentClosingEasel(_ original: BrowserCore.Tab, profile: UUID, archiving: Bool) throws -> BrowserDocument {
        guard !archiving || !original.pinned else { throw EaselError.staleRevision }
        let id = original.id
        let spaceID = session.spaces.first { $0.tabs.contains { $0.id == id } }?.id
        var candidate = makeDocument(), records = candidate.library(for: profile)
        if let index = candidate.session.spaces.firstIndex(where: { $0.id == spaceID }),
           let tabIndex = candidate.session.spaces[index].tabs.firstIndex(where: { $0.id == id }) {
            if original.pinned {
                var reset = original; reset.url = reset.homeURL ?? reset.url; reset.title = reset.pinnedTitle ?? reset.title
                candidate.session.spaces[index].tabs[tabIndex] = reset
                if let favorite = records.favoriteTabs?.firstIndex(where: { $0.id == id }) { records.favoriteTabs?[favorite] = reset }
                if candidate.session.spaces[index].selected == id {
                    if let next = candidate.session.spaces[index].tabs.first(where: { $0.id != id && !$0.pinned }) {
                        candidate.session.spaces[index].selected = next.id
                    } else {
                        let empty = BrowserCore.Tab(); candidate.session.spaces[index].tabs.append(empty)
                        candidate.session.spaces[index].selected = empty.id
                    }
                }
            } else {
                if archiving { records.archive.insert(original, at: 0) }
                else { records.closedTabs.insert(original, at: 0); records.closedTabs = Array(records.closedTabs.prefix(30)) }
                candidate.session.close(id, in: candidate.session.spaces[index].id)
            }
        } else if let favorite = records.favoriteTabs?.firstIndex(where: { $0.id == id }) {
            records.favoriteTabs?[favorite].url = original.homeURL ?? original.url
            records.favoriteTabs?[favorite].title = original.pinnedTitle ?? original.title
        } else { throw EaselActionError.missing }
        candidate.setLibrary(records, for: profile)
        return candidate
    }

}
