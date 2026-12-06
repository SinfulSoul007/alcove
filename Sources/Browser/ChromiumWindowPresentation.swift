#if canImport(ArdiaCore)
import AppKit
import ArdiaCore

/// Actual window UI integration. The application UI bridge owns this object;
/// creating it does not activate the unfinished native application entry.
@MainActor final class ChromiumWindowPresentation {
    let runtime: ChromiumWindowRuntime
    let host: BrowserNativeWindowHost
    init(runtime:ChromiumWindowRuntime,store:BrowserStore,updates:UpdateController) throws {
        guard store.pageEngine == .chromium else { throw BrowserNativeRootError.wrongEngine }
        guard store.isPrivate == runtime.session.isPrivate else { throw BrowserNativeRootError.wrongOwner }
        guard runtime.session.phase == .open, runtime.session.surface.isAvailable, store.acceptsNewRuntimeWork,
              let container = runtime.hostView, container.window === runtime.window else { throw BrowserNativeRootError.unavailable }
        let host = try BrowserNativeWindowHost(window:runtime.window,container:container,
                                              ownerID:runtime.session.pageBackendOwnerID,store:store,updates:updates)
        guard runtime.session.phase == .open, runtime.session.surface.isAvailable, host.isMounted else {
            host.unmount(); throw BrowserNativeRootError.unavailable
        }
        self.runtime = runtime; self.host = host
        let minimum = NSSize(width:800,height:540)
        runtime.window.minSize = NSSize(width:max(minimum.width,runtime.window.minSize.width),height:max(minimum.height,runtime.window.minSize.height))
    }
    func unmount() { host.unmount() }
}
#endif
