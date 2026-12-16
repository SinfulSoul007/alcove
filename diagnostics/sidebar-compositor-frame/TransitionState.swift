import Foundation
import CoreGraphics

/// Exact source identity and geometry, captured before any asynchronous work.
struct FrameScope: Equatable {
    var sourceID: UUID
    var documentID: UUID
    var profileID: UUID
    var mountID: UUID
    var windowID: Int
    var windowFrame: CGRect
    var scale: Double
    var isPrivate: Bool

    var isValidLayout: Bool { windowID > 0 && Self.valid(windowFrame) && scale.isFinite && scale > 0 }
    var capturePixels: (width: Int, height: Int)? {
        guard isValidLayout else { return nil }
        let width = (Double(windowFrame.width) * scale).rounded()
        let height = (Double(windowFrame.height) * scale).rounded()
        // Bound doubles before converting to Int, multiplying, or allocating.
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              width <= 8_000_000, height <= 8_000_000,
              width * height <= 8_000_000 else { return nil }
        return (Int(width), Int(height))
    }
    static func valid(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, rect.maxX, rect.maxY].allSatisfy { $0.isFinite }
            && rect.width > 0 && rect.height > 0
    }
    func contains(_ rect: CGRect) -> Bool {
        Self.valid(rect) && CGRect(origin: .zero, size: windowFrame.size).contains(rect)
    }
}

struct FrameTicket: Equatable { let owner: UUID; let request: UUID }
struct FrameCaptureLease: Equatable { let owner: UUID; let request: UUID }

/// The native provider shares one main-actor instance. Logical cancellation never
/// releases this lease: only the actual API callback does, including late replies.
struct FrameCaptureGate {
    let identity = UUID()
    private var current: FrameCaptureLease?
    mutating func acquire() -> FrameCaptureLease? {
        guard current == nil else { return nil }
        let lease = FrameCaptureLease(owner: identity, request: UUID())
        current = lease; return lease
    }
    @discardableResult mutating func release(_ lease: FrameCaptureLease) -> Bool {
        guard current == lease else { return false }
        current = nil; return true
    }
}

/// No images or native views here: this state grants permission to publish one
/// frame. It deliberately distinguishes logical authority from physical work.
struct FrameTransitionState {
    enum Immediate: Equatable { case busy, reducedMotion, unsupported, overBudget }
    enum Start: Equatable { case refused, unchanged, immediate(Immediate), capture(FrameTicket) }
    enum Reply: Equatable { case discard, fallback(CGRect), animate(FrameTicket) }
    struct Sample: Equatable {
        let clip: CGRect
        let live: CGRect
        let old: CGRect
        let oldOpacity: Double
        let isComplete: Bool
    }
    private struct Pending {
        let ticket: FrameTicket
        let from: CGRect
        let to: CGRect
        let scope: FrameScope
        let start: Double
    }
    private struct Animation { let pending: Pending; let start: Double }
    private let identity = UUID()
    private var pending: Pending?
    private var animation: Animation?
    private var physical: FrameTicket?
    private var invalidated = false
    var hasPhysicalCapture: Bool { physical != nil }

    mutating func begin(from: CGRect, to: CGRect, scope: FrameScope, at time: Double,
                        reducedMotion: Bool = false, supported: Bool = true) -> Start {
        // This ordering also revokes an immediate reversal before its first tick.
        cancel()
        guard !invalidated, time.isFinite, scope.isValidLayout,
              scope.contains(from), scope.contains(to) else { return .refused }
        guard from != to else { return .unchanged }
        if reducedMotion { return .immediate(.reducedMotion) }
        if !supported { return .immediate(.unsupported) }
        if scope.capturePixels == nil { return .immediate(.overBudget) }
        if physical != nil { return .immediate(.busy) }
        let ticket = FrameTicket(owner: identity, request: UUID())
        pending = Pending(ticket: ticket, from: from, to: to, scope: scope, start: time)
        physical = ticket
        return .capture(ticket)
    }

    mutating func reply(_ ticket: FrameTicket, at time: Double, scope: FrameScope,
                        sourceAccepted: Bool, pixelCount: Int) -> Reply {
        // Release BEFORE any logical checks, but only for this actual request.
        // A stale/duplicate/foreign completion cannot release a replacement.
        guard physical == ticket else { return .discard }
        physical = nil
        guard !invalidated, let p = pending, p.ticket == ticket else { return .discard }
        pending = nil
        guard p.scope == scope else { return .discard }
        let elapsed = time - p.start
        guard time.isFinite, elapsed.isFinite, elapsed >= 0, elapsed < 0.05,
              sourceAccepted, pixelCount > 0, pixelCount <= 8_000_000 else { return .fallback(p.to) }
        animation = Animation(pending: p, start: time)
        return .animate(ticket)
    }

    mutating func expire(_ ticket: FrameTicket, at time: Double, scope: FrameScope) -> CGRect? {
        guard let p = pending, p.ticket == ticket else { return nil }
        guard p.scope == scope else { pending = nil; return nil }
        let elapsed = time - p.start
        guard !time.isFinite || !elapsed.isFinite || elapsed < 0 || elapsed >= 0.05 else { return nil }
        pending = nil
        return p.to
    }

    func sample(_ ticket: FrameTicket, at time: Double) -> Sample? {
        guard let a = animation, a.pending.ticket == ticket, time.isFinite,
              time >= a.start else { return nil }
        let progress = min(1, (time - a.start) / 0.28)
        let from = a.pending.from, to = a.pending.to
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        let clip = progress == 1 ? to : CGRect(x: lerp(from.minX, to.minX), y: lerp(from.minY, to.minY),
            width: lerp(from.width, to.width), height: lerp(from.height, to.height))
        return Sample(clip: clip, live: to, old: from, oldOpacity: 1 - progress, isComplete: progress == 1)
    }
    mutating func finish(_ ticket: FrameTicket) -> CGRect? {
        guard let a = animation, a.pending.ticket == ticket else { return nil }
        animation = nil; return a.pending.to
    }
    mutating func cancel() { pending = nil; animation = nil }
    mutating func invalidate() { invalidated = true; cancel() }
}
