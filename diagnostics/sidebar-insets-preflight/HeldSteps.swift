#if ALCOVE_INSET_HELD_STEPS
import AppKit
import ScreenCaptureKit
import WebKit

enum HeldMode: String, Codable {
    case stationary, coupled
}

func heldHostTime() -> Double {
    CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
}

@MainActor final class HeldWebView: WKWebView {
    struct Write: Encodable {
        let operation: String
        let before: CGRect
        let requested: CGRect
        let after: CGRect
        let start: Double
        let end: Double
    }

    private(set) var writes: [Write] = []
    private(set) var droppedWrites = 0

    override func setFrameSize(_ newSize: NSSize) {
        let before = frame, start = heldHostTime()
        super.setFrameSize(newSize)
        if before.size != newSize {
            record(Write(operation: "size", before: before, requested: CGRect(origin: before.origin, size: newSize),
                         after: frame, start: start, end: heldHostTime()))
        }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let before = frame, start = heldHostTime()
        super.setFrameOrigin(newOrigin)
        if before.origin != newOrigin {
            record(Write(operation: "origin", before: before, requested: CGRect(origin: newOrigin, size: before.size),
                         after: frame, start: start, end: heldHostTime()))
        }
    }

    private func record(_ write: Write) {
        if writes.count < 64 { writes.append(write) } else { droppedWrites += 1 }
    }
}

struct HeldFrame {
    let pts: Double
    let callback: Double
    let stride: Int
    let bytes: Data

    func image(width: Int, height: Int) -> CGImage? {
        let format = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let provider = CGDataProvider(data: bytes as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                       space: space, bitmapInfo: format, provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}

final class HeldCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "alcove.held-inset.capture")
    private let lock = NSLock()
    private let width: Int
    private let height: Int
    private var frames: [HeldFrame] = []
    private var invalidComplete = 0
    private var otherStatuses: [Int: Int] = [:]
    private var errors: [String] = []
    // 96 full 1000 x 650 buffers, at most 256 MiB with row padding.
    private let frameLimit = 96

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { errors.append(error.localizedDescription) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let callback = heldHostTime()
        lock.withLock {
            let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
            let status = attachments?.first?[.status] as? Int ?? -1
            guard status == SCFrameStatus.complete.rawValue else {
                otherStatuses[status, default: 0] += 1
                if status < 0 { invalidComplete += 1 }
                return
            }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            guard frameLimit > frames.count, pts.isFinite, pts > (frames.last?.pts ?? 0), callback >= pts,
                  let pixels = CMSampleBufferGetImageBuffer(buffer),
                  CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetWidth(pixels) == width, CVPixelBufferGetHeight(pixels) == height,
                  CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
                invalidComplete += 1
                return
            }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            guard let address = CVPixelBufferGetBaseAddress(pixels), (width * 4...4160).contains(stride) else {
                invalidComplete += 1
                return
            }
            frames.append(HeldFrame(pts: pts, callback: callback, stride: stride,
                                    bytes: Data(bytes: address, count: stride * height)))
        }
    }

    func result() -> (frames: [HeldFrame], invalidComplete: Int, otherStatuses: [Int: Int], errors: [String]) {
        queue.sync { lock.withLock { (frames, invalidComplete, otherStatuses, errors) } }
    }
}

enum HeldPalette {
    typealias RGB = (Int, Int, Int)
    static let nativeLeft: RGB = (252, 238, 134)
    static let nativeTop: RGB = (169, 110, 239)
    static let pulses: [RGB] = [(130, 65, 209), (208, 65, 139)]
    static let anchors: [RGB] = [(28, 125, 251), (243, 227, 27), (236, 36, 45), (20, 214, 246)]
    static let badges: [RGB] = [(211, 47, 68), (197, 90, 36), (98, 35, 188), (108, 138, 52)]

    static func paint(_ view: NSView, _ rgb: RGB) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(srgbRed: Double(rgb.0) / 255, green: Double(rgb.1) / 255,
                                             blue: Double(rgb.2) / 255, alpha: 1).cgColor
    }
}

struct HeldPixels: Codable {
    let left: Int?
    let top: Int?
    let pulse: Int?
    let wide: Bool?
    let short: Bool?
    let anchors: [[Int]]

