#if ALCOVE_DISPOSABLE_MAC
import Darwin
import Foundation

/// Only compiled into the two local diagnostic owners. Helpers also verify
/// the inherited scratch directory before deriving their engine paths.
enum DisposableMacRuntime: String {
    case uBlock = "dev.openbrowser.chromium-derived-ublock-diagnostic-disposable-mac"
    case coreSmoke = "dev.openbrowser.chromium-derived-core-smoke-disposable-mac"

    static func ownedRoot(in environment: [String: String]) -> String? {
        #if os(macOS) && arch(arm64)
        let ci = ["CI", "GITHUB_ACTIONS", "RUNNER_OS", "RUNNER_ENVIRONMENT", "RUNNER_TEMP",
                  "BUILDKITE", "GITLAB_CI", "JENKINS_URL", "CIRCLECI", "TF_BUILD"]
        guard environment["ALCOVE_DISPOSABLE_MAC"] == "1", ci.allSatisfy({ environment[$0] == nil }),
              ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26,
              getuid() != 0, getuid() == geteuid(),
              let path = environment["ALCOVE_DISPOSABLE_MAC_ROOT"], path.hasPrefix("/"),
              !path.utf8.contains(0) else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("alcove-disposable-mac-"),
              root.resolvingSymlinksInPath().path == path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { return nil }
        return path
        #else
        return nil
        #endif
    }

    func qualified() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == rawValue, let root = Self.ownedRoot(in: environment),
              environment["HOME"] == root + "/home", environment["TMPDIR"] == root + "/tmp" else { return false }
        let uBlockInput = environment["ALCOVE_UBLOCK_DIAGNOSTIC_INPUT"]
        let smokeInput = environment["ALCOVE_CORE_SMOKE_INPUT"]
        return self == .uBlock ? uBlockInput != nil && smokeInput == nil : smokeInput != nil && uBlockInput == nil
    }
}
#endif
