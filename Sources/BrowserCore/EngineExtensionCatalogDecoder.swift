import Foundation

/// Bounded parsing workers. Queued/finished payloads remain in a cancellable
/// table; dispatch and MainActor callbacks carry only bounded work or identities.
public final class EngineExtensionCatalogDecoder: @unchecked Sendable {
    public typealias Completion=@MainActor(Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>)->Void
    public typealias Cancel=@MainActor()->Void
    public static let shared=EngineExtensionCatalogDecoder()
    private final class Job: @unchecked Sendable {
        let id=UUID(),complete:Completion
        var input:Data?
        var result:Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>?
        init(_ input:Data,_ complete:@escaping Completion){self.input=input;self.complete=complete}
    }
    private let lock=NSLock(),queue=DispatchQueue(label:"Alcove.ExtensionCatalogDecoder",qos:.userInitiated,attributes:.concurrent)
    private let maximumPending:Int,workers:Int
    private let parse:@Sendable(Data)throws->EngineExtensionCatalog
    private var jobs:[UUID:Job]=[:],waiting:[UUID]=[]
    private var running=0
    public init(maximumPending:Int=16,workers:Int=2,parse:@escaping @Sendable(Data)throws->EngineExtensionCatalog = {try EngineExtensionCatalog(data:$0)}) {
        self.maximumPending=max(1,maximumPending);self.workers=max(1,min(workers,self.maximumPending));self.parse=parse
    }
    public var pendingCount:Int {lock.lock();defer{lock.unlock()};return jobs.count}
    @MainActor @discardableResult public func decode(data:Data,complete:@escaping Completion) -> Cancel {
        guard data.count <= EngineExtensionCatalog.maximumReplyBytes else {complete(.failure(.tooLarge));return {}}
        let job=Job(data,complete),id=job.id
        lock.lock()
        guard jobs.count < maximumPending else {lock.unlock();complete(.failure(.busy));return {}}
        jobs[id]=job;waiting.append(id);lock.unlock();pump()
        return {[weak self] in self?.cancel(id)}
    }
    private func cancel(_ id:UUID) {
        lock.lock()
        let job=jobs.removeValue(forKey:id)
        job?.input=nil;job?.result=nil;waiting.removeAll{$0 == id}
        lock.unlock()
    }
    private func pump() {
        var work:[Job]=[]
        lock.lock()
        while running < workers,!waiting.isEmpty {
            let id=waiting.removeFirst()
            guard let job=jobs[id] else {continue}
            running += 1;work.append(job)
        }
        lock.unlock()
        for job in work {queue.async{self.run(job)}}
    }
    private func run(_ job:Job) {
        lock.lock()
        let input=jobs[job.id] === job ? job.input:nil
        job.input=nil
        lock.unlock()
        var result:Result<EngineExtensionCatalog,EngineExtensionCatalogFailure>?
        if let input {
            result=autoreleasepool {
                do{return .success(try parse(input))}
                catch{return .failure(error as? EngineExtensionCatalogFailure ?? .invalidReply)}
            }
        }
        lock.lock()
        let deliver=jobs[job.id] === job && result != nil
        if deliver{job.result=result}
        running -= 1;lock.unlock()
        if deliver {
            let id=job.id
            Task{@MainActor [weak self] in self?.deliver(id)}
        }
        pump()
    }
    @MainActor private func deliver(_ id:UUID) {
        lock.lock()
        let job=jobs.removeValue(forKey:id),result=job?.result
        lock.unlock()
        if let job,let result{job.complete(result)}
    }
}
