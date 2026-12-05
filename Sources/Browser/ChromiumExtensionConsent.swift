#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Uses the pinned engine's own install/permission-warning transaction. It does
/// not load packages, evaluate extension code or synthesize a trusted component.
@MainActor final class ChromiumExtensionConsent {
    typealias Locator = ChromiumPermissionRequests.Locator
    private weak var runtime:ChromiumApplicationRuntime?
    private let locate:@MainActor (ArdiaCoreProfile,ArdiaCoreTab?) -> Locator?
    private lazy var requests=EngineExtensionConsentRequests<NSWindow>(
        isReady:{ [weak self] in self?.runtime?.application.engineIsReady == true },
        isAlive:{ [weak self] in self?.runtime?.application.engineIsAlive == true },
        schedule:EngineNativeEvents.scheduleAfterDelivery,
        present:BrowserExtensionConsentPrompt.live.present,
        resolve:{ id,accepted in ArdiaCoreEngine.resolveExtensionInstallPrompt(id,accepted:accepted) })
    init(runtime:ChromiumApplicationRuntime,locate:@escaping @MainActor (ArdiaCoreProfile,ArdiaCoreTab?) -> Locator?) {
        self.runtime=runtime;self.locate=locate
    }
    func receive(_ payload:[String:Any],profile:ArdiaCoreProfile,tab:ArdiaCoreTab?) {
        // The factory captures cached scope only. Its locator is evaluated by
        // the shared broker after leaving the actual engine callback stack.
        let locator:Locator?
        if tab == nil,let request=EngineExtensionConsentRequest(dictionary:payload),let runtime {
            // A nil-tab callback has no initiating-origin attestation. Only an
            // explicit outstanding operation may lend its original profile UI.
            locator=runtime.extensionConsentOwners.capture(profile:profile,request:request)
        }else{locator=locate(profile,tab)}
        requests.receive(payload,locate:locator ?? {nil})
    }
    func stop() {requests.stop()}
}
#endif
