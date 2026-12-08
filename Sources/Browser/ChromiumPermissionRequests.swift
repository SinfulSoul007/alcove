#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// All permission callbacks are consumed here exactly once. Other required
/// engine services remain supplied by the application's existing service factory.
@MainActor final class ChromiumPermissionRequests {
    typealias Locator = @MainActor () -> EnginePermissionTarget<NSWindow>?
    private weak var runtime: ChromiumApplicationRuntime?
    /// Cache-only scope capture on native delivery; locator runs afterward.
    private let locate: @MainActor (ArdiaCoreTab) -> Locator?
    private lazy var requests = EnginePermissionRequests<NSWindow>(
        isReady:{ [weak self] in self?.runtime?.application.engineIsReady == true },
        isAlive:{ [weak self] in self?.runtime?.application.engineIsAlive == true },
        schedule:EngineNativeEvents.scheduleAfterDelivery,
        present:BrowserPermissionPrompt.live.present,
        resolve:{ id,choice,remember in
            let result: String
            switch choice { case .allow: result = "accept"; case .block: result = "deny"; case .dismiss: result = "dismiss" }
            ArdiaCoreEngine.resolvePermission(id,result:result,remember:remember)
        })
    init(runtime:ChromiumApplicationRuntime,locate:@escaping @MainActor (ArdiaCoreTab) -> Locator?) {
        self.runtime = runtime; self.locate = locate
    }
    func receive(_ payload:[String:Any],tab:ArdiaCoreTab) {
        let locator = locate(tab)
        requests.receive(payload,locate:locator ?? { nil })
    }
    func dismiss(_ id:String) { requests.dismiss(id) }
    func stop() { requests.stop() }
}
#endif
