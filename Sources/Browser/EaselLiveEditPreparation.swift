import AppKit
import WebKit
import BrowserCore

@MainActor fileprivate struct EaselEditPageSnapshot {
    let owner: BrowserStore
    let record: EaselLivePageRecord
    let web: WKWebView
    let document: NSUUID, presentation: NSUUID

    var isCurrent: Bool {
        owner.liveCapturePage(record.id) === record && record.web === web && owner.views[record.id] === web &&
            !record.isRetiring && record.stopTask == nil && owner.ownsLiveCapture(record) &&
            owner.documentIdentity(for: web) === document && owner.presentationIdentity(for: web) === presentation
    }
}

@MainActor struct EaselLiveEditPreparation {
    fileprivate let source: BrowserStore
    fileprivate let plan: EaselEditPlan
    fileprivate let pages: [EaselEditPageSnapshot]
}

extension BrowserStore {
    func hasFullscreenEaselLivePages(profileID: UUID, easelID: UUID) -> Bool {
        pageStores.contains { owner in
            owner.easelLivePages.values.contains { record in
                guard record.profileID == profileID,
                      owner.tab(record.key.tabID).flatMap({ EaselRoute.parse($0.url) })?.id == easelID,
                      let web = owner.views[record.id] else { return false }
                return web.fullscreenState != .notInFullscreen ||
                    (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true
            }
        }
    }

    func easelEditNeedsFullscreenReturn(_ plan: EaselEditPlan) -> Bool {
        invalidatedEaselLivePages(in: plan.document, profileID: plan.profileID, easelID: plan.original.id).contains { owner, record in
            guard let web = owner.views[record.id] else { return false }
            return web.fullscreenState != .notInFullscreen ||
                (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed == true
        }
    }

    /// Preparation returns borrowed views without discarding documents or
    /// changing saved definitions. The later durable transaction owns teardown.
    /// Newer navigation, Stop, parent closure or board edits cancel this plan.
    func prepareEaselLivePageReturn(_ plan: EaselEditPlan) throws -> EaselLiveEditPreparation {
        guard canModifyLocalMetadata else { throw ProfileError.locked }
        let affected = invalidatedEaselLivePages(in: plan.document, profileID: plan.profileID, easelID: plan.original.id)
        let pages = try affected.map { owner, record in
            guard let web = owner.views[record.id], record.web === web, !record.isRetiring, record.stopTask == nil else { throw ProfileError.pagesClosing }
            return EaselEditPageSnapshot(owner: owner, record: record, web: web,
                document: owner.documentIdentity(for: web), presentation: owner.presentationIdentity(for: web))
        }
        return EaselLiveEditPreparation(source: self, plan: plan, pages: pages)
    }

    func returnEaselLivePagesBeforeEdit(_ preparation: EaselLiveEditPreparation) async throws {
        guard preparation.source === self else { throw CancellationError() }
        let plan = preparation.plan, pages = preparation.pages
        @MainActor func isCurrent() -> Bool {
            guard !isShuttingDown, let context = easelContext(for: plan.tab.id),
                  context.profileID == plan.profileID, context.easel.id == plan.original.id,
                  context.easel.revision == plan.original.revision, tab(plan.tab.id) == plan.tab,
                  session.spaces.first(where: { $0.tabs.contains(where: { $0.id == plan.tab.id }) })?.id == plan.spaceID,
                  metadataWriter.easelTabCloseRequests[plan.tab.id] == nil else { return false }
            let current = invalidatedEaselLivePages(in: plan.document, profileID: plan.profileID, easelID: plan.original.id)
            return Set(current.map { $0.1.id }) == Set(pages.map { $0.record.id }) && pages.allSatisfy {
                $0.isCurrent && metadataWriter.easelTabCloseRequests[$0.record.key.tabID] == nil
            }
        }
        guard isCurrent() else { throw CancellationError() }
        for page in pages {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            page.owner.cancelPendingFullscreenSelection(for: page.web)
            page.owner.cancelWebsitePrompts(for: page.web)
            if let fullscreen = (page.web as? SplitDropWebView)?.websiteFullscreen,
               fullscreen.isBorrowed || page.web.fullscreenState != .notInFullscreen {
                let restored = await withCheckedContinuation { continuation in
                    fullscreen.exitForRetirement { continuation.resume(returning: $0) }
                }
                guard restored else { throw ProfileError.pagesClosing }
            }
        }
        guard isCurrent() else { throw CancellationError() }
    }
}
