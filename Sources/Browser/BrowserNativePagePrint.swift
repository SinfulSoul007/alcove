import AppKit
import BrowserCore

struct BrowserNativePagePrintTarget {
    let store: BrowserStore
    let backend: any BrowserPageBackend
    let context: PageContext
    let isCurrent: @MainActor () -> Bool
}

extension AppDelegate {
    /// Capture the original physical page once. All native resolution finishes
    /// before the final model/presentation fence supplied to the Print command.
    func nativePrintTarget(in candidate: NSWindow?) -> BrowserNativePagePrintTarget? {
        guard !EngineNativeEvents.isDelivering, let window = candidate,
              !nativePDFExports.isBusy(in: window), !easelCapture.isBusy(in: window),
              let store = browserStore(in: window), store.pageEngine == .chromium,
              let tabID = store.focusedID, let source = store.pageSource,
              let attachment = store.pageSourceAttachmentID,
              let owner = store.pageSourceOwnerID else { return nil }
        let selection = store.tabSelectionGeneration, profile = store.activeProfileID
        let version = source.presentationVersion
        let current: @MainActor () -> Bool = { [weak self, weak window, weak store, weak source] in
            guard let self, let window, let store, let source,
                  !EngineNativeEvents.isDelivering, !self.terminalCleanupComplete,
                  self.windows[window] === store, self.activeBrowserWindow === window,
                  window.isVisible, window.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
                  !self.pageOutput.isBusy(in: window), store.acceptsNewRuntimeWork,
                  store.nativeProfileAuthorityValid, !store.awaitingInitialMetadata, !store.profileInUse,
                  !store.commandVisible, !store.onboardingVisible, store.presentedPanel == nil,
                  store.pageEngine == .chromium, store.focusedID == tabID,
                  store.tabSelectionGeneration == selection, store.activeProfileID == profile,
                  store.profileID(for: tabID) == profile, !store.profileUnavailable(profile),
                  store.pageSource === source, store.pageSourceAttachmentID == attachment,
                  store.pageSourceOwnerID == owner, source.presentationVersion == version,
                  (store.windowGroup?.presentation(tabID: tabID, in: store) ?? .owned) == .owned else { return false }
            return true
        }
        guard current(), let backend = store.pageBackend(forTabID: tabID),
              let context = backend.navigationSnapshot?.context,
              context.ownerID == owner, context.profileID == profile, context.isPrivate == store.isPrivate,
              backend.canPrintPage, let view = backend.nativeView, view.window === window,
              current() else { return nil }
        return BrowserNativePagePrintTarget(store: store, backend: backend, context: context,
            isCurrent: { current() && view.window === window })
    }
}
