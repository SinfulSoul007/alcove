#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

enum ChromiumPreviewEngineStorage {
    case retainedArdiaPreview
    case alcoveDerivedV1
}

enum ChromiumApplicationError: Error { case alreadyEntered, applicationAlreadyInitialized, missingEngine, unavailable }

@MainActor protocol ChromiumApplicationRunLoopObserving: AnyObject {
    func engineRunReturned()
}

/// Calls the actual engine run loop. The required UI bridge must defer AppKit
/// initialization until the real engine start callback. Helpers never build it.
@MainActor final class ChromiumApplicationRuntime: NSObject, @preconcurrency ArdiaCoreEngineDelegate {
    typealias Application = EngineApplication<ChromiumProfileProvider,ChromiumWindowSurface>
    typealias EventsFactory = @MainActor (ChromiumApplicationRuntime) throws -> any ArdiaCoreEngineDelegate
    let launch: EngineLaunchPlan
    let application: Application
    let extensionConsentOwners=EngineExtensionProfileConsentOwners<ArdiaCoreProfile,NSWindow>()
    private let makeEvents: EventsFactory
    private let engineStorage: ChromiumPreviewEngineStorage
    private var events: (any ArdiaCoreEngineDelegate)?
    private weak var engine: ArdiaCoreEngine?
    private var inRunLoop = false
    private var shutdownForwarded = false
    private static var entered = false
    private(set) var startupFailure: Error?
    private(set) var lastExitCode: Int32?

