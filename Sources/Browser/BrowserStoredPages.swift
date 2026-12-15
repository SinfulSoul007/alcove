import AppKit
import BrowserCore

enum BrowserPageSourceError: Error { case unavailable, wrongScope, busy }

/// A retained UI action must retain neither its model nor permission to a tab
/// whose stored generation has changed, even if the physical context is reused.
@MainActor private final class BrowserStoredPageBackend: BrowserPageBackend {
    private weak var store: BrowserStore?
    private weak var source: (any BrowserPageSource)?
    private let binding: StoredPageBinding
    private let attachmentID: UUID
    private let inner: any BrowserPageBackend
    var engine: BrowserPageEngine { inner.engine }
    init(store:BrowserStore,source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding,inner:any BrowserPageBackend) {
        self.store = store; self.source = source; self.attachmentID = attachmentID; self.binding = binding; self.inner = inner
    }
    private var current: Bool {
        guard let store, let source else { return false }
        guard store.matchesPageSource(source,attachmentID:attachmentID,binding:binding), source.isCurrent(binding) else { return false }
        return store.matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding)
    }
    var nativeView: NSView? { guard current, let view = inner.nativeView, current else { return nil }; return view }
    var navigationSnapshot: PageNavigationSnapshot? {
        guard current, let snapshot = inner.navigationSnapshot, snapshot.context == binding.context, current else { return nil }; return snapshot
    }
    func performNavigation(_ operation:PageNavigationOperation,expectedContext:PageContext) -> Bool {
        guard expectedContext == binding.context, current else { return false }
        return inner.performNavigation(operation,expectedContext:expectedContext)
    }
    /// Cached generation plus model-only checks, safe as the last fence after
    /// the inner adapter has finished all potentially reentrant SDK queries.
    private var currentFindModel: Bool {
        guard let store, let source,
              store.matchesPageSourceModel(source, attachmentID: attachmentID, binding: binding),
              source.pageLocation(tabID: binding.tabID, profileID: binding.context.profileID) == .prepared(binding) else { return false }
        return store.matchesPageSourceModel(source, attachmentID: attachmentID, binding: binding)
    }
    var findDocumentID: UUID? {
        guard !EngineNativeEvents.isDelivering, current, let document = inner.findDocumentID, currentFindModel else { return nil }
        return document
    }
    @discardableResult func find(_ query: String, backwards: Bool, expectedDocument: UUID, expectedContext: PageContext,
                                 completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current, inner.findDocumentID == expectedDocument, current else { return false }
        return inner.find(query, backwards: backwards, expectedDocument: expectedDocument, expectedContext: expectedContext,
                          validating: { self.currentFindModel }) { [weak self] count, active, final in
            guard let self, self.current, self.inner.findDocumentID == expectedDocument, self.current else { return }
            completion(count, active, final)
        }
    }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext) -> Bool {
        stopFinding(expectedDocument: expectedDocument, expectedContext: expectedContext, validating: { true })
    }
    @discardableResult func stopFinding(expectedDocument: UUID, expectedContext: PageContext,
                                        validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current, inner.findDocumentID == expectedDocument, current else { return false }
        return inner.stopFinding(expectedDocument: expectedDocument, expectedContext: expectedContext,
                                 validating: { self.currentFindModel && validating() })
    }
    var outputDocumentID: UUID? {
        guard !EngineNativeEvents.isDelivering, current, let document = inner.outputDocumentID,
              currentFindModel else { return nil }
        return document
    }
    @discardableResult func exportPDF(expectedDocument: UUID, expectedContext: PageContext,
        validating: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<PagePDFDocument, PagePDFFailure>) -> Void) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current,
              inner.outputDocumentID == expectedDocument, current else { return false }
        return inner.exportPDF(expectedDocument: expectedDocument, expectedContext: expectedContext,
            validating: { [weak self] in
                guard let self else { return false }
                return self.currentFindModel && validating()
            }) { [weak self] result in
                guard let self, self.current, self.inner.outputDocumentID == expectedDocument,
                      self.currentFindModel, validating() else { return }
                completion(result)
            }
    }

