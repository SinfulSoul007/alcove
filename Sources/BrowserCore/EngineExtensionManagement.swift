import Foundation
import CoreFoundation

/// Only these fixed native operations can be requested by the installed manager.
public enum EngineExtensionManagementCommand:Equatable,Sendable {
    case setEnabled(String,Bool),setPinned(String,Bool),setUserScripts(String,Bool),reload(String),uninstall(String)
    public var extensionID:String {switch self{case .setEnabled(let id,_),.setPinned(let id,_),.setUserScripts(let id,_),.reload(let id),.uninstall(let id):return id}}
    public var argumentsJSON:String? {
        let id=extensionID
        guard id.utf8.count==32,id.utf8.allSatisfy({(97...112).contains($0)}) else{return nil}
        var args:[String:Any]=["id":id]
        switch self{case .setEnabled(_,let value):args["enabled"]=value;case .setPinned(_,let value):args["options"]=["pinned":value];case .setUserScripts(_,let value):args["options"]=["userScripts":value];case .reload,.uninstall:break}
        guard let data=try? JSONSerialization.data(withJSONObject:args,options:.sortedKeys) else{return nil}
        return String(data:data,encoding:.utf8)
    }
    public func canApply(to entry:EngineExtensionCatalogEntry)->Bool {
        guard extensionID==entry.id,!entry.blockedByPolicy else{return false}
        if case .setPinned=self{return true}
        if case .setUserScripts=self{return entry.mayModify && entry.userScriptsAvailable}
        return entry.mayModify
    }
    public static func validateAcknowledgement(_ data:Data) throws {
        guard data.count<=32768,let row=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{throw EngineExtensionCatalogFailure.invalidReply}
        if let error=row["error"] {
            guard let text=error as? String,!text.isEmpty,text.utf8.count<=16384,
                  !text.unicodeScalars.contains(where:{$0.properties.generalCategory == .control && ![9,10,13].contains($0.value)}) else{throw EngineExtensionCatalogFailure.invalidReply}
            throw EngineExtensionCatalogFailure.engine(text)
        }
        guard let ok=row["ok"] as? NSNumber,CFGetTypeID(ok)==CFBooleanGetTypeID(),ok.boolValue else{throw EngineExtensionCatalogFailure.invalidReply}
    }
}

