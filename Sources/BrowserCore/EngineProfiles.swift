import Foundation

public struct EngineProfileKey: Hashable, Sendable {
    public let storageID: UUID
    public let isPrivate: Bool
    public init(storageID: UUID, isPrivate: Bool) { self.storageID = storageID; self.isPrivate = isPrivate }
}
public struct EngineProfileState: Sendable {
    public var storageURL: URL
    public var isPrivate: Bool
    public var isDestroyed: Bool
    public init(storageURL: URL, isPrivate: Bool, isDestroyed: Bool) {
        self.storageURL = storageURL; self.isPrivate = isPrivate; self.isDestroyed = isDestroyed
    }
}
public enum EngineProfileError: Error { case invalidRoot, invalidStorage, unavailable, unregistered, wrongScope, busy, closed }

public struct EngineProfileDirectories: Sendable {
    public let root: URL
    public init(root: URL) throws {
        guard Self.isCanonicalLocalFile(root), root.path != "/" else { throw EngineProfileError.invalidRoot }
        self.root = root.standardizedFileURL
    }
    private static func isCanonicalLocalFile(_ url: URL) -> Bool {
        url.baseURL == nil && url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost") &&
            url.query == nil && url.fragment == nil && url.path.hasPrefix("/") && url.path == url.standardizedFileURL.path
    }
    public func directory(for key: EngineProfileKey) throws -> String {
        guard key.storageID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { throw EngineProfileError.invalidStorage }
        return "Alcove-" + key.storageID.uuidString.lowercased()
    }
    public static func storageID(for directory: String) -> UUID? {
        guard directory.hasPrefix("Alcove-"), let id = UUID(uuidString: String(directory.dropFirst(7))),
              id != UUID(uuidString: "00000000-0000-0000-0000-000000000000"),
              directory == "Alcove-" + id.uuidString.lowercased() else { return nil }
        return id
    }
    public func url(for key: EngineProfileKey) throws -> URL { root.appendingPathComponent(try directory(for: key), isDirectory: true) }
    public func matches(_ state: EngineProfileState, for key: EngineProfileKey) -> Bool {
        !state.isDestroyed && scope(of: state) == key
    }
    fileprivate func scope(of state: EngineProfileState) -> EngineProfileKey? {
        let path = state.storageURL.standardizedFileURL
        guard Self.isCanonicalLocalFile(state.storageURL), path.deletingLastPathComponent().path == root.path,
              let id = Self.storageID(for: path.lastPathComponent) else { return nil }
        let key = EngineProfileKey(storageID: id, isPrivate: state.isPrivate)
        guard (try? url(for: key).path) == path.path else { return nil }
        return key
    }
}

@MainActor public protocol EngineProfileObject: AnyObject {
    var engineProfileState: EngineProfileState { get }
}
@MainActor public protocol EngineProfileAuthority: AnyObject {
    var engineIsReady: Bool { get }
    var engineIsAlive: Bool { get }
    var authorityVersion: UInt64 { get }
    /// A cached command-authority version for this key. A missing version
    /// means the key is unavailable. Safe to read during native delivery.
    func storageAuthorityVersion(for key: EngineProfileKey) -> UInt64?
    func isStorageAvailable(_ key: EngineProfileKey) -> Bool
    func isStoragePresentable(_ key: EngineProfileKey) -> Bool
}
extension EngineProfileAuthority {
    public var engineIsAlive: Bool { engineIsReady }
    public var authorityVersion: UInt64 { 0 }
    public func storageAuthorityVersion(for key: EngineProfileKey) -> UInt64? {
        guard engineIsReady, isStorageAvailable(key) else { return nil }
        return authorityVersion
    }
    public func isStoragePresentable(_ key: EngineProfileKey) -> Bool { engineIsAlive && isStorageAvailable(key) }
}
@MainActor public protocol EngineProfileProvider: AnyObject {
    associatedtype Profile: EngineProfileObject
    var isAvailable: Bool { get }
    var isPresentationAvailable: Bool { get }
    func loadRegular(directory: String, completion: @escaping @MainActor (Result<Profile, Error>) -> Void)
    func loadPrivate(parent: Profile, completion: @escaping @MainActor (Result<Profile, Error>) -> Void)
    /// May decline while a native browser still owns the profile. A subsequent
    /// request is allowed until engineProfileState confirms actual destruction.
    func releasePrivate(_ profile: Profile)
}
extension EngineProfileProvider {
    public var isPresentationAvailable: Bool { isAvailable }
}

