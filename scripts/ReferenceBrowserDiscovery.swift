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
    @MainActor static var actions: [[String: Any]] = []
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
    @MainActor static func nodes(_ app: NSRunningApplication, roots: [AXUIElement]? = nil) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        var seeds = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let menu = attribute(root, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() {
            seeds.append(unsafeBitCast(menu, to: AXUIElement.self))
        }
        var queue = (roots ?? seeds).map { ($0, 0) }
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
    static func enabledEvidence(_ element: AXUIElement) -> [String: Any] {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &raw)
        var result: [String: Any] = ["status": status.rawValue, "available": status == .success && raw != nil]
        if let raw {
            result["typeID"] = CFGetTypeID(raw)
            result["isBoolean"] = CFGetTypeID(raw) == CFBooleanGetTypeID()
            if CFGetTypeID(raw) == CFBooleanGetTypeID() { result["boolean"] = (raw as? Bool) as Any? ?? NSNull() }
        }
        return result
    }
    static func actionEvidence(_ element: AXUIElement) -> [String: Any] {
        var raw: CFArray?
        let status = AXUIElementCopyActionNames(element, &raw)
        return ["status": status.rawValue, "names": raw as? [String] ?? []]
    }
    static func frameEvidence(_ element: AXUIElement) -> [String: Any] {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return [:] }
        return ["x": Double(point.x), "y": Double(point.y), "width": Double(size.width), "height": Double(size.height)]
    }
    @MainActor static func snapshot(_ app: NSRunningApplication, _ name: String) throws {
        let tree: [[String: Any]] = nodes(app).map { element in
            var rawNames: CFArray?
            let namesStatus = AXUIElementCopyAttributeNames(element, &rawNames)
            return ["role": text(element, kAXRoleAttribute), "subrole": text(element, kAXSubroleAttribute),
                    "labels": labels(element), "enabled": enabledEvidence(element), "actions": actionEvidence(element),
                    "attributeNamesStatus": namesStatus.rawValue, "attributeNames": rawNames as? [String] ?? [],
                    "frame": frameEvidence(element)]
        }
        try JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent(name + "-ax.json"), options: .atomic)
        snapshots.append(["name": name, "nodes": tree.count,
                          "active": app.isActive, "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1])
    }
    @MainActor static func press(_ element: AXUIElement, app: NSRunningApplication, name: String, expectedURL: URL, expectedHash: String) throws {
        var pid: pid_t = 0
        let beforeLabels = labels(element), beforeRole = text(element, kAXRoleAttribute)
        let enabled = enabledEvidence(element), supported = actionEvidence(element)
        guard app.bundleURL?.standardizedFileURL == expectedURL.standardizedFileURL,
              app.bundleIdentifier == "com.ardia.browser", let executable = app.executableURL,
              (try hash(executable)) == expectedHash,
              app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier,
              enabled["status"] as? Int32 == AXError.success.rawValue, enabled["isBoolean"] as? Bool == true,
              enabled["boolean"] as? Bool == true, supported["status"] as? Int32 == AXError.success.rawValue,
              (supported["names"] as? [String] ?? []).contains(kAXPressAction) else {
            throw DiscoveryError.refused("fresh enabled supported owned action: " + name)
        }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        actions.append(["name": name, "role": beforeRole, "labels": beforeLabels,
                        "enabled": enabled, "supported": supported, "result": result.rawValue, "pid": pid])
        guard result == .success else { throw DiscoveryError.action(result.rawValue) }
    }
    @MainActor static func capture(_ app: NSRunningApplication, _ name: String, target: AXUIElement? = nil) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw DiscoveryError.refused("preexisting screen access lost") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let expectedFrame = target.map(frameEvidence)
        let expectedTitle = target.map { text($0, kAXTitleAttribute) }
        if let target {
            var pid: pid_t = 0
            guard AXUIElementGetPid(target, &pid) == .success, pid == app.processIdentifier,
                  expectedFrame?.count == 4 else { throw DiscoveryError.refused("owned capture target") }
        }
        let candidates = content.windows.filter {
            $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 &&
            $0.frame.width >= 400 && $0.frame.height >= 300 && (target == nil || (
                $0.title == expectedTitle && abs($0.frame.minX - (expectedFrame?["x"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.minY - (expectedFrame?["y"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.width - (expectedFrame?["width"] as? Double ?? .infinity)) <= 1 &&
                abs($0.frame.height - (expectedFrame?["height"] as? Double ?? .infinity)) <= 1))
        }
        guard candidates.count == 1, let window = candidates.first else {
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
        var setupWindow: AXUIElement?
        while ContinuousClock.now < deadline && !app.isTerminated {
            let matching = nodes(app).filter { text($0, kAXRoleAttribute) == kAXWindowRole }.filter { window in
                nodes(app, roots: [window]).contains { text($0, kAXRoleAttribute) == kAXTextAreaRole && labels($0).contains("Where are you coming from?") }
            }
            if matching.count == 1 { setupWindow = matching[0]; break }
            await pause()
        }
        try snapshot(app, "source-setup")
        try check(setupWindow != nil && app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  "first-run-source-screen")
        try await capture(app, "source-setup", target: setupWindow)
        let parents = nodes(app).filter {
            text($0, kAXRoleAttribute) == kAXMenuBarItemRole && labels($0).contains("Ardia")
        }
        guard parents.count == 1 else { throw DiscoveryError.refused("unique native Ardia menu") }
        try press(parents[0], app: app, name: "open-native-app-menu", expectedURL: url, expectedHash: expectedHash)
        await pause(150)
        try snapshot(app, "native-app-menu")
        let freshParents = nodes(app).filter { text($0, kAXRoleAttribute) == kAXMenuBarItemRole && labels($0).contains("Ardia") }
        guard freshParents.count == 1 else { throw DiscoveryError.refused("fresh unique native Ardia menu") }
        let items = nodes(app, roots: freshParents).filter {
            text($0, kAXRoleAttribute) == kAXMenuItemRole && ["Settings…", "Settings..."].contains(text($0, kAXTitleAttribute))
        }
        guard items.count == 1 else { throw DiscoveryError.refused("unique native Settings menu item") }
        // Re-resolved live menu item; never translate absent AXEnabled into true.
        try press(items[0], app: app, name: "open-normal-settings", expectedURL: url, expectedHash: expectedHash)
        try check(actions.count == 2, "settings-menu-actionable")
        let settingsDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        var settingsWindow: AXUIElement?
        while ContinuousClock.now < settingsDeadline && !app.isTerminated {
            let tree = nodes(app)
            let windows = tree.filter { text($0, kAXRoleAttribute) == kAXWindowRole && text($0, kAXTitleAttribute) == "Settings" }.filter { window in
                nodes(app, roots: [window]).contains { element in
                    [kAXTextAreaRole, kAXStaticTextRole, kAXButtonRole].contains(text(element, kAXRoleAttribute)) && labels(element).contains("General") ||
                    text(element, kAXSubroleAttribute) == kAXSearchFieldSubrole
                }
            }
            if windows.count == 1 { settingsWindow = windows[0]; break }
            await pause()
        }
        try snapshot(app, "normal-settings")
        try check(settingsWindow != nil, "normal-settings-open")
        try await capture(app, "normal-settings", target: settingsWindow)
        try check(images.count == 2, "settings-capture")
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
                "snapshots": snapshots, "actions": actions, "introFlowQualified": false, "originalUBOQualified": false, "ownedPID": application?.processIdentifier ?? -1,
                "cleanupTerminated": cleanupTerminated, "success": errorText == nil && cleanupTerminated,
                "scope": "Normally signed upstream reference ordinary Settings discovery only; no intro, extension or Alcove host qualification"]
            do { try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: evidence.appendingPathComponent("discovery.json"), options: .atomic) }
            catch { print("FAIL: evidence write", error); exit(2) }
            exit(errorText == nil && cleanupTerminated ? 0 : 1)
        }
        NSApplication.shared.run()
    }
}
