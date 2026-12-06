import Foundation
import CoreFoundation

public enum EngineDownloadsFailure: Error, Equatable, Sendable {
    case unavailable, invalidReply, cancelled, privateScopeUnavailable, timedOut
    case engine(String)
}
public enum EngineDownloadCommand: String, Equatable, Sendable { case cancel, pause, resume, keep }
public enum EngineDownloadsRequest: Equatable, Sendable { case list, command(id:String,command:EngineDownloadCommand) }
public enum EngineDownloadState: String, Equatable, Sendable { case downloading, finished, cancelled, failed }

/// Rows retain their explicit native scope flag. Native paths and source URLs
/// never become navigation or Open authority. No private context is inferred.
public struct EngineDownloadEntry: Equatable, Sendable, Identifiable {
    public let id:String, filename:String, path:String
    public let state:EngineDownloadState
    public let received:Double, total:Double?, speed:Double
    public let paused:Bool, dangerous:Bool,isPrivate:Bool
    public let error:String?
    public var progress:Double? {total.map{min(1,max(0,received/$0))}}
    public var canReveal:Bool {state == .finished && !dangerous && !path.isEmpty}
    public func allows(_ command:EngineDownloadCommand)->Bool {
        if command == .keep {return dangerous && (state == .downloading || state == .finished)}
        guard state == .downloading else{return false}
        switch command {case .cancel:return true;case .pause:return !paused;case .resume:return paused;case .keep:return false}
    }
    public func commandArguments(_ command:EngineDownloadCommand)->String? {
        guard allows(command),let bytes=try? JSONSerialization.data(withJSONObject:["id":id,"command":command.rawValue],options:[.sortedKeys]) else{return nil}
        return String(data:bytes,encoding:.utf8)
    }
    fileprivate init(_ row:[String:Any],id:String)throws {
        let f=DownloadFields(row)
        self.id=id
        isPrivate=try f.flag("offTheRecord")
        filename=try f.text("filename",limit:4096)
        guard !filename.contains("/"),filename != ".",filename != ".." else{throw EngineDownloadsFailure.invalidReply}
        path=try f.text("path",limit:32768)
        guard path.isEmpty || (path.hasPrefix("/") && URL(fileURLWithPath:path).standardizedFileURL.path == path) else{throw EngineDownloadsFailure.invalidReply}
        guard let state=EngineDownloadState(rawValue:try f.text("state",limit:32)) else{throw EngineDownloadsFailure.invalidReply}
        self.state=state
        paused=try f.flag("paused");dangerous=try f.flag("dangerous")
        received=try f.number("received",minimum:0)
        let total=try f.number("total",minimum:-1)
        guard total == -1 || total > 0 else{throw EngineDownloadsFailure.invalidReply}
        self.total=total > 0 ? total:nil
        speed=try f.number("speed",minimum:0)
        _=try f.number("startTime",minimum:0)
        _=try f.text("url",limit:1048576)
        _=try f.text("mimeType",limit:1024)
        error=try f.nullableText("error",limit:4096)
        if let hash=try f.nullableText("sha256",limit:64) {
            guard hash.utf8.count==64,hash.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else{throw EngineDownloadsFailure.invalidReply}
        }
    }
}

public struct EngineDownloadsSnapshot: Equatable, Sendable {
    public static let maximumReplyBytes=8*1024*1024
    public let entries:[EngineDownloadEntry]
    public init(data:Data,expectedPrivate:Bool=false)throws {
        guard !data.isEmpty,data.count <= Self.maximumReplyBytes,String(data:data,encoding:.utf8) != nil,
              let row=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{throw EngineDownloadsFailure.invalidReply}
        if row["error"] != nil {throw EngineDownloadsFailure.engine(try DownloadFields(row).text("error",limit:4096))}
        guard let rows=row["downloads"] as? [[String:Any]],rows.count <= 10000 else{throw EngineDownloadsFailure.invalidReply}
        var entries:[EngineDownloadEntry]=[],ids:Set<String>=[]
        for row in rows {
            let fields=DownloadFields(row)
            let id=try fields.text("id",limit:36)
            guard id.utf8.count==36,UUID(uuidString:id) != nil,ids.insert(id.lowercased()).inserted else{throw EngineDownloadsFailure.invalidReply}
            // Check the scope flag before reading any mismatched filename/path.
            // The source service returns the parent and all OTR managers.
            if try fields.flag("offTheRecord") != expectedPrivate {continue}
            entries.append(try EngineDownloadEntry(row,id:id))
        }
        self.entries=entries
    }
    public static func commandSucceeded(_ data:Data)throws {
        guard data.count <= maximumReplyBytes,let row=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{throw EngineDownloadsFailure.invalidReply}
        let fields=DownloadFields(row)
        if row["error"] != nil {throw EngineDownloadsFailure.engine(try fields.text("error",limit:4096))}
        guard try fields.flag("ok") else{throw EngineDownloadsFailure.invalidReply}
    }
}

