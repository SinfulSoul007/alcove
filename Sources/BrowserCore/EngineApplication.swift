import Foundation

public enum EngineApplicationPhase: Sendable { case idle, starting, helper, running, quitRequested, stopping, stopped }
public enum EngineApplicationError: Error { case invalidState, unavailable, invalidStorage, poolMismatch }

@MainActor public final class EngineApplication<Provider: EngineProfileProvider, Surface: EngineWindowSurface>: EngineWindowAuthority where Provider.Profile == Surface.Profile {
    public typealias Session = EngineWindowSession<Provider,Surface>
    public let root: URL
    public private(set) var phase = EngineApplicationPhase.idle {
        didSet {
            let version = authorityVersion &+ 1
            if phase != oldValue { lifecycleAuthorityVersion = version }
            authorityVersion = version
        }
    }
    /// Detect authority changes across a synchronous native ownership query.
    public private(set) var authorityVersion: UInt64 = 0 { didSet { notifyObservers() } }
    public private(set) var role: EngineProcessRole?
    private var registered: Set<UUID> = []
    private var suspended: Set<UUID> = []
    private var lifecycleAuthorityVersion: UInt64 = 0
    private var storageAuthorityVersions: [UUID: UInt64] = [:]
    private var pool: EngineProfilePool<Provider>?
    private var ownedWindows: [UUID: Session] = [:]
    private var observations: [UUID: UUID] = [:]
    private var lifecycleObservers: [UUID:@MainActor () -> Void] = [:]
    public func observe(_ callback:@escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); lifecycleObservers[id] = callback; return id
    }
    public func removeObserver(_ id:UUID) { lifecycleObservers.removeValue(forKey:id) }
    private func notifyObservers() { for callback in Array(lifecycleObservers.values) { callback() } }

    public init(root: URL) throws { self.root = try EngineProfileDirectories(root: root).root }
    public var engineIsReady: Bool { phase == .running && pool != nil }
    public var engineIsAlive: Bool { phase == .running || phase == .quitRequested }
    public var windows: [Session] { Array(ownedWindows.values) }
    /// Keeps an already-known native profile alive across deferred host setup.
    /// It grants no new profile identity and must not read an SDK descriptor.
    public func retainNativeProfileIdentity(_ profile: Provider.Profile) -> EngineProfileLease<Provider.Profile>? {
        guard engineIsReady, let pool else { return nil }
        return pool.retainNativeProfileIdentity(profile)
    }
    public func isStorageAvailable(_ key: EngineProfileKey) -> Bool {
        engineIsReady && registered.contains(key.storageID) && !suspended.contains(key.storageID)
    }
    public func storageAuthorityVersion(for key: EngineProfileKey) -> UInt64? {
        guard isStorageAvailable(key), let version = storageAuthorityVersions[key.storageID] else { return nil }
        // Both stamps come from the same serial, so the latest relevant
        // lifecycle or storage change is sufficient to invalidate old scopes.
        return max(lifecycleAuthorityVersion, version)
    }
    public func isStoragePresentable(_ key: EngineProfileKey) -> Bool {
        engineIsAlive && pool != nil && registered.contains(key.storageID) && !suspended.contains(key.storageID)
    }
    public func setRegisteredStorage(_ ids: Set<UUID>) throws {
        guard !ids.contains(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) else { throw EngineApplicationError.invalidStorage }
        let version = authorityVersion &+ 1
        for id in ids.symmetricDifference(registered) {
            storageAuthorityVersions[id] = ids.contains(id) ? version : nil
        }
        registered = ids
        suspended.formIntersection(ids)
        authorityVersion = version
    }
    public func setStorageSuspended(_ id: UUID, _ value: Bool) throws {
        guard registered.contains(id) else { throw EngineApplicationError.invalidStorage }
        let version = authorityVersion &+ 1
        if suspended.contains(id) != value { storageAuthorityVersions[id] = version }
        if value { suspended.insert(id) } else { suspended.remove(id) }
        authorityVersion = version
    }
    public func begin(role: EngineProcessRole) throws {
        guard phase == .idle else { throw EngineApplicationError.invalidState }
        self.role = role; phase = role == .browser ? .starting : .helper
    }
    @discardableResult public func engineDidStart(makePool: @MainActor (any EngineWindowAuthority) throws -> EngineProfilePool<Provider>) throws -> Bool {
        guard phase == .starting, role == .browser else { return false }
        phase = .running
        do {
            guard phase == .running else { throw EngineApplicationError.invalidState }
            let candidate = try makePool(self)
            guard candidate.hasOwner(self, root: root) else { throw EngineApplicationError.poolMismatch }
            guard phase == .running, pool == nil else {
                candidate.shutdown(); throw EngineApplicationError.invalidState
            }
            pool = candidate; return true
        } catch {
            if phase != .stopped, phase != .stopping { phase = .stopping }
            cleanup(); throw error
        }
    }
    @discardableResult public func requestQuit() -> Bool {
        guard engineIsReady else { return false }; phase = .quitRequested; return phase == .quitRequested
    }
    @discardableResult public func quitCancelled() -> Bool {
        guard phase == .quitRequested || phase == .running else { return false }
        phase = .running
        guard phase == .running else { return false }
        pool?.reconcileRetiredProfiles(); return phase == .running
    }
    @discardableResult public func engineWillShutDown() -> Bool {
        guard role == .browser, phase != .stopping, phase != .stopped else { return false }
        phase = .stopping; cleanup(); return true
    }
    public func runReturned() {
        guard phase != .stopped else { return }
        phase = .stopped; cleanup(); registered.removeAll(); suspended.removeAll(); storageAuthorityVersions.removeAll()
    }
    /// Reuse requires actual retirement of every private context for this key.
    /// Cache eviction does not delete website data or complete an erasure.
    public func evictStorage(_ storageID: UUID) throws -> Provider.Profile? {
        guard engineIsReady, let pool, !EngineNativeEvents.isDelivering else { throw EngineApplicationError.unavailable }
        guard storageID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { throw EngineApplicationError.invalidStorage }
        pool.reconcileRetiredProfiles()
        guard engineIsReady, self.pool === pool else { throw EngineApplicationError.unavailable }
        return try pool.evictStorage(storageID)
    }
    private func cleanup() {
        // Revoke authority before either pool or windows can issue engine calls.
        pool?.shutdown()
        let windows = Array(ownedWindows.values)
        for window in windows {
            if let token = observations.removeValue(forKey: window.pageBackendOwnerID) { window.removeObserver(token) }
        }
        ownedWindows.removeAll()
        for window in windows { window.engineStopped() }
        pool = nil
    }
    public func createStartupWindow(isPrivate: Bool, makeSurface: @MainActor () throws -> Surface) throws -> Session {
        guard engineIsReady, let pool, !EngineNativeEvents.isDelivering else { throw EngineApplicationError.unavailable }
        let session = try Session.createStartup(isPrivate:isPrivate,pool:pool,
                                                onCreated:{ self.track($0) },makeSurface:makeSurface)
        do {
            try Task.checkCancellation()
            guard engineIsReady, self.pool === pool, session.phase == .open else { throw EngineApplicationError.unavailable }
            return session
        } catch { retireUnreturned(session); throw error }
    }
    public func createWindow(binding: EngineWindowBinding, makeSurface: @MainActor () throws -> Surface) async throws -> Session {
        guard engineIsReady, let pool else { throw EngineApplicationError.unavailable }
        // Session.create owns retirement when it throws; only retire a session
        // returned successfully if this coordinator's later validation fails.
        let session = try await Session.create(initialBinding: binding, pool: pool,
                                               onCreated: { self.track($0) }, makeSurface: makeSurface)
        do {
            try Task.checkCancellation()
            guard engineIsReady, self.pool === pool, session.phase == .open else { throw EngineApplicationError.unavailable }
            return session
        } catch {
            retireUnreturned(session)
            throw error
        }
    }
    public func createNativeWindow(binding: EngineWindowBinding, profile: Provider.Profile,
                                   onCreated: (@MainActor (Session) -> Void)? = nil,
                                   makeSurface: @MainActor () throws -> Surface) throws -> Session {
        guard engineIsReady, let pool else { throw EngineApplicationError.unavailable }
        let session = try Session.createNative(initialBinding: binding, pool: pool, profile: profile,
                                               onCreated: { self.track($0); onCreated?($0) }, makeSurface: makeSurface)
        do {
            try Task.checkCancellation()
            guard engineIsReady, self.pool === pool, session.phase == .open else { throw EngineApplicationError.unavailable }
            return session
        } catch { retireUnreturned(session); throw error }
    }
    private func track(_ session: Session) {
        let id = session.pageBackendOwnerID
        ownedWindows[id] = session
        observations[id] = session.observe { [weak self, weak session] in
            guard let self, let session else { return }; self.reconcile(session)
        }
        if !engineIsAlive { session.engineStopped() }
        reconcile(session)
    }
    private func reconcile(_ session: Session) {
        if session.phase == .closed || session.phase == .stopped {
            ownedWindows.removeValue(forKey: session.pageBackendOwnerID)
            if let token = observations.removeValue(forKey: session.pageBackendOwnerID) { session.removeObserver(token) }
        }
        notifyObservers()
    }
    private func retireUnreturned(_ session: Session) {
        guard engineIsAlive else { session.engineStopped(); return }
        let close: @MainActor () -> Void = { [weak self, weak session] in
            guard let session else { return }
            if self?.engineIsAlive == true { _ = session.requestClose() }
            else { session.engineStopped() }
        }
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery(close)
        } else { close() }
    }
}
