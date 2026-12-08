import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id="cjpalhdlnbpafiamejdnhcphjbkeiagm"
    @MainActor final class Profile{}
    @MainActor final class Fixture {
        let profile=Profile()
        var valid=true,loads=0,cancels=0,unpacked=0,ublocks=0,windows:[ObjectIdentifier]=[]
        var queue:[@MainActor()->Void]=[],answers:[BrowserNativeExtensionInstallationActions.Completion]=[]
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original/profile",isCurrent:{[unowned self] in valid})!
        lazy var actions=BrowserNativeExtensionInstallationActions(isCurrent:{[unowned self] in valid},browse:{_ in false},loadUnpacked:{[unowned self] _,_ in unpacked+=1;return{}},installCRX:{[unowned self] window,answer in windows.append(ObjectIdentifier(window));answers.append(answer);return{[weak self] in self?.cancels+=1}},installOriginalUBlock:{[unowned self] window,answer in ublocks+=1;windows.append(ObjectIdentifier(window));answers.append(answer);return{[weak self] in self?.cancels+=1}})
        lazy var model=BrowserNativeExtensionManagerModel(profileID:UUID(),profileName:"Original Profile",installationActions:actions,makeSession:{[unowned self] changed in
            EngineExtensionManagementSession(scope:scope,isReady:{true},schedule:{[unowned self] in queue.append($0)},startTimeout:{_ in {}},load:{[unowned self] _,gate,answer in guard gate() else{return{}};loads+=1;answer(.success(try! EngineExtensionCatalog(data:Data("{\"extensions\":[]}".utf8))));return{}},mutate:{_,_,_,_ in{}},changed:changed)
        })
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
        func start(){model.refresh();flush()}
    }
    @MainActor static func main(){
        guard CaptureRuntime.qualified() else{print("Requires qualified disposable macOS 26 / Xcode 26.5 CI.");exit(78)}
        _ = NSApplication.shared
        let window=NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false);window.isReleasedWhenClosed=false;defer{window.close()}
        do{let f=Fixture();f.start();f.model.installCRX(from:window);check(f.windows==[ObjectIdentifier(window)] && f.unpacked==0 && f.model.busy,"CRX action invokes the separate native package chooser on the manager's exact window");f.model.installCRX(from:window);f.model.loadUnpacked(from:window);check(f.windows.count==1 && f.unpacked==0,"Pending CRX installation suppresses duplicate and unpacked actions");f.answers.first?(.success(id));f.answers.first?(.success(id));f.flush();check(f.loads==2 && f.cancels==1 && !f.model.busy,"One validated CRX success refreshes the actual catalog exactly once")}
        do{let f=Fixture();f.start();f.valid=false;f.model.installCRX(from:window);check(f.windows.isEmpty && f.model.installationError == .unavailable,"A revoked original profile cannot begin CRX installation")}
        do{let f=Fixture();f.start();f.model.installCRX(from:window);f.answers.first?(.failure(.engine("Invalid CRX signature")));f.flush();check(f.model.errorMessage=="Invalid CRX signature" && f.loads==1,"Native CRX validation errors remain visible without registry changes")}
        do{let f=Fixture();f.start();f.model.installCRX(from:window);let canceled=f.model.cancelInstallation();f.answers.first?(.success(id));f.flush();check(canceled && f.cancels==1 && f.loads==1,"Cancel retires the CRX operation and fences a late reply")}
        do{let f=Fixture();f.start();f.model.installCRX(from:window);f.model.close();f.answers.first?(.success(id));f.flush();check(f.model.isClosed && f.cancels==1 && f.loads==1,"Manager close retires pending CRX installation")}
        do{let f=Fixture();f.start();f.model.installOriginalUBlock(from:window);check(f.model.hasOriginalUBlockInstallationAction && f.ublocks==1 && f.windows==[ObjectIdentifier(window)] && f.model.busy,"Original uBlock capability invokes its dedicated installer on the manager's exact window");f.model.installOriginalUBlock(from:window);f.model.installCRX(from:window);f.model.loadUnpacked(from:window);check(f.ublocks==1 && f.windows.count==1 && f.unpacked==0,"Pending original uBlock review excludes competing installation actions");f.answers.first?(.success(id));f.flush();check(f.loads==2 && f.cancels==1 && !f.model.busy,"Acknowledged original uBlock install refreshes the registry once")}
        do{let f=Fixture();f.start();f.model.installOriginalUBlock(from:window);f.model.close();f.answers.first?(.success(id));f.flush();check(f.model.isClosed && f.cancels==1 && f.loads==1,"Closing manager retires original uBlock work and ignores its late reply")}
        print("Native CRX and original uBlock installation actions: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
