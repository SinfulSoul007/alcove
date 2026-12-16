import Foundation

public enum EngineExtensionInstallationDestination:Sendable {
    case webStore,originalUBlockReleases
    case listing(ExtensionStoreLocation), search(StoreSearch)

    /// A search is always a single path component on the official store.
    /// Pasted links that fail listing validation must not become search terms.
    public struct StoreSearch: Sendable {
        public let url: URL

        fileprivate init?(_ term: String) {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard !term.isEmpty, term.utf8.count <= 512, term != ".", term != "..",
                  !term.hasPrefix("/"), !term.contains("\\"), !term.contains("://"),
                  URLComponents(string: term)?.scheme == nil,
                  let encoded = term.addingPercentEncoding(withAllowedCharacters: allowed),
                  let url = URL(string: ExtensionMarketplace.home.absoluteString + "search/" + encoded) else { return nil }
            self.url = url
        }
    }

    public init?(storeInput: String) {
        let value = storeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 4096, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if value.isEmpty { self = .webStore }
        else if let listing = try? ExtensionStoreLocation(value) { self = .listing(listing) }
        else if let url = URL(string: value), let listing = ExtensionMarketplace.listing(at: url) { self = .listing(listing) }
        else if let search = StoreSearch(value) { self = .search(search) }
        else { return nil }
    }

    public var url:URL {
        switch self {
        case .webStore:return ExtensionMarketplace.home
        case .originalUBlockReleases:return URL(string:"https://github.com/gorhill/uBlock/releases")!
        case .listing(let listing):return listing.url
        case .search(let search):return search.url
        }
    }
}

/// The visible address can be provisional. A toolbar review must agree with
/// the committed document, and must never replace an installed extension.
public enum EngineExtensionStoreListing {
    public static func reviewable(committed: URL, visible: URL, loading: Bool, isPrivate: Bool,
                                  catalog: EngineExtensionCatalog) -> ExtensionStoreLocation? {
        guard !isPrivate, !loading, let listing = ExtensionMarketplace.listing(at: committed),
              ExtensionMarketplace.listing(at: visible) == listing, permitsPackage(listing),
              !catalog.entries.contains(where: { $0.id == listing.id }) else { return nil }
        return listing
    }

    public static func isOriginalUBlock(_ listing: ExtensionStoreLocation) -> Bool {
        listing.id == "cjpalhdlnbpafiamejdnhcphjbkeiagm"
    }

    public static func permitsPackage(_ listing: ExtensionStoreLocation) -> Bool {
        // Original uBlock Origin stays on its reviewed, hash-pinned release path.
        !isOriginalUBlock(listing)
    }
}

/// Ordinary profile installer input, independent of WebKit package storage.
/// Input comes from an explicit local selection or the reviewed store package.
public struct EngineExtensionInstallationCommand:Equatable,Sendable {
    public enum Kind:Sendable {case unpacked,crx}
    public let kind:Kind,path:String
    public init?(kind:Kind,url:URL){
        guard url.isFileURL,(url.host ?? "").isEmpty || url.host=="localhost",
              url.query==nil,url.fragment==nil,
              let encoded=URLComponents(url:url,resolvingAgainstBaseURL:false)?.percentEncodedPath,
              let decoded=encoded.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where:{$0.properties.generalCategory == .control}) else{return nil}
        let path=url.path
        guard path.hasPrefix("/"),path != "/",path.utf8.count<=32768,
              !path.unicodeScalars.contains(where:{$0.properties.generalCategory == .control}),
              kind != .crx || url.pathExtension.lowercased()=="crx" else{return nil}
        self.kind=kind;self.path=path
    }
    public var argumentsJSON:String {
        let data=try! JSONSerialization.data(withJSONObject:["path":path],options:.sortedKeys)
        return String(data:data,encoding:.utf8)!
    }
    public static func installedID(from data:Data)throws->String {
        guard data.count<=32768,let row=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{throw EngineExtensionCatalogFailure.invalidReply}
        if let value=row["error"] {
            guard let error=value as? String,!error.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,error.utf8.count<=16384,
                  !error.unicodeScalars.contains(where:{$0.properties.generalCategory == .control && ![9,10,13].contains($0.value)}) else{throw EngineExtensionCatalogFailure.invalidReply}
            throw EngineExtensionCatalogFailure.engine(error)
        }
        guard let id=row["id"] as? String,id.utf8.count==32,id.utf8.allSatisfy({(97...112).contains($0)}) else{throw EngineExtensionCatalogFailure.invalidReply}
        return id
    }
}

