import AppKit
import CryptoKit
import ScreenCaptureKit
import WebKit

private enum Failure: Error {
    case document, capture, ownership, event
}

private struct Viewport: Codable, Equatable {
    let name: String
    let left: Int
    let top: Int

    static let cases = [
        Self(name: "expanded", left: 0, top: 32),
        Self(name: "middle", left: 130, top: 16),
        Self(name: "pinned", left: 260, top: 0)
    ]
    static let width = 1000
    static let height = 650
    static let margin = 8
    static let union = Self(name: "union", left: 0, top: 0)

    var x: Int { Self.margin + left }
    var y: Int { Self.margin + top }
    var width: Int { Self.width - 2 * Self.margin - left }
    var height: Int { Self.height - 2 * Self.margin - top }
    var frame: NSRect { NSRect(x: x, y: Self.margin, width: width, height: height) }
}

private let captureScope = "currentProcess"
private let dirtyDraft = "Actual unsaved draft"

private final class OwnedWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class Cover: NSView {
    private(set) var mouseDownCount = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 30/255, green: 32/255, blue: 46/255, alpha: 1).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) { mouseDownCount += 1 }
    override func mouseUp(with event: NSEvent) {}
}

private struct ViewportState: Codable, Equatable {
    let innerWidth: Double
    let innerHeight: Double
    let clientWidth: Double
    let clientHeight: Double
    let visualWidth: Double
    let visualHeight: Double
    let scale: Double
    let narrow: Bool
    let right: Double
    let ruler: Double
    let bottom: Double
    let buttonX: Double
    let buttonY: Double
    let inputX: Double
    let inputY: Double
    let scrollWidth: Double
    let scrollHeight: Double
    let scrollX: Double
    let scrollY: Double
    let documentScrollTop: Double

    var atFixtureScrollOrigin: Bool {
        scrollX == 0 && scrollY == 0 && documentScrollTop == 0 &&
            buttonX == 24 && buttonY == 84 && inputX == 24 && inputY == 129
    }

    func calibrated(for viewport: Viewport) -> Bool {
        scale == 1 && narrow == (viewport.width <= 800) &&
        abs(innerWidth - Double(viewport.width)) <= 1 && abs(innerHeight - Double(viewport.height)) <= 1 &&
        abs(clientWidth - right - 12) <= 0.5 && abs(clientWidth - ruler - 160) <= 0.5 &&
        abs(clientHeight - bottom - 12) <= 0.5 &&
        (0...30).contains(innerWidth - clientWidth) && (0...30).contains(innerHeight - clientHeight)
    }
}

private struct InputState: Codable {
    let presses: Int
    let trustedPresses: Int
    let typed: String
    let focus: String
    let scrollY: Double
    let token: String
    let draft: String
}

private struct InputChecks: Codable {
    let webHit: Bool
    let routedButton: Bool
    let routedKeyboard: Bool
    let routedScrollbar: Bool
    let coverIntercepted: Bool
    let finalState: InputState

    var passed: Bool {
        webHit && routedButton && routedKeyboard && routedScrollbar && coverIntercepted
    }
}

private struct Pixels: Codable {
    let left: Int
    let right: Int
    let bottomCoverage: Int
    let coverVisible: Bool
    let rightMarker: Int
    let ruler: Int
    let bottom: Int
    let trackStart: Int
    let trackEnd: Int
    let thumbStart: Int
    let thumbEnd: Int
    let patternStart: Int
    let patternEnd: Int
    let patternBoundary: Int

    init(image: NSBitmapImageRep, at viewport: Viewport, pattern: Bool) {
        // Inspect the archived PNG's decoded samples directly, in its bitmap format.
        // The calibration colors are literal encoded RGB values.
        let alphaFirst = image.hasAlpha && image.bitmapFormat.contains(.alphaFirst)
        let firstColorSample = alphaFirst ? 1 : 0
        let alphaSample = alphaFirst ? 0 : 3
        var samples = [Int](repeating: 0, count: image.samplesPerPixel)
        func matches(_ x: Int, _ y: Int, _ rgb: (Int, Int, Int)) -> Bool {
            image.getPixel(&samples, atX: x, y: y)
            return (!image.hasAlpha || samples[alphaSample] == 255) &&
                abs(samples[firstColorSample] - rgb.0) <= 14 &&
                abs(samples[firstColorSample + 1] - rgb.1) <= 14 &&
                abs(samples[firstColorSample + 2] - rgb.2) <= 14
        }

        let centerY = viewport.y + viewport.height / 2
        let centerX = viewport.x + viewport.width / 2
        let row = 0..<image.pixelsWide
        let column = 0..<image.pixelsHigh
        let green = row.filter { matches($0, centerY, (24, 205, 120)) }
        left = green.first ?? -1
        right = green.last ?? -1
        bottomCoverage = column.last(where: { matches(centerX, $0, (24, 205, 120)) }) ?? -1
        let coverColor: (Int, Int, Int) = (30, 32, 46)
        coverVisible = (viewport.left == 0 || matches(viewport.x - 12, centerY, coverColor)) &&
            (viewport.top == 0 || matches(centerX, viewport.y - 12, coverColor))
        rightMarker = row.last(where: { matches($0, centerY, (234, 46, 172)) }) ?? -1
        ruler = row.last(where: { matches($0, centerY, (36, 91, 255)) }) ?? -1
        bottom = column.last(where: { matches(centerX, $0, (255, 153, 0)) }) ?? -1

        let track = row.filter { matches($0, centerY, (209, 206, 191)) }
        let thumb = row.filter { matches($0, viewport.y + 24, (56, 80, 103)) }
        trackStart = track.first ?? -1
        trackEnd = track.last ?? -1
        thumbStart = thumb.first ?? -1
        thumbEnd = thumb.last ?? -1

        let patternY = viewport.y + 192
        let firstColor: (Int, Int, Int) = viewport.width <= 800 ? (187, 154, 198) : (220, 194, 72)
        let secondColor: (Int, Int, Int) = (103, 163, 200)
        let leading = pattern ? row.filter { matches($0, patternY, firstColor) } : []
        let trailing = pattern ? row.filter { matches($0, patternY, secondColor) } : []
        patternStart = leading.first ?? -1
        patternEnd = trailing.last ?? -1
        patternBoundary = leading.last ?? -1
    }