@MainActor fileprivate protocol EngineProfileLeaseOwner: AnyObject {
    func permitsLease(_ id: UUID, profile: ObjectIdentifier) -> Bool
    func permitsPresentationLease(_ id: UUID, profile: ObjectIdentifier) -> Bool
    func closeLease(_ id: UUID)
}
@MainActor public final class EngineProfileLease<Profile: EngineProfileObject> {
    public let key: EngineProfileKey
    private let id: UUID
    private weak var value: Profile?
    private weak var owner: (any EngineProfileLeaseOwner)?
    fileprivate init(key: EngineProfileKey, id: UUID, profile: Profile, owner: any EngineProfileLeaseOwner) {
        self.key = key; self.id = id; self.value = profile; self.owner = owner
    }
    public var profile: Profile? {
        guard let value, owner?.permitsLease(id, profile: ObjectIdentifier(value)) == true else { return nil }
        return value
    }
    /// Existing resources only. Deliberately internal: command callers use profile.
    var presentationProfile: Profile? {
        guard let value, owner?.permitsPresentationLease(id, profile:ObjectIdentifier(value)) == true else { return nil }
        return value
    }
    public func close() { owner?.closeLease(id); owner = nil; value = nil }
    deinit {
        let token = id, owningPool = owner
        Task { @MainActor in owningPool?.closeLease(token) }
    }
}

/// One pool per engine lifetime. The engine coordinator must call shutdown when
/// its run loop ends, including while profile callbacks are outstanding.
@MainActor public final class EngineProfilePool<Provider: EngineProfileProvider>: EngineProfileLeaseOwner {
    public typealias Profile = Provider.Profile
    private final class Pending {
        let ticket = UUID()
        var waiters: [UUID: CheckedContinuation<EngineProfileLease<Profile>, Error>] = [:]
        var parentTask: Task<Void, Never>?
    }
    private let provider: Provider
    private weak var authority: (any EngineProfileAuthority)?
    private let directories: EngineProfileDirectories
    private var stopped = false
    private var pending: [EngineProfileKey: Pending] = [:]
    // A cancelled waiter does not cancel an issued provider request. Preserve
    // its ticket until callback handling has retired any late private result.
    private var issuedLoads: [EngineProfileKey: Set<UUID>] = [:]
    private var ready: [EngineProfileKey: Profile] = [:]
    private var leases: [UUID: (key: EngineProfileKey, identity: ObjectIdentifier)] = [:]
    private var orphans: [ObjectIdentifier: (key: EngineProfileKey, profile: Profile)] = [:]
    private var retired: [ObjectIdentifier: Profile] = [:]

