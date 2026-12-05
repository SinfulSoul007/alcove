import Foundation

/// A temporary presentation owner for an explicit profile-only engine operation.
@MainActor public final class EngineExtensionProfileConsentOwners<Profile:AnyObject,Surface:AnyObject> {
    public typealias Target=EnginePermissionTarget<Surface>
    public typealias Cancel=@MainActor()->Void
    public typealias Locator=@MainActor()->Target?
    public init(){}
    public func register(profile:Profile,target:Target,kind:EngineExtensionConsentKind,extensionID:String?=nil)->Cancel? {nil}
    public func capture(profile:Profile,request:EngineExtensionConsentRequest)->Locator? {nil}
}
