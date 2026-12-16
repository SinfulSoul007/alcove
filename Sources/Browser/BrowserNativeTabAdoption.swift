import Foundation
import BrowserCore

extension BrowserStore {
    /// Pure model fence after a source query. Physical membership is verified
    /// separately by the source; this does not grant access to a native page.
    func acceptsNativeClaim(tabID: UUID, profileID: UUID, in group: BrowserWindowGroup) -> Bool {
        pageEngine == .chromium && !isPrivate && acceptsNewRuntimeWork && nativeProfileAuthorityValid &&
        !awaitingInitialMetadata && !profileInUse && savingEnabled && windowGroup === group &&
        group.containsPrimary(self) && metadataWriter === group.root && metadataWriter.acceptsNewRuntimeWork &&
        metadataWriter.savingEnabled && !metadataWriter.awaitingInitialMetadata && !metadataWriter.profileInUse &&
        self.profileID(for: tabID) == profileID && tab(tabID) != nil && !profileUnavailable(profileID) &&
        (extensionPopupProfileID == nil || extensionPopupProfileID == profileID) &&
        !nativePreparingTabIDs.contains(tabID) && nativeTabCloseRequests[tabID] == nil &&
        !easelLivePages.values.contains(where: { $0.key.tabID == tabID })
    }
    func resumeNativeInitialClaim() {
        guard nativeInitialClaimTask == nil, let tab = pendingNativeInitialClaim,
              let selection = pendingNativeInitialSelection else { return }
        guard tabSelectionGeneration == selection, selectedID == tab, acceptsNewRuntimeWork else {
            pendingNativeInitialClaim = nil; pendingNativeInitialSelection = nil; return
        }
        guard nativeProfileBindingReady, nativeProfileAuthorityValid, let source = pageSource,
              let attachment = pageSourceAttachmentID, let owner = pageSourceOwnerID else { return }
        nativeInitialClaimTask = Task { @MainActor [weak self,weak source] in
            guard let self, let source else { return }
            defer { self.nativeInitialClaimTask = nil }
            if EngineNativeEvents.isDelivering {
                EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.resumeNativeInitialClaim() }
                return
            }
            guard !Task.isCancelled, self.pendingNativeInitialClaim == tab,
                  self.pendingNativeInitialSelection == selection, self.tabSelectionGeneration == selection,
                  self.selectedID == tab, self.acceptsNewRuntimeWork,
                  self.nativeProfileBindingReady, self.nativeProfileAuthorityValid,
                  self.pageSource === source, self.pageSourceAttachmentID == attachment,
                  self.pageSourceOwnerID == owner, let group = self.windowGroup, group.containsPrimary(self) else {
                if self.pendingNativeInitialClaim == tab && self.pendingNativeInitialSelection == selection {
                    self.pendingNativeInitialClaim = nil; self.pendingNativeInitialSelection = nil
                }
                return
            }
            guard group.claimPresentation(tabID: tab, in: self), self.tabSelectionGeneration == selection else { return }
            self.pendingNativeInitialClaim = nil; self.pendingNativeInitialSelection = nil
            self.select(tab)
        }
    }
}
