import AppKit
import QuartzCore
import ScreenCaptureKit

/// Only this process's exact window is eligible. The lease is held until the
/// public API actually returns; abandoning a logical transition cannot free it.
@MainActor enum OwnWindowFrameCapture {
    private static var gate = FrameCaptureGate()
    static func capture(_ source: NSView, _ scope: FrameScope, _ rect: CGRect,
                        _ completion: @escaping @MainActor (CGImage?) -> Void) -> Bool {
        guard #available(macOS 14.4, *), let lease = gate.acquire() else { return false }
        let began = CACurrentMediaTime()
        Task { @MainActor [weak source] in
            let image: CGImage?
            do {
                guard let source else { throw CocoaError(.userCancelled) }
                image = try await snapshot(source, scope, rect)
            } catch { image = nil }
            // No shared state writes after calling external completion code.
            gate.release(lease)
            print("OWN_FRAME_CAPTURE_MS",(CACurrentMediaTime()-began)*1000,"valid",image != nil)
            completion(image)
        }
        return true
    }
    @available(macOS 14.4, *)
    private static func snapshot(_ source: NSView, _ scope: FrameScope, _ rect: CGRect) async throws -> CGImage {
        guard let window = source.window, let pixels = scope.capturePixels,
              valid(source, window, scope, rect) else { throw CocoaError(.userCancelled) }
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        guard valid(source, window, scope, rect),
              let owned = content.windows.first(where: {
                  $0.windowID == CGWindowID(scope.windowID) && $0.owningApplication?.processID == pid
              }), abs(owned.frame.width - scope.windowFrame.width) < 0.01,
              abs(owned.frame.height - scope.windowFrame.height) < 0.01 else { throw CocoaError(.userCancelled) }
        let configuration = SCStreamConfiguration()
        configuration.width = pixels.width; configuration.height = pixels.height
        configuration.ignoreShadowsSingleWindow = true; configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: owned), configuration: configuration)
        guard valid(source, window, scope, rect), image.width == pixels.width, image.height == pixels.height else {
            throw CocoaError(.userCancelled)
        }
        let crop = CGRect(x: rect.minX * scope.scale, y: Double(image.height) - rect.maxY * scope.scale,
                          width: rect.width * scope.scale, height: rect.height * scope.scale)
        // Fractional-pixel crops would require resampling to the original point
        // size. Refuse them rather than making apparent alignment by scaling.
        guard [crop.minX, crop.minY, crop.width, crop.height].allSatisfy({ abs($0 - $0.rounded()) < 0.00001 }),
              CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(crop),
              let cropped = image.cropping(to: crop) else { throw CocoaError(.userCancelled) }
        return cropped
    }
    private static func valid(_ source: NSView, _ window: NSWindow, _ scope: FrameScope, _ rect: CGRect) -> Bool {
        source.window === window && window.windowNumber == scope.windowID && window.isVisible && window.isKeyWindow &&
            window.attachedSheet == nil && window.frame == scope.windowFrame && Double(window.backingScaleFactor) == scope.scale &&
            source.convert(source.bounds, to: nil) == rect
    }
}

@MainActor private final class FrameImageView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

