import Foundation
@main struct RuntimeChecks {
    static func main() {
        var checks=0, failures=0
        func check(_ value:Bool,_ name:String) { checks += 1;if !value { failures += 1 };print("\(value ? "PASS" : "FAIL"): \(name)") }
        let env=["GITHUB_ACTIONS":"true","RUNNER_ENVIRONMENT":"github-hosted","RUNNER_OS":"macOS","ALCOVE_CAPTURE_SDK":"26.5"]
        var commands:[[String]]=[]
        let good:([String])->String?={ command in
            commands.append(command)
            return command.first=="/usr/bin/xcrun" ? "26.5\n" : "Xcode 26.5\nBuild version 17F100\n"
        }
        check(CaptureRuntime.allows(environment:env,major:26,arm64:true,probe:good),"Direct native entry admits the actual qualified selected toolchain")
        check(commands==[["/usr/bin/xcrun","--sdk","macosx","--show-sdk-version"],["/usr/bin/xcodebuild","-version"]],
              "Direct native entry queries the actual SDK and Xcode commands before AppKit allocation")
        check(!CaptureRuntime.allows(environment:env,major:26,arm64:true,probe:{ $0.first=="/usr/bin/xcrun" ? "27.0" : "Xcode 26.5\n" }),
              "An inherited SDK stamp cannot admit a different actual selected SDK")
        check(!CaptureRuntime.allows(environment:env,major:26,arm64:true,probe:{ $0.first=="/usr/bin/xcrun" ? "26.5" : "Xcode 27.0\n" }),
              "An inherited SDK stamp cannot admit a different actual selected Xcode")
        check(!CaptureRuntime.allows(environment:env,major:26,arm64:true,probe:{ _ in nil }),"A failed native toolchain query refuses capture")
        var queried=false
        check(!CaptureRuntime.allows(environment:[:],major:26,arm64:true,probe:{ _ in queried=true;return "26.5" }) && !queried,
              "A user host refuses direct native capture before querying developer tools")
        print("\(checks) runtime checks, \(failures) failures");exit(failures==0 ? 0 : 1)
    }
}
