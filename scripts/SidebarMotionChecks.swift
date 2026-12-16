import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreImage
import CryptoKit
import QuartzCore
import BrowserCore

enum MotionFailure: Error { case missingWindow, timeout(String), missingOwnedWindow, oracle(String) }

@MainActor private final class MotionFrameSizeTrace {
    private struct Sample: Encodable {
        let startedHostTime: Double
        let completedHostTime: Double
        let previousWidth: CGFloat
        let previousHeight: CGFloat
        let requestedWidth: CGFloat
        let requestedHeight: CGFloat
        let actualWidth: CGFloat
        let actualHeight: CGFloat
    }

    private let limit = 600
    private var samples: [Sample] = []
    private var dropped = 0

    init() { samples.reserveCapacity(limit) }

    func record(previous: NSSize, requested: NSSize, actual: NSSize, started: Double, completed: Double) {
        guard samples.count < limit else { dropped += 1; return }
        samples.append(Sample(startedHostTime: started, completedHostTime: completed,
                              previousWidth: previous.width, previousHeight: previous.height,
                              requestedWidth: requested.width, requestedHeight: requested.height,
                              actualWidth: actual.width, actualHeight: actual.height))
    }

    func write(to output: URL, pid: Int32, windowID: CGWindowID, name: String = "native-frame-size.json") throws {
        struct Report: Encodable {
            let ownedProcessID: Int32
            let ownedWindowID: CGWindowID
            let dropped: Int
            let samples: [Sample]
        }
        let report = Report(ownedProcessID: pid, ownedWindowID: windowID, dropped: dropped,
                            samples: samples.sorted { $0.startedHostTime < $1.startedHostTime })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent(name), options: .atomic)
    }
}

// Diagnostic reads only: no layout, display, transaction or frame assignments.
// The compositor timestamp labels the frame that queued this later AppKit read;
// readStarted/readCompleted bound its delivery delay rather than claiming simultaneity.
@MainActor private final class MotionGeometryTrace {
    private(set) var records: [[String: Any]] = []
    private func transform(_ value: CATransform3D) -> [CGFloat] {
        [value.m11, value.m12, value.m13, value.m14, value.m21, value.m22, value.m23, value.m24,
         value.m31, value.m32, value.m33, value.m34, value.m41, value.m42, value.m43, value.m44]
    }
    private func layerGeometry(_ layer: CALayer) -> [String: Any] {
        ["class": String(describing: type(of: layer)), "frame": NSStringFromRect(layer.frame),
         "bounds": NSStringFromRect(layer.bounds), "position": NSStringFromPoint(layer.position),
         "anchorPoint": NSStringFromPoint(layer.anchorPoint), "transform": transform(layer.transform),
         "sublayerTransform": transform(layer.sublayerTransform), "contentsRect": NSStringFromRect(layer.contentsRect),
         "contentsScale": layer.contentsScale, "contentsGravity": layer.contentsGravity.rawValue,
         "geometryFlipped": layer.isGeometryFlipped, "masksToBounds": layer.masksToBounds,
         "opacity": layer.opacity, "animationKeys": layer.animationKeys() ?? []]
    }
    func record(web: WKWebView, window: NSWindow, phase: String, presentationTime: Double, enqueued: Double) {
        guard records.count < 600 else { return }
        let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        var views: [[String: Any]] = []
        var ancestor: NSView? = web
        while let view = ancestor, views.count < 12 {
            var entry: [String: Any] = ["class": String(describing: type(of: view)),
                "frame": NSStringFromRect(view.frame), "bounds": NSStringFromRect(view.bounds),
                "windowRect": NSStringFromRect(view.convert(view.bounds, to: nil)), "flipped": view.isFlipped]
            if let layer = view.layer {
                entry["modelLayer"] = layerGeometry(layer)
                if let presentation = layer.presentation() { entry["presentationLayer"] = layerGeometry(presentation) }
            }
            views.append(entry)
            ancestor = view.superview
        }
        var layers: [[String: Any]] = []
        func visit(_ layer: CALayer, parent: Int?, depth: Int) {
            guard depth <= 4, layers.count < 64 else { return }
            let index = layers.count
            var entry = layerGeometry(layer)
            entry["index"] = index; entry["parent"] = parent.map { $0 as Any } ?? NSNull()
            if let presentation = layer.presentation() { entry["presentation"] = layerGeometry(presentation) }
            layers.append(entry)
            for child in layer.sublayers ?? [] { visit(child, parent: index, depth: depth + 1) }
        }
        if let layer = web.layer { visit(layer, parent: nil, depth: 0) }
        var record: [String: Any] = ["phase": phase, "compositorPresentationTime": presentationTime,
            "callbackEnqueuedHostTime": enqueued, "readStarted": started,
            "ownedProcessID": ProcessInfo.processInfo.processIdentifier, "ownedWindowID": window.windowNumber,
            "windowFrame": NSStringFromRect(window.frame), "contentLayoutRect": NSStringFromRect(window.contentLayoutRect),
            "backingScaleFactor": window.backingScaleFactor, "views": views, "webLayers": layers]
        record["readCompleted"] = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        records.append(record)
    }
}

#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
private final class PersistentMotionCapture: @unchecked Sendable {
    private struct PixelRect: Encodable {
        var left = -1, right = -1, top = -1, bottom = -1, count = 0

        mutating func add(x: Int, y: Int) {
            left = count == 0 ? x : min(left, x); right = max(right, x)
            top = count == 0 ? y : min(top, y); bottom = max(bottom, y)
            count += 1
        }
    }

    private struct Frame: Encodable {
        let phase: String
        let presentationTime: Double
        let width: Int
        let height: Int
        let legacyEdge: Int
        let banner: PixelRect
        let page: PixelRect
        let anchors: [PixelRect]
    }

    private struct Retained {
        let index: Int
        let pixels: CVPixelBuffer
    }

    static let frameLimit = 900
    static let imageLimit = 24
    static let anchorInset = 12
    static let anchorSize = 14
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var counts: [String: Int] = [:]
    private var retained: [String: Retained] = [:]
    private var loadRequested: Double?
    private var dropped = 0
    private var imageCopyFailures = 0
    private var sawFirstMarker = false
    private var scale = 0.6
    private var rightInset = Double(anchorInset)
    private var bottomInset = Double(anchorInset)

    func configure(windowWidth: CGFloat, rightInset: Double?, bottomInset: Double?) {
        lock.lock(); defer { lock.unlock() }
        scale = 600 / windowWidth
        if let rightInset { self.rightInset = rightInset }
        if let bottomInset { self.bottomInset = bottomInset }
    }

    func omitComplete() {
        lock.lock(); dropped += 1; lock.unlock()
    }

    func markLoadRequested(_ time: Double) {
        lock.lock(); loadRequested = time; lock.unlock()
    }