/// Diagnostic controller, not yet wired to BrowserUI. The one live view is
/// mounted only in init; all transition geometry thereafter changes its origin
/// and changes its size once, before any animated clipping updates.
/// The owner must rotate ownerRevision for every document/mount/layout change,
/// including withdrawal and restoration. Context/revision getters are read-only.
@MainActor final class FrameCompositor: NSObject {
    typealias InputMonitor = @MainActor (NSEvent.EventTypeMask, @escaping @MainActor (NSEvent) -> NSEvent?) -> Any?
    typealias Scheduler = @MainActor (Double, @escaping @MainActor () -> Void) -> Void
    typealias Capture = @MainActor (NSView, FrameScope, CGRect, @escaping @MainActor (CGImage?) -> Void) -> Bool
    private let root: NSView
    private let web: NSView
    private let clip = NSView()
    private let oldView = FrameImageView()
    private let context: @MainActor () -> FrameScope?
    private let ownerRevision: @MainActor () -> UUID
    private let addInputMonitor: InputMonitor
    private let schedule: Scheduler
    private let capture: Capture
    private let now: @MainActor () -> Double
    private let placement: @MainActor (CGRect) -> Void
    private var state = FrameTransitionState()
    private var current: FrameTicket?
    private var activeScope: FrameScope?
    private var activeOwnerRevision: UUID?
    private var target: CGRect?
    private var requestedAt: Double = 0
    private var animationAt: Double = 0
    private var link: CADisplayLink?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var invalidated = false
    private var revision = UUID()
    private(set) var placements: [[String:Any]] = []
    private(set) var updates = 0
    private(set) var liveSizeChanges = 0
    private(set) var physicalRequests = 0
    private(set) var preparationMs: Double = -1
    private(set) var completionSource: String?
    private(set) var completionElapsed: Double?
    private(set) var fallback = false
    var viewportRect: CGRect { clip.convert(clip.bounds, to: nil) }
    var overlayRect: CGRect? { hasOverlay ? oldView.convert(oldView.bounds, to: nil) : nil }
    var hasOverlay: Bool { oldView.image != nil }
    var overlayIgnoresInput: Bool { oldView.hitTest(.zero) == nil && !oldView.isAccessibilityElement() }

