// THROWAWAY RESEARCH ONLY: one owned WK viewport, no BrowserUI integration.
import AppKit
import WebKit

@MainActor enum WKOldFrameProbe {
    private static var gate = FrameCaptureGate()
    static func capture(_ web: WKWebView, _ source: NSView, _ scope: FrameScope, _ rect: CGRect,
                        _ completion: @escaping @MainActor (CGImage?) -> Void) -> Bool {
        guard scope.capturePixels != nil, valid(web,source,scope,rect), let lease=gate.acquire() else { return false }
        let configuration=WKSnapshotConfiguration()
        configuration.rect=web.bounds;configuration.afterScreenUpdates=true
        web.takeSnapshot(with:configuration) { [weak web,weak source] bitmap,_ in
            var image:CGImage?
            if let web,let source,let bitmap,valid(web,source,scope,rect),bitmap.size==rect.size {
                var proposed=NSRect(origin:.zero,size:bitmap.size)
                if let cg=bitmap.cgImage(forProposedRect:&proposed,context:nil,hints:nil),
                   Double(cg.width)==(rect.width*scope.scale).rounded(),
                   Double(cg.height)==(rect.height*scope.scale).rounded() { image=cg }
            }
            // Only the actual completion frees a cancelled physical request.
            gate.release(lease)
            completion(image)
        }
        return true
    }
    private static func valid(_ web:WKWebView,_ source:NSView,_ scope:FrameScope,_ rect:CGRect)->Bool {
        guard let window=web.window else { return false }
        return source.window===window && web.superview===source && window.windowNumber==scope.windowID &&
            window.frame==scope.windowFrame && Double(window.backingScaleFactor)==scope.scale && window.isVisible &&
            window.isKeyWindow && window.attachedSheet==nil && !web.isHiddenOrHasHiddenAncestor && !source.isHiddenOrHasHiddenAncestor &&
            source.convert(source.bounds,to:nil)==rect && web.convert(web.bounds,to:nil)==rect &&
            [rect.minX,rect.minY,rect.width,rect.height].allSatisfy { ($0*scope.scale).isFinite && abs($0*scope.scale-($0*scope.scale).rounded())<0.00001 }
    }
}
