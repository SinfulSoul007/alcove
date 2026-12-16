import Foundation
import BrowserCore

@main struct DefaultBrowserRequestChecks {
    @MainActor static func main() async {
        var checks=0,failures=0
        func check(_ value:Bool,_ name:String){checks+=1;if !value{failures+=1};print((value ? "PASS: ":"FAIL: ")+name)}
        let app=URL(fileURLWithPath:"/Applications/Alcove.app")
        let all:Set<String>=["http","https"]
        do {
            let webKit: [String: Any] = [
                "CFBundleIdentifier": "dev.openbrowser.mac", "CFBundleExecutable": "Alcove",
                "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0.25.0",
                "AlcoveReleaseTag": "v0.25.0-preview.1",
                "CFBundleURLTypes": [["CFBundleURLSchemes": ["http", "https"]]]
            ]
            let derivedID = "dev.openbrowser.chromium-derived-preview"
            let retainedID = "dev.openbrowser.chromium-preview"
            var derived = webKit
            derived["CFBundleIdentifier"] = derivedID
            derived["CFBundleExecutable"] = "AlcoveChromiumDerived"
            derived["NSPrincipalClass"] = "BrowserCrApplication"
            derived["AlcoveUpdateProduct"] = derivedID
            derived["AlcoveReleaseTag"] = "v0.25.0-chromium-derived-preview.1"
            derived["AlcoveChromiumEngineSource"] = String(repeating: "a", count: 40)
            derived["AlcovePreviewRuntimeQualified"] = true
            var retained = derived
            retained["CFBundleIdentifier"] = retainedID
            retained["CFBundleExecutable"] = "AlcoveChromiumPreview"
            retained["AlcoveUpdateProduct"] = retainedID
            retained["AlcoveReleaseTag"] = webKit["AlcoveReleaseTag"]
            let installed = URL(fileURLWithPath: "/Applications/Alcove Chromium Derived.app")
            func eligibility(_ info: [String: Any], at url: URL) -> DefaultBrowserEligibility {
                DefaultBrowserEligibility(bundleURL: url, info: info)
            }
            check(eligibility(webKit, at: app) == .eligible(app), "The WebKit app remains eligible without Chromium metadata")
            check(eligibility(derived, at: installed) == .eligible(installed), "Qualified derived Chromium targets the exact installed bundle")
            let preview = URL(fileURLWithPath: "/Applications/Alcove Chromium Preview.app")
            check(eligibility(retained, at: preview) == .eligible(preview), "Qualified retained Chromium keeps its own bundle identity")
            for (name, info) in [("Derived", derived), ("Retained", retained)] {
                var build = info
                build["AlcovePreviewRuntimeQualified"] = false
                check(eligibility(build, at: installed) == .unqualifiedChromium, "\(name) Chromium identifies its unqualified build in Settings")
                for value in [nil, 1, "true"] as [Any?] {
                    build["AlcovePreviewRuntimeQualified"] = value
                    check(eligibility(build, at: installed).applicationURL == nil, "\(name) Chromium requires a real Boolean qualification flag (\(String(describing: value)))")
                }
            }
            let invalid: [(String, Any?, String)] = [
                ("CFBundleIdentifier", "dev.openbrowser.chromium-derived-ublock-diagnostic", "a diagnostic app"),
                ("CFBundleIdentifier", "dev.openbrowser.mac", "Chromium metadata under a WebKit ID"),
                ("CFBundleExecutable", "AlcoveChromiumPreview", "the wrong Chromium executable"),
                ("NSPrincipalClass", "NSApplication", "a non-Chromium application class"),
                ("AlcoveUpdateProduct", retainedID, "a different product"),
                ("AlcoveUpdateProduct", nil, "missing product identity"),
                ("AlcoveReleaseTag", "v0.25.0-preview.1", "a WebKit release tag"),
                ("AlcoveChromiumEngineSource", String(repeating: "g", count: 40), "an invalid engine source"),
                ("CFBundlePackageType", "BNDL", "a non-application bundle"),
                ("CFBundleURLTypes", [["CFBundleURLSchemes": ["https"]]], "a missing HTTP handler"),
                ("CFBundleURLTypes", [["CFBundleURLSchemes": ["http"]]], "a missing HTTPS handler")
            ]
            for (key, value, reason) in invalid {
                var build = derived
                build[key] = value
                check(eligibility(build, at: installed).applicationURL == nil, "Default-browser requests exclude " + reason)
            }
            check(eligibility(derived, at: URL(string: "https://example.invalid/Alcove.app")!).applicationURL == nil &&
                  eligibility(derived, at: installed.deletingPathExtension()).applicationURL == nil,
                  "Only local app bundles can request a default-handler change")
        }
        do {
            var calls=0
            let job=DefaultBrowserRequest(applicationURL:nil,readSchemes:{[]},request:{_,_ in calls+=1},changed:{})
            await job.makeDefault()
            check(calls==0 && job.failure == .unavailable && !job.busy,"An unbundled build cannot issue a default browser request")
        }
        do {
            var calls=0
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{all},request:{_,_ in calls+=1},changed:{})
            await job.makeDefault()
            check(job.isDefault && calls==0 && job.failure==nil,"An existing default browser makes no system mutation")
        }
        do {
            var owned:Set<String>=["http"],calls:[String]=[],destinations:[URL]=[]
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{owned},request:{url,scheme in destinations.append(url);calls.append(scheme);owned.insert(scheme)},changed:{})
            await job.makeDefault()
            check(calls==["https"] && destinations==[app],"Only the missing HTTPS handler is requested for the exact app bundle")
            check(job.isDefault && !job.busy && job.failure==nil,"Success is reported only after both actual handlers match")
        }
        do {
            var owned:Set<String>=[],calls:[String]=[]
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{owned},request:{_,scheme in calls.append(scheme);owned=all},changed:{})
            await job.makeDefault()
            check(calls==["http"] && job.isDefault,"A macOS request that updates both handlers avoids a redundant second prompt")
        }
        do {
            struct Declined:LocalizedError{var errorDescription:String?{"Request declined"}}
            var owned:Set<String>=[],calls:[String]=[]
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{owned},request:{_,scheme in
                calls.append(scheme);if scheme=="http"{owned.insert(scheme)}else{throw Declined()}
            },changed:{})
            await job.makeDefault()
            check(calls==["http","https"] && job.ownedSchemes==["http"] && !job.isDefault,"Partial completion preserves the actual handler state")
            check(job.failure == .requestFailed("Request declined") && !job.busy,"A declined asynchronous request leaves visible failure feedback")
        }
        do {
            var calls:[String]=[]
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{[]},request:{_,scheme in calls.append(scheme)},changed:{})
            await job.makeDefault()
            check(calls==["http","https"] && job.failure == .notConfirmed && !job.isDefault,"An acknowledgement without changed handlers cannot claim success")
        }
        do {
            var owned:Set<String>=[],calls=0
            var pending:CheckedContinuation<Void,Error>?
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{owned},request:{_,_ in
                calls+=1;try await withCheckedThrowingContinuation{pending=$0}
            },changed:{})
            let first=Task{@MainActor in await job.makeDefault()}
            for _ in 0..<20 where pending==nil{await Task.yield()}
            check(job.busy && calls==1,"The model remains busy while macOS consent is pending")
            job.refresh();await job.makeDefault()
            check(job.busy && calls==1,"Repeated clicks and activation refresh cannot duplicate a pending system request")
            owned=all;pending?.resume();await first.value
            check(job.isDefault && !job.busy && calls==1,"The original asynchronous completion alone settles the request")
        }
        do {
            var owned:Set<String>=["http","file"],calls=0
            let job=DefaultBrowserRequest(applicationURL:app,readSchemes:{owned},request:{_,_ in calls+=1},changed:{})
            job.refresh();check(job.ownedSchemes==["http"] && !job.isDefault,"Read-only status ignores unrelated handlers")
            owned=all;job.refresh()
            check(job.isDefault && calls==0,"External default-browser changes refresh status without system mutation")
        }
        print("\(checks) default browser checks, \(failures) failures");exit(failures==0 ? 0:1)
    }
}
