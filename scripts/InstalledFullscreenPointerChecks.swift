import AppKit
import ApplicationServices
import CryptoKit
import ScreenCaptureKit

private typealias UI = InstalledAlcoveFreshBrowserChecks
private enum PointerProbeError: Error { case failed(String) }

@main @MainActor struct InstalledFullscreenPointerChecks {
    static var checks = 0
    static var phase = "browser-setup"
    static var qualifiedFullscreenSetup = false
    static var escapeReturnObserved = false
    static var returnFailureKind = ""
    static var failureDomain = ""
    static var returnSamples: [[String: Any]] = []
    static var observations: [String: Any] = [:]
    static var events: [[String: Any]] = []
    static var mouseDown = false
    static var lastPointer = CGPoint.zero
    static var output: URL!
    static var stateURL: URL!
    static var variant = "plain-space"
    static var escapeRoute = "pid"
    static var nativePresenterReady = false
    static var presenterSamples: [[String: Any]] = []
    static var preEntryReady = false
    static var preEntrySamples: [[String: Any]] = []
    struct NativeFrames {
        let ax: CGRect
        let cg: CGRect
        let screen: CGRect
    }
    struct NativePresenter {
        let focusedWindow: AXUIElement
        let id: CGWindowID
        let frames: NativeFrames
        let width: Int
        let height: Int
    }
    struct EntryReady {
        let frames: NativeFrames
        let page: [String: Any]
    }

