import AppKit
import BrowserCore

struct BrowserNativeCastTarget {
    let backend:any BrowserPageBackend,context:PageContext
    let isCurrent:@MainActor()->Bool
}
extension AppDelegate {
    /// A user command captures the selected native page once. The dialog's
    /// callbacks then use permissionLocator rather than later keyboard focus.
    func nativeCastTarget(in candidate:NSWindow?)->BrowserNativeCastTarget? {
        guard !EngineNativeEvents.isDelivering,let window=candidate,
              !nativePDFExports.isBusy(in:window),!easelCapture.isBusy(in:window),
              let store=browserStore(in:window),store.pageEngine == .chromium,
              let tabID=store.focusedID,store.primaryPeekView==nil,store.quickPeekView(tabID)==nil,
              let source=store.pageSource,let attachment=store.pageSourceAttachmentID,let owner=store.pageSourceOwnerID,
              case let .prepared(binding)=source.pageLocation(tabID:tabID,profileID:store.activeProfileID),
              let document=source.documentGeneration(for:binding),
              let mount=NativePageHost.cachedPermissionLease(identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:binding),window:window) else{return nil}
        let selection=store.tabSelectionGeneration,profile=store.activeProfileID,version=source.presentationVersion
        let current:@MainActor()->Bool = {[weak self,weak window,weak store,weak source] in
            guard let self,let window,let store,let source,
                  !EngineNativeEvents.isDelivering,!self.terminalCleanupComplete,
                  self.windows[window] === store,self.activeBrowserWindow === window,
                  window.isVisible,window.attachedSheet==nil,NSApp.keyWindow?.sheetParent==nil,
                  !self.pageOutput.isBusy(in:window),store.acceptsNewRuntimeWork,
                  store.nativeProfileAuthorityValid,!store.awaitingInitialMetadata,!store.profileInUse,
                  !store.commandVisible,!store.onboardingVisible,store.presentedPanel==nil,
                  store.pageEngine == .chromium,store.focusedID==tabID,store.tabSelectionGeneration==selection,
                  store.activeProfileID==profile,store.profileID(for:tabID)==profile,!store.profileUnavailable(profile),
                  store.primaryPeekView==nil,store.quickPeekView(tabID)==nil,
                  store.pageSource === source,store.pageSourceAttachmentID==attachment,store.pageSourceOwnerID==owner,
                  source.presentationVersion==version,source.documentGeneration(for:binding)==document,
                  source.pageLocation(tabID:tabID,profileID:profile) == .prepared(binding),
                  (store.windowGroup?.presentation(tabID:tabID,in:store) ?? .owned) == .owned else{return false}
            return mount.isCurrent()
        }
        guard current(),let backend=store.pageBackend(forTabID:tabID),backend.navigationSnapshot?.context==binding.context,
              backend.canShowCastDialog,let view=backend.nativeView,view.window === window,
              NativePageHost.isPresentedForPermission(view,identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:binding),window:window),
              current() else{return nil}
        return BrowserNativeCastTarget(backend:backend,context:binding.context,isCurrent:current)
    }
    @objc func showCastDialog(){
        guard let window=activeBrowserWindow,let target=nativeCastTarget(in:window) else{return}
        let accepted=target.backend.showCastDialog(expectedContext:target.context,validating:target.isCurrent)
        if !accepted,target.isCurrent(),let store=browserStore(in:window),target.isCurrent() {
            store.message="Casting is not available for this page."
        }
    }
}
