// THROWAWAY RESEARCH: exact owned WebKit viewport, one physical request.
import AppKit
import WebKit

@MainActor enum WKOldFrameProbe {
    private static var gate = FrameCaptureGate()

    static func capture(_ web: WKWebView, _ source: NSView, _ scope: FrameScope, _ rect: CGRect,
                        _ completion: @escaping @MainActor (CGImage?) -> Void) -> Bool {
        let parentRect = source.convert(source.bounds, to: nil)
        guard valid(web, source, scope, rect, parentRect), let lease = gate.acquire() else { return false }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = web.bounds
        configuration.afterScreenUpdates = true
        web.takeSnapshot(with: configuration) { [weak web, weak source] bitmap, _ in
            var image: CGImage?
            if let web, let source, let bitmap,
               valid(web, source, scope, rect, parentRect), bitmap.size == rect.size {
                var proposed = NSRect(origin: .zero, size: bitmap.size)
                if let cg = bitmap.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
                   Double(cg.width) == (rect.width * scope.scale).rounded(),
                   Double(cg.height) == (rect.height * scope.scale).rounded() { image = cg }
            }
            // A cancellation does not free a physical request. Only this reply can.
            gate.release(lease)
            completion(image)
        }
        return true
    }

    private static func valid(_ web: WKWebView, _ source: NSView, _ scope: FrameScope,
                              _ rect: CGRect, _ parentRect: CGRect) -> Bool {
        guard scope.capturePixels != nil, scope.contains(rect), let window = web.window else { return false }
        return source.window === window && web.superview === source && window.windowNumber == scope.windowID &&
            window.frame == scope.windowFrame && Double(window.backingScaleFactor) == scope.scale &&
            window.isVisible && window.isKeyWindow && window.attachedSheet == nil &&
            !web.isHiddenOrHasHiddenAncestor && !source.isHiddenOrHasHiddenAncestor &&
            source.convert(source.bounds, to: nil) == parentRect && parentRect.contains(rect) &&
            web.convert(web.bounds, to: nil) == rect &&
            [rect.minX, rect.minY, rect.width, rect.height].allSatisfy {
                ($0 * scope.scale).isFinite && abs($0 * scope.scale - ($0 * scope.scale).rounded()) < 0.00001
            }
    }
}