    func hasBlank() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return retained["blank"] != nil
    }

    // Called on the serial capture queue while the SDK's BGRA buffer is locked.
    // The native indigo notice spans the aperture independently of the page.
    // Rulers avoid all three original scans used for legacy marker acceptance.
    func scan(_ pixels: CVPixelBuffer, phase: String, time: Double, edge: Int, pageRight: Int, pageBottom: Int) {
        lock.lock()
        let load = loadRequested
        lock.unlock()
        let phase = load.map { time < $0 ? "before-load" : phase == "idle" ? "first-paint" : phase } ?? "before-load"
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else {
            lock.lock(); dropped += 1; lock.unlock()
            return
        }
        func pageColor(_ p: Int) -> Bool {
            base[p + 1] > 170 && base[p + 2] < 80 && base[p] > 70 && base[p] < 160
        }
        func bannerColor(_ p: Int) -> Bool {
            base[p] > 200 && base[p + 2] > 65 && base[p + 2] < 150 && base[p + 1] > 65 && base[p + 1] < 150
        }
        // Select the lowest near-full indigo row. The rounded outer corners
        // and text inside the notice cannot define a competing wide aperture.
        var banner = PixelRect()
        for y in 5..<min(80, height) {
            var row = PixelRect()
            for x in 0..<width where bannerColor(y * stride + x * 4) { row.add(x: x, y: y) }
            if row.count >= width / 2 && row.count * 10 >= (row.right - row.left + 1) * 9 { banner = row }
        }
        var page = PixelRect()
        if edge >= 0 && pageRight >= edge && pageBottom >= 0 {
            let column = (edge + pageRight) / 2
            if let top = (0..<height).first(where: { pageColor($0 * stride + column * 4) }) {
                page = PixelRect(left: edge, right: pageRight, top: top, bottom: pageBottom, count: 1)
            }
        }
        var anchors = [PixelRect](repeating: PixelRect(), count: 4)
        let split = height / 2
        for y in (0..<height) where y < min(110, split) || y >= max(split, height - 64) {
            for x in 0..<width {
                let p = y * stride + x * 4
                let b = base[p], g = base[p + 1], r = base[p + 2]
                if y < split {
                    if b > 220 && (100...152).contains(g) && r < 50 { anchors[0].add(x: x, y: y) }
                    if r > 220 && g > 204 && b < 50 { anchors[1].add(x: x, y: y) }
                } else {
                    if r > 210 && g < 60 && b < 70 { anchors[2].add(x: x, y: y) }
                    if b > 220 && g > 180 && r < 65 { anchors[3].add(x: x, y: y) }
                }
            }
        }

        lock.lock(); defer { lock.unlock() }
        guard frames.count < Self.frameLimit else { dropped += 1; return }
        let frame = Frame(phase: phase, presentationTime: time, width: width, height: height,
                          legacyEdge: edge, banner: banner, page: page, anchors: anchors)
        let index = frames.count
        frames.append(frame)
        let count = counts[phase, default: 0]
        counts[phase] = count + 1
        let marked = anchors.contains { $0.count >= 8 }
        var category: String?
        if phase == "before-load", page.count == 0, !marked { category = "blank" }
        else if phase != "before-load", marked, !sawFirstMarker {
            sawFirstMarker = true
            category = "first-marker"
        } else if ["pinned-start", "hiding", "showing"].contains(phase) {
            if count == 0 { retain(phase + "-entry", pixels: pixels, index: index) }
            retain(phase + "-latest", pixels: pixels, index: index, replace: true)
            if !aligned(frame) && retained[phase + "-violation"] == nil { category = phase + "-violation" }
            else if [3, 7, 15, 29].contains(count) { category = phase + "-\(count)" }
        }
        if let category { retain(category, pixels: pixels, index: index) }
    }

    private func aligned(_ frame: Frame) -> Bool {
        let banner = frame.banner, page = frame.page
        let bottom = frame.height - 1 - Int((8 * scale).rounded())
        func near(_ first: Double, _ second: Double) -> Bool { abs(first - second) <= 2 }
        guard banner.count > 0, page.count > 0, near(Double(page.left), Double(banner.left)),
              near(Double(page.top), Double(banner.bottom + 1)), near(Double(page.right), Double(banner.right)),
              near(Double(page.bottom), Double(bottom)) else { return false }
        let inset = Double(Self.anchorInset) * scale, diameter = Double(Self.anchorSize) * scale
        return frame.anchors.enumerated().allSatisfy { index, anchor in
            let fromRight = index == 1 || index == 3, fromBottom = index >= 2
            let x = fromRight ? Double(banner.right) - rightInset * scale : Double(banner.left) + inset
            let y = fromBottom ? Double(bottom) - bottomInset * scale : Double(banner.bottom + 1) + inset
            return Double(anchor.count) >= diameter * diameter * 0.55 &&
                near(Double(fromRight ? anchor.right : anchor.left), x) && near(Double(fromBottom ? anchor.bottom : anchor.top), y) &&
                near(Double(anchor.right - anchor.left + 1), diameter) && near(Double(anchor.bottom - anchor.top + 1), diameter)
        }
    }

    // Keep the latest endpoint of each phase in one reusable owned buffer.
    private func retain(_ category: String, pixels: CVPixelBuffer, index: Int, replace: Bool = false) {
        var snapshot = retained[category]?.pixels
        if snapshot != nil, !replace { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        if snapshot == nil {
            guard retained.count < Self.imageLimit,
                  CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &snapshot) == kCVReturnSuccess else {
                imageCopyFailures += 1; return
            }
        }
        guard let snapshot, CVPixelBufferGetWidth(snapshot) == width, CVPixelBufferGetHeight(snapshot) == height,
              CVPixelBufferLockBaseAddress(snapshot, []) == kCVReturnSuccess else { imageCopyFailures += 1; return }
        defer { CVPixelBufferUnlockBaseAddress(snapshot, []) }
        guard let source = CVPixelBufferGetBaseAddress(pixels), let destination = CVPixelBufferGetBaseAddress(snapshot) else {
            imageCopyFailures += 1; return
        }
        let incomingStride = CVPixelBufferGetBytesPerRow(pixels), outgoingStride = CVPixelBufferGetBytesPerRow(snapshot)
        for row in 0..<height {
            memcpy(destination.advanced(by: row * outgoingStride), source.advanced(by: row * incomingStride), width * 4)
        }
        retained[category] = Retained(index: index, pixels: snapshot)
    }

    func report(to output: URL, context: CIContext) throws -> [String: Any] {
        lock.lock()
        let frames = self.frames, retained = self.retained, dropped = self.dropped, imageCopyFailures = self.imageCopyFailures
        lock.unlock()
        var images: [[String: Any]] = []
        for (category, sample) in retained.sorted(by: { $0.value.index < $1.value.index }) {
            let image = CIImage(cvPixelBuffer: sample.pixels)
            guard let cg = context.createCGImage(image, from: image.extent),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                throw MotionFailure.oracle("Companion PNG encoding failed for " + category)
            }
            let name = "persistent-\(category).png", frame = frames[sample.index]
            try png.write(to: output.appendingPathComponent(name), options: .atomic)
            images.append(["file": name, "category": category, "frameIndex": sample.index,
                "presentationTime": frame.presentationTime,
                "sha256": SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()])
        }
        return ["frameLimit": Self.frameLimit, "imageLimit": Self.imageLimit, "dropped": dropped,
            "imageCopyFailures": imageCopyFailures, "frames": try JSONSerialization.jsonObject(with: JSONEncoder().encode(frames)),
            "images": images]
    }
}

#endif

struct SidebarMotionPixels {
    let edge: Int
    let pageRight: Int
    let pageBottom: Int
    let headerRight: Int
    let rightMarker: Int
    let bottomMarker: Int

    static func scan(_ base: UnsafePointer<UInt8>?, width: Int, height: Int, stride: Int) -> Self {
        guard let base else {
            return Self(edge: -1, pageRight: -1, pageBottom: -1, headerRight: -1, rightMarker: -1, bottomMarker: -1)
        }
        var edge = -1
        var pageRight = -1, pageBottom = -1, headerRight = -1
        var rightMarker = -1, bottomMarker = -1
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
        return Self(edge: edge, pageRight: pageRight, pageBottom: pageBottom, headerRight: headerRight,
                    rightMarker: rightMarker, bottomMarker: bottomMarker)
    }
}
// End shared raw pixel scan.

final class MotionFrames: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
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
    private var frameObserver: (@Sendable (String, Double, Double) -> Void)?
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    private let persistentCapture: PersistentMotionCapture?
#endif
    private let streamTelemetryEnabled: Bool
    private static let sampleLimit = 600
    private var streamTelemetry: [SidebarRunLoopTelemetry.StreamFrame] = []
    private var omittedStreamFrames = 0
#if ALCOVE_DERIVED_SIDEBAR_MOTION
    struct Integrity: Encodable {
        let completeSeen: Int
        let accepted: Int
        let invalidComplete: Int
        let overflow: Int
        let retentionFailures: Int
    }
    private var completeSeen = 0
    private var invalidComplete = 0
    private var overflow = 0
    private var retentionFailures = 0

    func integrity() -> Integrity {
        lock.lock(); defer { lock.unlock() }
        return Integrity(completeSeen: completeSeen, accepted: samples.count, invalidComplete: invalidComplete,
                         overflow: overflow, retentionFailures: retentionFailures)
    }

    private func rejectComplete() {
        lock.lock(); invalidComplete += 1; lock.unlock()
    }
#endif