    init(arguments: [String], dataRoot: URL, engineStorage: ChromiumPreviewEngineStorage = .retainedArdiaPreview,
         makeEvents: @escaping EventsFactory) throws {
        launch = try EngineLaunchPlan(arguments: arguments, dataRoot: dataRoot)
        application = try Application(root: launch.dataRoot)
        self.engineStorage = engineStorage; self.makeEvents = makeEvents
        super.init()
    }
    func run() throws -> Int32 {
        guard !Self.entered, !inRunLoop, application.phase == .idle else { throw ChromiumApplicationError.alreadyEntered }
        guard NSApp == nil else { throw ChromiumApplicationError.applicationAlreadyInitialized }
        let directoryLease: EngineDerivedProfileLease?
        switch engineStorage {
        case .retainedArdiaPreview:
            directoryLease = nil
        case .alcoveDerivedV1:
            directoryLease = try EngineDerivedStartupGate.prepare(launch: launch,
                verifyIdentity: { try ChromiumDerivedEngineIdentity.read() },
                claimDirectory: { try EngineDerivedProfileDirectory.claim($0, identity: $1) })
        }
        // The opt-in gate completes before ownership, primary UI, or Chromium
        // startup. Keep its descriptor lock for the full native run.
        defer { withExtendedLifetime(directoryLease) {} }
        try application.begin(role: launch.role)
        defer {
            inRunLoop = false; application.runReturned()
            (events as? any ChromiumApplicationRunLoopObserving)?.engineRunReturned()
            engine = nil; events = nil
        }
        if launch.role == .browser {
            if engineStorage == .retainedArdiaPreview { try EngineDataDirectory.prepare(launch.dataRoot) }
            events = try makeEvents(self)
            guard NSApp == nil else { throw ChromiumApplicationError.applicationAlreadyInitialized }
        }
        try directoryLease?.verifyCurrentPath()
        Self.entered = true; inRunLoop = true
        let result = launch.withCStringArguments { count, arguments in
            // Both pointer representations have the C pointer ABI. The first
            // argc entries are nonnull; the following entry is C's nil sentinel.
            arguments.withMemoryRebound(to: UnsafePointer<CChar>.self, capacity: Int(count) + 1) {
                ArdiaCoreEngine.run(withArgc: count, argv: $0, delegate: self)
            }
        }
        lastExitCode = result
        if let startupFailure { throw startupFailure }
        return result
    }
    func createStartupWindow(isPrivate: Bool, contentRect: NSRect) throws -> ChromiumWindowRuntime {
        guard inRunLoop, application.engineIsReady, let engine, ArdiaCoreEngine.shared === engine else { throw ChromiumApplicationError.unavailable }
        let session = try application.createStartupWindow(isPrivate:isPrivate) {
            try ChromiumWindowSurface(engine:engine,authority:self.application,contentRect:contentRect)
        }
        return ChromiumWindowRuntime(session)
    }
    func createWindow(binding: EngineWindowBinding, contentRect: NSRect) async throws -> ChromiumWindowRuntime {
        guard inRunLoop, application.engineIsReady, let engine else { throw ChromiumApplicationError.unavailable }
        let session = try await application.createWindow(binding: binding) {
            try ChromiumWindowSurface(engine: engine, authority: self.application, contentRect: contentRect)
        }
        return ChromiumWindowRuntime(session)
    }
    func makeStoredPages(isPrivate: Bool) -> ChromiumStoredPages {
        ChromiumStoredPages(application: application, isPrivate: isPrivate)
    }
    /// The delegate must return an empty host synchronously. No Browser,
    /// profile preparation, tab or model is created on this callback path.
    func createNativeBrowserSurface(contentRect: NSRect) throws -> ChromiumWindowSurface {
        guard inRunLoop, application.engineIsReady, let engine,
              ArdiaCoreEngine.shared === engine else { throw ChromiumApplicationError.unavailable }
        return try ChromiumWindowSurface(engine: engine, authority: application, contentRect: contentRect)
    }
    func adoptNativeBrowserSurface(_ surface: ChromiumWindowSurface, binding: EngineWindowBinding,
                                   profile: ArdiaCoreProfile,
                                   onCreated: @escaping @MainActor (ChromiumWindowRuntime) -> Void) throws -> ChromiumWindowRuntime {
        guard !EngineNativeEvents.isDelivering, inRunLoop, application.engineIsReady,
              let engine, ArdiaCoreEngine.shared === engine, surface.isAvailable,
              !surface.isClosed else { throw ChromiumApplicationError.unavailable }
        return ChromiumWindowRuntime(try application.createNativeWindow(binding: binding, profile: profile,
            onCreated: { onCreated(ChromiumWindowRuntime($0)) }) { surface })
    }
    /// The engine will attach its already-created Browser after the native UI
    /// callback returns this window. Ownership/handlers must exist first.
    func createWindowForNativeBrowser(binding: EngineWindowBinding, profile: ArdiaCoreProfile,
                                      contentRect: NSRect) throws -> ChromiumWindowRuntime {
        guard inRunLoop, application.engineIsReady, let engine,
              ArdiaCoreEngine.shared === engine else { throw ChromiumApplicationError.unavailable }
        let session = try application.createNativeWindow(binding: binding, profile: profile) {
            try ChromiumWindowSurface(engine: engine, authority: self.application, contentRect: contentRect)
        }
        return ChromiumWindowRuntime(session)
    }
    /// UI termination must still pass the normal NSApplication delegate decision.
    @discardableResult func requestQuit() -> Bool {
        guard inRunLoop, engine != nil, NSApp != nil, application.requestQuit() else { return false }
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.terminateIfRequested() }
        } else { terminateIfRequested() }
        return true
    }
    func hostConsideringTermination() { _ = application.requestQuit() }
    func reportUIStartupFailure(_ error: Error) {
        guard inRunLoop, launch.role == .browser, startupFailure == nil,
              application.phase == .starting || application.engineIsAlive else { return }
        failStartup(error)
    }
    private func terminateIfRequested() {
        guard inRunLoop, application.phase == .quitRequested else { return }
        NSApp?.terminate(nil)
    }
    private func forward<T>(engine incoming: ArdiaCoreEngine? = nil, fallback: T, _ body: (any ArdiaCoreEngineDelegate) -> T) -> T {
        guard inRunLoop, launch.role == .browser, application.phase == .starting || application.engineIsAlive,
              let current = ArdiaCoreEngine.shared, let events else { return fallback }
        if let incoming, incoming !== current { return fallback }
        if let engine, engine !== current { return fallback }
        return EngineNativeEvents.perform { body(events) }
    }
    func engineDidStart() {
        guard inRunLoop, launch.role == .browser, application.phase == .starting else { return }
        EngineNativeEvents.perform {
            guard let current = ArdiaCoreEngine.shared else { failStartup(ChromiumApplicationError.missingEngine); return }
            engine = current
            do {
                if try application.engineDidStart(makePool: { authority in
                    try ChromiumProfileProvider.makePool(engine: current, authority: authority, root: self.application.root)
                }) { events?.engineDidStart() }
            } catch { failStartup(error) }
        }
    }
    private func failStartup(_ error: Error) {
        startupFailure = error; _ = application.engineWillShutDown()
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.inRunLoop else { return }
            if let engine = self.engine, ArdiaCoreEngine.shared === engine { engine.quit() }
            else { NSApp?.terminate(nil) }
        }
    }
    func engineWillShutDown() {
        guard inRunLoop, launch.role == .browser, !shutdownForwarded else { return }
        EngineNativeEvents.perform {
            shutdownForwarded = true; _ = application.engineWillShutDown(); events?.engineWillShutDown()
        }
    }
    func engineQuitCancelled() {
        guard inRunLoop, launch.role == .browser, !shutdownForwarded else { return }
        EngineNativeEvents.perform {
            if application.quitCancelled() || application.phase == .starting { events?.engineQuitCancelled() }
        }
    }
    func engineWindowForNewBrowser(of profile: ArdiaCoreProfile, type: String) -> ArdiaCoreWindow? {
        forward(fallback: Optional<ArdiaCoreWindow>.none) { $0.engineWindowForNewBrowser(of: profile, type: type) }
    }
    func engine(_ engine: ArdiaCoreEngine, permissionRequest request: [String:Any], tab: ArdiaCoreTab) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, permissionRequest: request, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, permissionRequestDismissed requestId: String) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, permissionRequestDismissed: requestId) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionSidePanel panel: [String:Any], tab: ArdiaCoreTab) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, extensionSidePanel: panel, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionActionPopup popup: [String:Any], tab: ArdiaCoreTab) -> Bool {
        forward(engine: engine, fallback: false) { $0.engine(engine, extensionActionPopup: popup, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionActionShortcut shortcut: [String:Any], tab: ArdiaCoreTab) -> Bool {
        forward(engine: engine, fallback: false) { $0.engine(engine, extensionActionShortcut: shortcut, tab: tab) }
    }
    func engineIsReservedKeyEvent(_ event: NSEvent) -> Bool {
        forward(fallback: false) { $0.engineIsReservedKeyEvent(event) }
    }
    func engineIsReservedKey(_ key: String, unshiftedKey: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        forward(fallback: false) { $0.engineIsReservedKey(key, unshiftedKey: unshiftedKey, modifiers: modifiers) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionInstallPrompt prompt: [String:Any], profile: ArdiaCoreProfile, tab: ArdiaCoreTab?) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, extensionInstallPrompt: prompt, profile: profile, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, extensionInstallFailed message: String, tab: ArdiaCoreTab?) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, extensionInstallFailed: message, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, deviceChooser chooser: [String:Any], tab: ArdiaCoreTab) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, deviceChooser: chooser, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, castDialog dialog: [String:Any], tab: ArdiaCoreTab) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, castDialog: dialog, tab: tab) }
    }
    func engine(_ engine: ArdiaCoreEngine, castRoutes routes: [[String:String]], profile: ArdiaCoreProfile) {
        forward(engine: engine, fallback: ()) { $0.engine(engine, castRoutes: routes, profile: profile) }
    }
}
#endif
