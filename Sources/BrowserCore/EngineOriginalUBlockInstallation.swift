import Foundation

/// Preparation cannot install or enable code. Only an affirmative review for
/// the original scope advances to publication and the ordinary native loader.
@MainActor public final class EngineOriginalUBlockInstallationSession<Profile:AnyObject> {
    public typealias Scope=EngineExtensionCatalogScope<Profile>
    public typealias Cancel=@MainActor()->Void
    public typealias Completion=EngineExtensionInstallationSession<Profile>.Completion
    public typealias PreparationCompletion=@MainActor(Result<PreparedExtensionPackage,EngineExtensionCatalogFailure>)->Void
    public typealias PublicationCompletion=@MainActor(Result<URL,EngineExtensionCatalogFailure>)->Void
    private enum Phase{case queued,preparing,reviewing,publishing,installing}
    @MainActor private final class Work {
        let complete:Completion
        var phase=Phase.queued,package:PreparedExtensionPackage?,transport:Cancel?,deadline:Cancel?,stopped=false
        init(_ complete:@escaping Completion){self.complete=complete}
        func replace(_ cancel:@escaping Cancel){let old=transport;transport=nil;old?();if stopped{cancel()}else{transport=cancel}}
        func stop(){guard !stopped else{return};stopped=true;let a=transport,b=deadline;transport=nil;deadline=nil;b?();a?();package=nil}
    }
    private let scope:Scope,isReady:@MainActor()->Bool,schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let prepare:@MainActor(@escaping PreparationCompletion)->Cancel
    private let review:@MainActor(PreparedExtensionPackage,@escaping @MainActor(Bool)->Void)->Cancel?
    private let publish:@MainActor(PreparedExtensionPackage,@escaping PublicationCompletion)->Cancel
    private let install:@MainActor(EngineExtensionInstallationCommand,@escaping Completion)->Cancel
    private var pending:Work?
    public private(set) var busy=false
    public init(scope:Scope,isReady:@escaping @MainActor()->Bool,schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
        startTimeout:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
        prepare:@escaping @MainActor(@escaping PreparationCompletion)->Cancel,
        review:@escaping @MainActor(PreparedExtensionPackage,@escaping @MainActor(Bool)->Void)->Cancel?,
        publish:@escaping @MainActor(PreparedExtensionPackage,@escaping PublicationCompletion)->Cancel,
        install:@escaping @MainActor(EngineExtensionInstallationCommand,@escaping Completion)->Cancel){
        self.scope=scope;self.isReady=isReady;self.schedule=schedule;self.startTimeout=startTimeout
        self.prepare=prepare;self.review=review;self.publish=publish;self.install=install
    }
    deinit{let work=pending;Task{@MainActor in work?.stop()}}
    @discardableResult public func begin(complete:@escaping Completion)->Bool {
        guard pending==nil else{return false};let work=Work(complete);pending=work;busy=true
        schedule{[weak self,weak work] in guard let self,let work,self.advance(work,from:.queued,to:.preparing) else{return}
            let deadline=self.startTimeout{[weak self,weak work] in guard let self,let work else{return};self.finish(.failure(.timedOut),work)}
            if work.stopped{deadline();return};work.deadline=deadline
            guard self.current(work) else{self.finish(.failure(.cancelled),work);return}
            work.replace(self.prepare{[weak self,weak work] result in self?.schedule{[weak self,weak work] in guard let self,let work,self.pending===work,work.phase == .preparing else{return}
                switch result{case .failure(let error):self.finish(.failure(error),work)
                case .success(let package):self.present(package,work)}
            }})
        };return true
    }
    public func cancel(){if let work=pending{finish(.failure(.cancelled),work)}}
    private func current(_ work:Work)->Bool {
        guard pending===work,!work.stopped,isReady(),pending===work,!work.stopped,scope.isCurrent() else{return false}
        return pending===work && !work.stopped && isReady() && pending===work && !work.stopped
    }
    private func advance(_ work:Work,from:Phase,to:Phase)->Bool {
        guard pending===work,work.phase==from else{return false}
        guard current(work) else{finish(.failure(.cancelled),work);return false};work.phase=to;return true
    }
    private func present(_ package:PreparedExtensionPackage,_ work:Work){
        guard advance(work,from:.preparing,to:.reviewing) else{return};work.package=package
        guard let cancel=review(package,{[weak self,weak work] accepted in self?.schedule{[weak self,weak work] in
            guard let self,let work,self.pending===work,work.phase == .reviewing else{return}
            guard accepted else{self.finish(.failure(.cancelled),work);return}
            self.publishApproved(work)
        }}) else{finish(.failure(.unavailable),work);return}
        work.replace(cancel)
    }
    private func publishApproved(_ work:Work){
        guard advance(work,from:.reviewing,to:.publishing),let package=work.package else{return}
        work.replace(publish(package,{[weak self,weak work] result in self?.schedule{[weak self,weak work] in
            guard let self,let work,self.pending===work,work.phase == .publishing else{return}
            switch result{case .failure(let error):self.finish(.failure(error),work)
            case .success(let url):self.installPublished(url,work)}
        }}))
    }
    private func installPublished(_ url:URL,_ work:Work){
        guard advance(work,from:.publishing,to:.installing) else{return}
        guard let command=EngineExtensionInstallationCommand(kind:.unpacked,url:url) else{finish(.failure(.invalidReply),work);return}
        work.replace(install(command,{[weak self,weak work] result in self?.schedule{[weak self,weak work] in
            guard let self,let work,self.pending===work,work.phase == .installing else{return}
            self.finish(self.current(work) ? result:.failure(.cancelled),work)
        }}))
    }
    private func finish(_ result:Result<String,EngineExtensionCatalogFailure>,_ work:Work){
        guard pending===work else{return};pending=nil;busy=false;work.stop();work.complete(result)
    }
}