#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    fileprivate init(streamTelemetryEnabled: Bool, persistentCapture: PersistentMotionCapture? = nil) {
        self.persistentCapture = persistentCapture
        self.streamTelemetryEnabled = streamTelemetryEnabled
        super.init()
        if streamTelemetryEnabled { streamTelemetry.reserveCapacity(Self.sampleLimit) }
    }
#else
    init(streamTelemetryEnabled: Bool) {
        self.streamTelemetryEnabled = streamTelemetryEnabled
        super.init()
        if streamTelemetryEnabled { streamTelemetry.reserveCapacity(Self.sampleLimit) }
    }
#endif

    @MainActor func writeTelemetry(_ telemetry: SidebarRunLoopTelemetry, to output: URL, pid: Int32, windowID: CGWindowID) throws {
        lock.lock()
        let frames = streamTelemetry, omitted = omittedStreamFrames
        lock.unlock()
        try telemetry.write(to: output, pid: pid, windowID: windowID, streamFrameLimit: Self.sampleLimit,
                            streamFrames: frames, omittedStreamFrames: omitted)
    }

    func setPhase(_ name: String, at time: Double) { lock.lock(); phaseEvents.append((name, time)); lock.unlock() }
    func setFrameObserver(_ observer: @escaping @Sendable (String, Double, Double) -> Void) {
        lock.lock(); frameObserver = observer; lock.unlock()
    }
    func result() -> ([Sample], [String]) { lock.lock(); defer { lock.unlock() }; return (samples, errors) }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); errors.append(String(describing: error)); lock.unlock()
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let entered = streamTelemetryEnabled ? SidebarRunLoopTelemetry.hostTime() : nil
        guard type == .screen, CMSampleBufferIsValid(buffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
#if ALCOVE_DERIVED_SIDEBAR_MOTION
        lock.lock(); completeSeen += 1; lock.unlock()
#endif
        guard let pixels = CMSampleBufferGetImageBuffer(buffer),
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else {
#if ALCOVE_DERIVED_SIDEBAR_MOTION
            rejectComplete()
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            persistentCapture?.omitComplete()
#endif
            return
        }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
        guard time.isFinite, CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
#if ALCOVE_DERIVED_SIDEBAR_MOTION
            rejectComplete()
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            persistentCapture?.omitComplete()
#endif
            return
        }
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
#if ALCOVE_DERIVED_SIDEBAR_MOTION
        guard width == 600, height == 390, stride >= 4 * width, CVPixelBufferGetBaseAddress(pixels) != nil else {
            CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
            rejectComplete()
            return
        }
        var copied = false
#endif
        let measured = SidebarMotionPixels.scan(CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self),
                                                width: width, height: height, stride: stride)
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        persistentCapture?.scan(pixels, phase: phase, time: time, edge: measured.edge, pageRight: measured.pageRight, pageBottom: measured.pageBottom)
        if persistentCapture != nil, phase == "idle" {
            CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
            return  // Before the legacy phase stamp, consume only companion capacity.
        }
#endif
        // Copy selected pixels into our own buffer. Retaining SCStream's pool
        // buffers across frames could itself stall the stream being measured.
        var snapshot: CVPixelBuffer?
        if keep, CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &snapshot) == kCVReturnSuccess,
           let copy = snapshot, CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess {
            if let source = CVPixelBufferGetBaseAddress(pixels), let destination = CVPixelBufferGetBaseAddress(copy) {
                let destinationStride = CVPixelBufferGetBytesPerRow(copy)
                for y in 0..<height { memcpy(destination.advanced(by: y * destinationStride), source.advanced(by: y * stride), width * 4) }
#if ALCOVE_DERIVED_SIDEBAR_MOTION
                copied = true
#endif
            }
            CVPixelBufferUnlockBaseAddress(copy, [])
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        let pixelWorkCompleted = entered.map { _ in SidebarRunLoopTelemetry.hostTime() }
        lock.lock()
        let bottomInset = Int((Double(width) * 8.0 / 1000.0).rounded())
        let oracleIndex = samples.count
        let included = oracleIndex < Self.sampleLimit
        let observe = included ? frameObserver : nil
#if ALCOVE_DERIVED_SIDEBAR_MOTION
        if !included { overflow += 1 }
        if keep && !copied { retentionFailures += 1; snapshot = nil }
#endif
        if included {
            samples.append(Sample(phase: phase, time: time, edge: measured.edge, pageRight: measured.pageRight, pageBottom: measured.pageBottom,
                headerRight: measured.headerRight, rightGap: measured.headerRight - measured.pageRight,
                bottomGap: height - 1 - bottomInset - measured.pageBottom,
                rightMarker: measured.rightMarker, bottomMarker: measured.bottomMarker, width: width, height: height, pixels: snapshot))
        }
        lock.unlock()
        var geometryEnqueued: Double?
        if let observe {
            let enqueued = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            geometryEnqueued = enqueued
            observe(phase, time, enqueued)
        }
        if let entered, let pixelWorkCompleted {
            let completed = SidebarRunLoopTelemetry.hostTime()
            lock.lock()
            if included {
                streamTelemetry.append(.init(oracleIndex: oracleIndex, phase: phase, presentationTime: time,
                                             enteredHostTime: entered, pixelWorkCompletedHostTime: pixelWorkCompleted,
                                             geometryEnqueuedHostTime: geometryEnqueued, callbackWorkCompletedHostTime: completed))
            } else {
                omittedStreamFrames += 1
            }
            lock.unlock()
        }
    }
}

enum SidebarMotionScene {
    static let phases = [("pinned-start", true), ("hiding", false), ("showing", true)]
    static let preludeMilliseconds = 600
    static let holdMilliseconds = 850

    static let html = """
    <!doctype html><meta charset="utf-8"><title>Owned sidebar motion</title>
    <style>html,body{margin:0;min-height:3000px;background:#18cd78;font:18px system-ui}input{margin:24px}</style>
    <input id="draft" value="Initial"><script>window.motionToken=Date.now().toString(36)+Math.random().toString(36)</script>
    """

    static let markers = """
    (() => {
        const right = document.createElement('div');
        right.id = 'motionRightMarker';
        right.style.cssText = 'position:fixed;right:12px;top:35%;height:30%;width:8px;background:#ea2eac;z-index:10;pointer-events:none';
        const bottom = document.createElement('div');
        bottom.id = 'motionBottomMarker';
        bottom.style.cssText = 'position:fixed;bottom:12px;left:35%;width:30%;height:8px;background:#ff9900;z-index:10;pointer-events:none';
        document.body.append(right,bottom); return true;
    })()
    """

    static let dirtySeed = "document.querySelector('#draft').value='Actual unsaved draft';true"
    static let draftState = "({token:motionToken,draft:document.querySelector('#draft').value,dirty:document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue})"
    static let dirtyState = "document.querySelector('#draft').value!==document.querySelector('#draft').defaultValue"

    static let markerCalibration = """
    (() => {
        const c = document.documentElement;
        const r = document.getElementById('motionRightMarker').getBoundingClientRect();
        const b = document.getElementById('motionBottomMarker').getBoundingClientRect();
        return {innerWidth,innerHeight,clientWidth:c.clientWidth,clientHeight:c.clientHeight,
                scale:visualViewport.scale,right:r.right,rightWidth:r.width,bottom:b.bottom,bottomHeight:b.height};
    })()
    """
}

enum SidebarMotionPixelOracle {
    static func evaluate(samples: [MotionFrames.Sample], width: Int, height: Int, marked: Bool,
                         markerRightInset: Double, markerBottomInset: Double,
                         check: (Bool, String) -> Void) -> [[String: Any]] {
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
                let scale = Double(width) / 1000.0
                func rightAligned(_ frame: MotionFrames.Sample) -> Bool {
                    frame.headerRight >= 0 && frame.rightMarker >= 0 &&
                    abs(Double(frame.rightMarker) - (Double(frame.headerRight) - markerRightInset * scale)) <= 2
                }
                func bottomAligned(_ frame: MotionFrames.Sample) -> Bool {
                    frame.bottomMarker >= 0 &&
                    abs(Double(frame.bottomMarker) - (Double(height - 1) - (8 + markerBottomInset) * scale)) <= 2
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
        return metrics
    }
}
// End shared pixel verdict.

struct SidebarMotionCapture {
    let permissionBefore: Bool
    let pid: Int32
    let owned: SCWindow
    let configuration: SCStreamConfiguration
    let observer: MotionFrames
    let stream: SCStream
    let queue: DispatchQueue

