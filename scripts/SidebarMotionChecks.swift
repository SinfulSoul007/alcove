import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreImage
import CryptoKit
import BrowserCore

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
        let width: Int
        let height: Int
        let pixels: CVPixelBuffer?
    }
    private let lock = NSLock()
    private var phaseEvents: [(name: String, time: Double)] = [("idle", -.greatestFiniteMagnitude)]
    private var samples: [Sample] = []
    private var phaseCounts: [String: Int] = [:]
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
        let count = phaseCounts[phase, default: 0]
        phaseCounts[phase] = count + 1
        let keep = phase != "idle" && (count < 2 || count % 4 == 0) && retained < 32
        if keep { retained += 1 }
        lock.unlock()
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        var edge = -1
        var pageRight = -1, pageBottom = -1, headerRight = -1
        var rightMarker = -1, bottomMarker = -1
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
            // The real private-window notice spans the page container, including
            // during its animation. Its right edge is independent of WebKit's paint.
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
        if keep, CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &snapshot) == kCVReturnSuccess,
           let copy = snapshot, CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess {
            if let source = CVPixelBufferGetBaseAddress(pixels), let destination = CVPixelBufferGetBaseAddress(copy) {
                let destinationStride = CVPixelBufferGetBytesPerRow(copy)
                for y in 0..<height { memcpy(destination.advanced(by: y * destinationStride), source.advanced(by: y * stride), width * 4) }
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
                rightMarker: rightMarker, bottomMarker: bottomMarker, width: width, height: height, pixels: snapshot))
        }
    }
}

// Event-driven diagnostic only. No presentation-layer reads or hot poller.
@MainActor private final class NativeResizeEvents {
    private weak var web: WKWebView?
    private let wasPosting: Bool
    private var observation: NSObjectProtocol?
    private(set) var events: [[String: Any]] = []
    init(web: WKWebView) {
        self.web = web; wasPosting = web.postsFrameChangedNotifications
        web.postsFrameChangedNotifications = true
        observation = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                            object: web, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.record() }
        }
        record()
    }
    private func record() {
        guard let web, events.count < 600 else { return }
        events.append(["hostTime": CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())),
            "frame": NSStringFromRect(web.frame), "bounds": NSStringFromRect(web.bounds),
            "windowRect": NSStringFromRect(web.window?.contentView?.convert(web.bounds, from: web) ?? .zero)])
    }
    func stop() {
        if let observation { NotificationCenter.default.removeObserver(observation); self.observation = nil }
        web?.postsFrameChangedNotifications = wasPosting
    }
}

