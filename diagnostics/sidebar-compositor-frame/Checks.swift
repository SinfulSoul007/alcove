import AppKit
import QuartzCore
import QuartzCore
import WebKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreImage
import CryptoKit

private enum MotionFailure: Error { case missingWindow, timeout(String), missingOwnedWindow, oracle(String) }

private final class MotionFrames: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Sample {
        let phase: String
        let time: Double
        let edge: Int
        let pageRight: Int
        let pageBottom: Int
        let headerRight: Int
        let rightGap: Int
        let bottomGap: Int
        let rightMarker: Int
        let bottomMarker: Int
        let rulerRight: Int
        let patternGaps: Int
        let width: Int
        let height: Int
        let pixels: CVPixelBuffer?
    }
    private let patternRightInset: Double
    private let patternEnabled: Bool
    init(patternRightInset: Double, patternEnabled: Bool) { self.patternRightInset = patternRightInset; self.patternEnabled = patternEnabled }
    private let lock = NSLock()
    private var phaseEvents: [(name: String, time: Double)] = [("idle", -.greatestFiniteMagnitude)]
    private var samples: [Sample] = []
    private var errors: [String] = []
    private var retained = 0

    func setPhase(_ name: String, at time: Double) { lock.lock(); phaseEvents.append((name, time)); lock.unlock() }
    func result() -> ([Sample], [String]) { lock.lock(); defer { lock.unlock() }; return (samples, errors) }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); errors.append(String(describing: error)); lock.unlock()
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(buffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pixels = CMSampleBufferGetImageBuffer(buffer),
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else { return }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
        guard time.isFinite, CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return }
        lock.lock()
        // Label by presentation time, not delayed callback delivery time.
        let phase = phaseEvents.last(where: { $0.time <= time })?.name ?? "idle"
        // Every measured frame must retain its own inspectable pixels. The
        //600-frame/sample cap bounds this short diagnostic's memory use.
        let keep = phase != "idle" && retained < 600
        if keep { retained += 1 }
        lock.unlock()
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        var edge = -1
        var pageRight = -1, pageBottom = -1, headerRight = -1
        var rightMarker = -1, bottomMarker = -1, rulerRight = -1, patternGaps = -1
        if let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) {
            let row = Int(Double(height) * 0.55) * stride
            func isPage(_ offset: Int) -> Bool {
                base[offset + 1] > 170 && base[offset + 2] < 80 && base[offset] > 70 && base[offset] < 160
            }
            // The owned page is green at this row. Native chrome/sidebar is not.
            for x in 0..<width {
                let p = row + 4 * x
                if isPage(p) {
                    if edge < 0 { edge = x }
                    pageRight = x
                }
            }
            // The synthetic native header spans this diagnostic page container.
            // Its animated right edge is independent of WebKit's document paint.
            for y in 5..<min(80, height) {
                for x in 0..<width {
                    let p = y * stride + x * 4
                    if base[p] > 200 && base[p + 2] > 65 && base[p + 2] < 150 && base[p + 1] > 65 && base[p + 1] < 150 {
                        headerRight = max(headerRight, x)
                    }
                }
            }
            if edge >= 0, pageRight >= edge {
                let column = (edge + pageRight) / 2
                for y in 0..<height where isPage(y * stride + 4 * column) { pageBottom = y }
            }
            for x in 0..<width {
                let p = row + 4 * x
                if base[p + 2] > 200 && base[p + 1] < 90 && base[p] > 100 && base[p] < 220 { rightMarker = x }
                if base[p] > 210 && base[p + 1] > 70 && base[p + 1] < 130 && base[p + 2] < 65 { rulerRight = x }
            }
            if patternEnabled, edge >= 0, headerRight >= edge {
                let start = edge + 2
                let end = headerRight - Int((patternRightInset * Double(width) / 1000).rounded()) - 2
                if start <= end {
                    patternGaps = 0
                    let patternRow = Int(Double(height) * 0.25) * stride
                    for x in start...end {
                        let p = patternRow + 4 * x
                        if !(base[p + 2] >= 80 && base[p + 2] <= 245 && base[p + 1] >= 145 && base[p + 1] <= 225 && base[p] >= 60 && base[p] <= 230) { patternGaps += 1 }
                    }
                }
            }
            if edge >= 0, headerRight >= edge {
                let column = (edge + headerRight) / 2
                for y in 0..<height {
                    let p = y * stride + 4 * column
                    if base[p + 2] > 200 && base[p + 1] > 100 && base[p + 1] < 180 && base[p] < 50 { bottomMarker = y }
                }
            }
        }
        // Copy selected pixels into our own buffer. Retaining SCStream's pool
        // buffers across frames could itself stall the stream being measured.
        var snapshot: CVPixelBuffer?
        var allocated: CVPixelBuffer?
        if keep, CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &allocated) == kCVReturnSuccess,
           let copy = allocated, CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess {
            if let source = CVPixelBufferGetBaseAddress(pixels), let destination = CVPixelBufferGetBaseAddress(copy) {
                let destinationStride = CVPixelBufferGetBytesPerRow(copy)
                for y in 0..<height { memcpy(destination.advanced(by: y * destinationStride), source.advanced(by: y * stride), width * 4) }
                snapshot = copy
            }
            CVPixelBufferUnlockBaseAddress(copy, [])
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        lock.lock(); defer { lock.unlock() }
        let bottomInset = Int((Double(width) * 8.0 / 1000.0).rounded())
        if samples.count < 600 {
            samples.append(Sample(phase: phase, time: time, edge: edge, pageRight: pageRight, pageBottom: pageBottom,
                headerRight: headerRight, rightGap: headerRight - pageRight,
                bottomGap: height - 1 - bottomInset - pageBottom,
                rightMarker: rightMarker, bottomMarker: bottomMarker, rulerRight: rulerRight, patternGaps: patternGaps, width: width, height: height, pixels: snapshot))
        } else if errors.isEmpty {
            errors.append("Recorded frame cap exceeded; full animation coverage is invalid")
        }
    }
}