    init(root: NSView, web: NSView, initial: CGRect, context: @escaping @MainActor () -> FrameScope?,
         ownerRevision: @escaping @MainActor () -> UUID,
         capture: @escaping Capture = OwnWindowFrameCapture.capture,
         now: @escaping @MainActor () -> Double = { CACurrentMediaTime() },
         inputMonitor: @escaping InputMonitor = { mask, handler in NSEvent.addLocalMonitorForEvents(matching: mask) { handler($0) } },
         schedule: @escaping Scheduler = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() } },
         placement: @escaping @MainActor (CGRect) -> Void = { _ in }) {
        self.root = root; self.web = web; self.context = context; self.ownerRevision = ownerRevision
        self.addInputMonitor = inputMonitor; self.schedule = schedule; self.capture = capture; self.now = now; self.placement = placement
        super.init()
        clip.wantsLayer = true; clip.layer?.masksToBounds = true; clip.autoresizesSubviews = false
        clip.autoresizingMask = []; web.autoresizingMask = []; oldView.autoresizingMask = []
        root.addSubview(clip); clip.addSubview(web); clip.addSubview(oldView)
        place(initial, live: initial); installRevocation()
    }
    private func installRevocation() {
        monitor = addInputMonitor([.leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .keyDown, .keyUp, .flagsChanged, .scrollWheel, .magnify, .rotate, .swipe]) { [weak self] event in self?.handle(event) ?? event }
        if let window = root.window {
            for name in [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                         NSWindow.didChangeBackingPropertiesNotification, NSWindow.willMiniaturizeNotification,
                         NSWindow.willBeginSheetNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        if note.name == NSWindow.willCloseNotification { self?.invalidate() } else { self?.cancel() }
                    }
                })
            }
        }
        for name in [NSApplication.didResignActiveNotification, NSApplication.didHideNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
    }
    func handle(_ event: NSEvent) -> NSEvent {
        if event.window === root.window { cancel() }
        return event
    }
    func request(to destination: CGRect, reducedMotion: Bool? = nil) {
        cancel(settle: false)
        placements = []; updates = 0; liveSizeChanges = 0; physicalRequests = 0; preparationMs = -1
        completionSource = nil; completionElapsed = nil; fallback = false
        guard !invalidated, let scope = context(), root.window?.windowNumber == scope.windowID else { return }
        let epoch = ownerRevision()
        guard sourceIsOwned(scope, epoch: epoch) else { return }
        let from = viewportRect
        activeScope = scope; activeOwnerRevision = epoch; target = destination; requestedAt = now()
        let supported: Bool
        if #available(macOS 14.4, *) { supported = true } else { supported = false }
        switch state.begin(from: from, to: destination, scope: scope, at: requestedAt,
                           reducedMotion: reducedMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, supported: supported) {
        case .refused: completionSource = "refused"
        case .unchanged:
            completionSource = "unchanged"
            // Clip equality does not mean the live view has already reached it:
            // a reversal can arrive after live sizing but before the first tick.
            place(destination, live: destination)
        case .immediate: settle(destination, reason: "immediate")
        case .capture(let ticket):
            current = ticket
            scheduleDeadline(ticket)
            let accepted = capture(clip, scope, from) { [weak self] image in self?.received(image, ticket: ticket, scope: scope, from: from) }
            // External capture may synchronously reenter/cancel/replace us.
            guard current == ticket else { return }
            if accepted { physicalRequests = 1 }
            else { received(nil, ticket: ticket, scope: scope, from: from) }
        }
    }
    private func scheduleDeadline(_ ticket: FrameTicket) {
        let remaining = max(0.0001, 0.05 - (now() - requestedAt))
        schedule(remaining) { [weak self] in
            guard let self, self.current == ticket else { return }; self.checkDeadline()
        }
    }
    func checkDeadline() {
        guard let ticket = current, let scope = activeScope else { return }
        guard sourceIsOwned(scope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
        if let destination = state.expire(ticket, at: now(), scope: scope) { settle(destination, reason: "preparation-deadline") }
        else if !hasOverlay { scheduleDeadline(ticket) }
    }
    private func received(_ image: CGImage?, ticket: FrameTicket, scope: FrameScope, from: CGRect) {
        let time = now()
        var observed = scope
        if let fresh = context() { observed = fresh } else { observed.windowID = -1 }
        let accurate = image.map {
            Double($0.width) == (from.width * scope.scale).rounded() &&
            Double($0.height) == (from.height * scope.scale).rounded() && viewportRect == from &&
            clip.window === root.window && web.superview === clip
        } ?? false
        let pixels = scope.capturePixels.map { $0.width * $0.height } ?? 0
        if current == ticket && !sourceIsOwned(scope, epoch: activeOwnerRevision) { state.cancel() }
        // Always deliver the real callback to release its physical slot, even
        // after its logical owner was revoked.
        let result = state.reply(ticket, at: time, scope: observed, sourceAccepted: accurate, pixelCount: pixels)
        guard current == ticket else { return }
        preparationMs = (time - requestedAt) * 1000
        switch result {
        case .discard: cancel()
        case .fallback(let destination): settle(destination, reason: "capture-rejected")
        case .animate:
            guard let image, let destination = target, sourceIsOwned(scope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
            animationAt = time
            oldView.image = image; oldView.alphaValue = 1
            oldView.setFrameSize(from.size)
            setLiveSize(destination.size)
            guard current == ticket else { return }
            guard sourceIsOwned(scope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
            place(from, live: destination, old: from)
            guard current == ticket else { return }
            guard sourceIsOwned(scope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
            let display = root.displayLink(target: self, selector: #selector(displayTick(_:)))
            link = display; display.add(to: .main, forMode: .common)
            schedule(0.53) { [weak self] in self?.finish(ticket, at: self?.now() ?? 0, reason: "fallback") }
        }
    }
    @objc private func displayTick(_ display: CADisplayLink) {
        guard link === display else { return }; tick(at: display.targetTimestamp)
    }
    func tick(at timestamp: Double) {
        guard let ticket = current, let scope = activeScope, let destination = target else { return }
        guard sourceIsOwned(scope, epoch: activeOwnerRevision), web.convert(web.bounds, to: nil) == destination else { cancel(settle: false); return }
        guard let sample = state.sample(ticket, at: timestamp) else { return }
        oldView.alphaValue = sample.oldOpacity
        updates += 1
        place(sample.clip, live: sample.live, old: sample.old)
        guard current == ticket else { return }
        if sample.isComplete { finish(ticket, at: timestamp, reason: "display-link") }
    }
    private func finish(_ ticket: FrameTicket, at timestamp: Double, reason: String) {
        guard current == ticket else { return }
        guard sourceIsOwned(activeScope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
        guard let destination = state.finish(ticket) else { return }
        revision = UUID()
        completionElapsed = timestamp - animationAt; completionSource = reason; fallback = reason == "fallback"
        current = nil; stopDisplay(); oldView.image = nil
        place(destination, live: destination)
    }
    private func settle(_ destination: CGRect, reason: String) {
        guard sourceIsOwned(activeScope, epoch: activeOwnerRevision) else { cancel(settle: false); return }
        revision = UUID()
        state.cancel(); current = nil; stopDisplay(); oldView.image = nil
        completionSource = reason; fallback = true; completionElapsed = 0
        place(destination, live: destination)
    }
    private func setLiveSize(_ size: CGSize) {
        if web.frame.size != size { liveSizeChanges += 1; web.setFrameSize(size) }
    }
    private func sourceIsOwned(_ scope: FrameScope?, epoch: UUID?) -> Bool {
        guard !invalidated, let scope, let epoch, let window = root.window else { return false }
        return context() == scope && ownerRevision() == epoch && web.superview === clip && clip.superview === root &&
            clip.window === window && window.windowNumber == scope.windowID && window.frame == scope.windowFrame &&
            Double(window.backingScaleFactor) == scope.scale
    }
    private func place(_ rect: CGRect, live: CGRect, old: CGRect? = nil,
                       requiredScope: FrameScope? = nil, requiredEpoch: UUID? = nil) {
        let operation = revision
        let scope = requiredScope ?? activeScope
        let epoch = requiredEpoch ?? activeOwnerRevision ?? ownerRevision()
        func authorized() -> Bool {
            guard revision == operation, web.superview === clip, clip.superview === root else { return false }
            if let scope { return sourceIsOwned(scope, epoch: epoch) }
            return !invalidated && ownerRevision() == epoch
        }
        guard authorized() else { return }
        do {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            clip.frame = root.convert(rect, from: nil)
            guard authorized() else { return }
            setLiveSize(live.size)
            // Native view setters may synchronously request another layout.
            // Once replaced, this operation must perform no more view writes.
            guard authorized() else { return }
            web.setFrameOrigin(clip.convert(live.origin, from: nil))
            guard authorized() else { return }
            if let old { oldView.setFrameOrigin(clip.convert(old.origin, from: nil)) }
        }
        guard authorized() else { return }
        if placements.count < 128 {
            placements.append(["time":now(),"clip":NSStringFromRect(rect),"liveFrame":NSStringFromRect(web.frame),
                "liveBounds":NSStringFromRect(web.bounds),"visibleRect":NSStringFromRect(web.visibleRect),
                "windowRect":NSStringFromRect(web.convert(web.bounds,to:nil))])
        }
        placement(rect)
    }
    private func stopDisplay() { link?.invalidate(); link = nil }
    func cancel(settle shouldSettle: Bool = true) {
        revision = UUID()
        let operation = revision
        let destination = target, prior = activeScope, epoch = activeOwnerRevision
        state.cancel(); current = nil; activeScope = nil; activeOwnerRevision = nil; target = nil
        stopDisplay(); oldView.image = nil
        // Releasing image/link is unconditional; endpoint writes require this
        // exact owner and hierarchy, including after a synchronous native setter.
        guard shouldSettle, let destination, let prior, let epoch, sourceIsOwned(prior, epoch: epoch),
              prior.contains(destination), revision == operation else { return }
        place(destination, live: destination, requiredScope: prior, requiredEpoch: epoch)
    }
    func invalidate() {
        guard !invalidated else { return }; invalidated = true; state.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        cancel()
    }
    deinit {
        let monitor = monitor, observers = observers, display = link
        Task { @MainActor in
            if let monitor { NSEvent.removeMonitor(monitor) }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            display?.invalidate()
        }
    }
}
