#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Uses only the public selectors and the exact page's cached consent locator.
/// Chooser title/option metadata remain owned by Chromium's request controller.
@MainActor final class ChromiumDeviceChoosers {
    private weak var runtime: ChromiumApplicationRuntime?
    private weak var engine: ArdiaCoreEngine?
    private let locate: @MainActor (ArdiaCoreTab) -> ChromiumPermissionRequests.Locator?
    private lazy var requests = EngineDeviceChooserRequests<NSWindow>(
        isReady: { [weak self] in self?.isReady == true },
        isAlive: { [weak self] in self?.isAlive == true },
        schedule: EngineNativeEvents.scheduleAfterDelivery,
        present: BrowserDeviceChooserPrompt.present,
        perform: { [weak self] id, action in
            guard let self, !EngineNativeEvents.isDelivering, self.isAlive else { return }
            switch action {
            case .select(let index): ArdiaCoreEngine.selectDevice(id, index: index)
            case .cancel: ArdiaCoreEngine.cancelDeviceChooser(id)
            case .refresh: ArdiaCoreEngine.refreshDeviceChooser(id)
            case .settings: ArdiaCoreEngine.openDeviceChooserSettings(id)
            }
        })
    init(runtime: ChromiumApplicationRuntime, locate: @escaping @MainActor (ArdiaCoreTab) -> ChromiumPermissionRequests.Locator?) {
        self.runtime = runtime; self.locate = locate
    }
    private var isAlive: Bool {
        !EngineNativeEvents.isDelivering && runtime?.application.engineIsAlive == true && engine != nil && ArdiaCoreEngine.shared === engine
    }
    private var isReady: Bool { isAlive && runtime?.application.engineIsReady == true }
    func receive(_ payload: [String: Any], tab: ArdiaCoreTab, engine: ArdiaCoreEngine) {
        // Callback entry captures object identity and cached scope only. SDK
        // getters, AppKit and request resolution all run after delivery unwinds.
        if let current = self.engine, current !== engine { return }
        self.engine = engine
        let locator = locate(tab)
        requests.receive(payload, source: tab, locate: locator ?? { nil })
    }
    func stop() { requests.stop() }
}
#endif
