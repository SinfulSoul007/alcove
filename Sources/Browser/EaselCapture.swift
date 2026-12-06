import AppKit
import WebKit
import BrowserCore

struct EaselCaptureGeometry: Equatable, Sendable {
    let viewport: EaselCaptureViewport
    let crop: EaselCaptureCrop

    func content(assetID: UUID, raster: EaselRaster, sourceURL: String?, sourceTitle: String?) throws -> EaselItemContent {
        guard let sourceURL, let sourceTitle else { throw EaselError.invalidContent }
        return .liveCapture(try EaselLiveCapture(previewAssetID: assetID,
            pixelWidth: raster.pixelWidth, pixelHeight: raster.pixelHeight,
            sourceURL: sourceURL, sourceTitle: sourceTitle, viewport: viewport, crop: crop))
    }
}

/// One exact live document owns a capture through snapshot, preview and publish.
/// A destination picker may change selection; it cannot change this source.
@MainActor final class EaselCaptureSource {
    weak var store: BrowserStore?
    weak var web: WKWebView?
    weak var window: NSWindow?
    weak var renderedWeb: WKWebView?
    private weak var reader: ReaderSession?
    private let nativeTarget: BrowserNativeEaselCaptureTarget?
    var isNative: Bool { nativeTarget != nil }
    private(set) var capturedViewport: EaselCaptureViewport?
    let profileID: UUID, generation: UUID
    let document: NSUUID, presentation: NSUUID
    let url: URL, title: String
    let spaceID: UUID?
    let liveTarget: EaselLivePreviewTarget?
    convenience init(web: WKWebView, store: BrowserStore, window: NSWindow) throws {
        try self.init(web: web, store: store, window: window, liveTarget: nil)
    }
    convenience init(liveCapture key: EaselLivePageKey, store: BrowserStore, window: NSWindow, replacingSource: Bool) throws {
        let target = try EaselLivePreviewTarget(key: key, store: store, window: window, replacingSource: replacingSource)
        guard let web = target.record?.web else { throw SearchInputError.contextChanged }
        try self.init(web: web, store: store, window: window, liveTarget: target)
    }
    private init(web: WKWebView, store: BrowserStore, window: NSWindow, liveTarget: EaselLivePreviewTarget?) throws {
        nativeTarget = nil
        let authorized = liveTarget.map { $0.isCurrent && store.isCurrentLiveCapture(web, focused: false) && store.readerSession(for: web) == nil }
            ?? (store.liveCaptureID(for: web) == nil && store.isFocusedWebsite(web))
        guard authorized, web.window === window, window.attachedSheet == nil,
              store.canModifyLocalMetadata, let profile = store.profileID(for: web), let url = web.url,
              ["https", "http", "file", "about"].contains(url.scheme?.lowercased() ?? "") else { throw SearchInputError.contextChanged }
        self.liveTarget = liveTarget
        self.web = web; self.store = store; self.window = window; profileID = profile
        generation = store.easelImageGeneration(for: profile)
        document = store.documentIdentity(for: web); presentation = store.presentationIdentity(for: web)
        self.url = url; spaceID = store.spaceID(for: web)
        var label = (web.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if label.isEmpty { label = url.host ?? "Page capture" }
        while label.utf8.count > 256 { label.removeLast() }
        title = label
        if let reader = store.readerSession(for: web) {
            guard reader.isCurrent, reader.state == .ready, reader.reader.window === window else { throw SearchInputError.contextChanged }
            self.reader = reader; renderedWeb = reader.reader
        } else { renderedWeb = web }
    }
    init(native target: BrowserNativeEaselCaptureTarget) throws {
        guard target.isCurrent, target.canDispatch(), let store = target.store, let window = target.window,
              store.canModifyLocalMetadata else { throw SearchInputError.contextChanged }
        nativeTarget = target; self.store = store; self.window = window
        profileID = target.binding.context.profileID; generation = store.easelImageGeneration(for: profileID)
        document = NSUUID(); presentation = NSUUID(); url = target.url; spaceID = target.spaceID; liveTarget = nil
        renderedWeb = target.renderedReader
        var label = target.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if label.isEmpty { label = target.url.host ?? "Page capture" }
        while label.utf8.count > 256 { label.removeLast() }
        title = label
    }
    /// Capture only the native original. A displayed Reader uses the existing
    /// inert presentation snapshot path through renderedWeb instead.
    @discardableResult func snapshotNative(_ completion: @escaping (Result<EaselRaster, Error>) -> Void) -> Bool {
        guard let nativeTarget, renderedWeb == nil, isCurrent else { return false }
        // The final effect fence includes current command availability. Once
        // accepted, retain the exact document through temporary focus/UI changes;
        // EaselSheetReadiness waits before presenting its completed capture.
        var issued = false
        let accepted = nativeTarget.backend.capturePagePNG(expectedDocument: nativeTarget.document,
            expectedContext: nativeTarget.binding.context, validating: { [weak self, weak nativeTarget] in
                self?.isCurrent == true && (issued || nativeTarget?.canDispatch() == true)
            }) { [weak self] result in
                guard let self, self.isCurrent else { return }
                do { completion(.success(try EaselRaster(data: result.get()))) }
                catch { completion(.failure(error)) }
            }
        // The pinned SDK posts every reply after the accepted call returns.
        // A refused dispatch must never advance into reply authority.
        issued = accepted
        return accepted
    }
    var isCurrent: Bool {
        if let nativeTarget {
            guard let store, let window, nativeTarget.store === store, nativeTarget.window === window,
                  !store.isShuttingDown, !store.profileUnavailable(profileID), store.canModifyLocalMetadata,
                  store.easelImageGeneration(for: profileID) == generation,
                  nativeTarget.binding.context.profileID == profileID,
                  nativeTarget.binding.context.isPrivate == store.isPrivate, nativeTarget.isCurrent,
                  nativeTarget.backend.outputDocumentID == nativeTarget.document, nativeTarget.isCurrent else { return false }
            return renderedWeb === nativeTarget.renderedReader
        }
        guard let store, let web, let window, let renderedWeb, !store.isShuttingDown,
              !store.profileUnavailable(profileID), store.canModifyLocalMetadata,
              store.easelImageGeneration(for: profileID) == generation,
              web.window === window, web.url == url, store.profileID(for: web) == profileID,
              store.documentIdentity(for: web) === document, store.presentationIdentity(for: web) === presentation,
              store.isVisibleWebsite(web), renderedWeb.window === window else { return false }
        if let liveTarget, !liveTarget.isCurrent { return false }
        if let reader { return store.readerSession(for: web) === reader && reader.isCurrent && reader.state == .ready && renderedWeb === reader.reader }
        return store.readerSession(for: web) == nil && renderedWeb === web
    }
    var attributionURL: String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 8192 else { return nil }
        return url.absoluteString
    }
    var canCaptureLive: Bool { nativeTarget == nil && reader == nil && renderedWeb === web && attributionURL != nil }
    func bindCapturedViewport(_ viewport: EaselCaptureViewport) {
        guard isCurrent, canCaptureLive, capturedViewport == nil else { return }
        capturedViewport = viewport
    }
}

