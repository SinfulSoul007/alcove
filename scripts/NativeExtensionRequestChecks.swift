import AppKit
import CryptoKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ label:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
    @MainActor static func run(_ body:(RequestFixture)->Void){let f=RequestFixture();body(f);f.cleanup()}
    @MainActor static func manager(_ f: RequestFixture, from source: NSWindow, profile: UUID,
                                   catalog: EngineExtensionCatalog) -> BrowserNativeExtensionManagerWindow {
        let scope = EngineExtensionCatalogScope(profile: NSObject(), directory: "/owned/profile", isCurrent: { true })!
        let actions = BrowserNativeExtensionInstallationActions(isCurrent: { true }, browse: { _ in false },
                                                                 loadUnpacked: { _, _ in {} })
        let model = BrowserNativeExtensionManagerModel(profileID: profile, profileName: "Owned",
                                                       installationActions: actions, makeSession: { changed in
            EngineExtensionManagementSession(scope: scope, isReady: { true },
                schedule: { [weak f] in f?.queue.append($0) }, startTimeout: { _ in {} },
                load: { _, gate, answer in
                    if gate() { answer(.success(catalog)) }
                    return {}
                }, mutate: { _, _, _, answer in
                    check(false, "Opening an installed listing must never mutate the registry")
                    answer(.failure(.unavailable))
                    return {}
                }, changed: changed)
        })
        model.section = .discover
        return BrowserNativeExtensionManagerWindow(model: model, sourceWindow: source, closed: {})
    }
    @MainActor static func reviewTimeouts() {
        let listing = try! ExtensionStoreLocation(String(repeating: "a", count: 32))
        for change in ["none", "reply first", "listing", "background", "stale", "other notice"] {
            run { f in
                let n = f.addWindow(), store = f.stores[n]
                f.listing = listing
                store.message = nil
                guard f.requests.reviewListing(listing, store: store) else { check(false, "Start timed review"); return }
                f.flush()
                guard f.waits.count == 1, let expire = f.lastTimeout else { check(false, "Arm review timer"); return }
                let loading = { f.anchors[n].subviews.contains { $0 is NSProgressIndicator } }
                check(loading(), "A pending review shows its spinner (\(change))")
                switch change {
                case "listing": f.listing = try! ExtensionStoreLocation(String(repeating: "b", count: 32))
                case "background": f.foreground = false
                case "stale": f.valid = false
                case "other notice": store.message = "Keep existing notice"
                default: break
                }
                f.instant = f.instant.advanced(by: .seconds(8))
                if change == "reply first" { f.reply(include: false) }
                expire(); f.flush()
                let expected: String? = ["none", "reply first"].contains(change) ?
                    "Checking installed extensions took too long. Try again." : (change == "other notice" ? "Keep existing notice" : nil)
                check(store.message == expected && !loading() && f.reviews.isEmpty && f.managerOpens == 0,
                      "Expired reviews only notify the original foreground listing (\(change))")
                store.message = nil
                expire(); f.reply(include: false); f.flush()
                check(store.message == nil && f.reviews.isEmpty && f.managerOpens == 0,
                      "Late callbacks cannot repeat the notice or start installation (\(change))")
            }
        }
    }
    @MainActor static func main(){
        _=NSApplication.shared;NSApp.setActivationPolicy(.regular)
        reviewTimeouts()
        let listing = try! ExtensionStoreLocation(String(repeating: "a", count: 32))
        run { f in
            let n = f.addWindow()
            let store = f.stores[n], window = f.windows[n]
            let tab = store.selectedID!, owner = UUID()
            let source = SourceFixture(tabID: tab, profileID: store.activeProfileID)
            store.update(tab) { $0.url = listing.url.absoluteString }
            source.presentationWindow = window
            source.metadata = BrowserPageMetadata(title: "Fixture", committedURL: listing.url.absoluteString,
                                                  favicon: nil, progress: 1)
            try! store.attachPageSource(source, ownerID: source.ownerID)
            let host = NativePageHost(frame: NSRect(x: 0, y: 0, width: 600, height: 380))
            window.contentView!.addSubview(host)
            defer { host.unbind(ownerID: owner) }
            _ = host.bind(store.pagePresentation(forTabID: tab)!, ownerID: owner)
            check(store.chromiumMarketplaceListing == nil, "A loading listing cannot offer toolbar review")
            source.page.state.isLoading = false
            check(store.chromiumMarketplaceListing == listing,
                  "A mounted Chrome Web Store page offers review for its committed listing")
            store.update(tab) { $0.url = "https://example.org/" }
            store.requestChromiumMarketplaceReview(listing)
            f.flush()
            check(store.chromiumMarketplaceListing == nil && f.waits.isEmpty,
                  "The toolbar rejects a stale click when the tab no longer names its committed listing")
            store.update(tab) { $0.url = listing.url.absoluteString }
            f.listing = listing
            store.requestChromiumMarketplaceReview(listing)
            f.flush()
            if f.waits.count == 1 { f.reply(include: false); f.flush() }
            check(f.reviews == [listing], "The mounted page routes review to its own window and catalog")
            host.unbind(ownerID: owner)
            check(store.chromiumMarketplaceListing == nil, "An unmounted page loses the toolbar review action")
        }
        run { f in
            let n = f.addWindow()
            let store = f.stores[n]
            f.listing = listing
            check(f.requests.reviewListing(listing, store: store), "An explicit store review requests the current catalog")
            f.flush()
            check(f.waits.count == 1 && f.reviews.isEmpty, "No review opens before the profile catalog returns")
            f.reply(include: false); f.flush()
            f.reply(include: false); f.flush()
            check(f.reviews == [listing] && f.menus.isEmpty && f.executes == 0,
                  "One toolbar click hands off to the listing review once without running an extension")
        }
        run { f in
            let n = f.addWindow()
            f.listing = listing
            _ = f.requests.reviewListing(listing, store: f.stores[n]); f.flush()
            f.reply(enabled: false); f.flush()
            check(f.reviews.isEmpty, "A disabled installed extension cannot be replaced by toolbar review")
        }
        for enabled in [true, false] {
            run { f in
                let other = f.addWindow(), n = f.addWindow()
                let store = f.stores[n], profile = store.activeProfileID
                let registry = f.catalog(enabled: enabled, duplicateName: true)
                let owner = manager(f, from: f.windows[n], profile: profile, catalog: registry)
                let unrelated = manager(f, from: f.windows[other], profile: profile, catalog: registry)
                let different = manager(f, from: f.windows[n], profile: UUID(), catalog: registry)
                defer { f.onManagerOpen = nil; owner.close(); unrelated.close(); different.close() }
                f.managerEnabled = true
                f.onManagerOpen = { owner.surface(); owner.model.refresh() }
                f.listing = listing
                _ = f.requests.reviewListing(listing, store: store); f.flush()
                check(f.managerOpens == 0 && f.reviews.isEmpty, "A listing waits for the original profile registry")
                f.reply(enabled: enabled); f.flush()
                f.reply(enabled: enabled); f.flush()
                check(f.managerProfiles == [profile] && f.reviews.isEmpty && f.executes == 0 &&
                      owner.model.section == .installed && owner.model.filteredEntries.map(\.id) == [listing.id] &&
                      owner.model.filteredEntries.first?.enabled == enabled,
                      "An installed listing opens its exact ID once despite duplicate names (enabled: \(enabled))")
                check(unrelated.model.section == .discover && different.model.section == .discover,
                      "A store listing leaves other source windows and profiles alone")
                owner.model.query = ""
                check(owner.model.filteredEntries.count == 2, "Clearing the listing filter restores all installed rows")
                owner.model.requestRemoval(listing.id, confirm: { _, _ in {} })
                BrowserNativeExtensionManagerWindow.focusInstalled(registry.entries[0], from: f.windows[n], profileID: profile)
                check(owner.model.query.isEmpty && owner.model.cancelRemoval(),
                      "An installed listing cannot dismiss or retarget an active removal confirmation")
            }
        }
        for change in ["listing", "profile", "window", "manager"] {
            run { f in
                let n = f.addWindow(), store = f.stores[n]
                f.managerEnabled = true; f.listing = listing
                _ = f.requests.reviewListing(listing, store: store); f.flush()
                switch change {
                case "listing": f.listing = try! ExtensionStoreLocation(String(repeating: "b", count: 32))
                case "profile": store.session.spaces[store.spaceIndex].profileID = UUID()
                case "window": NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: f.windows[n])
                default: f.managerValid = false
                }
                f.reply(); f.flush()
                check(f.managerOpens == 0 && f.reviews.isEmpty,
                      "Changing the \(change) while checking a listing prevents stale management and installation")
            }
        }
        run { f in
            let n = f.addWindow()
            f.listing = listing
            _ = f.requests.reviewListing(listing, store: f.stores[n]); f.flush()
            f.listing = try! ExtensionStoreLocation(String(repeating: "b", count: 32))
            f.reply(include: false); f.flush()
            check(f.reviews.isEmpty, "Navigating to a different store listing cannot retarget a pending review")
        }
        run { f in
            let n = f.addWindow()
            f.listing = listing
            _ = f.requests.reviewListing(listing, store: f.stores[n]); f.flush()
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: f.windows[n])
            f.reply(include: false); f.flush()
            check(f.reviews.isEmpty, "A foreground departure cancels a pending toolbar review")
        }
        run { f in
            let n = f.addWindow(), priv = f.addWindow(isPrivate: true)
            let original = try! ExtensionStoreLocation("cjpalhdlnbpafiamejdnhcphjbkeiagm")
            check(!f.requests.reviewListing(original, store: f.stores[n]) &&
                  !f.requests.reviewListing(listing, store: f.stores[priv]),
                  "Original uBlock and private windows stay outside normal Chrome Web Store review")
        }
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();_ = f.popup(b);f.flush();f.reply();f.flush();check(f.creates==0,"New popup in another window revokes the previous unhanded native request")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();_ = f.popup(a,id:"invalid");f.reply();f.flush();check(f.creates==0,"Rejected newer callback still revokes the engine's previous global promise")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.flush();_ = f.popup(b);f.flush();check(f.shows==1 && f.retires==0,"Already handed popup survives a newer pending request in another window")}
        run{f in let a=f.addWindow(),b=f.addWindow();_ = f.popup(a);f.flush();f.onCreate={f.onCreate=nil;_ = f.popup(b)};f.reply();f.flush();check(f.shows==0 && f.retires==1 && f.waits.count==2,"Reentrant newer callback retires the old create result exactly once");f.reply(1);f.flush();check(f.shows==1 && f.creates==2,"Old create cannot clear the reentrant newer pending identity")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.reply();f.flush();let lastFocus=f.events.lastIndex(of:"foreground"),lastQuery=f.events.lastIndex(of:"native");check(f.menus.count==1 && lastFocus != nil && lastQuery != nil && lastQuery! < lastFocus!,"Final foreground authority follows every reentrant native getter at menu handoff")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();let original=f.stores[a].focusedID!;f.stores[a].select(f.otherTabs[a]);f.stores[a].select(original);f.reply();f.flush();check(f.creates==0,"Tab selection A to B to A cannot resurrect the original request")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.stores[a].metadataOwnership=try! MetadataOwnership.acquire(for:f.stores[a].sessionURL);f.reply();f.flush();check(f.creates==0,"Replacing the metadata lease cannot restore an old request's authority")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.onNativeCheck={f.anchors[a].isHidden=true};f.reply();f.flush();check(f.menus.isEmpty,"Native getter hiding original anchor cannot authorize a menu handoff")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.onNativeCheck={f.foreground=false};f.reply();f.flush();check(f.menus.isEmpty,"Final native getter changing foreground cannot authorize a menu handoff")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.popup="chrome-extension://"+f.id+"/replacement.html";f.flush();check(f.creates==0,"Popup URL changed before deferred create refuses the previous resource")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.popup="";f.flush();check(f.creates==0,"Popup removed before deferred create refuses native creation")}
        run{f in let a=f.addWindow();_ = f.popup(a);f.flush();f.reply();f.actionEnabled=false;f.flush();check(f.creates==0,"Action disabled before deferred create refuses native creation")}
        run{f in let a=f.addWindow();f.sourceAvailable=false;f.open(a);f.flush();check(f.menus.count==1 && f.menus[0].items.allSatisfy{!$0.isEnabled} && f.waits.isEmpty,"Missing focused source presents unavailable feedback without registry access")}
        run{f in let a=f.addWindow();f.canResolve=false;f.open(a);f.flush();check(f.menus.count==1 && f.waits.isEmpty,"Unprepared mount presents unavailable feedback without registry access")}
        run{f in let a=f.addWindow();f.open(a);f.flush();check(f.anchors[a].subviews.contains{$0 is NSProgressIndicator} && f.anchors[a].isEnabled,"Slow catalog shows actual loading indicator and keeps second-click cancellation enabled");f.open(a);f.flush();check(!f.anchors[a].subviews.contains{$0 is NSProgressIndicator} && f.waits.count==1,"Second click cancels pending loading without starting another lookup")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.open(a);f.flush();f.open(a);f.flush();f.reply();f.flush();check(f.anchors[a].subviews.filter{$0 is NSProgressIndicator}.count==1,"Old completion cannot clear a newer request's loading indicator");f.reply(1);f.flush();check(f.menus.count==1 && !f.anchors[a].subviews.contains{$0 is NSProgressIndicator},"Current completion alone retires its own loading indicator")}
        run{f in let a=f.addWindow();f.open(a);f.flush();f.windows[a].orderOut(nil);f.reply();f.flush();check(f.menus.isEmpty && !f.anchors[a].subviews.contains{$0 is NSProgressIndicator},"Departed window stays silent and releases its loading indicator")}
        print("Native extension requests: \(count) checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
