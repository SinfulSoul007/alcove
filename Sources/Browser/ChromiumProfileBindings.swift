#if canImport(ArdiaCore)
import Foundation
import ArdiaCore
import BrowserCore

/// One adapter for the real runtime/pool. Source identity follows the logical
/// metadata model; private parent identity follows the physical private window.
@MainActor final class ChromiumProfileBindingsRuntime: BrowserProfileBindingRuntime {
    private enum Scope: Hashable { case normal(ObjectIdentifier), privateWindow(UUID) }
    @MainActor private final class Family {
        let source: ChromiumStoredPages
        var owners: Set<UUID> = []
        init(_ source: ChromiumStoredPages) { self.source = source }
    }
    private struct Owner {
        let modelID: ObjectIdentifier
        let scope: Scope
    }
    private let runtime: ChromiumApplicationRuntime
    private let directories: EngineTransientProfileDirectories?
    private var families: [Scope: Family] = [:]
    private var owners: [UUID: Owner] = [:]
    private let privateParents = EnginePrivateParentOwnership()
    private var activeParents: Set<UUID> { privateParents.activeStorage }
    private var nativeBindings: [UUID: EngineWindowBinding] = [:]
    private var stopped = false
    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        directories = try? EngineTransientProfileDirectories(root: runtime.application.root)
    }
    var isReady: Bool { !stopped && runtime.application.engineIsReady }
    var isAlive: Bool { !stopped && runtime.application.engineIsAlive }
    var reservedPrivateStorage: Set<UUID> { privateParents.reservedStorage }
    var pendingNativeStorage: Set<UUID> { privateParents.pendingStorage }
    /// The caller holds this exact cached profile identity already. No native
    /// descriptor is read while reserving the existing isolated parent group.
    func retainNativePrivateParent(_ hold: EngineProfileLease<ArdiaCoreProfile>) -> UUID? {
        let key = hold.key
        guard !stopped, key.isPrivate else { return nil }
        let token = UUID()
        return privateParents.retainCaptured(key.storageID, ownerID: token) ? token : nil
    }
    func releasePendingPrivateParent(_ token: UUID) {
        privateParents.release(ownerID: token)
    }
    func observe(_ callback: @escaping @MainActor () -> Void) -> UUID { runtime.application.observe(callback) }
    func removeObserver(_ id: UUID) { runtime.application.removeObserver(id) }
    func publishStorage(_ ids: Set<UUID>) throws {
        guard isAlive else { throw BrowserPageSourceError.unavailable }
        try runtime.application.setRegisteredStorage(ids)
    }
    func normalStorageIsPresentable(_ profileID: UUID) -> Bool {
        runtime.application.isStoragePresentable(EngineProfileKey(storageID: profileID, isPrivate: false))
    }
    func windowState(ownerID: UUID, isPrivate: Bool) -> BrowserProfileWindowState {
        guard isAlive, let window = runtime.application.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate }) else { return .unavailable }
        switch window.phase { case .open: return .open; case .closing: return .closing; case .closed: return .closed; case .stopped: return .unavailable }
    }
    func bind(_ binding: EngineWindowBinding, ownerID: UUID) async throws {
        guard isReady, !EngineNativeEvents.isDelivering,
              let window = runtime.application.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == binding.key.isPrivate }),
              window.phase == .open else { throw BrowserPageSourceError.unavailable }
        let supplied = nativeBindings[ownerID] == binding
        if binding.key.isPrivate && !supplied {
            guard activeParents.contains(binding.key.storageID), let directories else { throw BrowserPageSourceError.wrongScope }
            try directories.validate(binding.key.storageID)
        } else if !binding.key.isPrivate {
            guard binding.key.storageID == binding.profileID, !reservedPrivateStorage.contains(binding.key.storageID) else { throw BrowserPageSourceError.wrongScope }
        }
        try await window.bind(binding)
        try Task.checkCancellation()
        guard isReady, runtime.application.windows.contains(where: { $0 === window }), window.phase == .open else { throw BrowserPageSourceError.unavailable }
        if binding.key.isPrivate && !supplied {
            guard activeParents.contains(binding.key.storageID), let directories else { throw BrowserPageSourceError.wrongScope }
            try directories.validate(binding.key.storageID)
        }
    }
    /// Only the exact already-created native session can seed this binding.
    /// Reserved parents stay active while an adopted child borrows the group.
    func registerNativeBinding(_ binding: EngineWindowBinding, ownerID: UUID) throws {
        guard isReady, !EngineNativeEvents.isDelivering, nativeBindings[ownerID] == nil,
              windowState(ownerID: ownerID, isPrivate: binding.key.isPrivate) == .open else { throw BrowserPageSourceError.unavailable }
        if binding.key.isPrivate, activeParents.contains(binding.key.storageID) {
            guard let directories else { throw BrowserPageSourceError.unavailable }
            try directories.validate(binding.key.storageID)
            guard privateParents.adopt(binding.key.storageID, ownerID: ownerID) else { throw BrowserPageSourceError.wrongScope }
        }
        nativeBindings[ownerID] = binding
    }
    func source(ownerID: UUID, modelID: ObjectIdentifier, isPrivate: Bool) throws -> any BrowserPageSource {
        guard isReady, !EngineNativeEvents.isDelivering, windowState(ownerID: ownerID, isPrivate: isPrivate) == .open else { throw BrowserPageSourceError.unavailable }
        let scope: Scope = isPrivate ? .privateWindow(ownerID) : .normal(modelID)
        if let owner = owners[ownerID] {
            guard owner.modelID == modelID, owner.scope == scope, let family = families[scope] else { throw BrowserPageSourceError.wrongScope }
            return family.source
        }
        let family = families[scope] ?? Family(runtime.makeStoredPages(isPrivate: isPrivate))
        families[scope] = family; family.owners.insert(ownerID)
        owners[ownerID] = Owner(modelID: modelID, scope: scope)
        return family.source
    }
    func releaseSource(ownerID: UUID) {
        nativeBindings.removeValue(forKey: ownerID)
        privateParents.release(ownerID: ownerID)
        guard let owner = owners.removeValue(forKey: ownerID), let family = families[owner.scope] else { return }
        family.owners.remove(ownerID)
        family.source.retireOwner(ownerID)
        if family.owners.isEmpty {
            families.removeValue(forKey: owner.scope); family.source.invalidate()
        }
    }
    func reservePrivateStorage(excluding: Set<UUID>) throws -> UUID {
        guard isReady, !EngineNativeEvents.isDelivering, let directories else { throw BrowserPageSourceError.unavailable }
        // C services enumerate every OTR under a parent; tracked-profile
        // eviction cannot attest destruction of internal non-primary contexts.
        // Each new group gets a fresh namespace for this engine lifetime.
        let id = try directories.claim(excluding: excluding.union(reservedPrivateStorage))
        privateParents.registerFresh(id); return id
    }
    func retirePrivateStorage(_ id: UUID) {
        guard !stopped else { return }
        privateParents.retireClaimant(id)
    }
    func privateDownloadsNamespace(storageID: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateDownloadsNamespace? {
        guard !stopped, isReady, activeParents.contains(storageID), let directories else { return nil }
        let current: @MainActor () -> Bool = { [weak self] in
            guard let self, !self.stopped, self.isReady, self.activeParents.contains(storageID) else { return false }
            return validating()
        }
        return directories.privateDownloadsNamespace(storageID, validating: current)
    }
    func privateExtensionsNamespace(storageID: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateExtensionsNamespace? {
        guard !stopped, isReady, activeParents.contains(storageID), let directories else { return nil }
        return directories.privateExtensionsNamespace(storageID, validating: { [weak self] in
            guard let self, self.isReady, self.activeParents.contains(storageID) else { return false }
            return validating()
        })
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        let previous = Array(families.values); families.removeAll(); owners.removeAll()
        previous.forEach { $0.source.invalidate() }
        privateParents.stop(); nativeBindings.removeAll()
    }
}
#endif