// Diagnostic-only: three public AppKit motions, no Alcove source or wrapper.
private enum AxisMode: String { case coupled, translation, resize }
private enum MotionDriver: String { case perTick = "per-tick", displayClock = "display-clock", compositorFrame = "compositor-frame" }
@MainActor private final class PlainPageMotion: NSAnimation {
    private let root: NSView, web: WKWebView
    private let header = NSView()
    private let mode: AxisMode, driver: MotionDriver
    private var from: CGFloat = 0, to: CGFloat = 0, position: CGFloat = 0
    private var compositor: FrameCompositor?
    private var scopeProvider: (() -> FrameScope?)?
    private var clock = SlideClock()
    private var clockTicket: UInt64?
    private var link: CADisplayLink?
    private var savedUpdates = 0
    private var savedCompletionSource: String?
    private var savedCompletionElapsed: Double?
    private(set) var updates: Int { get { compositor?.updates ?? savedUpdates } set { savedUpdates = newValue } }
    private(set) var completionSource: String? { get { compositor?.completionSource ?? savedCompletionSource } set { savedCompletionSource = newValue } }
    private(set) var completionElapsed: Double? { get { compositor?.completionElapsed ?? savedCompletionElapsed } set { savedCompletionElapsed = newValue } }
    private var controlPlacements: [[String:Any]] = []
    var placements: [[String:Any]] { compositor?.placements ?? controlPlacements }
    var preparationMs: Double { compositor?.preparationMs ?? -1 }
    var liveSizeChanges: Int { compositor?.liveSizeChanges ?? 0 }
    var physicalRequests: Int { compositor?.physicalRequests ?? 0 }
    var fallback: Bool { compositor?.fallback ?? false }
    private var startedAt: Double = 0
    init(root: NSView, web: WKWebView, mode: AxisMode, driver: MotionDriver) {
        self.root = root; self.web = web; self.mode = mode; self.driver = driver
        super.init(duration: 0.28, animationCurve: .linear)
        animationBlockingMode = .nonblocking; frameRate = 60
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.05, blue: 0.12, alpha: 1).cgColor
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(calibratedRed: 100.0/255, green: 100.0/255, blue: 1, alpha: 1).cgColor
        web.autoresizingMask = []; header.autoresizingMask = []
        root.addSubview(header)
        if driver == .compositorFrame {
            let source = UUID(), document = UUID(), profile = UUID(), mount = UUID(), ownerEpoch = UUID()
            let provider: () -> FrameScope? = { [weak root] in
                guard let window = root?.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return nil }
                return FrameScope(sourceID: source, documentID: document, profileID: profile, mountID: mount,
                    windowID: window.windowNumber, windowFrame: window.frame, scale: Double(window.backingScaleFactor), isPrivate: true)
            }
            scopeProvider = provider
            compositor = FrameCompositor(root: root, web: web,
                initial: CGRect(x:268,y:8,width:724,height:max(0,root.bounds.height-40)), context: provider, ownerRevision: { ownerEpoch },
                placement: { [weak root, weak header] rect in
                    guard let root else { return }
                    header?.frame = root.convert(CGRect(x:rect.minX,y:rect.maxY,width:rect.width,height:24),from:nil)
                })
        } else { root.addSubview(web, positioned: .below, relativeTo: header); place(0) }
    }
    required init?(coder: NSCoder) { fatalError("Diagnostic does not decode animations") }
    override var currentProgress: NSAnimation.Progress {
        get { super.currentProgress }
        set {
            super.currentProgress = newValue
            if driver == .perTick, let ticket = clockTicket {
                place(from + (to - from) * CGFloat(currentValue))
                if newValue >= 1, clock.finish(ticket) != nil {
                    completionSource = "per-tick"; completionElapsed = CACurrentMediaTime() - startedAt
                    clockTicket = nil
                }
            }
        }
    }
    private func place(_ progress: CGFloat) {
        if position != progress { updates += 1 }
        position = progress
        let x: CGFloat = mode == .resize ? 8 : 268 - 260 * progress
        let width: CGFloat = mode == .translation ? 724 : 724 + 260 * progress
        let height = max(0, root.bounds.height - 40)
        web.frame = NSRect(x: x, y: 8, width: width, height: height)
        header.frame = NSRect(x: x, y: 8 + height, width: width, height: 24)
        if controlPlacements.count < 128 {
            controlPlacements.append(["time":CACurrentMediaTime(),"liveFrame":NSStringFromRect(web.frame),
                "liveBounds":NSStringFromRect(web.bounds),"visibleRect":NSStringFromRect(web.visibleRect),
                "windowRect":NSStringFromRect(web.convert(web.bounds,to:nil))])
        }
    }
    func prewarm() async -> [String:Any] {
        guard driver == .compositorFrame, let scope = scopeProvider?(), let source = web.superview else { return ["applicable":false] }
        let began = CACurrentMediaTime()
        let valid = await withCheckedContinuation { continuation in
            let accepted = OwnWindowFrameCapture.capture(source, scope, source.convert(source.bounds,to:nil)) { image in
                continuation.resume(returning:image != nil)
            }
            if !accepted { continuation.resume(returning:false) }
        }
        return ["applicable":true,"valid":valid,"milliseconds":(CACurrentMediaTime()-began)*1000,"imageRetained":false]
    }
    func setPinned(_ pinned: Bool) {
        if let compositor {
            compositor.request(to:CGRect(x:pinned ? 268:8,y:8,width:pinned ? 724:984,height:max(0,root.bounds.height-40)))
            return
        }
        let target: CGFloat = pinned ? 0 : 1
        cancel(); controlPlacements = []; updates = 0; completionSource = nil; completionElapsed = nil
        from = position; to = target; startedAt = CACurrentMediaTime()
        guard let ticket = clock.request(from: Double(from), to: Double(to), start: startedAt, duration: 0.28) else { return }
        clockTicket = ticket
        if driver == .perTick { start(); return }
        let display = root.displayLink(target: self, selector: #selector(stepClock(_:)))
        link = display; display.add(to: .main, forMode: .common)
        // Display delivery can stop when the window goes offscreen. Only this
        // transition's still-current ticket may finish it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.53) { [weak self] in self?.finishClock(ticket, source: "fallback", timestamp: CACurrentMediaTime()) }
    }
    @objc private func stepClock(_ display: CADisplayLink) {
        guard link === display, let ticket = clockTicket, let sample = clock.sample(ticket, at: display.targetTimestamp) else { return }
        place(CGFloat(sample.value))
        if sample.complete { finishClock(ticket, source: "display-link", timestamp: display.targetTimestamp) }
    }
    private func finishClock(_ ticket: UInt64, source: String, timestamp: Double) {
        guard let value = clock.finish(ticket) else { return }
        place(CGFloat(value)); completionSource = source; completionElapsed = timestamp - startedAt
        link?.invalidate(); link = nil; clockTicket = nil
    }
    func cancel() {
        compositor?.invalidate()
        stop(); link?.invalidate(); link = nil; clock.cancel(); clockTicket = nil
    }
}


