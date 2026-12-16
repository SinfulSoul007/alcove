import BrowserCore
import Foundation

@main enum UBlockFixtureLocationChecks {
    static func main() throws {
        try checkCatalogReadback()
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

    private struct Row: UBlockCatalogRow {
        var id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        var name = "uBlock Origin"
        var version = "1.77.0"
        var enabled = true
        var incognito = false
    }

    private static func checkCatalogReadback() throws {
        let row = Row()
        func read(_ rows: [Row]? = [Row()], busy: Bool = false, closed: Bool = false,
                  error: Error? = nil, installationError: Error? = nil) throws -> UBlockCatalogReadback<Row>? {
            try UBlockCatalogReadback(rows: rows, version: row.version, isClosed: closed,
                                      busy: busy, error: error, installationError: installationError)
        }
        guard let valid = try read(), valid.installed(id: row.id, enabled: true)?.id == row.id,
              try read(busy: true) == nil, try read(nil) == nil else {
            throw FixtureFailure("The catalog must be available and idle before use")
        }

        // A failed refresh sets busy=false but preserves the last successful catalog.
        // The old row still matches every field expected after private opt-in.
        enum Failure: Error { case timedOut }
        func reject(_ condition: String, _ attempt: () throws -> UBlockCatalogReadback<Row>?) throws {
            do { _ = try attempt() } catch is FixtureFailure { return }
            throw FixtureFailure("A cached catalog was accepted after \(condition)")
        }
        try reject("a failed registry refresh") { try read(error: Failure.timedOut) }
        try reject("an installation failure") { try read(installationError: Failure.timedOut) }
        try reject("the manager closed") { try read(closed: true) }

        let other = Row(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        guard valid.installed(id: other.id, enabled: true) == nil,
              try read([row, other])?.installed(enabled: true) == nil,
              try read([Row(enabled: false)])?.installed(id: row.id, enabled: true) == nil,
              try read([Row(version: "1.76.0")])?.installed(id: row.id, enabled: true) == nil,
              try read([Row(incognito: true)])?.installed(id: row.id, enabled: true) == nil,
              try read([Row(enabled: false)])?.installed(id: row.id, enabled: false) != nil,
              try read([Row(name: "Different name")])?.absent(id: row.id) == false,
              try read([])?.absent(id: row.id) == true else {
            throw FixtureFailure("The original uBlock row identity or access check failed")
        }
        print("PASS only successful normal registry reads confirm original uBlock identity and private access")
    }
}
