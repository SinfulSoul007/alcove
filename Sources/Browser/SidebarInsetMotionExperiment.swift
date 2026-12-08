#if ALCOVE_SIDEBAR_INSET_MOTION
import AppKit
import CoreMedia
import WebKit

/// Diagnostic-only layout of the real, mounted WebKit child.
@available(macOS 26.0, *)
@MainActor final class SidebarInsetMotionExperiment {
    struct Insets: Encodable, Equatable {
        let top: CGFloat
        let left: CGFloat
        let bottom: CGFloat
        let right: CGFloat

        init(_ insets: NSEdgeInsets) {
            top = insets.top
            left = insets.left
            bottom = insets.bottom
            right = insets.right
        }
    }

    struct Placement: Encodable {
        let hostTime: Double
        let logicalWindowRect: CGRect
        let webWindowRect: CGRect
        let leftInset: CGFloat
        let topInset: CGFloat
        let transportInsets: Insets
        let observedInsets: Insets
    }

    struct OverwrittenLayout: Encodable {
        let hostTime: Double
        let logicalBounds: CGRect
        let logicalInsets: Insets
        let transportInsets: Insets
        let observedInsets: Insets
        let expectedFrame: CGRect
        let observedFrame: CGRect
        let expectedAutoresizingMask: UInt
        let observedAutoresizingMask: UInt
        let expectedClipping: Bool
        let observedClipping: Bool
    }

    struct Receipt: Encodable {
        let phase: String
        let fixedSize: CGSize
        let targetWidth: CGFloat
        let placements: [Placement]
        let dropped: Int
        let started: Double
        let finished: Double?
        let outcome: String?
        let settledWindowRect: CGRect?
        let nativeSizeChanges: Int
        let overwrittenLayout: OverwrittenLayout?

        var completed: Bool {
            guard let settledWindowRect, let first = placements.first,
                  abs(settledWindowRect.width - targetWidth) <= 0.5 else { return false }
            return outcome == "settled" && dropped == 0 &&
                nativeSizeChanges <= 2 &&
                Set(placements.map { $0.logicalWindowRect.width.rounded() }).count >= 3 &&
                placements.allSatisfy { placement in
                    let web = placement.webWindowRect, logical = placement.logicalWindowRect
                    return placement.transportInsets == placement.observedInsets &&
                        web.size == fixedSize && abs(web.minX - first.webWindowRect.minX) < 0.000001 &&
                        abs(web.minY - first.webWindowRect.minY) < 0.000001 && abs(web.maxX - logical.maxX) < 0.000001 &&
                        abs(web.minY - logical.minY) < 0.000001 &&
                        abs(logical.minX - web.minX - placement.leftInset) < 0.000001 &&
                        abs(web.maxY - logical.maxY - placement.topInset) < 0.000001
                }
        }
    }

    private weak var host: EdgeToEdgeWebHost?
    private weak var web: WKWebView?
    private weak var window: NSWindow?
    private let documentIsCurrent: @MainActor () -> Bool
    private let originalMask: NSView.AutoresizingMask
    private let originalClipping: Bool
    private let fixedSize: CGSize
    private let targetWidth: CGFloat
    private let phase: String
    private let started: Double
    private var placements: [Placement] = []
    private var dropped = 0
    private var stableTask: Task<Void, Never>?
    private var lastLogicalBounds: CGRect?
    private var finished: Double?
    private var outcome: String?
    private var settledWindowRect: CGRect?
    private var nativeSizeChanges = 0
    private var overwrittenLayout: OverwrittenLayout?
    private var fitting = false
    private var stopping = false

