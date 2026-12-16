import AppKit
import SwiftUI
import BrowserCore

enum BrowserPrimaryWindowEvent { case becameKey, resignedKey, moved, resized, closed }

@MainActor struct BrowserPrimaryWindowCallbacks {
    let register: @MainActor (NSWindow) throws -> Void
    let shouldClose: @MainActor (NSWindow) -> Bool
    let changed: @MainActor (NSWindow, BrowserPrimaryWindowEvent) -> Void
}

@MainActor protocol BrowserPrimaryWindowProviding: AnyObject {
    var engine: BrowserPageEngine { get }
    func createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow
    func owns(_ window: NSWindow, store: BrowserStore) -> Bool
    func canPresent(_ window: NSWindow, store: BrowserStore) -> Bool
    func hasConfirmedClose(_ window: NSWindow) -> Bool
    func retireWindow(_ window: NSWindow)
    func shutdown()
}

enum BrowserPrimaryWindowError: LocalizedError {
    case unavailable, wrongEngine, registration
    var errorDescription: String? { "The browser window could not be opened. Your saved tabs are preserved." }
}

@MainActor private final class PrimaryWindowRegistration { var window: NSWindow? }

extension AppDelegate {
    func canPresentPrimaryWindow(_ window: NSWindow) -> Bool {
        guard let store = browserStore(in: window) else { return false }
        return store.pageEngine == .webKit || primaryWindows?.canPresent(window, store: store) == true
    }

    /// Reopen and metadata can arrive after physical closure but before its
    /// queued callback. Keep the writer alive while retiring those old leases,
    /// so saved restoration sees the actual set of remaining primary windows.
    func retainPrimaryHandoff(_ owner: BrowserWindowOwner) -> UUID? {
        guard pageEngine == .chromium, !owner.store.isPrivate, !EngineNativeEvents.isDelivering,
              let primaryWindows else { return nil }
        let closed = primaryOwners.compactMap { window, candidate in
            candidate === owner && primaryWindows.hasConfirmedClose(window) ? window : nil
        }
        guard !closed.isEmpty, let lease = try? owner.acquireAuxiliary() else { return nil }
        for window in closed { windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window)) }
        return lease
    }

    func makePrimaryWindow(_ store: BrowserStore, owner: BrowserWindowOwner, lease: UUID) throws -> NSWindow {
        try makePrimaryWindow(store, owner: owner, lease: lease) { makeWebKitPrimaryWindow(store) }
    }

#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    func openPrimary(_ owner: BrowserWindowOwner, activate: Bool, sidebarPersistentInsets: SidebarPersistentInsetExperiment,
                     contentSize: NSSize) throws -> NSWindow {
        let store = owner.store
        guard !activate, pageEngine == .webKit, primaryWindows == nil, preferredPrimary(of: owner) == nil,
              sidebarPersistentInsets.canCreate(in: store),
              contentSize.width.isFinite, contentSize.height.isFinite, contentSize.width >= 800, contentSize.height >= 540 else {
            throw BrowserPrimaryWindowError.unavailable
        }
        let lease = try owner.acquirePrimary()
        return try makePrimaryWindow(store, owner: owner, lease: lease) {
            makeWebKitPrimaryWindow(store, contentSize: contentSize) { window, browser in
                sidebarPersistentInsets.bind(window: window, contentSize: contentSize)
                var configured = browser
                configured.sidebarPersistentInsets = sidebarPersistentInsets
                return configured
            }
        }
    }