    static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw PointerProbeError.failed(message) }
    }
    static func check(_ value: Bool, _ message: String) throws {
        try require(value, message)
        checks += 1; print("INPUT PASS:", message)
    }
    static func record(_ value: CGRect) -> [Double] {
        [value.origin.x, value.origin.y, value.width, value.height].map(Double.init)
    }
    static func record(_ value: NativeFrames) -> [String: [Double]] {
        ["ax": record(value.ax), "cg": record(value.cg), "screen": record(value.screen)]
    }
    static func same(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1) -> Bool {
        abs(a.minX-b.minX) <= tolerance && abs(a.minY-b.minY) <= tolerance &&
        abs(a.width-b.width) <= tolerance && abs(a.height-b.height) <= tolerance
    }
    static func frame(_ window: AXUIElement, _ app: NSRunningApplication) throws -> CGRect {
        var pid: pid_t = 0
        try require(AXUIElementGetPid(window, &pid) == .success && pid == app.processIdentifier, "Window must belong to the installed app")
        guard let p = UI.attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = UI.attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else {
            throw PointerProbeError.failed("Missing native window geometry")
        }
        var point = CGPoint.zero, size = CGSize.zero
        try require(AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point) &&
                    AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size), "Native geometry must decode")
        return CGRect(origin: point, size: size)
    }
    static func cgFrame(_ id: CGWindowID, _ app: NSRunningApplication) -> CGRect? {
        // IncludingWindow must be combined with an above/below list option.
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .optionIncludingWindow]
        var query: [String: Any] = ["flags": options.rawValue, "relativeWindowID": id,
            "ownedPID": app.processIdentifier, "uptime": ProcessInfo.processInfo.systemUptime]
        defer { observations["lastCGWindowQuery"] = query }
        guard let raw = CGWindowListCopyWindowInfo(options, id) else {
            query["failure"] = "no-window-list"; return nil
        }
        guard let rows = raw as? [[String: Any]] else {
            query["failure"] = "window-list-bridge"; return nil
        }
        query["returnedRowCount"] = rows.count
        guard let row = rows.first(where: {
                  ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id &&
                  ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier
              }) else { query["failure"] = "owned-window-not-found"; return nil }
        query["matchedWindowID"] = id; query["matchedOwnerPID"] = app.processIdentifier
        guard let bounds = row[kCGWindowBounds as String] as? [String: Any] else {
            query["failure"] = "missing-owned-bounds"; return nil
        }
        query["ownedBounds"] = bounds.mapValues { String(describing: $0).prefix(128).description }
        guard let value = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
            query["failure"] = "owned-bounds-decode"; return nil
        }
        query["frame"] = record(value); query["failure"] = ""
        return value
    }
    static func eventually(_ name: String, failure: String = "condition-timeout", _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try require(!UI.owned.contains(where: { !$0.isTerminated && $0.bundleURL == nil }), "Owned application identity disappeared")
            await UI.pause(50)
        }
        failureDomain = failure
        throw PointerProbeError.failed("Timed out: " + name)
    }
    static func postMouse(_ type: CGEventType, _ point: CGPoint) throws {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            throw PointerProbeError.failed("Could not construct native pointer event")
        }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        lastPointer = point
        if type == .leftMouseDown { mouseDown = true }
        if type != .leftMouseUp { try saveMouseState() }
        event.post(tap: .cghidEventTap)
        if type == .leftMouseUp { mouseDown = false; try saveMouseState() }
        events.append(["event": Int(type.rawValue), "x": point.x, "y": point.y, "uptime": ProcessInfo.processInfo.systemUptime])
    }
    static func saveMouseState() throws {
        try JSONSerialization.data(withJSONObject: ["down": mouseDown, "x": lastPointer.x, "y": lastPointer.y])
            .write(to: output.appendingPathComponent("mouse-state.json"), options: .atomic)
    }
    static func releasePersistedPointer() throws {
        guard let root = ProcessInfo.processInfo.environment["ALCOVE_INSTALLED_EVIDENCE"] else { return }
        let file = URL(fileURLWithPath: root).appendingPathComponent("pointer/mouse-state.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              value["down"] as? Bool == true else { return }
        guard let x = value["x"] as? Double, let y = value["y"] as? Double, x.isFinite, y.isFinite,
              CGDisplayBounds(CGMainDisplayID()).contains(CGPoint(x: x, y: y)),
              let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left) else {
            throw PointerProbeError.failed("Invalid owned pointer release state")
        }
        try require(AXIsProcessTrusted(), "Owned pointer release requires existing Accessibility access")
        event.post(tap: .cghidEventTap)
        try JSONSerialization.data(withJSONObject: ["down": false, "x": x, "y": y])
            .write(to: file, options: .atomic)
    }
    static func screenFrame(_ id: CGWindowID, _ app: NSRunningApplication) async throws -> CGRect {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let matches = content.windows.filter { $0.windowID == id && $0.owningApplication?.processID == app.processIdentifier }
        try require(matches.count == 1, "The exact owned window must have one current compositor frame")
        return matches[0].frame
    }
    static func drag(_ window: AXUIElement, id: CGWindowID, app: NSRunningApplication, horizontal: Bool, target: CGFloat) async throws -> NativeFrames {
        try await UI.focusOwnedWindow(window, app: app)
        let axBefore = try frame(window, app), cgBeforeRead = cgFrame(id, app)
        let screenBefore = try await screenFrame(id, app)
        let axAfterQuery = try frame(window, app), cgAfterQuery = cgFrame(id, app)
        observations[horizontal ? "horizontalResizePreflight" : "verticalResizePreflight"] = [
            "axBeforeQuery": record(axBefore), "axAfterQuery": record(axAfterQuery),
            "cgBeforeQuery": cgBeforeRead.map(record) ?? [], "cgAfterQuery": cgAfterQuery.map(record) ?? [],
            "screen": record(screenBefore), "query": observations["lastCGWindowQuery"] ?? [:],
            "uptime": ProcessInfo.processInfo.systemUptime]
        guard let before = cgBeforeRead, let cgAfterQuery, same(before, cgAfterQuery),
              same(before, screenBefore), same(axBefore, axAfterQuery) else {
            throw PointerProbeError.failed("Each owned geometry observation must remain stable before pointer input")
        }
        let start = horizontal ? CGPoint(x: before.maxX-1, y: before.midY) : CGPoint(x: before.midX, y: before.maxY-1)
        let end = horizontal ? CGPoint(x: before.minX+target-1, y: start.y) : CGPoint(x: start.x, y: before.minY+target-1)
        let display = CGDisplayBounds(CGMainDisplayID())
        try require(display.contains(start) && display.contains(end), "Both native pointer endpoints must be on the test display")
        try postMouse(.mouseMoved, start); await UI.pause(80)
        try postMouse(.leftMouseDown, start)
        var during: [CGRect] = [], samples: [[String: Any]] = []
        for step in 1...12 {
            let fraction = CGFloat(step)/12
            let point = CGPoint(x: start.x+(end.x-start.x)*fraction, y: start.y+(end.y-start.y)*fraction)
            try postMouse(.leftMouseDragged, point); await UI.pause(24)
            let value = cgFrame(id, app)
            samples.append(["attempt": step, "frame": value.map(record) ?? [], "query": observations["lastCGWindowQuery"] ?? [:]])
            observations[horizontal ? "horizontalSamplingAttempts" : "verticalSamplingAttempts"] = samples
            if let value { during.append(value) }
        }
        try postMouse(.leftMouseUp, end)
        let expected = CGRect(origin: before.origin, size: horizontal ? CGSize(width: target, height: before.height) : CGSize(width: before.width, height: target))
        let expectedAX = CGRect(origin: axBefore.origin, size: CGSize(
            width: axBefore.width + expected.width - before.width,
            height: axBefore.height + expected.height - before.height))
        let expectedScreen = CGRect(origin: screenBefore.origin, size: CGSize(
            width: screenBefore.width + expected.width - before.width,
            height: screenBefore.height + expected.height - before.height))
        var after = before, afterAX = axBefore, afterScreen = screenBefore
        try await eventually("native pointer resize endpoint") {
            let axStart = try? frame(window, app), cgStart = cgFrame(id, app)
            let screen = try? await screenFrame(id, app)
            let axEnd = try? frame(window, app), cgEnd = cgFrame(id, app)
            observations[horizontal ? "horizontalEndpointSample" : "verticalEndpointSample"] = [
                "axBeforeScreen": axStart.map(record) ?? [], "axAfterScreen": axEnd.map(record) ?? [],
                "cgBeforeScreen": cgStart.map(record) ?? [], "cgAfterScreen": cgEnd.map(record) ?? [],
                "screen": screen.map(record) ?? [], "uptime": ProcessInfo.processInfo.systemUptime]
            guard let axStart, let cgStart, let screen, let axEnd, let cgEnd else { return false }
            let accepted = [axStart, axEnd].allSatisfy { same($0, expectedAX, tolerance: 2) } &&
                [cgStart, cgEnd].allSatisfy { same($0, expected, tolerance: 2) } &&
                same(screen, expectedScreen, tolerance: 2) && same(axStart, axEnd) && same(cgStart, cgEnd)
            if accepted { afterAX = axEnd; after = cgEnd; afterScreen = screen }
            return accepted
        }
        let movedDuringDrag = during.contains { value in
            let size = horizontal ? value.width : value.height
            let initial = horizontal ? before.width : before.height
            return size > target+2 && size < initial-2
        }
        observations[horizontal ? "horizontalResize" : "verticalResize"] = ["before": record(before), "after": record(after),
            "axBefore": record(axBefore), "axAfter": record(afterAX), "axTarget": record(expectedAX),
            "screenAfter": record(afterScreen), "screenTarget": record(expectedScreen), "target": record(expected), "whileMouseDown": during.map(record), "samplingAttempts": samples]
        try require(movedDuringDrag, "The actual window must change size while the global pointer is dragging")
        try await UI.focusOwnedWindow(window, app: app)
        return NativeFrames(ax: afterAX, cg: after, screen: afterScreen)
    }
    static func state(freshSample: Bool = false) async throws -> [String: Any] {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var components = URLComponents(url: stateURL, resolvingAgainstBaseURL: false)!
        if freshSample { components.queryItems = [URLQueryItem(name: "sample", value: token)] }
        let requestedAt = ProcessInfo.processInfo.systemUptime
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        try require((response as? HTTPURLResponse)?.statusCode == 200 && data.count <= 2*1024*1024, "Owned fixture must answer with bounded state")
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PointerProbeError.failed("Invalid owned fixture state")
        }
        if freshSample {
            let fresh = value["freshSample"] as? [String: Any] ?? [:]
            try require(fresh["sampleToken"] as? String == token && fresh["reason"] as? String == "sample",
                        "The current page must acknowledge this exact single-use readiness sample")
            observations["latestFreshSampleRequest"] = ["token": token, "requestedAtUptime": requestedAt,
                "acknowledgedAtUptime": ProcessInfo.processInfo.systemUptime]
        }
        return value
    }
    static func latest() async throws -> [String: Any] { try await state()["latest"] as? [String: Any] ?? [:] }
    static func focusedWindow(_ app: NSRunningApplication) -> AXUIElement? {
        guard let value = UI.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeBitCast(value, to: AXUIElement.self)
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid == app.processIdentifier,
              UI.text(window, kAXRoleAttribute) == kAXWindowRole else { return nil }
        return window
    }
    static func frontmostPID() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1 }
    static func entryPageEligible(_ value: [String: Any], document: String, draft: String) -> Bool {
        let detail = value["diagnostic"] as? [String: Any] ?? [:], display = CGDisplayBounds(CGMainDisplayID())
        return value["document"] as? String == document && value["draft"] as? String == draft &&
            value["dirty"] as? Bool == true && value["fullscreen"] as? Bool == false && value["focused"] as? String == "enter" &&
            (value["width"] as? Int ?? 0) > 0 && (value["height"] as? Int ?? 0) > 0 &&
            detail["documentHasFocus"] as? Bool == true && detail["visibility"] as? String == "visible" &&
            detail["readyState"] as? String == "complete" && detail["fullscreenEnabled"] as? Bool == true &&
            detail["targetConnected"] as? Bool == true && detail["targetOwnDocument"] as? Bool == true &&
            detail["targetNode"] as? String == "MAIN" && detail["requestType"] as? String == "function" &&
            detail["viewportScale"] as? Double == 1 &&
            (detail["screenWidth"] as? Double) == Double(display.width) &&
            (detail["screenHeight"] as? Double) == Double(display.height)
    }
    static func entrySample(_ window: AXUIElement, id: CGWindowID, app: NSRunningApplication,
                            expected: NativeFrames, document: String, draft: String) async throws -> EntryReady? {
        var sample: [String: Any] = ["uptime": ProcessInfo.processInfo.systemUptime, "ready": false,
            "frontmostBefore": frontmostPID(), "activeBefore": app.isActive]
        defer {
            if preEntrySamples.count < 128 { preEntrySamples.append(sample) }
            observations["latestPreEntrySample"] = sample
        }
        let focusStart = focusedWindow(app), axStart = try? frame(window, app), cgStart = cgFrame(id, app)
        guard app.isActive, frontmostPID() == app.processIdentifier, let focusStart, CFEqual(focusStart, window),
              let axStart, let cgStart else { sample["reason"] = "original-owned-window-not-ready"; return nil }
        sample["axBefore"] = record(axStart); sample["cgBefore"] = record(cgStart)
        let screen = try await screenFrame(id, app)
        let snapshot = try await state(freshSample: true), fresh = snapshot["freshSample"] as? [String: Any] ?? [:]
        let latest = snapshot["latest"] as? [String: Any] ?? [:]
        let focusEnd = focusedWindow(app), axEnd = try? frame(window, app), cgEnd = cgFrame(id, app)
        sample["axAfter"] = axEnd.map(record) ?? []; sample["cgAfter"] = cgEnd.map(record) ?? []
        sample["screen"] = record(screen); sample["state"] = fresh
        sample["freshSampleRequest"] = observations["latestFreshSampleRequest"] ?? [:]
        sample["frontmostAfter"] = frontmostPID(); sample["activeAfter"] = app.isActive
        guard app.isActive, frontmostPID() == app.processIdentifier, let focusEnd, CFEqual(focusEnd, window),
              let axEnd, let cgEnd, same(axStart, expected.ax), same(axEnd, expected.ax),
              same(cgStart, expected.cg), same(cgEnd, expected.cg), same(screen, expected.screen),
              same(cgStart, screen), same(cgEnd, screen), snapshot["documents"] as? [String] == [document],
              entryPageEligible(fresh, document: document, draft: draft), entryPageEligible(latest, document: document, draft: draft),
              (latest["sequence"] as? Int ?? -1) >= (fresh["sequence"] as? Int ?? 0),
              latest["width"] as? Int == fresh["width"] as? Int, latest["height"] as? Int == fresh["height"] as? Int else {
            sample["reason"] = "original-page-or-native-frame-is-transitioning"; return nil
        }
        sample["ready"] = true; sample["reason"] = "fresh-page-and-original-native-window-ready"
        return EntryReady(frames: NativeFrames(ax: axEnd, cg: cgEnd, screen: screen), page: fresh)
    }
    static func waitForEntry(_ window: AXUIElement, id: CGWindowID, app: NSRunningApplication,
                             expected: NativeFrames, document: String, draft: String) async throws -> EntryReady {
        var baseline: EntryReady?, accepted: EntryReady?, stableSince: ContinuousClock.Instant?
        try await eventually("fresh page and original native window become ready", failure: "preentry-not-ready") {
            guard let current = try await entrySample(window, id: id, app: app, expected: expected, document: document, draft: draft) else {
                baseline = nil; stableSince = nil; return false
            }
            if let baseline, same(baseline.frames.ax, current.frames.ax), same(baseline.frames.cg, current.frames.cg),
               same(baseline.frames.screen, current.frames.screen),
               baseline.page["width"] as? Int == current.page["width"] as? Int,
               baseline.page["height"] as? Int == current.page["height"] as? Int {
                if stableSince.map({ $0.duration(to: .now) >= .milliseconds(250) }) == true { accepted = current; return true }
            } else { baseline = current; stableSince = .now }
            return false
        }
        guard let accepted else { throw PointerProbeError.failed("Entry readiness has no accepted sample") }
        return accepted
    }
    static func postEntry(_ ready: EntryReady, window: AXUIElement, id: CGWindowID, app: NSRunningApplication) throws {
        let code: CGKeyCode = variant == "plain-return" ? 36 : 49
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw PointerProbeError.failed("Could not construct native fullscreen entry pair")
        }
        down.flags = []; up.flags = []
        let focus = focusedWindow(app), ax = try? frame(window, app), cg = cgFrame(id, app), foreground = frontmostPID()
        guard app.isActive, foreground == app.processIdentifier, let focus, CFEqual(focus, window),
              let ax, let cg, same(ax, ready.frames.ax), same(cg, ready.frames.cg), same(cg, ready.frames.screen) else {
            failureDomain = "preentry-ownership-changed"
            throw PointerProbeError.failed("Original native entry ownership changed after readiness")
        }
        let guardedAt = ProcessInfo.processInfo.systemUptime
        down.postToPid(app.processIdentifier); up.postToPid(app.processIdentifier)
        preEntryReady = true
        observations["entryDispatch"] = ["route": "pid", "keyCode": code, "ownedWindowID": id,
            "foregroundGuarded": true, "frontmostPID": foreground, "ownedPID": app.processIdentifier,
            "ax": record(ax), "cg": record(cg), "guardedAtUptime": guardedAt,
            "pairPostedAtUptime": ProcessInfo.processInfo.systemUptime]
    }
    static func presenter(_ original: AXUIElement, originalID: CGWindowID, app: NSRunningApplication,
                          document: String, draft: String) async throws -> NativePresenter? {
        var sample: [String: Any] = ["uptime": ProcessInfo.processInfo.systemUptime, "ready": false,
            "frontmostBefore": frontmostPID(), "activeBefore": app.isActive]
        defer {
            if presenterSamples.count < 256 { presenterSamples.append(sample) }
            observations["latestPresenterSample"] = sample
        }
        guard app.isActive, frontmostPID() == app.processIdentifier,
              let focusBefore = focusedWindow(app), !CFEqual(focusBefore, original),
              let axBefore = try? frame(focusBefore, app), axBefore.width > 0, axBefore.height > 0 else {
            sample["reason"] = "owned-new-focused-window-not-ready"; return nil
        }
        sample["focusedAXBefore"] = record(axBefore)
        sample["focusedTitle"] = String(UI.text(focusBefore, kAXTitleAttribute).prefix(128))
        sample["originalAXDuringFullscreen"] = (try? frame(original, app)).map(record) ?? []
        // Read only the naturally focused owned tree. This does not raise,
        // focus or otherwise repair the presentation being measured.
        let nodes = try UI.nodes(app, window: focusBefore)
        let fields = nodes.filter { UI.text($0, kAXRoleAttribute) == kAXTextFieldRole &&
            UI.labels($0).contains("Owned fullscreen draft") && UI.text($0, kAXValueAttribute) == draft }
        let buttons = nodes.filter { UI.text($0, kAXRoleAttribute) == kAXButtonRole && UI.labels($0).contains("Enter owned fullscreen") }
        let heading = nodes.contains { UI.labels($0).contains("Owned fullscreen window") }
        sample["ownedDraftCount"] = fields.count; sample["ownedButtonCount"] = buttons.count; sample["ownedHeading"] = heading
        guard fields.count == 1, buttons.count == 1, heading else {
            sample["reason"] = "focused-tree-does-not-identify-owned-page"; return nil
        }
        let display = CGDisplayBounds(CGMainDisplayID())
        // CG inventory is sampled before the asynchronous compositor query.
        let cgCandidates = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let priorCG = cgCandidates.filter {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier &&
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value != originalID
        }
        var cgBefore: [CGWindowID: CGRect] = [:]
        for row in priorCG {
            if let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               let raw = row[kCGWindowBounds as String] as? [String: Any],
               let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) { cgBefore[id] = bounds }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let owned = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.windowID != originalID }
        sample["ownedScreenWindows"] = owned.map { ["id": $0.windowID, "frame": record($0.frame)] as [String: Any] }
        let candidates = owned.filter { same($0.frame, display) }
        guard candidates.count == 1, let screen = candidates.first, let cgStart = cgBefore[screen.windowID],
              let serverStart = cgFrame(screen.windowID, app) else {
            sample["reason"] = "native-presenter-is-missing-or-ambiguous"; return nil
        }
        let snapshot = try await state(freshSample: true), value = snapshot["freshSample"] as? [String: Any] ?? [:]
        let latest = snapshot["latest"] as? [String: Any] ?? [:], latestDetail = latest["diagnostic"] as? [String: Any] ?? [:]
        let detail = value["diagnostic"] as? [String: Any] ?? [:]
        let resolved = (snapshot["history"] as? [[String: Any]] ?? []).contains {
            $0["document"] as? String == document && $0["reason"] as? String == "entered"
        }
        let focusAfter = focusedWindow(app), axAfter = focusAfter.flatMap { try? frame($0, app) }
        let serverAfter = cgFrame(screen.windowID, app)
        sample["nativePresenterID"] = screen.windowID; sample["screen"] = record(screen.frame)
        sample["cgBeforeScreen"] = record(cgStart); sample["cgBeforeState"] = record(serverStart)
        sample["cgAfterState"] = serverAfter.map(record) ?? []; sample["focusedAXAfter"] = axAfter.map(record) ?? []
        sample["frontmostAfter"] = frontmostPID(); sample["activeAfter"] = app.isActive
        sample["state"] = value; sample["requestPromiseResolved"] = resolved
        sample["freshSampleRequest"] = observations["latestFreshSampleRequest"] ?? [:]
        guard let focusAfter, CFEqual(focusBefore, focusAfter), let axAfter, same(axBefore, axAfter),
              app.isActive, frontmostPID() == app.processIdentifier, let serverAfter,
              same(cgStart, screen.frame), same(serverStart, screen.frame), same(serverAfter, screen.frame),
              snapshot["documents"] as? [String] == [document], value["document"] as? String == document,
              value["draft"] as? String == draft, value["dirty"] as? Bool == true, value["fullscreen"] as? Bool == true,
              detail["documentHasFocus"] as? Bool == true, detail["visibility"] as? String == "visible", resolved,
              (latest["sequence"] as? Int ?? -1) >= (value["sequence"] as? Int ?? 0),
              latest["document"] as? String == document, latest["draft"] as? String == draft,
              latest["dirty"] as? Bool == true, latest["fullscreen"] as? Bool == true,
              latestDetail["documentHasFocus"] as? Bool == true, latestDetail["visibility"] as? String == "visible",
              let width = value["width"] as? Int, let height = value["height"] as? Int,
              latest["width"] as? Int == width, latest["height"] as? Int == height,
              CGFloat(width) == screen.frame.width, CGFloat(height) == screen.frame.height,
              let screenWidth = detail["screenWidth"] as? Int, let screenHeight = detail["screenHeight"] as? Int,
              CGFloat(screenWidth) == display.width, CGFloat(screenHeight) == display.height,
              detail["viewportScale"] as? Double == 1 else {
            sample["reason"] = "presenter-or-calibrated-document-is-transitioning"; return nil
        }
        sample["ready"] = true; sample["reason"] = "observed-native-and-document-readiness"
        return NativePresenter(focusedWindow: focusAfter, id: screen.windowID,
            frames: NativeFrames(ax: axAfter, cg: serverAfter, screen: screen.frame), width: width, height: height)
    }
    static func same(_ a: NativePresenter, _ b: NativePresenter) -> Bool {
        a.id == b.id && CFEqual(a.focusedWindow, b.focusedWindow) && same(a.frames.ax, b.frames.ax) &&
        same(a.frames.cg, b.frames.cg) && same(a.frames.screen, b.frames.screen) && a.width == b.width && a.height == b.height
    }
    static func waitForPresenter(_ original: AXUIElement, originalID: CGWindowID, app: NSRunningApplication,
                                 document: String, draft: String) async throws -> NativePresenter {
        var baseline: NativePresenter?, accepted: NativePresenter?, stableSince: ContinuousClock.Instant?
        try await eventually("owned native presenter and document settle together", failure: "native-presenter-not-ready") {
            guard let current = try await presenter(original, originalID: originalID, app: app, document: document, draft: draft) else {
                baseline = nil; stableSince = nil; return false
            }
            if let prior = baseline, same(prior, current) {
                if stableSince.map({ $0.duration(to: .now) >= .milliseconds(250) }) == true { accepted = current; return true }
            } else { baseline = current; stableSince = .now }
            return false
        }
        guard let accepted else { throw PointerProbeError.failed("Native presenter readiness has no accepted sample") }
        return accepted
    }
    static func postEscape(_ ready: NativePresenter, app: NSRunningApplication) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) else {
            throw PointerProbeError.failed("Could not construct native Escape pair")
        }
        down.flags = []; up.flags = []
        let focused = focusedWindow(app), ax = focused.flatMap { try? frame($0, app) }, cg = cgFrame(ready.id, app)
        let foreground = frontmostPID()
        guard app.isActive, foreground == app.processIdentifier, let focused, CFEqual(focused, ready.focusedWindow),
              let ax, same(ax, ready.frames.ax), let cg, same(cg, ready.frames.cg), same(cg, ready.frames.screen) else {
            failureDomain = "escape-foreground-or-presenter-changed"
            throw PointerProbeError.failed("Native Escape ownership changed after readiness")
        }
        // Both events already exist. No await, focus mutation or capture may
        // occur between this final guard and the paired native dispatch.
        let guardedAt = ProcessInfo.processInfo.systemUptime
        if escapeRoute == "pid" { down.postToPid(app.processIdentifier); up.postToPid(app.processIdentifier) }
        else { down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap) }
        nativePresenterReady = true; qualifiedFullscreenSetup = true
        observations["escapeDispatch"] = ["route": escapeRoute, "nativePresenterID": ready.id,
            "foregroundGuarded": true, "frontmostPID": foreground, "ownedPID": app.processIdentifier,
            "focusedIdentityUnchanged": true, "ax": record(ax), "cg": record(cg), "screen": record(ready.frames.screen),
            "guardedAtUptime": guardedAt, "pairPostedAtUptime": ProcessInfo.processInfo.systemUptime,
            "outwardReadinessOnly": true]
    }
    @discardableResult static func capture(_ id: CGWindowID?, _ app: NSRunningApplication, _ name: String, title: String? = nil, expectedFrame: CGRect? = nil) async throws -> CGWindowID {
        try require(CGPreflightScreenCaptureAccess(), "Owned capture requires preexisting access")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let matches = content.windows.filter { window in
            window.owningApplication?.processID == app.processIdentifier &&
            (id.map { window.windowID == $0 } ?? (title != nil && window.title == title))
        }
        guard matches.count == 1, let window = matches.first else {
            throw PointerProbeError.failed("Original owned window is not available for capture")
        }
        let observedAt = ProcessInfo.processInfo.systemUptime
        observations["capturePreflight-" + name] = ["ownedWindowID": window.windowID, "ownedPID": app.processIdentifier,
            "actualFrame": record(window.frame), "expectedFrame": expectedFrame.map(record) ?? [], "uptime": observedAt]
        if let expectedFrame { try require(same(window.frame, expectedFrame), "The captured owned window must retain its own pre-entry compositor frame") }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width.rounded(.up)); configuration.height = Int(window.frame.height.rounded(.up)); configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw PointerProbeError.failed("Original owned window did not produce a PNG")
        }
        try png.write(to: output.appendingPathComponent(name+".png"), options: .atomic)
        let record: [String: Any] = ["case": name, "ownedProcessID": app.processIdentifier, "ownedWindowID": window.windowID,
            "width": image.width, "height": image.height, "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined(),
            "screenFrame": record(window.frame), "frameObservedAtUptime": observedAt,
            "captureCompletedAtUptime": ProcessInfo.processInfo.systemUptime,
            "method": "SCScreenshotManager.exactOwnedWindow", "preexistingCaptureAccess": true]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name+".json"), options: .atomic)
        return window.windowID
    }
    static func returnMatches(_ window: AXUIElement, id: CGWindowID, app: NSRunningApplication,
                              before: NativeFrames, document: String, draft: String, viewport: [String: Any]) async throws -> Bool {
        let axBefore = try? frame(window, app), cgBefore = cgFrame(id, app)
        let screen = try? await screenFrame(id, app)
        let snapshot = try await state(), value = snapshot["latest"] as? [String: Any] ?? [:]
        let axAfter = try? frame(window, app), cgAfter = cgFrame(id, app)
        let application = AXUIElementCreateApplication(app.processIdentifier)
        let focused = UI.attribute(application, kAXFocusedWindowAttribute)
        let focusMatch = app.isActive && focused.map { CFGetTypeID($0) == AXUIElementGetTypeID() &&
            CFEqual(unsafeBitCast($0, to: AXUIElement.self), window) } == true
        let available = [axBefore, cgBefore, axAfter, cgAfter, screen].allSatisfy { $0 != nil }
        let axFrameMatch = [axBefore, axAfter].allSatisfy { $0.map { same($0, before.ax) } == true }
        let cgFrameMatch = [cgBefore, cgAfter].allSatisfy { $0.map { same($0, before.cg) } == true }
        let captureSCFrameMatch = screen.map { same($0, before.screen) } == true
        let frameMatch = axFrameMatch && cgFrameMatch && captureSCFrameMatch
        let documentMatch = snapshot["documents"] as? [String] == [document] && value["document"] as? String == document &&
            value["draft"] as? String == draft && value["dirty"] as? Bool == true && value["fullscreen"] as? Bool == false
        let viewportMatch = value["width"] as? Int == viewport["width"] as? Int && value["height"] as? Int == viewport["height"] as? Int
        observations["returnSample"] = ["axBefore": axBefore.map(record) ?? [], "cgBefore": cgBefore.map(record) ?? [],
            "axAfter": axAfter.map(record) ?? [], "cgAfter": cgAfter.map(record) ?? [], "state": snapshot,
            "screen": screen.map(record) ?? [], "axFrameMatch": axFrameMatch, "cgFrameMatch": cgFrameMatch, "captureSCFrameMatch": captureSCFrameMatch,
            "framesAvailable": available, "frameMatch": frameMatch, "focusMatch": focusMatch, "documentMatch": documentMatch, "viewportMatch": viewportMatch]
        if returnSamples.count < 512 {
            returnSamples.append(["uptime": ProcessInfo.processInfo.systemUptime, "ax": axAfter.map(record) ?? [],
                "cg": cgAfter.map(record) ?? [], "framesAvailable": available, "frameMatch": frameMatch, "focusMatch": focusMatch,
                "screen": screen.map(record) ?? [], "axFrameMatch": axFrameMatch, "cgFrameMatch": cgFrameMatch, "captureSCFrameMatch": captureSCFrameMatch,
                "documentMatch": documentMatch, "viewportMatch": viewportMatch])
        }
        returnFailureKind = !available ? "observation" : (!frameMatch ? "window-frame" : (!focusMatch ? "focus" : (!documentMatch ? "document" : (!viewportMatch ? "viewport" : ""))))
        return frameMatch && focusMatch && documentMatch && viewportMatch
    }
    static func runProbe() async throws {
        phase = "native-resize-setup"
        let env = ProcessInfo.processInfo.environment
        variant = env["ALCOVE_FULLSCREEN_VARIANT"] ?? "plain-space"
        escapeRoute = env["ALCOVE_FULLSCREEN_ESCAPE_ROUTE"] ?? "pid"
        try require(["plain-space", "plain-return", "media-space"].contains(variant), "Require a known isolated fullscreen entry control")
        try require(["pid", "hid"].contains(escapeRoute), "Require a known native Escape route")
        guard let appPath = env["ALCOVE_INSTALLED_APP"], let readyPath = env["ALCOVE_WINDOW_READY"], let root = env["ALCOVE_INSTALLED_EVIDENCE"] else {
            throw PointerProbeError.failed("Missing staged app and owned fixture paths")
        }
        output = URL(fileURLWithPath: root).appendingPathComponent("pointer", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        UI.evidence = output
        let ready = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: readyPath))) as? [String: String]
        guard let page = ready?["url"].flatMap(URL.init(string:)), let status = ready?["state"].flatMap(URL.init(string:)),
              page.scheme == "http", page.host == "127.0.0.1", status.scheme == "http", status.host == page.host,
              page.port != nil, status.port == page.port else { throw PointerProbeError.failed("Fixture must be same-origin loopback") }
        stateURL = status
        try require(ready?["variant"] == variant, "Owned fixture and native entry control must match")
        try require(NSRunningApplication.runningApplications(withBundleIdentifier: "dev.openbrowser.mac").isEmpty, "Previous owned setup app must be closed")
        let app = try await UI.launch(URL(fileURLWithPath: appPath, isDirectory: true))
        observations["appPID"] = app.processIdentifier
        try JSONSerialization.data(withJSONObject: ["pid": app.processIdentifier, "executable": appPath+"/Contents/MacOS/Alcove"])
            .write(to: output.appendingPathComponent("owned-app.json"), options: .atomic)
        try check(app.bundleURL?.standardizedFileURL == URL(fileURLWithPath: appPath).standardizedFileURL, "Probe launches the unchanged ordinary installed application") //1
        let file = try await UI.fileMenu(in: app); try UI.press(file, "File for native pointer probe")
        try UI.press(try await UI.menuItem("New Private Window", below: file, app: app), "New native pointer private window")
        let window = try await UI.actualBrowserWindow(app, isPrivate: true)
        _ = try await UI.find("PRIVATE WINDOW · History is not saved. Downloads stay on disk.", in: app, window: window)
        try await UI.focusOwnedWindow(window, app: app)
        try check(UI.text(window, kAXTitleAttribute) == "Alcove — Private", "The actual owned private window holds native input focus") //2
        var initial = try frame(window, app)
        observations["initialFrame"] = record(initial)
        if !CGDisplayBounds(CGMainDisplayID()).contains(initial) {
            let menu = try await UI.find("Window", in: app, menus: true, role: kAXMenuBarItemRole)
            try UI.press(menu, "Native Window menu")
            try UI.press(try await UI.menuItem("Zoom", below: menu, app: app), "Native Zoom setup")
            await UI.pause(400); try await UI.focusOwnedWindow(window, app: app)
            initial = try frame(window, app); observations["nativeZoomUsed"] = true
        }
        try require(CGDisplayBounds(CGMainDisplayID()).contains(initial), "Native borders must be reachable after native Zoom setup")
        let id = try await capture(nil, app, "pointer-before-input", title: "Alcove — Private")
        observations["windowID"] = id
        guard let initialOuter = cgFrame(id, app) else { throw PointerProbeError.failed("Initial owned outer frame must be available") }
        let width = max(850, min(930, floor(initialOuter.width-80)))
        let height = max(570, min(620, floor(initialOuter.height-48)))
        try require(initialOuter.width-width >= 40 && initialOuter.height-height >= 30, "Initial window must permit two distinct native resize gestures")
        _ = try await drag(window, id: id, app: app, horizontal: true, target: width)
        try check(true, "A global border drag resizes the actual private window horizontally") //3
        let nativeResizedFrame = try await drag(window, id: id, app: app, horizontal: false, target: height)
        try check(true, "A global border drag resizes the actual private window vertically") //4
        try await UI.navigate(page.absoluteString, in: app, window: window)
        try await eventually("actual owned document") { !(try await latest()).isEmpty }
        let loaded = try await latest()
        guard let document = loaded["document"] as? String else { throw PointerProbeError.failed("Missing original document identity") }
        try check(loaded["draft"] as? String == "Initial" && loaded["dirty"] as? Bool == false, "The actual private browser loads the independently identified HTTP document") //5
        if variant == "media-space" {
            try require(ready?["videoSHA256"] == "c2f0f7007861ab196d31d6d9d62a01e4bd4a4158b2d6cd696105c09e9d8d61e6", "Media control requires the original pinned video")
            try await eventually("authenticated video sibling has decoded media") {
                let value = try await latest(), detail = value["diagnostic"] as? [String: Any] ?? [:]
                observations["mediaReadiness"] = value
                return value["document"] as? String == document && detail["mediaPresent"] as? Bool == true &&
                    (detail["mediaReadyState"] as? Int ?? 0) >= 2 &&
                    (detail["mediaWidth"] as? Int ?? 0) > 0 && (detail["mediaHeight"] as? Int ?? 0) > 0
            }
        }
        let field = try await UI.find("Owned fullscreen draft", in: app, window: window, role: kAXTextFieldRole)
        try require(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, "Owned input must accept native focus")
        let draft = "Native fullscreen draft — 🌿"
        try await UI.typeName(draft, in: app)
        try await eventually("genuinely dirty keyboard draft") {
            let value = try await latest(); return value["document"] as? String == document && value["draft"] as? String == draft && value["dirty"] as? Bool == true
        }
        try check(true, "Native keyboard events create a genuinely dirty retained document") //6
        observations["beforeFocusFrame"] = record(try frame(window, app)); observations["beforeFocusState"] = try await latest()
        try await capture(id, app, "pointer-before-fullscreen")
        let button = try await UI.find("Enter owned fullscreen", in: app, window: window, role: kAXButtonRole)
        try require(AXUIElementSetAttributeValue(button, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success, "Owned fullscreen button must accept native focus")
        try await eventually("actual document button focus") { try await latest()["focused"] as? String == "enter" }
        try check(true, "The real document button owns focus before native Space input") //7
        phase = "entry-readiness"
        let readyEntry = try await waitForEntry(window, id: id, app: app, expected: nativeResizedFrame, document: document, draft: draft)
        let before = readyEntry.frames, beforeState = readyEntry.page
        observations["beforeFullscreenFrame"] = record(before); observations["beforeFullscreenState"] = beforeState
        observations["beforeFullscreenBracket"] = observations["latestPreEntrySample"]
        phase = "fullscreen-entry"
        try postEntry(readyEntry, window: window, id: id, app: app)
        await UI.pause(250) // Preserve the legacy post-key delivery yield, after both events.
        try await eventually("trusted native fullscreen activation") {
            let value = try await latest(), detail = value["diagnostic"] as? [String: Any] ?? [:]
            observations["fullscreenEntryAttempt"] = value
            return value["trusted"] as? Bool == true && value["activation"] as? Bool == true &&
                detail["lastKeyTrusted"] as? Bool == true &&
                detail["lastKey"] as? String == (variant == "plain-return" ? "Enter" : " ")
        }
        try check(true, "The fullscreen request receives trusted native keyboard activation") //8
        try await eventually("actual document fullscreen") { try await latest()["fullscreen"] as? Bool == true }
        let entered = try await latest()
        try check(entered["document"] as? String == document && entered["draft"] as? String == draft && entered["dirty"] as? Bool == true, "Actual element fullscreen retains the original document and unsaved draft") //9
        observations["enteredState"] = entered
        phase = "native-presenter-readiness"
        let readyPresenter = try await waitForPresenter(window, originalID: id, app: app, document: document, draft: draft)
        phase = "escape-input"
        try postEscape(readyPresenter, app: app)
        try await eventually("native Escape leaves fullscreen") { try await latest()["fullscreen"] as? Bool == false }
        let returned = try await latest()
        escapeReturnObserved = true; observations["escapedState"] = returned
        let documentReturned = returned["document"] as? String == document && returned["draft"] as? String == draft && returned["dirty"] as? Bool == true
        if !documentReturned { failureDomain = "escape-document-contract" }
        try check(documentReturned, "Native Escape returns the same dirty document from fullscreen") //10
        phase = "return-stability"
        var stableSince: ContinuousClock.Instant?
        try await eventually("original window and document viewport settle together", failure: "return-stability-timeout") {
            if try await returnMatches(window, id: id, app: app, before: before, document: document, draft: draft, viewport: beforeState) {
                if stableSince == nil { stableSince = .now }
                return stableSince.map { $0.duration(to: .now) >= .milliseconds(250) } ?? false
            }
            stableSince = nil; return false
        }
        if !(try await returnMatches(window, id: id, app: app, before: before, document: document, draft: draft, viewport: beforeState)) {
            failureDomain = "return-state-changed-before-capture"
            throw PointerProbeError.failed("Original window and document changed before return capture")
        }
        try check(true, "The original window returns at its pre-entry frame after native pointer resizing") //11
        try check(true, "The original document viewport returns without a replacement page load") //12
        observations["returnedState"] = try await state()
        phase = "return-capture"
        try await capture(id, app, "pointer-returned", expectedFrame: before.screen)
        if !(try await returnMatches(window, id: id, app: app, before: before, document: document, draft: draft, viewport: beforeState)) {
            failureDomain = "return-state-changed-during-capture"
            throw PointerProbeError.failed("Original window and document changed during return capture")
        }
        phase = "cleanup"
        let closed = await UI.close(app)
        try check(closed && app.isTerminated, "The owned installed app exits after the native pointer and fullscreen probe") //13
        phase = "complete"
    }
    static func persist(_ good: Bool, _ error: String = "") {
        guard let output else { return }
        let record: [String: Any] = ["checks": checks, "expectedChecks": 13, "complete": good,
            "phase": phase, "qualifiedFullscreenSetup": qualifiedFullscreenSetup, "escapeReturnObserved": escapeReturnObserved,
            "variant": variant, "fullscreenTarget": "MAIN", "entryKey": variant == "plain-return" ? "Return" : "Space",
            "escapeRoute": escapeRoute, "nativePresenterReady": nativePresenterReady, "presenterSamples": presenterSamples,
            "preEntryReady": preEntryReady, "preEntrySamples": preEntrySamples,
            "entryControlScope": "Separate fresh-process control. Media/Return success does not qualify the original plain-page Space case.",
            "returnFailureKind": returnFailureKind, "failureDomain": failureDomain.isEmpty ? (good ? "" : "transport-or-helper-error") : failureDomain,
            "returnSamples": returnSamples, "stableReturnMilliseconds": 250, "error": error,
            "observations": observations, "pointerEvents": events,
            "ownedAppsTerminated": UI.owned.allSatisfy(\.isTerminated), "controllerSetsWindowSize": false,
            "scope": "Unmodified installed app; external global pointer resize; native Escape after bounded public presenter readiness. Separate PID/HID controls on hosted Mac only, not internal WK state, physical hardware, fullscreen pixels, all-frame motion or release qualification."]
        try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("pointer-result.json"), options: .atomic)
    }
    static func main() {
        setbuf(stdout, nil); NSApplication.shared.setActivationPolicy(.prohibited)
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { print("FAIL: Hosted-only installed pointer probe"); exit(2) }
        if CommandLine.arguments.contains("--release-owned-pointer") {
            do { try releasePersistedPointer(); exit(0) }
            catch { print("INPUT FAIL: owned pointer release", error); exit(1) }
        }
        Task { @MainActor in
            do {
                try await UI.run()
                try await runProbe()
                try require(checks == 13 && UI.checks == 33, "Complete independent setup and pointer assertion sets are required")
                await UI.cleanup(); persist(true)
                print("Installed native pointer fullscreen checks: 13 checked, 0 failed"); exit(0)
            } catch {
                print("INPUT FAIL:", error)
                if mouseDown { try? postMouse(.leftMouseUp, lastPointer) }
                await UI.cleanup(); persist(false, String(describing: error)); exit(1)
            }
        }
        NSApplication.shared.run()
    }
}
