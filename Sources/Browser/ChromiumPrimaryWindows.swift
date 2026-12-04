#if canImport(ArdiaCore)
import AppKit
import ArdiaCore
import BrowserCore

/// Owns Alcove's UI subtree and observations; the engine owns the window itself.
@MainActor final class ChromiumPrimaryWindows: BrowserPrimaryWindowProviding {
    @MainActor private final class Entry {
        let runtime: ChromiumWindowRuntime, store: BrowserStore
        let callbacks: BrowserPrimaryWindowCallbacks
        var presentation: ChromiumWindowPresentation?
        var observations: [NSObjectProtocol] = []
        var confirmedClosed = false
        init(runtime: ChromiumWindowRuntime, store: BrowserStore, callbacks: BrowserPrimaryWindowCallbacks) {
            self.runtime = runtime; self.store = store; self.callbacks = callbacks
        }
    }
    let engine = BrowserPageEngine.chromium
    private let runtime: ChromiumApplicationRuntime
    private let profiles: BrowserProfileBindings
    private var entries: [NSWindow: Entry] = [:]
    private var stopped = false
    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        profiles = BrowserProfileBindings(runtime: ChromiumProfileBindingsRuntime(runtime: runtime))
    }

    func createWindow(store: BrowserStore, updates: UpdateController, callbacks: BrowserPrimaryWindowCallbacks) throws -> NSWindow {
        guard !stopped, store.pageEngine == .chromium, store.acceptsNewRuntimeWork,
              !EngineNativeEvents.isDelivering else { throw BrowserPrimaryWindowError.unavailable }
        let compact = store.extensionPopupProfileID != nil
        let native = try runtime.createStartupWindow(isPrivate: store.isPrivate,
            contentRect: NSRect(x: 0, y: 0, width: compact ? 760 : 1260, height: compact ? 600 : 820))
        let window = native.window, entry = Entry(runtime: native, store: store, callbacks: callbacks)
        entries[window] = entry
        native.session.surface.shouldClose = { [weak self, weak entry] window in
            guard let self, let entry, self.entries[window] === entry, !entry.confirmedClosed else { return false }
            return entry.callbacks.shouldClose(window)
        }
        let events: [(Notification.Name, BrowserPrimaryWindowEvent)] = [
            (NSWindow.didBecomeKeyNotification, .becameKey), (NSWindow.didResignKeyNotification, .resignedKey),
            (NSWindow.didMoveNotification, .moved), (NSWindow.didResizeNotification, .resized),
            (NSWindow.willCloseNotification, .closed)]
        for (name, event) in events {
            entry.observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak entry] _ in
                MainActor.assumeIsolated {
                    guard let entry else { return }
                    if name == NSWindow.willCloseNotification { entry.confirmedClosed = true }
                    entry.callbacks.changed(entry.runtime.window, event)
                }
            })
        }
        do {
            try callbacks.register(window)
            entry.presentation = try ChromiumWindowPresentation(runtime: native, store: store, updates: updates)
            guard owns(window, store: store), entry.presentation?.host.isMounted == true else { throw BrowserPrimaryWindowError.unavailable }
            try profiles.register(store: store, ownerID: native.session.pageBackendOwnerID)
            return window
        } catch {
            if native.session.phase == .closed || native.session.phase == .stopped { retireWindow(window) }
            else { _ = native.session.requestClose() }
            throw error
        }
    }
    func owns(_ window: NSWindow, store: BrowserStore) -> Bool {
        guard !stopped, runtime.application.engineIsAlive, let entry = entries[window],
              entry.store === store, !entry.confirmedClosed,
              entry.runtime.session.phase == .open || entry.runtime.session.phase == .closing else { return false }
        return entry.runtime.session.surface.isAvailable
    }
    func canPresent(_ window: NSWindow, store: BrowserStore) -> Bool {
        owns(window, store: store) && entries[window]?.presentation?.host.isMounted == true
    }
    func hasConfirmedClose(_ window: NSWindow) -> Bool { entries[window]?.confirmedClosed == true }
    func retireWindow(_ window: NSWindow) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        profiles.retire(store: entry.store, ownerID: entry.runtime.session.pageBackendOwnerID)
        entry.observations.forEach(NotificationCenter.default.removeObserver); entry.observations.removeAll()
        entry.runtime.session.surface.shouldClose = nil
        entry.presentation?.unmount(); entry.presentation = nil
    }
    func shutdown() {
        guard !stopped else { return }; stopped = true
        profiles.stop()
        for window in Array(entries.keys) { retireWindow(window) }
    }
}
#endif
