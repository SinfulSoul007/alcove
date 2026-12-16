import Foundation

/// Extension authority for one fresh transient parent directory.
@MainActor public final class EnginePrivateExtensionsNamespace {
    public let storageID: UUID
    public let directory: String
    private let ownerCurrent: @MainActor () -> Bool
    private let validateDirectory: @MainActor () -> Bool
    private var revoked = false

    init(storageID: UUID, directory: String, ownerCurrent: @escaping @MainActor () -> Bool,
         validateDirectory: @escaping @MainActor () -> Bool) {
        self.storageID = storageID
        self.directory = directory
        self.ownerCurrent = ownerCurrent
        self.validateDirectory = validateDirectory
    }

    /// Uses cached ownership only, including during native event delivery.
    public func isOwnerCurrent() -> Bool {
        guard !revoked, ownerCurrent() else { revoked = true; return false }
        return !revoked
    }

    public func isCurrent() -> Bool {
        guard !EngineNativeEvents.isDelivering, isOwnerCurrent() else { return false }
        guard validateDirectory() else { revoked = true; return false }
        return isOwnerCurrent()
    }
}

@MainActor public final class EnginePrivateExtensionsScope<Profile: EngineProfileObject> {
    public let profile: Profile
    public let parent: Profile
    public let storageID: UUID
    public let directory: String
    public let namespace: EnginePrivateExtensionsNamespace
    public let parentScope: EngineExtensionCatalogScope<Profile>
    public let isOwnerCurrent: @MainActor () -> Bool
    public let isCurrent: @MainActor () -> Bool

    init(profile: Profile, parent: Profile, namespace: EnginePrivateExtensionsNamespace,
         parentScope: EngineExtensionCatalogScope<Profile>, isOwnerCurrent: @escaping @MainActor () -> Bool,
         isCurrent: @escaping @MainActor () -> Bool) {
        self.profile = profile
        self.parent = parent
        self.storageID = namespace.storageID
        self.directory = namespace.directory
        self.namespace = namespace
        self.parentScope = parentScope
        self.isOwnerCurrent = isOwnerCurrent
        self.isCurrent = isCurrent
    }
}
