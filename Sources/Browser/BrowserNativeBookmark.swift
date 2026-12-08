import AppKit
import BrowserCore

extension AppDelegate {
    /// Capture committed metadata from the original bound page, then perform
    /// only the existing metadata transaction after the final model fence.
    func nativeBookmarkAction(in candidate: NSWindow?) -> (@MainActor () -> Void)? {
        guard !EngineNativeEvents.isDelivering, let window = candidate,
              let store = browserStore(in: window), store.pageEngine == .chromium, !store.isPrivate,
              let tabID = store.focusedID, let source = store.pageSource,
              let attachment = store.pageSourceAttachmentID,
              let owner = store.pageSourceOwnerID else { return nil }
        let profile = store.activeProfileID, space = store.space.id
        let selection = store.tabSelectionGeneration, version = source.presentationVersion
        let writer = store.metadataWriter
        guard case .prepared(let binding) = source.pageLocation(tabID: tabID, profileID: profile),
              binding.tabID == tabID, binding.context.ownerID == owner,
              binding.context.profileID == profile, !binding.context.isPrivate else { return nil }
        let current: @MainActor () -> Bool = { [weak self, weak window, weak store, weak source, weak writer] in
            guard let self, let window, let store, let source, let writer,
                  !EngineNativeEvents.isDelivering, !self.terminalCleanupComplete,
                  self.windows[window] === store, self.activeBrowserWindow === window,
                  window.isVisible, window.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
                  store.acceptsNewRuntimeWork, store.nativeProfileAuthorityValid,
                  !store.isPrivate, store.savingEnabled, !store.awaitingInitialMetadata, !store.profileInUse,
                  !store.profileDataOperationInProgress, !store.profileUnavailable(profile),
                  !store.commandVisible, !store.onboardingVisible, store.presentedPanel == nil,
                  store.metadataWriter === writer, writer.acceptsNewRuntimeWork,
                  writer.savingEnabled, !writer.awaitingInitialMetadata, !writer.profileInUse, writer.vault != nil,
                  store.focusedID == tabID, store.tabSelectionGeneration == selection,
                  store.activeProfileID == profile, store.profileID(for: tabID) == profile, store.space.id == space,
                  store.pageSource === source, store.pageSourceAttachmentID == attachment,
                  store.pageSourceOwnerID == owner, source.presentationVersion == version,
                  source.pageLocation(tabID: tabID, profileID: profile) == .prepared(binding),
                  (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned else { return false }
            return true
        }
        guard current(), source.engine == .chromium, !source.isPrivate, source.hasOwner(owner),
              let page = source.resolve(tabID: tabID, profileID: profile, ownerID: owner),
              page.binding == binding, page.backend.engine == .chromium,
              page.backend.navigationSnapshot?.context == binding.context, source.isCurrent(binding),
              let view = page.backend.nativeView, view.window === window,
              let address = page.metadata.committedURL, let url = URL(string: address),
              QuickBrowseRouting.host(for: url) != nil, current() else { return nil }
        let title = page.metadata.title
        return { [weak store, weak view, weak window] in
            guard let store, let view, let window, current(), view.window === window else { return }
            do {
                try store.saveSidebarBookmark(title: title, url: address, profileID: profile,
                                              spaceID: space, existingTabID: tabID)
            } catch { store.message = error.localizedDescription }
        }
    }
}
