#if canImport(ArdiaCore)
import BrowserCore
import ArdiaCore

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
#endif