    public init(provider: Provider, authority: any EngineProfileAuthority, root: URL) throws {
        self.provider = provider; self.authority = authority; self.directories = try EngineProfileDirectories(root: root)
    }
    public func hasOwner(_ owner: any EngineProfileAuthority, root: URL) -> Bool {
        !stopped && authority === owner && directories.root == root.standardizedFileURL
    }
    /// Readiness without choosing or accessing any profile. A startup window
    /// may exist while saved metadata has not supplied its storage keys yet.
    var isReadyForWindowCreation: Bool {
        guard !stopped, let authority, authority.engineIsReady, provider.isAvailable,
              !stopped, authority.engineIsReady else { return false }
        return true
    }
    var hasLiveEngineAuthority: Bool { authority?.engineIsAlive == true }
    private func requireAvailable(_ key: EngineProfileKey) throws {
        guard !stopped else { throw EngineProfileError.closed }
        guard provider.isAvailable, authority?.engineIsReady == true else { throw EngineProfileError.unavailable }
        guard authority?.isStorageAvailable(key) == true else { throw EngineProfileError.unregistered }
        _ = try directories.directory(for: key)
    }
    private func valid(_ profile: Profile, for key: EngineProfileKey) -> Bool {
        retired[ObjectIdentifier(profile)] == nil && directories.matches(profile.engineProfileState, for: key)
    }
    private func makeLease(_ key: EngineProfileKey, profile: Profile) -> EngineProfileLease<Profile> {
        let id = UUID(); leases[id] = (key, ObjectIdentifier(profile))
        return EngineProfileLease(key: key, id: id, profile: profile, owner: self)
    }
    /// Cache-only lifetime reservation for a supplied callback object. Actual
    /// authority still goes through the lease's validated profile getter later.
    /// In particular this does not discover a path or revive a retired profile.
    func retainNativeProfileIdentity(_ profile: Profile) -> EngineProfileLease<Profile>? {
        guard !stopped, let authority, authority.engineIsReady,
              let item = ready.first(where: { $0.value === profile }),
              retired[ObjectIdentifier(profile)] == nil,
              authority.isStorageAvailable(item.key), !stopped, authority.engineIsReady,
              ready[item.key] === profile else { return nil }
        return makeLease(item.key, profile: profile)
    }
    /// Only for an actual profile supplied by the live native engine. No load,
    /// fallback directory or asynchronous wait is permitted in this path.
    public func acquireNative(_ key: EngineProfileKey, profile: Profile) throws -> EngineProfileLease<Profile> {
        try Task.checkCancellation(); try requireAvailable(key)
        guard valid(profile, for: key) else { throw EngineProfileError.wrongScope }
        if let current = ready[key] {
            guard current === profile else { throw EngineProfileError.wrongScope }
        } else {
            if key.isPrivate {
                let parentKey = EngineProfileKey(storageID: key.storageID, isPrivate: false)
                try requireAvailable(parentKey)
                guard let parent = ready[parentKey], valid(parent, for: parentKey),
                      !retired.values.contains(where: { !$0.engineProfileState.isDestroyed && directories.scope(of: $0.engineProfileState) == key }) else {
                    throw EngineProfileError.busy
                }
            }
            if let record = pending[key] {
                // Match ordinary completion: do not cancel the parent task.
                // Native arrival can be reentrant inside that task's loader.
                finish(key, ticket: record.ticket, result: .success(profile))
            } else { ready[key] = profile; orphans.removeValue(forKey: ObjectIdentifier(profile)) }
        }
        try requireAvailable(key)
        guard ready[key] === profile, valid(profile, for: key) else { throw EngineProfileError.wrongScope }
        let lease = makeLease(key, profile: profile)
        guard lease.profile === profile else { lease.close(); throw EngineProfileError.unavailable }
        return lease
    }
    public func acquire(_ key: EngineProfileKey) async throws -> EngineProfileLease<Profile> {
        try Task.checkCancellation(); try requireAvailable(key)
        let lease: EngineProfileLease<Profile>
        if let profile = ready[key], valid(profile, for: key) { lease = makeLease(key, profile: profile) }
        else {
            if let old = ready.removeValue(forKey: key) { retirePrivate(old) }
            let request = UUID()
            lease = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    let record: Pending
                    let begins: Bool
                    if let existing = pending[key] { record = existing; begins = false }
                    else { record = Pending(); pending[key] = record; begins = true }
                    record.waiters[request] = continuation
                    if begins { begin(key, ticket: record.ticket, record: record) }
                }
            } onCancel: { [weak self] in
                Task { @MainActor in self?.cancel(request, key: key) }
            }
        }
        do {
            try Task.checkCancellation(); try requireAvailable(key)
            guard lease.profile != nil else { throw EngineProfileError.wrongScope }
            return lease
        } catch { lease.close(); throw error }
    }
    private func begin(_ key: EngineProfileKey, ticket: UUID, record: Pending) {
        var completed = false
        let directories = directories, authority = authority
        let retire: @MainActor (Profile) -> Void = { [weak self, weak provider, weak authority] profile in
            if let self { self.retirePrivate(profile) }
            else if key.isPrivate, authority?.engineIsAlive == true, provider?.isAvailable == true,
                    directories.matches(profile.engineProfileState, for:key) { provider?.releasePrivate(profile) }
        }
        let completion: @MainActor (Result<Profile, Error>) -> Void = { [weak self] result in
            guard !completed else {
                if case .success(let profile) = result { retire(profile) }
                return
            }
            completed = true
            if let self { self.finish(key, ticket: ticket, result: result) }
            else if case .success(let profile) = result { retire(profile) }
        }
        if !key.isPrivate {
            do {
                let directory = try directories.directory(for: key)
                issuedLoads[key, default: []].insert(ticket)
                provider.loadRegular(directory: directory, completion: completion)
            }
            catch { completion(.failure(error)) }
        } else {
            record.parentTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let parent = try await self.acquire(EngineProfileKey(storageID: key.storageID, isPrivate: false))
                    defer { parent.close() }
                    try Task.checkCancellation()
                    guard self.pending[key]?.ticket == ticket, let profile = parent.profile else { throw CancellationError() }
                    try Task.checkCancellation(); try self.requireAvailable(key)
                    guard self.pending[key]?.ticket == ticket else { throw CancellationError() }
                    self.issuedLoads[key, default: []].insert(ticket)
                    self.provider.loadPrivate(parent: profile, completion: completion)
                } catch { completion(.failure(error)) }
            }
        }
    }
    private func cancel(_ request: UUID, key: EngineProfileKey) {
        guard let record = pending[key], let continuation = record.waiters.removeValue(forKey: request) else { return }
        if record.waiters.isEmpty { pending.removeValue(forKey: key); record.parentTask?.cancel() }
        continuation.resume(throwing: CancellationError()); sweepOrphans()
    }
    private func finish(_ key: EngineProfileKey, ticket: UUID, result: Result<Profile, Error>) {
        defer {
            issuedLoads[key]?.remove(ticket)
            if issuedLoads[key]?.isEmpty == true { issuedLoads.removeValue(forKey: key) }
        }
        guard let record = pending[key], record.ticket == ticket else {
            if case .success(let profile) = result { retirePrivate(profile) }; return
        }
        pending.removeValue(forKey: key)
        do {
            let profile = try result.get(); try requireAvailable(key)
            guard valid(profile, for: key) else { throw EngineProfileError.wrongScope }
            ready[key] = profile; orphans.removeValue(forKey: ObjectIdentifier(profile))
            for continuation in record.waiters.values { continuation.resume(returning: makeLease(key, profile: profile)) }
        } catch {
            if case .success(let profile) = result { retirePrivate(profile) }
            for continuation in record.waiters.values { continuation.resume(throwing: error) }
        }
        sweepOrphans()
    }
    fileprivate func permitsLease(_ id: UUID, profile identity: ObjectIdentifier) -> Bool {
        guard let lease = leases[id], lease.identity == identity,
              (try? requireAvailable(lease.key)) != nil, let profile = ready[lease.key],
              ObjectIdentifier(profile) == identity, valid(profile, for: lease.key) else { return false }
        return true
    }
    var presentationAuthorityVersion: UInt64? { !stopped ? authority?.authorityVersion : nil }
    func storageAuthorityVersion(for key: EngineProfileKey) -> UInt64? {
        guard !stopped else { return nil }
        return authority?.storageAuthorityVersion(for: key)
    }
    /// Exact cached identities only. The native service's caller independently
    /// validates the held lease and fresh profile descriptors before dispatch.
    func cachedRegularParent(forPrivate key: EngineProfileKey, matching profile: Profile) -> Profile? {
        guard !stopped, key.isPrivate, ready[key] === profile else { return nil }
        return ready[EngineProfileKey(storageID: key.storageID, isPrivate: false)]
    }
    /// Existing identities only. The held private lease prevents eviction of
    /// this storage while a service scope uses its loaded regular parent.
    func loadedRegularParent(for key:EngineProfileKey, directory:String?=nil)->Profile? {
        let parentKey=EngineProfileKey(storageID:key.storageID,isPrivate:false)
        if let directory, (try? directories.url(for: parentKey).path) != directory { return nil }
        guard (try? requireAvailable(key)) != nil,(try? requireAvailable(parentKey)) != nil,
              let selected=ready[key],valid(selected,for:key),
              let parent=ready[parentKey],valid(parent,for:parentKey),
              ready[key] === selected,ready[parentKey] === parent else{return nil}
        return parent
    }
    private func permitsPresentation(_ key: EngineProfileKey) -> Bool {
        !stopped && authority?.engineIsAlive == true && provider.isPresentationAvailable && authority?.isStoragePresentable(key) == true
    }
    fileprivate func permitsPresentationLease(_ id: UUID, profile identity: ObjectIdentifier) -> Bool {
        guard let version = presentationAuthorityVersion, let lease = leases[id], lease.identity == identity,
              permitsPresentation(lease.key), let profile = ready[lease.key], ObjectIdentifier(profile) == identity,
              valid(profile,for:lease.key), presentationAuthorityVersion == version,
              leases[id]?.identity == identity, ready[lease.key] === profile, permitsPresentation(lease.key),
              presentationAuthorityVersion == version else { return false }
        return true
    }
    fileprivate func closeLease(_ id: UUID) {
        guard let lease = leases.removeValue(forKey: id) else { return }
        if lease.key.isPrivate, let profile = ready[lease.key], ObjectIdentifier(profile) == lease.identity,
           !leases.values.contains(where: { $0.identity == lease.identity }) {
            ready.removeValue(forKey: lease.key); retirePrivate(profile)
        }
        sweepOrphans()
    }
    private func retirePrivate(_ profile: Profile) {
        let identity = ObjectIdentifier(profile)
        orphans.removeValue(forKey: identity)
        guard authority?.engineIsAlive == true, provider.isPresentationAvailable else { retired.removeValue(forKey:identity); return }
        let state = profile.engineProfileState
        guard state.isPrivate, !state.isDestroyed, let scope = directories.scope(of: state) else {
            retired.removeValue(forKey: identity); return
        }
        if stopped {
            if provider.isAvailable { provider.releasePrivate(profile) }
            retired.removeValue(forKey: identity)
            return
        }
        guard retired[identity] == nil else { return }
        if ready.values.contains(where: { $0 === profile }) || leases.values.contains(where: { $0.identity == identity }) || pending[scope] != nil {
            orphans[identity] = (scope,profile); return
        }
        retired[identity] = profile
        if provider.isAvailable { provider.releasePrivate(profile) }
        if authority?.engineIsAlive == true, provider.isPresentationAvailable, profile.engineProfileState.isDestroyed { retired.removeValue(forKey: identity) }
    }
    private func sweepOrphans() {
        for (_, entry) in Array(orphans) { retirePrivate(entry.profile) }
    }
    /// Call after native window closure, including engine-owned windows, and
    /// before shutdown. A void engine release request is not proof of erasure.
    public func reconcileRetiredProfiles() {
        guard authority?.engineIsAlive == true, provider.isPresentationAvailable else { return }
        for (identity, profile) in Array(retired) {
            let state = profile.engineProfileState
            guard state.isPrivate, !state.isDestroyed, directories.scope(of: state) != nil else {
                retired.removeValue(forKey: identity); continue
            }
            if provider.isAvailable { provider.releasePrivate(profile) }
            if authority?.engineIsAlive == true, provider.isPresentationAvailable, profile.engineProfileState.isDestroyed { retired.removeValue(forKey: identity) }
        }
    }
    /// Eviction is not deletion. UI retirement must close every regular/private
    /// lease for this storage before a separate erasure operation can proceed.
    public func evictStorage(_ storageID: UUID) throws -> Profile? {
        guard !stopped else { throw EngineProfileError.closed }
        guard !leases.values.contains(where: { $0.key.storageID == storageID }),
              !pending.keys.contains(where: { $0.storageID == storageID }),
              !issuedLoads.contains(where: { $0.key.storageID == storageID && !$0.value.isEmpty }),
              !retired.values.contains(where: { !$0.engineProfileState.isDestroyed && directories.scope(of: $0.engineProfileState)?.storageID == storageID }) else { throw EngineProfileError.busy }
        let regular = ready.removeValue(forKey: EngineProfileKey(storageID: storageID, isPrivate: false))
        if let profile = ready.removeValue(forKey: EngineProfileKey(storageID: storageID, isPrivate: true)) { retirePrivate(profile) }
        sweepOrphans(); return regular
    }
    public func shutdown() {
        guard !stopped else { return }; stopped = true
        let loads = Array(pending.values), profiles = Array(ready.values)
        pending.removeAll(); issuedLoads.removeAll(); ready.removeAll(); leases.removeAll()
        for load in loads {
            load.parentTask?.cancel()
            for continuation in load.waiters.values { continuation.resume(throwing: EngineProfileError.closed) }
        }
        for profile in profiles { retirePrivate(profile) }
        sweepOrphans()
        reconcileRetiredProfiles()
        retired.removeAll()
    }
}
