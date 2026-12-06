import Foundation

/// Bookkeeping for fresh private groups, their original claimant, and exact
/// native children captured before deferred UI registration. No SDK calls.
@MainActor public final class EnginePrivateParentOwnership {
    public private(set) var activeStorage: Set<UUID> = []
    public private(set) var retiredStorage: Set<UUID> = []
    public var pendingStorage: Set<UUID> { Set(pending.compactMap { borrowers[$0] }) }
    private var claimants: Set<UUID> = []
    private var borrowers: [UUID: UUID] = [:]
    private var pending: Set<UUID> = []
    private var stopped = false
    public var reservedStorage: Set<UUID> { activeStorage.union(retiredStorage) }
    public init() {}
    public func registerFresh(_ storageID: UUID) {
        guard !stopped, !reservedStorage.contains(storageID), storageID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { return }
        activeStorage.insert(storageID); claimants.insert(storageID)
    }
    /// Only the adapter holding an exact known native profile may call this.
    /// Rejoining its retired-but-still-held group is not allocating a new group.
    @discardableResult public func retainCaptured(_ storageID: UUID, ownerID: UUID) -> Bool {
        guard !stopped, reservedStorage.contains(storageID), borrowers[ownerID] == nil else { return false }
        retiredStorage.remove(storageID); activeStorage.insert(storageID)
        borrowers[ownerID] = storageID; pending.insert(ownerID); return true
    }
    @discardableResult public func adopt(_ storageID: UUID, ownerID: UUID) -> Bool {
        guard !stopped, activeStorage.contains(storageID), borrowers[ownerID] == nil else { return false }
        borrowers[ownerID] = storageID; return true
    }
    public func retireClaimant(_ storageID: UUID) {
        guard !stopped, activeStorage.contains(storageID) else { return }
        claimants.remove(storageID); retireIfUnowned(storageID)
    }
    public func release(ownerID: UUID) {
        pending.remove(ownerID)
        guard let storage = borrowers.removeValue(forKey: ownerID) else { return }
        retireIfUnowned(storage)
    }
    private func retireIfUnowned(_ storageID: UUID) {
        guard !claimants.contains(storageID), !borrowers.values.contains(storageID), activeStorage.remove(storageID) != nil else { return }
        retiredStorage.insert(storageID)
    }
    public func stop() {
        stopped = true; activeStorage.removeAll(); retiredStorage.removeAll()
        claimants.removeAll(); borrowers.removeAll(); pending.removeAll()
    }
}
