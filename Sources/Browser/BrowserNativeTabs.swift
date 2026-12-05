import Foundation
import BrowserCore

@MainActor struct BrowserNativeURLNavigationRequest {
    let source: any BrowserPageSource
    let ownerID: UUID
    let attachmentID: UUID
    let profileID: UUID
    let spaceID: UUID
    let groupID: ObjectIdentifier?
    let windowID: UUID?
}
enum BrowserNativeURLNavigationError: LocalizedError {
    case unavailable, invalidAddress
    var errorDescription: String? {
        switch self {
        case .unavailable: "This browser page is not ready. Try again when its profile is available."
        case .invalidAddress: "This address can’t be opened in the browser."
        }
    }
}

extension BrowserStore {
    func cancelNativePageWork() {
        nativeInitialClaimTask?.cancel(); nativeInitialClaimTask = nil
        pendingNativeInitialClaim = nil; pendingNativeInitialSelection = nil
        suspendNativePagePreparation()
        nativeTabCloseRequests.removeAll()
    }
    func suspendNativePagePreparation() {
        nativePageWorkGeneration = UUID()
        nativePagePreparationTask?.cancel(); nativePagePreparationTask = nil
        nativePreparingTabIDs.removeAll()
    }
    /// Model-only final check after potentially reentrant source/native calls.
    private func matchesNativeSource(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID) -> Bool {
        pageEngine == .chromium && acceptsNewRuntimeWork && nativeProfileAuthorityValid && !awaitingInitialMetadata &&
        !profileInUse && (isPrivate || savingEnabled) && pageSource === source &&
        pageSourceOwnerID == ownerID && pageSourceAttachmentID == attachmentID &&
        (BrowserNativeWindowHost.currentOwner(for:self).map { $0 == ownerID } ?? true)
    }
    private func matchesNativeNavigationSource(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID) -> Bool {
        nativeProfileBindingReady && matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID)
    }
    func nativeURLNavigationRequest() throws -> BrowserNativeURLNavigationRequest {
        guard !EngineNativeEvents.isDelivering,let source = pageSource,let ownerID = pageSourceOwnerID,
              let attachmentID = pageSourceAttachmentID,
              matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
              !profileUnavailable(activeProfileID) else { throw BrowserNativeURLNavigationError.unavailable }
        let request = BrowserNativeURLNavigationRequest(source:source,ownerID:ownerID,attachmentID:attachmentID,
            profileID:activeProfileID,spaceID:space.id,groupID:windowGroup.map(ObjectIdentifier.init),windowID:windowGroupID)
        guard source.hasOwner(ownerID),matchesNativeURLRequest(request) else { throw BrowserNativeURLNavigationError.unavailable }
        return request
    }
    private func matchesNativeURLRequest(_ request:BrowserNativeURLNavigationRequest) -> Bool {
        matchesNativeNavigationSource(request.source,ownerID:request.ownerID,attachmentID:request.attachmentID) &&
        activeProfileID == request.profileID && space.id == request.spaceID &&
        windowGroup.map(ObjectIdentifier.init) == request.groupID && windowGroupID == request.windowID
    }
    func navigateNativePage(_ id:UUID,to url:URL,request:BrowserNativeURLNavigationRequest,generation:UUID) throws {
        guard BrowserNativeURLPolicy.permits(url) else { throw BrowserNativeURLNavigationError.invalidAddress }
        guard matchesNativeURLRequest(request),tabSelectionGeneration == generation,focusedID == id,ownsNativeTab(id,profileID:request.profileID),
              nativeTabCloseRequests[id] == nil,let original = tab(id) else { throw BrowserNativeURLNavigationError.unavailable }
        let source = request.source
        func model() -> Bool {
            matchesNativeURLRequest(request) && tabSelectionGeneration == generation && focusedID == id &&
            ownsNativeTab(id,profileID:request.profileID) && nativeTabCloseRequests[id] == nil
        }
        nativePreparingTabIDs.insert(id)
        defer { nativePreparingTabIDs.remove(id) }
        let binding = try source.preparePage(tabID:id,profileID:request.profileID,ownerID:request.ownerID)
        guard binding.tabID == id,binding.context.ownerID == request.ownerID,binding.context.profileID == request.profileID,
              binding.context.isPrivate == isPrivate,source.isCurrent(binding),model(),tab(id) == original else {
            throw BrowserNativeURLNavigationError.unavailable
        }
        var pending = original; pending.url = url.absoluteString; pending.title = url.host ?? "Page"
        update(id) { $0.url = pending.url; $0.title = pending.title }
        // Roll back only this request's untouched model transaction. Readiness
        // may have disappeared; never query a native object to undo local data.
        func rollback() {
            guard acceptsNewRuntimeWork,pageSource === source,pageSourceAttachmentID == request.attachmentID,
                  pageSourceOwnerID == request.ownerID,profileID(for:id) == request.profileID,
                  tabSelectionGeneration == generation,tab(id) == pending else { return }
            update(id) { $0.url = original.url; $0.title = original.title }
        }
        guard model(),tab(id) == pending else { rollback(); throw BrowserNativeURLNavigationError.unavailable }
        let loaded = source.loadPageURL(binding,url:url,userInitiated:true,onlyIfInitial:false,
                                        validating:{ model() && self.tab(id) == pending })
        guard loaded,model(),source.isCurrent(binding),model() else {
            rollback(); throw BrowserNativeURLNavigationError.unavailable
        }
        let selected = source.selectPage(binding)
        guard selected,model(),source.isCurrent(binding),model() else { throw BrowserNativeURLNavigationError.unavailable }
    }
    private func ownsNativeTab(_ id:UUID,profileID:UUID,removingFromSidebar:Bool = false) -> Bool {
        guard tab(id) != nil,self.profileID(for:id) == profileID,!profileUnavailable(profileID) else { return false }
        guard let windowGroup else { return true }
        if windowGroup.presentation(tabID:id,in:self) == .owned { return true }
        // A shelf-only Favorite has no workspace assignment. The native source
        // still validates any physical page's exact owner before retirement.
        return removingFromSidebar && windowGroup.containsPrimary(self) && activeProfileID == profileID &&
            favorites(for:profileID).contains(where: { $0.id == id }) &&
            !session.spaces.contains(where: { $0.tabs.contains(where: { $0.id == id }) })
    }
    func scheduleNativePages() {
        guard nativeProfileBindingReady, pageEngine == .chromium, let source = pageSource, let ownerID = pageSourceOwnerID,
              let attachmentID = pageSourceAttachmentID,
              matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
        let generation = UUID(); nativePageWorkGeneration = generation
        nativePagePreparationTask?.cancel()
        nativePagePreparationTask = Task { @MainActor [weak self,weak source] in
            guard let self,let source,!Task.isCancelled,self.nativePageWorkGeneration == generation else { return }
            defer { if self.nativePageWorkGeneration == generation { self.nativePagePreparationTask = nil } }
            if EngineNativeEvents.isDelivering {
                EngineNativeEvents.scheduleAfterDelivery { [weak self,weak source] in
                    guard let self,let source,self.nativePageWorkGeneration == generation,
                          self.matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
                    self.scheduleNativePages()
                }
                return
            }
            self.prepareNativePages(source,ownerID:ownerID,attachmentID:attachmentID,generation:generation)
        }
    }
    private func prepareNativePages(_ source:any BrowserPageSource,ownerID:UUID,attachmentID:UUID,generation:UUID) {
        guard matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),source.hasOwner(ownerID),
              matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),nativePageWorkGeneration == generation else { return }
        let ids = visiblePaneIDs, focused = focusedID
        var prepared = false
        for id in ids {
            guard nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
            guard nativeTabCloseRequests[id] == nil, let value = tab(id), !value.url.isEmpty,
                  !EaselRoute.isNative(value.url), let profile = profileID(for:id),ownsNativeTab(id,profileID:profile) else { continue }
            guard let url = URL(string:value.url),BrowserNativeURLPolicy.permits(url) else {
                message = BrowserNativeURLNavigationError.invalidAddress.localizedDescription; continue
            }
            do {
                nativePreparingTabIDs.insert(id)
                defer { nativePreparingTabIDs.remove(id) }
                let binding = try source.preparePage(tabID:id,profileID:profile,ownerID:ownerID)
                guard binding.tabID == id,binding.context.ownerID == ownerID,binding.context.profileID == profile,
                      binding.context.isPrivate == isPrivate,source.isCurrent(binding),nativePageWorkGeneration == generation,
                      matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile),
                      nativeTabCloseRequests[id] == nil,tab(id)?.url == value.url else { return }
                func current() -> Bool {
                    self.nativePageWorkGeneration == generation &&
                    self.matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) &&
                    self.ownsNativeTab(id,profileID:profile) && self.nativeTabCloseRequests[id] == nil && self.tab(id)?.url == value.url
                }
                let loaded = source.loadPageURL(binding,url:url,userInitiated:false,onlyIfInitial:true,validating:current)
                guard current(),source.isCurrent(binding),current() else { return }
                if !loaded { message = "Couldn’t open this address." }
                if id == focused {
                    let selected = source.selectPage(binding)
                    guard nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
                          ownsNativeTab(id,profileID:profile),nativeTabCloseRequests[id] == nil else { return }
                    if !selected { message = "Couldn’t select this tab." }
                }
                prepared = true
            } catch {
                if nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID),
                   ownsNativeTab(id,profileID:profile) { message = "Couldn’t open this tab." }
            }
        }
        if prepared,nativePageWorkGeneration == generation,matchesNativeNavigationSource(source,ownerID:ownerID,attachmentID:attachmentID) { revision += 1 }
    }
    func closeNativeTab(_ id:UUID,removingFromSidebar:Bool = false,afterClosing:(() -> Void)? = nil) {
        guard nativeTabCloseRequests[id] == nil else { return }
        guard let source = pageSource,let ownerID = pageSourceOwnerID,let attachmentID = pageSourceAttachmentID,
              let profile = profileID(for:id),quickPage(id) == nil,
              matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar),
              source.hasOwner(ownerID),matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
              ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else { message = "Couldn’t close this tab."; return }
        let requestID = UUID(); nativeTabCloseRequests[id] = requestID
        if nativePreparingTabIDs.contains(id) {
            // A missing source binding during its factory call does not mean
            // the tab is sleeping. Let creation return before requesting close.
            EngineNativeEvents.scheduleAfterDelivery { [weak self,weak source] in
                guard let self,let source else { return }
                self.performNativeRetirement(id,profile:profile,source:source,ownerID:ownerID,
                    attachmentID:attachmentID,requestID:requestID,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
            }
        } else {
            performNativeRetirement(id,profile:profile,source:source,ownerID:ownerID,
                attachmentID:attachmentID,requestID:requestID,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
        }
    }
    private func performNativeRetirement(_ id:UUID,profile:UUID,source:any BrowserPageSource,ownerID:UUID,
                                          attachmentID:UUID,requestID:UUID,removingFromSidebar:Bool,afterClosing:(() -> Void)?) {
        guard nativeTabCloseRequests[id] == requestID else { return }
        guard matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else {
            nativeTabCloseRequests.removeValue(forKey:id); scheduleNativePages(); return
        }
        let accepted = source.retirePage(tabID:id,profileID:profile,ownerID:ownerID) { [weak self,weak source] result in
            guard let self,let source,self.nativeTabCloseRequests[id] == requestID else { return }
            self.nativeTabCloseRequests.removeValue(forKey:id)
            guard self.matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
                  self.ownsNativeTab(id,profileID:profile,removingFromSidebar:removingFromSidebar) else { return }
            switch result {
            case .closed: self.commitClosedTab(id,removingFromSidebar:removingFromSidebar,afterClosing:afterClosing)
            case .cancelled: self.scheduleNativePages()
            case .unavailable: self.message = "Couldn’t close this tab."; self.scheduleNativePages()
            }
        }
        if !accepted,nativeTabCloseRequests[id] == requestID {
            nativeTabCloseRequests.removeValue(forKey:id)
            if matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) { message = "Couldn’t close this tab." }
        }
    }
}
