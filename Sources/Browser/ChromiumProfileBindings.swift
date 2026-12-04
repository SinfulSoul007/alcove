#if canImport(ArdiaCore)
import Foundation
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
    private var activeParents: Set<UUID> = [], retiredParents: Set<UUID> = []
    private var stopped = false
    init(runtime: ChromiumApplicationRuntime) {
        self.runtime = runtime
        directories = try? EngineTransientProfileDirectories(root: runtime.application.root)
    }
    var isReady: Bool { !stopped && runtime.application.engineIsReady }
    var isAlive: Bool { !stopped && runtime.application.engineIsAlive }
    var reservedPrivateStorage: Set<UUID> { activeParents.union(retiredParents) }
    func observe(_ callback: @escaping @MainActor () -> Void) -> UUID { runtime.application.observe(callback) }
    func removeObserver(_ id: UUID) { runtime.application.removeObserver(id) }
    func publishStorage(_ ids: Set<UUID>) throws {
        guard isAlive else { throw BrowserPageSourceError.unavailable }
        try runtime.application.setRegisteredStorage(ids)
    }
    func windowState(ownerID: UUID, isPrivate: Bool) -> BrowserProfileWindowState {
        guard isAlive, let window = runtime.application.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == isPrivate }) else { return .unavailable }
        switch window.phase { case .open: return .open; case .closing: return .closing; case .closed: return .closed; case .stopped: return .unavailable }
    }
    func bind(_ binding: EngineWindowBinding, ownerID: UUID) async throws {
        guard isReady, !EngineNativeEvents.isDelivering,
              let window = runtime.application.windows.first(where: { $0.pageBackendOwnerID == ownerID && $0.isPrivate == binding.key.isPrivate }),
              window.phase == .open else { throw BrowserPageSourceError.unavailable }
        if binding.key.isPrivate {
            guard activeParents.contains(binding.key.storageID), let directories else { throw BrowserPageSourceError.wrongScope }
            try directories.validate(binding.key.storageID)
        } else {
            guard binding.key.storageID == binding.profileID, !reservedPrivateStorage.contains(binding.key.storageID) else { throw BrowserPageSourceError.wrongScope }
        }
        try await window.bind(binding)
        try Task.checkCancellation()
        guard isReady, runtime.application.windows.contains(where: { $0 === window }), window.phase == .open else { throw BrowserPageSourceError.unavailable }
        if binding.key.isPrivate {
            guard activeParents.contains(binding.key.storageID), let directories else { throw BrowserPageSourceError.wrongScope }
            try directories.validate(binding.key.storageID)
        }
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
        guard let owner = owners.removeValue(forKey: ownerID), let family = families[owner.scope] else { return }
        family.owners.remove(ownerID)
        family.source.retireOwner(ownerID)
        if family.owners.isEmpty {
            families.removeValue(forKey: owner.scope); family.source.invalidate()
        }
    }
    func reservePrivateStorage(excluding: Set<UUID>) throws -> UUID {
        guard isReady, !EngineNativeEvents.isDelivering, let directories else { throw BrowserPageSourceError.unavailable }
        for id in retiredParents.sorted(by: { $0.uuidString < $1.uuidString }) where !excluding.contains(id) {
            do {
                try directories.validate(id)
                _ = try runtime.application.evictStorage(id)
                guard isReady else { throw BrowserPageSourceError.unavailable }
                try directories.validate(id)
                retiredParents.remove(id); activeParents.insert(id); return id
            } catch {
                // A pending acquisition, lease or undestroyed OTR context keeps
                // this reservation unavailable. Another parent stays isolated.
                guard isReady else { throw error }
            }
        }
        let id = try directories.claim(excluding: excluding.union(reservedPrivateStorage))
        activeParents.insert(id); return id
    }
    func retirePrivateStorage(_ id: UUID) {
        guard !stopped, activeParents.remove(id) != nil else { return }
        retiredParents.insert(id)
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        let previous = Array(families.values); families.removeAll(); owners.removeAll()
        previous.forEach { $0.source.invalidate() }
        activeParents.removeAll(); retiredParents.removeAll()
    }
}
#endif
