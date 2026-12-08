import Foundation

public enum DefaultBrowserRequestFailure:Equatable,Sendable {case unavailable,notConfirmed,requestFailed(String)}
/// App-wide explicit default-handler requests. System mutation stays behind the
/// native adapter; this controller verifies read-back and suppresses duplicates.
@MainActor public final class DefaultBrowserRequest {
    public private(set) var ownedSchemes:Set<String>=[]
    public private(set) var busy=false
    public private(set) var failure:DefaultBrowserRequestFailure?
    public var isDefault:Bool{ownedSchemes==Set(Self.schemes)}
    private static let schemes=["http","https"]
    private let applicationURL:URL?
    private let readSchemes:@MainActor()->Set<String>
    private let request:@MainActor(URL,String)async throws->Void
    private let changed:@MainActor()->Void
    public init(applicationURL:URL?,readSchemes:@escaping @MainActor()->Set<String>,request:@escaping @MainActor(URL,String)async throws->Void,changed:@escaping @MainActor()->Void){self.applicationURL=applicationURL;self.readSchemes=readSchemes;self.request=request;self.changed=changed}
    private func read(){ownedSchemes=readSchemes().intersection(Self.schemes)}
    public func refresh(){
        guard !busy else{return}
        if applicationURL != nil{read()}
        if isDefault{failure=nil}
        changed()
    }
    public func makeDefault() async {
        guard !busy else{return}
        guard let app=applicationURL else{failure = .unavailable;changed();return}
        read()
        guard !isDefault else{failure=nil;changed();return}
        busy=true;failure=nil;changed()
        defer{
            read();busy=false
            if isDefault{failure=nil}else if failure==nil{failure = .notConfirmed}
            changed()
        }
        for scheme in Self.schemes {
            // One macOS consent may update both web schemes. Re-read before
            // requesting another, instead of presenting a redundant prompt.
            guard !readSchemes().contains(scheme) else{continue}
            do{try await request(app,scheme)}catch{failure = .requestFailed(error.localizedDescription);break}
        }
    }
}