    @available(macOS 15.4, *)
    @MainActor static func make(window: NSWindow, observer: MotionFrames) async throws -> SidebarMotionCapture {
        let permissionBefore = CGPreflightScreenCaptureAccess()
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let owned = content.windows.first(where: {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == pid
        }) else { throw MotionFailure.missingOwnedWindow }
        let configuration = SCStreamConfiguration()
        configuration.width = 600; configuration.height = Int(600 * owned.frame.height / owned.frame.width)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA; configuration.queueDepth = 8
        configuration.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration, delegate: observer)
        let queue = DispatchQueue(label: "dev.alcove.owned-sidebar-motion")
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: queue)
        return SidebarMotionCapture(permissionBefore: permissionBefore, pid: pid, owned: owned, configuration: configuration,
                            observer: observer, stream: stream, queue: queue)
    }
}

enum SidebarMotionEvidence {
    static func retainedImages(_ samples: [MotionFrames.Sample], context: CIContext, output: URL) throws -> [[String: Any]] {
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
        return images
    }

    static func paintFrames(_ samples: [MotionFrames.Sample]) -> [[String: Any]] {
        return samples.map { ["phase": $0.phase, "presentationTime": $0.time, "left": $0.edge,
            "right": $0.pageRight, "bottom": $0.pageBottom, "headerRight": $0.headerRight,
            "rightGap": $0.rightGap, "bottomGap": $0.bottomGap,
            "rightMarker": $0.rightMarker, "bottomMarker": $0.bottomMarker,
            "width": $0.width, "height": $0.height] as [String: Any] }
    }
}

#if !ALCOVE_DERIVED_SIDEBAR_MOTION
@main struct SidebarMotionChecks {
    @MainActor static func main() {
#if ALCOVE_SIDEBAR_INSET_MOTION || ALCOVE_SIDEBAR_PERSISTENT_INSETS
        guard CaptureRuntime.qualified() else {
            print("Refusing the inset-motion diagnostic outside the qualified disposable runner")
            exit(78)
        }
#endif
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
        let window: NSWindow
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        let persistentMode = ProcessInfo.processInfo.environment["ALCOVE_MOTION_PERSISTENT_VIEWPORT"]
        let usePersistentComparison = persistentMode == "control" || persistentMode == "candidate"
        let persistent = persistentMode == "candidate" ? SidebarPersistentInsetExperiment(store: store, tabID: id, web: web) : nil
        let persistentCapture = usePersistentComparison ? PersistentMotionCapture() : nil
        var auxiliaryErrors: [String: String] = [:]
        var persistentEpoch: [String: Any] = [:]
        var persistentEndpoints: [[String: Any]] = []
        func recordPersistentStartupFailure(_ error: Error, stage: String, window: NSWindow? = nil) {
            var failed = persistentEpoch
            failed["schema"] = 1
            failed["comparisonMode"] = persistentMode
            failed["ownedProcessID"] = ProcessInfo.processInfo.processIdentifier
            failed["ownedWindowID"] = window?.windowNumber
            failed["startupFailure"] = ["phase": stage, "hostTime": SidebarRunLoopTelemetry.hostTime(),
                                           "reason": String(describing: error)]
            if let persistent, let data = try? JSONEncoder().encode(persistent.receipt()) {
                failed["install"] = try? JSONSerialization.jsonObject(with: data)
            }
            if let data = try? JSONSerialization.data(withJSONObject: failed, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("persistent-viewport.json"), options: .atomic)
            }
        }
        let persistentSetterTrace = usePersistentComparison ? MotionFrameSizeTrace() : nil
        let persistentTraceAvailable = web is SplitDropWebView
        if let persistentSetterTrace, let motionWeb = web as? SplitDropWebView {
            motionWeb.observeMotionFrameSize = { [weak motionWeb] previous, requested, started, completed in
                guard let motionWeb else { return }
                persistentSetterTrace.record(previous: previous, requested: requested, actual: motionWeb.frame.size,
                                             started: started, completed: completed)
            }
        }
        let persistentSetterObserver = (web as? SplitDropWebView)?.observeMotionFrameSize
        defer { (web as? SplitDropWebView)?.observeMotionFrameSize = nil }
        if let persistent {
            do {
                window = try app.openPrimary(owner, activate: false, sidebarPersistentInsets: persistent,
                                             contentSize: NSSize(width: 1000, height: 650))
            } catch {
                recordPersistentStartupFailure(error, stage: "primary-window")
                throw error
            }
        } else {
            app.openPrimary(owner)
            guard let opened = app.primaryOwners.first(where: { $0.value === owner })?.key else { throw MotionFailure.missingWindow }
            window = opened
        }
#else
        app.openPrimary(owner)
        guard let opened = app.primaryOwners.first(where: { $0.value === owner })?.key else { throw MotionFailure.missingWindow }
        window = opened
#endif
        defer {
            window.performClose(nil); window.contentView = nil; window.close()
            owner.shutdown(); store.shutdown(); try? FileManager.default.removeItem(at: root)
            if let previousWidth { UserDefaults.standard.set(previousWidth, forKey: "sidebarWidth") }
            else { UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
        }
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if persistent == nil { window.setContentSize(NSSize(width: 1000, height: 650)) }
        window.contentView?.layoutSubtreeIfNeeded()
        if let persistent {
            do {
                try await eventually("persistent mount before marker load") {
                    persistent.prepareInitialMount(in: window) && persistent.isInstalled(in: window)
                }
            } catch {
                recordPersistentStartupFailure(error, stage: "hidden-mount", window: window)
                throw error
            }
        }
        window.makeKeyAndOrderFront(nil)
#else
        window.setContentSize(NSSize(width: 1000, height: 650)); window.makeKeyAndOrderFront(nil)
#endif
        NSApp.activate(ignoringOtherApps: true)
        let runLoopTelemetryEnabled = ProcessInfo.processInfo.environment["ALCOVE_MOTION_RUNLOOP_TRACE"] == "1"
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        var companionHTML = ""
        var earlyCapture: SidebarMotionCapture?
        var earlyCaptureStarted = false
        defer {
            if earlyCaptureStarted, let earlyCapture {
                Task { try? await earlyCapture.stream.stopCapture() }
            }
        }
        if let persistentCapture {
            do {
                let collector = MotionFrames(streamTelemetryEnabled: runLoopTelemetryEnabled, persistentCapture: persistentCapture)
                let capture = try await SidebarMotionCapture.make(window: window, observer: collector)
                earlyCapture = capture
                persistentCapture.configure(windowWidth: capture.owned.frame.width,
                    rightInset: ProcessInfo.processInfo.environment["ALCOVE_MOTION_PERSISTENT_RIGHT_INSET"].flatMap(Double.init),
                    bottomInset: ProcessInfo.processInfo.environment["ALCOVE_MOTION_PERSISTENT_BOTTOM_INSET"].flatMap(Double.init))
                try await capture.stream.startCapture()
                earlyCaptureStarted = true
                persistentEpoch["captureAcknowledgedHostTime"] = SidebarRunLoopTelemetry.hostTime()
                try await eventually("marker-free complete buffer before load") { persistentCapture.hasBlank() }
                if let observation = persistentGeometry(web: web, window: window, experiment: persistent, phase: "before-load") {
                    persistentEndpoints.append(observation)
                }
                companionHTML = persistentDocumentMarkup
                let requested = SidebarRunLoopTelemetry.hostTime()
                persistentEpoch["loadRequestedHostTime"] = requested
                persistentCapture.markLoadRequested(requested)
            } catch {
                recordPersistentStartupFailure(error, stage: "early-owned-capture", window: window)
                if earlyCaptureStarted, let earlyCapture {
                    try? await earlyCapture.stream.stopCapture()
                    earlyCaptureStarted = false
                }
                throw error
            }
        }
#else
        let companionHTML = ""
#endif
        let legacyHTML = SidebarMotionScene.html
        web.loadHTMLString(companionHTML.isEmpty ? legacyHTML : legacyHTML + "\n" + companionHTML, baseURL: nil)
        try await eventually("owned document") {
            guard !web.isLoading, web.window === window else { return false }
            return (try? await web.evaluateJavaScript("!!document.querySelector('#draft')")) as? Bool == true
        }
        _ = try await web.evaluateJavaScript(SidebarMotionScene.dirtySeed)
        let identity = store.documentIdentity(for: web), token = try await web.evaluateJavaScript("motionToken") as? String
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if let persistent { persistentEpoch["documentBound"] = persistent.bindDocument(identity, in: window) }
#endif
        let marked = ProcessInfo.processInfo.environment["ALCOVE_MOTION_MARKERS"] == "1"
#if ALCOVE_SIDEBAR_INSET_MOTION
        let insetMotionRequested = ProcessInfo.processInfo.environment["ALCOVE_MOTION_OBSCURED_INSETS"] == "1"
        if insetMotionRequested && !marked { throw MotionFailure.oracle("Inset motion requires the original marked-page oracle") }
        var insetBaseline: (fixedSize: NSSize, pinnedWidth: CGFloat)?
        var insetExperiment: SidebarInsetMotionExperiment?
        var insetReceipts: [SidebarInsetMotionExperiment.Receipt] = []
        defer { insetExperiment?.stop("fixture-teardown") }
#endif
        let compositorGeometryEnabled = ProcessInfo.processInfo.environment["ALCOVE_MOTION_GEOMETRY"] == "frames"
        let documentGeometryEnabled = compositorGeometryEnabled || ProcessInfo.processInfo.environment["ALCOVE_MOTION_DOCUMENT_GEOMETRY"] == "1"
        let frameSizeTraceEnabled = ProcessInfo.processInfo.environment["ALCOVE_MOTION_FRAME_SIZE_TRACE"] == "1"
        let motionWeb = web as? SplitDropWebView
        let frameSizeTraceAvailable = marked && documentGeometryEnabled && motionWeb != nil
#if !ALCOVE_SIDEBAR_PERSISTENT_INSETS
        var auxiliaryErrors: [String: String] = [:]
#endif
        if frameSizeTraceEnabled && !frameSizeTraceAvailable {
            auxiliaryErrors["native-frame-size.json"] = "Frame setter timing needs the marked motion fixture and its clock calibration"
        }
        var documentGeometryClock: [String: Any] = [:]
        var documentGeometry: [String: Any] = [:]
        var markerRightInset = 12.0, markerBottomInset = 12.0
        if marked {
            _ = try await web.evaluateJavaScript(SidebarMotionScene.markers)
            guard web.pageZoom == 1, web.magnification == 1,
                  let calibration = try await web.evaluateJavaScript(SidebarMotionScene.markerCalibration) as? [String: Any],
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
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            if persistentMode == "control", let earlyCapture {
                persistentCapture?.configure(windowWidth: earlyCapture.owned.frame.width, rightInset: markerRightInset, bottomInset: markerBottomInset)
            }
#endif
            var record = calibration
            record["pageZoom"] = web.pageZoom; record["magnification"] = web.magnification
            record["expectedRightCSSInsetWithScrollbar"] = markerRightInset
            record["expectedBottomCSSInsetWithScrollbar"] = markerBottomInset
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("marker-calibration.json"), options: .atomic)
        }
        if documentGeometryEnabled {
            do {
                let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                let clock = try await web.evaluateJavaScript("""
                (() => {
                    const trace = {samples: [], request: 0};
                    window.__alcoveSidebarMotionTrace = trace;
                    const rect = id => {
                        const element = document.getElementById(id);
                        if (!element) return null;
                        const r = element.getBoundingClientRect();
                        return {x:r.x,y:r.y,width:r.width,height:r.height,right:r.right,bottom:r.bottom};
                    };
                    function sample(rafTime) {
                        trace.samples.push({rafTime,readTime:performance.now(),innerWidth,innerHeight,
                            clientWidth:document.documentElement.clientWidth,clientHeight:document.documentElement.clientHeight,
                            scrollX,scrollY,devicePixelRatio,viewportScale:visualViewport.scale,
                            right:rect('motionRightMarker'),bottom:rect('motionBottomMarker'),draft:rect('draft'),
                            readCompleted:performance.now()});
                        if (trace.samples.length < 600) trace.request = requestAnimationFrame(sample);
                    }
                    trace.request = requestAnimationFrame(sample);
                    return {performanceNow:performance.now(),timeOrigin:performance.timeOrigin,dateNow:Date.now()};
                })()
                """) as? [String: Any] ?? [:]
                documentGeometryClock = ["installHostStarted": started,
                    "installHostCompleted": CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())), "documentClock": clock]
            } catch {
                auxiliaryErrors["document-geometry.json"] = String(describing: error)
            }
        }
        check(window.isVisible && window.isKeyWindow, "Uses the actual shown production primary window")
        check(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && store.appearance.animationsEnabled, "Normal sidebar motion is enabled in the disposable process")
        let dirty = try await web.evaluateJavaScript(SidebarMotionScene.dirtyState) as? Bool
        check(token != nil && dirty == true, "Begins with a live document and genuinely dirty form")
        try await Task.sleep(for: .milliseconds(SidebarMotionScene.preludeMilliseconds))
        let capture: SidebarMotionCapture
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if let earlyCapture { capture = earlyCapture }
        else { capture = try await SidebarMotionCapture.make(window: window, observer: MotionFrames(streamTelemetryEnabled: runLoopTelemetryEnabled)) }