@main struct WKMotionAxisChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native execution outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Sidebar compositor diagnostic:", error); exit(2) }
        }
        NSApplication.shared.run(); exit(2)
    }

    @MainActor static func run() async throws {
        guard #available(macOS 15.4, *),
              let directory = ProcessInfo.processInfo.environment["ALCOVE_MOTION_OUTPUT"] else { throw MotionFailure.missingWindow }
        guard let modeName = ProcessInfo.processInfo.environment["ALCOVE_MOTION_AXIS"],
              let mode = AxisMode(rawValue: modeName) else { throw MotionFailure.oracle("Unknown axis mode") }
        guard let driverName = ProcessInfo.processInfo.environment["ALCOVE_MOTION_DRIVER"],
              let driver = MotionDriver(rawValue: driverName) else { throw MotionFailure.oracle("Unknown animation driver") }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func eventually(_ name: String, _ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline {
                if await condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw MotionFailure.timeout(name)
        }
        let wkConfiguration = WKWebViewConfiguration()
        wkConfiguration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: wkConfiguration)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        let nativeRoot = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 650))
        window.contentView = nativeRoot
        let nativeMotion = PlainPageMotion(root: nativeRoot, web: web, mode: mode, driver: driver)
        window.setContentSize(NSSize(width: 1000, height: 650)); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let pattern = ProcessInfo.processInfo.environment["ALCOVE_MOTION_PATTERN"] ?? "flat"
        guard ["flat","pattern"].contains(pattern) else { throw MotionFailure.oracle("Unknown pattern") }
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><title>Owned sidebar motion</title>
        <style>html,body{margin:0;min-height:3000px;background:#18cd78;font:18px system-ui}input{margin:24px}</style>
        <input id="draft" value="Initial"><canvas id="live" width="100" height="24"></canvas>
        <script>window.motionToken=Date.now().toString(36)+Math.random().toString(36);window.ticks=0;window.viewportEvents=[];window.viewportOverflow=false;
        const ctx=document.getElementById('live').getContext('2d');
        function tick(){ticks++;const last=viewportEvents.at(-1);if(!last||last.width!==innerWidth||last.height!==innerHeight){if(viewportEvents.length<256)viewportEvents.push({width:innerWidth,height:innerHeight,time:performance.now()});else viewportOverflow=true}ctx.fillStyle=ticks%2?'black':'white';ctx.fillRect(0,0,100,24);requestAnimationFrame(tick)}tick();</script>
        """, baseURL: nil)
        try await eventually("owned document") {
            guard !web.isLoading, web.window === window else { return false }
            return (try? await web.evaluateJavaScript("!!document.querySelector('#draft')")) as? Bool == true
        }
        _ = try await web.evaluateJavaScript("document.querySelector('#draft').value='Actual unsaved draft';true")
        let token = try await web.evaluateJavaScript("motionToken") as? String
        let initialTicks = try await web.evaluateJavaScript("ticks") as? Int ?? -1
        if pattern == "pattern" {
            _ = try await web.evaluateJavaScript("""
            (()=>{const band=document.createElement('div');band.id='responsivePattern';
            band.style.cssText='position:fixed;top:96px;height:64px;left:0;right:0;background:repeating-linear-gradient(90deg,#c8c078 0px,#c8c078 12px,#78b0c8 12px,#78b0c8 24px);z-index:1;pointer-events:none';
            document.body.append(band);return true})()
            """)
        }
        let marked = ProcessInfo.processInfo.environment["ALCOVE_MOTION_MARKERS"] == "1"
        var markerRightInset = 12.0, markerBottomInset = 12.0, rulerInset = 160.0
        if marked {
            _ = try await web.evaluateJavaScript("""
            (() => {
                const right = document.createElement('div');
                right.id = 'motionRightMarker';
                right.style.cssText = 'position:fixed;right:12px;top:35%;height:30%;width:8px;background:#ea2eac;z-index:10;pointer-events:none';
                const bottom = document.createElement('div');
                bottom.id = 'motionBottomMarker';
                bottom.style.cssText = 'position:fixed;bottom:12px;left:35%;width:30%;height:8px;background:#ff9900;z-index:10;pointer-events:none';
                const ruler = document.createElement('div');
                ruler.id = 'motionHorizontalRuler';
                ruler.style.cssText = 'position:fixed;right:160px;top:35%;height:30%;width:8px;background:#245bff;z-index:10;pointer-events:none';
                document.body.append(right,bottom,ruler); return true;
            })()
            """)
            guard web.pageZoom == 1, web.magnification == 1,
                  let calibration = try await web.evaluateJavaScript("""
                  (() => {
                      const c = document.documentElement;
                      const r = document.getElementById('motionRightMarker').getBoundingClientRect();
                      const b = document.getElementById('motionBottomMarker').getBoundingClientRect();
                      const ruler = document.getElementById('motionHorizontalRuler').getBoundingClientRect();
                      return {innerWidth,innerHeight,clientWidth:c.clientWidth,clientHeight:c.clientHeight,
                              scale:visualViewport.scale,right:r.right,rightWidth:r.width,bottom:b.bottom,bottomHeight:b.height,
                              rulerRight:ruler.right,rulerWidth:ruler.width};
                  })()
                  """) as? [String: Any],
                  let innerWidth = calibration["innerWidth"] as? Double, let clientWidth = calibration["clientWidth"] as? Double,
                  let innerHeight = calibration["innerHeight"] as? Double, let clientHeight = calibration["clientHeight"] as? Double,
                  let right = calibration["right"] as? Double, let bottom = calibration["bottom"] as? Double,
                  let rulerRight = calibration["rulerRight"] as? Double,
                  calibration["scale"] as? Double == 1, calibration["rightWidth"] as? Double == 8,
                  calibration["bottomHeight"] as? Double == 8, calibration["rulerWidth"] as? Double == 8,
                  abs(clientWidth - rulerRight - 160) <= 0.5,
                  abs(clientWidth - right - 12) <= 0.5, abs(clientHeight - bottom - 12) <= 0.5,
                  (0...30).contains(innerWidth - clientWidth), (0...30).contains(innerHeight - clientHeight) else {
                throw MotionFailure.oracle("Marked viewport needs unit zoom and valid literal CSS insets before capture")
            }
            markerRightInset += innerWidth - clientWidth
            markerBottomInset += innerHeight - clientHeight
            rulerInset += innerWidth - clientWidth
            var record = calibration
            record["pageZoom"] = web.pageZoom; record["magnification"] = web.magnification
            record["expectedRightCSSInsetWithScrollbar"] = markerRightInset
            record["expectedBottomCSSInsetWithScrollbar"] = markerBottomInset
            record["expectedHorizontalRulerCSSInsetWithScrollbar"] = rulerInset
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("marker-calibration.json"), options: .atomic)
        }
        check(window.isVisible && window.isKeyWindow, "Uses the actual shown plain AppKit diagnostic window")
        check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Normal sidebar motion is enabled in the disposable process")
        let dirty = try await web.evaluateJavaScript("document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue") as? Bool
        check(token != nil && dirty == true, "Begins with a live document and genuinely dirty form")
        try await Task.sleep(for: .milliseconds(600))
        let beforePermission = CGPreflightScreenCaptureAccess()
        let warmup = await nativeMotion.prewarm()
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let owned = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid }) else { throw MotionFailure.missingOwnedWindow }
        let configuration = SCStreamConfiguration()
        configuration.width = 600; configuration.height = Int(600 * owned.frame.height / owned.frame.width)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA; configuration.queueDepth = 8
        configuration.showsCursor = false
        let observer = MotionFrames(patternRightInset:markerRightInset-12,patternEnabled:pattern == "pattern")
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration, delegate: observer)
        let queue = DispatchQueue(label: "dev.alcove.owned-sidebar-motion")
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: queue)
        let baselineTime = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        observer.setPhase("pinned-start", at: baselineTime)
        var events: [[String: Any]] = [["phase": "pinned-start", "hostTime": baselineTime, "targetPinned": true]]
        var nativeGeometry: [[String: Any]] = []
        var driverUpdates: [String:Int] = [:]
        var driverCompletions: [String:String] = [:]
        var driverElapsed: [String:Double] = [:]
        var documentObservations: [[String:Any]] = []
        var placementRecords: [String:[[String:Any]]] = [:]
        var preparationMs: [String:Double] = [:], liveSizeChanges: [String:Int] = [:], physicalRequests: [String:Int] = [:], fallbacks: [String:Bool] = [:]
        let geometrySamplingEnabled = ProcessInfo.processInfo.environment["ALCOVE_MOTION_GEOMETRY"] != "off"
        let geometryTask = Task { @MainActor in
            guard geometrySamplingEnabled else { return }
            while !Task.isCancelled {
                let color = web.underPageBackgroundColor.usingColorSpace(.sRGB)
                let layerColor = web.layer?.backgroundColor
                let layerRGBA = layerColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
                    .map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? []
                let rect = window.contentView?.convert(web.bounds, from: web) ?? .zero
                nativeGeometry.append([
                    "hostTime": CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())),
                    "webFrame": NSStringFromRect(web.frame), "webBounds": NSStringFromRect(web.bounds),
                    "windowRect": NSStringFromRect(rect), "hostFrame": NSStringFromRect(web.superview?.frame ?? .zero),
                    "hostBounds": NSStringFromRect(web.superview?.bounds ?? .zero),
                    "layerFrame": NSStringFromRect(web.layer?.frame ?? .zero),
                    "presentationFrame": NSStringFromRect(web.layer?.presentation()?.frame ?? .zero),
                    "rootLayerExists": web.layer != nil, "rootLayerRGBA": layerRGBA,
                    "underPageRGBA": color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? [],
                    "subviews": web.subviews.map { ["class": String(describing: type(of: $0)), "frame": NSStringFromRect($0.frame)] }
                ])
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        defer { geometryTask.cancel() }
        try await stream.startCapture()
        for (name, visible) in [("pinned-start", true), ("hiding", false), ("showing", true)] {
            if name != "pinned-start" {
                let time = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                observer.setPhase(name, at: time)
                events.append(["phase": name, "hostTime": time, "targetPinned": visible])
            }
            nativeMotion.setPinned(visible)
            try await Task.sleep(for: .milliseconds(850))
            if name != "pinned-start" {
                driverUpdates[name] = nativeMotion.updates
                driverCompletions[name] = nativeMotion.completionSource ?? "none"
                driverElapsed[name] = nativeMotion.completionElapsed ?? -1
                preparationMs[name] = nativeMotion.preparationMs; liveSizeChanges[name] = nativeMotion.liveSizeChanges
                physicalRequests[name] = nativeMotion.physicalRequests; fallbacks[name] = nativeMotion.fallback
                if driver == .compositorFrame {
                    check(nativeMotion.preparationMs >= 0 && nativeMotion.preparationMs < 50 && !nativeMotion.fallback &&
                          nativeMotion.physicalRequests == 1 && nativeMotion.liveSizeChanges == 1,
                          "\(name) uses one bounded frame and one live viewport resize without fallback")
                }
                let expectedCompletion = driver == .perTick ? "per-tick" : "display-link"
                let elapsed = nativeMotion.completionElapsed ?? -1
                check(nativeMotion.updates >= 3 && nativeMotion.completionSource == expectedCompletion && elapsed >= 0.279 && elapsed <= 0.35,
                      "\(name) selected driver supplies multiple actual updates")
            }
            let rect = window.contentView?.convert(web.bounds, from: web) ?? .zero
            let expected: (x: CGFloat, width: CGFloat)
            switch (mode, visible) {
            case (.coupled, true): expected = (268,724)
            case (.coupled, false): expected = (8,984)
            case (.translation, true): expected = (268,724)
            case (.translation, false): expected = (8,724)
            case (.resize, true): expected = (8,724)
            case (.resize, false): expected = (8,984)
            }
            check(abs(rect.minX - expected.x) <= 1 && abs(rect.width - expected.width) <= 1,
                  "\(name) reaches the literal native origin and width for \(mode.rawValue)")
            let state = try await web.evaluateJavaScript("({token:motionToken,ticks,viewportEvents,viewportOverflow,draft:document.querySelector('#draft').value,dirty:document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue})") as? [String: Any]
            if let state { documentObservations.append(["phase":name,"state":state]); placementRecords[name] = nativeMotion.placements }
            check(state?["token"] as? String == token && state?["draft"] as? String == "Actual unsaved draft" && state?["dirty"] as? Bool == true && (state?["ticks"] as? Int ?? -1) > initialTicks, "\(name) retains the original live document and unsaved draft")
        }
        try await stream.stopCapture()
        geometryTask.cancel()
        await geometryTask.value
        queue.sync {}
        let (samples, errors) = observer.result()
        // This independent still is taken only after the stream has stopped.
        // It cannot alter the recorded animation or its existing assertions.
        let settledReadStart = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let settledContent = try await SCShareableContent.currentProcess
        guard let settledWindow = settledContent.windows.first(where: {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid
        }) else { throw MotionFailure.missingOwnedWindow }
        let settledImage = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: settledWindow), configuration: configuration)
        guard settledImage.width == configuration.width, settledImage.height == configuration.height,
              let settledPNG = NSBitmapImageRep(cgImage: settledImage).representation(using: .png, properties: [:]) else {
            throw MotionFailure.oracle("Independent restored-window capture dimensions changed")
        }
        let settledReadEnd = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let settledSHA = SHA256.hash(data: settledPNG).map { String(format: "%02x", $0) }.joined()
        try settledPNG.write(to: output.appendingPathComponent("post-stream-restored.png"), options: .atomic)
        let settledRecord: [String: Any] = ["method": "SCScreenshotManager.desktopIndependentWindow",
            "contentScope": "currentProcess", "permissionsRequested": false,
            "ownedProcessID": pid, "ownedWindowID": settledWindow.windowID,
            "captureStarted": settledReadStart, "captureCompleted": settledReadEnd,
            "lastStreamPresentation": samples.last?.time ?? -1,
            "windowRect": NSStringFromRect(window.contentView?.convert(web.bounds, from: web) ?? .zero),
            "width": settledImage.width, "height": settledImage.height, "sha256": settledSHA,
            "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == beforePermission]
        try JSONSerialization.data(withJSONObject: settledRecord, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("post-stream-restored.json"), options: .atomic)
        guard !samples.isEmpty, samples.allSatisfy({ $0.width == configuration.width && $0.height == configuration.height }) else {
            throw MotionFailure.oracle("Actual captured buffer dimensions differ from the declared window scale")
        }
        let measured = samples.filter { $0.phase != "idle" }
        guard measured.allSatisfy({ $0.pixels != nil }) else {
            throw MotionFailure.oracle("A recorded compositor frame has no inspectable pixel copy")
        }
        check(errors.isEmpty, "Owned compositor stream stops without an asynchronous error")
        check(CGPreflightScreenCaptureAccess() == beforePermission, "Capture permission remains unchanged without requesting desktop access")
        check(!web.configuration.websiteDataStore.isPersistent, "Minimal reference uses only its fresh nonpersistent WebKit data store")
        var metrics: [[String: Any]] = []
        for phase in ["pinned-start", "hiding", "showing"] {
            let capturedFrames = samples.filter { $0.phase == phase }
            let frames = capturedFrames.filter { $0.edge >= 0 }
            let intervals = zip(frames.dropFirst(), frames).map { ($0.time - $1.time) * 1000 }.sorted()
            let positions = Set(frames.map(\.edge))
            func percentile(_ fraction: Double) -> Double { intervals.isEmpty ? -1 : intervals[min(intervals.count - 1, Int(Double(intervals.count - 1) * fraction))] }
            metrics.append(["phase": phase, "frames": frames.count, "distinctPageEdges": positions.count, "firstEdge": frames.first?.edge ?? -1, "lastEdge": frames.last?.edge ?? -1, "intervalP50ms": percentile(0.5), "intervalP95ms": percentile(0.95), "maxIntervalMs": intervals.last ?? -1])
            check(!frames.isEmpty, "\(phase) supplies actual owned-window page pixels")
            check(!capturedFrames.isEmpty && capturedFrames.allSatisfy { $0.edge >= 0 && $0.headerRight >= 0 && $0.rightGap <= 2 },
                  "\(phase) paints the owned page through its actual right boundary in every compositor frame")
            check(!capturedFrames.isEmpty && capturedFrames.allSatisfy { $0.edge >= 0 && $0.pageBottom >= 0 && $0.bottomGap <= 2 },
                  "\(phase) paints the owned page through its fixed bottom inset in every compositor frame")
            if pattern == "pattern" {
                check(!capturedFrames.isEmpty && capturedFrames.allSatisfy { $0.patternGaps == 0 },
                      "\(phase) keeps responsive pattern pixels across the actual document width")
            }
            if marked {
                let scale = Double(configuration.width) / 1000.0
                func rightAligned(_ frame: MotionFrames.Sample) -> Bool {
                    frame.headerRight >= 0 && frame.rightMarker >= 0 &&
                    abs(Double(frame.rightMarker) - (Double(frame.headerRight) - markerRightInset * scale)) <= 2
                }
                func bottomAligned(_ frame: MotionFrames.Sample) -> Bool {
                    frame.bottomMarker >= 0 &&
                    abs(Double(frame.bottomMarker) - (Double(configuration.height - 1) - (8 + markerBottomInset) * scale)) <= 2
                }
                check(!capturedFrames.isEmpty && capturedFrames.allSatisfy {
                    rightAligned($0)
                }, "\(phase) keeps actual right-anchored document pixels aligned with the page boundary")
                check(!capturedFrames.isEmpty && capturedFrames.allSatisfy {
                    bottomAligned($0)
                }, "\(phase) keeps actual bottom-anchored document pixels aligned with the page boundary")
                check(capturedFrames.last.map { rightAligned($0) && bottomAligned($0) } == true,
                      "\(phase) settles with both actual document markers at their independently calibrated boundaries")
                check(!capturedFrames.isEmpty && capturedFrames.allSatisfy {
                    $0.headerRight >= 0 && $0.rulerRight >= 0 &&
                    abs(Double($0.rulerRight) - (Double($0.headerRight) - rulerInset * scale)) <= 2
                }, "\(phase) keeps the independent horizontal ruler at its unscaled document offset")
            }
        }
        func animatedEdge(_ sample: MotionFrames.Sample) -> Int { mode == .resize ? sample.pageRight : sample.edge }
        let pinnedEdge = samples.last(where: { $0.phase == "pinned-start" && $0.edge >= 0 }).map(animatedEdge)
        let collapsedEdge = samples.last(where: { $0.phase == "hiding" && $0.edge >= 0 }).map(animatedEdge)
        let restoredEdge = samples.last(where: { $0.phase == "showing" && $0.edge >= 0 }).map(animatedEdge)
        check(pinnedEdge != nil && collapsedEdge != nil && abs((pinnedEdge ?? 0) - (collapsedEdge ?? 0)) > 100,
              "Actual compositor pixels show the page expanding after sidebar hide")
        check(pinnedEdge != nil && restoredEdge != nil && abs((pinnedEdge ?? 0) - (restoredEdge ?? 0)) <= 2,
              "Actual compositor pixels return to the original pinned page boundary")
        for phase in ["hiding", "showing"] {
            let low = min(pinnedEdge ?? 0, collapsedEdge ?? 0) + 2
            let high = max(pinnedEdge ?? 0, collapsedEdge ?? 0) - 2
            let intermediate = Set(samples.filter { $0.phase == phase && animatedEdge($0) > low && animatedEdge($0) < high }.map(animatedEdge))
            check(intermediate.count >= 3, "\(phase) includes multiple real intermediate compositor positions")
        }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var images: [[String: Any]] = []
        for (index, sample) in samples.enumerated() {
            guard let pixels = sample.pixels else { continue }
            let image = CIImage(cvPixelBuffer: pixels)
            guard let cg = context.createCGImage(image, from: image.extent),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { throw MotionFailure.missingOwnedWindow }
            let name = String(format: "%03d-%@.png", index, sample.phase)
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
            images.append(["file": name, "phase": sample.phase, "presentationTime": sample.time, "pageEdge": sample.edge,
                "pageRight": sample.pageRight, "pageBottom": sample.pageBottom, "headerRight": sample.headerRight,
                "rightGap": sample.rightGap, "bottomGap": sample.bottomGap,
                "rightMarker": sample.rightMarker, "bottomMarker": sample.bottomMarker, "rulerRight": sample.rulerRight, "patternGaps": sample.patternGaps,
                "width": sample.width, "height": sample.height,
                "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()])
        }
        images.append(["file": "post-stream-restored.png", "phase": "post-stream-restored",
                       "presentationTime": settledReadEnd, "sha256": settledSHA])
        try JSONSerialization.data(withJSONObject: nativeGeometry, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("native-geometry.json"), options: .atomic)
        let paintFrames = samples.map { ["phase": $0.phase, "presentationTime": $0.time, "left": $0.edge,
            "right": $0.pageRight, "bottom": $0.pageBottom, "headerRight": $0.headerRight,
            "rightGap": $0.rightGap, "bottomGap": $0.bottomGap,
            "rightMarker": $0.rightMarker, "bottomMarker": $0.bottomMarker, "rulerRight": $0.rulerRight, "patternGaps": $0.patternGaps,
            "width": $0.width, "height": $0.height] as [String: Any] }
        try JSONSerialization.data(withJSONObject: paintFrames, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("paint-frames.json"), options: .atomic)
        let record: [String: Any] = ["checks": checks, "failures": failures, "allRecordedFramesRetained": true, "retainedStreamFrames": measured.count, "mode": mode.rawValue, "driver": driver.rawValue, "curve": "linear", "duration": 0.28, "webkitVersion": Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] as? String ?? "unknown", "geometrySamplingEnabled": geometrySamplingEnabled, "driverUpdates": driverUpdates, "driverCompletions": driverCompletions, "driverElapsed": driverElapsed, "preparationMs": preparationMs, "liveSizeChanges": liveSizeChanges, "physicalRequests": physicalRequests, "fallbacks": fallbacks, "warmup": warmup, "documentObservations":documentObservations,"placements":placementRecords,"pattern": pattern, "ownedProcessID": pid, "ownedWindowID": owned.windowID, "contentScope": "currentProcess", "permissionsRequested": false, "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == beforePermission, "events": events, "metrics": metrics, "frames": samples.map { ["phase": $0.phase, "presentationTime": $0.time, "pageEdge": $0.edge] as [String: Any] }, "images": images, "scope": "Minimal public AppKit/WKWebView per-tick control versus one old rendered frame over the final-size live viewport. Fresh nonpersistent owned page; fixture scope IDs are not real BrowserStore authority. Both0.28s linear, same600px compositor stream and unchanged literal marker predicates; responsive pattern is additional. Warmup is separately timed and discarded. No production/private-profile/native-engine or performance qualification."]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("motion.json"), options: .atomic)
        print("SIDEBAR_MOTION_METRICS", String(data: try JSONSerialization.data(withJSONObject: metrics), encoding: .utf8)!)
        print("Sidebar compositor checks: \(checks) checked, \(failures) failed")
        nativeMotion.cancel(); web.stopLoading(); window.contentView = nil; window.close()
        exit(failures == 0 ? 0 : 1)
    }
}
