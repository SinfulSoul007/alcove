import Foundation

/// A temporary presentation owner for an explicit profile-only engine operation.
/// The SDK provides no originating URL or service token for a nil-tab prompt.
/// Such a prompt can consume only one owner held by the exact original profile;
/// it never searches for the focused window, and still requires native consent.
@MainActor public final class EngineExtensionProfileConsentOwners<Profile:AnyObject,Surface:AnyObject> {
    public typealias Target=EnginePermissionTarget<Surface>
    public typealias Cancel=@MainActor()->Void
    public typealias Locator=@MainActor()->Target?
    @MainActor private final class Owner {
        weak var profile:Profile?
        let kind:EngineExtensionConsentKind,extensionID:String?
        var target:Target?,active=true,requestID:String?,observers:[UUID:@MainActor()->Void]=[:]
        init(profile:Profile,target:Target,kind:EngineExtensionConsentKind,extensionID:String?){self.profile=profile;self.target=target;self.kind=kind;self.extensionID=extensionID}
        func revoke(){
            guard active else{return};active=false;target=nil
            let callbacks=Array(observers.values);observers.removeAll()
            for callback in callbacks{callback()}
        }
    }
    private var owners:[ObjectIdentifier:Owner]=[:]
    public init(){}
    deinit{let old=Array(owners.values);Task{@MainActor in for owner in old{owner.revoke()}}}
    /// Register only while a user-invoked native operation is outstanding. Its
    /// cancellation handle must be retired on completion, timeout and teardown.
    public func register(profile:Profile,target:Target,kind:EngineExtensionConsentKind,extensionID:String?=nil)->Cancel? {
        guard !target.isPrivate,let name=target.profileName,!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              name.utf8.count<=1024,!name.unicodeScalars.contains(where:{$0.properties.generalCategory == .control}),
              extensionID.map({$0.utf8.count==32 && $0.utf8.allSatisfy({(97...112).contains($0)})}) ?? (kind == .install) else{return nil}
        let key=ObjectIdentifier(profile)
        if let old=owners[key],old.profile==nil{owners.removeValue(forKey:key);old.revoke()}
        guard owners[key]==nil else{return nil}
        let owner=Owner(profile:profile,target:target,kind:kind,extensionID:extensionID);owners[key]=owner
        guard target.isCurrent(),owners[key]===owner,owner.active else{remove(owner,key:key);return nil}
        return{[weak self] in self?.remove(owner,key:key)}
    }
    /// Callback-safe capture: object identity and immutable request fields only.
    /// Window/native getters and target validation happen in the returned locator.
    public func capture(profile:Profile,request:EngineExtensionConsentRequest)->Locator? {
        let key=ObjectIdentifier(profile)
        guard let owner=owners[key],owner.active,owner.profile === profile,owner.kind==request.kind,
              owner.extensionID.map({$0==request.extensionID}) ?? true,
              owner.requestID==nil || owner.requestID==request.requestID else{return nil}
        owner.requestID=request.requestID
        return{[weak self,weak owner] in
            guard let self,let owner,self.current(owner,key:key),let original=owner.target else{return nil}
            let current:@MainActor()->Bool = {[weak self,weak owner] in
                guard let self,let owner,self.current(owner,key:key),original.isCurrent() else{return false}
                return self.current(owner,key:key)
            }
            guard current() else{return nil}
            return Target(surface:original.surface,isPrivate:false,profileName:original.profileName,isCurrent:current,
                canPresent:{current() && original.canPresent()},observe:{[weak self,weak owner] changed in
                    guard let self,let owner,self.current(owner,key:key) else{changed();return {}}
                    let id=UUID();owner.observers[id]=changed
                    let cancel=original.observe(changed)
                    if !self.current(owner,key:key){owner.observers.removeValue(forKey:id);cancel();changed();return {}}
                    return{[weak owner] in owner?.observers.removeValue(forKey:id);cancel()}
                })
        }
    }
    private func current(_ owner:Owner,key:ObjectIdentifier)->Bool{owner.active && owner.profile != nil && owners[key]===owner}
    private func remove(_ owner:Owner,key:ObjectIdentifier){guard owners[key]===owner else{return};owners.removeValue(forKey:key);owner.revoke()}
}
