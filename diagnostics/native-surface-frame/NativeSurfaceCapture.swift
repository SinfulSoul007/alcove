// THROWAWAY COMPILE-ONLY RESEARCH. Not wired to BrowserUI or a public app.
import AppKit
import ArdiaCore

/// Uses the pinned engine's rendered-surface copy API, never software DOM paint.
/// Completion is NOT an acknowledgement of window-server presentation.
@MainActor enum NativeSurfaceFrameProbe {
    private static var gate = FrameCaptureGate()
    typealias Scope = @MainActor () -> FrameScope?
    typealias Epoch = @MainActor () -> UUID

    static func capture(tab: ArdiaCoreTab, profile: ArdiaCoreProfile, owner: ArdiaCoreWindow,
                        source: NSView, scope: FrameScope, epoch: UUID, rect: CGRect,
                        current: @escaping Scope, currentEpoch: @escaping Epoch,
                        completion: @escaping @MainActor (CGImage?) -> Void) -> Bool {
        let parentRect = source.convert(source.bounds, to: nil)
        guard let view = valid(tab: tab, profile: profile, owner: owner, source: source,
                               scope: scope, epoch: epoch, rect: rect, parentRect: parentRect,
                               current: current, currentEpoch: currentEpoch),
              let lease = gate.acquire() else { return false }
        // This is the API's real physical timeout. Logical cancellation cannot
        // free the shared lease while the engine still owns its request.
        let pending = Pending(tab: tab, profile: profile, owner: owner, source: source, view: view,
                              scope: scope, epoch: epoch, rect: rect, parentRect: parentRect, lease: lease,
                              current: current, currentEpoch: currentEpoch, completion: completion)
        tab.copyPicture(0.04) { image in
            // Retain the CGImage through the actor hop. Native object getters,
            // shared gate and external completion are used only on MainActor.
            Task { @MainActor in pending.received(image) }
        }
        return true
    }

    @MainActor private final class Pending {
        weak var tab: ArdiaCoreTab?
        weak var profile: ArdiaCoreProfile?
        weak var owner: ArdiaCoreWindow?
        weak var source: NSView?
        weak var view: NSView?
        let scope: FrameScope, epoch: UUID, rect: CGRect, parentRect: CGRect, lease: FrameCaptureLease
        let current: Scope, currentEpoch: Epoch
        let completion: @MainActor (CGImage?) -> Void
        var finished = false
        init(tab: ArdiaCoreTab, profile: ArdiaCoreProfile, owner: ArdiaCoreWindow,
             source: NSView, view: NSView, scope: FrameScope, epoch: UUID, rect: CGRect,
             parentRect: CGRect, lease: FrameCaptureLease, current: @escaping Scope,
             currentEpoch: @escaping Epoch, completion: @escaping @MainActor (CGImage?) -> Void) {
            self.tab = tab; self.profile = profile; self.owner = owner; self.source = source; self.view = view
            self.scope = scope; self.epoch = epoch; self.rect = rect; self.parentRect = parentRect; self.lease = lease
            self.current = current; self.currentEpoch = currentEpoch; self.completion = completion
        }
        func received(_ image: CGImage?) {
            guard !finished else { return }; finished = true
            var accepted: CGImage?
            if let tab, let profile, let owner, let source, let view, let image,
               let currentView = valid(tab: tab, profile: profile, owner: owner, source: source,
                                       scope: scope, epoch: epoch, rect: rect, parentRect: parentRect,
                                       current: current, currentEpoch: currentEpoch), currentView === view,
               Double(image.width) == (rect.width * scope.scale).rounded(),
               Double(image.height) == (rect.height * scope.scale).rounded() {
                accepted = image
            }
            // No shared-state writes after calling external completion code.
            gate.release(lease)
            completion(accepted)
        }
    }

    private static func valid(tab: ArdiaCoreTab, profile: ArdiaCoreProfile, owner: ArdiaCoreWindow,
                              source: NSView, scope: FrameScope, epoch: UUID,
                              rect: CGRect, parentRect: CGRect,
                              current: Scope, currentEpoch: Epoch) -> NSView? {
        guard current() == scope, currentEpoch() == epoch, scope.capturePixels != nil,
              scope.contains(rect), !tab.closed, !profile.destroyed, tab.profile === profile,
              profile.offTheRecord == scope.isPrivate,
              owner.tabs(for: profile).contains(where: { $0 === tab }) else { return nil }
        let view = tab.view
        let window = owner.window
        guard source.window === window, view.window === window, view.superview === source,
              window.windowNumber == scope.windowID, window.frame == scope.windowFrame,
              Double(window.backingScaleFactor) == scope.scale, window.isVisible, window.isKeyWindow,
              window.attachedSheet == nil, !window.isMiniaturized,
              !source.isHiddenOrHasHiddenAncestor, !view.isHiddenOrHasHiddenAncestor,
              source.convert(source.bounds, to: nil) == parentRect, parentRect.contains(rect),
              view.convert(view.bounds, to: nil) == rect,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({
                  ($0 * scope.scale).isFinite && abs($0 * scope.scale - ($0 * scope.scale).rounded()) < 0.00001
              }), current() == scope, currentEpoch() == epoch else { return nil }
        return view
    }
}