    init?(host: EdgeToEdgeWebHost, web: WKWebView, window: NSWindow, phase: String, fixedSize: CGSize,
          targetWidth: CGFloat, documentIsCurrent: @escaping @MainActor () -> Bool) {
        guard web.superview === host, host.window === window, web.window === window, host.subviews.first === web,
              !host.isFlipped, host.bounds.size != .zero, fixedSize.width.isFinite, fixedSize.height.isFinite,
              fixedSize.width >= host.bounds.width, fixedSize.height >= host.bounds.height,
              targetWidth > 0, targetWidth <= fixedSize.width,
              NSEdgeInsetsEqual(web.obscuredContentInsets, .init()), web.fullscreenState == .notInFullscreen,
              window.attachedSheet == nil, !window.styleMask.contains(.fullScreen), documentIsCurrent() else { return nil }
        self.host = host
        self.web = web
        self.window = window
        self.phase = phase
        self.fixedSize = fixedSize
        self.targetWidth = targetWidth
        self.documentIsCurrent = documentIsCurrent
        originalMask = web.autoresizingMask
        originalClipping = host.clipsToBounds
        started = Self.hostTime()
        placements.reserveCapacity(120)
    }

    private static func hostTime() -> Double {
        CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
    }

    private func owns(_ host: EdgeToEdgeWebHost, _ web: WKWebView) -> Bool {
        host.sidebarInsetExperiment === self && web.superview === host
    }

    private func isCurrent(_ host: EdgeToEdgeWebHost, _ web: WKWebView) -> Bool {
        guard owns(host, web), let window, web.window === window, host.window === window,
              !host.isHiddenOrHasHiddenAncestor, !window.styleMask.contains(.fullScreen),
              window.isVisible, window.attachedSheet == nil, web.fullscreenState == .notInFullscreen else { return false }
        return documentIsCurrent() && owns(host, web)
    }

    func arm() {
        guard let host, let web, isCurrent(host, web) else { stop("arm-revoked"); return }
        web.autoresizingMask = []
        guard isCurrent(host, web) else { stop("arm-revoked"); return }
        host.clipsToBounds = true
    }

    /// Intercept only this fixture's native sizing; AppKit/SwiftUI still owns the host bounds.
    func fit() -> Bool {
        guard let host, let web, isCurrent(host, web) else { stop("placement-revoked"); return false }
        guard !fitting else { return true }
        let logicalBounds = host.bounds
        guard logicalBounds.width.isFinite, logicalBounds.height.isFinite,
              logicalBounds.width > 0, logicalBounds.height > 0,
              logicalBounds.width <= fixedSize.width, logicalBounds.height <= fixedSize.height else {
            stop("host-bounds-outside-fixed-union"); return false
        }

        // Only switch to the fixed native size after the production host actually moves.
        if lastLogicalBounds == nil, logicalBounds == web.frame { return true }
        let left = fixedSize.width - logicalBounds.width
        let top = fixedSize.height - logicalBounds.height
        let extended = CGRect(x: logicalBounds.maxX - fixedSize.width, y: logicalBounds.minY,
                              width: fixedSize.width, height: fixedSize.height)
        // WebKit stores received insets as Float and widens the getter to CGFloat.
        // Compare the transported values exactly and keep the logical offsets for geometry checks.
        let insets = NSEdgeInsets(top: CGFloat(Float(top)), left: CGFloat(Float(left)), bottom: 0, right: 0)
        let boundsUnchanged = logicalBounds == lastLogicalBounds
        let observedMask = web.autoresizingMask
        let observedClipping = host.clipsToBounds
        let observedFrame = web.frame
        let observedInsets = web.obscuredContentInsets
        guard observedMask.isEmpty, observedClipping,
              !boundsUnchanged || (observedFrame == extended && NSEdgeInsetsEqual(observedInsets, insets)) else {
            overwrittenLayout = OverwrittenLayout(
                hostTime: Self.hostTime(), logicalBounds: logicalBounds,
                logicalInsets: Insets(NSEdgeInsets(top: top, left: left, bottom: 0, right: 0)),
                transportInsets: Insets(insets), observedInsets: Insets(observedInsets),
                expectedFrame: extended, observedFrame: observedFrame,
                expectedAutoresizingMask: 0, observedAutoresizingMask: observedMask.rawValue,
                expectedClipping: true, observedClipping: observedClipping
            )
            stop("fixed-layout-overwritten")
            return false
        }
        if boundsUnchanged { return true }
        lastLogicalBounds = logicalBounds
        stableTask?.cancel()
        stableTask = nil
        fitting = true
        defer { fitting = false }
        if !NSEdgeInsetsEqual(observedInsets, insets) { web.obscuredContentInsets = insets }
        guard isCurrent(host, web) else { stop("placement-revoked"); return false }
        if web.frame != extended {
            if web.frame.size != extended.size { nativeSizeChanges += 1 }
            web.frame = extended
        }
        guard isCurrent(host, web) else { stop("placement-revoked"); return false }
        guard host.bounds == logicalBounds else { host.needsLayout = true; return true }
        if placements.count < 256 {
            placements.append(Placement(hostTime: Self.hostTime(), logicalWindowRect: host.convert(logicalBounds, to: nil),
                                        webWindowRect: web.convert(web.bounds, to: nil), leftInset: left, topInset: top,
                                        transportInsets: Insets(insets), observedInsets: Insets(web.obscuredContentInsets)))
        } else { dropped += 1 }

        // The original spring can cross its target. Require the actual host rect
        // to stop changing before the ordinary frame/inset handoff.
        if abs(logicalBounds.width - targetWidth) <= 0.5 {
            stableTask = Task { @MainActor [weak self, weak host, weak web] in
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard let self, let host, let web, host.bounds == logicalBounds else { return }
                guard self.isCurrent(host, web) else { self.stop("settlement-revoked"); return }
                self.stop("settled")
            }
        }
        return true
    }

