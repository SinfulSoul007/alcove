import AppKit
import ApplicationServices
import ScreenCaptureKit
import CryptoKit

private enum DiscoveryError: Error { case refused(String), timeout(String), capture, action(Int32) }

@main struct ReferenceBrowserDiscovery {
    @MainActor static var application: NSRunningApplication?
    @MainActor static var evidence: URL!
    @MainActor static var checks: [String] = []
    @MainActor static var images: [[String: Any]] = []
    @MainActor static var snapshots: [[String: Any]] = []
    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var value = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { value.update(data: data) }
        return value.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    static func text(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
    @MainActor static func check(_ result: Bool, _ name: String) throws {
        guard result else { throw DiscoveryError.refused(name) }
        checks.append(name); print("PASS:", name)
    }
    @MainActor static func pause(_ milliseconds: Int = 100) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
    @MainActor static func nodes(_ app: NSRunningApplication) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        var queue = (attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).map { ($0, 0) }
        var visited: [AXUIElement] = [], result: [AXUIElement] = []
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !queue.isEmpty && result.count < 600 && ContinuousClock.now < deadline {
            let (element, depth) = queue.removeFirst()
            if visited.contains(where: { CFEqual($0, element) }) { continue }
            visited.append(element)
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier else { continue }
            result.append(element)
            if depth < 32 {
                queue += (attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).map { ($0, depth + 1) }
            }
        }
        return result
    }
    static func labels(_ element: AXUIElement) -> [String] {
        let secure = text(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
        return [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute].map {
            $0 == kAXValueAttribute && secure ? "[protected value omitted]" : String(text(element, $0).prefix(240))
        }
    }
    @MainActor static func snapshot(_ app: NSRunningApplication, _ name: String) throws {
        let tree: [[String: Any]] = nodes(app).map { element in
            ["role": text(element, kAXRoleAttribute), "subrole": text(element, kAXSubroleAttribute),
             "labels": labels(element), "enabled": (attribute(element, kAXEnabledAttribute) as? Bool) ?? false]
        }
        try JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent(name + "-ax.json"), options: .atomic)
        snapshots.append(["name": name, "nodes": tree.count])
    }
    @MainActor static func capture(_ app: NSRunningApplication, _ name: String) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw DiscoveryError.refused("preexisting screen access lost") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 &&
            $0.frame.width >= 400 && $0.frame.height >= 300
        }
        guard let window = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            throw DiscoveryError.timeout("owned reference window")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width.rounded(.up)); configuration.height = Int(window.frame.height.rounded(.up))
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard image.width == configuration.width && image.height == configuration.height,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw DiscoveryError.capture }
        let file = name + ".png"
        try png.write(to: evidence.appendingPathComponent(file), options: .atomic)
        images.append(["file": file, "ownedProcessID": app.processIdentifier, "ownedWindowID": window.windowID,
                       "width": image.width, "height": image.height,
                       "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
                       "method": "SCScreenshotManager.desktopIndependentWindow", "permissionRequested": false])
    }
    @MainActor static func shutdown(_ app: NSRunningApplication) async -> Bool {
        if app.isTerminated { return false }
        let accepted = app.terminate()
        for _ in 0..<100 { if app.isTerminated { return accepted }; await pause() }
        _ = app.forceTerminate()
        for _ in 0..<30 { if app.isTerminated { break }; await pause() }
        return false
    }
    @MainActor static func run(_ url: URL, expectedHash: String) async throws {
        try check(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "preexisting-access")
        try check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "normal-motion")
        try check(NSRunningApplication.runningApplications(withBundleIdentifier: "com.ardia.browser").isEmpty,
                  "fresh-process-context")
        let beforeAX = AXIsProcessTrusted(), beforeScreen = CGPreflightScreenCaptureAccess()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true; configuration.promptsUserIfNeeded = false
        configuration.environment = ["DO_NOT_TRACK": "1", "ARDIA_TELEMETRY": "0"]
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app { continuation.resume(returning: app) }
                else { continuation.resume(throwing: error ?? DiscoveryError.refused("launch failed")) }
            }
        }
        guard let executable = app.executableURL else { throw DiscoveryError.refused("missing executable") }
        try check(app.bundleURL?.standardizedFileURL == url.standardizedFileURL &&
                  app.bundleIdentifier == "com.ardia.browser" && (try hash(executable)) == expectedHash, "matching-app")
        application = app
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var skip: AXUIElement?
        while ContinuousClock.now < deadline && !app.isTerminated {
            skip = nodes(app).first { element in
                text(element, kAXRoleAttribute) == kAXButtonRole && labels(element).contains("Skip") &&
                (attribute(element, kAXEnabledAttribute) as? Bool) == true
            }
            if skip != nil { break }
            await pause()
        }
        try snapshot(app, "intro-active")
        try check(skip != nil && app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  "source-backed-intro")
        try await capture(app, "intro-active"); try check(images.count == 1, "intro-capture")
        await pause(450)
        try snapshot(app, "intro-progress"); try await capture(app, "intro-progress")
        try check(images.count == 2, "intro-progress-capture")
        // Re-resolve the live control after capture; never act on a stale AX node.
        skip = nodes(app).first { text($0, kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Skip") &&
            (attribute($0, kAXEnabledAttribute) as? Bool) == true }
        guard app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, let skip else {
            throw DiscoveryError.refused("owned intro Skip no longer available")
        }
        let action = AXUIElementPerformAction(skip, kAXPressAction as CFString)
        guard action == .success else { throw DiscoveryError.action(action.rawValue) }
        let afterDeadline = ContinuousClock.now.advanced(by: .seconds(12))
        var leftIntro = false
        while ContinuousClock.now < afterDeadline && !app.isTerminated {
            let tree = nodes(app)
            let hasContent = tree.contains { element in
                text(element, kAXRoleAttribute) == kAXStaticTextRole && labels(element).contains {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    !["Ardia", "Netnyahoo", "Your new home on the internet"].contains($0)
                }
            }
            if hasContent && !tree.contains(where: { text($0, kAXRoleAttribute) == kAXButtonRole && labels($0).contains("Skip") }) {
                leftIntro = true; break
            }
            await pause()
        }
        try check(leftIntro, "normal-skip")
        await pause(500); try snapshot(app, "after-intro"); try await capture(app, "after-intro")
        try check(images.count == 3, "after-intro-capture")
        try check(AXIsProcessTrusted() == beforeAX && CGPreflightScreenCaptureAccess() == beforeScreen, "permission-unchanged")
        let normal = await shutdown(app)
        try check(normal && app.isTerminated, "normal-shutdown")
    }
    @MainActor static func main() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITHUB_ACTIONS"] == "true", environment["RUNNER_OS"] == "macOS",
              let path = environment["ALCOVE_REFERENCE_APP"], let output = environment["ALCOVE_REFERENCE_OUTPUT"],
              let expectedHash = environment["ALCOVE_REFERENCE_EXEC_SHA256"] else { exit(64) }
        let appURL = URL(fileURLWithPath: path).standardizedFileURL
        evidence = URL(fileURLWithPath: output, isDirectory: true).standardizedFileURL
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            var errorText: String?
            if CommandLine.arguments.dropFirst().elementsEqual(["--cleanup"]) {
                var results: [[String: Any]] = []
                for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL == appURL {
                    if let executable = app.executableURL, (try? hash(executable)) == expectedHash {
                        let normal = await shutdown(app)
                        results.append(["pid": app.processIdentifier, "normal": normal, "terminated": app.isTerminated])
                    }
                }
                let remaining = results.filter { ($0["terminated"] as? Bool) != true }.count
                do { try JSONSerialization.data(withJSONObject: ["matchedBefore": results.count, "remaining": remaining, "results": results], options: [.prettyPrinted, .sortedKeys])
                        .write(to: evidence.appendingPathComponent("cleanup.json"), options: .atomic) }
                catch { print("FAIL: cleanup evidence write", error); exit(2) }
                exit(remaining == 0 ? 0 : 1)
            }
            do { try await run(appURL, expectedHash: expectedHash) }
            catch {
                errorText = String(describing: error); print("FAIL:", error)
                if let app = application, !app.isTerminated {
                    try? snapshot(app, "failure"); try? await capture(app, "failure")
                }
            }
            var cleanupTerminated = true
            if let app = application, !app.isTerminated { _ = await shutdown(app); cleanupTerminated = app.isTerminated }
            let result: [String: Any] = ["checks": checks, "error": errorText as Any? ?? NSNull(), "images": images,
                "snapshots": snapshots, "ownedPID": application?.processIdentifier ?? -1,
                "cleanupTerminated": cleanupTerminated, "success": errorText == nil && cleanupTerminated,
                "scope": "Normally signed upstream reference startup/intro discovery only; no extension or Alcove host qualification"]
            do { try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appendingPathComponent("discovery.json"), options: .atomic) }
            catch { print("FAIL: evidence write", error); exit(2) }
            exit(errorText == nil && cleanupTerminated ? 0 : 1)
        }
        NSApplication.shared.run()
    }
}
