import Foundation
@testable import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id="cjpalhdlnbpafiamejdnhcphjbkeiagm"
    @MainActor final class Profile{}
    @MainActor final class Fixture {
        let profile=Profile()
        var valid=true,ready=true,queue:[@MainActor()->Void]=[],deadlines:[@MainActor()->Void]=[]
        var invoked:[EngineExtensionInstallationCommand]=[],cancelled=0,replies:[Result<String,EngineExtensionCatalogFailure>]=[]
        var answer:EngineExtensionInstallationSession<Profile>.Completion?,gate:(@MainActor()->Bool)?
        var synchronous=false,reenterOnCancel=false,onScope:(@MainActor()->Void)?
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original/profile",isCurrent:{[weak self] in self?.onScope?();return self?.valid==true})!
        lazy var session=EngineExtensionInstallationSession(scope:scope,isReady:{[weak self] in self?.ready==true},schedule:{[weak self] in self?.queue.append($0)},startTimeout:{[weak self] expired in self?.deadlines.append(expired);return {}},invoke:{[weak self] scope,command,gate,answer in
            guard let self else{return {}}
            precondition(scope.profile === self.profile && scope.directory=="/original/profile")
            self.invoked.append(command);self.answer=answer;self.gate=gate
            if self.synchronous{answer(.success(Checks.id))}
            return{[weak self] in guard let self else{return};self.cancelled+=1;if self.reenterOnCancel{answer(.success(Checks.id))}}
        })
        func install(_ command:EngineExtensionInstallationCommand)->Bool{session.install(command){[weak self] in self?.replies.append($0)}}
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
    }
    @MainActor static func main()throws {
        check(EngineExtensionInstallationDestination.webStore.url.absoluteString=="https://chromewebstore.google.com/","Store action opens the real Chromium store")
        check(EngineExtensionInstallationDestination.originalUBlockReleases.url.absoluteString=="https://github.com/gorhill/uBlock/releases","Original uBlock uses its upstream releases, separately from store")
        func store(_ input: String) -> String? {
            EngineExtensionInstallationDestination(storeInput: input)?.url.absoluteString
        }
        let home = "https://chromewebstore.google.com/"
        let suggestions = EngineExtensionSuggestion.matching(" \n ")
        let expected = [
            "Privacy Badger": "pkehgijcmpdhfbdbbnkijodmdjhbjlgp",
            "uBlock Origin Lite": "ddkjiahejlhfcafbddmgiahcphecmpfh",
            "Dark Reader": "eimadpbcbfnmbkopoojfekhnkhdbieeh",
            "Just Read": "dgmanlpmmkibanfdgjocnabmcaclkmod",
            "Tab Session Manager": "iaiomicjabeggjcfkbimgmglanimpnae",
            "Notion Web Clipper": "knheggckgoiihginacbkhaalnibhilkk"
        ]
        check(suggestions.count == expected.count && Set(suggestions.map(\.id)).count == expected.count &&
              suggestions.allSatisfy { expected[$0.name] == $0.id && ExtensionMarketplace.listing(at: $0.listing.url) == $0.listing },
              "Each Discover card maps to its exact canonical Chrome Web Store listing")
        check(EngineExtensionSuggestion.Category.allCases.allSatisfy { category in
            let group = EngineExtensionSuggestion.matching("", category: category)
            return !group.isEmpty && group.allSatisfy { $0.category == category }
        }, "Every Discover category is browsable with no search term")
        check(EngineExtensionSuggestion.matching("  TRACKERS   badger  ", category: .privacy).map(\.name) == ["Privacy Badger"] &&
              EngineExtensionSuggestion.matching("badger", category: .reading).isEmpty &&
              EngineExtensionSuggestion.matching("no such extension").isEmpty,
              "Local search combines case-insensitive names, descriptions and the active category")
        let readerID = expected["Dark Reader"]!
        check(EngineExtensionSuggestion.matching(readerID).map(\.id) == [readerID] &&
              EngineExtensionSuggestion.matching(home + "detail/dark-reader/" + readerID + "?hl=en#reviews").map(\.id) == [readerID],
              "An exact extension ID or trusted listing selects only its matching card")
        check(EngineExtensionSuggestion.matching(id).isEmpty &&
              EngineExtensionSuggestion.matching("ublock").map(\.name) == ["uBlock Origin Lite"],
              "The original uBlock Origin package never appears as a generic store suggestion")
        check(["ublock", "Original uBlock Origin", "uBO", "ad blocker", "full ublock", id,
               home + "detail/ublock-origin/" + id].allSatisfy {
            EngineExtensionSuggestion.matchesOriginalUBlock($0)
        }, "Original uBlock searches surface its separate installer by name, ID or listing")
        check(EngineExtensionSuggestion.matchesOriginalUBlock(id, category: .reading) &&
              EngineExtensionSuggestion.matchesOriginalUBlock(home + "detail/ublock-origin/" + id, category: .productivity),
              "A pasted original uBlock ID or link overrides a previously selected category")
        check(EngineExtensionSuggestion.matchesOriginalUBlock("", category: .privacy) &&
              !EngineExtensionSuggestion.matchesOriginalUBlock("ublock", category: .reading) &&
              ["", "uBlock Origin Lite", "Dark Reader", readerID, "https://unrelated.example/ublock",
               "ddkjiahejlhfcafbddmgiahcphecmpfh"].allSatisfy {
                  !EngineExtensionSuggestion.matchesOriginalUBlock($0)
              }, "Lite and unrelated requests stay separate from the original in Discover")
        check(store("   ") == home, "An empty marketplace request browses the store home")
        check(store(" privacy badger ") == home + "search/privacy%20badger", "Marketplace names open the matching store results")
        check(store("猫 / C++ #1?x&y%") == home + "search/%E7%8C%AB%20%2F%20C%2B%2B%20%231%3Fx%26y%25",
              "Unicode and URL delimiters remain one search term without adding paths, fragments or parameters")
        for input in [id, home + "detail/example/" + id + "?hl=en&utm_source=fixture#overview",
                      "https://chrome.google.com/webstore/detail/example/" + id] {
            check(store(input) == home + "detail/" + id, "Only the extension ID reaches the canonical listing")
        }
        for input in ["https://example.org/detail/" + id, home + "detail/bad", "file:///tmp/private",
                      "//unrelated.example/private", ".", "..", "one\ntwo", String(repeating: "a", count: 513)] {
            check(store(input) == nil, "Malformed links and invalid queries cannot fall through to a Web Store search")
        }
        let storeID = String(repeating: "a", count: 32)
        let directLink = home + "detail/a-misleading-name/" + storeID + "?source=tracking#reviews"
        check(EngineExtensionSuggestion.matching(storeID).isEmpty &&
              EngineExtensionSuggestion.directListing(directLink)?.id == storeID &&
              EngineExtensionSuggestion.directListing(" " + storeID + " ")?.url.absoluteString == home + "detail/" + storeID &&
              EngineExtensionSuggestion.directListing("https://chrome.google.com/webstore/detail/example/" + storeID)?.id == storeID,
              "Direct discovery identifies unlisted packages locally and discards the supplied title and tracking data")
        check([id, home + "detail/ublock-origin/" + id, "ublock", "", "https://example.org/detail/" + storeID,
               home + "detail/bad", storeID + "\nother"].allSatisfy { EngineExtensionSuggestion.directListing($0) == nil },
              "Original uBlock, search terms and malformed links cannot become direct store offers")
        let committed = URL(string: home + "detail/sample/" + storeID + "?hl=en")!
        let visible = URL(string: home + "detail/" + storeID + "#overview")!
        let empty = try EngineExtensionCatalog(data: Data(#"{"extensions":[]}"#.utf8))
        func listing(_ address: URL, loading: Bool = false, isPrivate: Bool = false) -> String? {
            EngineExtensionStoreListing.reviewable(committed: committed, visible: address, loading: loading,
                                                    isPrivate: isPrivate, catalog: empty)?.id
        }
        check(listing(visible) == storeID, "A matching committed listing can be reviewed without copying its ID")
        check(listing(visible, loading: true) == nil && listing(visible, isPrivate: true) == nil,
              "Provisional navigation and private browsing cannot offer a store install")
        let original = URL(string: home + "detail/" + id)!
        check(listing(original) == nil && listing(URL(string: home + "search/" + storeID)!) == nil,
              "A different visible listing or search page cannot use the earlier document")
        check(EngineExtensionStoreListing.reviewable(committed: original, visible: original, loading: false,
                                                     isPrivate: false, catalog: empty) == nil,
              "Original uBlock keeps its dedicated pinned release review")
        func canReview(_ worker: String, legacy: String, version: Int = 3, chromium: Bool = true) -> Bool {
            let bytes = Data(#"{"name":"Example","version":"1","manifest_version":\#(version),"background":{"service_worker":"\#(worker)","scripts":["\#(legacy)"],"type":"module"}}"#.utf8)
            let resources = [
                ExtensionZIPEntry(path: "manifest.json", isDirectory: false, data: bytes),
                ExtensionZIPEntry(path: "background.js", isDirectory: false, data: Data()),
                ExtensionZIPEntry(path: "other.js", isDirectory: false, data: Data())
            ]
            return (try? ExtensionPackage.inspectedManifest(resources, chromiumStoreReview: chromium)) != nil
        }
        check(canReview("background.js", legacy: "background.js"),
              "Chromium can review an MV3 cross-browser package with the same worker and fallback script")
        check(!canReview("background.js", legacy: "background.js", chromium: false) &&
              !canReview("background.js", legacy: "background.js", version: 2),
              "WebKit imports and Manifest V2 retain the original background checks")
        check(!canReview("background.js", legacy: "other.js") && !canReview("missing.js", legacy: "missing.js") &&
              !canReview("background.js", legacy: "../background.js"),
              "A distinct, missing or unsafe fallback script cannot pass review")
        guard let unpacked=EngineExtensionInstallationCommand(kind:.unpacked,url:URL(fileURLWithPath:"/tmp/Original uBlock \"sample\"",isDirectory:true)),let crx=EngineExtensionInstallationCommand(kind:.crx,url:URL(fileURLWithPath:"/tmp/extension.crx")) else {
            check(false,"Native chooser selections become installation commands");print("Installation: \(count) checks, \(failures) failures");exit(1)
        }
        let args=(try JSONSerialization.jsonObject(with:Data(unpacked.argumentsJSON.utf8))) as? [String:String]
        check(args==["path":"/tmp/Original uBlock \"sample\""],"Unpacked service receives the exact selected path with JSON escaping")
        check(crx.kind == .crx && crx.path=="/tmp/extension.crx","CRX choice retains its separate ordinary installer")
        for url in [URL(string:"https://example.com/extension.crx")!,URL(string:"file://remote/tmp/extension.crx")!,URL(fileURLWithPath:"/"),URL(fileURLWithPath:"/tmp/invalid\0path")] {
            check(EngineExtensionInstallationCommand(kind:.unpacked,url:url)==nil,"Invalid remote or root package location is refused")
        }
        check(EngineExtensionInstallationCommand(kind:.crx,url:URL(fileURLWithPath:"/tmp/extension.zip"))==nil,"ZIP is not silently sent to CRX installer")
        check(try EngineExtensionInstallationCommand.installedID(from:Data("{\"id\":\"cjpalhdlnbpafiamejdnhcphjbkeiagm\"}".utf8))==id,"Actual native installed-ID reply succeeds")
        for raw in ["{}","{\"ok\":true}","{\"id\":\"../bad\"}","{\"id\":\"qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq\"}","[]"] {
            check((try? EngineExtensionInstallationCommand.installedID(from:Data(raw.utf8)))==nil,"Malformed install result cannot claim installation")
        }
        do{_ = try EngineExtensionInstallationCommand.installedID(from:Data("{\"error\":\"Policy refused\"}".utf8));check(false,"Native install error is surfaced")}catch{check(error as? EngineExtensionCatalogFailure == .engine("Policy refused"),"Native install error is surfaced")}
        do{let f=Fixture();check(f.install(unpacked) && f.session.busy && f.invoked.isEmpty,"Explicit install defers native side effect");check(!f.install(crx),"Concurrent selection cannot replace pending install");f.flush();check(f.invoked==[unpacked] && f.gate?()==true,"Dispatch carries only original scope and selected package");f.answer?(.success(id));f.answer?(.success(id));check(f.replies.count==1 && (try? f.replies.first?.get())==id && !f.session.busy,"Installed result is consumed once");check(f.cancelled==1,"Completed transaction releases native reply token")}
        do{let f=Fixture();_ = f.install(unpacked);f.valid=false;f.flush();check(f.invoked.isEmpty && f.replies==[.failure(.cancelled)],"Revoked profile never receives a queued install")}
        do{let f=Fixture();_ = f.install(unpacked);f.flush();let late=f.answer;f.session.cancel();late?(.success(id));check(f.replies==[.failure(.cancelled)] && f.gate?()==false,"Cancellation fences a late native install reply")}
        do{let f=Fixture();_ = f.install(unpacked);f.flush();f.valid=false;f.answer?(.success(id));check(f.replies==[.failure(.cancelled)],"Success for a lost scope is not published")}
        do{let f=Fixture();_ = f.install(unpacked);f.flush();f.onScope={[weak f] in f?.ready=false};f.answer?(.success(id));check(f.replies==[.failure(.cancelled)],"Engine shutdown during final native scope check cannot publish success")}
        do{let f=Fixture();_ = f.install(unpacked);f.flush();let late=f.answer;f.deadlines.last?();late?(.success(id));check(f.replies==[.failure(.timedOut)] && f.invoked.count==1 && !f.session.busy,"Timeout reports uncertainty without replaying side effect")}
        do{let f=Fixture();f.ready=false;_ = f.install(crx);f.flush();check(f.invoked.isEmpty && f.replies==[.failure(.cancelled)],"Stopped engine cannot receive an install")}
        do{let f=Fixture();f.synchronous=true;f.reenterOnCancel=true;_ = f.install(unpacked);f.flush();check(f.replies==[.success(id)] && f.cancelled==1 && !f.session.busy,"Synchronous reply and cancellation reentry remain one-shot")}
        do{let f=Fixture();f.reenterOnCancel=true;_ = f.install(unpacked);f.flush();f.session.cancel();_ = f.install(crx);f.flush();check(f.replies==[.failure(.cancelled)] && f.invoked==[unpacked,crx] && f.session.busy,"Old cancellation callback cannot consume a subsequent install");f.answer?(.success(id));check(f.replies==[.failure(.cancelled),.success(id)],"Subsequent transaction retains its own completion")}
        print("Installation: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