@discardableResult func capturePagePNG(expectedDocument: UUID, expectedContext: PageContext,
    validating: @escaping @MainActor () -> Bool,
    completion: @escaping @MainActor (Result<Data, BrowserPageCaptureFailure>) -> Void) -> Bool {
    guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current,
          inner.outputDocumentID == expectedDocument, current else { return false }
    return inner.capturePagePNG(expectedDocument: expectedDocument, expectedContext: expectedContext,
        validating: { [weak self] in self?.currentFindModel == true && validating() }) { [weak self] result in
            guard let self, self.current, self.inner.outputDocumentID == expectedDocument,
                  self.currentFindModel, validating() else { return }
            completion(result)
        }
}

    var readerDocumentID: UUID? {
        guard !EngineNativeEvents.isDelivering, current, let document = inner.readerDocumentID,
              currentFindModel else { return nil }
        return document
    }
    @discardableResult func extractReaderArticle(expectedDocument: UUID, expectedContext: PageContext,
        validating: @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<ReaderArticle, ReaderFailure>) -> Void) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current,
              inner.readerDocumentID == expectedDocument, current else { return false }
        return inner.extractReaderArticle(expectedDocument: expectedDocument, expectedContext: expectedContext,
            validating: { self.currentFindModel && validating() }) { [weak self] result in
                guard let self, self.current, self.inner.readerDocumentID == expectedDocument,
                      self.currentFindModel else { return }
                completion(result)
            }
    }
    var canShowCastDialog:Bool {
        guard !EngineNativeEvents.isDelivering,current,inner.canShowCastDialog,currentFindModel else{return false}
        return true
    }
    @discardableResult func showCastDialog(expectedContext:PageContext,validating:@MainActor()->Bool)->Bool {
        guard !EngineNativeEvents.isDelivering,expectedContext==binding.context,current else{return false}
        return inner.showCastDialog(expectedContext:expectedContext,validating:{self.currentFindModel && validating()})
    }
    var canShowDeveloperTools:Bool {
        guard !EngineNativeEvents.isDelivering,current,inner.canShowDeveloperTools,currentFindModel else{return false}
        return true
    }
    @discardableResult func performDeveloperTools(_ command:BrowserDeveloperToolsCommand,expectedContext:PageContext,
                                                   validating:@MainActor()->Bool)->Bool {
        guard !EngineNativeEvents.isDelivering,expectedContext==binding.context,current else{return false}
        return inner.performDeveloperTools(command,expectedContext:expectedContext,validating:{self.currentFindModel && validating()})
    }
    var canPrintPage: Bool {
        guard !EngineNativeEvents.isDelivering, current,
              inner.navigationSnapshot?.context == binding.context,
              inner.canPrintPage, currentFindModel else { return false }
        return true
    }
    @discardableResult func printPage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current else { return false }
        return inner.printPage(expectedContext: expectedContext,
                               validating: { self.currentFindModel && validating() })
    }
    var canSavePage: Bool {
        guard !EngineNativeEvents.isDelivering, current,
              inner.navigationSnapshot?.context == binding.context,
              inner.canSavePage, currentFindModel else { return false }
        return true
    }
    @discardableResult func savePage(expectedContext: PageContext,
                                      validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current else { return false }
        return inner.savePage(expectedContext: expectedContext,
                               validating: { self.currentFindModel && validating() })
    }
    var tabAudioState: (audible: Bool, muted: Bool)? {
        guard !EngineNativeEvents.isDelivering, current,
              let state = inner.tabAudioState, currentFindModel else { return nil }
        return state
    }
    @discardableResult func setTabMuted(_ muted: Bool, expectedContext: PageContext,
                                       validating: @MainActor () -> Bool) -> Bool {
        guard !EngineNativeEvents.isDelivering, expectedContext == binding.context, current else { return false }
        return inner.setTabMuted(muted, expectedContext: expectedContext,
                                 validating: { self.currentFindModel && validating() })
    }
    var zoomFactor: Double? {
        guard current, inner.navigationSnapshot?.context == binding.context,
              let factor = inner.zoomFactor, factor.isFinite, factor > 0, current else { return nil }
        return factor
    }
    @discardableResult func setZoomFactor(_ factor: Double, expectedContext: PageContext) -> Bool {
        guard expectedContext == binding.context, factor.isFinite, factor > 0, current else { return false }
        return inner.setZoomFactor(factor, expectedContext: expectedContext)
    }
}

