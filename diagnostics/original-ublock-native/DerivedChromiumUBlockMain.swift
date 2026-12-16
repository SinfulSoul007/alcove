import AppKit
import ArdiaCore
import BrowserCore
import CryptoKit
import Darwin
import Foundation

private struct FixtureInput {
    let location: UBlockFixtureLocation
    let origin: URL

    private struct Configuration: Decodable {
        let root: URL
        let origin: URL
    }

    static func read(in location: UBlockFixtureLocation) throws -> Self {
        let file = location.input
        guard file.path == file.resolvingSymlinksInPath().path else {
            throw FixtureFailure("Invalid fixture input path")
        }
        let fileInfo = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard fileInfo.isRegularFile == true, let size = fileInfo.fileSize, (1...4096).contains(size) else {
            throw FixtureFailure("Invalid fixture input file")
        }
        let bytes = try Data(contentsOf: file)
        guard bytes.count == size else { throw FixtureFailure("Fixture input changed while loading") }
        let input = try JSONDecoder().decode(Configuration.self, from: bytes)
        guard input.root.isFileURL, input.root.path == location.root.path,
              !FileManager.default.fileExists(atPath: location.evidence.path),
              input.origin.scheme == "http", input.origin.host == "127.0.0.1",
              let port = input.origin.port, (1...65535).contains(port),
              input.origin.query == nil, input.origin.fragment == nil,
              input.origin.user == nil, input.origin.password == nil,
              input.origin.path.isEmpty || input.origin.path == "/" else {
            throw FixtureFailure("Invalid or reused owned fixture paths")
        }
        try FileManager.default.createDirectory(at: location.support, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return Self(location: location, origin: input.origin)
    }
}

@MainActor private final class Fixture {
    let input: FixtureInput
    let key = SymmetricKey(size: .bits256)
    var passed = false

    init(_ input: FixtureInput) { self.input = input }

    func run(_ runtime: ChromiumApplicationRuntime, _ events: ChromiumApplicationUIEvents) async {
        do {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(40))
            var browserHost: AppDelegate?
            while clock.now < deadline {
                if events.ui.phase == .running, runtime.application.engineIsReady,
                   let host = events.ui.host, host.windows.keys.contains(where: host.canPresentPrimaryWindow) {
                    browserHost = host
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let browserHost else { throw FixtureFailure("Actual Chromium host did not become ready") }
            _ = try await DerivedChromiumNativeExtensionLane.run(
                host: browserHost, runtime: runtime, ownedOrigin: input.origin, evidence: input.location.evidence
            )
            passed = true
        } catch {
            fputs("uBlock native diagnostic: \(error.localizedDescription)\n", stderr)
        }
        if !runtime.requestQuit() {
            passed = false
            fputs("uBlock native diagnostic: engine refused normal quit\n", stderr)
        }
    }
}

let status: Int32 = MainActor.assumeIsolated {
    do {
        let location = try UBlockFixtureLocation.inherited(environment: ProcessInfo.processInfo.environment)
        let launch = try EngineLaunchPlan(arguments: CommandLine.arguments, dataRoot: location.engine)
        if launch.role == .helper {
            return try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                  engineStorage: .alcoveDerivedV1) { _ in
                throw FixtureFailure("A helper attempted to initialize the diagnostic UI")
            }.run()
        }
        #if ALCOVE_DISPOSABLE_MAC
        guard DisposableMacRuntime.uBlock.qualified() else { throw FixtureFailure("Invalid disposable Mac uBlock owner") }
        #else
        guard CaptureRuntime.qualified() else { throw FixtureFailure("Requires qualified hosted macOS 26 ARM64 and Xcode 26.5") }
        #endif
        let fixture = try Fixture(FixtureInput.read(in: location))
        let runtime = try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: location.engine,
                                                       engineStorage: .alcoveDerivedV1) { runtime in
            let events = try ChromiumApplicationUIEvents(runtime: runtime,
                makeServices: { ChromiumPreviewServices(runtime: runtime, ui: $0) },
                openURLs: { ChromiumPreviewServices.open($0, in: $1) }, openArguments: { _, _ in },
                makeStore: { isPrivate, engine in
                    let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine, dataRoot: location.metadata,
                                             keyProvider: { _ in fixture.key })
                    if !isPrivate {
                        store.preferences.onboardingCompleted = true
                        store.onboardingVisible = false
                    }
                    return store
                })
            Task { @MainActor in await fixture.run(runtime, events) }
            return events
        }
        let code = try runtime.run()
        return fixture.passed ? code : 1
    } catch {
        fputs("uBlock native diagnostic startup: \(error.localizedDescription)\n", stderr)
        return 1
    }
}
exit(status)
