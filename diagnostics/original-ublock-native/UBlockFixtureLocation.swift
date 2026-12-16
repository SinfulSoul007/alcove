import BrowserCore
import Darwin
import Foundation

struct UBlockFixtureLocation {
    let root: URL
    let input: URL

    var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    private var product: URL { support.appendingPathComponent(EngineDerivedIdentity.productDirectory, isDirectory: true) }
    var engine: URL {
        product.appendingPathComponent(EngineDerivedIdentity.namespaceDirectory, isDirectory: true)
            .appendingPathComponent("Chromium", isDirectory: true)
    }
    var metadata: URL { product.appendingPathComponent("Metadata", isDirectory: true) }
    var evidence: URL { root.appendingPathComponent("native-original-ublock.json") }

    // Native Chromium helpers inherit the launcher environment. Only the
    // browser opens the JSON file or creates fixture state.
    static func inherited(environment: [String: String]) throws -> Self {
        #if ALCOVE_DISPOSABLE_MAC
        let scratchRoot = DisposableMacRuntime.ownedRoot(in: environment)
        #else
        let scratchRoot = environment["RUNNER_TEMP"]
        #endif
        guard let path = environment["ALCOVE_UBLOCK_DIAGNOSTIC_INPUT"],
              let runner = scratchRoot, path.hasPrefix("/"), runner.hasPrefix("/"),
              !path.utf8.contains(0), !runner.utf8.contains(0) else {
            throw FixtureFailure("Missing owned fixture input")
        }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let scratch = file.deletingLastPathComponent()
        let runnerRoot = URL(fileURLWithPath: runner, isDirectory: true).resolvingSymlinksInPath()
        guard file.path == path, file.lastPathComponent == "input.json",
              scratch.deletingLastPathComponent().path == runnerRoot.path,
              scratch.lastPathComponent.hasPrefix("alcove-ublock-fixture-"),
              scratch.path == scratch.resolvingSymlinksInPath().path else {
            throw FixtureFailure("Invalid owned fixture path")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: scratch.path)
        guard (attributes[.type] as? FileAttributeType) == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else {
            throw FixtureFailure("Invalid owned fixture directory")
        }
        return Self(root: scratch, input: file)
    }
}

struct FixtureFailure: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}
