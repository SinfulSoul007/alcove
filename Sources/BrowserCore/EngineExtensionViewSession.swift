import Foundation

/// Owns one hosted resource for an exact source capability. Every external
/// callback may reenter close; no creation result can escape that revocation.
@MainActor public final class EngineExtensionViewSession<Resource:AnyObject> {
    public typealias Cancel=@MainActor()->Void
    private let isCurrent:@MainActor()->Bool
    private let observe:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let create:@MainActor()->Resource?
    private let show:@MainActor(Resource)->Bool
    private let dismiss:@MainActor(Resource)->Void
    private let retire:@MainActor(Resource)->Void
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private var resource:Resource?,observation:Cancel?
    private var started=false,refreshScheduled=false
    public private(set) var isClosed=false
    public init(isCurrent:@escaping @MainActor()->Bool,
                observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
                create:@escaping @MainActor()->Resource?,show:@escaping @MainActor(Resource)->Bool,
                dismiss:@escaping @MainActor(Resource)->Void,retire:@escaping @MainActor(Resource)->Void,
                schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void) {
        self.isCurrent=isCurrent;self.observe=observe;self.create=create;self.show=show
        self.dismiss=dismiss;self.retire=retire;self.schedule=schedule
    }
    private func current()->Bool {
        guard !isClosed else{return false}
        let valid=isCurrent()
        return valid && !isClosed
    }
    public func start() {
        guard !started,!isClosed else{return};started=true
        schedule{[weak self] in self?.open()}
    }
    private func open() {
        guard current() else{close();return}
        let cancel=observe{[weak self] in self?.reconcile()}
        guard !isClosed else{schedule{cancel()};return}
        observation=cancel
        guard current() else{close();return}
        guard let created=create() else{close();return}
        guard current() else{
            // close may already have run while create was returning an orphan.
            cleanup(created,cancel:nil);close();return
        }
        resource=created
        let shown=show(created)
        guard shown,current(),resource === created else{close();return}
    }
    public func reconcile() {
        guard started,!isClosed,!refreshScheduled else{return};refreshScheduled=true
        schedule{[weak self] in
            guard let self else{return};self.refreshScheduled=false
            guard self.current() else{self.close();return}
        }
    }
    public func resourceClosed(){close()}
    public func close() {
        guard !isClosed else{return};isClosed=true
        let resource=resource,observation=observation
        self.resource=nil;self.observation=nil
        cleanup(resource,cancel:observation)
    }
    private func cleanup(_ resource:Resource?,cancel:Cancel?) {
        let dismiss=dismiss,retire=retire
        // Independent of this session, and always off the engine callback stack.
        schedule{cancel?();if let resource{dismiss(resource);retire(resource)}}
    }
    deinit {
        let resource=resource,cancel=observation,dismiss=dismiss,retire=retire,schedule=schedule
        guard resource != nil || cancel != nil else{return}
        Task{@MainActor in schedule{cancel?();if let resource{dismiss(resource);retire(resource)}}}
    }
}
