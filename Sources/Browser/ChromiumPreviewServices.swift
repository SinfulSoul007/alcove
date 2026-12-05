#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Supplemental preview services. The enclosing UIEvents owns actual permission
/// and install consent, popups, shortcuts, menus and ordinary Alcove windows.
/// Unsupported native dialogs are cancelled using their original SDK IDs.
@MainActor final class ChromiumPreviewServices: NSObject, @preconcurrency ArdiaCoreEngineDelegate, ChromiumApplicationRunLoopObserving {
    private weak var runtime: ChromiumApplicationRuntime?
    private weak var ui: BrowserApplicationUI?
    private var stopped = false
    private var generation: UInt64 = 0
    private var devices: Set<Int32> = [], casts: Set<Int32> = []
    init(runtime: ChromiumApplicationRuntime, ui: BrowserApplicationUI) {
        self.runtime = runtime; self.ui = ui; super.init()
    }
    static func open(_ urls: [URL], in host: AppDelegate) {
        let accepted = urls.filter {
            let scheme = $0.scheme?.lowercased()
            return (scheme == "http" || scheme == "https") && $0.host?.isEmpty == false
        }
        guard !accepted.isEmpty, let application = NSApp else { return }
        host.application(application, open: accepted)
    }
    private func enqueue(engine: ArdiaCoreEngine? = nil, _ body: @escaping @MainActor (ChromiumPreviewServices) -> Void) {
        guard !stopped, runtime?.application.engineIsAlive == true, let current = ArdiaCoreEngine.shared,
              engine == nil || engine === current else { return }
        let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self, weak current] in
            guard let self, !self.stopped, self.generation == token,
                  self.runtime?.application.engineIsAlive == true, let current,
                  ArdiaCoreEngine.shared === current else { return }
            body(self)
        }
    }
    private func report(_ message: String) {
        (ui?.host?.activeStore ?? ui?.host?.normalOwner?.store)?.message = message
    }
    private func stop() {
        guard !stopped else { return }
        stopped = true; generation &+= 1; devices.removeAll(); casts.removeAll()
    }
    func engineDidStart() {}
    func engineWillShutDown() { stop() }
    func engineQuitCancelled() {}
    func engineRunReturned() { stop() }

    func engineWindowForNewBrowser(of profile: ArdiaCoreProfile, type: String) -> ArdiaCoreWindow? {
        enqueue { $0.report("This window uses Chromium’s own window interface in this preview. Alcove’s interface for engine-created windows is still being integrated.") }
        // nil requests the vendor's original window for this exact supplied
        // profile. It is not a denial; do not substitute any profile or path.
        return nil
    }
    func engine(_ engine: ArdiaCoreEngine, deviceChooser chooser: [String: Any], tab: ArdiaCoreTab) {
        do {
            guard let id = try ChromiumPreviewConfiguration.openDialogID(chooser), devices.insert(id).inserted else { return }
            enqueue(engine: engine) { value in
                guard value.devices.remove(id) != nil else { return }
                value.report("Device selection is unavailable in this preview. The request was cancelled.")
                guard !value.stopped, value.runtime?.application.engineIsAlive == true,
                      ArdiaCoreEngine.shared === engine else { return }
                ArdiaCoreEngine.cancelDeviceChooser(id)
            }
        } catch { enqueue(engine: engine) { $0.runtime?.reportUIStartupFailure(error) } }
    }
    func engine(_ engine: ArdiaCoreEngine, castDialog dialog: [String: Any], tab: ArdiaCoreTab) {
        do {
            guard let id = try ChromiumPreviewConfiguration.openDialogID(dialog), casts.insert(id).inserted else { return }
            enqueue(engine: engine) { value in
                guard value.casts.remove(id) != nil else { return }
                value.report("Casting controls are unavailable in this preview. The dialog was closed.")
                guard !value.stopped, value.runtime?.application.engineIsAlive == true,
                      ArdiaCoreEngine.shared === engine else { return }
                ArdiaCoreEngine.closeCastDialog(id)
            }
        } catch { enqueue(engine: engine) { $0.runtime?.reportUIStartupFailure(error) } }
    }
    func engine(_ engine: ArdiaCoreEngine, castRoutes routes: [[String: String]], profile: ArdiaCoreProfile) {
        guard !routes.isEmpty else { return }
        enqueue(engine: engine) { $0.report("Chromium is managing active cast routes. Alcove’s casting controls are unavailable in this preview.") }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionSidePanel panel: [String: Any], tab: ArdiaCoreTab) {
        guard panel["open"] as? Bool == true else { return }
        enqueue(engine: engine) { $0.report("Extension side panels are unavailable in this preview.") }
        // The public SDK has no side-panel cancellation token/API. No host panel
        // is opened here; this callback grants no additional extension authority.
    }
    func engine(_ engine: ArdiaCoreEngine, extensionInstallFailed message: String, tab: ArdiaCoreTab?) {
        enqueue(engine: engine) { $0.report("The native engine could not install this extension.") }
    }

    // UIEvents normally consumes these callbacks. Defensive fallback resolves a
    // real request without granting permission if this component is used alone.
    func engine(_ engine: ArdiaCoreEngine, permissionRequest request: [String: Any], tab: ArdiaCoreTab) {
        guard let id = request["id"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return }
        enqueue(engine: engine) { _ in ArdiaCoreEngine.resolvePermission(id, result: "dismiss", remember: false) }
    }
    func engine(_ engine: ArdiaCoreEngine, permissionRequestDismissed requestId: String) {}
    func engine(_ engine: ArdiaCoreEngine, extensionInstallPrompt prompt: [String: Any], profile: ArdiaCoreProfile, tab: ArdiaCoreTab?) {
        guard let id = prompt["requestId"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return }
        enqueue(engine: engine) { _ in ArdiaCoreEngine.resolveExtensionInstallPrompt(id, accepted: false) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionActionPopup popup: [String: Any], tab: ArdiaCoreTab) -> Bool { false }
    func engine(_ engine: ArdiaCoreEngine, extensionActionShortcut shortcut: [String: Any], tab: ArdiaCoreTab) -> Bool { false }
    func engineIsReservedKeyEvent(_ event: NSEvent) -> Bool { false }
    func engineIsReservedKey(_ key: String, unshiftedKey: String, modifiers: NSEvent.ModifierFlags) -> Bool { false }
}
#endif