/// One explicit operation, with no optimistic registry edits or side-effect
/// retries. Cancellation retires the reply; it does not promise engine rollback.
@MainActor public final class EngineExtensionInstallationSession<Profile:AnyObject> {
    public typealias Scope=EngineExtensionCatalogScope<Profile>
    public typealias Cancel=@MainActor()->Void
    public typealias Completion=@MainActor(Result<String,EngineExtensionCatalogFailure>)->Void
    @MainActor private final class Work {
        let command:EngineExtensionInstallationCommand,complete:Completion
        var stopped=false,transport:Cancel?,deadline:Cancel?
        init(_ command:EngineExtensionInstallationCommand,complete:@escaping Completion){self.command=command;self.complete=complete}
        func setTransport(_ cancel:@escaping Cancel){if stopped{cancel()}else{transport=cancel}}
        func setDeadline(_ cancel:@escaping Cancel){if stopped{cancel()}else{deadline=cancel}}
        func stop(){guard !stopped else{return};stopped=true;let a=transport,b=deadline;transport=nil;deadline=nil;b?();a?()}
    }
    public private(set) var busy=false
    private let scope:Scope,isReady:@MainActor()->Bool
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let startTimeout:@MainActor(@escaping @MainActor()->Void)->Cancel
    private let invoke:@MainActor(Scope,EngineExtensionInstallationCommand,@escaping @MainActor()->Bool,@escaping Completion)->Cancel
    private var pending:Work?
    public init(scope:Scope,isReady:@escaping @MainActor()->Bool,schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,startTimeout:@escaping @MainActor(@escaping @MainActor()->Void)->Cancel,invoke:@escaping @MainActor(Scope,EngineExtensionInstallationCommand,@escaping @MainActor()->Bool,@escaping Completion)->Cancel){
        self.scope=scope;self.isReady=isReady;self.schedule=schedule;self.startTimeout=startTimeout;self.invoke=invoke
    }
    deinit{let work=pending;Task{@MainActor in work?.stop()}}
    @discardableResult public func install(_ command:EngineExtensionInstallationCommand,complete:@escaping Completion)->Bool {
        guard pending==nil else{return false}
        let work=Work(command,complete:complete);pending=work;busy=true
        schedule{[weak self,weak work] in guard let self,let work else{return};self.dispatch(work)}
        return true
    }
    public func cancel(){if let work=pending{finish(.failure(.cancelled),work:work)}}
    private func current(_ work:Work)->Bool {
        guard pending===work,!work.stopped,isReady(),pending===work,!work.stopped,scope.isCurrent() else{return false}
        guard pending===work,!work.stopped,isReady() else{return false}
        return pending===work && !work.stopped
    }
    private func dispatch(_ work:Work){
        guard pending===work else{return}
        guard current(work) else{finish(.failure(.cancelled),work:work);return}
        work.setDeadline(startTimeout{[weak self,weak work] in guard let self,let work else{return};self.finish(.failure(.timedOut),work:work)})
        guard current(work) else{finish(.failure(.cancelled),work:work);return}
        let gate:@MainActor()->Bool = {[weak self,weak work] in guard let self,let work else{return false};return self.current(work)}
        let cancel=invoke(scope,work.command,gate){[weak self,weak work] result in
            guard let self,let work,self.pending===work else{return}
            self.finish(self.current(work) ? result:.failure(.cancelled),work:work)
        }
        work.setTransport(cancel)
    }
    private func finish(_ result:Result<String,EngineExtensionCatalogFailure>,work:Work){
        guard pending===work else{return};pending=nil;busy=false;work.stop();work.complete(result)
    }
}
