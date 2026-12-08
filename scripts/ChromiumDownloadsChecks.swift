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
        check(EngineDownloadCommand(rawValue:"keep") != nil,"Native unsafe-download Keep has a fixed supported command")
        guard EngineDownloadCommand(rawValue:"keep") != nil else {exit(1)}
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
        let unsafeEntry=try EngineDownloadsSnapshot(data:bytes([dangerous])).entries[0]
        check(unsafeEntry.allows(.keep),"A listed unsafe completed download can request explicit Keep consent")
        for state in ["cancelled","failed"] {
            var stopped=dangerous;stopped["state"]=state
            check(try !EngineDownloadsSnapshot(data:bytes([stopped])).entries[0].allows(.keep),"A \(state) download cannot be kept")
        }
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
        // Break caught: opening a reported path after the original file, row,
        // or owner has changed, or granting file actions to an unsafe transfer.
        do {
            let safe=try EngineDownloadsSnapshot(data:bytes([row(state:"finished")])).entries[0]
            let file=EngineDownloadedFile(entry:safe,identity:7)!
            check(EngineDownloadedFile(entry:unsafeEntry,identity:7)==nil,"Unsafe downloads never capture file-opening authority")
            check(EngineDownloadedFile(entry:mixed.entries[0],identity:7)==nil,"An unfinished transfer never captures file-opening authority")
            let url=file.validatedURL(entry:safe,identityAtURL:{_ in 7},isCurrent:{true})
            check(url?.isFileURL==true && url?.path=="/tmp/owned.txt","Explicit file action retains the exact completed native path")
            check(file.validatedURL(entry:safe,identityAtURL:{_ in 8},isCurrent:{true})==nil,"Replacing the captured regular-file identity refuses Open and Finder")
            check(file.validatedURL(entry:safe,identityAtURL:{_ in nil},isCurrent:{true})==nil,"A missing, directory, or symlink identity refuses file actions")
            check(file.validatedURL(entry:unsafeEntry,identityAtURL:{_ in 7},isCurrent:{true})==nil,"A newly unsafe current row revokes saved file authority")
            var moved=row(state:"finished");moved["path"]="/tmp/different.txt"
            let movedEntry=try EngineDownloadsSnapshot(data:bytes([moved])).entries[0]
            check(file.validatedURL(entry:movedEntry,identityAtURL:{_ in 7},isCurrent:{true})==nil,"Changing the current native path cannot reuse old file consent")
            let privateEntry=try EngineDownloadsSnapshot(data:bytes([row(privateMode:true,state:"finished")]),expectedPrivate:true).entries[0]
            check(file.validatedURL(entry:privateEntry,identityAtURL:{_ in 7},isCurrent:{true})==nil,"A private row cannot reuse normal-profile file authority")
            var valid=true,identityReads=0
            check(file.validatedURL(entry:safe,identityAtURL:{_ in identityReads+=1;return 7},isCurrent:{false})==nil && identityReads==0,"A revoked owner refuses file actions before filesystem access")
            check(file.validatedURL(entry:safe,identityAtURL:{_ in valid=false;return 7},isCurrent:{valid})==nil,"Revocation during identity validation refuses the workspace handoff")
        }
        // Break caught: the ordinary 500 ms poll starting a held list request
        // while its unchanged dangerous row is waiting for a user decision.
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            f.session.poll();f.flush()
            check(f.requests == [.list],"Periodic polling pauses while unsafe-download confirmation is pending")
            check(f.session.confirmDangerousDownload(approval),"A held periodic list reply cannot consume and reject unchanged Keep consent")
            f.flush()
            check(f.requests == [.list,.command(id:regular,command:.keep)],"Keep after an attempted periodic poll dispatches exactly once")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            f.session.cancelDangerousDownloadApproval(approval);f.session.poll();f.flush()
            check(f.requests == [.list,.list] && f.session.busy,"Canceling confirmation resumes polling and permits a held real list request")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            f.valid=false;f.session.poll()
            check(f.session.isStopped && !f.session.confirmDangerousDownload(approval),"Paused polling still reconciles owner revocation and retires consent")
        }
        // Break caught: bypassing consent with a raw command, replaying consent,
        // or carrying an unsafe-row decision across a changed row or owner.
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            check(!f.session.perform(.keep,id:regular),"Raw Keep command cannot bypass explicit confirmation")
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            check(f.requests == [.list],"Preparing unsafe-download confirmation performs no native mutation")
            f.session.cancelDangerousDownloadApproval(approval)
            check(!f.session.confirmDangerousDownload(approval),"Canceling confirmation cannot authorize Keep")
            let replacement=f.session.requestDangerousDownloadApproval(id:regular)!
            check(!f.session.confirmDangerousDownload(approval),"An older dialog cannot consume its replacement's consent")
            check(f.session.confirmDangerousDownload(replacement),"Explicit confirmation accepts the exact current unsafe row")
            check(!f.session.confirmDangerousDownload(replacement),"Unsafe-download confirmation is consumed once")
            f.flush();check(f.requests == [.list,.command(id:regular,command:.keep)],"Confirmed Keep dispatches only its original native GUID and fixed command")
            f.answers.last?(.success(Data("{\"ok\":true}".utf8)));f.flush()
            check(f.requests.last == .list,"Keep acknowledgment reloads actual native danger state")
            f.answers.last?(.success(bytes([row(state:"finished")])))
            check(f.session.requestDangerousDownloadApproval(id:regular)==nil,"A newly safe row cannot gain another unsafe-download approval")
            check(f.session.entries.first?.canReveal == true,"Only fresh native safe state restores Finder reveal")
        }
        do {
            let f=Fixture(),other=Fixture()
            for fixture in [f,other] {fixture.session.refresh();fixture.flush();fixture.answers.last?(.success(bytes([dangerous])))}
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            _=other.session.requestDangerousDownloadApproval(id:regular)
            check(!other.session.confirmDangerousDownload(approval),"Another window's identical GUID and row cannot use this confirmation")
            f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            check(f.session.isDangerousDownloadApprovalCurrent(approval),"Unchanged native polling preserves the displayed confirmation")
            f.session.refresh();f.flush();var changed=dangerous;changed["filename"]="different.txt";f.answers.last?(.success(bytes([changed])))
            check(!f.session.confirmDangerousDownload(approval),"A renamed native row invalidates the original displayed consent")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            f.valid=false
            check(!f.session.confirmDangerousDownload(approval),"Profile revocation while confirmation is visible refuses Keep")
            f.flush();check(f.requests == [.list],"Revoked confirmation sends no native mutation")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            _=f.session.confirmDangerousDownload(approval);f.valid=false;f.flush()
            check(f.requests == [.list] && f.session.isStopped,"Revocation after consent but before deferred dispatch refuses native Keep")
        }
        do {
            let f=Fixture();f.session.refresh();f.flush();f.answers.last?(.success(bytes([dangerous])))
            let approval=f.session.requestDangerousDownloadApproval(id:regular)!
            f.session.stop()
            check(!f.session.confirmDangerousDownload(approval),"Closing the download session retires its visible confirmation")
        }
        check((try? EngineDownloadsSnapshot.commandSucceeded(Data("{\"ok\":1}".utf8))) == nil,"Numeric command acknowledgment cannot claim native success")
        print("\(checks-failures)/\(checks) Chromium download checks passed")
        if failures != 0 {exit(1)}
    }
}
