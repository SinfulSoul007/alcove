#if canImport(ArdiaCore)
import ArdiaCore
import BrowserCore
import Darwin
import Foundation
import ObjectiveC

enum ChromiumDerivedEngineIdentity {
    private typealias Query = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Int32

    static func read(bundle: Bundle = .main) throws -> EngineDerivedIdentity {
        let bundlePath = bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let frameworks = bundlePath.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        let framework = frameworks.appendingPathComponent("Chromium Framework.framework", isDirectory: true)
        let expected = framework.appendingPathComponent("Chromium Framework").resolvingSymlinksInPath()
        let versionDirectory = expected.deletingLastPathComponent()
        guard framework.resolvingSymlinksInPath().path == framework.path,
              expected.lastPathComponent == "Chromium Framework",
              versionDirectory.deletingLastPathComponent().path == framework.appendingPathComponent("Versions").path,
              FileManager.default.isReadableFile(atPath: expected.path) else { throw EngineDerivedIdentityError.missingFramework }
        guard let handle = dlopen(expected.path, RTLD_NOLOAD | RTLD_FIRST | RTLD_LAZY | RTLD_LOCAL) else {
            throw EngineDerivedIdentityError.missingFramework
        }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, EngineDerivedIdentity.exportName) else { throw EngineDerivedIdentityError.missingExport }

        // Resolve the method that will actually run the engine. A same-named
        // export from a dependency or globally injected image has no authority.
        guard let run = class_getClassMethod(ArdiaCoreEngine.self, #selector(ArdiaCoreEngine.run(withArgc:argv:delegate:))) else {
            throw EngineDerivedIdentityError.foreignImage
        }
        let runAddress = unsafeBitCast(method_getImplementation(run), to: UnsafeRawPointer.self)
        guard let exportImage = image(containing: UnsafeRawPointer(symbol)),
              let runImage = image(containing: runAddress),
              exportImage.base == runImage.base,
              exportImage.path == expected.path, runImage.path == expected.path else {
            throw EngineDerivedIdentityError.foreignImage
        }
        let query = unsafeBitCast(symbol, to: Query.self)
        return try EngineDerivedIdentity.read { query($0, $1) }
    }

    private static func image(containing address: UnsafeRawPointer) -> (base: UnsafeMutableRawPointer, path: String)? {
        var info = Dl_info()
        guard dladdr(address, &info) != 0, let base = info.dli_fbase, let name = info.dli_fname,
              let path = String(validatingCString: name), path.hasPrefix("/") else { return nil }
        return (base, URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }
}
#endif