private struct DownloadFields {
    let row:[String:Any]
    init(_ row:[String:Any]){self.row=row}
    func text(_ key:String,limit:Int)throws->String {
        guard let value=row[key] as? String,value.utf8.count <= limit,
              !value.unicodeScalars.contains(where:{$0.properties.generalCategory == .control || (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value)}) else{throw EngineDownloadsFailure.invalidReply}
        return value
    }
    func nullableText(_ key:String,limit:Int)throws->String? {
        guard let value=row[key] else{throw EngineDownloadsFailure.invalidReply}
        return value is NSNull ? nil:try text(key,limit:limit)
    }
    func flag(_ key:String)throws->Bool {
        guard let n=row[key] as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else{throw EngineDownloadsFailure.invalidReply}
        return n.boolValue
    }
    func number(_ key:String,minimum:Double)throws->Double {
        guard let n=row[key] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite,
              n.doubleValue >= minimum,n.doubleValue <= 9007199254740991 else{throw EngineDownloadsFailure.invalidReply}
        return n.doubleValue
    }
}

/// Saved-file authority retains the regular-file identity captured for a safe,
/// completed native GUID. A path alone can never become an Open/Reveal action.
public struct EngineDownloadedFile<Identity:Equatable> {
    private let id:String,path:String,isPrivate:Bool,identity:Identity
    public init?(entry:EngineDownloadEntry,identity:Identity) {
        guard entry.canReveal else{return nil}
        id=entry.id;path=entry.path;isPrivate=entry.isPrivate;self.identity=identity
    }
    public func matches(_ entry:EngineDownloadEntry)->Bool {
        entry.id==id && entry.path==path && entry.isPrivate==isPrivate && entry.canReveal
    }
    @MainActor public func validatedURL(entry:EngineDownloadEntry,identityAtURL:@MainActor(URL)->Identity?,isCurrent:@MainActor()->Bool)->URL? {
        guard isCurrent(),matches(entry) else{return nil}
        let url=URL(fileURLWithPath:path)
        guard identityAtURL(url)==identity,isCurrent() else{return nil}
        return url
    }
}

/// A one-shot confirmation for exactly the unsafe row shown by one session.
/// Only the owning session can issue it; neither a GUID nor a command is consent.
public struct EngineDangerousDownloadApproval: Equatable, Sendable, Identifiable {
    public let id:UUID
    public let entry:EngineDownloadEntry
    fileprivate init(entry:EngineDownloadEntry){id=UUID();self.entry=entry}
}