@main struct SidebarMotionChecks {
    @MainActor static func main() {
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.Motion." + UUID().uuidString)
        var keyReads = 0
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in keyReads += 1; return SymmetricKey(size: .bits256) })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        store.preferences.automaticUpdateChecks = false
        store.preferences.suspendTabs = false; store.preferences.archiveAfterDays = 0
        var appearance = store.appearance; appearance.animationsEnabled = true; store.appearance = appearance
        let previousWidth = UserDefaults.standard.object(forKey: "sidebarWidth")
        UserDefaults.standard.set(260.0, forKey: "sidebarWidth")
        for _ in 1...16 { _ = store.newTab(url: URL(string: "about:blank")!) }
        let id = store.newTab(url: URL(string: "about:blank")!), web = store.view(for: id)
        let app = AppDelegate(), owner = app.makeOwner(store)
        app.openPrimary(owner)
        guard let window = app.primaryOwners.first(where: { $0.value === owner })?.key else { throw MotionFailure.missingWindow }
        defer {
            window.performClose(nil); window.contentView = nil; window.close()
            owner.shutdown(); store.shutdown(); try? FileManager.default.removeItem(at: root)
            if let previousWidth { UserDefaults.standard.set(previousWidth, forKey: "sidebarWidth") }
            else { UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
        }
        window.setContentSize(NSSize(width: 1000, height: 650)); window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><title>Owned sidebar motion</title>
        <style>html,body{margin:0;min-height:3000px;background:#18cd78;font:18px system-ui}input{margin:24px}</style>
        <input id="draft" value="Initial"><script>window.motionToken=Date.now().toString(36)+Math.random().toString(36)</script>
        """, baseURL: nil)
        try await eventually("owned document") {
            guard !web.isLoading, web.window === window else { return false }
            return (try? await web.evaluateJavaScript("!!document.querySelector('#draft')")) as? Bool == true
        }
        _ = try await web.evaluateJavaScript("document.querySelector('#draft').value='Actual unsaved draft';true")
        let identity = store.documentIdentity(for: web), token = try await web.evaluateJavaScript("motionToken") as? String
        let marked = ProcessInfo.processInfo.environment["ALCOVE_MOTION_MARKERS"] == "1"
        var markerRightInset = 12.0, markerBottomInset = 12.0
        if marked {
            _ = try await web.evaluateJavaScript("""
            (() => {
                const right = document.createElement('div');
                right.id = 'motionRightMarker';
                right.style.cssText = 'position:fixed;right:12px;top:35%;height:30%;width:8px;background:#ea2eac;z-index:10;pointer-events:none';
                const bottom = document.createElement('div');
                bottom.id = 'motionBottomMarker';
                bottom.style.cssText = 'position:fixed;bottom:12px;left:35%;width:30%;height:8px;background:#ff9900;z-index:10;pointer-events:none';
                document.body.append(right,bottom); return true;
            })()
            """)
            guard web.pageZoom == 1, web.magnification == 1,
                  let calibration = try await web.evaluateJavaScript("""
                  (() => {
                      const c = document.documentElement;
                      const r = document.getElementById('motionRightMarker').getBoundingClientRect();
                      const b = document.getElementById('motionBottomMarker').getBoundingClientRect();
                      return {innerWidth,innerHeight,clientWidth:c.clientWidth,clientHeight:c.clientHeight,
                              scale:visualViewport.scale,right:r.right,rightWidth:r.width,bottom:b.bottom,bottomHeight:b.height};
                  })()
                  """) as? [String: Any],
                  let innerWidth = calibration["innerWidth"] as? Double, let clientWidth = calibration["clientWidth"] as? Double,
                  let innerHeight = calibration["innerHeight"] as? Double, let clientHeight = calibration["clientHeight"] as? Double,
                  let right = calibration["right"] as? Double, let bottom = calibration["bottom"] as? Double,
                  calibration["scale"] as? Double == 1, calibration["rightWidth"] as? Double == 8,
                  calibration["bottomHeight"] as? Double == 8,
                  abs(clientWidth - right - 12) <= 0.5, abs(clientHeight - bottom - 12) <= 0.5,
                  (0...30).contains(innerWidth - clientWidth), (0...30).contains(innerHeight - clientHeight) else {
                throw MotionFailure.oracle("Marked viewport needs unit zoom and valid literal CSS insets before capture")
            }
            markerRightInset += innerWidth - clientWidth
            markerBottomInset += innerHeight - clientHeight
            var record = calibration
            record["pageZoom"] = web.pageZoom; record["magnification"] = web.magnification
            record["expectedRightCSSInsetWithScrollbar"] = markerRightInset
            record["expectedBottomCSSInsetWithScrollbar"] = markerBottomInset
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("marker-calibration.json"), options: .atomic)
        }
        check(window.isVisible && window.isKeyWindow, "Uses the actual shown production primary window")
        check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && store.appearance.animationsEnabled, "Normal sidebar motion is enabled in the disposable process")
        let dirty = try await web.evaluateJavaScript("document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue") as? Bool
        check(token != nil && dirty == true, "Begins with a live document and genuinely dirty form")
        try await Task.sleep(for: .milliseconds(600))
        _ = try await web.evaluateJavaScript("""
        window.motionResizeEvents = [];
        window.addEventListener('resize', () => {
            if (motionResizeEvents.length >= 600) return;
            const r = document.getElementById('motionRightMarker')?.getBoundingClientRect();
            const b = document.getElementById('motionBottomMarker')?.getBoundingClientRect();
            motionResizeEvents.push({now:performance.now(),innerWidth,innerHeight,
                clientWidth:document.documentElement.clientWidth,clientHeight:document.documentElement.clientHeight,
                right:r?.right ?? null,bottom:b?.bottom ?? null});
        }); true;
        """)
        func readDOMClock() async throws -> [String: Any] {
            let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            guard let sample = try await web.evaluateJavaScript("({now:performance.now(),timeOrigin:performance.timeOrigin})") as? [String: Any] else {
                throw MotionFailure.oracle("Missing DOM monotonic clock sample")
            }
            let completed = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            return ["hostStarted":started,"hostCompleted":completed,"dom":sample]
        }
        let initialDOMClock = try await readDOMClock()
        let nativeResize = NativeResizeEvents(web: web)
        defer { nativeResize.stop() }
        let beforePermission = CGPreflightScreenCaptureAccess()
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let owned = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid }) else { throw MotionFailure.missingOwnedWindow }
        let configuration = SCStreamConfiguration()
        configuration.width = 600; configuration.height = Int(600 * owned.frame.height / owned.frame.width)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA; configuration.queueDepth = 8
        configuration.showsCursor = false
        let observer = MotionFrames()
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration, delegate: observer)
        let queue = DispatchQueue(label: "dev.alcove.owned-sidebar-motion")
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: queue)
        let baselineTime = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        observer.setPhase("pinned-start", at: baselineTime)
        var events: [[String: Any]] = [["phase": "pinned-start", "hostTime": baselineTime, "targetPinned": true]]
        var nativeGeometry: [[String: Any]] = []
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
            store.sidebarVisible = visible
            try await Task.sleep(for: .milliseconds(850))
            let rect = window.contentView?.convert(web.bounds, from: web) ?? .zero
            check(abs(rect.minX - (visible ? 268 : 8)) <= 1, "\(name) reaches the intended native page position")
            let state = try await web.evaluateJavaScript("({token:motionToken,draft:document.querySelector('#draft').value,dirty:document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue})") as? [String: Any]
            check(store.documentIdentity(for: web) === identity && state?["token"] as? String == token && state?["draft"] as? String == "Actual unsaved draft" && state?["dirty"] as? Bool == true, "\(name) retains the original live document and unsaved draft")
        }
        try await stream.stopCapture()
        geometryTask.cancel()
        await geometryTask.value
        queue.sync {}
        let (samples, errors) = observer.result()
        nativeResize.stop()
        let finalDOMClock = try await readDOMClock()
        guard let domResize = try await web.evaluateJavaScript("motionResizeEvents") as? [[String: Any]] else {
            throw MotionFailure.oracle("Missing DOM resize events")
        }
        let resizeRecord: [String: Any] = ["initialClock":initialDOMClock,"finalClock":finalDOMClock,
            "nativeFrameEvents":nativeResize.events,"domResizeEvents":domResize,
            "scope":"Event-driven native frame notifications and owned-document resize callbacks; clock brackets are explicit. No compositor acknowledgement or forced render fence."]
        try JSONSerialization.data(withJSONObject: resizeRecord, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("resize-events.json"), options: .atomic)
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
        check(errors.isEmpty, "Owned compositor stream stops without an asynchronous error")
        check(CGPreflightScreenCaptureAccess() == beforePermission, "Capture permission remains unchanged without requesting desktop access")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath: root.path), "Private animation measurement never requests a saved-data key or writes normal metadata")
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
            }
        }
        let pinnedEdge = samples.last(where: { $0.phase == "pinned-start" && $0.edge >= 0 })?.edge
        let collapsedEdge = samples.last(where: { $0.phase == "hiding" && $0.edge >= 0 })?.edge
        let restoredEdge = samples.last(where: { $0.phase == "showing" && $0.edge >= 0 })?.edge
        check(pinnedEdge != nil && collapsedEdge != nil && (pinnedEdge ?? 0) - (collapsedEdge ?? 0) > 100,
              "Actual compositor pixels show the page expanding after sidebar hide")
        check(pinnedEdge != nil && restoredEdge != nil && abs((pinnedEdge ?? 0) - (restoredEdge ?? 0)) <= 2,
              "Actual compositor pixels return to the original pinned page boundary")
        for phase in ["hiding", "showing"] {
            let low = min(pinnedEdge ?? 0, collapsedEdge ?? 0) + 2
            let high = max(pinnedEdge ?? 0, collapsedEdge ?? 0) - 2
            let intermediate = Set(samples.filter { $0.phase == phase && $0.edge > low && $0.edge < high }.map(\.edge))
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
                "rightMarker": sample.rightMarker, "bottomMarker": sample.bottomMarker,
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
            "rightMarker": $0.rightMarker, "bottomMarker": $0.bottomMarker,
            "width": $0.width, "height": $0.height] as [String: Any] }
        try JSONSerialization.data(withJSONObject: paintFrames, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("paint-frames.json"), options: .atomic)
        // A fitting-time assignment can be overwritten by WebKit's real
        // updateLayer callback. Exercise that callback and live color changes.
        let backgrounds: [(css: String, rgb: [Double])] = [
            ("#18cd78", [24.0 / 255, 205.0 / 255, 120.0 / 255]),
            ("#fafafa", [250.0 / 255, 250.0 / 255, 250.0 / 255]),
            ("#151515", [21.0 / 255, 21.0 / 255, 21.0 / 255])
        ]
        for (css, rgb) in backgrounds {
            _ = try await web.callAsyncJavaScript(
                "document.documentElement.style.background=color;document.body.style.background=color;return true;",
                arguments: ["color": css], contentWorld: .page)
            func matches(_ color: NSColor?) -> Bool {
                guard let c = color?.usingColorSpace(.sRGB) else { return false }
                return abs(c.redComponent - rgb[0]) < 0.01 && abs(c.greenComponent - rgb[1]) < 0.01 &&
                    abs(c.blueComponent - rgb[2]) < 0.01 && abs(c.alphaComponent - 1) < 0.01
            }
            try await eventually("public page background changes to " + css) { matches(web.underPageBackgroundColor) }
            let colorDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
            while ContinuousClock.now < colorDeadline {
                if matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            check(matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }),
                  "Actual page paper follows the live " + css + " document background")
            web.needsDisplay = true; web.displayIfNeeded()
            check(matches(web.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }),
                  "Actual page paper survives AppKit layer redraw for " + css)
        }
        // Record actual window pixels after all forty checks. Compare these
        // against the identical fixture running the original browser sources.
        let opacityCases: [(name: String, html: String, body: String)] = [
            ("transparent", "transparent", "transparent"),
            ("partial", "transparent", "rgba(255,0,0,0.5)"),
            ("opaque-reference", "#ffffff", "rgba(255,0,0,0.5)")
        ]
        for item in opacityCases {
            guard let computed = try await web.callAsyncJavaScript("""
                document.documentElement.style.colorScheme='only light';
                document.documentElement.style.background=html;
                document.body.style.background=body;
                await new Promise(requestAnimationFrame);
                await new Promise(requestAnimationFrame);
                return {html:getComputedStyle(document.documentElement).backgroundColor,
                        body:getComputedStyle(document.body).backgroundColor,
                        scheme:getComputedStyle(document.documentElement).colorScheme};
                """, arguments: ["html": item.html, "body": item.body], contentWorld: .page) as? [String: Any] else {
                throw MotionFailure.oracle("Opacity fixture did not return actual computed styles")
            }
            try await Task.sleep(for: .milliseconds(100))
            let content = try await SCShareableContent.currentProcess
            guard let target = content.windows.first(where: {
                $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid
            }) else { throw MotionFailure.missingOwnedWindow }
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration)
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard image.width == configuration.width, image.height == configuration.height,
                  let center = bitmap.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw MotionFailure.oracle("Opacity capture did not return actual window pixels")
            }
            let file = "opacity-" + item.name + ".png"
            let sha = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
            try png.write(to: output.appendingPathComponent(file), options: .atomic)
            let under = web.underPageBackgroundColor.usingColorSpace(.sRGB)
            let rootColor = web.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
            let opacityRecord: [String: Any] = ["case": item.name, "method": "SCScreenshotManager.desktopIndependentWindow",
                "computedStyles": computed, "centerRGBA": [center.redComponent, center.greenComponent, center.blueComponent, center.alphaComponent],
                "underPageRGBA": under.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? [],
                "rootLayerRGBA": rootColor.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? [],
                "nativeIsOpaque": web.isOpaque, "ownedProcessID": pid, "ownedWindowID": target.windowID,
                "width": image.width, "height": image.height, "sha256": sha,
                "contentScope": "currentProcess", "permissionsRequested": false,
                "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == beforePermission]
            try JSONSerialization.data(withJSONObject: opacityRecord, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("opacity-" + item.name + ".json"), options: .atomic)
            images.append(["file": file, "phase": "opacity-" + item.name, "sha256": sha])
        }
        let record: [String: Any] = ["checks": checks, "failures": failures, "geometrySamplingEnabled": geometrySamplingEnabled, "ownedProcessID": pid, "ownedWindowID": owned.windowID, "contentScope": "currentProcess", "permissionsRequested": false, "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == beforePermission, "events": events, "metrics": metrics, "frames": samples.map { ["phase": $0.phase, "presentationTime": $0.time, "pageEdge": $0.edge] as [String: Any] }, "images": images, "scope": "Hosted native source-built private BrowserUI, state-triggered hide/show. Not physical hardware, external input, Safari comparison or full-browser performance certification."]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("motion.json"), options: .atomic)
        print("SIDEBAR_MOTION_METRICS", String(data: try JSONSerialization.data(withJSONObject: metrics), encoding: .utf8)!)
        print("Sidebar compositor checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
