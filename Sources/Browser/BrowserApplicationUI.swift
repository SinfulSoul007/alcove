import AppKit
import BrowserCore

/// Application-level UI for an engine-owned NSApplication and run loop.
/// Construction is inert; AppKit and saved stores are reached only after start.
@MainActor final class BrowserApplicationUI: NSObject, NSApplicationDelegate {
    enum Phase { case idle, scheduled, running, failed, stopping, stopped }
    private(set) var phase = Phase.idle
    private(set) var host: AppDelegate?
    private(set) var startupFailure: Error?
    private let role: EngineProcessRole
    private let isReady: @MainActor () -> Bool
    private let makeHost: @MainActor () throws -> AppDelegate
    private let consideringQuit: @MainActor () -> Void
    private let failed: @MainActor (Error) -> Void
    private let openURLs: @MainActor ([URL], AppDelegate) -> Void
    private let openArguments: @MainActor ([String], AppDelegate) -> Void
    private let menusChanged: @MainActor () -> Void
    private var launchArguments: [String]
    private var generation: UInt64 = 0
    private weak var previousDelegate: (any NSApplicationDelegate)?
    private var previousMenu: NSMenu?, previousWindowsMenu: NSMenu?
    private var ownedMenu: NSMenu?, ownedWindowsMenu: NSMenu?
    private var installed = false, drainScheduled = false, pendingReopen = false
    private var pendingURLs: [URL] = []
    private var pendingURLError: String?