    func aligned(at viewport: Viewport, state: ViewportState, pattern: Bool) -> Bool {
        func close(_ actual: Int, _ expected: Double) -> Bool {
            actual >= 0 && abs(Double(actual) - expected) <= 2
        }
        let documentRight = Double(viewport.x) + state.clientWidth - 1
        let documentBottom = Double(viewport.y) + state.clientHeight - 1
        return coverVisible && close(left, Double(viewport.x)) && close(right, documentRight) &&
            close(bottomCoverage, documentBottom) &&
            close(rightMarker, documentRight - 12) && close(ruler, documentRight - 160) &&
            close(bottom, documentBottom - 12) &&
            close(trackStart, documentRight + 1) && close(trackEnd, Double(Viewport.width - Viewport.margin - 1)) &&
            thumbStart >= trackStart && thumbEnd <= trackEnd && thumbEnd > thumbStart &&
            (!pattern || (close(patternStart, Double(viewport.x)) && close(patternEnd, documentRight) &&
                close(patternBoundary, Double(viewport.x) + state.clientWidth * 0.4 - 1)))
    }

    func agrees(with other: Pixels, pattern: Bool) -> Bool {
        let actual = [left, right, bottomCoverage, rightMarker, ruler, bottom, trackStart, trackEnd, thumbStart, thumbEnd] +
            (pattern ? [patternStart, patternEnd, patternBoundary] : [])
        let expected = [other.left, other.right, other.bottomCoverage, other.rightMarker, other.ruler, other.bottom, other.trackStart,
                        other.trackEnd, other.thumbStart, other.thumbEnd] +
            (pattern ? [other.patternStart, other.patternEnd, other.patternBoundary] : [])
        return zip(actual, expected).allSatisfy { $0 >= 0 && $1 >= 0 && abs($0 - $1) <= 2 }
    }
}

private struct Observation: Codable {
    let name: String
    let mode: String
    let pattern: Bool
    let viewport: Viewport
    let nativeRect: String
    let boundsShape: Bool
    let nativeInsets: [Double]
    let state: ViewportState
    let scrollReset: ScrollReset
    let stateStable: Bool
    let geometryCalibrated: Bool
    let pixels: Pixels
    let pixelsAligned: Bool
    let input: InputChecks
    let sameDocument: Bool
    let captureMilliseconds: Double
    let screenshot: String
    let screenshotSHA256: String

    var passed: Bool {
        boundsShape && stateStable && geometryCalibrated && pixelsAligned && input.passed && sameDocument
    }
}

private struct Pair: Codable {
    let name: String
    let controlPassed: Bool
    let candidatePassed: Bool
    let layoutEquivalent: Bool
    let pixelsEquivalent: Bool

    var passed: Bool { controlPassed && candidatePassed && layoutEquivalent && pixelsEquivalent }
}

private struct Reset: Codable {
    let name: String
    let nativeFrameUnchanged: Bool
    let insetsCleared: Bool
    let geometryCalibrated: Bool
    let pixelsAligned: Bool
    let sameDocument: Bool
    let state: ViewportState
    let scrollReset: ScrollReset
    let pixels: Pixels
    let screenshot: String
    let screenshotSHA256: String

    var passed: Bool {
        nativeFrameUnchanged && insetsCleared && geometryCalibrated && pixelsAligned && sameDocument
    }
}

private struct ScrollReset: Codable {
    struct Sample: Codable {
        let observedAt: Double
        let scrollX: Double
        let scrollY: Double
        let documentScrollTop: Double
        let buttonY: Double
        let inputY: Double
        let layoutCalibrated: Bool
    }

    let startedAt: Double
    let requestedX: Int
    let requestedY: Int
    var requestTimes: [Double] = []
    var firstRequestCompletedAt: Double?
    var samples: [Sample] = []
    var ready = false
}

