import AppKit
import BrowserCore

@main struct Checks {
    @MainActor static var count=0,failures=0
    @MainActor static func check(_ value:Bool,_ name:String){count+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static let a=String(repeating:"a",count:32),b=String(repeating:"b",count:32),c=String(repeating:"c",count:32),d=String(repeating:"d",count:32)
    static func catalog(_ values:[(String,Bool,Int?,Bool)] = [(b,true,nil,false),(c,true,2,false),(a,true,0,false),(d,false,nil,false)]) throws -> EngineExtensionCatalog {
        let rows:[[String:Any]]=values.map{id,enabled,pin,blocked in
            var r:[String:Any]=["id":id,"name":"Catalog "+String(id.prefix(1)),"version":"1","description":"","state":"enabled","location":"internal","enabled":enabled,
                "incognito":false,"fileAccess":false,"userScriptsAvailable":false,"userScripts":false,"pinned":pin != nil,"mayModify":true,"blockedByPolicy":blocked,
                "permissions":[],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":NSNull(),"homepageUrl":NSNull(),"path":NSNull()]
            if let pin{r["pinnedIndex"]=pin};return r
        }
        return try EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":rows]))
    }
    static func states() throws -> [String:EngineExtensionActionState] {
        let rows:[String:Any]=[a:["title":"Pinned A","badgeText":"","popup":"","enabled":true],
            c:["title":"Pinned C","badgeText":"","popup":"","enabled":true],
            b:["title":"Regular B","badgeText":"10","popup":"","enabled":false],
            d:["title":"Disabled D","badgeText":"","popup":"","enabled":true]]
        return try EngineExtensionActionState.decode(rows,extensionIDs:[a,b,c,d])
    }
    @MainActor static func main() throws {
        _ = NSApplication.shared;NSApp.setActivationPolicy(.prohibited)
        var current=true,invoked:[String]=[]
        let menu=BrowserNativeExtensionMenu.make(catalog:try catalog(),states:try states(),isCurrent:{current},perform:{invoked.append($0)})
        check(menu.items.map{$0.title} == ["Pinned A","Pinned C","", "Regular B · 10"],"Actual pin indexes order pinned actions before native-order regular actions")
        check(menu.items[2].isSeparatorItem && !menu.autoenablesItems,"Only a real group boundary creates a separator")
        check(!menu.items[3].isEnabled,"A nonvisible native action stays disabled")
        menu.performActionForItem(at:0);check(invoked==[a],"Actual NSMenu action dispatches its original native ID")
        menu.performActionForItem(at:0);check(invoked==[a],"A selected menu item cannot run a second time")
        current=false;menu.performActionForItem(at:1);check(invoked==[a],"A stale source cannot dispatch an extension action")
        current=true;menu.performActionForItem(at:1);check(invoked==[a],"A consumed stale menu action cannot resurrect")
        menu.performActionForItem(at:3);check(invoked==[a],"Programmatic invocation cannot bypass a disabled action")
        let missing=BrowserNativeExtensionMenu.make(catalog:try catalog(),states:[:],isCurrent:{true},perform:{_ in check(false,"Absent action executed")})
        check(missing.items.count==1 && !missing.items[0].isEnabled && missing.items[0].title=="No extension actions on this page","Missing native actions show an explicit nonaction state")
        let empty=BrowserNativeExtensionMenu.make(catalog:try catalog([]),states:[:],isCurrent:{true},perform:{_ in check(false,"Empty registry action executed")})
        check(empty.items.count==1 && empty.items[0].title=="No extensions installed" && !empty.items[0].isEnabled,"An empty registry remains distinct from absent actions")
        let policy=BrowserNativeExtensionMenu.make(catalog:try catalog([(a,true,nil,true)]),states:try states(),isCurrent:{true},perform:{_ in check(false,"Policy-blocked action executed")})
        check(policy.items.count==1 && !policy.items[0].isEnabled,"Policy-blocked catalog entries never become action items")
        var reviews = 0
        let listingMenu = BrowserNativeExtensionMenu.make(catalog: try catalog([]), states: [:], isCurrent: { current },
            perform: { _ in check(false, "Review cannot run an extension action") }, reviewListing: { reviews += 1 })
        check(listingMenu.items.map(\.title) == ["Review This Extension…"], "A first-time installation has a direct toolbar action")
        listingMenu.performActionForItem(at: 0)
        listingMenu.performActionForItem(at: 0)
        check(reviews == 1, "Each listing action can request only one review")
        let expired = BrowserNativeExtensionMenu.make(catalog: try catalog(), states: try states(), isCurrent: { current },
            perform: { _ in }, reviewListing: { reviews += 1 })
        current = false
        expired.performActionForItem(at: 0)
        check(reviews == 1 && expired.items[1].isSeparatorItem && expired.items[2].title == "Pinned A",
              "Expired listing actions cannot start a review and pinned actions keep their own section")
        let existing = URL(string: "https://chromewebstore.google.com/detail/" + a)!
        let installed = try catalog([(a, false, nil, true)])
        check(EngineExtensionStoreListing.reviewable(committed: existing, visible: existing,
            loading: false, isPrivate: false, catalog: installed) == nil, "An installed ID cannot be replaced, even if policy disables it")
        print("Native extension menu: \(count) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