    func stop(_ reason: String, restoreFrame: Bool = true) {
        guard finished == nil, !stopping else { return }
        stopping = true
        defer {
            outcome = reason == "settled" && settledWindowRect == nil ? "settlement-handoff-incomplete" : reason
            finished = Self.hostTime()
        }
        stableTask?.cancel()
        stableTask = nil
        guard let host, host.sidebarInsetExperiment === self else { return }
        host.sidebarInsetExperiment = nil
        if let web, web.superview === host {
            if !NSEdgeInsetsEqual(web.obscuredContentInsets, .init()) { web.obscuredContentInsets = .init() }
            if web.superview === host, host.sidebarInsetExperiment == nil {
                if restoreFrame, host.window === window, web.window === window, web.fullscreenState == .notInFullscreen,
                   web.frame != host.bounds {
                    if web.frame.size != host.bounds.size { nativeSizeChanges += 1 }
                    web.frame = host.bounds
                }
                if web.superview === host, host.sidebarInsetExperiment == nil {
                    web.autoresizingMask = originalMask
                }
            }
        }
        if host.sidebarInsetExperiment == nil { host.clipsToBounds = originalClipping }
        if reason == "settled", let web, let window, web.superview === host, host.sidebarInsetExperiment == nil,
           host.window === window, web.window === window, documentIsCurrent(), web.frame == host.bounds,
           web.autoresizingMask == originalMask, host.clipsToBounds == originalClipping,
           NSEdgeInsetsEqual(web.obscuredContentInsets, .init()), web.fullscreenState == .notInFullscreen {
            let restored = web.convert(web.bounds, to: nil)
            if restored == host.convert(host.bounds, to: nil) { settledWindowRect = restored }
        }
    }

    func removes(_ view: NSView) -> Bool { view === web }

    func receipt() -> Receipt {
        Receipt(phase: phase, fixedSize: fixedSize, targetWidth: targetWidth, placements: placements,
                dropped: dropped, started: started, finished: finished, outcome: outcome,
                settledWindowRect: settledWindowRect, nativeSizeChanges: nativeSizeChanges,
                overwrittenLayout: overwrittenLayout)
    }
}
#endif