enum EaselCaptureDestination {
    case new(title: String)
    case existing(id: UUID, revision: UUID)
}

extension BrowserStore {
    @discardableResult func publishEaselCapture(_ raster: EaselRaster, from source: EaselCaptureSource,
                                                destination: EaselCaptureDestination,
                                                liveGeometry: EaselCaptureGeometry? = nil) throws -> UUID {
        guard source.liveTarget == nil, source.store === self, source.isCurrent else { throw SearchInputError.contextChanged }
        if let liveGeometry {
            guard source.canCaptureLive, source.capturedViewport == liveGeometry.viewport else { throw SearchInputError.contextChanged }
        }
        let profile = source.profileID
        if case .existing(let id, _) = destination { try existingEaselDrafts?.flush(easelID: id, profileID: profile) }
        guard source.isCurrent else { throw SearchInputError.contextChanged }
        var candidate = makeDocument(), records = candidate.library(for: profile)
        var board: Easel
        switch destination {
        case .new(let title): board = try Easel(title: title)
        case .existing(let id, let revision):
            guard let existing = records.easels?.first(where: { $0.id == id }), existing.revision == revision else { throw EaselError.staleRevision }
            board = existing
        }
        let assets = try easelAssets(for: profile), asset = try assets.put(raster.data)
        var committed = false
        defer { if !committed { try? assets.remove(asset) } }
        let width = min(640, max(120, Double(raster.pixelWidth)))
        let height = min(640, max(80, width * Double(raster.pixelHeight) / Double(raster.pixelWidth)))
        let content = try liveGeometry?.content(assetID: asset, raster: raster,
            sourceURL: source.attributionURL, sourceTitle: source.title)
            ?? .image(assetID: asset, pixelWidth: raster.pixelWidth, pixelHeight: raster.pixelHeight,
                      sourceURL: source.attributionURL, sourceTitle: source.title)
        let item = try EaselItem(frame: EaselFrame(x: 80, y: 80, width: width, height: height),
                                 content: content)
        try board.apply(.insert(item), expectedRevision: board.revision)
        if let index = records.easels?.firstIndex(where: { $0.id == board.id }) { records.easels?[index] = board }
        else { records.easels = [board] + (records.easels ?? []) }
        candidate.setLibrary(records, for: profile)
        let target: UUID
        if let captured = source.spaceID, candidate.session.spaces.contains(where: { $0.id == captured && (isPrivate || $0.effectiveProfileID == profile) }) { target = captured }
        else if let space = candidate.session.spaces.first(where: { isPrivate || $0.effectiveProfileID == profile }) { target = space.id }
        else {
            var space = Space(name: profiles.first(where: { $0.id == profile })?.name ?? "Personal", tabs: [])
            space.profileID = profile; candidate.session.spaces.append(space); target = space.id
        }
        if let index = candidate.session.spaces.firstIndex(where: { $0.id == target }),
           let tab = candidate.session.spaces[index].tabs.first(where: { EaselRoute.parse($0.url)?.id == board.id }) {
            candidate.session.spaces[index].selected = tab.id; candidate.session.activateSpace(target)
        } else { _ = try insertEaselTab(board, in: target, document: &candidate) }
        guard source.isCurrent else { throw SearchInputError.contextChanged }
        try commitQuickDocument(candidate, beforePublish: { self.closePrimaryPeek(); self.dismissCommand() })
        committed = true; return board.id
    }
}

extension BrowserStore {
    func canCapturePage(_ web: WKWebView) -> Bool {
        guard liveCaptureID(for: web) == nil, !isShuttingDown, canModifyLocalMetadata, let profile = profileID(for: web),
              !profileUnavailable(profile), web.url != nil, web.window != nil else { return false }
        return readerSession(for: web).map { $0.isCurrent && $0.state == .ready } ?? true
    }
    var canRequestPageCapture: Bool {
        if let web = primaryPeekView ?? currentView { return canCapturePage(web) }
        return pageEngine == .chromium && nativePageCaptureAvailable?() == true
    }
    func requestPageCapture() {
        if let web = primaryPeekView ?? currentView {
            guard canCapturePage(web) else { return }; capturePageRequested?(web)
        } else if pageEngine == .chromium { nativePageCaptureRequested?() }
    }
}