@MainActor private final class Probe {
    private let window = OwnedWindow(contentRect: NSRect(x: 0, y: 0, width: Viewport.width, height: Viewport.height),
                                      styleMask: .borderless, backing: .buffered, defer: false)
    private let root = NSView()
    private let top = Cover()
    private let left = Cover()
    private let web: WKWebView
    private let output: URL
    private let permissionBefore = CGPreflightScreenCaptureAccess()
    private let pid = ProcessInfo.processInfo.processIdentifier
    private var eventNumber = 0
#if ALCOVE_INSET_HELD_STEPS
    private let heldMode = HeldMode(rawValue: ProcessInfo.processInfo.environment["ALCOVE_INSETS_HELD_MODE"] ?? "")
    private let heldHost = NSView()
    private let heldLeft = NSView()
    private let heldTop = NSView()
    private let heldPulse = NSView()
#endif

    init(output: URL) {
        self.output = output
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
#if ALCOVE_INSET_HELD_STEPS
        web = HeldWebView(frame: .zero, configuration: configuration)
#else
        web = WKWebView(frame: .zero, configuration: configuration)
#endif
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.backgroundColor = .black
        window.contentView = root
#if ALCOVE_INSET_HELD_STEPS
        configureHeldWindow()
#else
        root.addSubview(web)
        root.addSubview(left)
        root.addSubview(top)
        apply(Viewport.cases[0], mode: "frame")
#endif
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func apply(_ viewport: Viewport, mode: String) {
        let fixed = mode == "inset"
        let nextFrame = fixed ? Viewport.union.frame : viewport.frame
        if web.frame != nextFrame { web.frame = nextFrame }
        web.obscuredContentInsets = NSEdgeInsets(top: fixed ? Double(viewport.top) : 0,
                                                left: fixed ? Double(viewport.left) : 0, bottom: 0, right: 0)
        placeCovers(at: viewport)
    }

    private func placeCovers(at viewport: Viewport) {
        left.frame = NSRect(x: Viewport.margin, y: Viewport.margin,
                            width: viewport.left, height: Viewport.height - 2 * Viewport.margin)
        top.frame = NSRect(x: viewport.x, y: Viewport.height - Viewport.margin - viewport.top,
                           width: viewport.width, height: viewport.top)
    }

    private func read<T: Decodable>(_ program: String, as type: T.Type) async throws -> T {
        guard let value = try await web.evaluateJavaScript(program) as? String else { throw Failure.document }
        return try JSONDecoder().decode(type, from: Data(value.utf8))
    }

    private func viewportState() async throws -> ViewportState {
        try await read("""
        JSON.stringify({
            innerWidth,innerHeight,clientWidth:document.documentElement.clientWidth,
            clientHeight:document.documentElement.clientHeight,visualWidth:visualViewport.width,
            visualHeight:visualViewport.height,scale:visualViewport.scale,narrow:matchMedia('(max-width: 800px)').matches,
            right:document.querySelector('#right').getBoundingClientRect().right,
            ruler:document.querySelector('#ruler').getBoundingClientRect().right,
            bottom:document.querySelector('#bottom').getBoundingClientRect().bottom,
            buttonX:document.querySelector('#target').getBoundingClientRect().x,
            buttonY:document.querySelector('#target').getBoundingClientRect().y,
            inputX:document.querySelector('#typing').getBoundingClientRect().x,
            inputY:document.querySelector('#typing').getBoundingClientRect().y,
            scrollWidth:document.documentElement.scrollWidth,scrollHeight:document.documentElement.scrollHeight,
            scrollX,scrollY,documentScrollTop:document.scrollingElement.scrollTop
        })
        """, as: ViewportState.self)
    }

    private func inputState() async throws -> InputState {
        try await read("""
        JSON.stringify({presses, trustedPresses, typed:document.querySelector('#typing').value,
            focus:document.activeElement.id, scrollY, token, draft:document.querySelector('#draft').value})
        """, as: InputState.self)
    }

    private func resetScroll(for viewport: Viewport) async throws -> (state: ViewportState, receipt: ScrollReset) {
        let clock = ContinuousClock()
        let start = clock.now
        var earliestCapture: ContinuousClock.Instant?
        let deadline = start.advanced(by: .milliseconds(1200))
        var receipt = ScrollReset(startedAt: ProcessInfo.processInfo.systemUptime, requestedX: 0, requestedY: 0)
        var startedStable: ContinuousClock.Instant?
        var previous: ViewportState?
        var nextRequest = clock.now
        while true {
            let state = try await viewportState()
            let now = clock.now
            let calibrated = state.calibrated(for: viewport)
            receipt.samples.append(.init(observedAt: ProcessInfo.processInfo.systemUptime,
                                         scrollX: state.scrollX, scrollY: state.scrollY,
                                         documentScrollTop: state.documentScrollTop, buttonY: state.buttonY,
                                         inputY: state.inputY, layoutCalibrated: calibrated))
            if receipt.requestTimes.isEmpty || (!state.atFixtureScrollOrigin && now >= nextRequest && now < deadline) {
                receipt.requestTimes.append(ProcessInfo.processInfo.systemUptime)
                _ = try await web.evaluateJavaScript("scrollTo({left:0,top:0,behavior:'instant'});true")
                if earliestCapture == nil {
                    receipt.firstRequestCompletedAt = ProcessInfo.processInfo.systemUptime
                    earliestCapture = clock.now.advanced(by: .milliseconds(400))
                }
                nextRequest = clock.now.advanced(by: .milliseconds(200))
            } else if calibrated && state.atFixtureScrollOrigin {
                if previous != state { startedStable = now }
                if let startedStable, let earliestCapture, now >= earliestCapture, startedStable.duration(to: now) >= .milliseconds(80) {
                    receipt.ready = now <= deadline
                    return (state, receipt)
                }
            } else {
                startedStable = nil
            }
            if now >= deadline { return (state, receipt) }
            previous = calibrated && state.atFixtureScrollOrigin && startedStable != nil ? state : nil
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func waitForInput(_ predicate: (InputState) -> Bool) async throws -> InputState {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(650))
        while ContinuousClock.now < deadline {
            let state = try await inputState()
            if predicate(state) { return state }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try await inputState()
    }

    private func ownWindow() async throws -> SCWindow {
        let content = try await SCShareableContent.currentProcess
        let windows = content.windows.filter {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid
        }
        guard windows.count == 1, let owned = windows.first,
              owned.frame.size == window.frame.size else { throw Failure.ownership }
        return owned
    }

    private func snapshot() async throws -> (image: CGImage, milliseconds: Double) {
        guard window.isVisible, window.isKeyWindow, web.window === window, web.superview === root,
              !web.configuration.websiteDataStore.isPersistent,
              CGPreflightScreenCaptureAccess() == permissionBefore else { throw Failure.ownership }
        let nativeFrame = window.frame, webFrame = web.frame, webBounds = web.bounds
        let windowID = window.windowNumber, scale = window.backingScaleFactor
        let start = ProcessInfo.processInfo.systemUptime
        let owned = try await ownWindow()
        let configuration = SCStreamConfiguration()
        configuration.width = Viewport.width
        configuration.height = Viewport.height
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: owned)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard image.width == Viewport.width, image.height == Viewport.height, window.isKeyWindow,
              window.frame == nativeFrame, window.windowNumber == windowID, window.backingScaleFactor == scale,
              web.frame == webFrame, web.bounds == webBounds, web.window === window, web.superview === root,
              CGPreflightScreenCaptureAccess() == permissionBefore else { throw Failure.ownership }
        return (image, (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    private func windowPoint(x: Int, y: Int) -> NSPoint {
        NSPoint(x: x, y: Viewport.height - y)
    }

    private func hit(_ point: NSPoint) -> NSView? {
        root.hitTest(root.superview?.convert(point, from: nil) ?? point)
    }

    private func click(_ point: NSPoint) throws {
        guard window.isKeyWindow, window.isVisible else { throw Failure.ownership }
        eventNumber += 1
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let timestamp = ProcessInfo.processInfo.systemUptime
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: timestamp,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber,
                                                 clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw Failure.event
            }
            window.sendEvent(event)
        }
    }

    private func typeLetter() throws {
        guard window.isKeyWindow, window.isVisible,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
                                           keyCode: 0) else { throw Failure.event }
        window.sendEvent(event)
    }

    private func checkInput(at viewport: Viewport) async throws -> InputChecks {
        let button = windowPoint(x: viewport.x + 52, y: viewport.y + 100)
        let input = windowPoint(x: viewport.x + 52, y: viewport.y + 145)
        let scroll = windowPoint(x: Viewport.width - Viewport.margin - 6, y: viewport.y + viewport.height * 3 / 4)
        let webHit = [button, input, scroll].allSatisfy { point in
            guard let view = hit(point) else { return false }
            return view === web || view.isDescendant(of: web)
        }
        try click(button)
        let buttonState = try await waitForInput { $0.trustedPresses == 1 }
        try click(input)
        let focused = try await waitForInput { $0.focus == "typing" }
        if focused.focus == "typing" { try typeLetter() }
        let typed = try await waitForInput { $0.typed == "a" }
        try click(scroll)
        let scrolled = try await waitForInput { $0.scrollY > 0 }
        let cover = viewport.left > 0 ? left : top
        let point = viewport.left > 0 ? windowPoint(x: viewport.x - 12, y: viewport.y + 100) :
                                       windowPoint(x: viewport.x + 52, y: viewport.y - 12)
        let covered = hit(point) === cover
        let coverClicks = cover.mouseDownCount
        try click(point)
        let final = try await inputState()
        return InputChecks(webHit: webHit, routedButton: buttonState.presses == 1 && buttonState.trustedPresses == 1,
                           routedKeyboard: focused.focus == "typing" && typed.typed == "a",
                           routedScrollbar: scrolled.scrollY > 0,
                           coverIntercepted: covered && cover.mouseDownCount == coverClicks + 1 && final.presses == scrolled.presses,
                           finalState: final)
    }

    private func write<T: Encodable>(_ evidence: T, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(evidence).write(to: output.appendingPathComponent(name), options: .atomic)
    }

    private func saveImage(_ image: CGImage, name: String) throws -> (bitmap: NSBitmapImageRep, hash: String) {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.capture }
        try png.write(to: output.appendingPathComponent(name), options: .atomic)
        guard let decoded = NSBitmapImageRep(data: png),
              decoded.bitsPerSample == 8, decoded.samplesPerPixel == (decoded.hasAlpha ? 4 : 3),
              decoded.colorSpace.colorSpaceModel == .rgb,
              decoded.pixelsWide == image.width, decoded.pixelsHigh == image.height else { throw Failure.capture }
        let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        return (decoded, hash)
    }

    private func observe(_ viewport: Viewport, mode: String, pattern: Bool, token: String) async throws -> Observation {
        apply(viewport, mode: mode)
        _ = try await web.evaluateJavaScript("""
        (()=>{document.activeElement.blur();document.body.className="\(pattern ? "pattern" : "")";
        document.querySelector('#typing').value='';presses=0;trustedPresses=0;return true})()
        """)
        let (before, scrollReset) = try await resetScroll(for: viewport)
        let initial = try await inputState()
        let screenshot = try await snapshot()
        let name = "\(pattern ? "pattern" : "flat")-\(viewport.name)-\(mode)"
        let file = name + ".png"
        let (bitmap, hash) = try saveImage(screenshot.image, name: file)
        let after = try await viewportState()
        let pixels = Pixels(image: bitmap, at: viewport, pattern: pattern)
        let native = web.convert(web.bounds, to: nil)
        let expected = mode == "inset" ? Viewport.union.frame : viewport.frame
        let insets = web.obscuredContentInsets
        let correctInsets = insets.left == (mode == "inset" ? Double(viewport.left) : 0) &&
            insets.top == (mode == "inset" ? Double(viewport.top) : 0) && insets.bottom == 0 && insets.right == 0
        let stable = scrollReset.ready && before == after && initial.scrollY == 0
        let input: InputChecks
        if stable {
            input = try await checkInput(at: viewport)
        } else {
            input = InputChecks(webHit: false, routedButton: false, routedKeyboard: false,
                                routedScrollbar: false, coverIntercepted: false, finalState: try await inputState())
        }
        let record = Observation(name: name, mode: mode, pattern: pattern, viewport: viewport,
                                 nativeRect: NSStringFromRect(native), boundsShape: native == expected && correctInsets,
                                 nativeInsets: [insets.top, insets.left, insets.bottom, insets.right],
                                 state: before, scrollReset: scrollReset, stateStable: stable,
                                 geometryCalibrated: before.calibrated(for: viewport), pixels: pixels,
                                 pixelsAligned: pixels.aligned(at: viewport, state: before, pattern: pattern), input: input,
                                 sameDocument: initial.token == token && input.finalState.token == token &&
                                     initial.draft == dirtyDraft && input.finalState.draft == dirtyDraft && web.window === window,
                                 captureMilliseconds: screenshot.milliseconds, screenshot: file,
                                 screenshotSHA256: hash)
        try write(record, name: name + ".json")
        print("OBSERVATION \(name) \(record.passed ? "PASS" : "FAIL")")
        return record
    }

    private func checkZeroReset(pattern: Bool, token: String) async throws -> Reset {
        let viewport = Viewport.union
        let before = web.convert(web.bounds, to: nil)
        apply(viewport, mode: "inset")
        _ = try await web.evaluateJavaScript("document.activeElement.blur();true")
        let (state, scrollReset) = try await resetScroll(for: viewport)
        let snapshot = try await snapshot()
        let name = "\(pattern ? "pattern" : "flat")-zero-reset"
        let file = name + ".png"
        let (bitmap, hash) = try saveImage(snapshot.image, name: file)
        let pixels = Pixels(image: bitmap, at: viewport, pattern: pattern)
        let after = try await viewportState()
        let identity = try await inputState()
        let insets = web.obscuredContentInsets
        let record = Reset(name: name, nativeFrameUnchanged: before == viewport.frame && web.convert(web.bounds, to: nil) == before,
                           insetsCleared: insets.left == 0 && insets.top == 0 && insets.right == 0 && insets.bottom == 0,
                           geometryCalibrated: scrollReset.ready && state == after && state.calibrated(for: viewport) && identity.scrollY == 0,
                           pixelsAligned: pixels.aligned(at: viewport, state: state, pattern: pattern),
                           sameDocument: identity.token == token && identity.draft == dirtyDraft,
                           state: state, scrollReset: scrollReset, pixels: pixels, screenshot: file, screenshotSHA256: hash)
        try write(record, name: name + ".json")
        print("OBSERVATION \(name) \(record.passed ? "PASS" : "FAIL")")
        return record
    }

    func run() async throws -> Int32 {
#if ALCOVE_INSET_HELD_STEPS
        let resourceDirectory = output.deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: resourceDirectory.appendingPathComponent("page.html"), encoding: .utf8)
        let page = source + heldMarkup
        let markerLoadRequested = heldHostTime()
#else
        let page = try String(contentsOf: output.deletingLastPathComponent().appendingPathComponent("page.html"), encoding: .utf8)
#endif
        web.loadHTMLString(page, baseURL: nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if !web.isLoading, (try? await web.evaluateJavaScript("typeof token==='string'")) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await web.evaluateJavaScript("document.querySelector('#draft').value='\(dirtyDraft)';true")
        let token = try await inputState().token
        guard !token.isEmpty, web.pageZoom == 1, web.magnification == 1 else { throw Failure.document }
#if ALCOVE_INSET_HELD_STEPS
        return try await runHeld(token: token, markerLoadRequested: markerLoadRequested)
#else

        var observations: [Observation] = []
        var pairs: [Pair] = []
        var resets: [Reset] = []
        for pattern in [false, true] {
            let modes = pattern ? ["inset", "frame"] : ["frame", "inset"]
            var pairsByViewport: [String: [String: Observation]] = [:]
            for (index, mode) in modes.enumerated() {
                let viewports = index == 0 ? Viewport.cases : Array(Viewport.cases.reversed())
                for viewport in viewports {
                    let observation = try await observe(viewport, mode: mode, pattern: pattern, token: token)
                    pairsByViewport[viewport.name, default: [:]][mode] = observation
                    observations.append(observation)
                }
                if mode == "inset" { resets.append(try await checkZeroReset(pattern: pattern, token: token)) }
            }
            for viewport in Viewport.cases {
                guard let control = pairsByViewport[viewport.name]?["frame"],
                      let candidate = pairsByViewport[viewport.name]?["inset"] else { throw Failure.capture }
                pairs.append(Pair(name: "\(pattern ? "pattern" : "flat")-\(viewport.name)",
                                  controlPassed: control.passed, candidatePassed: candidate.passed,
                                  layoutEquivalent: control.state == candidate.state,
                                  pixelsEquivalent: candidate.pixels.agrees(with: control.pixels, pattern: pattern)))
            }
        }

        struct Report: Encodable {
            let ownedProcessID: Int32
            let ownedWindowID: Int
            let contentScope: String
            let permissionsRequested: Bool
            let screenRecordingStateUnchanged: Bool
            let backingScale: Double
            let windowFrame: String
            let observations: [Observation]
            let pairs: [Pair]
            let resets: [Reset]
            let stableViewportEquivalent: Bool
            let animationQualified = false
        }
        let unchanged = CGPreflightScreenCaptureAccess() == permissionBefore
        let equivalent = unchanged && pairs.allSatisfy(\.passed) && resets.allSatisfy(\.passed)
        let report = Report(ownedProcessID: pid, ownedWindowID: window.windowNumber, contentScope: captureScope,
                            permissionsRequested: false, screenRecordingStateUnchanged: unchanged,
                            backingScale: window.backingScaleFactor, windowFrame: NSStringFromRect(window.frame),
                            observations: observations, pairs: pairs, resets: resets, stableViewportEquivalent: equivalent)
        try write(report, name: "summary.json")
        print("INSETS_STABLE_PREFLIGHT pairs=\(pairs.count) passing=\(pairs.filter(\.passed).count) animationQualified=false")
        return equivalent ? 0 : 1
#endif
    }

    func finish(code: Int32) -> Never {
        window.close()
        exit(code)
    }
}

#if ALCOVE_INSET_HELD_STEPS
private extension Probe {
    static let heldViewports = [
        Viewport(name: "pinned", left: 260, top: 0),
        Viewport(name: "width", left: 130, top: 0),
        Viewport(name: "height", left: 130, top: 16),
        Viewport(name: "height-reverse", left: 130, top: 0),
        Viewport(name: "width-reverse", left: 260, top: 0)
    ]

