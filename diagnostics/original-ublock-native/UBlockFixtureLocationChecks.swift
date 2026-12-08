import BrowserCore
import Foundation

@main enum UBlockFixtureLocationChecks {
    static func main() throws {
        let files = FileManager.default
        let runner = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ublock-helper-root-check-" + UUID().uuidString, isDirectory: true)
        let scratch = runner.appendingPathComponent("alcove-ublock-fixture-check", isDirectory: true)
        try files.createDirectory(at: runner, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: runner) }
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let input = scratch.appendingPathComponent("input.json")
        let location = try UBlockFixtureLocation.inherited(environment: [
            "RUNNER_TEMP": runner.path,
            "ALCOVE_UBLOCK_DIAGNOSTIC_INPUT": input.path,
        ])
        guard location.input.path == input.path, location.root.path == scratch.path else {
            throw FixtureFailure("Fixture authority differs from inherited path")
        }
        let browser = try EngineLaunchPlan(arguments: ["diagnostic"], dataRoot: location.engine)
        let helperArguments = ["diagnostic", "--type=renderer"] + browser.arguments.dropFirst()
        let helper = try EngineLaunchPlan(arguments: helperArguments, dataRoot: location.engine)
        guard browser.role == .browser, helper.role == .helper, helper.arguments == helperArguments,
              try checkedHelper(helper) == nil, try files.contentsOfDirectory(atPath: scratch.path).isEmpty else {
            throw FixtureFailure("Owned helper did not retain its exact arguments without fixture initialization")
        }
        print("PASS inherited helper root matches browser without JSON, key or profile initialization")

        let foreignRoot = location.engine.deletingLastPathComponent().appendingPathComponent("Foreign", isDirectory: true)
        let foreign = try EngineLaunchPlan(arguments: ["diagnostic", "--type=renderer", "--user-data-dir=" + foreignRoot.path],
                                           dataRoot: location.engine)
        try requireRejection(foreign)
        let oldMismatch = try EngineLaunchPlan(arguments: helperArguments, dataRoot: foreignRoot)
        try requireRejection(oldMismatch)
        print("PASS foreign helper root and previous browser/helper mismatch refused")
    }

    private static func checkedHelper(_ launch: EngineLaunchPlan) throws -> Bool? {
        try EngineDerivedStartupGate.prepare(launch: launch, verifyIdentity: {
            throw FixtureFailure("Helper queried browser identity")
        }, claimDirectory: { _, _ in
            throw FixtureFailure("Helper claimed browser directory")
        })
    }

    private static func requireRejection(_ launch: EngineLaunchPlan) throws {
        do {
            _ = try checkedHelper(launch)
            throw FixtureFailure("Startup gate accepted a foreign helper root")
        } catch EngineDerivedIdentityError.ambiguousHelperArguments {
            return
        }
    }
}
