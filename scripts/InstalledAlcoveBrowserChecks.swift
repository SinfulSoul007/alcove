import AppKit
import ApplicationServices
import ScreenCaptureKit
import CryptoKit

private enum InstalledSmokeError: Error { case environment(String), launch, wrongApp, timeout(String), ax(String, Int32), missing(String), protection }
@main struct InstalledAlcoveFreshBrowserChecks {
    @MainActor static var owned: [NSRunningApplication] = []
    @MainActor static var checks = 0
    @MainActor static var evidence: URL!
    @MainActor static var observedAXBoundaries = Set<String>()
    @MainActor static var openingObserved = false
    @MainActor static var openingCaptured = false
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    static func text(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
    static func labels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute].map { text(element, $0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    @MainActor static func check(_ ok: Bool, _ name: String) throws {
        guard ok else { throw InstalledSmokeError.timeout(name) }
        checks += 1; print("PASS:", name)
    }
    @MainActor static func pause(_ milliseconds: Int = 100) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
    @MainActor static func launch(_ url: URL) async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true; configuration.promptsUserIfNeeded = false
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app { continuation.resume(returning: app) } else { continuation.resume(throwing: error ?? InstalledSmokeError.launch) }
            }
        }
        guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL else { throw InstalledSmokeError.wrongApp }
        owned.append(app); return app
    }
    @MainActor static func nodes(_ app: NSRunningApplication, menus: Bool = false, window: AXUIElement? = nil) throws -> [AXUIElement] {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 3)
        var queue: [(AXUIElement, Int)] = []
        if menus, let menu = attribute(application, kAXMenuBarAttribute) { queue.append((unsafeBitCast(menu, to: AXUIElement.self), 0)) }
        if let window { queue.append((window, 0)) }
        else if let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] { queue.append(contentsOf: windows.map { ($0, 0) }) }
        var result: [AXUIElement] = [], visited: [AXUIElement] = []
        while !queue.isEmpty && result.count < 600 {
            let (element, depth) = queue.removeFirst()
            if visited.contains(where: { CFEqual($0, element) }) { continue }
            visited.append(element)
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success else { continue }
            if pid != app.processIdentifier {
                // WebKit and native remote controls may have another process.
                // Follow only this owned tree and require its public AX window
                // to belong to Alcove; a scoped query must match that window.
                var windowPID: pid_t = 0
                guard let value = attribute(element, kAXWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
                let owningWindow = unsafeBitCast(value, to: AXUIElement.self)
                guard AXUIElementGetPid(owningWindow, &windowPID) == .success, windowPID == app.processIdentifier,
                      window.map({ CFEqual($0, owningWindow) }) ?? true else { continue }
                let role = text(element, kAXRoleAttribute), token = "accepted:\(pid):\(depth):\(role)"
                if observedAXBoundaries.insert(token).inserted {
                    print("OWNED_AX_REMOTE_ACCEPTED", pid, "depth", depth, "role", role, "windowPID", windowPID, "scopedWindowMatched", window != nil)
                }
            }
            result.append(element)
            if depth == 32, observedAXBoundaries.insert("depth32:" + text(element, kAXRoleAttribute)).inserted {
                print("OWNED_AX_DEPTH_BOUNDARY", text(element, kAXRoleAttribute), labels(element))
            }
            if depth < 32 {
                let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
                queue.append(contentsOf: children.map { ($0, depth + 1) })
            }
        }
        return result
    }
    static func descendantLabels(_ root: AXUIElement, ownedPID: pid_t) -> [String] {
        var queue = [(root, 0)], result: [String] = [], visited = 0
        while !queue.isEmpty && visited < 150 {
            let (element, depth) = queue.removeFirst(); visited += 1
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success && pid == ownedPID else { continue }
            result.append(contentsOf: labels(element))
            if depth < 20, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children.map { ($0, depth + 1) }) }
        }
        return result
    }
    @MainActor static func observeOpening(_ all: [AXUIElement], in app: NSRunningApplication, stage: String) async throws {
        guard all.contains(where: { labels($0).contains("Skip opening animation") }) else { return }
        openingObserved = true
        guard !openingCaptured else { return }
        print("OWNED_INSTALLED_OPENING_OBSERVED", app.processIdentifier, stage)
        try await capture(app, "installed-opening-active")
        openingCaptured = true
        await pause(450)
        try await capture(app, "installed-opening-progress")
    }
    @MainActor static func find(_ label: String, in app: NSRunningApplication, menus: Bool = false, window: AXUIElement? = nil, role: String? = nil) async throws -> AXUIElement {
        for _ in 0..<100 {
            let all = try nodes(app, menus: menus, window: window)
            try await observeOpening(all, in: app, stage: "find")
            if let found = all.first(where: { element in
                labels(element).contains(label) && (role.map { text(element, kAXRoleAttribute) == $0 } ?? true) &&
                    (label != "Continue" || attribute(element, kAXEnabledAttribute) as? Bool == true)
            }) { return found }
            if app.isTerminated { throw InstalledSmokeError.launch }
            await pause()
        }
        for element in try nodes(app, menus: menus, window: window) { print("OWNED_INSTALLED_AX", text(element, kAXRoleAttribute), labels(element).map { String($0.prefix(110)) }) }
        throw InstalledSmokeError.missing(label)
    }
    static func press(_ element: AXUIElement, _ name: String) throws {
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard result == .success else { throw InstalledSmokeError.ax(name, result.rawValue) }
    }
    @MainActor static func capture(_ app: NSRunningApplication, _ name: String, windowTitle: String? = nil) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw InstalledSmokeError.environment("preexisting compositor access absent") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.frame.width >= 400 && $0.frame.height >= 300 && (windowTitle == nil || $0.title == windowTitle) }
        guard let window = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { throw InstalledSmokeError.timeout("owned installed window") }
        let configuration = SCStreamConfiguration(); configuration.width = Int(window.frame.width.rounded(.up)); configuration.height = Int(window.frame.height.rounded(.up)); configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw InstalledSmokeError.launch }
        try png.write(to: evidence.appendingPathComponent(name + ".png"), options: .atomic)
        let receipt: [String: Any] = ["case": name, "method": "SCScreenshotManager.desktopIndependentWindow", "ownedProcessID": app.processIdentifier, "ownedWindowID": window.windowID, "width": image.width, "height": image.height, "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(), "screenRecordingAlreadyGranted": true]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent(name + ".json"), options: .atomic)
        print("OWNED_INSTALLED_CAPTURE", name, image.width, image.height)
    }
    @MainActor static func fileMenu(in app: NSRunningApplication) async throws -> AXUIElement {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        for _ in 0..<100 {
            if let value = attribute(application, kAXMenuBarAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
                let bar = unsafeBitCast(value, to: AXUIElement.self)
                for item in attribute(bar, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(item, &pid) == .success && pid == app.processIdentifier else { continue }
                    if text(item, kAXTitleAttribute) == "File" || text(item, kAXDescriptionAttribute) == "File" { return item }
                }
            }
            await pause()
        }
        throw InstalledSmokeError.missing("File menu")
    }
    @MainActor static func menuItem(_ name: String, below menu: AXUIElement, app: NSRunningApplication) async throws -> AXUIElement {
        for _ in 0..<100 {
            var queue = [(menu, 0)], visited = 0
            while !queue.isEmpty && visited < 100 {
                let (item, depth) = queue.removeFirst(); visited += 1
                var pid: pid_t = 0
                guard AXUIElementGetPid(item, &pid) == .success && pid == app.processIdentifier else { continue }
                if text(item, kAXTitleAttribute) == name || text(item, kAXDescriptionAttribute) == name { return item }
                if depth < 6, let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children.map { ($0, depth + 1) }) }
            }
            await pause()
        }
        throw InstalledSmokeError.missing("File → " + name)
    }
    @MainActor static func typeName(_ name: String, in app: NSRunningApplication) async throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw InstalledSmokeError.launch }
            event.flags = .maskCommand; event.postToPid(app.processIdentifier)
        }
        await pause()
        let units = Array(name.utf16)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw InstalledSmokeError.launch }
            units.withUnsafeBufferPointer { buffer in event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!) }
            print("OWNED_INSTALLED_UNICODE_EVENT", app.processIdentifier, "down", down,
                  "flags", event.flags.rawValue, "command", event.flags.contains(.maskCommand), "utf16Count", units.count)
            event.postToPid(app.processIdentifier)
        }
        await pause(300)
    }
    @MainActor static func waitForFieldValue(_ expected: String, label: String, in app: NSRunningApplication) async throws -> AXUIElement {
        var latest = try await find(label, in: app)
        for attempt in 0..<100 {
            if let current = try nodes(app).first(where: { labels($0).contains(label) && text($0, kAXRoleAttribute) == kAXTextFieldRole }) {
                latest = current
                if text(current, kAXValueAttribute) == expected {
                    print("OWNED_INSTALLED_TEXT_VALUE_READY", app.processIdentifier, "poll", attempt)
                    return current
                }
            }
            if app.isTerminated { throw InstalledSmokeError.launch }
            await pause(50)
        }
        print("OWNED_INSTALLED_TEXT_VALUE_NOT_READY", app.processIdentifier,
              "focused", attribute(latest, kAXFocusedAttribute) as? Bool ?? false,
              "value", String(text(latest, kAXValueAttribute).prefix(80)))
        return latest
    }
    @MainActor static func key(_ code: CGKeyCode, flags: CGEventFlags = [], app: NSRunningApplication) async throws {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { throw InstalledSmokeError.launch }
            event.flags = flags; event.postToPid(app.processIdentifier)
        }
        await pause(250)
    }
    @MainActor static func navigate(_ path: String, in app: NSRunningApplication, window: AXUIElement? = nil, newTab: Bool = false) async throws {
        try await key(newTab ? 17 : 37, flags: .maskCommand, app: app)
        let address = try await find("Search or Enter URL…", in: app, window: window)
        guard AXUIElementSetAttributeValue(address, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw InstalledSmokeError.missing("focused browser address") }
        try await typeName(path, in: app)
        try await key(36, app: app)
    }
    @MainActor static func close(_ app: NSRunningApplication) async -> Bool {
        if app.isTerminated { return true }
        let requested = app.terminate()
        for _ in 0..<100 { if app.isTerminated { return requested }; await pause() }
        return false
    }
    @MainActor static func cleanup() async {
        for app in owned where !app.isTerminated {
            if !(await close(app)) { print("OWNED_INSTALLED_CLEANUP_FORCE", app.processIdentifier); app.forceTerminate() }
        }
    }
    @MainActor static func run() async throws {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", AXIsProcessTrusted() else { throw InstalledSmokeError.environment("hosted client must already have AX access") }
        guard let path = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_APP"], let directory = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_EVIDENCE"] else { throw InstalledSmokeError.environment("missing fixed test paths") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard url.lastPathComponent == "Alcove.app", url.deletingLastPathComponent().lastPathComponent == "Applications" else { throw InstalledSmokeError.wrongApp }
        evidence = URL(fileURLWithPath: directory, isDirectory: true); try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        let info = Bundle(url: url)!.infoDictionary!
        try check(info["CFBundleIdentifier"] as? String == "dev.openbrowser.mac", "The installed app has Alcove's actual bundle identity")
        print("INSTALLED_BUNDLE_VERSION", info["CFBundleShortVersionString"]!, info["CFBundleVersion"]!)
        print("INSTALLED_REDUCE_MOTION", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let requiresOpening = ProcessInfo.processInfo.environment["ALCOVE_REQUIRE_OPENING_ANIMATION"] == "true"
        if requiresOpening { try check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "The disposable runner actually enables normal motion before app launch") }
        var app = try await launch(url)
        let initialPID = app.processIdentifier
        try markOwnedPhase(app, "first-visible")
        print("OWNED_INSTALLED_LAUNCH", initialPID, "finished", app.isFinishedLaunching, "terminated", app.isTerminated, "active", app.isActive, "hidden", app.isHidden)
        for _ in 0..<100 {
            let initialNodes = try nodes(app)
            // A native window can expose its controls before SwiftUI has
            // populated the intro's accessibility subtree. Keep observing
            // until an actual intro or usable setup milestone is available.
            try await observeOpening(initialNodes, in: app, stage: "first-accessible-window")
            let setupReady = initialNodes.contains { labels($0).contains("Continue") && attribute($0, kAXEnabledAttribute) as? Bool == true }
            if openingObserved || setupReady { break }
            await pause()
        }
        let initialWindows = attribute(AXUIElementCreateApplication(initialPID), kAXWindowsAttribute) as? [AXUIElement] ?? []
        print("OWNED_INSTALLED_INITIAL_WINDOWS", initialWindows.count, "finished", app.isFinishedLaunching, "terminated", app.isTerminated, "active", app.isActive, "hidden", app.isHidden)
        try await capture(app, "installed-first-visible")
        await pause(700); try await capture(app, "installed-welcome-next-frame")
        let firstContinue = try await find("Continue", in: app)
        try check(attribute(firstContinue, kAXEnabledAttribute) as? Bool == true, "The actual first-launch setup becomes usable")
        if requiresOpening { try check(openingObserved && openingCaptured, "The installed first-run animation is actually exposed and transitions into usable setup") }
        try await capture(app, "installed-welcome-step-one")
        try press(firstContinue, "Continue to themes")
        let sage = try await find("Sage", in: app)
        try press(sage, "Choose Sage")
        await pause(600); try await capture(app, "installed-welcome-theme")
        try press(try await find("Continue", in: app), "Continue to setup")
        var field = try await find("Name your first Space", in: app)
        let focused = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        await pause(); try check(focused == .success, "Public AX focuses the actual first Space name editor")
        print("OWNED_INSTALLED_INPUT_CAPABILITY", app.processIdentifier,
              "postEvents", CGPreflightPostEventAccess(), "AXTrusted", AXIsProcessTrusted(), "active", app.isActive)
        try await typeName("Installed Smoke", in: app)
        // Posting a native event is asynchronous. Observe the current editor;
        // never resend the text or replace the app's value through AX.
        field = try await waitForFieldValue("Installed Smoke", label: "Name your first Space", in: app)
        try check(text(field, kAXValueAttribute) == "Installed Smoke", "Targeted keyboard input edits the actual first Space name")
        let automatic = try await find("Check for new versions automatically", in: app)
        try check((attribute(automatic, kAXValueAttribute) as? NSNumber)?.boolValue == false, "First-run automatic update checks remain opt-in")
        try await capture(app, "installed-welcome-setup")
        try press(try await find("Start browsing", in: app), "Finish actual setup")
        _ = try await find("Installed Smoke", in: app)
        try check(true, "The normal installed browser keeps the Space name entered during setup")
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: down) else { throw InstalledSmokeError.launch }
            event.flags = .maskCommand; event.postToPid(app.processIdentifier)
        }
        for _ in 0..<100 {
            let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
            if app.isTerminated || windows.isEmpty { break }
            await pause()
        }
        let remaining = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
        try check(remaining.isEmpty, "Actual Command-W closes the ordinary empty browser window")
        try check(!app.isTerminated, "Closing the empty window keeps the actual Alcove process running")
        let reopenFile = try await fileMenu(in: app)
        try press(reopenFile, "File menu without a window")
        try press(try await menuItem("Open Main Window", below: reopenFile, app: app), "Open Main Window")
        _ = try await find("Installed Smoke", in: app)
        try check(!app.isTerminated && app.processIdentifier == initialPID, "The resident app reopens its normal window with the saved Space")
        try await capture(app, "installed-empty-window-reopened")
        guard let site = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_TEST_SITE"],
              let siteURL = URL(string: site), siteURL.host == "127.0.0.1", siteURL.scheme == "http" else { throw InstalledSmokeError.environment("missing owned loopback website") }
        try await navigate(site + "/one", in: app)
        _ = try await find("Alcove owned page one", in: app)
        try check(true, "The ordinary installed WebKit browser loads the owned HTTP page and its real document title")
        try await capture(app, "installed-browser-first-page")
        try await key(17, flags: .maskCommand, app: app)
        let nextAddress = try await find("Search or Enter URL…", in: app)
        _ = AXUIElementSetAttributeValue(nextAddress, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try await typeName(site + "/two", in: app)
        try await key(36, app: app)
        _ = try await find("Alcove owned page two", in: app)
        try check(true, "Actual Command-T opens a second independently loaded website tab")
        try await key(13, flags: .maskCommand, app: app)
        _ = try await find("Alcove owned page one", in: app)
        let browserWindows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
        let todayAfterClose = descendantLabels(try await find("Today tabs", in: app), ownedPID: app.processIdentifier)
        try check(!app.isTerminated && browserWindows.count == 1 && !todayAfterClose.contains(where: { $0 == "Alcove owned page two" || $0.hasSuffix(", Alcove owned page two") }) && !(try nodes(app)).contains(where: { labels($0).contains("Alcove owned page two") }), "Command-W closes the current website tab while the other tab keeps its window open")
        try await key(35, flags: [.maskCommand, .maskShift], app: app)
        try await capture(app, "installed-browser-after-pin-shortcut")
        let pinnedArea = try await find("Pinned tabs", in: app)
        let pinLabels = descendantLabels(pinnedArea, ownedPID: app.processIdentifier)
        print("OWNED_INSTALLED_PINNED_LABELS", pinLabels)
        try check(pinLabels.contains(where: { $0 == "Alcove owned page one" || $0.hasSuffix(", Alcove owned page one") }), "The actual Pin shortcut moves the website into the separate Pinned shelf")
        let folderFile = try await fileMenu(in: app)
        try press(folderFile, "File before new folder")
        try markOwnedPhase(app, "new-folder-modal")
        try press(try await menuItem("New Folder…", below: folderFile, app: app), "New Folder")
        let folderName = try await find("Folder name", in: app)
        try markOwnedPhase(app, "folder-field-ready")
        _ = AXUIElementSetAttributeValue(folderName, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try await typeName("Installed QA Folder", in: app)
        try press(try await find("Create Folder", in: app), "Create owned folder")
        _ = try await find("Installed QA Folder", in: app)
        try check(true, "The ordinary installed browser creates a named native sidebar folder")
        try await capture(app, "installed-browser-pinned-folder")
        try press(try await find("Pinned", in: app), "Collapse Pinned shelf")
        await pause(350)
        try check(text(try await find("Pinned", in: app), kAXValueAttribute).hasPrefix("Collapsed"), "The installed Pinned shelf collapses with its disclosure state exposed")
        try press(try await find("Pinned", in: app), "Expand Pinned shelf")
        _ = try await find("Installed QA Folder", in: app)
        try check(text(try await find("Pinned", in: app), kAXValueAttribute) == "Expanded", "The installed shelf re-expands with its saved pin and folder available")
        print("INSTALLED_NEW_EASEL_BEGIN", ProcessInfo.processInfo.systemUptime)
        let file = try await fileMenu(in: app)
        try press(file, "File menu")
        try press(try await menuItem("New Easel", below: file, app: app), "New Easel")
        let addNote = try await find("Add your first note", in: app)
        try press(addNote, "Add first note")
        let note = try await find("Canvas note", in: app)
        print("INSTALLED_NEW_EASEL_END", ProcessInfo.processInfo.systemUptime)
        let marker = "Installed protected note 🌱 " + UUID().uuidString
        _ = AXUIElementSetAttributeValue(note, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let edited = AXUIElementSetAttributeValue(note, kAXValueAttribute as CFString, marker as CFString)
        try check(edited == .success && text(note, kAXValueAttribute) == marker, "The ordinary sandboxed app accepts complete Unicode note input")
        try press(try await find("Pen tool", in: app), "Pen tool")
        await pause(900)
        try await capture(app, "installed-normal-note-saved")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations = [home.appendingPathComponent("Library/Containers/dev.openbrowser.mac/Data/Library/Application Support/OpenBrowser/session-v2.sealed"), home.appendingPathComponent("Library/Application Support/OpenBrowser/session-v2.sealed")]
        let files = locations.filter { FileManager.default.fileExists(atPath: $0.path) }
        try check(files.count == 1, "The actual installed app creates one normal protected session file")
        let sealed = try Data(contentsOf: files[0])
        try check(!sealed.isEmpty && sealed.range(of: Data(marker.utf8)) == nil, "The actual normal session does not expose the saved note as plaintext")
        let closed = await close(app)
        try check(closed && app.isTerminated, "Normal Quit completes after saving the owned note")
        app = try await launch(url)
        try check(app.processIdentifier != initialPID, "Cold reopen launches a fresh installed application process")
        let reopened = try await find("Canvas note", in: app)
        try check(text(reopened, kAXValueAttribute) == marker, "A fresh ordinary app restores its real Keychain-protected saved note")
        try check(!(try nodes(app)).contains(where: { labels($0).contains("Start browsing") || labels($0).contains("Skip opening animation") }), "Completed first-run setup does not replay on cold reopen")
        _ = try await find("Installed QA Folder", in: app)
        try check(true, "The actual normal cold reopen restores the created sidebar folder")
        let reopenedPinned = try await find("Pinned tabs", in: app)
        try check(descendantLabels(reopenedPinned, ownedPID: app.processIdentifier).contains(where: { $0 == "Alcove owned page one" || $0.hasSuffix(", Alcove owned page one") }), "The actual normal cold reopen preserves the website pin beside the Easel")
        try await capture(app, "installed-normal-cold-reopen")
        let privateFile = try await fileMenu(in: app)
        try press(privateFile, "File for private navigation")
        try press(try await menuItem("New Private Window", below: privateFile, app: app), "New actual private window")
        _ = try await find("PRIVATE WINDOW · History is not saved. Downloads stay on disk.", in: app)
        let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard let privateWindow = windows.first(where: { text($0, kAXTitleAttribute) == "Alcove — Private" }) else { throw InstalledSmokeError.missing("actual private window") }
        let raised = AXUIElementPerformAction(privateWindow, kAXRaiseAction as CFString)
        guard raised == .success else { throw InstalledSmokeError.ax("raise actual private window", raised.rawValue) }
        var privateFocused = false
        for _ in 0..<100 {
            if let focused = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID(), CFEqual(focused, privateWindow) { privateFocused = true; break }
            await pause()
        }
        try check(privateFocused, "The actual private window owns focus before private keyboard navigation")
        try await capture(app, "installed-private-before-navigation", windowTitle: "Alcove — Private")
        try await navigate(site + "/two", in: app, window: privateWindow)
        try await capture(app, "installed-private-navigation-submitted", windowTitle: "Alcove — Private")
        _ = try await find("Alcove owned page two", in: app, window: privateWindow)
        let privateLabels = descendantLabels(privateWindow, ownedPID: app.processIdentifier)
        try check(privateLabels.contains(where: { $0 == "Alcove owned page two" || $0.hasSuffix(", Alcove owned page two") }), "The actual installed private window loads its own real HTTP website")
        try check(!privateLabels.contains(where: { $0.contains(marker) || $0 == "Installed QA Folder" || $0 == "Canvas note" }), "The actual private window excludes normal saved note and folder content")
        try await capture(app, "installed-private-real-website", windowTitle: "Alcove — Private")
        try await key(13, flags: .maskCommand, app: app)
        for _ in 0..<100 {
            let remaining = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
            if remaining.count == 1 { break }; await pause()
        }
        let windowsAfterPrivateClose = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
        try check(!app.isTerminated && windowsAfterPrivateClose.count == 1 && !windowsAfterPrivateClose.contains(where: { text($0, kAXTitleAttribute) == "Alcove — Private" }), "Command-W closes the private website window and keeps the normal browser running")
        let retainedNote = try await find("Canvas note", in: app)
        try check(text(retainedNote, kAXValueAttribute) == marker, "Private browsing and its window closure retain the original normal note")
        let finalClosed = await close(app)
        try check(finalClosed && app.isTerminated, "The final owned app closes without leaving a browser window running")
        let receipt: [String: Any] = ["checks": checks, "failed": 0, "version": info["CFBundleShortVersionString"]!, "build": info["CFBundleVersion"]!, "bundleID": info["CFBundleIdentifier"]!, "firstProcessID": initialPID, "reopenedProcessID": app.processIdentifier, "normalSavedMarkerRestored": true, "ownedWebsiteNavigation": true, "privateHTTPNavigation": true, "normalDataExcludedFromPrivate": true, "privateCommandWClosedWindow": true, "populatedTabCommandW": true, "pinnedWebsiteRestored": true, "namedFolderRestored": true, "emptyWindowCommandWClosed": true, "appStayedResident": true, "residentMainWindowReopened": true, "plainTextMarkerAbsent": true, "sealedBytes": sealed.count, "keyProviderInjected": false, "appArgumentsInjected": false, "normalMotionRequired": requiresOpening, "openingObserved": openingObserved, "openingCaptured": openingCaptured, "preexistingAXAccess": true, "quarantineAssessment": "not simulated; downloaded artifact copy is not browser-quarantined", "scope": "Ordinary bundled app in hosted user's Applications; original update across different binaries, minimum OS, real-user hardware and full-browser coverage remain open"]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("installed-result.json"), options: .atomic)
        print("Installed Alcove smoke checks:", checks, "checked, 0 failed")
    }
    @MainActor static func markOwnedPhase(_ app: NSRunningApplication, _ phase: String) throws {
        let record: [String: Any] = ["pid": app.processIdentifier, "phase": phase, "started": Date().timeIntervalSince1970]
        try JSONSerialization.data(withJSONObject: record).write(to: evidence.appendingPathComponent("phase.json"), options: .atomic)
    }
    @MainActor static func focusOwnedWindow(_ window: AXUIElement, app: NSRunningApplication) async throws {
        let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard raised == .success else { throw InstalledSmokeError.ax("raise restored browser window", raised.rawValue) }
        for _ in 0..<100 {
            if app.isActive, let focused = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute),
               CFGetTypeID(focused) == AXUIElementGetTypeID(), CFEqual(focused, window) { return }
            await pause()
        }
        throw InstalledSmokeError.timeout("actual restored browser window focus")
    }
    @MainActor static func actualBrowserWindow(_ app: NSRunningApplication, isPrivate: Bool) async throws -> AXUIElement {
        for _ in 0..<100 {
            let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
            if let window = windows.first(where: { (text($0, kAXTitleAttribute) == "Alcove — Private") == isPrivate && text($0, kAXRoleAttribute) == kAXWindowRole }) { return window }
            await pause()
        }
        throw InstalledSmokeError.missing("owned live browser window")
    }
    @MainActor static func dumpOwnedExportUI(_ app: NSRunningApplication, _ stage: String) throws {
        print("OWNED_EXPORT_STAGE", stage)
        for element in try nodes(app) {
            let role = text(element, kAXRoleAttribute)
            if [kAXWindowRole, kAXSheetRole, kAXTextFieldRole, kAXComboBoxRole, kAXPopUpButtonRole, kAXButtonRole, kAXStaticTextRole].contains(role) {
                let values = labels(element)
                if values.contains(where: { !$0.isEmpty }) {
                    print("OWNED_EXPORT_AX", stage, role, values, "enabled", attribute(element, kAXEnabledAttribute) as Any)
                }
            }
        }
    }
    @MainActor static func exportLiveBoard(_ app: NSRunningApplication, board: String, fileExtension: String) async throws {
        let file = try await fileMenu(in: app); try press(file, "Open export menu")
        let title = fileExtension == "png" ? "Export Easel as PNG…" : "Export Easel as HTML…"
        try markOwnedPhase(app, "native-export-" + fileExtension)
        try press(try await menuItem(title, below: file, app: app), title)
        let location = try await find("Where:", in: app, role: kAXPopUpButtonRole)
        guard text(location, kAXValueAttribute) == "Documents" else { throw InstalledSmokeError.environment("native save destination must be the fresh runner's Documents folder") }
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        let output = directory.appendingPathComponent(board + "." + fileExtension)
        guard !FileManager.default.fileExists(atPath: output.path) else { throw InstalledSmokeError.environment("owned export already exists") }
        try press(try await find("Save", in: app, role: kAXButtonRole), "Save owned export in actual Documents destination")
        for _ in 0..<100 { if FileManager.default.fileExists(atPath: output.path) { break }; await pause() }
        let bytes = try Data(contentsOf: output)
        let valid: Bool
        if fileExtension == "png" { valid = NSBitmapImageRep(data: bytes).map { $0.pixelsWide > 1 && $0.pixelsHigh > 1 } == true }
        else {
            let html = String(decoding: bytes, as: UTF8.self).lowercased()
            valid = html.contains("data:image/png;base64,") && !html.contains("<script") && !html.contains("<iframe")
        }
        try check(valid, "The ordinary installed app exports its saved live-capture fallback as usable " + fileExtension)
        try markOwnedPhase(app, "native-export-complete")
        try bytes.write(to: evidence.appendingPathComponent(output.lastPathComponent), options: .atomic)
        let receipt: [String: Any] = ["selectedNativeDirectory": "Documents", "actualSavedURL": output.path, "bytes": bytes.count, "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), "method": "Actual ordinary app File menu and native NSSavePanel Save action", "arbitraryDirectoryKeyboardNavigationQualified": false]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("installed-export-" + fileExtension + ".json"), options: .atomic)
    }
    @MainActor static func runInstalledLiveCaptures() async throws {
        let startChecks = checks
        guard let path = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_APP"], let site = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_TEST_SITE"] else { throw InstalledSmokeError.environment("missing installed live fixture") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var app = try await launch(url)
        // Wait for the ordinary encrypted restore before sending commands.
        _ = try await find("Canvas note", in: app)
        for isPrivate in [false, true] {
            let scope = isPrivate ? "private" : "normal"
            let board = isPrivate ? "Installed Private Capture" : "Installed Normal Capture"
            if isPrivate {
                let file = try await fileMenu(in: app); try press(file, "Open private menu")
                try press(try await menuItem("New Private Window", below: file, app: app), "New owned private capture window")
                _ = try await find("PRIVATE WINDOW · History is not saved. Downloads stay on disk.", in: app)
            }
            var window = try await actualBrowserWindow(app, isPrivate: isPrivate)
            try await focusOwnedWindow(window, app: app)
            if isPrivate {
                try check(!descendantLabels(window, ownedPID: app.processIdentifier).contains("Installed Normal Capture"), "The installed private capture window excludes the normal saved board")
            }
            try await navigate(site + "/live", in: app, window: window, newTab: !isPrivate)
            _ = try await find("Owned live draft", in: app, window: window, role: kAXTextFieldRole)
            let file = try await fileMenu(in: app); try press(file, "Open actual capture menu")
            try press(try await menuItem("Capture Page to Easel…", below: file, app: app), "Capture actual owned webpage")
            let live = try await find("Live capture", in: app)
            if (attribute(live, kAXValueAttribute) as? NSNumber)?.boolValue != true { try press(live, "Select live capture") }
            try check((attribute(live, kAXValueAttribute) as? NSNumber)?.boolValue == true, "The installed " + scope + " capture chooser enables actual live capture")
            let name = try await find("Easel name", in: app)
            guard AXUIElementSetAttributeValue(name, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw InstalledSmokeError.missing("focused capture name") }
            try await typeName(board, in: app)
            try press(try await find("Save to Easel", in: app), "Save actual live capture")
            _ = try await find(board, in: app, window: window)
            _ = try await find("Play captured webpage", in: app, window: window)
            try check(!(try nodes(app, window: window)).contains(where: { labels($0).contains("Owned live draft") }), "The installed " + scope + " saved capture initially exposes its offline fallback")
            try await capture(app, "installed-live-" + scope + "-offline", windowTitle: isPrivate ? "Alcove — Private" : nil)
            try press(try await find("Play captured webpage", in: app, window: window), "Play actual saved capture")
            let input = try await find("Owned live draft", in: app, window: window, role: kAXTextFieldRole)
            print("OWNED_INSTALLED_LIVE_INPUT", scope, text(input, kAXRoleAttribute), text(input, kAXValueAttribute))
            try check(text(input, kAXValueAttribute) == "original", "The installed " + scope + " Play button loads the real original form")
            guard AXUIElementSetAttributeValue(input, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw InstalledSmokeError.missing("actual live form focus") }
            let draft = "Owned " + scope + " live draft 🌲 café"
            try await typeName(draft, in: app)
            try check(text(input, kAXValueAttribute) == draft, "The installed " + scope + " live capture accepts actual Unicode keyboard input")
            try press(try await find("Increase owned count", in: app, window: window, role: kAXButtonRole), "Click actual live webpage button")
            _ = try await find("Owned count: 1", in: app, window: window)
            try check(true, "The installed " + scope + " capture routes native button input to its actual webpage")
            try await capture(app, "installed-live-" + scope + "-input", windowTitle: isPrivate ? "Alcove — Private" : nil)
            try press(try await find("Stop and close live page", in: app, window: window), "Stop actual live capture")
            _ = try await find("Play captured webpage", in: app, window: window)
            try check(!(try nodes(app, window: window)).contains(where: { labels($0).contains("Owned live draft") }), "The installed " + scope + " Stop action releases the live form and retains its saved fallback")
            try await capture(app, "installed-live-" + scope + "-stopped", windowTitle: isPrivate ? "Alcove — Private" : nil)
            if !isPrivate {
                try await exportLiveBoard(app, board: board, fileExtension: "png")
                try await exportLiveBoard(app, board: board, fileExtension: "html")
                guard await close(app) else { throw InstalledSmokeError.timeout("owned live cold quit") }
                app = try await launch(url); window = try await actualBrowserWindow(app, isPrivate: false)
                _ = try await find("Play captured webpage", in: app, window: window)
                try check(!(try nodes(app, window: window)).contains(where: { labels($0).contains("Owned live draft") }), "The ordinary installed app cold-restores the live capture as an offline saved card")
                try await capture(app, "installed-live-normal-cold-offline")
                try press(try await find("Play captured webpage", in: app, window: window), "Play after actual cold reopen")
                let fresh = try await find("Owned live draft", in: app, window: window, role: kAXTextFieldRole)
                try check(text(fresh, kAXValueAttribute) == "original", "Explicit Play after cold reopen creates a fresh webpage without persisting the previous live form")
                try press(try await find("Stop and close live page", in: app, window: window), "Stop cold-reopened live page")
                _ = try await find("Play captured webpage", in: app, window: window)
            } else {
                guard let value = attribute(window, kAXCloseButtonAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw InstalledSmokeError.missing("private window close button") }
                try press(unsafeBitCast(value, to: AXUIElement.self), "Close owned private capture window")
                for _ in 0..<100 {
                    let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
                    if windows.count == 1 { break }; await pause()
                }
                let remaining = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
                let normalLabels = try nodes(app).flatMap(labels)
                try check(!app.isTerminated && remaining.count == 1 && !normalLabels.contains(board) && normalLabels.contains("Play captured webpage"), "Closing the installed private capture window disposes its board and retains the normal offline capture")
            }
        }
        let closed = await close(app)
        try check(closed && app.isTerminated, "The final installed live-capture run leaves no owned app process running")
        let result: [String: Any] = ["checks": checks-startChecks, "failed": 0, "normalPrivatePlayInputStop": true, "normalColdRestoreOffline": true, "freshPlayDoesNotRestoreLiveForm": true, "savedFallbackPNGHTMLExport": true, "browserSourceInjected": false, "keyProviderInjected": false, "scope": "External AX and targeted keyboard input to the unchanged ordinary downloaded app on the recorded hosted architecture; no physical hardware or IME claim"]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("installed-live-result.json"), options: .atomic)
        print("Installed Alcove live capture checks:", checks-startChecks, "checked, 0 failed")
    }
    @MainActor static func runInstalledAudio() async throws {
        struct Report: Decodable {
            let clientID, documentUUID, role, kind, draft, visibilityState: String
            let clientSequence, serverSequence, readyState, playedRangeCount, playCount, startClicks: Int
            let receivedAt, serverMonotonic, pageTimeMS, currentTime, volume: Double
            let duration: Double?
            let paused, muted, ended, startFulfilled: Bool
            let lastStartTrusted: Bool?
            let ownCookie: String?
        }
        struct State: Decodable {
            let clientID, role: String
            let documents: [String]
            let initialCookie: String?
            let reports: [Report]
        }
        var audioChecks = 0
        var scope = "setup"
        var receipts: [[String: Any]] = []
        let expectedChecks = 37
        func result(_ complete: Bool, error: String? = nil) throws {
            var record: [String: Any] = ["checks": audioChecks, "expectedChecks": expectedChecks, "failed": complete ? 0 : 1,
                "complete": complete, "scopes": receipts, "baseChecksUnmodified": 52,
                "browserSourceInjected": false, "keyProviderInjected": false, "appArgumentsInjected": false,
                "privateAPIUsedByExternalTester": false,
                "telemetryScope": "Owned webpage fetch reports with client/document IDs and fresh page/server timestamps; no app JavaScript injection"]
            if let error { record["error"] = error; record["failedScope"] = scope }
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("installed-audio-result.json"), options: .atomic)
            print("Installed Alcove audio checks:", audioChecks, "checked,", complete ? 0 : 1, "failed")
        }
        func audioCheck(_ value: Bool, _ name: String) throws {
            guard value else { throw InstalledSmokeError.timeout("installed audio " + scope + ": " + name) }
            audioChecks += 1; print("AUDIO PASS:", scope, name)
        }
        do {
            guard let path = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_APP"],
                  let raw = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_AUDIO_SITE"],
                  let base = URL(string: raw), base.scheme == "http", base.host == "127.0.0.1", base.port != nil,
                  base.query == nil, base.fragment == nil else { throw InstalledSmokeError.environment("missing owned installed audio site") }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 3; configuration.timeoutIntervalForResource = 4
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            func state(_ client: String) async throws -> State {
                var components = URLComponents(url: base.appendingPathComponent("state"), resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "client", value: client)]
                var request = URLRequest(url: components.url!); request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstalledSmokeError.missing("owned audio telemetry " + client) }
                try data.write(to: evidence.appendingPathComponent("installed-audio-state-" + client + ".json"), options: .atomic)
                let value = try JSONDecoder().decode(State.self, from: data)
                guard value.clientID == client, value.reports.allSatisfy({ $0.clientID == client }) else { throw InstalledSmokeError.protection }
                return value
            }
            func waitState(_ client: String, _ name: String, _ predicate: (State) -> Bool) async throws -> State {
                let deadline = ProcessInfo.processInfo.systemUptime + 18
                while ProcessInfo.processInfo.systemUptime < deadline {
                    let value = try await state(client)
                    if predicate(value) { return value }
                    await pause(100)
                }
                throw InstalledSmokeError.timeout("fresh owned audio " + name)
            }
            func advance(_ client: String, after anchor: Int, document: String) async throws -> State {
                try await waitState(client, "decoded clock advance") { value in
                    let reports = value.reports.filter { $0.serverSequence > anchor && $0.documentUUID == document && !$0.paused && $0.readyState >= 2 }
                    guard value.documents == [document], let first = reports.first, let last = reports.last else { return false }
                    return value.reports.last?.serverSequence == last.serverSequence && last.serverMonotonic - first.serverMonotonic >= 0.2 && last.pageTimeMS - first.pageTimeMS >= 150 && last.currentTime - first.currentTime > 0.1
                }
            }
            func freeze(_ client: String, after anchor: Int, document: String) async throws -> State {
                try await waitState(client, "decoded clock freeze") { value in
                    let reports = value.reports.filter { $0.serverSequence > anchor && $0.documentUUID == document }
                    let tail = Array(reports.reversed().prefix { $0.paused && $0.readyState >= 2 }.reversed())
                    guard value.documents == [document], let first = tail.first, let last = tail.last else { return false }
                    return last.serverMonotonic - first.serverMonotonic >= 0.8 && last.pageTimeMS - first.pageTimeMS >= 700 &&
                        tail.allSatisfy { abs($0.currentTime - first.currentTime) < 0.025 }
                }
            }
            let app = try await launch(URL(fileURLWithPath: path, isDirectory: true))
            _ = try await find("Play captured webpage", in: app)
            var normalClient = "", normalDocument = ""
            var normalWindow: AXUIElement?
            for isPrivate in [false, true] {
                scope = isPrivate ? "private" : "normal"
                let sourceClient = scope + "-" + UUID().uuidString.lowercased()
                let idleClient = scope + "-" + UUID().uuidString.lowercased()
                let sourceTitle = "Owned " + scope + " audio source", idleTitle = "Owned " + scope + " idle audio"
                let draft = "Owned " + scope + " audio draft 🌲 café " + UUID().uuidString
                if isPrivate {
                    let file = try await fileMenu(in: app); try press(file, "File for private audio")
                    try press(try await menuItem("New Private Window", below: file, app: app), "New private audio window")
                }
                let window = try await actualBrowserWindow(app, isPrivate: isPrivate)
                try await focusOwnedWindow(window, app: app)
                let windowTitle = text(window, kAXTitleAttribute)
                func captureAudio(_ name: String) async throws {
                    let currentTitle = text(window, kAXTitleAttribute)
                    let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
                    guard windows.filter({ text($0, kAXTitleAttribute) == currentTitle }).count == 1 else { throw InstalledSmokeError.protection }
                    try await capture(app, "installed-audio-" + scope + "-" + name, windowTitle: currentTitle)
                }
                func nativeButton(_ name: String) async throws -> AXUIElement {
                    let button = try await find(name, in: app, window: window, role: kAXButtonRole)
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(button, &pid) == .success, pid == app.processIdentifier,
                          let value = attribute(button, kAXWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID(),
                          CFEqual(value, window), attribute(button, kAXEnabledAttribute) as? Bool == true else { throw InstalledSmokeError.protection }
                    return button
                }
                func tabsContainBoth() async throws -> Bool {
                    let today = try await find("Today tabs", in: app, window: window)
                    let values = descendantLabels(today, ownedPID: app.processIdentifier)
                    return [sourceTitle, idleTitle].allSatisfy { title in values.contains { $0 == title || $0.hasSuffix(", " + title) } }
                }
                func selectTab(_ title: String) async throws {
                    try await focusOwnedWindow(window, app: app)
                    let rows = try nodes(app, window: window).filter { element in
                        var pid: pid_t = 0
                        return AXUIElementGetPid(element, &pid) == .success && pid == app.processIdentifier && text(element, kAXRoleAttribute) == kAXButtonRole && labels(element).contains { $0 == title || $0.hasSuffix(", " + title) }
                    }
                    guard rows.count == 1 else { throw InstalledSmokeError.missing("one exact native audio tab " + title) }
                    try press(rows[0], "Select owned retained audio tab")
                }
                func frame(_ element: AXUIElement) -> CGRect? {
                    guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
                          let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
                    var point = CGPoint.zero, size = CGSize.zero
                    guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point), AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return nil }
                    return CGRect(origin: point, size: size)
                }
                try await navigate(base.appendingPathComponent("source").appendingPathComponent(sourceClient).absoluteString, in: app, window: window, newTab: !isPrivate)
                let input = try await find("Owned audio draft", in: app, window: window, role: kAXTextFieldRole)
                let initial = try await waitState(sourceClient, "fresh sustained source") { $0.reports.last.map { $0.readyState >= 2 && $0.duration.map { $0 >= 59 && $0 <= 61 } == true } == true }
                let document = initial.documents.first!
                try audioCheck(initial.documents.count == 1 && initial.reports.last!.paused && initial.reports.last!.currentTime == 0 && initial.reports.last!.playedRangeCount == 0, "fresh 60-second source is decoded and has never played") // 1
                if isPrivate {
                    let values = try nodes(app, window: window).flatMap(labels)
                    try audioCheck(!values.contains("Owned normal audio source") && !values.contains("Owned normal idle audio") && initial.initialCookie == nil, "private window excludes normal tabs and the normal owned cookie")
                }
                guard AXUIElementSetAttributeValue(input, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { throw InstalledSmokeError.missing("owned audio draft focus") }
                try await typeName(draft, in: app)
                let edited = try await waitState(sourceClient, "native Unicode draft report") { $0.reports.last?.draft == draft }
                try audioCheck(text(input, kAXValueAttribute) == draft && edited.reports.last?.draft == draft, "native keyboard edits the real source draft") // 2
                let startAnchor = edited.reports.last!.serverSequence
                try press(try await find("Start owned audio", in: app, window: window, role: kAXButtonRole), "Start actual owned audio")
                let started = try await advance(sourceClient, after: startAnchor, document: document)
                let firstPlaying = started.reports.last!
                try audioCheck(firstPlaying.startFulfilled && firstPlaying.lastStartTrusted == true && firstPlaying.startClicks == 1 && !firstPlaying.muted && firstPlaying.volume == 0.001, "trusted own-page Start decodes and advances actual unmuted audio") // 3
                try await captureAudio("source-playing")
                try await navigate(base.appendingPathComponent("idle").appendingPathComponent(idleClient).absoluteString, in: app, window: window, newTab: true)
                _ = try await find(idleTitle, in: app, window: window)
                try audioCheck(try await tabsContainBoth(), "source and idle remain registered as two native tabs in this exact window") // 4
                let idle = try await waitState(idleClient, "loaded idle audio") { $0.reports.last.map { $0.readyState >= 2 } == true }
                let idleDocument = idle.documents.first!
                try audioCheck(idle.documents.count == 1 && idle.reports.allSatisfy { $0.paused && $0.currentTime == 0 && $0.playedRangeCount == 0 && $0.playCount == 0 && $0.startClicks == 0 }, "loaded idle audio has never played") // 5
                let backgroundAnchor = (try await state(sourceClient)).reports.last!.serverSequence
                let background = try await advance(sourceClient, after: backgroundAnchor, document: document)
                try audioCheck(background.reports.last?.draft == draft && background.documents == [document], "original background source clock advances while idle is foreground") // 6
                let show = try await nativeButton("Show Audio Tab")
                let showFrame = frame(show)
                let nearbyTitles = try nodes(app, window: window).filter { element in
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier,
                          text(element, kAXRoleAttribute) == kAXStaticTextRole, let rect = frame(element), let showFrame else { return false }
                    return rect.midY < showFrame.minY && showFrame.minY - rect.midY < 40 && abs(rect.minX - showFrame.minX) < 64
                }.flatMap(labels)
                try audioCheck(nearbyTitles.contains(sourceTitle) && !nearbyTitles.contains(idleTitle), "Mini Player title belongs to the true source rather than the never-played idle page") // 7
                try press(try await nativeButton("Audio Tabs"), "Open actual waveform audio menu")
                _ = try await find("Show Tab " + sourceTitle, in: app, window: window, role: kAXButtonRole)
                let menuLabels = try nodes(app, window: window).flatMap(labels)
                try audioCheck(menuLabels.contains("Pause " + sourceTitle) && !menuLabels.contains("Show Tab " + idleTitle) && !menuLabels.contains("Pause " + idleTitle), "waveform Audio Tabs menu exposes the true source and excludes idle") // 8
                try await captureAudio("waveform-source")
                try await key(53, app: app); try await focusOwnedWindow(window, app: app)
                let pauseAnchor = (try await state(sourceClient)).reports.last!.serverSequence
                try press(try await nativeButton("Pause Audio"), "Pause actual background source")
                let paused = try await freeze(sourceClient, after: pauseAnchor, document: document)
                _ = try await nativeButton("Play Audio")
                try audioCheck(paused.reports.last!.paused, "native Mini Player Pause freezes fresh samples of the original decoded clock") // 9
                try await captureAudio("paused")
                let resumeAnchor = paused.reports.last!.serverSequence
                try press(try await nativeButton("Play Audio"), "Resume actual background source")
                let resumed = try await advance(sourceClient, after: resumeAnchor, document: document)
                _ = try await nativeButton("Pause Audio")
                try audioCheck(resumed.reports.last?.draft == draft, "native Mini Player Play advances the retained original document") // 10
                try press(try await nativeButton("Pause Audio"), "Pause before Show Audio Tab")
                let showPaused = try await freeze(sourceClient, after: resumed.reports.last!.serverSequence, document: document)
                try audioCheck(showPaused.reports.last!.paused, "second Pause establishes an actual stopped clock before Show Tab") // 11
                try press(try await nativeButton("Show Audio Tab"), "Return to actual paused source")
                let retainedInput = try await find("Owned audio draft", in: app, window: window, role: kAXTextFieldRole)
                let shown = try await waitState(sourceClient, "retained source after Show") { $0.reports.last.map { $0.serverSequence > showPaused.reports.last!.serverSequence && $0.paused && $0.draft == draft } == true }
                try audioCheck(shown.documents == [document] && text(retainedInput, kAXValueAttribute) == draft, "Show Tab returns the same paused document and its unsaved native-input draft") // 12
                try await captureAudio("shown-paused-source")
                try press(try await find("Start owned audio", in: app, window: window, role: kAXButtonRole), "Resume through original page Start after Show")
                let ownResumed = try await advance(sourceClient, after: shown.reports.last!.serverSequence, document: document)
                try audioCheck(ownResumed.reports.last!.startClicks == 2 && ownResumed.reports.last!.startFulfilled && ownResumed.reports.last!.lastStartTrusted == true, "Show Tab releases native holds and the original own-page Start advances audio") // 13
                try await selectTab(idleTitle)
                _ = try await find(idleTitle, in: app, window: window)
                try audioCheck(try await tabsContainBoth(), "returning to idle retains both existing tabs") // 14
                _ = try await nativeButton("Pause Audio")
                let closeAnchor = (try await state(sourceClient)).reports.last!.serverSequence
                try press(try await nativeButton("Close Audio Player"), "Close actual Mini Player")
                let stopped = try await freeze(sourceClient, after: closeAnchor, document: document)
                var controlsGone = false
                for _ in 0..<100 {
                    controlsGone = !(try nodes(app, window: window)).contains { labels($0).contains("Close Audio Player") || labels($0).contains("Show Audio Tab") }
                    if controlsGone { break }; await pause()
                }
                try audioCheck(controlsGone && stopped.reports.last!.paused, "Close stops original media and dismisses the actual card") // 15
                let retainedIdle = try await waitState(idleClient, "fresh retained idle after Close") { $0.reports.last.map { $0.serverSequence > closeAnchor } == true }
                try audioCheck(try await tabsContainBoth() && stopped.documents == [document] && retainedIdle.documents == [idleDocument] && retainedIdle.reports.allSatisfy { $0.paused && $0.currentTime == 0 && $0.playCount == 0 }, "Close keeps both original tabs and never starts the idle audio") // 16
                try await captureAudio("closed-player-idle-retained")
                try await selectTab(sourceTitle)
                let stoppedInput = try await find("Owned audio draft", in: app, window: window, role: kAXTextFieldRole)
                let ownStart = try await find("Start owned audio", in: app, window: window, role: kAXButtonRole)
                try audioCheck(text(stoppedInput, kAXValueAttribute) == draft && attribute(ownStart, kAXEnabledAttribute) as? Bool == true, "retained stopped source remains accessible with its original form and own Start button") // 17
                receipts.append(["scope": scope, "pid": app.processIdentifier, "windowTitle": windowTitle, "sourceClient": sourceClient,
                    "idleClient": idleClient, "documentUUID": document, "idleDocumentUUID": idleDocument, "sourceTitle": sourceTitle,
                    "lastSourceServerSequence": stopped.reports.last!.serverSequence, "idleNeverPlayed": true])
                if !isPrivate { normalClient = sourceClient; normalDocument = document; normalWindow = window }
                else {
                    let normalAnchor = (try await state(normalClient)).reports.last!.serverSequence
                    guard let value = attribute(window, kAXCloseButtonAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw InstalledSmokeError.missing("private audio close button") }
                    try press(unsafeBitCast(value, to: AXUIElement.self), "Close owned private audio window")
                    guard let normalWindow else { throw InstalledSmokeError.protection }
                    try await focusOwnedWindow(normalWindow, app: app)
                    let normal = try await waitState(normalClient, "normal cookie retained after private close") { $0.reports.last.map { $0.serverSequence > normalAnchor && $0.paused && $0.ownCookie == normalClient } == true }
                    let values = try nodes(app, window: normalWindow).flatMap(labels)
                    let windows = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? []
                    try audioCheck(windows.count == 1 && !values.contains(sourceTitle) && !values.contains(idleTitle) && normal.documents == [normalDocument], "private window closes without moving its tabs or owned cookie into the retained normal source")
                }
            }
            scope = "cleanup"
            let closed = await close(app)
            try audioCheck(closed && app.isTerminated, "final audio phase closes the actual owned installed process")
            guard audioChecks == expectedChecks else { throw InstalledSmokeError.environment("incomplete installed audio assertion set") }
            try result(true)
        } catch {
            try? result(false, error: String(describing: error))
            throw error
        }
    }

    @MainActor static func main() {
        setbuf(stdout, nil); NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); try await runInstalledLiveCaptures(); try await runInstalledAudio(); await cleanup(); exit(0) }
            catch {
                print("FAIL: ordinary installed Alcove smoke", error)
                for app in owned where !app.isTerminated { try? await capture(app, "installed-failure") }
                await cleanup(); exit(1)
            }
        }
        NSApplication.shared.run()
    }
}