    init(_ image: NSBitmapImageRep) {
        let alphaFirst = image.hasAlpha && image.bitmapFormat.contains(.alphaFirst)
        let colorStart = alphaFirst ? 1 : 0
        let alpha = alphaFirst ? 0 : 3
        var components = Array(repeating: 0, count: image.samplesPerPixel)
        func sample(_ x: Int, _ y: Int) -> Bool {
            image.getPixel(&components, atX: x, y: y)
            return !image.hasAlpha || components[alpha] == 255
        }
        func matches(_ rgb: HeldPalette.RGB) -> Bool {
            abs(components[colorStart] - rgb.0) <= 14 &&
                abs(components[colorStart + 1] - rgb.1) <= 14 &&
                abs(components[colorStart + 2] - rgb.2) <= 14
        }
        left = (0..<image.pixelsWide).last(where: { sample($0, 334) && matches(HeldPalette.nativeLeft) }).map { $0 + 1 }
        top = (0..<80).last(where: { sample(920, $0) && matches(HeldPalette.nativeTop) }).map { $0 + 1 }
        pulse = sample(506, 4) ? HeldPalette.pulses.firstIndex(where: matches) : nil

        var boxes = Array(repeating: [image.pixelsWide, image.pixelsHigh, -1, -1, 0], count: 4)
        var badgeCounts = [0, 0, 0, 0]
        for y in 0..<image.pixelsHigh where y < 90 || y >= 455 {
            for x in 0..<image.pixelsWide where sample(x, y) {
                let candidates = y < 90 ? 0..<2 : 2..<4
                if let index = candidates.first(where: { matches(HeldPalette.anchors[$0]) }) {
                    boxes[index][0] = min(boxes[index][0], x)
                    boxes[index][1] = min(boxes[index][1], y)
                    boxes[index][2] = max(boxes[index][2], x)
                    boxes[index][3] = max(boxes[index][3], y)
                    boxes[index][4] += 1
                }
                if x >= 475, (455..<590).contains(y),
                   let index = HeldPalette.badges.indices.first(where: { matches(HeldPalette.badges[$0]) }) {
                    badgeCounts[index] += 1
                }
            }
        }
        anchors = boxes
        func variant(_ first: Int, _ second: Int) -> Bool? {
            if badgeCounts[first] >= 36 && badgeCounts[second] == 0 { return false }
            if badgeCounts[second] >= 36 && badgeCounts[first] == 0 { return true }
            return nil
        }
        wide = variant(0, 1)
        short = variant(2, 3)
    }

}

let heldMarkup = #"""
<style>
.held { position:fixed; pointer-events:none; z-index:2; width:14px; height:14px; }
#held-nw { top:12px;left:12px;background:#1c7dfb }
#held-ne { top:12px;right:12px;background:#f3e31b }
#held-sw { bottom:12px;left:12px;background:#ec242d }
#held-se { bottom:12px;right:12px;background:#14d6f6 }
.held-badge { position:fixed; pointer-events:none; z-index:2; bottom:86px; width:18px; height:18px; }
#held-width { right:72px; background:#d32f44 }
#held-height { right:102px; background:#6223bc }
@media (min-width:800px) { #held-width { background:#c55a24 } }
@media (max-height:626px) { #held-height { background:#6c8a34 } }
</style>
<i class="held" id="held-nw"></i><i class="held" id="held-ne"></i>
<i class="held" id="held-sw"></i><i class="held" id="held-se"></i>
<i class="held-badge" id="held-width"></i><i class="held-badge" id="held-height"></i>
<script>
const heldSamples=[];
let heldDropped=0, heldRAF;
function heldSample() {
    const started=performance.now(), c=document.documentElement, v=visualViewport;
    const row={started,inner:[innerWidth,innerHeight],client:[c.clientWidth,c.clientHeight],
               visual:[v.width,v.height,v.offsetLeft,v.offsetTop,v.scale],scroll:[scrollX,scrollY],
               token,draft:document.querySelector('#draft').value,finished:performance.now()};
    if(heldSamples.length<900) heldSamples.push(row); else heldDropped++;
    heldRAF=requestAnimationFrame(heldSample);
}
heldRAF=requestAnimationFrame(heldSample);
</script>
"""#
#endif
