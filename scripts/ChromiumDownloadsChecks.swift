import Foundation
import BrowserCore

@main @MainActor struct ChromiumDownloadsChecks {
    static var checks=0,failures=0
    static func check(_ value:Bool,_ name:String){checks+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let regular="11111111-1111-4111-8111-111111111111",privateID="22222222-2222-4222-8222-222222222222"
    static func row(_ id:String="11111111-1111-4111-8111-111111111111",privateMode:Bool=false,state:String="downloading",paused:Bool=false)->[String:Any] {
        ["id":id,"url":"https://download.example/owned","filename":"owned.txt","path":"/tmp/owned.txt","state":state,
         "paused":paused,"received":12.0,"total":48.0,"speed":6.0,"mimeType":"text/plain","dangerous":false,
         "error":NSNull(),"offTheRecord":privateMode,"startTime":1730000000000.0,"sha256":NSNull()]
    }
    static func bytes(_ rows:[[String:Any]])->Data{try! JSONSerialization.data(withJSONObject:["downloads":rows])}
    @MainActor final class Fixture {
        var onCancel:(@MainActor()->Void)?
        var valid=true,queue:[@MainActor()->Void]=[],requests:[EngineDownloadsRequest]=[],cancels=0,changes=0
        var answers:[@MainActor(Result<Data,EngineDownloadsFailure>)->Void]=[]
        lazy var session=EngineDownloadsSession(isPrivate:false,isCurrent:{[weak self] in self?.valid == true},schedule:{[weak self] in self?.queue.append($0)},invoke:{[weak self] request,gate,answer in
            guard let self,gate() else{return {}}
            self.requests.append(request);self.answers.append(answer)
            return{[weak self] in self?.cancels+=1;self?.onCancel?()}
        },changed:{[weak self] in self?.changes+=1})
        func flush(){var n=0;while !queue.isEmpty{queue.removeFirst()();n+=1;precondition(n<100)}}
    }
    static func main() throws {
        // Break caught: leaking or permitting actions on OTR rows from the
        // upstream regular-parent union, or accepting unknown scope flags.
        let mixed=try EngineDownloadsSnapshot(data:bytes([row(),row(privateID,privateMode:true)]))
        check(mixed.entries.map(\.id)==[regular],"Only explicitly regular download rows reach a normal profile")
        check(mixed.entries.first?.received==12 && mixed.entries.first?.total==48 && mixed.entries.first?.progress==0.25,"Native byte progress survives decoding")
        guard !mixed.entries.isEmpty else { print("RED: Native download snapshot support is missing");exit(1) }
        for bad in [NSNull(),NSNumber(value:0),"false"] as [Any] {
            var value=row();value["offTheRecord"]=bad
            check((try? EngineDownloadsSnapshot(data:bytes([value]))) == nil,"Unknown private flag never becomes regular download authority")
        }
        var missing=row();missing.removeValue(forKey:"offTheRecord")
        check((try? EngineDownloadsSnapshot(data:bytes([missing]))) == nil,"Missing private flag is refused")
        check((try? EngineDownloadsSnapshot(data:bytes([row(),row(regular,privateMode:true)]))) == nil,"Duplicate GUID across native managers cannot authorize a command")
        for key in ["received","total","speed","startTime"] {
            var value=row();value[key]=true
            check((try? EngineDownloadsSnapshot(data:bytes([value]))) == nil,"Boolean \(key) cannot masquerade as a native byte/time count")
        }
        var dangerous=row(state:"finished");dangerous["dangerous"]=true
        check(try EngineDownloadsSnapshot(data:bytes([dangerous])).entries.first?.canReveal == false,"Dangerous completed download has no file action")
        var unsafe=row(state:"finished");unsafe["path"]="/tmp/../unrelated.txt"
        check((try? EngineDownloadsSnapshot(data:bytes([unsafe]))) == nil,"Noncanonical native path does not gain file authority")
        let unknown=try EngineDownloadsSnapshot(data:bytes([row(state:"finished")])).entries[0]
        check(unknown.canReveal,"Finished regular native item can offer explicit Finder reveal")
        check(unknown.commandArguments(.pause) == nil,"Finished download cannot be paused")
        let arguments=try JSONSerialization.jsonObject(with:Data(mixed.entries[0].commandArguments(.pause)!.utf8)) as? [String:String]
        check(arguments==["id":regular,"command":"pause"],"Pause serializes only exact validated GUID and fixed command")
        do {
            let f=Fixture();f.session.refresh()
            check(f.requests.isEmpty,"List dispatch is deferred past native delivery")
            f.flush();check(f.requests == [.list],"A normal session invokes one real list request")
            f.answers.first?(.success(bytes([row(),row(privateID,privateMode:true)])))
            check(f.session.entries.map(\.id)==[regular],"Validated native snapshot reaches session state")
            check(!f.session.perform(.cancel,id:privateID),"A private GUID cannot be selected through the normal session")
            check(f.session.perform(.pause,id:regular),"Pause accepts original normal in-progress entry")
            f.flush();check(f.requests.last == .command(id:regular,command:.pause),"Native pause preserves original GUID")
            f.answers.last?(.success(Data("{\"ok\":true}".utf8)));f.flush()
            check(f.requests.last == .list,"Successful mutation reloads actual native progress")
            f.answers.last?(.success(bytes([row(paused:true)])))
            check(f.session.perform(.resume,id:regular),"Paused transfer offers native Resume")
        }
        do {
            let f=Fixture();f.session.refresh();f.valid=false;f.flush()
            check(f.requests.isEmpty && f.session.entries.isEmpty,"Revocation before dispatch performs no list call")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();let answer=f.answers.first;f.session.stop();answer?(.success(bytes([row()])))
            check(f.session.entries.isEmpty && f.cancels==1,"Shutdown retires native reply token and ignores late snapshot")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.first?(.success(bytes([row()])))
            _=f.session.perform(.cancel,id:regular);f.valid=false;f.flush()
            check(f.requests==[.list] && f.session.entries.isEmpty,"Revoked normal profile cannot receive queued cancellation")
        }
        do {
            var invoked=false
            let p=EngineDownloadsSession(isPrivate:true,isCurrent:{true},schedule:{$0()},invoke:{_,_,_ in invoked=true;return {}},changed:{})
            p.refresh();check(!p.perform(.cancel,id:regular) && !invoked && p.entries.isEmpty,"Private session never queries its regular parent directory")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.onCancel={f.valid=false}
            f.answers.first?(.success(bytes([row()])))
            check(f.session.entries.isEmpty && f.session.isStopped,"Native cleanup reentry cannot publish a snapshot after profile revocation")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();let answer=f.answers.first
            answer?(.success(bytes([row()])));answer?(.success(bytes([row(state:"finished")])))
            check(f.session.entries.first?.state == .downloading && f.cancels==1,"Duplicate native reply cannot replace an already consumed snapshot")
            f.session.refresh();f.flush();f.answers.last?(.success(Data("{\"downloads\":[{\"id\":\"unknown\"}]}".utf8)))
            check(f.session.entries.isEmpty && f.session.failure == .invalidReply,"Invalid latest snapshot clears previous command authority")
        }
        check((try? EngineDownloadsSnapshot.commandSucceeded(Data("{\"ok\":1}".utf8))) == nil,"Numeric command acknowledgment cannot claim native success")
        print("\(checks-failures)/\(checks) Chromium download checks passed")
        if failures != 0 {exit(1)}
    }
}
