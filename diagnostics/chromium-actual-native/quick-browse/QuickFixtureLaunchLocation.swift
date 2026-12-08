import Darwin
import Foundation
#if canImport(BrowserCore)
import BrowserCore
#endif

/// Resolve the same private fixture root for the browser and its helper argv.
/// Only the browser consumes the configuration and key contents.
struct QuickFixtureLaunchLocation {
    enum Error: LocalizedError {
        case invalidScope

        var errorDescription: String? { "Missing or invalid inherited Quick diagnostic location" }
    }

    let inputFile: URL
    let root: URL

    init(inputPath: String?, runnerTempPath: String?) throws {
        guard let inputPath, let runnerTempPath,
              inputPath.hasPrefix("/"), runnerTempPath.hasPrefix("/"),
              !inputPath.utf8.contains(0), !runnerTempPath.utf8.contains(0) else { throw Error.invalidScope }
        let input = URL(fileURLWithPath: inputPath).standardizedFileURL
        let runnerTemp = URL(fileURLWithPath: runnerTempPath, isDirectory: true).standardizedFileURL
        let root = input.deletingLastPathComponent()
        guard input.path == inputPath, runnerTemp.path == runnerTempPath, runnerTemp.path != "/",
              ["create-input.json", "resume-input.json"].contains(input.lastPathComponent),
              root.lastPathComponent.hasPrefix("alcove-quick-fixture-"),
              root.deletingLastPathComponent().path == runnerTemp.path,
              root.resolvingSymlinksInPath().path == root.path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: root.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw Error.invalidScope }
        self.inputFile = input
        self.root = root
    }

    var engineRoot: URL { Self.engineRoot(in: root) }

    static func product(in root: URL) -> URL {
        root.appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(EngineDerivedIdentity.productDirectory, isDirectory: true)
    }

    static func engineRoot(in root: URL) -> URL {
        product(in: root).appendingPathComponent(EngineDerivedIdentity.namespaceDirectory, isDirectory: true)
            .appendingPathComponent("Chromium", isDirectory: true)
    }
}
