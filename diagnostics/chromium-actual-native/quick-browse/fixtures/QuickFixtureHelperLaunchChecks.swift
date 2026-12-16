import Foundation
import Darwin

@main struct QuickFixtureHelperLaunchChecks {
    struct Failure: Error { let check: String }

    static func main() throws {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("quick-fixture-helper-check-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let owned = scratch.appendingPathComponent("alcove-quick-fixture-direct-child", isDirectory: true)
        try files.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let config = owned.appendingPathComponent("create-input.json")
        let location = try QuickFixtureLaunchLocation(inputPath: config.path, runnerTempPath: scratch.path)
        let expected = owned.appendingPathComponent("Application Support/Alcove Chromium Derived/alcove-safe-storage-v1/Chromium").path
        var checks = 0
        func check(_ condition: Bool, _ description: String) throws {
            guard condition else { throw Failure(check: description) }
            checks += 1
        }
        try check(location.engineRoot.path == expected, "derived helper and browser root are the owned fixture path")
        var browserEffects = 0
        func apply(_ arguments: [String]) throws -> (EngineLaunchPlan, Bool?) {
            let launch = try EngineLaunchPlan(arguments: arguments, dataRoot: location.engineRoot)
            let prepared: Bool? = try EngineDerivedStartupGate.prepare(launch: launch, verifyIdentity: {
                browserEffects += 1
                throw Failure(check: "helper reached browser-only identity")
            }, claimDirectory: { _, _ in
                browserEffects += 1
                return false
            })
            return (launch, prepared)
        }
        let browser = try EngineLaunchPlan(arguments: ["fixture"], dataRoot: location.engineRoot)
        try check(browser.arguments == ["fixture", "--user-data-dir=" + expected], "browser uses the same fixture root")
        for role in ["renderer", "gpu-process", "utility"] {
            let arguments = ["fixture", "--type=" + role, "--user-data-dir=" + expected, "--lang=en"]
            let result = try apply(arguments)
            try check(result.0.role == .helper && result.0.arguments == arguments && result.1 == nil,
                      "matching \(role) root is accepted with exact argv and no directory claim")
        }
        let omitted = ["fixture", "--type=renderer", "--lang=en"]
        let noArgument = try apply(omitted)
        try check(noArgument.0.arguments == omitted && noArgument.1 == nil, "helper may omit the native root flag")
        let foreign = scratch.appendingPathComponent("unrelated-profile/Chromium").path
        do {
            _ = try apply(["fixture", "--type=renderer", "--user-data-dir=" + foreign])
            throw Failure(check: "foreign root was accepted")
        } catch EngineDerivedIdentityError.ambiguousHelperArguments {
            try check(true, "foreign helper root is rejected by the actual startup gate")
        }
        for path in [owned.appendingPathComponent("unknown.json").path, scratch.appendingPathComponent("create-input.json").path,
                     owned.path + "/../" + owned.lastPathComponent + "/create-input.json"] {
            do {
                _ = try QuickFixtureLaunchLocation(inputPath: path, runnerTempPath: scratch.path)
                throw Failure(check: "unexpected inherited root or filename escaped lexical checks")
            } catch QuickFixtureLaunchLocation.Error.invalidScope {
                try check(true, "bad inherited fixture path is refused")
            }
        }
        try check(browserEffects == 0 && !files.fileExists(atPath: config.path) &&
                  !files.fileExists(atPath: owned.appendingPathComponent("key").path) && !files.fileExists(atPath: expected),
                  "helper resolution reads neither config nor key and performs no browser startup effects")
        print("\(checks) Quick helper launch model checks passed")
    }
}
