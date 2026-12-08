import Foundation

/// Foundation-only guard shared by direct native entry and its CLI checks.
/// SDK stamps do not replace the actual selected developer-tool queries.
enum CaptureRuntime {
    static func allows(environment:[String:String],major:Int,arm64:Bool,probe:([String])->String?) -> Bool {
        guard environment["GITHUB_ACTIONS"]=="true",environment["RUNNER_ENVIRONMENT"]=="github-hosted",
              environment["RUNNER_OS"]=="macOS",major==26,arm64 else { return false }
        guard probe(["/usr/bin/xcrun","--sdk","macosx","--show-sdk-version"])?.trimmingCharacters(in:.whitespacesAndNewlines)=="26.5",
              probe(["/usr/bin/xcodebuild","-version"])?.hasPrefix("Xcode 26.5\n")==true else { return false }
        return true
    }
    static func qualified() -> Bool {
        #if arch(arm64)
        let arm64=true
        #else
        let arm64=false
        #endif
        return allows(environment:ProcessInfo.processInfo.environment,
                      major:ProcessInfo.processInfo.operatingSystemVersion.majorVersion,arm64:arm64,probe:run)
    }
    private static func run(_ command:[String]) -> String? {
        let process=Process(),out=Pipe(),err=Pipe()
        process.executableURL=URL(fileURLWithPath:command[0]);process.arguments=Array(command.dropFirst())
        process.standardOutput=out;process.standardError=err
        do { try process.run();process.waitUntilExit() } catch { return nil }
        guard process.terminationStatus==0 else { return nil }
        return String(data:out.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8)
    }
}