#else
        capture = try await SidebarMotionCapture.make(window: window, observer: MotionFrames(streamTelemetryEnabled: runLoopTelemetryEnabled))
#endif
        let beforePermission = capture.permissionBefore, owned = capture.owned, pid = capture.pid
        let configuration = capture.configuration, observer = capture.observer, stream = capture.stream, queue = capture.queue
        let runLoopTelemetry = runLoopTelemetryEnabled ? SidebarRunLoopTelemetry() : nil
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if earlyCapture != nil { runLoopTelemetry?.start() }
#endif
        let baselineTime = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        observer.setPhase("pinned-start", at: baselineTime)
        var events: [[String: Any]] = [["phase": "pinned-start", "hostTime": baselineTime, "targetPinned": true]]
        var nativeGeometry: [[String: Any]] = []
        let geometrySamplingEnabled = ProcessInfo.processInfo.environment["ALCOVE_MOTION_GEOMETRY"] != "off"
        let compositorGeometry = MotionGeometryTrace()
        let frameSizeTrace = frameSizeTraceEnabled && frameSizeTraceAvailable ? MotionFrameSizeTrace() : nil
        if let frameSizeTrace, let motionWeb {
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            let earlierTrace = motionWeb.observeMotionFrameSize
#endif
            motionWeb.observeMotionFrameSize = { [weak motionWeb, weak window] previous, requested, started, completed in
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
                earlierTrace?(previous, requested, started, completed)
#endif
                guard let motionWeb, let window, motionWeb.window === window else { return }
                frameSizeTrace.record(previous: previous, requested: requested, actual: motionWeb.frame.size,
                                      started: started, completed: completed)
            }
        }
        defer { motionWeb?.observeMotionFrameSize = nil }
        if compositorGeometryEnabled {
            observer.setFrameObserver { [weak web, weak window] phase, presentationTime, enqueued in
                Task { @MainActor in
                    guard let web, let window else { return }
                    compositorGeometry.record(web: web, window: window, phase: phase,
                                              presentationTime: presentationTime, enqueued: enqueued)
                }
            }
        }
        let geometryTask = Task { @MainActor in
            guard geometrySamplingEnabled && !compositorGeometryEnabled else { return }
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
        runLoopTelemetry?.start()
        defer { runLoopTelemetry?.stop() }
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if earlyCapture == nil { try await stream.startCapture() }
#else
        try await stream.startCapture()
#endif
        for (name, visible) in SidebarMotionScene.phases {
            if name != "pinned-start" {
                let time = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                observer.setPhase(name, at: time)
                events.append(["phase": name, "hostTime": time, "targetPinned": visible])
            }
#if ALCOVE_SIDEBAR_INSET_MOTION
            if insetMotionRequested, name != "pinned-start" {
                if let baseline = insetBaseline, let host = web.superview as? SplitDropWebHost,
                   host.sidebarInsetExperiment == nil,
                   let experiment = SidebarInsetMotionExperiment(host: host, web: web, window: window, phase: name,
                       fixedSize: baseline.fixedSize, targetWidth: visible ? baseline.pinnedWidth : baseline.fixedSize.width,
                       documentIsCurrent: { [weak web, weak store] in
                           guard let web, let store else { return false }
                           return store.acceptsNewRuntimeWork && store.selectedID == id && store.splitLayout == nil &&
                               !store.commandVisible && store.presentedPanel == nil && store.primaryPeekView == nil &&
                               store.documentIdentity(for: web) === identity
                       }) {
                    insetExperiment = experiment
                    host.sidebarInsetExperiment = experiment
                    experiment.arm()
                } else { auxiliaryErrors["inset-motion.json"] = "Could not attach the exact current page host for \(name)" }
            }
#endif
            store.sidebarVisible = visible
            try await Task.sleep(for: .milliseconds(SidebarMotionScene.holdMilliseconds))
            let rect = window.contentView?.convert(web.bounds, from: web) ?? .zero
            check(abs(rect.minX - (visible ? 268 : 8)) <= 1, "\(name) reaches the intended native page position")
            let state = try await web.evaluateJavaScript(SidebarMotionScene.draftState) as? [String: Any]
            check(store.documentIdentity(for: web) === identity && state?["token"] as? String == token && state?["draft"] as? String == "Actual unsaved draft" && state?["dirty"] as? Bool == true, "\(name) retains the original live document and unsaved draft")
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            if usePersistentComparison,
               var observation = persistentGeometry(web: web, window: window, experiment: persistent, phase: name) {
                observation["sameDocument"] = store.documentIdentity(for: web) === identity && state?["token"] as? String == token
                observation["originalDraft"] = state?["draft"] as? String == "Actual unsaved draft" && state?["dirty"] as? Bool == true
                persistentEndpoints.append(observation)
            }
#endif
#if ALCOVE_SIDEBAR_INSET_MOTION
            if insetMotionRequested, name == "pinned-start", let contentView = window.contentView {
                let width = rect.maxX - (contentView.bounds.minX + 8)
                if width.isFinite, width > rect.width, rect.height > 0 {
                    insetBaseline = (NSSize(width: width, height: rect.height), rect.width)
                }
            }
            if let experiment = insetExperiment {
                experiment.stop("original-phase-deadline")
                insetReceipts.append(experiment.receipt())
                insetExperiment = nil
            }
#endif
        }
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        motionWeb?.observeMotionFrameSize = persistentSetterObserver
#else
        motionWeb?.observeMotionFrameSize = nil
#endif
        try await stream.stopCapture()
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        earlyCaptureStarted = false
#endif
        geometryTask.cancel()
        await geometryTask.value
        queue.sync {}
        runLoopTelemetry?.stop()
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
        if documentGeometryEnabled, auxiliaryErrors["document-geometry.json"] == nil {
            do {
                let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                documentGeometry = try await web.evaluateJavaScript("""
                (() => {
                    const trace = window.__alcoveSidebarMotionTrace;
                    cancelAnimationFrame(trace.request);
                    return {samples:trace.samples,performanceNow:performance.now(),timeOrigin:performance.timeOrigin,dateNow:Date.now()};
                })()
                """) as? [String: Any] ?? [:]
                documentGeometryClock["collectHostStarted"] = started
                documentGeometryClock["collectHostCompleted"] = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            } catch {
                auxiliaryErrors["document-geometry.json"] = String(describing: error)
            }
        }
        guard !samples.isEmpty, samples.allSatisfy({ $0.width == configuration.width && $0.height == configuration.height }) else {
            throw MotionFailure.oracle("Actual captured buffer dimensions differ from the declared window scale")
        }
        check(errors.isEmpty, "Owned compositor stream stops without an asynchronous error")
        check(CGPreflightScreenCaptureAccess() == beforePermission, "Capture permission remains unchanged without requesting desktop access")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath: root.path), "Private animation measurement never requests a saved-data key or writes normal metadata")
        let metrics = SidebarMotionPixelOracle.evaluate(samples: samples, width: configuration.width,
            height: configuration.height, marked: marked, markerRightInset: markerRightInset,
            markerBottomInset: markerBottomInset, check: check)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var images = try SidebarMotionEvidence.retainedImages(samples, context: context, output: output)
        images.append(["file": "post-stream-restored.png", "phase": "post-stream-restored",
                       "presentationTime": settledReadEnd, "sha256": settledSHA])
        let paintFrames = SidebarMotionEvidence.paintFrames(samples)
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
        func writeAuxiliary(_ file: String, _ work: () throws -> Void) {
            do { try work() }
            catch { auxiliaryErrors[file] = String(describing: error) }
        }
        let paired = ProcessInfo.processInfo.environment["ALCOVE_MOTION_PAIRED"] == "1"
        if !paired || geometrySamplingEnabled {
            writeAuxiliary("native-geometry.json") {
                try JSONSerialization.data(withJSONObject: nativeGeometry, options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("native-geometry.json"), options: .atomic)
            }
        }
        if compositorGeometryEnabled {
            writeAuxiliary("compositor-geometry.json") {
                try JSONSerialization.data(withJSONObject: compositorGeometry.records, options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("compositor-geometry.json"), options: .atomic)
            }
        }
        if documentGeometryEnabled, auxiliaryErrors["document-geometry.json"] == nil {
            writeAuxiliary("document-geometry.json") {
                try JSONSerialization.data(withJSONObject: ["clock": documentGeometryClock, "trace": documentGeometry], options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("document-geometry.json"), options: .atomic)
            }
        }
        if let frameSizeTrace {
            writeAuxiliary("native-frame-size.json") { try frameSizeTrace.write(to: output, pid: pid, windowID: owned.windowID) }
        }
        if let runLoopTelemetry {
            writeAuxiliary("runloop-telemetry.json") {
                try observer.writeTelemetry(runLoopTelemetry, to: output, pid: pid, windowID: owned.windowID)
            }
        }
        var record: [String: Any] = ["checks": checks, "failures": failures, "geometrySamplingEnabled": geometrySamplingEnabled, "ownedProcessID": pid, "ownedWindowID": owned.windowID, "contentScope": "currentProcess", "permissionsRequested": false, "screenRecordingStateUnchanged": CGPreflightScreenCaptureAccess() == beforePermission, "events": events, "metrics": metrics, "frames": samples.map { ["phase": $0.phase, "presentationTime": $0.time, "pageEdge": $0.edge] as [String: Any] }, "images": images, "scope": "Hosted native source-built private BrowserUI, state-triggered hide/show. Not physical hardware, external input, Safari comparison or full-browser performance certification."]