#endif

    private func makePrimaryWindow(_ store: BrowserStore, owner: BrowserWindowOwner, lease: UUID,
                                   webKitWindow: () -> NSWindow) throws -> NSWindow {
        let registration = PrimaryWindowRegistration()
        do {
            guard !terminalCleanupComplete, !owner.isClosed, !store.isShuttingDown,
                  store.pageEngine == pageEngine, store.isPrivate == owner.store.isPrivate else { throw BrowserPrimaryWindowError.wrongEngine }
            let register: @MainActor (NSWindow) throws -> Void = { [weak self, weak owner, weak store] window in
                guard let self, let owner, let store, !self.terminalCleanupComplete,
                      !owner.isClosed, !store.isShuttingDown, registration.window == nil,
                      self.windows[window] == nil, self.primaryOwners[window] == nil else { throw BrowserPrimaryWindowError.registration }
                if store.pageEngine == .chromium {
                    guard self.primaryWindows?.owns(window, store: store) == true else { throw BrowserPrimaryWindowError.unavailable }
                }
                self.windows[window] = store; self.primaryOwners[window] = owner; self.primaryLeases[window] = lease
                registration.window = window
                if store !== owner.store { self.configurePrimaryActions(store, owner: owner) }
                store.registerExtensionWindow(window, kind: .primary)
                if !store.isPrivate, store.extensionPopupProfileID == nil { self.normalWindow = window }
            }
            let window: NSWindow
            if let primaryWindows {
                guard primaryWindows.engine == pageEngine, pageEngine == .chromium else { throw BrowserPrimaryWindowError.wrongEngine }
                let callbacks = BrowserPrimaryWindowCallbacks(register: register, shouldClose: { [weak self, weak store, weak owner] window in
                    guard let self, let store, let owner, registration.window === window,
                          self.windows[window] === store, self.primaryOwners[window] === owner,
                          self.primaryLeases[window] == lease else { return false }
                    return EngineNativeEvents.perform { self.windowShouldClose(window) }
                }, changed: { [weak self, weak store, weak owner] window, event in
                    EngineNativeEvents.scheduleAfterDelivery { [weak self, weak window, weak store, weak owner] in
                        guard let self, let window, let store, let owner, registration.window === window,
                              self.windows[window] === store, self.primaryOwners[window] === owner,
                              self.primaryLeases[window] == lease else { return }
                        if case .closed = event {
                            self.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
                            return
                        }
                        guard !self.terminalCleanupComplete, !owner.isClosed, !store.isShuttingDown,
                              self.primaryWindows?.owns(window, store: store) == true else { return }
                        switch event {
                        case .becameKey:
                            guard window.isKeyWindow else { return }
                            self.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
                        case .resignedKey: self.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
                        case .moved: self.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
                        case .resized: self.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
                        case .closed: break
                        }
                    }
                })
                window = try primaryWindows.createWindow(store: store, updates: store.updateController(using: updates), callbacks: callbacks)
                guard registration.window === window, windows[window] === store,
                      primaryWindows.owns(window, store: store) else { throw BrowserPrimaryWindowError.registration }
            } else {
                guard pageEngine == .webKit else { throw BrowserPrimaryWindowError.wrongEngine }
                window = webKitWindow()
                try register(window)
            }
            window.title = store.isPrivate ? "Alcove — Private" : "Alcove"
            window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
            window.center(); checkAutomaticallyIfNeeded(store)
            return window
        } catch {
            lastPrimaryWindowError = error; store.message = error.localizedDescription
            // A registered physical window may still be alive or cancel close.
            // Its real close callback owns this lease from that point onward.
            if registration.window == nil { owner.release(lease) }
            throw error
        }
    }

    private func makeWebKitPrimaryWindow(_ store: BrowserStore, contentSize: NSSize? = nil,
                                         configure: (NSWindow, BrowserUI) -> BrowserUI = { _, browser in browser }) -> NSWindow {
        let compact = store.extensionPopupProfileID != nil
        let size = contentSize ?? NSSize(width: compact ? 760 : 1260, height: compact ? 600 : 820)
        let frame = NSRect(origin: .zero, size: size)
        let window = ExtensionCommandWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.needsInitialPageFocus = true
        window.extensionStore = store
        window.extensionCommandSource = { [weak store, weak window] in store?.primaryPeekView ?? store?.focusedEaselLivePage(in: window) ?? store?.currentView }
        window.isReleasedWhenClosed = false; window.delegate = self
        let minimum = compact ? NSSize(width: 440, height: 340) : NSSize(width: 800, height: 540)
        window.minSize = minimum
        if let contentSize { window.setContentSize(contentSize) }
        let browser = configure(window, BrowserUI(store: store))
        let hosting = NSHostingView(rootView: browser.environmentObject(store.updateController(using: updates))
            .frame(minWidth: minimum.width, minHeight: minimum.height))
        hosting.safeAreaRegions = []; hosting.sizingOptions = [.minSize]; window.contentView = hosting
        return window
    }
}