    struct Pose: Codable, Equatable {
        let webLocal: CGRect
        let webGlobal: CGRect
        let webVisible: CGRect
        let webBounds: CGRect
        let publicViewport: CGRect
        let hostFrame: CGRect
        let hostBounds: CGRect
        let hostGlobal: CGRect
        let hostVisible: CGRect
        let clip: Bool
        let autoresizingMask: UInt
        let insets: [CGFloat]
        let coverRects: [CGRect]
    }

    struct Step: Codable {
        let viewport: Viewport
        let started: Double
        let completed: Double
        let insetWrite: [Double]?
        let pulses: [Double]
        let ended: Double
        let before: Pose
        let after: Pose
        let stable: Pose
    }

    struct PaintedFrame: Codable {
        let file: String
        let sha256: String
        let pts: Double
        let callback: Double
        let pixels: HeldPixels
    }

    struct DOM: Codable {
        struct Row: Codable {
            let started: Double
            let finished: Double
            let inner: [Int]
            let client: [Int]
            let visual: [Double]
            let scroll: [Double]
            let token: String
            let draft: String
        }
        let now: Double
        let dropped: Int
        let rows: [Row]
    }

    func configureHeldWindow() {
        heldHost.clipsToBounds = true
        heldHost.autoresizesSubviews = false
        web.autoresizingMask = []
        root.addSubview(heldHost)
        heldHost.addSubview(web)
        for sibling in [left, top, heldLeft, heldTop, heldPulse] { root.addSubview(sibling) }
        HeldPalette.paint(heldLeft, HeldPalette.nativeLeft)
        HeldPalette.paint(heldTop, HeldPalette.nativeTop)
        heldPulse.frame = CGRect(x: 500, y: Viewport.height - 8, width: 14, height: 7)
        let pinned = Self.heldViewports[0]
        heldHost.frame = heldMode == .coupled ? pinned.frame : Viewport.union.frame
        web.frame = CGRect(origin: heldHost.convert(Viewport.union.frame.origin, from: nil), size: Viewport.union.frame.size)
        _ = applyHeld(pinned)
    }

