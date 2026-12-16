import Foundation
import Darwin

/// One process-wide namespace for opaque native contexts. The C callback never
/// dereferences an allocated Swift object. Tokens are not reused after retirement.
public final class EngineServiceReplyTokens: @unchecked Sendable {
    public typealias Handler=@Sendable(Result<Data,EngineExtensionCatalogFailure>)->Void
    public static let shared=EngineServiceReplyTokens()
    private let lock=NSLock()
    private var next:UInt=1
    private var handlers:[UInt:Handler]=[:]
    private init(){}
    public var pendingCount:Int {lock.lock();defer{lock.unlock()};return handlers.count}
    public func register(_ handler:@escaping Handler) -> UInt? {
        lock.lock();defer{lock.unlock()}
        let (following,overflow)=next.addingReportingOverflow(1)
        guard handlers.count < 64,!overflow else {return nil}
        let id=next;next=following;handlers[id]=handler;return id
    }
    public func take(_ id:UInt) -> Handler? {lock.lock();defer{lock.unlock()};return handlers.removeValue(forKey:id)}
    public func cancel(_ id:UInt){_ = take(id)}
    public func receive(_ id:UInt,bytes:UnsafePointer<CChar>?) {
        // Consume before inspecting bytes: duplicates and retired callbacks need
        // neither a live allocation at context nor a retained response buffer.
        guard let handler=take(id) else {return}
        guard let bytes else {handler(.failure(.invalidReply));return}
        let length=strnlen(bytes,EngineExtensionCatalog.maximumReplyBytes+1)
        guard length <= EngineExtensionCatalog.maximumReplyBytes else {handler(.failure(.tooLarge));return}
        guard length > 0 else {handler(.failure(.invalidReply));return}
        handler(.success(Data(bytes:bytes,count:length)))
    }
}
