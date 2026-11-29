import AppKit
import WebKit
import BrowserCore

private enum EaselLivePreviewError: LocalizedError {
    case changedSource
    var errorDescription: String? { "This live page has moved to a different address. Use Replace Source to change the saved capture." }
}

/// An explicit replacement transaction, never authority for a nested new card.
@MainActor final class EaselLivePreviewTarget {
    let key: EaselLivePageKey, easelID: UUID, revision: UUID, original: EaselItem
    let definition: EaselLiveCapture, replacingSource: Bool
    weak var store: BrowserStore?
    weak var canvas: EaselCanvasView?
    weak var record: EaselLivePageRecord?
    init(key: EaselLivePageKey, store: BrowserStore, window: NSWindow, replacingSource: Bool) throws {
        try store.flushEaselBoardDrafts(in: key.tabID)
        guard let record = store.liveCapturePage(for: key), !record.isRetiring, store.ownsLiveCapture(record),
              let web = record.web, web.window === window, store.isCurrentLiveCapture(web, focused: false),
              store.readerSession(for: web) == nil, let url = web.url, WebOrigin(url) != nil,
              let context = store.easelContext(for: key.tabID), let item = context.easel.items.first(where: { $0.id == key.itemID }),
              case .liveCapture(let definition) = item.content,
              let canvas = (store.isPrivate ? store : store.metadataWriter).easelCanvasViews.allObjects.first(where: {
                  $0.store === store && $0.tabID == key.tabID && $0.isCurrentPresentation && $0.window === window && $0.cards[key.itemID]?.liveContent === record.host
              }) else { throw SearchInputError.contextChanged }
        guard replacingSource || url.absoluteString == definition.sourceURL else { throw EaselLivePreviewError.changedSource }
        self.key = key; self.store = store; self.canvas = canvas; self.record = record
        easelID = context.easel.id; revision = context.easel.revision; original = item
        self.definition = definition; self.replacingSource = replacingSource
    }
    var isCurrent: Bool {
        guard let store, let canvas, let record, canvas.store === store, canvas.isCurrentPresentation,
              store.liveCapturePage(for: key) === record, !record.isRetiring, store.ownsLiveCapture(record),
              let context = store.easelContext(for: key.tabID), context.easel.revision == revision,
              context.easel.items.first(where: { $0.id == key.itemID }) == original,
              store.existingEaselDrafts?.hasDrafts(easelID: context.easel.id, profileID: context.profileID) != true else { return false }
        return true
    }
}

extension BrowserStore {
    /// Freeze document ownership at acceptance, before the coordinator queues
    /// any work. This prospective plan writes neither an asset nor metadata;
    /// publication still uses the normal transaction after native return.
    func prepareEaselLivePreviewReturn(_ raster: EaselRaster, from source: EaselCaptureSource,
                                      liveGeometry: EaselCaptureGeometry) throws -> EaselLiveEditPreparation? {
        guard source.store === self, source.isCurrent, source.canCaptureLive,
              source.capturedViewport == liveGeometry.viewport, let target = source.liveTarget,
              target.isCurrent, target.canvas != nil, target.record != nil,
              target.replacingSource || liveGeometry.crop == target.definition.crop else { throw SearchInputError.contextChanged }
        guard hasFullscreenEaselLivePages(profileID: source.profileID, easelID: target.easelID) else { return nil }
        let content = try liveGeometry.content(assetID: UUID(), raster: raster,
            sourceURL: source.attributionURL, sourceTitle: source.title)
        let item = try EaselItem(id: target.original.id, frame: target.original.frame, content: content)
        let plan = try plannedEaselEdits(in: target.key.tabID, expectedRevision: target.revision, edits: [.replace(item)])
        guard easelEditNeedsFullscreenReturn(plan) else { return nil }
        return try prepareEaselLivePageReturn(plan)
    }

    @discardableResult func publishEaselLivePreview(_ raster: EaselRaster, from source: EaselCaptureSource,
                                                   liveGeometry: EaselCaptureGeometry) throws -> EaselItem {
        guard source.store === self, source.isCurrent, source.canCaptureLive,
              source.capturedViewport == liveGeometry.viewport, let target = source.liveTarget,
              target.isCurrent, let canvas = target.canvas, let record = target.record,
              target.replacingSource || liveGeometry.crop == target.definition.crop else { throw SearchInputError.contextChanged }
        let assets = try easelAssets(for: source.profileID), asset = try assets.put(raster.data)
        var committed = false
        defer { if !committed { try? assets.remove(asset) } }
        let content = try liveGeometry.content(assetID: asset, raster: raster, sourceURL: source.attributionURL, sourceTitle: source.title)
        let item = try EaselItem(id: target.original.id, frame: target.original.frame, content: content)
        guard source.isCurrent, case .liveCapture(let definition) = content else { throw SearchInputError.contextChanged }
        _ = try canvas.commit([.replace(item)], expected: target.revision,
                             name: target.replacingSource ? "Replace Capture Source" : "Update Capture Preview",
                             beforePublish: { record.definition = definition })
        committed = true
        return item
    }
    /// Local native Undo owns the same revision and page lease. Other editors'
    /// conflicting source changes still retire their obsolete runtime pages.
    func adoptEaselLiveDefinitions(_ board: Easel, in tabID: UUID) {
        for record in easelLivePages.values where record.key.tabID == tabID && !record.isRetiring && ownsLiveCapture(record) {
            if case .liveCapture(let value) = board.items.first(where: { $0.id == record.key.itemID })?.content { record.definition = value }
        }
    }
}
