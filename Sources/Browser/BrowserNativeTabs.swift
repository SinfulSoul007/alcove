import Foundation
import BrowserCore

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
        guard matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),source.hasOwner(ownerID),
              matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),nativePageWorkGeneration == generation else { return }
        let ids = visiblePaneIDs, focused = focusedID
        var prepared = false
        for id in ids {
            guard nativePageWorkGeneration == generation,matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) else { return }
            guard nativeTabCloseRequests[id] == nil, let value = tab(id), !value.url.isEmpty,
                  !EaselRoute.isNative(value.url), let profile = profileID(for:id),ownsNativeTab(id,profileID:profile) else { continue }
            do {
                nativePreparingTabIDs.insert(id)
                defer { nativePreparingTabIDs.remove(id) }
                let binding = try source.preparePage(tabID:id,profileID:profile,ownerID:ownerID)
                guard binding.tabID == id,binding.context.ownerID == ownerID,binding.context.profileID == profile,
                      binding.context.isPrivate == isPrivate,source.isCurrent(binding),nativePageWorkGeneration == generation,
                      matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),ownsNativeTab(id,profileID:profile),
                      nativeTabCloseRequests[id] == nil else { return }
                if id == focused {
                    let selected = source.selectPage(binding)
                    guard nativePageWorkGeneration == generation,matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
                          ownsNativeTab(id,profileID:profile),nativeTabCloseRequests[id] == nil else { return }
                    if !selected { message = "Couldn’t select this tab." }
                }
                prepared = true
            } catch {
                if nativePageWorkGeneration == generation,matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID),
                   ownsNativeTab(id,profileID:profile) { message = "Couldn’t open this tab." }
            }
        }
        if prepared,nativePageWorkGeneration == generation,matchesNativeSource(source,ownerID:ownerID,attachmentID:attachmentID) { revision += 1 }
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