extension BrowserStore {
    func authorizesNativePermission(source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) -> Bool {
        let writer = metadataWriter
        func model() -> Bool {
            guard !EngineNativeEvents.isDelivering, pageEngine == .chromium, metadataWriter === writer,
                  nativeProfileBindingReady, matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding),
                  visiblePaneIDs.contains(binding.tabID) else { return false }
            if !isPrivate {
                guard writer.acceptsNewRuntimeWork, writer.savingEnabled, !writer.awaitingInitialMetadata,
                      !writer.profileInUse, writer.vault != nil, savingEnabled, !awaitingInitialMetadata, !profileInUse,
                      let lease = writer.metadataOwnership else { return false }
                do { try lease.validate() } catch { return false }
            }
            return true
        }
        guard model(), source.isCurrent(binding), model(),
              let page = resolvePagePresentation(source,attachmentID:attachmentID,tabID:binding.tabID,binding:binding),
              let window = page.window,
              NativePageHost.isPresentedForPermission(page.view,identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachmentID,binding:binding),window:window) else { return false }
        return model()
    }
    func attachPageSource(_ source:any BrowserPageSource,ownerID:UUID) throws {
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid else { throw BrowserPageSourceError.unavailable }
        guard source.isPrivate == isPrivate, source.engine == .chromium, pageEngine == source.engine,
              BrowserNativeWindowHost.currentOwner(for:self).map({ $0 == ownerID }) ?? true else { throw BrowserPageSourceError.wrongScope }
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid, !awaitingInitialMetadata, !profileInUse, isPrivate || savingEnabled,
              views.isEmpty, peekPages.isEmpty, source.hasOwner(ownerID) else { throw BrowserPageSourceError.unavailable }
        // Source queries can synchronously call back into the model.
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid, !awaitingInitialMetadata, !profileInUse, isPrivate || savingEnabled,
              views.isEmpty, peekPages.isEmpty,
              BrowserNativeWindowHost.currentOwner(for:self).map({ $0 == ownerID }) ?? true else { throw BrowserPageSourceError.unavailable }
        if let pageSource {
            guard pageSource === source, pageSourceOwnerID == ownerID else { throw BrowserPageSourceError.busy }; return
        }
        let attachmentID = UUID()
        nativeTabAudio.removeAll()
        pageSource = source; pageSourceOwnerID = ownerID; pageSourceAttachmentID = attachmentID
        var attached = false
        defer {
            if !attached, pageSource === source, pageSourceOwnerID == ownerID, pageSourceAttachmentID == attachmentID {
                detachPageSource()
            }
        }
        let token = source.observe { [weak self, weak source] binding,fields in
            guard let self, let source else { return }
            self.consumePageChange(source,attachmentID:attachmentID,binding:binding,fields:fields)
        }
        guard pageSource === source, pageSourceOwnerID == ownerID, pageSourceAttachmentID == attachmentID, acceptsNewRuntimeWork, nativeProfileAuthorityValid,
              !awaitingInitialMetadata, !profileInUse, isPrivate || savingEnabled,
              BrowserNativeWindowHost.currentOwner(for:self).map({ $0 == ownerID }) ?? true else {
            source.removeObserver(token); throw BrowserPageSourceError.unavailable
        }
        pageSourceObservation = token; source.refresh()
        guard pageSource === source, pageSourceOwnerID == ownerID, pageSourceAttachmentID == attachmentID, acceptsNewRuntimeWork, nativeProfileAuthorityValid,
              !awaitingInitialMetadata, !profileInUse, isPrivate || savingEnabled,
              BrowserNativeWindowHost.currentOwner(for:self).map({ $0 == ownerID }) ?? true else { throw BrowserPageSourceError.unavailable }
        revision += 1
        scheduleNativePages()
        attached = true
    }
    func detachPageSource() {
        stopNativePageFind()
        cancelNativePageWork()
        let previous = pageSource, token = pageSourceObservation
        nativeTabAudio.removeAll()
        pageSource = nil; pageSourceOwnerID = nil; pageSourceAttachmentID = nil; pageSourceObservation = nil
        if let previous, let token { previous.removeObserver(token) }
        if previous != nil { revision += 1 }
    }
    /// Model-only check; keep this free of source/native queries so it can be
    /// the final validation after a potentially reentrant engine callback.
    fileprivate func matchesPageSourceModel(_ source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) -> Bool {
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid, pageSource === source, pageSourceAttachmentID == attachmentID,
              binding.context.isPrivate == isPrivate, pageSourceOwnerID == binding.context.ownerID,
              profileID(for:binding.tabID) == binding.context.profileID,
              !profileUnavailable(binding.context.profileID), tab(binding.tabID) != nil else { return false }
        return windowGroup.map { $0.presentation(tabID:binding.tabID,in:self) == .owned } ?? true
    }
    fileprivate func matchesPageSource(_ source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) -> Bool {
        guard matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding),
              source.isPrivate == isPrivate, source.engine == .chromium, source.hasOwner(binding.context.ownerID) else { return false }
        return matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding)
    }
    private func resolvedStoredPage(_ tabID:UUID) -> BrowserBoundPage? {
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid,
              let source = pageSource, let owner = pageSourceOwnerID, let attachmentID = pageSourceAttachmentID,
              let profile = profileID(for:tabID), !profileUnavailable(profile),
              let page = source.resolve(tabID:tabID,profileID:profile,ownerID:owner),
              page.binding.tabID == tabID, matchesPageSource(source,attachmentID:attachmentID,binding:page.binding),
              page.backend.engine == source.engine, page.backend.navigationSnapshot?.context == page.binding.context,
              source.isCurrent(page.binding), matchesPageSourceModel(source,attachmentID:attachmentID,binding:page.binding) else { return nil }
        return page
    }
    /// The model can already contain the next destination while the old document
    /// is visible. Only the engine can supply the address of the committed page.
    func focusedCommittedAddress(in window: NSWindow) -> URL? {
        guard !EngineNativeEvents.isDelivering, let id = focusedID,
              let source = pageSource, let attachment = pageSourceAttachmentID else { return nil }
        let selection = tabSelectionGeneration, version = source.presentationVersion
        let profile = activeProfileID
        guard case let .prepared(binding) = source.pageLocation(tabID: id, profileID: profile),
              let document = source.documentGeneration(for: binding),
              let page = resolvedStoredPage(id), page.binding == binding,
              let address = page.metadata.committedURL, let url = URL(string: address),
              let view = page.backend.nativeView, source.isCurrent(binding),
              source.documentGeneration(for: binding) == document, source.presentationVersion == version,
              source.pageLocation(tabID: id, profileID: profile) == .prepared(binding),
              view.window === window, focusedID == id, tabSelectionGeneration == selection,
              activeProfileID == profile, binding.context.profileID == profile,
              matchesPageSourceModel(source, attachmentID: attachment, binding: binding) else { return nil }
        return url
    }
    func resolvePagePresentation(_ source:any BrowserPageSource,attachmentID:UUID,tabID:UUID,binding:StoredPageBinding? = nil) -> BrowserBoundPagePresentation? {
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid else { return nil }
        let version = source.presentationVersion
        guard acceptsNewRuntimeWork, nativeProfileAuthorityValid, pageSource === source, pageSourceAttachmentID == attachmentID,
              source.isPrivate == isPrivate, source.engine == .chromium,
              let owner = pageSourceOwnerID, let profile = profileID(for:tabID), !profileUnavailable(profile),
              let page = source.presentation(tabID:tabID,profileID:profile,ownerID:owner),
              page.binding.tabID == tabID, binding.map({ $0 == page.binding }) ?? true,
              matchesPageSourceModel(source,attachmentID:attachmentID,binding:page.binding), source.isPresentable(page.binding),
              source.presentationVersion == version, matchesPageSourceModel(source,attachmentID:attachmentID,binding:page.binding) else { return nil }
        return page
    }
    func isPresentationCurrent(_ source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding,version:UInt64) -> Bool {
        matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding) && source.presentationVersion == version && matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding)
    }
    func pagePresentation(forTabID tabID:UUID) -> BrowserPagePresentation? {
        guard let source = pageSource, let attachmentID = pageSourceAttachmentID,
              let page = resolvePagePresentation(source,attachmentID:attachmentID,tabID:tabID) else { return nil }
        return BrowserPagePresentation(store:self,source:source,attachmentID:attachmentID,binding:page.binding)
    }
    func pageBackend(forTabID tabID:UUID) -> (any BrowserPageBackend)? {
        if let source = pageSource {
            guard let attachmentID = pageSourceAttachmentID, let page = resolvedStoredPage(tabID),
                  matchesPageSourceModel(source,attachmentID:attachmentID,binding:page.binding) else { return nil }
            return BrowserStoredPageBackend(store:self,source:source,attachmentID:attachmentID,binding:page.binding,inner:page.backend)
        }
        return views[tabID].flatMap { pageBackend(for:$0) }
    }
    var primaryPageBackend: (any BrowserPageBackend)? {
        if pageSource != nil { return focusedID.flatMap { pageBackend(forTabID:$0) } }
        return primaryWebsiteView.flatMap { pageBackend(for:$0) }
    }
    var primaryLoadingProgress: Double? {
        if let source = pageSource {
            guard let attachmentID = pageSourceAttachmentID, let id = focusedID, let page = resolvedStoredPage(id),
                  page.backend.navigationSnapshot?.state.isLoading == true, source.isCurrent(page.binding),
                  matchesPageSourceModel(source,attachmentID:attachmentID,binding:page.binding) else { return nil }
            return page.metadata.progress.isFinite ? min(1,max(0,page.metadata.progress)) : 0
        }
        guard let web = currentView, web.isLoading else { return nil }; return web.estimatedProgress
    }
    private func consumePageChange(_ source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding,fields:BrowserPageFields) {
        if fields.contains(.historyVisit) {
            recordNativeHistoryVisit(from:source,attachmentID:attachmentID,binding:binding)
        }
        guard fields != .historyVisit else { return }
        if fields.contains(.presentation), pageSource === source, pageSourceAttachmentID == attachmentID {
            nativeTabAudio = nativeTabAudio.filter { _, audio in
                source.pageLocation(tabID:audio.binding.tabID,profileID:audio.binding.context.profileID) == .prepared(audio.binding) &&
                    matchesPageSourceModel(source,attachmentID:attachmentID,binding:audio.binding)
            }
        }
        if fields.contains(.presentation), pageSource === source, pageSourceAttachmentID == attachmentID {
            windowGroup?.reconcileNativePresentation(binding, in: self, source: source)
            resumeNativeInitialClaim()
        }
        if fields.contains(.presentation), acceptsNewRuntimeWork, nativeProfileAuthorityValid, pageSource === source, pageSourceAttachmentID == attachmentID {
            revision += 1
        }
        guard matchesPageSource(source,attachmentID:attachmentID,binding:binding), let page = resolvedStoredPage(binding.tabID), page.binding == binding,
              source.isCurrent(binding), matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding) else { return }
        // The backend returns its callback-fed cache. Publish only after the
        // original stored generation survives every potentially reentrant read.
        let audio = page.backend.tabAudioState
        guard source.isCurrent(binding), matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding) else { return }
        if let audio {
            nativeTabAudio[binding.tabID] = BrowserTabAudioSnapshot(sourceID:ObjectIdentifier(source),attachmentID:attachmentID,
                binding:binding,audible:audio.audible,muted:audio.muted)
        } else { nativeTabAudio.removeValue(forKey:binding.tabID) }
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
        guard matchesPageSource(source,attachmentID:attachmentID,binding:binding), source.isCurrent(binding),
              matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding) else { return }
        if fields.contains(.favicon) { siteIcons[binding.tabID] = metadata.favicon }
        revision += 1
    }
    private func recordNativeHistoryVisit(from source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) {
        guard !isPrivate, !EngineNativeEvents.isDelivering else { return }
        let writer = metadataWriter, profile = binding.context.profileID
        guard let lease = writer.metadataOwnership else { return }
        func current() -> Bool {
            matchesPageSourceModel(source,attachmentID:attachmentID,binding:binding) &&
                nativeProfileBindingReady && savingEnabled && !awaitingInitialMetadata && !profileInUse &&
                metadataWriter === writer && writer.acceptsNewRuntimeWork && writer.savingEnabled &&
                !writer.awaitingInitialMetadata && !writer.profileInUse && writer.vault != nil &&
                writer.metadataOwnership === lease && !writer.profileUnavailable(profile)
        }
        guard current(), let visit = source.takeHistoryVisit(for:binding),
              let url = URL(string:visit.url), let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"), url.host?.isEmpty == false,
              source.isCurrent(binding), source.documentGeneration(for:binding) == visit.documentGeneration,
              current() else { return }
        do { try lease.validate() } catch { return }
        mutateLibrary(for:profile) { $0.record(title:visit.title,url:visit.url) }
        save()
    }
}
