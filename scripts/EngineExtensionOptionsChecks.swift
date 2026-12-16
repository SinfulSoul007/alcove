import Foundation
import BrowserCore

@main struct EngineExtensionOptionsChecks {
    static let id=String(repeating:"a",count:32)
    static var checks=0,failures=0
    static func check(_ value:Bool,_ name:String){checks+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(name)")}
    static func entry(_ options:String?)throws->EngineExtensionCatalogEntry {
        let row:[String:Any]=["id":id,"name":"Owned options fixture","version":"1","description":"",
            "state":"enabled","location":"internal","enabled":true,"incognito":false,"fileAccess":false,
            "userScriptsAvailable":false,"userScripts":false,"pinned":false,"mayModify":true,"blockedByPolicy":false,
            "permissions":[],"sites":[],"errors":[],"siteAccess":NSNull(),"optionsUrl":options as Any? ?? NSNull(),
            "homepageUrl":NSNull(),"path":NSNull()]
        return try EngineExtensionCatalog(data:JSONSerialization.data(withJSONObject:["extensions":[row]])).entries[0]
    }
    static func main()throws {
        let ordinary="chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html"
        check(try entry(ordinary).optionsPageURL?.absoluteString==ordinary,"The catalog opens the exact installed extension's native options resource")
        let encoded="chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/pages/options%20view.html?mode=advanced#filters"
        check(try entry(encoded).optionsPageURL?.absoluteString==encoded,"Canonical resource paths, query and fragment reach the extension unchanged")
        check(try entry(nil).optionsPageURL==nil,"Missing native options metadata creates no navigation authority")
        for value in ["", "https://example.com/options.html", "file:///tmp/options.html", "javascript:alert(1)",
            "chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/options.html",
            "chrome-extension://user@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html",
            "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:443/options.html",
            "chrome-extension://%61aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html",
            "CHROME-EXTENSION://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options.html",
            "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\\@example.com/options.html",
            "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options\n.html",
            "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/options view.html"] {
            check((try? entry(value))?.optionsPageURL==nil,"Foreign, escaped or noncanonical options metadata is refused: \(value.debugDescription)")
        }
        print("Native extension options policy: \(checks) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
