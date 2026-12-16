import Foundation
import BrowserCore

@main struct Checks {
    @MainActor static var failures=0,count=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    final class Profile{}
    @MainActor final class Fixture {
        let profile=Profile(),package:PreparedExtensionPackage
        var valid=true,ready=true,queue:[@MainActor()->Void]=[],events:[String]=[],completed:[Result<String,EngineExtensionCatalogFailure>]=[]
        var prepared:EngineOriginalUBlockInstallationSession<Profile>.PreparationCompletion?
        var reviewed:(@MainActor(Bool)->Void)?,published:EngineOriginalUBlockInstallationSession<Profile>.PublicationCompletion?
        var installed:EngineExtensionInstallationSession<Profile>.Completion?,expired:(@MainActor()->Void)?
        var nativeCancels=0,reviewCancels=0,prepareCancels=0,publishCancels=0
        var cancelNative:(@MainActor()->Void)?
        var inline=false
        var usesActivation=false
        var inlineActivationResult:Result<String,EngineExtensionCatalogFailure>?
        var activated:EngineExtensionInstallationSession<Profile>.Completion?
        var activationID:String?,activationURL:URL?,activationCancels=0
        var cancelActivation:(@MainActor()->Void)?
        lazy var activation:EngineOriginalUBlockInstallationSession<Profile>.Activation = {[weak self] id,url,answer in
            self?.events.append("activate")
            self?.activationID=id;self?.activationURL=url;self?.activated=answer
            if let result=self?.inlineActivationResult{answer(result)}
            return{[weak self] in self?.activationCancels+=1;self?.cancelActivation?()}
        }
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original/profile",isCurrent:{[weak self] in self?.valid==true})!
        lazy var session=EngineOriginalUBlockInstallationSession(scope:scope,isReady:{[weak self] in self?.ready==true},schedule:{[weak self] action in if self?.inline==true{action()}else{self?.queue.append(action)}},startTimeout:{[weak self] in self?.expired=$0;return{}},prepare:{[weak self] answer in
            self?.events.append("prepare");self?.prepared=answer;return{[weak self] in self?.prepareCancels+=1}
        },review:{[weak self] package,answer in
            self?.events.append("review");self?.reviewed=answer;return{[weak self] in self?.reviewCancels+=1}
        },publish:{[weak self] package,answer in
            self?.events.append("publish");self?.published=answer;return{[weak self] in self?.publishCancels+=1}
        },install:{[weak self] command,answer in
            self?.events.append("install");self?.installed=answer;return{[weak self] in self?.nativeCancels+=1;self?.cancelNative?()}
        },activate:usesActivation ? activation:nil)
        init(package:PreparedExtensionPackage){self.package=package}
        func begin(){_ = session.begin{[weak self] in self?.completed.append($0)}}
        func flush(){var n=0;while !queue.isEmpty{queue.removeFirst()();n+=1;precondition(n<30)}}
        func toReview(){begin();flush();prepared?(.success(package));flush()}
        func toPublication(){toReview();reviewed?(true);flush()}
        func toNative(){toPublication();published?(.success(URL(fileURLWithPath:"/original/profile/AlcoveExtensions/published")));flush()}
    }
    @MainActor static func main()throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("alcove-ubo-check-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:true);defer{try? fm.removeItem(at:root)}
        func package()throws->PreparedExtensionPackage {try ExtensionPackage.prepareGeneratedResources(["manifest.json":Data(#"{"manifest_version":2,"name":"Inert Fixture","version":"1","permissions":["webRequestBlocking"]}"#.utf8)],stagingRoot:root)}
        check(EngineOriginalUBlockRelease.version=="1.77.0" && EngineOriginalUBlockRelease.archiveBytes==6_225_338,"Original uBlock release and bounded archive size are pinned")
        check(EngineOriginalUBlockRelease.allowsDownload(EngineOriginalUBlockRelease.url),"Only the exact official versioned release URL begins the download")
        for raw in ["http://github.com/gorhill/uBlock/releases/download/1.77.0/uBlock0_1.77.0.chromium.zip","https://github.com/other/uBlock/releases/download/1.77.0/uBlock0_1.77.0.chromium.zip","https://github.com/gorhill/uBlock/releases/latest/download/uBlock0_1.77.0.chromium.zip","https://release-assets.githubusercontent.com.evil.test/package","https://user@release-assets.githubusercontent.com/asset","https://release-assets.githubusercontent.com:444/asset"] {
            check(!EngineOriginalUBlockRelease.allowsDownload(URL(string:raw)!),"Untrusted uBlock download address is rejected")
        }
        check(EngineOriginalUBlockRelease.allowsDownload(URL(string:"https://release-assets.githubusercontent.com/github-production-release-asset/owned?token=fixture")!),"GitHub's HTTPS release asset redirect is accepted")
        do{_ = try EngineOriginalUBlockRelease.prepare(Data("invalid archive".utf8),stagingRoot:root);check(false,"Wrong bytes cannot stage a package")}catch{check((try fm.contentsOfDirectory(atPath:root.path)).isEmpty,"Wrong archive size/hash leaves no staged resources")}
        do{let f=Fixture(package:try package());f.begin();check(f.events.isEmpty && f.session.busy,"Explicit action defers preparation");f.flush();check(f.events==["prepare"],"Download alone never loads extension code");f.prepared?(.success(f.package));f.flush();check(f.events==["prepare","review"],"Prepared package requires a native permission review");f.reviewed?(true);f.flush();check(f.events.last=="publish","Approval publishes before native installation");f.published?(.success(URL(fileURLWithPath:"/original/profile/AlcoveExtensions/published")));f.flush();check(f.events.last=="install","Only approved stable resources reach native installer");f.installed?(.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));f.flush();check(f.completed==[.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")] && !f.session.busy,"Only engine acknowledgement reports installation")}
        do{let f=Fixture(package:try package());f.begin();check(!f.session.begin{_ in},"Repeated explicit action cannot replace a pending uBlock request");f.session.cancel()}
        do{let f=Fixture(package:try package());f.toReview();f.reviewed?(false);f.flush();check(f.events==["prepare","review"] && f.completed==[.failure(.cancelled)],"Declining review never publishes or invokes native code")}
        do{let f=Fixture(package:try package());f.begin();f.valid=false;f.flush();check(f.events.isEmpty && f.completed==[.failure(.cancelled)],"Retired original profile never starts downloading")}
        do{let f=Fixture(package:try package());f.toReview();f.valid=false;f.reviewed?(true);f.flush();check(f.events==["prepare","review"] && f.completed==[.failure(.cancelled)],"Approval cannot cross profile retirement")}
        do{let f=Fixture(package:try package());f.toPublication();f.valid=false;f.published?(.success(URL(fileURLWithPath:"/original/profile/AlcoveExtensions/published")));f.flush();check(!f.events.contains("install") && f.completed==[.failure(.cancelled)],"Retirement during publication cannot enable extension")}
        do{let f=Fixture(package:try package());f.toReview();let answer=f.reviewed;f.session.cancel();answer?(true);f.flush();check(f.reviewCancels==1 && f.completed==[.failure(.cancelled)] && !f.events.contains("publish"),"Manager close dismisses review and fences late approval")}
        do{let f=Fixture(package:try package());f.toNative();let answer=f.installed;f.session.cancel();answer?(.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));check(f.nativeCancels==1 && f.completed==[.failure(.cancelled)],"Cancellation retires native reply without claiming rollback")}
        do{let f=Fixture(package:try package());f.begin();f.flush();f.expired?();f.prepared?(.success(f.package));f.flush();check(f.prepareCancels==1 && f.completed==[.failure(.timedOut)] && !f.events.contains("review"),"Timeout cancels download and ignores late resources")}
        do{let f=Fixture(package:try package());f.toNative();f.installed?(.failure(.engine("Policy refused")));f.flush();check(f.completed==[.failure(.engine("Policy refused"))],"Native policy error is preserved")}
        do {
            let f = Fixture(package: try package())
            f.toNative()
            f.cancelNative = { [weak f] in f?.valid = false }
            f.installed?(.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
            f.flush()
            check(f.completed == [.failure(.cancelled)], "native transport cleanup can revoke authority before success")
        }
        do {
            let f = Fixture(package: try package())
            f.toNative()
            f.installed?(.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
            f.installed?(.success("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
            check(f.queue.count == 1, "first native reply schedules one completion")
            f.flush()
        }
        let extensionID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let publishedPath = "/original/profile/AlcoveExtensions/published"
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.installed?(.success(extensionID)); f.flush()
            check(f.events.filter { $0 == "activate" }.count == 1 && f.activationID == extensionID && f.activationURL?.path == publishedPath,
                  "only the acknowledged ID and published URL enter activation once")
            check(f.completed.isEmpty && f.session.busy, "native installation waits for activation")
            f.activated?(.success(extensionID)); f.activated?(.failure(.unavailable)); f.flush()
            check(f.completed == [.success(extensionID)] && f.activationCancels == 1, "activation success completes once")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.failure(.engine("Load denied"))); f.flush()
            check(f.completed == [.failure(.engine("Load denied"))] && f.activated == nil, "failed install never activates")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.valid = false; f.flush()
            check(f.completed == [.failure(.cancelled)] && f.activated == nil, "scope revoked before installation reply never activates")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.flush()
            f.activated?(.success(String(repeating: "b", count: 32))); f.flush()
            check(f.completed == [.failure(.invalidReply)], "activation cannot replace the installed ID")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.flush()
            f.activated?(.failure(.engine("Private access denied"))); f.flush()
            check(f.completed == [.failure(.engine("Private access denied"))], "activation error is the install result")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.flush()
            f.activated?(.success(extensionID)); f.session.cancel(); f.flush()
            check(f.completed == [.failure(.cancelled)] && f.activationCancels == 1, "cancellation fences queued activation success")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.flush()
            f.expired?(); f.activated?(.success(extensionID)); f.flush()
            check(f.completed == [.failure(.timedOut)] && f.activationCancels == 1, "install deadline covers private activation")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.installed?(.success(extensionID)); f.flush()
            f.cancelActivation = { [weak f] in f?.session.cancel() }
            f.activated?(.success(extensionID)); f.flush()
            check(f.completed == [.failure(.cancelled)] && f.activationCancels == 1, "reentrant cancellation during activation cleanup wins before delivery")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.inline = true; f.inlineActivationResult = .success(extensionID)
            f.installed?(.success(extensionID))
            check(f.completed == [.success(extensionID)] && f.activationCancels == 1 && f.nativeCancels == 1,
                  "inline activation keeps completion and cleanup exactly once")
        }
        do {
            let f = Fixture(package: try package()); f.usesActivation = true; f.toNative()
            f.inline = true; f.inlineActivationResult = .success(extensionID)
            f.cancelActivation = { [weak f] in f?.valid = false }
            f.installed?(.success(extensionID))
            check(f.completed == [.failure(.cancelled)] && f.activationCancels == 1,
                  "inline activation reply waits for transport cleanup before success")
        }
        if CommandLine.arguments.count>1 {
            let bytes=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])),prepared=try EngineOriginalUBlockRelease.prepare(bytes,stagingRoot:root)
            defer{try? prepared.discard()}
            check(prepared.manifest.name=="uBlock Origin" && prepared.manifest.version=="1.77.0" && prepared.manifest.manifestVersion==2,"Official release parses as original Manifest V2 uBlock Origin")
            check(prepared.manifest.requestedPermissions.contains("webRequestBlocking") && prepared.manifest.incognito=="split","Original blocking permission and manifest private mode remain unmodified")
            var changed=bytes;changed[changed.count/2] ^= 1
            do{_ = try EngineOriginalUBlockRelease.prepare(changed,stagingRoot:root);check(false,"Same-size altered release is rejected")}catch{check(true,"Same-size altered release is rejected before extraction")}
            let profileID=UUID(),published=try EngineOriginalUBlockRelease.publish(prepared,profileID:profileID,profileDirectory:root)
            func registry(_ paths: [String]) throws -> EngineExtensionCatalog {
                let rows = paths.enumerated().map { index, path -> [String: Any] in
                    ["id": String(repeating: index == 0 ? "a" : "b", count: 32), "name": "uBlock Origin",
                     "version": EngineOriginalUBlockRelease.version, "description": "", "location": "unpacked",
                     "state": "disabled", "enabled": false, "incognito": false, "fileAccess": false,
                     "userScriptsAvailable": false, "userScripts": false, "pinned": false, "mayModify": false,
                     "blockedByPolicy": true, "permissions": [], "sites": [], "errors": [],
                     "siteAccess": NSNull(), "optionsUrl": NSNull(), "homepageUrl": NSNull(), "path": path]
                }
                return try EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": rows]))
            }
            let location = published.url.path
            let catalog = try registry([location + "-other", location])
            check(EngineOriginalUBlockRelease.installedEntry(in: catalog, profileID: profileID, profileDirectory: root)?.id == String(repeating: "b", count: 32),
                  "A newly read catalog locates the actual published release even when disabled and beside a namesake")
            check(EngineOriginalUBlockRelease.installedEntry(in: catalog, profileID: UUID(), profileDirectory: root) == nil &&
                  EngineOriginalUBlockRelease.installedEntry(in: catalog, profileID: profileID, profileDirectory: root.appendingPathComponent("other")) == nil,
                  "A different profile ID or engine directory cannot claim the same release")
            let ambiguous = try registry([location, location])
            check(EngineOriginalUBlockRelease.installedEntry(in: ambiguous, profileID: profileID, profileDirectory: root) == nil,
                  "Multiple registrations of one path never target an arbitrary extension")
            let sourceFiles=try ExtensionZIP.read(bytes).filter{!$0.isDirectory}
            let unchanged=try sourceFiles.allSatisfy{entry in try Data(contentsOf:published.url.appendingPathComponent(String(entry.path.dropFirst("uBlock0.chromium/".count))))==entry.data}
            check(unchanged,"Every installed upstream resource remains byte-for-byte unmodified")
            let repeatPackage=try EngineOriginalUBlockRelease.prepare(bytes,stagingRoot:root)
            defer{try? repeatPackage.discard()}
            let repeated=try EngineOriginalUBlockRelease.publish(repeatPackage,profileID:profileID,profileDirectory:root)
            check(repeated.url==published.url && !repeated.created,"Repeating the same release keeps its stable native extension path")
            check(published.url.path.hasPrefix(root.path+"/AlcoveExtensions/") && fm.fileExists(atPath:published.url.appendingPathComponent("manifest.json").path),"Approved resources publish into stable native-profile storage")
        }
        print("Original uBlock: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
