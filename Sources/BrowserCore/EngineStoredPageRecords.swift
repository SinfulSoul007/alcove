import Foundation

/// Cache-only owner bookkeeping shared by native page and retirement records.
/// The binding accessor must read the record's current cached value, not native state.
@MainActor public final class EngineStoredPageRecords<Value> {
    private var entries: [UUID: Value] = [:]
    private let binding: @MainActor (Value) -> StoredPageBinding
    public init(binding: @escaping @MainActor (Value) -> StoredPageBinding) { self.binding = binding }
    public subscript(id: UUID) -> Value? {
        get { entries[id] }
        set { entries[id] = newValue }
    }
    public var values: [Value] { Array(entries.values) }
    @discardableResult public func removeValue(forKey id: UUID) -> Value? { entries.removeValue(forKey: id) }
    public func removeAll() { entries.removeAll() }
    /// Remove all matching generations before the caller invalidates any of
    /// their native observations or invokes potentially reentrant completions.
    @discardableResult public func retireOwner(_ ownerID: UUID) -> [Value] {
        var removed: [Value] = []
        for (id, value) in Array(entries) where binding(value).context.ownerID == ownerID {
            if let value = entries.removeValue(forKey: id) { removed.append(value) }
        }
        return removed
    }
}
