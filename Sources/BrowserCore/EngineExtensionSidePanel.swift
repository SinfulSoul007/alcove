import Foundation
import CoreFoundation

public struct EngineExtensionSidePanelRequest {
    public let extensionID:String,open:Bool
    public init?(_ payload:[String:Any]){
        guard let id=payload["extensionId"] as? String,id.utf8.count==32,
              id.utf8.allSatisfy({(97...112).contains($0)}),
              let flag=payload["open"] as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID() else{return nil}
        extensionID=id;open=flag.boolValue
    }
}
public enum EngineExtensionSidePanelSizing {
    public static func width(preferred:Double,available:Double)->Double{
        guard available.isFinite else{return 0}
        let maximum=max(0,min(600,available-320)),value=preferred.isFinite ? preferred:360
        return min(maximum,max(240,value))
    }
}
/// The effective per-tab options come from Chromium. A global panel survives a
/// tab/document change when the new active tab resolves to the same resource.
public enum EngineExtensionSidePanelRefresh:Equatable,Sendable {
    case keep,replace(String),close
    public static func decide(currentURL:String,effectiveURL:String?,extensionID:String)->Self {
        guard let value=effectiveURL,let url=EngineExtensionActionState.popupURL(value,extensionID:extensionID) else{return .close}
        return url==currentURL ? .keep:.replace(url)
    }
}
/// Post-admission lookup belongs to the window root. Toolbar controls may be
/// replaced by responsive layout and are not the live panel's source anchor.
@MainActor public struct EngineExtensionSidePanelSourceResolver<Owner:AnyObject,Anchor:AnyObject,Source> {
    private let rootAnchor:@MainActor(Owner)->Anchor?
    private let locate:@MainActor(Owner,Anchor)->Source?
    public init(rootAnchor:@escaping @MainActor(Owner)->Anchor?,locate:@escaping @MainActor(Owner,Anchor)->Source?){self.rootAnchor=rootAnchor;self.locate=locate}
    public func resolve(owner:Owner)->Source?{
        guard let anchor=rootAnchor(owner),let source=locate(owner,anchor),rootAnchor(owner) === anchor else{return nil}
        return source
    }
}
/// Owns one original asynchronous request and its resource. Admission and live
/// display capabilities are supplied separately by the normal-window adapter.
@MainActor public final class EngineExtensionSidePanelSession<Resource:AnyObject> {
    public typealias Current=@MainActor()->Bool
    public typealias Cancel=@MainActor()->Void
    public typealias Completion=@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void
    public private(set) var isClosed=false
    private let extensionID:String,isCurrent:Current,cacheCurrent:Current
    private let observe:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let load:@MainActor(@escaping Current,@escaping Completion)->Cancel
    private let resolveURL:@MainActor(String)->String?
    private let create:@MainActor(String,@escaping Current,@escaping @MainActor()->Void)->Resource?
    private let show:@MainActor(Resource,String)->Bool,dismiss:@MainActor(Resource)->Void,retire:@MainActor(Resource)->Void
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void,closed:@MainActor()->Void
    private var observation:Cancel?,loading:Cancel?,resource:Resource?
    private var started=false,received=false,reconciling=false
    public init(extensionID:String,isCurrent:@escaping Current,cacheCurrent:@escaping Current,
        observe:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,
        load:@escaping @MainActor(@escaping Current,@escaping Completion)->Cancel,
        resolveURL:@escaping @MainActor(String)->String?,
        create:@escaping @MainActor(String,@escaping Current,@escaping @MainActor()->Void)->Resource?,
        show:@escaping @MainActor(Resource,String)->Bool,dismiss:@escaping @MainActor(Resource)->Void,
        retire:@escaping @MainActor(Resource)->Void,schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
        closed:@escaping @MainActor()->Void){
        self.extensionID=extensionID;self.isCurrent=isCurrent;self.cacheCurrent=cacheCurrent;self.observe=observe
        self.load=load;self.resolveURL=resolveURL;self.create=create;self.show=show;self.dismiss=dismiss;self.retire=retire;self.schedule=schedule;self.closed=closed
    }
    private func current()->Bool{guard !isClosed else{return false};let result=isCurrent();return result && !isClosed}
    public func start(){guard !started,!isClosed else{return};started=true;schedule{[weak self] in self?.begin()}}
    private func begin(){
        guard current() else{close();return}
        let cancel=observe{[weak self] in self?.reconcile()}
        guard !isClosed else{schedule{cancel()};return};observation=cancel
        guard current() else{close();return}
        let work=load({[weak self] in self?.current()==true}){[weak self] result in
            guard let self,!self.received else{return};self.received=true
            self.schedule{[weak self] in self?.loaded(result)}
        }
        if isClosed{schedule{work()}}else{loading=work}
    }
    private func loaded(_ result:Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>){
        guard current(),case .success(let catalog)=result,
              let metadata=catalog.entries.first(where:{$0.id==extensionID && $0.enabled && !$0.blockedByPolicy}),
              current(),let value=resolveURL(extensionID),current(),
              let url=EngineExtensionActionState.popupURL(value,extensionID:extensionID) else{close();return}
        let item=create(url,{[weak self] in self?.current()==true},{[weak self] in self?.close()})
        guard let item else{close();return}
        guard current() else{cleanup(item);close();return}
        resource=item
        guard show(item,metadata.name),current(),resource === item else{close();return}
    }
    public func reconcile(){
        guard !isClosed else{return}
        guard cacheCurrent(),!isClosed else{close();return}
        guard !reconciling else{return};reconciling=true
        schedule{[weak self] in guard let self else{return};self.reconciling=false;if !self.current(){self.close()}}
    }
    public func close(){
        guard !isClosed else{return};isClosed=true
        let old=resource,watch=observation,work=loading
        resource=nil;observation=nil;loading=nil
        closed()
        schedule{work?();watch?()}
        if let old{cleanup(old)}
    }
    private func cleanup(_ item:Resource){let dismiss=dismiss,retire=retire;schedule{dismiss(item);retire(item)}}
    deinit{
        let item=resource,watch=observation,work=loading,dismiss=dismiss,retire=retire,schedule=schedule
        Task{@MainActor in schedule{work?();watch?();if let item{dismiss(item);retire(item)}}}
    }
}
