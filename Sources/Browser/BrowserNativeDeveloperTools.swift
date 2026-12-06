import AppKit
import BrowserCore

struct BrowserNativeDeveloperToolsTarget {
    let backend:any BrowserPageBackend
    let context:PageContext
    let isCurrent:@MainActor()->Bool
}

extension AppDelegate {
    /// Resolve the initiating selected page once; do not follow later focus.
    func nativeDeveloperToolsTarget(in candidate:NSWindow?)->BrowserNativeDeveloperToolsTarget? {
        guard !EngineNativeEvents.isDelivering,let window=candidate,
              !nativePDFExports.isBusy(in:window),!easelCapture.isBusy(in:window),
              let store=browserStore(in:window),store.pageEngine == .chromium,
              let tabID=store.focusedID,store.primaryPeekView==nil,store.quickPeekView(tabID)==nil,
              let source=store.pageSource,let attachment=store.pageSourceAttachmentID,let owner=store.pageSourceOwnerID,
              case let .prepared(binding)=source.pageLocation(tabID:tabID,profileID:store.activeProfileID) else{return nil}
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
                  source.presentationVersion==version,
                  source.pageLocation(tabID:tabID,profileID:profile) == .prepared(binding),
                  (store.windowGroup?.presentation(tabID:tabID,in:store) ?? .owned) == .owned else{return false}
            return true
        }
        guard current(),let backend=store.pageBackend(forTabID:tabID),
              backend.navigationSnapshot?.context==binding.context,backend.canShowDeveloperTools,
              let view=backend.nativeView,view.window === window,
              NativePageHost.isPresentedForDeveloperTools(view,identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:binding),window:window),
              let mount=NativePageHost.cachedPermissionLease(identity:BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachment,binding:binding),window:window),
              current(),mount.isCurrent() else{return nil}
        return BrowserNativeDeveloperToolsTarget(backend:backend,context:binding.context,isCurrent:{current() && mount.isCurrent()})
    }
    private func performDeveloperTools(_ command:BrowserDeveloperToolsCommand) {
        guard let target=nativeDeveloperToolsTarget(in:activeBrowserWindow) else{return}
        _=target.backend.performDeveloperTools(command,expectedContext:target.context,validating:target.isCurrent)
    }
    @objc func showDeveloperTools(){performDeveloperTools(.show)}
    @objc func showJavaScriptConsole(){performDeveloperTools(.console)}
    @objc func closeDeveloperTools(){performDeveloperTools(.close)}
}