    init(role: EngineProcessRole, isReady: @escaping @MainActor () -> Bool,
         makeHost: @escaping @MainActor () throws -> AppDelegate,
         consideringQuit: @escaping @MainActor () -> Void,
         failed: @escaping @MainActor (Error) -> Void,
         openURLs: @escaping @MainActor ([URL], AppDelegate) -> Void,
         launchArguments: [String] = [],
         openArguments: @escaping @MainActor ([String], AppDelegate) -> Void,
         menusChanged: @escaping @MainActor () -> Void = {}) {
        self.role = role; self.isReady = isReady; self.makeHost = makeHost
        self.consideringQuit = consideringQuit; self.failed = failed
        self.openURLs = openURLs; self.launchArguments = launchArguments
        self.openArguments = openArguments; self.menusChanged = menusChanged
        super.init()
    }
    func engineDidStart() {
        guard role == .browser, phase == .idle else { return }
        phase = .scheduled; let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.start(token: token) }
    }
    private func start(token: UInt64) {
        guard phase == .scheduled, generation == token else { return }
        guard isReady() else { phase = .idle; return }
        do {
            guard NSApp != nil else { throw BrowserPrimaryWindowError.unavailable }
            let candidate = try makeHost()
            // A factory can synchronously trigger shutdown. It must never
            // publish a host or menu after that revocation.
            guard phase == .scheduled, generation == token, isReady() else {
                candidate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
                if phase == .scheduled { phase = .idle }
                return
            }
            host = candidate
            previousDelegate = NSApp.delegate; previousMenu = NSApp.mainMenu; previousWindowsMenu = NSApp.windowsMenu
            installed = true; NSApp.delegate = self
            candidate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            ownedMenu = NSApp.mainMenu; ownedWindowsMenu = NSApp.windowsMenu
            guard phase == .scheduled, generation == token else { return }
            guard isReady(), candidate.windows.keys.contains(where: candidate.canPresentPrimaryWindow) else {
                throw candidate.lastPrimaryWindowError ?? BrowserPrimaryWindowError.unavailable
            }
            phase = .running; menusChanged()
            drain()
        } catch {
            guard phase == .scheduled, generation == token else { return }
            startupFailure = error; phase = .failed
            // A partially registered physical window retains its host until
            // actual shutdown/run return, even if presentation failed.
            failed(error)
        }
    }
    func engineQuitCancelled() {
        guard role == .browser, phase != .stopping, phase != .stopped, phase != .failed else { return }
        // Revoke a positive output reply before its already queued Task runs.
        host?.invalidateNativeTerminationReply()
        let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.generation == token, self.phase != .stopping, self.phase != .stopped else { return }
            self.host?.nativeTerminationCancelled()
            if self.phase == .idle { self.engineDidStart() }
            else { self.drain() }
        }
    }
    func engineWillShutDown() {
        guard phase != .stopping, phase != .stopped else { return }
        revoke()
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.cleanup() }
    }
    func engineRunReturned() {
        guard phase != .stopped else { return }
        if phase != .stopping { revoke() }
        // The native loop may no longer pump another scheduled block.
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.cleanup() }
        } else { cleanup() }
    }
    private func revoke() {
        phase = .stopping; generation &+= 1; drainScheduled = false
        host?.invalidateNativeTerminationReply()
        pendingURLs.removeAll(); launchArguments.removeAll(); pendingReopen = false; pendingURLError = nil
    }
    private func cleanup() {
        guard phase == .stopping else { return }
        host?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        if installed, let application = NSApp {
            if application.delegate === self { application.delegate = previousDelegate }
            if application.mainMenu === ownedMenu { application.mainMenu = previousMenu }
            if application.windowsMenu === ownedWindowsMenu { application.windowsMenu = previousWindowsMenu }
        }
        installed = false; host = nil
        ownedMenu = nil; ownedWindowsMenu = nil; previousMenu = nil; previousWindowsMenu = nil; previousDelegate = nil
        phase = .stopped
    }
    private var acceptsEvents: Bool { role == .browser && phase != .failed && phase != .stopping && phase != .stopped }
    private func scheduleDrain() {
        guard acceptsEvents, !drainScheduled else { return }
        drainScheduled = true; let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.generation == token else { return }
            self.drainScheduled = false; self.drain()
        }
    }
    private func drain() {
        guard phase == .running, isReady(), let host else { return }
        if let message = pendingURLError { pendingURLError = nil; host.normalOwner?.store.message = message }
        if !launchArguments.isEmpty {
            let arguments = launchArguments; launchArguments.removeAll(); openArguments(arguments, host)
        }
        guard phase == .running, isReady() else { return }
        if pendingReopen {
            pendingReopen = false
            _ = host.applicationShouldHandleReopen(NSApp, hasVisibleWindows: host.windows.keys.contains { $0.isVisible })
        }
        guard phase == .running, isReady(), !pendingURLs.isEmpty else { return }
        let urls = pendingURLs; pendingURLs.removeAll(); openURLs(urls, host)
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard acceptsEvents, !urls.isEmpty else { return }
        let sizes = urls.map { $0.absoluteString.utf8.count }
        guard urls.count <= 64 - pendingURLs.count, sizes.allSatisfy({ $0 <= 16384 }),
              sizes.reduce(0, +) + pendingURLs.reduce(0, { $0 + $1.absoluteString.utf8.count }) <= 1048576 else {
            pendingURLError = "Too many links are waiting, or a link is too long. Open fewer links and try again."
            scheduleDrain(); return
        }
        pendingURLs.append(contentsOf: urls); scheduleDrain()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard acceptsEvents else { return false }
        pendingReopen = true; scheduleDrain(); return true
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Native did-finish-launching may precede the engine-ready callback.
        // Only engineDidStart owns host construction.
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard role == .browser, phase != .stopped, phase != .stopping else { return .terminateNow }
        return EngineNativeEvents.perform {
            consideringQuit()
            return host?.applicationShouldTerminate(sender) ?? .terminateNow
        }
    }
    func applicationWillTerminate(_ notification: Notification) { engineWillShutDown() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) {
        let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.generation == token, self.phase == .running, self.isReady() else { return }
            self.host?.applicationDidBecomeActive(notification)
        }
    }
    func applicationDidResignActive(_ notification: Notification) {
        let token = generation
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self, self.generation == token, self.phase == .running else { return }
            self.host?.applicationDidResignActive(notification)
        }
    }
    func isReservedKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        return isReservedKey(key: event.characters ?? "", unshiftedKey: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags)
    }
    func isReservedKey(key: String, unshiftedKey: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard phase == .running, let host, let menu = ownedMenu, NSApp?.mainMenu === menu else { return false }
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .control, .option]
        let flags = modifiers.intersection(relevant)
        let keys = [key.lowercased(), unshiftedKey.lowercased()]
        func contains(_ menu: NSMenu) -> Bool {
            for item in menu.items {
                if let submenu = item.submenu, contains(submenu) { return true }
                guard item.target === host, item.action != nil, !item.keyEquivalent.isEmpty else { continue }
                if item.keyEquivalentModifierMask.intersection(relevant) == flags,
                   keys.contains(item.keyEquivalent.lowercased()) { return true }
            }
            return false
        }
        return contains(menu)
    }
}