#if ALCOVE_SIDEBAR_INSET_MOTION
        if insetMotionRequested {
            let inputRestored: Bool
            do { inputRestored = try await focusInsetMotionDraft(web: web, window: window, token: token) }
            catch { inputRestored = false; auxiliaryErrors["inset-motion.json"] = String(describing: error) }
            // Both handoffs must precede a retained compositor frame from the
            // same original phase, including for a run whose old oracle passes.
            let handoffsCaptured = insetReceipts.count == 2 && insetReceipts.allSatisfy { receipt in
                guard let finished = receipt.finished else { return false }
                return samples.contains { $0.phase == receipt.phase && $0.time >= finished && $0.pixels != nil }
            }
            record["insetMotionCompleted"] = insetReceipts.count == 2 && insetReceipts.allSatisfy(\.completed) &&
                handoffsCaptured && inputRestored && store.documentIdentity(for: web) === identity
            struct InsetEvidence: Encodable {
                let ownedProcessID: Int32
                let ownedWindowID: CGWindowID
                let phases: [SidebarInsetMotionExperiment.Receipt]
                let handoffsCaptured: Bool
                let inputRestored: Bool
            }
            writeAuxiliary("inset-motion.json") {
                let evidence = InsetEvidence(ownedProcessID: pid, ownedWindowID: owned.windowID, phases: insetReceipts,
                                             handoffsCaptured: handoffsCaptured, inputRestored: inputRestored)
                try JSONEncoder().encode(evidence).write(to: output.appendingPathComponent("inset-motion.json"), options: .atomic)
            }
        }
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if let persistentCapture {
            // Keep the original completed verdict if an auxiliary input or PNG
            // operation stalls. The process status remains independently bounded.
            try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("motion.json"), options: .atomic)
            writeAuxiliary("persistent-viewport.json") {
                persistentEpoch["comparisonMode"] = persistentMode
                persistentEpoch["ownedProcessID"] = pid
                persistentEpoch["ownedWindowID"] = owned.windowID
                persistentEpoch["screenRecordingStateUnchanged"] = CGPreflightScreenCaptureAccess() == beforePermission
                persistentEpoch["documentToken"] = token
                persistentEpoch["schema"] = 1
                persistentEpoch["streamErrors"] = errors
                persistentEpoch["persistentTraceAvailable"] = persistentTraceAvailable
                persistentEpoch["windowWidth"] = owned.frame.width
                persistentEpoch["windowHeight"] = owned.frame.height
                persistentEpoch["anchorInset"] = PersistentMotionCapture.anchorInset
                persistentEpoch["anchorSize"] = PersistentMotionCapture.anchorSize
                persistentEpoch["sameDocumentBeforeInput"] = store.documentIdentity(for: web) === identity
                persistentEpoch["relativeMarkerRightInset"] = markerRightInset
                persistentEpoch["relativeMarkerBottomInset"] = markerBottomInset
                persistentEpoch["geometry"] = persistentEndpoints
                persistentEpoch["capture"] = try persistentCapture.report(to: output, context: context)
                if let persistent {
                    persistentEpoch["install"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(persistent.receipt()))
                }
            }
            do {
                let document = try await persistentDocumentReceipt(web: web)
                persistentEpoch["document"] = document
                persistentEpoch["input"] = try await persistentInput(web: web, window: window, store: store,
                    experiment: persistent, documentIsCurrent: { store.documentIdentity(for: web) === identity }, token: token)
                persistentEpoch["sameDocumentAfterInput"] = store.documentIdentity(for: web) === identity
                if let persistent {
                    persistentEpoch["installAfterInput"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(persistent.receipt()))
                }
            } catch { persistentEpoch["inputError"] = String(describing: error) }
            persistentEpoch["traceCompletedHostTime"] = SidebarRunLoopTelemetry.hostTime()
            motionWeb?.observeMotionFrameSize = nil
            if let persistentSetterTrace {
                writeAuxiliary("persistent-frame-size.json") {
                    try persistentSetterTrace.write(to: output, pid: pid, windowID: owned.windowID,
                                                  name: "persistent-frame-size.json")
                }
            }
            writeAuxiliary("persistent-viewport.json") {
                try JSONSerialization.data(withJSONObject: persistentEpoch, options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("persistent-viewport.json"), options: .atomic)
            }
        }
