#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Composes application UI with real engine services. The service factory is
/// required and must stay inert until engineDidStart; no permission/popup stubs
/// or unqualified URL/profile routing are supplied by this integration layer.
@MainActor final class ChromiumApplicationUIEvents: NSObject, @preconcurrency ArdiaCoreEngineDelegate, ChromiumApplicationRunLoopObserving {
    let ui: BrowserApplicationUI
    private let casts: ChromiumCastDialogs
    private let permissions: ChromiumPermissionRequests
    private let deviceChoosers: ChromiumDeviceChoosers
    private let extensionConsent: ChromiumExtensionConsent
    private let services: any ArdiaCoreEngineDelegate
    init(runtime: ChromiumApplicationRuntime,
         makeServices: @MainActor (BrowserApplicationUI) throws -> any ArdiaCoreEngineDelegate,
         openURLs: @escaping @MainActor ([URL], AppDelegate) -> Void,
         openArguments: @escaping @MainActor ([String], AppDelegate) -> Void,
         makeStore: (@MainActor (Bool, BrowserPageEngine) -> BrowserStore)? = nil) throws {
        let ui = BrowserApplicationUI(role: runtime.launch.role,
            isReady: { [weak runtime] in runtime?.application.engineIsReady == true },
            makeHost: { [weak runtime] in
                guard let runtime, runtime.application.engineIsReady else { throw ChromiumApplicationError.unavailable }
                return AppDelegate(primaryWindows: ChromiumPrimaryWindows(runtime: runtime), makeStore: makeStore)
            }, consideringQuit: { [weak runtime] in runtime?.hostConsideringTermination() },
            failed: { [weak runtime] error in runtime?.reportUIStartupFailure(error) },
            openURLs: openURLs, launchArguments: runtime.launch.deferredArguments,
            openArguments: openArguments, menusChanged: { [weak runtime] in
                guard runtime?.application.engineIsAlive == true else { return }
                ArdiaCoreEngine.reservedShortcutsChanged()
            })
        self.ui = ui
        permissions = ChromiumPermissionRequests(runtime:runtime,locate:{ [weak ui] page in
            (ui?.host?.primaryWindows as? ChromiumPrimaryWindows)?.permissionLocator(for:page)
        })
        deviceChoosers = ChromiumDeviceChoosers(runtime:runtime,locate:{ [weak ui] page in
            (ui?.host?.primaryWindows as? ChromiumPrimaryWindows)?.permissionLocator(for:page)
        })
        casts = ChromiumCastDialogs(runtime:runtime,locate:{ [weak ui] page in
            (ui?.host?.primaryWindows as? ChromiumPrimaryWindows)?.permissionLocator(for:page)
        })
        extensionConsent = ChromiumExtensionConsent(runtime:runtime,locate:{ [weak ui] profile,page in
            (ui?.host?.primaryWindows as? ChromiumPrimaryWindows)?.extensionConsentLocator(for:page,profile:profile)
        })
        services = try makeServices(ui)
        super.init()
    }
    func engineDidStart() { ui.engineDidStart(); services.engineDidStart() }
    func engineWillShutDown() { deviceChoosers.stop(); casts.stop(); permissions.stop(); extensionConsent.stop(); ui.engineWillShutDown(); services.engineWillShutDown() }
    func engineQuitCancelled() { ui.engineQuitCancelled(); services.engineQuitCancelled() }
    func engineRunReturned() {
        deviceChoosers.stop(); casts.stop(); permissions.stop(); extensionConsent.stop(); ui.engineRunReturned()
        (services as? any ChromiumApplicationRunLoopObserving)?.engineRunReturned()
    }
    func engineWindowForNewBrowser(of profile: ArdiaCoreProfile, type: String) -> ArdiaCoreWindow? {
        services.engineWindowForNewBrowser(of: profile, type: type)
    }
    func engine(_ engine: ArdiaCoreEngine, permissionRequest request: [String:Any], tab: ArdiaCoreTab) {
        permissions.receive(request,tab:tab)
    }
    func engine(_ engine: ArdiaCoreEngine, permissionRequestDismissed requestId: String) {
        permissions.dismiss(requestId)
    }
    func engine(_ engine: ArdiaCoreEngine, extensionSidePanel panel: [String:Any], tab: ArdiaCoreTab) {
        if (ui.host?.primaryWindows as? ChromiumPrimaryWindows)?.receiveExtensionSidePanel(panel,page:tab)==true{return}
        services.engine(engine, extensionSidePanel: panel, tab: tab)
    }
    func engine(_ engine: ArdiaCoreEngine, extensionActionPopup popup: [String:Any], tab: ArdiaCoreTab) -> Bool {
        if (ui.host?.primaryWindows as? ChromiumPrimaryWindows)?.receiveExtensionPopup(popup,page:tab)==true{return true}
        return services.engine(engine, extensionActionPopup: popup, tab: tab)
    }
    func engine(_ engine: ArdiaCoreEngine, extensionActionShortcut shortcut: [String:Any], tab: ArdiaCoreTab) -> Bool {
        if (ui.host?.primaryWindows as? ChromiumPrimaryWindows)?.receiveExtensionShortcut(shortcut,page:tab)==true{return true}
        return services.engine(engine, extensionActionShortcut: shortcut, tab: tab)
    }
    func engineIsReservedKeyEvent(_ event: NSEvent) -> Bool {
        ui.isReservedKeyEvent(event) || services.engineIsReservedKeyEvent(event)
    }
    func engineIsReservedKey(_ key: String, unshiftedKey: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        ui.isReservedKey(key: key, unshiftedKey: unshiftedKey, modifiers: modifiers) || services.engineIsReservedKey(key, unshiftedKey: unshiftedKey, modifiers: modifiers)
    }
    func engine(_ engine: ArdiaCoreEngine, extensionInstallPrompt prompt: [String:Any], profile: ArdiaCoreProfile, tab: ArdiaCoreTab?) {
        extensionConsent.receive(prompt,profile:profile,tab:tab)
    }
    func engine(_ engine: ArdiaCoreEngine, extensionInstallFailed message: String, tab: ArdiaCoreTab?) {
        services.engine(engine, extensionInstallFailed: message, tab: tab)
    }
    func engine(_ engine: ArdiaCoreEngine, deviceChooser chooser: [String:Any], tab: ArdiaCoreTab) {
        deviceChoosers.receive(chooser,tab:tab,engine:engine)
    }
    func engine(_ engine: ArdiaCoreEngine, castDialog dialog: [String:Any], tab: ArdiaCoreTab) {
        casts.receive(dialog,tab:tab)
    }
    func engine(_ engine: ArdiaCoreEngine, castRoutes routes: [[String:String]], profile: ArdiaCoreProfile) {
        services.engine(engine, castRoutes: routes, profile: profile)
    }
}
#endif
