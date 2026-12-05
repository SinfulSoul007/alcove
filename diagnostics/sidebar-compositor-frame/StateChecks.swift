import Foundation
import CoreGraphics

@main struct StateChecks {
    static func main() {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        func captured(_ decision: FrameTransitionState.Start) -> FrameTicket {
            guard case .capture(let ticket) = decision else { fatalError("Expected an available capture, got \(decision)") }
            return ticket
        }
        let scope = FrameScope(sourceID: UUID(), documentID: UUID(), profileID: UUID(), mountID: UUID(),
            windowID: 41, windowFrame: CGRect(x: 100, y: 100, width: 1000, height: 682), scale: 2, isPrivate: true)
        let old = CGRect(x: 268, y: 8, width: 724, height: 610)
        let target = CGRect(x: 8, y: 8, width: 984, height: 610)
        var state = FrameTransitionState()
        let ticket = captured(state.begin(from: old, to: target, scope: scope, at: 10))
        check(state.hasPhysicalCapture, "A capture reserves physical work before callback")
        check(state.reply(ticket, at: 10.02, scope: scope, sourceAccepted: true, pixelCount: 2_728_000) == .animate(ticket),
              "A current accurate frame within deadline can animate")
        check(!state.hasPhysicalCapture, "The actual matching callback releases physical work")
        let halfway = state.sample(ticket, at: 10.16)
        check(abs((halfway?.clip.minX ?? -1) - 138) < 0.000001 && abs((halfway?.clip.width ?? -1) - 854) < 0.000001,
              "Halfway clip geometry advances linearly without resizing to a stale viewport")
        check(halfway?.live == target && halfway?.old == old && abs((halfway?.oldOpacity ?? -1) - 0.5) < 0.000001,
              "Old and live window-space rectangles stay unscaled while opacity fades")
        check(state.sample(ticket, at: 10.01) == nil && state.sample(ticket, at: .nan) == nil,
              "Backward or invalid display timestamps cannot publish geometry")
        check(state.sample(ticket, at: 10.30)?.isComplete == true && state.sample(ticket, at: 12)?.clip == target,
              "Late ticks clamp to the exact endpoint")
        check(state.finish(ticket) == target && state.finish(ticket) == nil && state.sample(ticket, at: 12) == nil,
              "Completion is consumable once and releases the old frame's authority")

        let pending = captured(state.begin(from: old, to: target, scope: scope, at: 20))
        check(state.begin(from: old, to: old, scope: scope, at: 20.001) == .unchanged,
              "Immediate reversal at the visible endpoint needs no new capture")
        check(state.reply(pending, at: 20.01, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard,
              "Equality revokes the earlier generation before it can publish")
        let timeout = captured(state.begin(from: old, to: target, scope: scope, at: 30))
        check(state.expire(timeout, at: 30.049, scope: scope) == nil, "A timer arriving before deadline cannot expire the request")
        check(state.expire(timeout, at: 30.051, scope: scope) == target && state.hasPhysicalCapture,
              "Timeout settles the live target but keeps the noncancellable physical reservation")
        check(state.begin(from: target, to: old, scope: scope, at: 31) == .immediate(.busy),
              "A timed-out outstanding native API cannot accumulate a second request")
        check(state.reply(timeout, at: 31.01, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard && !state.hasPhysicalCapture,
              "An expired callback only frees its own physical reservation")
        let newer = captured(state.begin(from: target, to: old, scope: scope, at: 32))
        check(state.reply(timeout, at: 32.01, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard && state.hasPhysicalCapture,
              "A duplicate old reply cannot release newer physical work")
        var other = FrameTransitionState()
        let foreign = captured(other.begin(from: old, to: target, scope: scope, at: 32))
        check(state.reply(foreign, at: 32.01, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard && state.hasPhysicalCapture,
              "A foreign instance's callback cannot release or animate this request")
        check(state.reply(newer, at: 32.02, scope: scope, sourceAccepted: true, pixelCount: 10) == .animate(newer),
              "Rejected duplicates leave the newer valid reply usable")
        state.cancel()
        check(state.finish(newer) == nil && state.sample(newer, at: 32.1) == nil, "Input cancellation revokes ticks and deferred finish")

        for field in 0..<8 {
            var changed = scope
            switch field {
            case 0: changed.sourceID = UUID()
            case 1: changed.documentID = UUID()
            case 2: changed.profileID = UUID()
            case 3: changed.mountID = UUID()
            case 4: changed.windowID += 1
            case 5: changed.windowFrame.origin.x += 1
            case 6: changed.scale = 1
            default: changed.isPrivate = false
            }
            let t = captured(state.begin(from: old, to: target, scope: scope, at: 40))
            check(state.reply(t, at: 40.01, scope: changed, sourceAccepted: true, pixelCount: 10) == .discard &&
                  state.reply(t, at: 40.02, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard,
                  "Context field \(field) withdrawal and restoration never revive an old image")
        }
        var deadline = FrameTransitionState()
        let d = captured(deadline.begin(from: old, to: target, scope: scope, at: 0))
        check(deadline.reply(d, at: 0.05, scope: scope, sourceAccepted: true, pixelCount: 10) == .fallback(target),
              "A callback at the inclusive preparation deadline cannot animate")
        for time in [-1.0, Double.nan, Double.infinity] {
            let t = captured(deadline.begin(from: old, to: target, scope: scope, at: 0))
            check(deadline.reply(t, at: time, scope: scope, sourceAccepted: true, pixelCount: 10) == .fallback(target),
                  "Invalid or backward reply time settles without an animation")
        }
        for count in [0, -1, 8_000_001] {
            let t = captured(deadline.begin(from: old, to: target, scope: scope, at: 0))
            check(deadline.reply(t, at: 0.01, scope: scope, sourceAccepted: true, pixelCount: count) == .fallback(target),
                  "Unusable or oversized image pixels cannot enter the overlay")
        }
        let failed = captured(deadline.begin(from: old, to: target, scope: scope, at: 0))
        check(deadline.reply(failed, at: 0.01, scope: scope, sourceAccepted: false, pixelCount: 10) == .fallback(target),
              "A failed actual source validation settles rather than animating fabricated pixels")
        check(deadline.begin(from: old, to: target, scope: scope, at: 0, reducedMotion: true) == .immediate(.reducedMotion),
              "Reduced motion does not request a snapshot")
        check(deadline.begin(from: old, to: target, scope: scope, at: 0, supported: false) == .immediate(.unsupported),
              "Unavailable public capture support settles without new physical work")
        var huge = scope; huge.scale = 100_000_000
        check(deadline.begin(from: old, to: target, scope: huge, at: 0) == .immediate(.overBudget) && !deadline.hasPhysicalCapture,
              "An oversized capture takes the immediate layout path before integer conversion or allocation")
        var bad = scope; bad.windowFrame.size.width = .infinity
        check(deadline.begin(from: old, to: target, scope: bad, at: 0) == .refused,
              "Nonfinite window geometry cannot reach native capture")
        bad = scope; bad.scale = 0
        check(deadline.begin(from: old, to: target, scope: bad, at: 0) == .refused,
              "Zero backing scale cannot create invalid image dimensions")
        check(deadline.begin(from: old, to: .zero, scope: scope, at: 0) == .refused &&
              deadline.begin(from: old, to: target, scope: scope, at: .nan) == .refused,
              "Invalid viewport or request clock is refused")
        let invalidated = captured(deadline.begin(from: old, to: target, scope: scope, at: 0))
        deadline.invalidate()
        check(deadline.reply(invalidated, at: 0.01, scope: scope, sourceAccepted: true, pixelCount: 10) == .discard &&
              deadline.begin(from: old, to: target, scope: scope, at: 1) == .refused,
              "Teardown permanently invalidates the old controller even after capture completes")
        var gate = FrameCaptureGate()
        let lease = gate.acquire()!
        check(gate.acquire() == nil, "The global gate permits only one physical API request across controllers")
        let foreignGate = FrameCaptureGate().identity
        check(!gate.release(FrameCaptureLease(owner: foreignGate, request: UUID())) && gate.acquire() == nil,
              "A foreign lease cannot release the current global reservation")
        check(gate.release(lease), "The real callback releases the global reservation")
        let nextLease = gate.acquire()!
        check(!gate.release(lease) && gate.acquire() == nil, "A duplicate old callback cannot release a replacement global reservation")
        check(gate.release(nextLease) && gate.acquire() != nil, "The replacement physical callback restores availability")
        print("\(checks) state checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
