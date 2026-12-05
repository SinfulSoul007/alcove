import Foundation

@MainActor public final class EngineExtensionCatalogScope<Profile:AnyObject> {
    public let profile:Profile,directory:String
    public let isCurrent:@MainActor()->Bool
    public init?(profile:Profile,directory:String,isCurrent:@escaping @MainActor()->Bool) {
        guard directory.hasPrefix("/"),directory.utf8.count <= 32768,!directory.utf8.contains(0) else {return nil}
        self.profile=profile;self.directory=directory;self.isCurrent=isCurrent
    }
}

/// The shared broker's resolver completes host UI work, not an engine request.
/// Engine readiness and the exact target still gate native work/successful data.
@MainActor public final class EngineExtensionCatalogRequests<Profile:AnyObject> {
    public typealias Scope=EngineExtensionCatalogScope<Profile>
    public typealias Target=EnginePermissionTarget<Scope>
    public typealias Cancel=@MainActor()->Void
    public typealias Completion=@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void
    @MainActor private final class State {
        var stopped=false
        var callbacks:[String:Completion]=[:]
        func resolve(_ id:String,_ reply:EngineExtensionCatalogReply) {
            guard let callback=callbacks.removeValue(forKey:id) else {return}
            switch reply {
            case .failure(let error):callback(.failure(error))
            case .data(let data):
                do {callback(.success(try EngineExtensionCatalog(data:data)))}
                catch {callback(.failure(error as? EngineExtensionCatalogFailure ?? .invalidReply))}
            }
        }
    }
    private let isReady:@MainActor()->Bool
    private let state:State
    private let broker:EngineConsentRequests<EngineExtensionCatalogReply,Scope>
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let invoke:@MainActor(Scope,@escaping @MainActor(EngineExtensionCatalogReply)->Void)->Cancel?
    public var pendingCount:Int {state.callbacks.count}
    public init(isReady:@escaping @MainActor()->Bool,
                schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
                startTimeout:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
                invoke:@escaping @MainActor(Scope,@escaping @MainActor(EngineExtensionCatalogReply)->Void)->Cancel?) {
        let state=State();self.state=state;self.isReady=isReady;self.schedule=schedule;self.startTimeout=startTimeout;self.invoke=invoke
        broker=EngineConsentRequests(cancellation:.failure(.cancelled),isReady:isReady,isAlive:{true},schedule:schedule,
            resolve:{id,result,_ in state.resolve(id,result)})
    }
    deinit {let broker=broker;Task{@MainActor in broker.stop()}}
    @discardableResult public func load(locate:@escaping @MainActor()->Target?,complete:@escaping Completion) -> Cancel {
        guard !state.stopped else {schedule{complete(.failure(.unavailable))};return {}}
        guard state.callbacks.count < 64 else {schedule{complete(.failure(.busy))};return {}}
        let id=UUID().uuidString,invoke=invoke,startTimeout=startTimeout,state=state,isReady=isReady
        state.callbacks[id]=complete
        broker.receive(id:id,presentation:{target,answer in
            guard let cancel=invoke(target.surface,answer) else {answer(.failure(.unavailable));return {}}
            let deadline=startTimeout{answer(.failure(.timedOut))}
            return {deadline();cancel()}
        },locate:{
            guard let target=locate(),!target.isPrivate,
                  let capability=Scope(profile:target.surface.profile,directory:target.surface.directory,isCurrent:{
                      guard !state.stopped,state.callbacks[id] != nil,isReady(),target.isCurrent(),target.surface.isCurrent() else {return false}
                      // Scope checks may reenter cancellation. Finish with only
                      // cached readiness and this original host-query identity.
                      return isReady() && !state.stopped && state.callbacks[id] != nil
                  }) else {return nil}
            // These are independent metadata reads, not window sheets. A fresh
            // surface starts every accepted query's own deadline without waiting
            // for a different request or attached website-permission sheet.
            return Target(surface:capability,isPrivate:false,isCurrent:capability.isCurrent,observe:target.observe)
        })
        let broker=broker,schedule=schedule
        return {
            guard let callback=state.callbacks.removeValue(forKey:id) else {return}
            broker.dismiss(id);schedule{callback(.failure(.cancelled))}
        }
    }
    public func reconcile(){broker.reconcile()}
    public func stop(){guard !state.stopped else {return};state.stopped=true;broker.stop()}
}
