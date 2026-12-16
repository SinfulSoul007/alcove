import Foundation

/// Authority for one fresh, reserved private-parent directory. A private group
/// may include borrowed engine windows; it never includes an ordinary account.
/// Only the transient-directory owner can mint this capability.
@MainActor public final class EnginePrivateDownloadsNamespace {
    public let storageID:UUID,directory:String
    private let validate:@MainActor()->Bool
    private let ownerCurrent:@MainActor()->Bool
    init(storageID:UUID,directory:String,ownerCurrent:@escaping @MainActor()->Bool,validate:@escaping @MainActor()->Bool) {
        self.storageID=storageID;self.directory=directory;self.ownerCurrent=ownerCurrent;self.validate=validate
    }
    /// Caller-supplied ownership predicate only; no filesystem or SDK getters.
    public func isOwnerCurrent()->Bool {ownerCurrent()}
    public func isCurrent()->Bool { !EngineNativeEvents.isDelivering && validate() }
}

@MainActor public final class EngineDownloadsScope<Profile:EngineProfileObject> {
    public let profile:Profile,parent:Profile
    public let storageID:UUID,directory:String,isPrivate:Bool
    public let privateNamespace:EnginePrivateDownloadsNamespace?
    public let isCurrent:@MainActor()->Bool
    init(profile:Profile,parent:Profile,storageID:UUID,directory:String,isPrivate:Bool,
         privateNamespace:EnginePrivateDownloadsNamespace?,isCurrent:@escaping @MainActor()->Bool) {
        self.profile=profile;self.parent=parent;self.storageID=storageID;self.directory=directory
        self.isPrivate=isPrivate;self.privateNamespace=privateNamespace;self.isCurrent=isCurrent
    }
}
