import Foundation
import BrowserCore

@main @MainActor struct PrivateDownloadsChecks {
    static var checks=0,failures=0
    static func check(_ value:Bool,_ name:String){checks+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let ownID="22222222-2222-4222-8222-222222222222",normalID="33333333-3333-4333-8333-333333333333"
    static func data(dangerous:Bool=false)->Data {
        let row:[String:Any]=["id":ownID,"url":"https://owned.example/private","filename":"private.txt","path":"/tmp/private.txt","state":"downloading","paused":false,"received":12.0,"total":48.0,"speed":6.0,"mimeType":"text/plain","dangerous":dangerous,"error":NSNull(),"offTheRecord":true,"startTime":1730000000000.0,"sha256":NSNull()]
        var regular=row;regular["id"]=normalID;regular["offTheRecord"]=false;regular["filename"]="regular-history.txt"
        return try! JSONSerialization.data(withJSONObject:["downloads":[regular,row]])
    }
    @MainActor final class Fixture {
        let root:URL,directories:EngineTransientProfileDirectories,storage:UUID
        let authority=WindowAuthority(),provider:WindowProfiles,pool:EngineProfilePool<WindowProfiles>
        let window:EngineWindowSession<WindowProfiles,WindowSurface>
        let logical=UUID()
        var valid=true,queue:[@MainActor()->Void]=[],requests:[(String,EngineDownloadsRequest)]=[]
        var answers:[EngineDownloadsSession.Answer]=[]
        var directory:String {root.appendingPathComponent("Alcove-"+storage.uuidString.lowercased()).path}
        init(_ root:URL) async throws {
            self.root=root;directories=try EngineTransientProfileDirectories(root:root)
            storage=try directories.claim(excluding:[])
            let regular=EngineProfileKey(storageID:storage,isPrivate:false),otr=EngineProfileKey(storageID:storage,isPrivate:true)
            authority.allowed=[regular,otr];provider=WindowProfiles(root);provider.authority=authority
            pool=try EngineProfilePool(provider:provider,authority:authority,root:root)
            window=try await EngineWindowSession.create(initialBinding:EngineWindowBinding(profileID:logical,key:otr),pool:pool){WindowSurface()}
        }
        lazy var namespace=directories.privateDownloadsNamespace(storage,validating:{[weak self] in self?.valid == true && self?.window.phase == .open})!
        lazy var scope=window.downloadsScope(profileID:logical,privateNamespace:namespace)!
        lazy var session=EngineDownloadsSession(isPrivate:true,privateNamespace:namespace,isCurrent:{[weak self] in
            self?.scope.isCurrent()==true
        },schedule:{[weak self] in self?.queue.append($0)},invoke:{[weak self] request,gate,answer in
            guard let self,gate() else{return {}}
            self.requests.append((self.scope.directory,request));self.answers.append(answer);return {}
        },changed:{})
        func flush(){var count=0;while !queue.isEmpty{queue.removeFirst()();count+=1;precondition(count<100)}}
        func close(){session.stop();window.surface.confirmClose();pool.shutdown()}
    }
    static func main() async throws {
        let base=FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.PrivateDownloads."+UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:base)}
        let a=try await Fixture(base.appendingPathComponent("a/Chromium")),b=try await Fixture(base.appendingPathComponent("b/Chromium"))
        defer{a.close();b.close()}
        check(a.storage != b.storage && a.directory != b.directory,"Independent private windows own distinct fresh regular-parent namespaces")
        check(a.window.downloadsScope(profileID:a.logical)==nil,"A private binding cannot use the directory API without its reserved namespace")
        check(a.window.downloadsScope(profileID:a.logical,privateNamespace:b.namespace)==nil,"A different private group's genuine namespace cannot authorize this window")
        check(a.directories.privateDownloadsNamespace(UUID(),validating:{true})==nil,"An unclaimed or ordinary directory cannot mint a private download capability")
        check(a.scope.parent !== a.scope.profile && a.scope.storageID==a.storage && a.scope.directory==a.directory,
              "Private C calls target the exact loaded regular parent of the held OTR binding")
        a.session.refresh();a.flush()
        check(a.requests.count==1 && a.requests.first?.0==a.directory,"An exclusively reserved private parent can receive the real list request")
        a.answers.first?(.success(data()))
        check(a.session.entries.map(\.id)==[ownID],"A private group displays only explicitly off-the-record rows, excluding its parent history")
        check(!a.session.perform(.cancel,id:normalID),"Parent regular-history GUID never authorizes a private command")
        check(a.session.perform(.cancel,id:ownID),"A validated private row supports cancellation in its original group")
        a.flush()
        check(a.requests.last?.1 == .command(id:ownID,command:.cancel) && a.requests.last?.0==a.directory,"Private cancellation retains the reserved parent directory and original GUID")
        check(b.requests.isEmpty && b.session.entries.isEmpty,"One private group cannot query or populate another private group")
        b.session.refresh();b.valid=false;b.flush()
        check(b.requests.isEmpty,"Private namespace revocation before dispatch sends no service request")
        let c=try await Fixture(base.appendingPathComponent("c/Chromium"))
        defer{c.close()}
        c.session.refresh();c.flush();let late=c.answers.first
        let moved=URL(fileURLWithPath:c.directory+"-moved",isDirectory:true)
        try FileManager.default.moveItem(at:URL(fileURLWithPath:c.directory),to:moved)
        try FileManager.default.createDirectory(atPath:c.directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        late?(.success(data()))
        check(c.session.entries.isEmpty && c.session.isStopped && !c.scope.isCurrent(),"Replacing a reserved parent inode revokes pending private replies and its scope")
        let keep=try await Fixture(base.appendingPathComponent("keep/Chromium"))
        defer{keep.close()}
        keep.session.refresh();keep.flush();keep.answers.last?(.success(data(dangerous:true)))
        check(!keep.session.perform(.keep,id:ownID),"Private unsafe downloads also require explicit confirmation")
        let approval=keep.session.requestDangerousDownloadApproval(id:ownID)!
        check(keep.session.requestDangerousDownloadApproval(id:normalID)==nil,"Private confirmation cannot select its parent's normal history")
        check(keep.session.confirmDangerousDownload(approval),"Explicit Keep can approve the original private group's unsafe row")
        keep.flush()
        check(keep.requests.last?.1 == .command(id:ownID,command:.keep) && keep.requests.last?.0==keep.directory,"Private Keep retains its reserved parent directory and original private GUID")
        let d=try await Fixture(base.appendingPathComponent("d/Chromium"))
        defer{d.close()}
        let captured=d.scope;d.window.surface.confirmClose()
        check(!captured.isCurrent(),"Native private window close revokes its retained parent capability")
        print("\(checks-failures)/\(checks) private download checks passed")
        if failures != 0 {exit(1)}
    }
}
