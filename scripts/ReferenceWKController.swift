import AppKit
import ApplicationServices
import ScreenCaptureKit

private typealias UI = InstalledAlcoveFreshBrowserChecks
private typealias Probe = InstalledFullscreenPointerChecks

@main @MainActor private struct ReferenceWKController {
    static var output: URL!
    static var outcome = "inconclusive"
    static var phase = "setup"
    static var app: NSRunningApplication?
    static var errorText = ""

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["ALCOVE_REFERENCE_APP"], let readyPath = env["ALCOVE_REFERENCE_READY"],
              let root = env["ALCOVE_REFERENCE_EVIDENCE"], let variant = env["ALCOVE_FULLSCREEN_VARIANT"],
              ["plain-space", "media-space"].contains(variant) else { throw CocoaError(.fileReadInvalidFileName) }
        output = URL(fileURLWithPath: root).standardizedFileURL
        let ready = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: readyPath))) as? [String: String]
        guard let page = ready?["url"].flatMap(URL.init(string:)), let state = ready?["state"].flatMap(URL.init(string:)),
              page.scheme == "http", state.scheme == "http", page.host == "127.0.0.1", state.host == page.host,
              page.port != nil, page.port == state.port, ready?["variant"] == variant else { throw CocoaError(.fileReadCorruptFile) }
        let config = output.appendingPathComponent("reference-config.json")
        try JSONSerialization.data(withJSONObject: ["url": page.absoluteString,
            "report": output.appendingPathComponent("reference-app-state.json").path]).write(to: config, options: .atomic)
        let appURL = URL(fileURLWithPath: path).standardizedFileURL
        try Probe.require(appURL.lastPathComponent == "WKReference.app", "Require the separately built reference app")
        let launch = NSWorkspace.OpenConfiguration()
        launch.activates = true; launch.promptsUserIfNeeded = false
        launch.environment = ["GITHUB_ACTIONS": "true"] // This separately built QA app only.
        launch.arguments = ["--owned-config", config.path]
        let running: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: appURL, configuration: launch) { value, error in
                if let value { continuation.resume(returning: value) }
                else { continuation.resume(throwing: error ?? CocoaError(.executableNotLoadable)) }
            }
        }
        app = running; UI.owned.append(running)
        try Probe.require(running.bundleURL?.standardizedFileURL == appURL && running.bundleIdentifier == "dev.alcove.wk-reference", "Exact owned reference app must launch")
        try JSONSerialization.data(withJSONObject: ["pid": running.processIdentifier, "executable": path+"/Contents/MacOS/WKReference"])
            .write(to: output.appendingPathComponent("reference-owned-app.json"), options: .atomic)
        UI.evidence = output
        Probe.output = output; Probe.stateURL = state; Probe.variant = variant; Probe.escapeRoute = "hid"
        Probe.observations["appPID"] = running.processIdentifier
        var ownedWindow: AXUIElement?
        try await Probe.eventually("reference app's owned window") {
            let windows = UI.attribute(AXUIElementCreateApplication(running.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
            ownedWindow = windows.first { UI.text($0, kAXTitleAttribute) == "Owned WebKit reference" && UI.text($0, kAXRoleAttribute) == kAXWindowRole }
            return ownedWindow != nil
        }
        guard let window = ownedWindow else { throw CocoaError(.executableNotLoadable) }
        try await UI.focusOwnedWindow(window, app: running)
        let id = try await Probe.capture(nil, running, "reference-initial", title: "Owned WebKit reference")
        Probe.observations["windowID"] = id
        try await Probe.eventually("original reference document") { !(try await Probe.latest()).isEmpty }
        let loaded = try await Probe.latest()
        guard let document = loaded["document"] as? String else { throw CocoaError(.fileReadCorruptFile) }
        if variant == "media-space" {
            try Probe.require(ready?["videoSHA256"] == "c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6", "Require authenticated media sibling")
            try await Probe.eventually("reference media decoded") {
                let v = try await Probe.latest(), d = v["diagnostic"] as? [String: Any] ?? [:]
                return (d["mediaReadyState"] as? Int ?? 0) >= 2 && (d["mediaWidth"] as? Int ?? 0) > 0 && (d["mediaHeight"] as? Int ?? 0) > 0
            }
        }
        let field = try await UI.find("Owned fullscreen draft", in: running, window: window, role: kAXTextFieldRole)
        try Probe.require(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, "Reference draft accepts focus")
        let draft = "Native fullscreen draft — 🌿"
        try await UI.typeName(draft, in: running)
        try await Probe.eventually("genuine reference dirty draft") {
            let v = try await Probe.latest(); return v["document"] as? String == document && v["draft"] as? String == draft && v["dirty"] as? Bool == true
        }
        let button = try await UI.find("Enter owned fullscreen", in: running, window: window, role: kAXButtonRole)
        try Probe.require(AXUIElementSetAttributeValue(button, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, "Reference entry button accepts focus")
        let ax = try Probe.frame(window, running)
        guard let cg = Probe.cgFrame(id, running) else { throw CocoaError(.fileReadCorruptFile) }
        let screen = try await Probe.screenFrame(id, running)
        let expected = Probe.NativeFrames(ax: ax, cg: cg, screen: screen)
        phase = "preentry"
        let before = try await Probe.waitForEntry(window, id: id, app: running, expected: expected, document: document, draft: draft)
        Probe.observations["beforeFullscreenFrame"] = Probe.record(before.frames)
        Probe.observations["beforeFullscreenState"] = before.page
        phase = "entry"
        try Probe.postEntry(before, window: window, id: id, app: running)
        await UI.pause(250)
        try await Probe.eventually("trusted completed reference request") {
            let snapshot = try await Probe.state(), history = snapshot["history"] as? [[String: Any]] ?? []
            guard let value = history.last(where: { $0["document"] as? String == document && ["entered", "error"].contains($0["reason"] as? String ?? "") }) else { return false }
            Probe.observations["referenceRequestResult"] = value
            let detail = value["diagnostic"] as? [String: Any] ?? [:]
            return value["trusted"] as? Bool == true && value["activation"] as? Bool == true && detail["lastKeyTrusted"] as? Bool == true && detail["lastKey"] as? String == " "
        }
        let request = Probe.observations["referenceRequestResult"] as? [String: Any] ?? [:]
        if request["reason"] as? String == "error" {
            try Probe.require(request["fullscreen"] as? Bool == false && !(request["error"] as? String ?? "").isEmpty, "A refusal needs its actual owned error")
            outcome = "rejected"
            try await Probe.capture(id, running, "reference-rejected")
        } else {
            phase = "presenter"
            let readyPresenter = try await Probe.waitForPresenter(window, originalID: id, app: running, document: document, draft: draft)
            phase = "escape"
            try Probe.postEscape(readyPresenter, app: running)
            try await Probe.eventually("reference native Escape leaves fullscreen") { try await Probe.latest()["fullscreen"] as? Bool == false }
            Probe.escapeReturnObserved = true
            phase = "return"
            var stable: ContinuousClock.Instant?
            try await Probe.eventually("reference original document and frame return") {
                if try await Probe.returnMatches(window, id: id, app: running, before: before.frames, document: document, draft: draft, viewport: before.page) {
                    if stable == nil { stable = .now }
                    return stable.map { $0.duration(to: .now) >= .milliseconds(250) } ?? false
                }
                stable = nil; return false
            }
            try await Probe.capture(id, running, "reference-returned", expectedFrame: before.frames.screen)
            outcome = "entered-returned"
        }
        phase = "cleanup"
        try Probe.require(await UI.close(running), "Reference app must close normally")
        phase = "complete"
    }

    static func persist(_ complete: Bool) {
        guard let output else { return }
        let value: [String: Any] = ["complete": complete, "outcome": outcome, "phase": phase, "error": errorText,
            "variant": Probe.variant, "preEntryReady": Probe.preEntryReady, "nativePresenterReady": Probe.nativePresenterReady,
            "escapeReturnObserved": Probe.escapeReturnObserved, "preEntrySamples": Probe.preEntrySamples,
            "presenterSamples": Probe.presenterSamples, "observations": Probe.observations, "returnSamples": Probe.returnSamples,
            "ownedAppsTerminated": UI.owned.allSatisfy(\.isTerminated), "consumerAppLaunched": false,
            "consumerSourceChanged": false, "scope": "Minimal AppKit WKWebView context reference only, not original browser33+13 qualification or GPU root-cause proof"]
        try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("reference-result.json"), options: .atomic)
    }
    static func main() {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else { print("Hosted reference requires preexisting owned AX/capture access"); exit(2) }
        setbuf(stdout, nil); NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); await UI.cleanup(); persist(true); print("REFERENCE_COMPLETE", outcome); exit(0) }
            catch { errorText = String(describing: error); print("REFERENCE_INCONCLUSIVE", error); await UI.cleanup(); persist(false); exit(1) }
        }
        NSApplication.shared.run()
    }
}
