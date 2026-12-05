import AppKit
import BrowserCore
import Darwin

#if canImport(ArdiaCore)
let status: Int32 = MainActor.assumeIsolated {
    do {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw ChromiumPreviewConfigurationError.unavailableApplicationSupport
        }
        let configuration = try ChromiumPreviewConfiguration(applicationSupport: support)
        let runtime = try ChromiumApplicationRuntime(arguments: CommandLine.arguments, dataRoot: configuration.engineRoot) { runtime in
            try ChromiumApplicationUIEvents(runtime: runtime,
                makeServices: { ChromiumPreviewServices(runtime: runtime, ui: $0) },
                openURLs: { ChromiumPreviewServices.open($0, in: $1) },
                openArguments: { arguments, host in
                    do { ChromiumPreviewServices.open(try ChromiumPreviewConfiguration.launchURLs(arguments), in: host) }
                    catch { (host.activeStore ?? host.normalOwner?.store)?.message = error.localizedDescription }
                },
                makeStore: { BrowserStore(isPrivate: $0, pageEngine: $1, dataRoot: configuration.metadataRoot) })
        }
        // The runtime owns argv and the blocking Chromium run loop. It does not
        // construct NSApplication/UI for helpers; their arguments stay unchanged.
        return try withExtendedLifetime(runtime) { try runtime.run() }
    } catch {
        FileHandle.standardError.write(Data(("Alcove Chromium Preview: " + error.localizedDescription + "\n").utf8))
        return EXIT_FAILURE
    }
}
exit(status)
#else
#error("The Chromium preview requires the authenticated ArdiaCore header and framework; use prepare-chromium-preview.py")
#endif