/// One original normal profile, one outstanding transaction, and no side-effect
/// retries. The snapshot changes only after a fresh actual registry response.
@MainActor public final class EngineExtensionManagementSession<Profile:AnyObject> {
    public typealias Scope=EngineExtensionCatalogScope<Profile>
    public typealias Cancel=@MainActor()->Void
    public typealias CatalogCompletion=@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void
    public typealias MutationCompletion=@MainActor(Result<Void,EngineExtensionCatalogFailure>)->Void
    private enum Operation {case load,mutation(EngineExtensionManagementCommand)}
    @MainActor private final class Work {
        let operation:Operation
        var stopped=false
        var transport:Cancel?,deadline:Cancel?
        init(_ operation:Operation){self.operation=operation}
        func setTransport(_ cancel:@escaping Cancel){if stopped{cancel()}else{transport=cancel}}
        func setDeadline(_ cancel:@escaping Cancel){if stopped{cancel()}else{deadline=cancel}}
        func stop(){guard !stopped else{return};stopped=true;let a=transport,b=deadline;transport=nil;deadline=nil;b?();a?()}
    }
    public let scope:Scope
    public private(set) var catalog:EngineExtensionCatalog?
    public private(set) var busy=false,error:EngineExtensionCatalogFailure?,isClosed=false
    private let isReady:@MainActor()->Bool,schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let load:@MainActor(Scope,@escaping @MainActor()->Bool,@escaping CatalogCompletion)->Cancel
    private let mutate:@MainActor(Scope,EngineExtensionManagementCommand,@escaping @MainActor()->Bool,@escaping MutationCompletion)->Cancel
    private let changed:@MainActor()->Void
    private var pending:Work?
    public init(scope:Scope,isReady:@escaping @MainActor()->Bool,schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
                startTimeout:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
                load:@escaping @MainActor(Scope,@escaping @MainActor()->Bool,@escaping CatalogCompletion)->Cancel,
                mutate:@escaping @MainActor(Scope,EngineExtensionManagementCommand,@escaping @MainActor()->Bool,@escaping MutationCompletion)->Cancel,
                changed:@escaping @MainActor()->Void) {
        self.scope=scope;self.isReady=isReady;self.schedule=schedule;self.startTimeout=startTimeout;self.load=load;self.mutate=mutate;self.changed=changed
    }
    deinit{let work=pending;Task{@MainActor in work?.stop()}}
    public func refresh(){guard !isClosed,!busy else{return};begin(.load)}
    public func perform(_ command:EngineExtensionManagementCommand){
        guard !isClosed,!busy else{return}
        guard command.argumentsJSON != nil,let entry=catalog?.entries.first(where:{$0.id==command.extensionID}) else{error = .invalidReply;changed();return}
        if case .setUserScripts=command,!entry.userScriptsAvailable {
            error = .engine("User scripts are unavailable for this extension.");changed();return
        }
        guard command.canApply(to:entry) else{error = .engine("This extension is managed by policy and cannot be changed.");changed();return}
        begin(.mutation(command))
    }
    public func close(){
        guard !isClosed else{return};isClosed=true;let old=pending;pending=nil;busy=false;catalog=nil;old?.stop();changed()
    }
    private func begin(_ operation:Operation){
        let work=Work(operation);pending=work;busy=true;error=nil;changed();enqueue(work)
    }
    private func enqueue(_ work:Work){
        guard pending===work,!isClosed else{return}
        schedule{[weak self,weak work] in guard let self,let work else{return};self.dispatch(work)}
    }
    private func current(_ work:Work)->Bool {
        guard !isClosed,pending===work,!work.stopped,isReady(),!isClosed,pending===work,scope.isCurrent() else{return false}
        return !isClosed && pending===work && !work.stopped
    }
    private func requireCurrent(_ work:Work)->Bool {
        if current(work){return true}
        if pending===work{close()};return false
    }
    private func dispatch(_ work:Work){
        guard requireCurrent(work) else{return}
        work.setDeadline(startTimeout{[weak self,weak work] in guard let self,let work,self.pending===work else{return};self.fail(.timedOut,work:work)})
        guard requireCurrent(work) else{return}
        let gate:@MainActor()->Bool = {[weak self,weak work] in guard let self,let work else{return false};return self.current(work)}
        let cancel:Cancel
        switch work.operation {
        case .load:cancel=load(scope,gate){[weak self,weak work] result in
            guard let self,let work,self.requireCurrent(work) else{return}
            switch result{case .success(let catalog):self.catalog=catalog;self.finish(work);case .failure(let error):self.fail(error,work:work)}
        }
        case .mutation(let command):cancel=mutate(scope,command,gate){[weak self,weak work] result in
            guard let self,let work,self.requireCurrent(work) else{return}
            switch result {
            case .failure(let error):self.fail(error,work:work)
            case .success:
                // Install the next work identity before releasing any external
                // cancellation handles, which may synchronously call us back.
                let next=Work(.load);self.pending=next;self.error=nil
                work.stop();self.changed();self.enqueue(next)
            }
        }
        }
        work.setTransport(cancel)
    }
    private func fail(_ error:EngineExtensionCatalogFailure,work:Work){guard pending===work,!isClosed else{return};self.error=error;finish(work)}
    private func finish(_ work:Work){guard pending===work,!isClosed else{return};pending=nil;busy=false;work.stop();changed()}
}

/// Callback-safe authority history for one profile manager.
@MainActor public final class EngineExtensionManagementLifetime {
    private let cachedCurrent:@MainActor()->Bool
    public init(cachedCurrent:@escaping @MainActor()->Bool){self.cachedCurrent=cachedCurrent}
    private var revoked=false
    public func invalidate(){revoked=true}
    /// Called synchronously by lifecycle observers: reads host caches only.
    public func authorityChanged(){if !cachedCurrent(){revoked=true}}
    public func isCurrent(_ validate:@MainActor()->Bool)->Bool {
        authorityChanged();guard !revoked else{return false}
        guard validate() else{invalidate();return false}
        authorityChanged();return !revoked
    }
}
