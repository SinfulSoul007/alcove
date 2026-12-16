import Foundation
import BrowserCore

/// Filesystem/model probes only; never loads extension code or a browser engine.
@main struct PublishedExtensionRevisionChecks {
    @MainActor static func main() async throws {
        var checks=0,failures=0
        func check(_ value:Bool,_ label:String){checks+=1;if !value{failures+=1};print("\(value ? "PASS":"FAIL"): \(label)")}
        try await runExtensionPackageChecks(check)
        print("Published extension revisions: \(checks) checks, \(failures) failures")
        exit(failures==0 ? 0:1)
    }
}
