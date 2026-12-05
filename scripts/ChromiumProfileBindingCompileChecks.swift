#if canImport(ArdiaCore)
import AppKit
import BrowserCore
import ArdiaCore
import ArdiaEngineServices

/// Compile-only composition proof. This function is never executed on the host.
@MainActor func checkChromiumProfileBindingComposition(runtime: ChromiumApplicationRuntime) {
    let adapter = ChromiumProfileBindingsRuntime(runtime: runtime)
    let _: any BrowserProfileBindingRuntime = adapter
    _ = BrowserProfileBindings(runtime: adapter)
}
/// Compiles the real SDK selectors and its typed consumer handoff together.
@MainActor func checkChromiumTabAdoptionComposition(surface:ChromiumWindowSurface,source:ChromiumStoredPages,
                                                    page:ArdiaCoreTab,binding:StoredPageBinding,ownerID:UUID) throws {
    let _: EnginePageAdoption = surface.canAdopt(page)
    let _: EnginePageAdoption = surface.adopt(page)
    let _: BrowserPageLocation = source.pageLocation(tabID:binding.tabID,profileID:binding.context.profileID)
    let _: Bool = source.canTransferPage(binding,to:ownerID)
    let _: StoredPageBinding = try source.transferPage(binding,to:ownerID)
}
/// Actual permission composition, not a shadow SDK. Never run on the host.
@MainActor func checkChromiumPermissionComposition(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows,page:ArdiaCoreTab) {
    let service = ChromiumPermissionRequests(runtime:runtime,locate:windows.permissionLocator)
    service.receive(["id":"p1","origin":"https://site.test/","permissions":["camera"]],tab:page)
    service.dismiss("p1"); service.stop()
}
@MainActor func checkChromiumPermissionCacheFence(source:ChromiumStoredPages,ticket:ChromiumPermissionPageTicket,page:ArdiaCoreTab) -> Bool {
    source.permissionTicketIsCurrent(ticket,page:page)
}
@MainActor func checkChromiumExtensionConsentComposition(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows,profile:ArdiaCoreProfile,page:ArdiaCoreTab?) {
    let service = ChromiumExtensionConsent(runtime:runtime,locate:{profile,page in
        windows.extensionConsentLocator(for:page,profile:profile)
    })
    service.receive(["requestId":"install1","id":String(repeating:"a",count:32),"name":"Example","version":"1","type":"install","permissions":[]],profile:profile,tab:page)
    service.stop()
}
/// Public individual-service ABI and exact page-bound catalog route. Compile only.
@MainActor func checkChromiumExtensionCatalogComposition(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows,page:ArdiaCoreTab) {
    let _:ac_engine_call_t? = nil
    _ = alcove_extension_catalog_function
    let service=ChromiumExtensionCatalog(runtime:runtime,locate:windows.extensionCatalogLocator)
    let cancel=service.load(for:page){_ in};cancel();service.stop()
    let owned=windows.loadExtensionCatalog(for:page){_ in};owned()
}
/// Actual action selectors and native toolbar/window ownership; compile only.
@MainActor func checkChromiumExtensionControlsComposition(runtime:ChromiumApplicationRuntime,windows:ChromiumPrimaryWindows,
                                                         store:BrowserStore,page:ArdiaCoreTab,anchor:NSView) {
    let service=ChromiumExtensionControls(runtime:runtime,windows:windows)
    let provider:any BrowserNativeExtensionControlling=service
    store.nativeExtensionControls=provider
    provider.register(anchor:anchor,store:store)
    provider.open(from:anchor,store:store);provider.cancel(from:anchor)
    _ = service.receivePopup(["extensionId":String(repeating:"a",count:32)],page:page)
    _ = windows.receiveExtensionPopup(["extensionId":String(repeating:"a",count:32)],page:page)
    if let window=anchor.window {service.retire(window:window)}
    if let source=store.pageSource as? ChromiumStoredPages,let tabID=store.focusedID,let ownerID=store.pageSourceOwnerID {
        _ = source.cachedExtensionPage(tabID:tabID,ownerID:ownerID)
    }
    service.registerShortcut(anchor:anchor,store:store)
    _ = service.receiveShortcut(["extensionId":String(repeating:"a",count:32)],page:page)
    _ = windows.receiveExtensionShortcut(["extensionId":String(repeating:"a",count:32)],page:page)
    service.stop()
}
#endif
