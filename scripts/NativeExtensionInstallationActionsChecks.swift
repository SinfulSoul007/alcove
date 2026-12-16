import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let id="cjpalhdlnbpafiamejdnhcphjbkeiagm"
    @MainActor final class Profile{}
    @MainActor final class Fixture {
        let profile=Profile(),profileID=UUID()
        var valid=true,enabled=true,browseResult=true,synchronous=false,reenterOnCancel=false
        var loads=0,cancels=0,windows:[ObjectIdentifier]=[],destinations:[EngineExtensionInstallationDestination]=[]
        var catalog = try! EngineExtensionCatalog(data: Data(#"{"extensions":[]}"#.utf8))
        var queue:[@MainActor()->Void]=[],answers:[BrowserNativeExtensionInstallationActions.Completion]=[]
        lazy var scope=EngineExtensionCatalogScope(profile:profile,directory:"/original/profile",isCurrent:{[weak self] in self?.valid==true})!
        lazy var actions=BrowserNativeExtensionInstallationActions(isCurrent:{[weak self] in self?.valid==true},browse:{[weak self] destination in guard let self else{return false};self.destinations.append(destination);return self.browseResult},loadUnpacked:{[weak self] window,answer in
            guard let self else{return {}};self.windows.append(ObjectIdentifier(window));self.answers.append(answer)
            if self.synchronous{answer(.success(Checks.id))}
            return{[weak self] in guard let self else{return};self.cancels+=1;if self.reenterOnCancel{answer(.success(Checks.id))}}
        })
        lazy var model=BrowserNativeExtensionManagerModel(profileID:profileID,profileName:"Original Profile",installationActions:enabled ? actions:nil,makeSession:{[unowned self] changed in
            EngineExtensionManagementSession(scope:scope,isReady:{true},schedule:{[weak self] in self?.queue.append($0)},startTimeout:{_ in {}},load:{[weak self] _,gate,answer in
                guard let self,gate() else{return {}};self.loads+=1;answer(.success(self.catalog));return {}
            },mutate:{_,_,_,answer in answer(.failure(.unavailable));return {}},changed:changed)
        })
        func flush(){var budget=0;while !queue.isEmpty{queue.removeFirst()();budget+=1;precondition(budget<100)}}
        func start(){model.refresh();flush()}
    }
    @MainActor static func main(){
        guard CaptureRuntime.qualified() else{print("Requires qualified disposable macOS 26 / Xcode 26.5 CI.");exit(78)}
        _ = NSApplication.shared
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:450),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;defer{window.close()}
        do {
            let f = Fixture(), item = EngineExtensionSuggestion.matching("Dark Reader").first!
            var attemptedReinstall = false
            f.actions.reviewStore = { _, _, _ in attemptedReinstall = true; return {} }
            f.start()
            check(f.model.section == .discover && f.destinations.isEmpty && f.windows.isEmpty,
                  "An empty normal profile shows local suggestions without any navigation or installer")
            f.model.query = "my installed filter"
            f.model.openSuggestion(item)
            check(f.destinations.map(\.url) == [item.listing.url] && f.windows.isEmpty && f.model.query == "my installed filter",
                  "A suggestion opens only its listing and preserves the independent installed filter")
            let row: [String: Any] = [
                "id": item.id, "name": "Installed under a different name", "version": "1", "description": "",
                "state": "disabled", "location": "internal", "enabled": false, "incognito": false, "fileAccess": false,
                "userScriptsAvailable": false, "userScripts": false, "pinned": false, "mayModify": false,
                "blockedByPolicy": true, "permissions": [], "sites": [], "errors": [],
                "siteAccess": NSNull(), "optionsUrl": NSNull(), "homepageUrl": NSNull(), "path": NSNull()
            ]
            var sameName = row
            sameName["id"] = String(repeating: "a", count: 32)
            let installer = Fixture()
            installer.actions.reviewStore = { [weak installer] _, _, answer in
                installer?.answers.append(answer)
                return {}
            }
            installer.start()
            installer.model.storeInput = item.name
            installer.model.query = "earlier filter"
            installer.model.reviewSelection(.suggestion(item.listing), from: window)
            installer.catalog = try! EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [sameName, row]]))
            installer.answers.first?(.success(item.id))
            check(installer.model.busy && installer.model.section == .discover && installer.model.query == "earlier filter",
                  "A successful installer reply waits for the profile registry before showing an extension")
            installer.flush()
            check(installer.model.section == .installed && installer.model.filteredEntries.map(\.id) == [item.id] &&
                  installer.model.query == row["name"] as? String && installer.model.storeInput == item.name,
                  "A fresh registry reveals only the newly installed ID and preserves the Discover search")
            installer.model.query = ""
            check(installer.model.filteredEntries.count == 2, "Show All clears post-install focus even for matching names")
            installer.model.section = .discover
            installer.model.loadUnpacked(from: window)
            installer.answers.last?(.success(id))
            installer.flush()
            check(installer.model.section == .discover && installer.model.query.isEmpty,
                  "An unconfirmed installation never selects an unrelated catalog row")
            installer.model.loadUnpacked(from: window)
            installer.answers.last?(.success(item.id))
            installer.valid = false
            installer.flush()
            check(installer.model.isClosed && installer.model.catalog == nil && installer.model.query.isEmpty &&
                  installer.model.installationStatus == nil,
                  "Losing the owner during refresh cannot reveal an entry from the previous catalog")
            installer.model.close()
            var disabled = row
            disabled["blockedByPolicy"] = false
            var active = disabled
            active["state"] = "ENABLED"
            active["enabled"] = true
            var broken = active
            broken["errors"] = ["Startup failed"]
            for (record, status) in [(row, NativeExtensionInstallStatus.blocked), (disabled, .disabled),
                                     (active, .enabled), (broken, .needsAttention), (sameName, .unconfirmed)] {
                let registry = try! EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [record]]))
                check(NativeExtensionInstallStatus(id: item.id, catalog: registry) == status,
                      "Store installation reports \(status) from the exact row in the fresh profile catalog")
            }
            check(NativeExtensionInstallStatus(id: item.id, catalog: nil) == .unconfirmed,
                  "A failed post-install catalog read cannot announce an enabled extension")
            f.model.section = .discover
            f.catalog = try! EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [row, sameName]]))
            f.model.refresh()
            f.model.openSuggestion(item)
            check(f.destinations.count == 1 && f.model.busy, "A pending registry refresh suppresses a stale suggestion")
            f.flush()
            f.model.reviewSelection(.suggestion(item.listing), from: window)
            check(!attemptedReinstall && !f.model.busy, "An installed suggestion cannot start a second package review")
            f.model.openSuggestion(item)
            check(f.model.section == .installed && f.model.filteredEntries.map(\.id) == [item.id] &&
                  f.destinations.count == 1 && f.windows.isEmpty,
                  "An installed ID resolves to local management, including a policy-disabled copy with a different name")
            f.model.query = "different name"
            check(f.model.filteredEntries.count == 2, "Editing the installed search leaves the exact-ID focus and finds both names")
            let link = "https://chromewebstore.google.com/detail/another-title/" + String(repeating: "a", count: 32) + "?src=test#reviews"
            f.model.query = link
            check(f.model.filteredEntries.map(\.id) == [String(repeating: "a", count: 32)],
                  "A pasted store URL in Installed matches the exact entry regardless of the name")
            f.model.section = .discover
            f.model.browseStore(link)
            check(f.model.section == .installed && f.model.filteredEntries.map(\.id) == [String(repeating: "a", count: 32)] &&
                  f.destinations.count == 1 && f.windows.isEmpty,
                  "Submitting an uncurated installed extension opens only its local controls without a store request")
            f.model.section = .discover
            f.valid = false
            f.model.browseStore(link)
            check(f.model.section == .discover && f.destinations.count == 1 && f.windows.isEmpty,
                  "Revoked discovery cannot hand off a pasted link to a different profile")
            f.model.openSuggestion(EngineExtensionSuggestion.matching("Privacy Badger").first!)
            check(f.destinations.count == 1 && f.windows.isEmpty && f.model.installationError == .unavailable,
                  "A revoked profile cannot open a suggestion")
            let restricted = Fixture()
            restricted.enabled = false
            restricted.start()
            restricted.model.section = .discover
            restricted.model.openSuggestion(item)
            check(restricted.model.section == .installed && restricted.destinations.isEmpty && restricted.windows.isEmpty,
                  "A management-only window has no Discover route")
        }
        do{let f=Fixture();f.enabled=false;f.start();f.model.browse(.webStore);f.model.loadUnpacked(from:window);check(!f.model.hasInstallationActions && f.destinations.isEmpty && f.windows.isEmpty,"Existing callers without installer retain their manager-only behavior")}
        do{let f=Fixture();f.start();f.model.browse(.webStore);f.model.browse(.originalUBlockReleases);check(f.model.hasInstallationActions && f.destinations.map{$0.url.absoluteString}==["https://chromewebstore.google.com/","https://github.com/gorhill/uBlock/releases"],"Manager sends the two real destinations through its original native browse capability")}
        do {
            let f = Fixture()
            f.start()
            f.model.query = "local filter"
            check(f.destinations.isEmpty, "Filtering installed extensions never sends a store search")
            f.model.browseStore("privacy badger")
            f.model.browseStore(id)
            check(f.destinations.map { $0.url.absoluteString } == [
                "https://chromewebstore.google.com/search/privacy%20badger",
                "https://chromewebstore.google.com/detail/" + id
            ] && f.model.query == "local filter" && f.windows.isEmpty,
            "Explicit store requests use the original profile without altering the installed filter or starting installation")
            f.model.browseStore("https://unrelated.example/listing")
            check(f.destinations.count == 2 && f.model.errorMessage != nil, "An unrelated link produces a local, visible error")
            f.valid = false
            f.model.browseStore("another extension")
            check(f.destinations.count == 2 && f.model.installationError == .unavailable, "A lost profile cannot dispatch a store search")
        }
        do {
            let f = Fixture()
            let directory = URL(fileURLWithPath: "/original/profile", isDirectory: true)
            let path = "/original/profile/AlcoveExtensions/\(f.profileID.uuidString)/E385A5F7-7B15-4AA7-96DC-F7CA1C6423CD/ea3a7030a6b513cf99a673fd13f8cd89ece91dcb00ba44fd80d3db92f0a5ad51"
            let unpackedID = String(repeating: "g", count: 32)
            var installs = 0
            f.actions.originalUBlockProfileDirectory = directory
            let row: [String: Any] = [
                "id": unpackedID, "name": "uBlock Origin", "version": "1.77.0", "description": "",
                "state": "disabled", "location": "unpacked", "enabled": false, "incognito": false, "fileAccess": false,
                "userScriptsAvailable": false, "userScripts": false, "pinned": false, "mayModify": false,
                "blockedByPolicy": true, "permissions": [], "sites": [], "errors": [],
                "siteAccess": NSNull(), "optionsUrl": NSNull(), "homepageUrl": NSNull(), "path": path
            ]
            var namesake = row
            namesake["id"] = id
            namesake["path"] = path + "-copy"
            var completion: BrowserNativeExtensionInstallationActions.Completion?
            f.actions.installOriginalUBlock = { _, answer in installs += 1; completion = answer; return {} }
            f.start()
            f.model.section = .discover
            f.model.installOriginalUBlock(from: window)
            f.catalog = try! EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [row, namesake]]))
            completion?(.success(id))
            f.flush()
            check(f.model.section == .discover && f.model.installationStatus == .unconfirmed,
                  "An original uBlock reply cannot select a namesake with a different unpacked directory")
            let installed = f.model.installedOriginalUBlock!
            f.model.installOriginalUBlock(from: window)
            f.model.manageOriginalUBlock(installed)
            check(installs == 1 && f.model.section == .installed && f.model.filteredEntries.map(\.id) == [unpackedID],
                  "Original uBlock opens its local registry row without reinstalling or selecting a namesake")
            f.model.section = .discover
            f.model.category = .reading
            f.model.storeInput = "https://chromewebstore.google.com/detail/ublock-origin/" + id + "?hl=en#reviews"
            f.model.browseStore(f.model.storeInput)
            check(f.model.section == .installed && f.model.filteredEntries.map(\.id) == [unpackedID] &&
                  f.destinations.isEmpty && installs == 1,
                  "Submitting the original Store URL manages the verified unpacked release instead of a Store-ID namesake")
            f.model.section = .discover
            f.catalog = try! EngineExtensionCatalog(data: JSONSerialization.data(withJSONObject: ["extensions": [namesake]]))
            f.model.refresh(); f.flush()
            f.model.manageOriginalUBlock(installed)
            check(f.model.installedOriginalUBlock == nil && f.model.section == .discover && installs == 1,
                  "A stale Manage button cannot install a package or focus a different extension after removal")
        }
        do {
            let f = Fixture()
            var reviews: [ObjectIdentifier] = [], storeReviews = 0
            f.actions.installOriginalUBlock = { owner, _ in reviews.append(ObjectIdentifier(owner)); return {} }
            f.actions.reviewStore = { _, _, _ in storeReviews += 1; return {} }
            f.start()
            let manager = BrowserNativeExtensionManagerWindow(model: f.model, sourceWindow: window, closed: {})
            defer { manager.close() }
            let owner = ObjectIdentifier(manager.window!)
            let link = "https://chromewebstore.google.com/detail/ublock-origin/" + id + "?src=share#reviews"
            for input in [id, link] {
                f.model.storeInput = input
                check(reviews.isEmpty && f.destinations.isEmpty, "Typing an exact original uBlock listing never starts a download")
                f.model.browseStore(input)
                f.model.browseStore(input)
                check(reviews == [owner] && f.model.busy && storeReviews == 0 && f.destinations.isEmpty,
                      "Submitting original uBlock starts only its dedicated review in the owning manager")
                _ = f.model.cancelInstallation()
                reviews.removeAll()
            }
            f.model.storeInput = "uBlock Origin Lite"
            f.model.browseStore(id)
            check(reviews.isEmpty && f.destinations.isEmpty, "A stale original listing cannot act on an edited search")
            f.model.browseStore(f.model.storeInput)
            check(f.destinations.map { $0.url.absoluteString } == ["https://chromewebstore.google.com/search/uBlock%20Origin%20Lite"] &&
                  reviews.isEmpty, "An ordinary Lite search keeps the Chrome Web Store route")
            f.model.storeInput = id
            f.valid = false
            f.model.browseStore(id)
            check(reviews.isEmpty && storeReviews == 0 && f.destinations.count == 1,
                  "A revoked owner cannot submit the original release for review")
        }
        do {
            let f = Fixture()
            let pasted = try! ExtensionStoreLocation(String(repeating: "b", count: 32))
            let original = try! ExtensionStoreLocation(id)
            var requested: [String] = []
            f.actions.reviewStore = { [weak f] selection, owner, answer in
                guard let f else { return {} }
                requested.append(selection.listing.id)
                f.windows.append(ObjectIdentifier(owner))
                f.answers.append(answer)
                return { [weak f] in f?.cancels += 1 }
            }
            f.start()
            f.model.storeInput = "https://chromewebstore.google.com/detail/name/" + pasted.id + "?hl=en#listing"
            check(f.model.canReview(.pasted(pasted)) && requested.isEmpty, "Recognizing a pasted store ID never starts a download")
            f.model.reviewSelection(.pasted(original), from: window)
            f.model.section = .installed
            f.model.reviewSelection(.pasted(pasted), from: window)
            f.model.section = .discover
            f.model.storeInput = original.id
            f.model.reviewSelection(.pasted(original), from: window)
            f.model.reviewSelection(.pasted(pasted), from: window)
            check(requested.isEmpty, "A stale result, another section and the original uBlock ID cannot start generic review")
            f.model.storeInput = pasted.id
            f.model.reviewSelection(.pasted(pasted), from: window)
            f.model.reviewSelection(.pasted(pasted), from: window)
            check(requested == [pasted.id] && f.windows == [ObjectIdentifier(window)] && f.model.busy &&
                  f.destinations.isEmpty, "An explicit action requests a single native review for the exact extension and window")
            check(f.model.cancelInstallation() && f.cancels == 1, "Manager cancellation ends the pending native review")
            f.answers.first?(.success(pasted.id))
            f.flush()
            check(f.loads == 1 && !f.model.busy, "A late store reply cannot refresh after cancellation")
            let lite = EngineExtensionSuggestion.matching("uBlock Origin Lite").first!.listing
            f.model.storeInput = "ublock"
            f.model.category = .reading
            f.model.reviewSelection(.suggestion(lite), from: window)
            f.model.category = .privacy
            f.model.reviewSelection(.pasted(lite), from: window)
            f.model.reviewSelection(.suggestion(original), from: window)
            f.model.reviewSelection(.suggestion(pasted), from: window)
            f.model.storeInput = lite.id
            f.model.reviewSelection(.suggestion(lite), from: window)
            check(requested == [pasted.id], "Hidden, unlisted, pasted and original uBlock results never reuse a stale Add button")
            f.model.storeInput = "ublock"
            let choice = ExtensionDiscoverySelection.suggestion(lite)
            f.model.reviewSelection(choice, from: window)
            f.model.reviewSelection(choice, from: window)
            check(requested == [pasted.id, lite.id] && f.model.busy && f.destinations.isEmpty &&
                  f.windows == Array(repeating: ObjectIdentifier(window), count: 2),
                  "Add to Alcove reviews the visible Lite suggestion once in its original window without store navigation")
            f.model.category = .reading
            check(f.model.category == .privacy && choice.isVisible(in: f.model.storeInput, category: f.model.category),
                  "A category change cannot hide a suggestion awaiting review")
            f.model.storeInput = ""
            f.model.category = nil
            check(f.model.storeInput == "ublock" && f.model.category == .privacy,
                  "A queued Show All action cannot reset the search during a download")
            check(f.model.cancelInstallation() && f.cancels == 2 && f.model.storeInput == "ublock" && f.model.category == .privacy,
                  "Cancelling a suggested extension review preserves the search and filter")
            f.model.category = .reading
            f.model.storeInput = "Dark Reader"
            check(f.model.category == .reading && f.model.storeInput == "Dark Reader",
                  "The search and category are editable again after cancellation")
            f.model.category = .privacy
            f.model.storeInput = "ublock"
            f.valid = false
            f.model.reviewSelection(choice, from: window)
            f.model.storeInput = pasted.id
            f.model.reviewSelection(.pasted(pasted), from: window)
            check(requested.count == 2, "A lost profile cannot review pasted links or suggested packages")
        }
        do{let f=Fixture();f.start();f.browseResult=false;f.model.browse(.webStore);check(f.model.installationError == .unavailable && f.model.errorMessage != nil,"Failed native browse is visibly unavailable")}
        do{let f=Fixture();f.start();f.valid=false;f.model.browse(.webStore);f.model.loadUnpacked(from:window);check(f.destinations.isEmpty && f.windows.isEmpty && f.model.installationError == .unavailable,"Revoked original profile refuses both browse and local loading")}
        do{let f=Fixture();f.start();let original=f.model.catalog;f.model.loadUnpacked(from:window);f.model.loadUnpacked(from:window);f.model.browse(.webStore);check(f.model.busy && f.windows==[ObjectIdentifier(window)] && f.destinations.isEmpty,"One manager chooser uses its exact window and suppresses repeated actions");f.model.refresh();f.flush();check(f.loads==1 && f.model.catalog==original,"Pending installation cannot refresh or optimistically change the registry");f.answers[0](.success(id));f.answers[0](.success(id));f.flush();check(f.loads==2 && !f.model.busy && f.model.installationError==nil && f.cancels==1,"One validated success refreshes the actual catalog once and retires the chooser handle")}
        do{let f=Fixture();f.start();f.model.loadUnpacked(from:window);f.answers[0](.failure(.engine("Policy refused")));f.flush();check(f.loads==1 && !f.model.busy && f.model.errorMessage=="Policy refused","Native installation failure stays visible and does not fabricate a registry change")}
        do{let f=Fixture();f.start();f.model.loadUnpacked(from:window);f.answers[0](.success("../invalid"));f.flush();check(f.loads==1 && f.model.installationError == .invalidReply,"Invalid installed ID cannot trigger a successful catalog refresh")}
        do{let f=Fixture();f.start();f.model.loadUnpacked(from:window);check(f.model.cancelInstallation(),"Close command can cancel the manager's pending chooser");f.answers[0](.success(id));f.flush();check(!f.model.busy && f.cancels==1 && f.loads==1,"Canceled chooser ignores a late install result")}
        do{let f=Fixture();f.start();f.model.loadUnpacked(from:window);f.valid=false;f.answers[0](.success(id));f.flush();check(f.loads==1 && f.model.installationError == .cancelled,"Lost original profile fences an otherwise valid completion")}
        do{let f=Fixture();f.start();f.model.loadUnpacked(from:window);f.model.close();f.answers[0](.success(id));f.flush();check(f.model.isClosed && f.cancels==1 && f.loads==1,"Manager teardown cancels chooser and fences late success")}
        do{let f=Fixture();f.synchronous=true;f.reenterOnCancel=true;f.start();f.model.loadUnpacked(from:window);f.flush();check(f.loads==2 && f.cancels==1 && !f.model.busy,"Synchronous install and cancellation reentry preserve one refresh")}
        do{let f=Fixture();f.start();let source=NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false);source.isReleasedWhenClosed=false;let controller=BrowserNativeExtensionManagerWindow(model:f.model,sourceWindow:source,closed:{});f.model.loadUnpacked(from:controller.window!);source.close();f.answers[0](.success(id));f.flush();check(f.model.isClosed && f.cancels==1 && f.loads==1,"Original source-window teardown retires manager installation");controller.close()}
        print("Native extension installation actions: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
