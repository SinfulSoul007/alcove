import Foundation

/// Post-value notifications for native profile authority. Combine's
/// objectWillChange is too early to revoke a retained page command safely.
@MainActor final class BrowserProfileStateNotifications {
    private var callbacks: [UUID: @MainActor () -> Void] = [:]
    func observe(_ callback: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); callbacks[id] = callback; return id
    }
    func remove(_ id: UUID) { callbacks.removeValue(forKey: id) }
    func send() {
        for id in Array(callbacks.keys) { callbacks[id]?() }
    }
}

extension BrowserStore {
    func observeProfileState(_ callback: @escaping @MainActor () -> Void) -> UUID {
        profileStateNotifications.observe(callback)
    }
    func removeProfileStateObserver(_ id: UUID) { profileStateNotifications.remove(id) }
    func profileStateDidChange() { reconcileNativePageFind(); reconcileLocalTitleTidy(); profileStateNotifications.send() }
}