    func applyHeld(_ viewport: Viewport) -> [Double]? {
        if heldMode == .coupled {
            if heldHost.frame != viewport.frame { heldHost.frame = viewport.frame }
            let origin = heldHost.convert(Viewport.union.frame.origin, from: nil)
            if web.frame.origin != origin { web.setFrameOrigin(origin) }
        }
        let insets = web.obscuredContentInsets
        var write: [Double]?
        if insets.top != CGFloat(viewport.top) || insets.left != CGFloat(viewport.left) {
            // The held positions are integer points and exactly binary32 representable.
            let start = heldHostTime()
            web.obscuredContentInsets = NSEdgeInsets(top: CGFloat(viewport.top), left: CGFloat(viewport.left), bottom: 0, right: 0)
            write = [start, heldHostTime()]
        }
        placeCovers(at: viewport)
        heldLeft.frame = CGRect(x: viewport.x - 4, y: Viewport.height - 342, width: 4, height: 18)
        heldTop.frame = CGRect(x: 910, y: Viewport.height - viewport.y, width: 28, height: 4)
        return write
    }

    func heldPose() -> Pose {
        let insets = web.obscuredContentInsets
        let bounds = web.bounds
        let aperture = CGRect(x: bounds.minX + insets.left, y: bounds.minY + (web.isFlipped ? insets.top : insets.bottom),
                              width: bounds.width - insets.left - insets.right,
                              height: bounds.height - insets.top - insets.bottom)
        return Pose(webLocal: web.frame, webGlobal: web.convert(web.bounds, to: nil),
                    webVisible: web.convert(web.visibleRect, to: nil), webBounds: web.bounds,
                    publicViewport: web.convert(aperture, to: nil),
                    hostFrame: heldHost.frame, hostBounds: heldHost.bounds,
                    hostGlobal: heldHost.convert(heldHost.bounds, to: nil),
                    hostVisible: heldHost.convert(heldHost.visibleRect, to: nil),
                    clip: heldHost.clipsToBounds, autoresizingMask: web.autoresizingMask.rawValue,
                    insets: [insets.top, insets.left, insets.bottom, insets.right],
                    coverRects: [left.frame, top.frame, heldLeft.frame, heldTop.frame])
    }

