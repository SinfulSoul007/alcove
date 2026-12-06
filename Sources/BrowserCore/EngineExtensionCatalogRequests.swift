import Foundation

@MainActor public final class EngineExtensionCatalogScope<Profile:AnyObject> {
    public let profile:Profile,directory:String
    public let isCurrent:@MainActor()->Bool
    public init?(profile:Profile,directory:String,isCurrent:@escaping @MainActor()->Bool) {
        guard directory.hasPrefix("/"),directory.utf8.count <= 32768,!directory.utf8.contains(0) else {return nil}
        self.profile=profile;self.directory=directory;self.isCurrent=isCurrent
    }
}

/// Native invocation and successful handoff require a live owner immediately;
/// independent asynchronous broker cleanup still runs after owner teardown.
@MainActor public final class EngineExtensionCatalogRequests<Profile:AnyObject> {
    public typealias Scope=EngineExtensionCatalogScope<Profile>
    public typealias Target=EnginePermissionTarget<Scope>
    public typealias Cancel=@MainActor()->Void
    public typealias Completion=@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void
    public typealias Decode=@MainActor(Data,@escaping Completion)->Cancel
    private enum Value:Equatable {
        case catalog(EngineExtensionCatalog),failure(EngineExtensionCatalogFailure)
    }
    private final class Lifetime: @unchecked Sendable {
        private let lock=NSLock()
        private var valid=true
        var isValid:Bool{lock.lock();defer{lock.unlock()};return valid}
        func invalidate(){lock.lock();valid=false;lock.unlock()}
    }
    @MainActor private final class State {
        let lifetime:Lifetime
        var stopped=false
        var callbacks:[String:Completion]=[:]
        init(_ lifetime:Lifetime){self.lifetime=lifetime}
        func resolve(_ id:String,_ reply:Value) {
            guard let callback=callbacks.removeValue(forKey:id) else {return}
            switch reply {
            case .failure(let error):callback(.failure(error))
            case .catalog(let catalog):
                // No external work follows this cached revocation check before
                // the original callback is consumed and receives its result.
                guard lifetime.isValid,!stopped else {callback(.failure(.cancelled));return}
                callback(.success(catalog))
            }
        }
    }
    @MainActor private final class Work {
        var received=false,stopped=false
        private var native:Cancel?,decoder:Cancel?,deadline:Cancel?
        func setNative(_ cancel:@escaping Cancel){if stopped{cancel()}else{native=cancel}}
        func setDecoder(_ cancel:@escaping Cancel){if stopped{cancel()}else{decoder=cancel}}
        func setDeadline(_ cancel:@escaping Cancel){if stopped{cancel()}else{deadline=cancel}}
        func stop() {
            guard !stopped else {return};stopped=true
            let native=native,decoder=decoder,deadline=deadline
            self.native=nil;self.decoder=nil;self.deadline=nil
            deadline?();native?();decoder?()
        }
    }
    private let lifetime:Lifetime,state:State
    private let isReady:@MainActor()->Bool
    private let broker:EngineConsentRequests<Value,Scope>
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let invoke:@MainActor(Scope,@escaping @MainActor(EngineExtensionCatalogReply)->Void)->Cancel?
    private let decode:Decode
    public var pendingCount:Int{state.callbacks.count}
    public init(isReady:@escaping @MainActor()->Bool,
                schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
                startTimeout:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
                invoke:@escaping @MainActor(Scope,@escaping @MainActor(EngineExtensionCatalogReply)->Void)->Cancel?,
                decode:Decode?=nil) {
        let lifetime=Lifetime(),state=State(lifetime)
        self.lifetime=lifetime;self.state=state;self.schedule=schedule;self.startTimeout=startTimeout;self.invoke=invoke
        self.decode=decode ?? {data,complete in EngineExtensionCatalogDecoder.shared.decode(data:data,complete:complete)}
        let ready:@MainActor()->Bool={
            guard lifetime.isValid,!state.stopped else {return false}
            let ready=isReady()
            return ready && lifetime.isValid && !state.stopped
        }
        self.isReady=ready
        broker=EngineConsentRequests(cancellation:.failure(.cancelled),isReady:ready,isAlive:{true},schedule:schedule,
            resolve:{id,result,_ in state.resolve(id,result)})
    }
    deinit{lifetime.invalidate();let broker=broker;Task{@MainActor in broker.stop()}}
    /// Preserve the original caller's revocable authority through the deferred
    /// broker and the transport's final native-dispatch capability check.
    @discardableResult public func load(target:Target,isCurrent:@escaping @MainActor()->Bool,complete:@escaping Completion)->Cancel {
        let current:@MainActor()->Bool={
            guard isCurrent(),target.isCurrent(),isCurrent(),target.surface.isCurrent() else{return false}
            return isCurrent()
        }
        return load(locate:{
            guard isCurrent(),let scope=Scope(profile:target.surface.profile,directory:target.surface.directory,isCurrent:current) else{return nil}
            return Target(surface:scope,isPrivate:target.isPrivate,isCurrent:current,observe:target.observe)
        },complete:complete)
    }
    @discardableResult public func load(locate:@escaping @MainActor()->Target?,complete:@escaping Completion) -> Cancel {
        guard !state.stopped else {schedule{complete(.failure(.unavailable))};return {}}
        guard state.callbacks.count < 64 else {schedule{complete(.failure(.busy))};return {}}
        let id=UUID().uuidString,invoke=invoke,startTimeout=startTimeout,decode=decode,state=state,isReady=isReady
        state.callbacks[id]=complete
        broker.receive(id:id,presentation:{target,answer in
            let work=Work()
            let native=invoke(target.surface){[weak work] reply in
                guard let work,!work.stopped,!work.received else {return};work.received=true
                guard target.surface.isCurrent() else {answer(.failure(.cancelled));return}
                switch reply {
                case .failure(let error):answer(.failure(error))
                case .data(let data):
                    let cancel=decode(data){[weak work] result in
                        guard let work,!work.stopped else {return}
                        switch result {case .success(let catalog):answer(.catalog(catalog));case .failure(let error):answer(.failure(error))}
                    }
                    work.setDecoder(cancel)
                }
            }
            guard let native else {answer(.failure(.unavailable));return{work.stop()}}
            work.setNative(native)
            work.setDeadline(startTimeout{[weak work] in guard work?.stopped == false else {return};answer(.failure(.timedOut))})
            return{work.stop()}
        },locate:{
            guard let target=locate(),!target.isPrivate,
                  let capability=Scope(profile:target.surface.profile,directory:target.surface.directory,isCurrent:{
                      guard !state.stopped,state.callbacks[id] != nil,isReady(),target.isCurrent(),target.surface.isCurrent() else {return false}
                      return isReady() && !state.stopped && state.callbacks[id] != nil
                  }) else {return nil}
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