#endif
        if !auxiliaryErrors.isEmpty { record["auxiliaryErrors"] = auxiliaryErrors }
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("motion.json"), options: .atomic)
        print("SIDEBAR_MOTION_METRICS", String(data: try JSONSerialization.data(withJSONObject: metrics), encoding: .utf8)!)
        print("Sidebar compositor checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    private static let persistentDocumentMarkup = #"""
    <style>
    .persistent-anchor{position:fixed;width:14px;height:14px;pointer-events:none;z-index:11}
    #persistent-nw{top:12px;left:12px;background:#1c7dfb}
    #persistent-ne{top:12px;right:12px;background:#f3e31b}
    #persistent-sw{bottom:12px;left:12px;background:#ec242d}
    #persistent-se{bottom:12px;right:12px;background:#14d6f6}
    #persistent-action{position:fixed;right:32px;bottom:32px;width:40px;height:28px;z-index:10}
    </style>
    <i class="persistent-anchor" id="persistent-nw"></i>
    <i class="persistent-anchor" id="persistent-ne"></i>
    <i class="persistent-anchor" id="persistent-sw"></i>
    <i class="persistent-anchor" id="persistent-se"></i>
    <button id="persistent-action" type="button">Test</button>
    <script>
    (() => {
        const draft = document.querySelector('#draft');
        const action = document.querySelector('#persistent-action');
        const trace = {samples:[], request:0, dropped:0, start:performance.now(),
                       clicks:0, pointerDowns:0, actions:0, drafts:0, keys:0, inputs:0};
        window.__alcovePersistentViewport = trace;
        document.addEventListener('pointerdown', e => { if (e.isTrusted) trace.pointerDowns++; });
        document.addEventListener('click', e => { if (e.isTrusted) trace.clicks++; });
        action.addEventListener('click', e => { if (e.isTrusted) trace.actions++; });
        draft.addEventListener('click', e => { if (e.isTrusted) trace.drafts++; });
        draft.addEventListener('keydown', e => { if (e.isTrusted) trace.keys++; });
        draft.addEventListener('input', e => { if (e.isTrusted) trace.inputs++; });
        const rect = id => {
            const r = document.getElementById(id).getBoundingClientRect();
            return [r.x,r.y,r.width,r.height];
        };
        function sample(rafTime) {
            if (trace.samples.length === 900) { trace.dropped++; return; }
            const v = visualViewport, c = document.documentElement;
            trace.samples.push({rafTime, readTime:performance.now(), innerWidth, innerHeight,
                clientWidth:c.clientWidth, clientHeight:c.clientHeight, scrollX, scrollY,
                viewport:[v.width,v.height,v.offsetLeft,v.offsetTop,v.scale],
                anchors:['persistent-nw','persistent-ne','persistent-sw','persistent-se'].map(rect),
                token:motionToken, readCompleted:performance.now()});
            trace.request = requestAnimationFrame(sample);
        }
        trace.request = requestAnimationFrame(sample);
    })();
    </script>
    """#

    @MainActor private static func persistentGeometry(web: WKWebView, window: NSWindow,
        experiment: SidebarPersistentInsetExperiment?, phase: String) -> [String: Any]? {
        let readStarted = SidebarRunLoopTelemetry.hostTime()
        guard web.window === window, let host = web.superview else { return nil }
        let insets = web.obscuredContentInsets
        let bounds = web.bounds
        let insetBounds = CGRect(x: bounds.minX + insets.left,
            y: bounds.minY + (web.isFlipped ? insets.top : insets.bottom),
            width: bounds.width - insets.left - insets.right, height: bounds.height - insets.top - insets.bottom)
        func rect(_ value: CGRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }
        var record: [String: Any] = ["phase": phase, "readStarted": readStarted, "windowID": window.windowNumber,
            "webIdentity": String(describing: ObjectIdentifier(web)), "hostIdentity": String(describing: ObjectIdentifier(host)),
            "hostBounds": rect(host.bounds), "hostVisible": rect(host.visibleRect),
            "hostWindowRect": rect(host.convert(host.bounds, to: nil)),
            "hostVisibleWindowRect": rect(host.convert(host.visibleRect, to: nil)),
            "webFrame": rect(web.frame), "webBounds": rect(bounds), "webWindowRect": rect(web.convert(bounds, to: nil)),
            "publicViewportWindowRect": rect(web.convert(insetBounds, to: nil)), "webFlipped": web.isFlipped,
            "publicInsets": [insets.top, insets.left, insets.bottom, insets.right],
            "installed": experiment?.isInstalled(in: window) ?? false, "hostClipsToBounds": host.clipsToBounds]
        if let placement = experiment?.viewport(in: window), let data = try? JSONEncoder().encode(placement) {
            record["placement"] = try? JSONSerialization.jsonObject(with: data)
        }
        record["readCompleted"] = SidebarRunLoopTelemetry.hostTime()
        return record
    }

    @MainActor private static func persistentDocumentReceipt(web: WKWebView) async throws -> [String: Any] {
        let started = SidebarRunLoopTelemetry.hostTime()
        guard var document = try await web.evaluateJavaScript("""
            (() => {
                const t = window.__alcovePersistentViewport;
                cancelAnimationFrame(t.request);
                return {samples:t.samples,dropped:t.dropped,start:t.start,performanceNow:performance.now(),timeOrigin:performance.timeOrigin};
            })()
            """) as? [String: Any] else { throw MotionFailure.oracle("Persistent document telemetry missing") }
        document["collectHostStarted"] = started
        document["collectHostCompleted"] = SidebarRunLoopTelemetry.hostTime()
        return document
    }

    @MainActor private static func persistentInput(web: WKWebView, window: NSWindow, store: BrowserStore,
        experiment: SidebarPersistentInsetExperiment?, documentIsCurrent: () -> Bool,
        token: String?) async throws -> [[String: Any]] {
        let selected = store.selectedID, presentation = store.presentationIdentity(for: web)
        var records: [[String: Any]] = []
        var eventNumber = 0
        let draft = "Actual unsaved draft"
        func state() async throws -> [String: Any] {
            guard let result = try await web.evaluateJavaScript("""
                (() => {
                    const t = window.__alcovePersistentViewport, d = document.querySelector('#draft');
                    return {token:motionToken,draft:d.value,dirty:d.value!==d.defaultValue,focused:document.activeElement===d,
                            selectionStart:d.selectionStart,selectionEnd:d.selectionEnd,clicks:t.clicks,pointerDowns:t.pointerDowns,
                            actions:t.actions,drafts:t.drafts,keys:t.keys,inputs:t.inputs};
                })()
                """) as? [String: Any] else { throw MotionFailure.oracle("Persistent native input state missing") }
            return result
        }
        func wait(_ condition: ([String: Any]) -> Bool) async throws -> [String: Any] {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(650))
            var observed = try await state()
            while !condition(observed), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                observed = try await state()
            }
            return observed
        }
        func click(_ point: NSPoint) throws {
            guard window.isKeyWindow, window.isVisible else { throw MotionFailure.oracle("Persistent input window lost focus") }
            eventNumber += 1
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: eventNumber, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                    throw MotionFailure.oracle("Could not create owned-window mouse event")
                }
                window.sendEvent(event)
            }
        }
        func key(_ text: String, code: UInt16) throws {
            guard window.isKeyWindow, window.isVisible,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
                throw MotionFailure.oracle("Could not create owned-window key event")
            }
            window.sendEvent(event)
        }
        func hit(_ point: NSPoint) -> NSView? {
            guard let content = window.contentView else { return nil }
            return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        }
        func belongsToWeb(_ view: NSView?) -> Bool {
            guard let view else { return false }
            return view === web || view.isDescendant(of: web)
        }
        func hitPath(_ view: NSView?) -> [String] {
            var current = view, path: [String] = []
            while let node = current, path.count < 12 {
                path.append(String(describing: type(of: node)))
                current = node.superview
            }
            return path
        }
        for (phase, pinned) in [("pinned", true), ("expanded", false), ("repinned", true)] {
            store.sidebarVisible = pinned
            try await Task.sleep(for: .milliseconds(850))
            guard let geometry = persistentGeometry(web: web, window: window, experiment: experiment, phase: phase),
                  let aperture = geometry["hostVisibleWindowRect"] as? [CGFloat], aperture.count == 4 else {
                throw MotionFailure.oracle("Persistent endpoint aperture missing for " + phase)
            }
            let viewport = CGRect(x: aperture[0], y: aperture[1], width: aperture[2], height: aperture[3])
            let raw = web.convert(web.bounds, to: nil)
            let draftPoint = NSPoint(x: viewport.minX + 55, y: viewport.maxY - 34)
            let actionPoint = NSPoint(x: viewport.maxX - 62, y: viewport.minY + 46)
            let blankPoint = NSPoint(x: viewport.midX, y: viewport.midY)
            // The gutter lies between the sidebar resize handle and the
            // pinned aperture. Expansion uses the existing private notice.
            let blockedPoint = pinned ? NSPoint(x: viewport.minX - 4, y: viewport.maxY - 100)
                                      : NSPoint(x: viewport.midX, y: viewport.maxY + 5)
            let blockedHit = hit(blockedPoint)
            let route = [draftPoint, actionPoint, blankPoint].allSatisfy { belongsToWeb(hit($0)) }
            var record: [String: Any] = ["phase": phase, "geometry": geometry,
                "rawContainsBlockedPoint": raw.contains(blockedPoint),
                "apertureExcludesBlockedPoint": !viewport.contains(blockedPoint),
                "blockedHitPath": hitPath(blockedHit), "blockedHitWeb": belongsToWeb(blockedHit), "positiveHitWeb": route,
                "points": [draftPoint, actionPoint, blankPoint, blockedPoint].map { [$0.x, $0.y] }]
            func count(_ name: String, _ values: [String: Any]) -> Int { values[name] as? Int ?? -1 }
            let start = try await state()
            record["start"] = start
            guard route, !belongsToWeb(blockedHit), !viewport.contains(blockedPoint), blockedHit != nil,
                  experiment == nil || (raw.contains(blockedPoint) && experiment?.isInstalled(in: window) == true),
                  documentIsCurrent(), start["token"] as? String == token, start["draft"] as? String == draft else {
                records.append(record); continue
            }
            try click(actionPoint)
            let action = try await wait { count("actions", $0) == count("actions", start) + 1 }
            try click(blankPoint)
            let beforeBlocked = try await wait {
                $0["focused"] as? Bool == false && count("clicks", $0) >= count("clicks", action) + 1
            }
            try click(blockedPoint)
            try await Task.sleep(for: .milliseconds(250))
            let afterBlocked = try await state()
            record["action"] = action
            record["beforeBlocked"] = beforeBlocked
            record["afterBlocked"] = afterBlocked
            record["stableNativeOwnerAfterBlocked"] = documentIsCurrent() && store.selectedID == selected &&
                web.window === window && store.presentationIdentity(for: web) === presentation &&
                store.sidebarVisible == pinned && store.presentedPanel == nil && store.splitLayout == nil
            try click(draftPoint)
            let focused = try await wait {
                $0["focused"] as? Bool == true && count("drafts", $0) == count("drafts", afterBlocked) + 1
            }
            record["focused"] = focused
            if focused["focused"] as? Bool == true, let selection = focused["selectionStart"] as? Int,
               focused["selectionEnd"] as? Int == selection, (0...draft.count).contains(selection) {
                try key("a", code: 0)
                var expected = draft
                expected.insert("a", at: expected.index(expected.startIndex, offsetBy: selection))
                let typed = try await wait { $0["draft"] as? String == expected }
                record["typed"] = typed
                record["expectedTypedDraft"] = expected
                if typed["draft"] as? String == expected {
                    try key("\u{7f}", code: 51)
                    record["restored"] = try await wait { $0["draft"] as? String == draft }
                }
            }
            record["sameDocument"] = documentIsCurrent() && web.window === window &&
                store.presentationIdentity(for: web) === presentation
            records.append(record)
        }
        return records
    }
#endif

#if ALCOVE_SIDEBAR_INSET_MOTION
    @MainActor private static func focusInsetMotionDraft(web: WKWebView, window: NSWindow, token: String?) async throws -> Bool {
        guard web.window === window, window.isKeyWindow, window.isVisible,
              NSEdgeInsetsEqual(web.obscuredContentInsets, .init()), web.fullscreenState == .notInFullscreen else { return false }
        guard (try await web.evaluateJavaScript("""
            (() => {
                const draft = document.querySelector('#draft');
                if (!draft || document.activeElement === draft) return false;
                window.__alcoveInsetTrustedClick = false;
                draft.addEventListener('click', event => { window.__alcoveInsetTrustedClick = event.isTrusted; }, {once:true});
                return true;
            })()
            """)) as? Bool == true else { return false }
        let point = web.convert(NSPoint(x: 55, y: web.isFlipped ? 34 : web.bounds.height - 34), to: nil)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0) else { return false }
            window.sendEvent(event)
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(650))
        while ContinuousClock.now < deadline, web.window === window {
            let state = try await web.evaluateJavaScript("({token:motionToken,draft:document.querySelector('#draft').value,focused:document.activeElement.id==='draft',trusted:window.__alcoveInsetTrustedClick})") as? [String: Any]
            if state?["focused"] as? Bool == true, state?["trusted"] as? Bool == true, state?["token"] as? String == token,
               state?["draft"] as? String == "Actual unsaved draft" { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
#endif
}
#endif