    func heldOwned(frame: CGRect, screen: NSScreen?, scale: CGFloat, windowID: Int) -> Bool {
        window.contentView === root && window.isVisible && window.isKeyWindow && window.windowNumber == windowID &&
            window.frame == frame && window.screen === screen && window.backingScaleFactor == scale &&
            root.frame.size == frame.size && web.window === window && heldHost.superview === root &&
            web.superview === heldHost && heldHost.subviews.count == 1 &&
            !web.configuration.websiteDataStore.isPersistent && web.pageZoom == 1 && web.magnification == 1 &&
            CGPreflightScreenCaptureAccess() == permissionBefore
    }

    func runHeld(token: String, markerLoadRequested: Double) async throws -> Int32 {
        guard let heldMode, let observedWeb = web as? HeldWebView else { throw Failure.ownership }
        let frame = window.frame, screen = window.screen, scale = window.backingScaleFactor, windowID = window.windowNumber
        guard heldOwned(frame: frame, screen: screen, scale: scale, windowID: windowID) else { throw Failure.ownership }
        let installStart = heldHostTime()
        let installNow = try await read("JSON.stringify(performance.now())", as: Double.self)
        let installEnd = heldHostTime()
        let capture = HeldCapture(width: Viewport.width, height: Viewport.height)
        let configuration = SCStreamConfiguration()
        configuration.width = Viewport.width
        configuration.height = Viewport.height
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let owned = try await ownWindow()
        let filter = SCContentFilter(desktopIndependentWindow: owned)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: capture)
        try stream.addStreamOutput(capture, type: .screen, sampleHandlerQueue: capture.queue)
        try await stream.startCapture()
        var steps: [Step] = []
        var ownershipValid = true
        var nativeError: String?
        do {
            for (index, viewport) in Self.heldViewports.enumerated() {
                guard heldOwned(frame: frame, screen: screen, scale: scale, windowID: windowID) else {
                    ownershipValid = false
                    break
                }
                let before = heldPose()
                let started = heldHostTime()
                let insetWrite = index == 0 ? nil : applyHeld(viewport)
                let completed = heldHostTime(), after = heldPose()
                guard heldOwned(frame: frame, screen: screen, scale: scale, windowID: windowID) else {
                    ownershipValid = false
                    break
                }
                try await Task.sleep(for: .milliseconds(550))
                var pulses: [Double] = []
                for color in HeldPalette.pulses {
                    pulses.append(heldHostTime())
                    HeldPalette.paint(heldPulse, color)
                    try await Task.sleep(for: .milliseconds(120))
                }
                steps.append(Step(viewport: viewport, started: started, completed: completed, insetWrite: insetWrite, pulses: pulses,
                                  ended: heldHostTime(), before: before, after: after, stable: heldPose()))
                ownershipValid = heldOwned(frame: frame, screen: screen, scale: scale, windowID: windowID)
                if !ownershipValid { break }
            }
            try await stream.stopCapture()
        } catch {
            try? await stream.stopCapture()
            nativeError = String(describing: error)
        }
        let collected = capture.result()
        let collectStart = heldHostTime()
        let document = try? await read("""
            cancelAnimationFrame(heldRAF);
            JSON.stringify({now:performance.now(),dropped:heldDropped,rows:heldSamples})
            """, as: DOM.self)
        let collectEnd = heldHostTime()
        let identity = try? await inputState()
        var frames: [PaintedFrame] = []
        for (index, sample) in collected.frames.enumerated() {
            guard let image = sample.image(width: Viewport.width, height: Viewport.height) else { throw Failure.capture }
            let name = String(format: "held-%03d.png", index)
            let saved = try saveImage(image, name: name)
            frames.append(PaintedFrame(file: name, sha256: saved.hash, pts: sample.pts, callback: sample.callback,
                                       pixels: HeldPixels(saved.bitmap)))
        }
        struct Report: Encodable {
            let mode: HeldMode
            let ownedProcessID: Int32
            let ownedWindowID: Int
            let contentScope: String
            let backingScale: CGFloat
            let windowRect: CGRect
            let captureWindowRect: CGRect
            let ownershipValid: Bool
            let screenRecordingStateUnchanged: Bool
            let token: String
            let markerLoadRequested: Double
            let sameDocumentAndDraft: Bool
            let installClock: [Double]
            let collectClock: [Double]
            let steps: [Step]
            let frames: [PaintedFrame]
            let invalidComplete: Int
            let setters: [HeldWebView.Write]
            let droppedSetters: Int
            let otherStatuses: [Int: Int]
            let streamErrors: [String]
            let document: DOM?
            let nativeError: String?
            let permissionsRequested = false
            let animationQualified = false
            let scope = "controlled AppKit isolation"
        }
        try write(Report(mode: heldMode, ownedProcessID: pid, ownedWindowID: windowID, contentScope: captureScope,
                         backingScale: scale, windowRect: frame, captureWindowRect: owned.frame,
                         ownershipValid: ownershipValid && heldOwned(frame: frame, screen: screen, scale: scale, windowID: windowID),
                         screenRecordingStateUnchanged: CGPreflightScreenCaptureAccess() == permissionBefore,
                         token: token, markerLoadRequested: markerLoadRequested,
                         sameDocumentAndDraft: identity?.token == token && identity?.draft == dirtyDraft,
                         installClock: [installStart, installNow, installEnd], collectClock: [collectStart, document?.now ?? -1, collectEnd],
                         steps: steps, frames: frames, invalidComplete: collected.invalidComplete,
                         setters: observedWeb.writes, droppedSetters: observedWeb.droppedWrites,
                         otherStatuses: collected.otherStatuses, streamErrors: collected.errors, document: document,
                         nativeError: nativeError),
                  name: "held.json")
        print("INSETS_HELD \(heldMode.rawValue) steps=\(steps.count) frames=\(frames.count) animationQualified=false")
        return 0
    }
}
#endif

@main private struct Main {
    @MainActor static func main() {
        setbuf(stdout, nil)
        guard CaptureRuntime.qualified(),
              let location = ProcessInfo.processInfo.environment["ALCOVE_INSETS_PREFLIGHT_OUTPUT"] else {
            print("Refusing GUI execution outside the qualified disposable runner")
            exit(78)
        }
#if ALCOVE_INSET_HELD_STEPS
        guard HeldMode(rawValue: ProcessInfo.processInfo.environment["ALCOVE_INSETS_HELD_MODE"] ?? "") != nil else {
            print("Refusing an unspecified held-step mode")
            exit(78)
        }
#endif
        NSApplication.shared.setActivationPolicy(.regular)
        let probe = Probe(output: URL(fileURLWithPath: location, isDirectory: true))
        Task { @MainActor in
            do { probe.finish(code: try await probe.run()) }
            catch { print("INSETS_STABLE_PREFLIGHT invalid: \(error)"); probe.finish(code: 2) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            print("INSETS_STABLE_PREFLIGHT watchdog expired")
            probe.finish(code: 2)
        }
        NSApp.run()
        exit(2)
    }
}