/// A collection owns one normal profile or reserved private group. A revoked
/// session never becomes valid again; the host must acquire a fresh capability.
@MainActor public final class EngineDownloadsSession {
    public typealias Cancel=@MainActor()->Void
    public typealias Answer=@MainActor(Result<Data,EngineDownloadsFailure>)->Void
    @MainActor private final class Work {
        var ended=false
        var cancel:Cancel?
        func install(_ cancel:@escaping Cancel){if ended{cancel()}else{self.cancel=cancel}}
        func end(){guard !ended else{return};ended=true;let cancel=cancel;self.cancel=nil;cancel?()}
    }
    public private(set) var entries:[EngineDownloadEntry]=[]
    public private(set) var failure:EngineDownloadsFailure?
    public var busy:Bool {active != nil}
    public private(set) var isStopped=false
    private let isPrivate:Bool
    private let privateNamespace:EnginePrivateDownloadsNamespace?
    private let isCurrent:@MainActor()->Bool
    private let schedule:@MainActor(@escaping @MainActor()->Void)->Void
    private let invoke:@MainActor(EngineDownloadsRequest,@escaping @MainActor()->Bool,@escaping Answer)->Cancel
    private let changed:@MainActor()->Void
    private var active:Work?
    private var dangerousApproval:EngineDangerousDownloadApproval?
    public init(isPrivate:Bool,privateNamespace:EnginePrivateDownloadsNamespace?=nil,isCurrent:@escaping @MainActor()->Bool,schedule:@escaping @MainActor(@escaping @MainActor()->Void)->Void,
                invoke:@escaping @MainActor(EngineDownloadsRequest,@escaping @MainActor()->Bool,@escaping Answer)->Cancel,changed:@escaping @MainActor()->Void) {
        self.isPrivate=isPrivate;self.privateNamespace=privateNamespace;self.isCurrent=isCurrent;self.schedule=schedule;self.invoke=invoke;self.changed=changed
        failure=isPrivate && privateNamespace == nil ? .privateScopeUnavailable:nil
    }
    private func authorized()->Bool {
        guard !isStopped,(!isPrivate || privateNamespace?.isCurrent()==true),isCurrent() else{return false}
        return !isStopped
    }
    /// Periodic polling must not compete with an outstanding user decision.
    /// Ownership is still reconciled so a paused poll never extends authority.
    public func poll(){if dangerousApproval != nil {reconcile();return};refresh()}
    public func refresh(){guard !(isPrivate && privateNamespace == nil),!isStopped,active == nil else{return};_ = begin(.list)}
    @discardableResult public func perform(_ command:EngineDownloadCommand,id:String)->Bool {
        guard command != .keep,!(isPrivate && privateNamespace == nil),!isStopped,active == nil,authorized(),
              let entry=entries.first(where:{$0.id==id}),entry.allows(command) else{return false}
        return begin(.command(id:entry.id,command:command))
    }
    public func requestDangerousDownloadApproval(id:String)->EngineDangerousDownloadApproval? {
        guard active == nil,authorized(),active == nil,
              let entry=entries.first(where:{$0.id==id}),entry.isPrivate==isPrivate,entry.allows(.keep) else{return nil}
        let approval=EngineDangerousDownloadApproval(entry:entry)
        dangerousApproval=approval;return approval
    }
    /// Cache-only so the host can dismiss stale UI even during native delivery.
    public func isDangerousDownloadApprovalCurrent(_ approval:EngineDangerousDownloadApproval)->Bool {
        !isStopped && dangerousApproval==approval && entries.contains(approval.entry)
    }
    public func cancelDangerousDownloadApproval(_ approval:EngineDangerousDownloadApproval) {
        if dangerousApproval==approval {dangerousApproval=nil}
    }
    @discardableResult public func confirmDangerousDownload(_ approval:EngineDangerousDownloadApproval)->Bool {
        guard isDangerousDownloadApprovalCurrent(approval) else{return false}
        dangerousApproval=nil
        guard active == nil,authorized(),active == nil,entries.contains(approval.entry),approval.entry.allows(.keep) else{return false}
        return begin(.command(id:approval.entry.id,command:.keep))
    }
    @discardableResult private func begin(_ request:EngineDownloadsRequest)->Bool {
        guard authorized(),active == nil else{reconcile();return false}
        if case .command=request {dangerousApproval=nil}
        let work=Work();active=work;failure=nil;changed()
        guard active === work,!isStopped else{return false}
        schedule{[weak self,weak work] in
            guard let self,let work,self.active === work,!work.ended else{return}
            guard self.authorized(),self.active === work else{self.stop();return}
            let cancel=self.invoke(request,{[weak self,weak work] in
                guard let self,let work,self.active === work,!work.ended,self.authorized() else{return false}
                return self.active === work && !work.ended && !self.isStopped
            },{[weak self,weak work] result in
                guard let self,let work,self.active === work,!work.ended else{return}
                guard self.authorized(),self.active === work else{self.stop();return}
                self.resolve(result,request:request,work:work)
            })
            work.install(cancel)
        }
        return true
    }
    private func resolve(_ result:Result<Data,EngineDownloadsFailure>,request:EngineDownloadsRequest,work:Work) {
        var next:[EngineDownloadEntry]?,problem:EngineDownloadsFailure?
        do {
            let data=try result.get()
            switch request {case .list:next=try EngineDownloadsSnapshot(data:data,expectedPrivate:isPrivate).entries
            case .command:try EngineDownloadsSnapshot.commandSucceeded(data)}
        } catch let failure as EngineDownloadsFailure {problem=failure}
        catch {problem = .invalidReply}
        guard active === work,authorized(),active === work else{stop();return}
        active=nil;work.end()
        guard !isStopped else{return}
        // Token cleanup is an external callback boundary too. It may revoke
        // the owner or start new work; neither may receive this old snapshot.
        guard authorized() else{stop();return}
        guard active == nil else{return}
        if let problem{entries=[];failure=problem}else if let next{entries=next;failure=nil}
        if let approval=dangerousApproval,!entries.contains(approval.entry) {dangerousApproval=nil}
        changed()
        if case .command=request,problem == nil{refresh()}
    }
    public func reconcile(){if !(isPrivate && privateNamespace == nil) && !isStopped && !authorized(){stop()}}
    public func stop() {
        guard !isStopped else{return};isStopped=true
        let work=active;active=nil;dangerousApproval=nil;entries=[];failure = .cancelled
        work?.end();changed()
    }
}
