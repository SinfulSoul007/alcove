#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// The callback only captures an exact cached page/mount locator. All SDK calls
/// and window presentation run later, through the production native-event gate.
@MainActor final class ChromiumCastDialogs {
    typealias Locator=ChromiumPermissionRequests.Locator
    private weak var runtime:ChromiumApplicationRuntime?
    private let locate:@MainActor(ArdiaCoreTab)->Locator?
    private lazy var requests=EngineCastDialogRequests<NSWindow>(
        isReady:{[weak self] in self?.runtime?.application.engineIsReady==true},
        isAlive:{[weak self] in self?.runtime?.application.engineIsAlive==true},
        schedule:EngineNativeEvents.scheduleAfterDelivery,present:BrowserCastDialog.present,
        start:{ArdiaCoreEngine.startCasting($0,sink:$1,mode:$2)},
        stopRoute:{ArdiaCoreEngine.stopCasting($0,route:$1)},
        close:{ArdiaCoreEngine.closeCastDialog($0)})
    init(runtime:ChromiumApplicationRuntime,locate:@escaping @MainActor(ArdiaCoreTab)->Locator?) {
        self.runtime=runtime;self.locate=locate
    }
    func receive(_ payload:[String:Any],tab:ArdiaCoreTab) {
        let locator=locate(tab)
        requests.receive(payload,owner:ObjectIdentifier(tab),locate:locator ?? {nil})
    }
    func stop(){requests.stop()}
}
#endif
