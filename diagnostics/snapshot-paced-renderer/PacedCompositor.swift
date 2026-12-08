// THROWAWAY RESEARCH ONLY. No BrowserUI integration or production qualification.
import AppKit
import QuartzCore

@MainActor final class FrameCompositor: NSObject {
    typealias InputMonitor = @MainActor (NSEvent.EventTypeMask, @escaping @MainActor (NSEvent) -> NSEvent?) -> Any?
    typealias Scheduler = @MainActor (Double, @escaping @MainActor () -> Void) -> Void
    typealias Capture = @MainActor (NSView, FrameScope, CGRect, @escaping @MainActor (CGImage?) -> Void) -> Bool

    private struct Operation {
        let id: UUID, scope: FrameScope, epoch: UUID
        let from: CGRect, to: CGRect, requestedAt: Double
        var animationAt: Double?
        var endpointPublished = false
    }
    private struct Request {
        let id: UUID, operation: UUID, rect: CGRect
        let initial: Bool
        let began: Double
    }

    private let root: NSView, web: NSView
    private let clip = NSView()
    private let mask = CALayer(), bitmap = CALayer()
    private let context: @MainActor () -> FrameScope?
    private let ownerRevision: @MainActor () -> UUID
    private let addInputMonitor: InputMonitor, schedule: Scheduler, capture: Capture
    private let now: @MainActor () -> Double
    private let placement: @MainActor (CGRect) -> Void
    private var operation: Operation?
    // Physical ownership survives logical cancellation until the real callback.
    private var physical: Request?
    private var published: CGRect
    private var link: CADisplayLink?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var invalidated = false
    private var replies = 0, discards = 0, publications = 0, maxInFlight = 0, maxRetainedImages = 0
    private var attempts = 0, rejected = 0
    private(set) var placements: [[String: Any]] = []
    private(set) var updates = 0, liveSizeChanges = 0, physicalRequests = 0
    private(set) var preparationMs: Double = -1
    private(set) var completionSource: String?
    private(set) var completionElapsed: Double?
    private(set) var fallback = false
    var viewportRect: CGRect { published }
    var overlayRect: CGRect? { hasOverlay ? clip.convert(bitmap.frame, to: nil) : nil }
    var hasOverlay: Bool { bitmap.contents != nil }
    // Owned CALayers are absent from NSView hit testing and accessibility.
    var overlayIgnoresInput: Bool { true }
    var resourceMetrics: [String: Any] {
        ["contract": "snapshot-paced-v1", "acceptedRequests": physicalRequests, "replies": replies,
         "discards": discards, "publications": publications, "maxInFlight": maxInFlight,
         "maxRetainedImages": maxRetainedImages, "attempts": attempts, "rejected": rejected,
         "pending": physical != nil, "overlayRetained": hasOverlay, "traceOverflow": placements.count >= 256]
    }
    var boundedResources: Bool {
        physicalRequests > 1 && physicalRequests == replies && discards == 0 && rejected == 0 &&
        attempts == physicalRequests && publications == physicalRequests && publications == updates + 1 &&
        liveSizeChanges == updates && maxInFlight == 1 && maxRetainedImages <= 2 &&
        physical == nil && !hasOverlay && placements.count < 256
    }

    init(root: NSView, web: NSView, initial: CGRect, context: @escaping @MainActor () -> FrameScope?,
         ownerRevision: @escaping @MainActor () -> UUID, capture: @escaping Capture,
         now: @escaping @MainActor () -> Double = { CACurrentMediaTime() },
         inputMonitor: @escaping InputMonitor = { mask, handler in NSEvent.addLocalMonitorForEvents(matching: mask) { handler($0) } },
         schedule: @escaping Scheduler = { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() } },
         placement: @escaping @MainActor (CGRect) -> Void = { _ in }) {
        self.root = root; self.web = web; self.published = initial
        self.context = context; self.ownerRevision = ownerRevision; self.capture = capture
        self.addInputMonitor = inputMonitor; self.schedule = schedule; self.now = now; self.placement = placement
        super.init()
        // Initial construction mounts once. All subsequent setters need the exact operation's authority.
        root.wantsLayer = true; clip.wantsLayer = true; web.wantsLayer = true
        clip.autoresizesSubviews = false; clip.autoresizingMask = []; web.autoresizingMask = []
        clip.frame = root.bounds
        mask.backgroundColor = NSColor.white.cgColor
        clip.layer?.mask = mask
        bitmap.zPosition = 1; bitmap.contentsGravity = .resize
        clip.layer?.addSublayer(bitmap)
        root.addSubview(clip); clip.addSubview(web)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        web.frame = clip.convert(initial, from: nil); mask.frame = clip.convert(initial, from: nil)
        placement(initial)
        CATransaction.commit()
        installRevocation()
    }

    private func owned(_ op: Operation) -> Bool {
        guard !invalidated, operation?.id == op.id else { return false }
        let fresh = context()
        guard operation?.id == op.id, fresh == op.scope else { return false }
        let epoch = ownerRevision()
        guard !invalidated, operation?.id == op.id, epoch == op.epoch, let window = root.window else { return false }
        return clip.superview === root && web.superview === clip && clip.window === window &&
            clip.layer?.mask === mask && bitmap.superlayer === clip.layer && clip.frame == root.bounds &&
            window.windowNumber == op.scope.windowID && window.frame == op.scope.windowFrame &&
            Double(window.backingScaleFactor) == op.scope.scale && window.isKeyWindow && window.isVisible &&
            window.attachedSheet == nil && !web.isHiddenOrHasHiddenAncestor
    }

    func request(to destination: CGRect, reducedMotion: Bool? = nil) {
        cancel()
        guard !invalidated, let scope = context(), scope.isValidLayout,
              scope.contains(published), scope.contains(destination) else { return }
        let op = Operation(id: UUID(), scope: scope, epoch: ownerRevision(), from: published,
                           to: destination, requestedAt: now())
        operation = op
        placements = []; updates = 0; liveSizeChanges = 0; physicalRequests = 0
        attempts = 0; rejected = 0; replies = 0; discards = 0; publications = 0
        maxInFlight = 0; maxRetainedImages = 0; preparationMs = -1
        completionSource = nil; completionElapsed = nil; fallback = false
        guard owned(op) else { cancel(); return }
        guard op.from != destination else { complete(op, reason: "unchanged"); return }
        guard scope.capturePixels != nil, physical == nil,
              !(reducedMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) else {
            fail(op, reason: "immediate"); return
        }
        schedule(0.05) { [weak self] in
            guard let self, let current = self.operation, current.id == op.id, current.animationAt == nil else { return }
            self.fail(current, reason: "preparation-deadline")
        }
        take(op, rect: op.from, initial: true)
    }

    private func take(_ op: Operation, rect: CGRect, initial: Bool) {
        guard owned(op), physical == nil else { return }
        if !initial {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard setLive(rect, op: op) else { cancel(); return }
        }
        guard owned(op), web.convert(web.bounds, to: nil) == rect else { cancel(); return }
        let request = Request(id: UUID(), operation: op.id, rect: rect, initial: initial, began: now())
        physical = request; attempts += 1
        record("request", rect: rect, request: request)
        let accepted = capture(clip, op.scope, rect) { [weak self] image in self?.received(image, request: request, op: op) }
        // Capture providers may call back synchronously or replace the logical operation.
        guard operation?.id == op.id else { return }
        if accepted { physicalRequests += 1; maxInFlight = max(maxInFlight, 1) }
        else if physical?.id == request.id {
            physical = nil; rejected += 1; fail(op, reason: "capture-refused")
        }
    }

    private func received(_ image: CGImage?, request: Request, op: Operation) {
        // A duplicate completion must never release a successor's physical slot.
        guard physical?.id == request.id else { return }
        physical = nil
        guard operation?.id == request.operation else { return }
        replies += 1
        record("reply", rect: request.rect, request: request)
        guard owned(op) else { discards += 1; cancel(); return }
        guard let image, Double(image.width) == (request.rect.width * op.scope.scale).rounded(),
              Double(image.height) == (request.rect.height * op.scope.scale).rounded(),
              web.convert(web.bounds, to: nil) == request.rect else {
            discards += 1; fail(op, reason: "capture-rejected"); return
        }
        maxRetainedImages = max(maxRetainedImages, hasOverlay ? 2 : 1)
        guard request.initial || (operation?.animationAt.map { now() - $0 <= 0.35 } == true) else {
            discards += 1; fail(op, reason: "animation-deadline"); return
        }
        guard publish(image, rect: request.rect, op: op) else { cancel(); return }
        publications += 1
        record("publish", rect: request.rect, request: request)
        if request.initial {
            guard owned(op) else { cancel(); return }
            let display = root.displayLink(target: self, selector: #selector(displayTick(_:)))
            link = display; display.add(to: .main, forMode: .common)
            guard owned(op) else { cancel(); return }
            preparationMs = (now() - op.requestedAt) * 1000
            guard preparationMs >= 0 && preparationMs < 50 else { fail(op, reason: "preparation-deadline"); return }
            operation?.animationAt = now()
            schedule(0.35) { [weak self] in
                guard let self, let current = self.operation, current.id == op.id else { return }
                self.fail(current, reason: "animation-deadline")
            }
        } else {
            updates += 1
            if request.rect == op.to { operation?.endpointPublished = true }
        }
    }

    @objc private func displayTick(_ display: CADisplayLink) {
        guard link === display, let op = operation, let began = op.animationAt else { return }
        guard owned(op) else { cancel(); return }
        let elapsed = now() - began
        guard elapsed.isFinite && elapsed >= 0 && elapsed <= 0.35 else { fail(op, reason: "animation-deadline"); return }
        if op.endpointPublished, physical == nil {
            complete(op, reason: "display-link"); return
        }
        guard physical == nil else { return }
        let progress = min(1, elapsed / 0.28)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            ((a + (b - a) * progress) * op.scope.scale).rounded() / op.scope.scale
        }
        let rect = progress == 1 ? op.to : CGRect(x: mix(op.from.minX, op.to.minX), y: mix(op.from.minY, op.to.minY),
                                                width: mix(op.from.width, op.to.width), height: mix(op.from.height, op.to.height))
        if rect != published { take(op, rect: rect, initial: false) }
    }

    private func setLive(_ rect: CGRect, op: Operation) -> Bool {
        guard owned(op), op.scope.contains(rect) else { return false }
        let frame = clip.convert(rect, from: nil)
        if web.frame.size != frame.size {
            liveSizeChanges += 1; web.setFrameSize(frame.size)
            guard owned(op) else { return false }
        }
        if web.frame.origin != frame.origin {
            web.setFrameOrigin(frame.origin)
            guard owned(op) else { return false }
        }
        return web.convert(web.bounds, to: nil) == rect
    }

    private func publish(_ image: CGImage, rect: CGRect, op: Operation) -> Bool {
        guard owned(op) else { return false }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        bitmap.contentsScale = op.scope.scale
        guard owned(op) else { return false }
        bitmap.contents = image
        guard owned(op) else { return false }
        bitmap.frame = clip.convert(rect, from: nil)
        guard owned(op) else { return false }
        mask.frame = clip.convert(rect, from: nil)
        guard owned(op) else { return false }
        placement(rect)
        guard owned(op) else { return false }
        published = rect
        return true
    }

    private func complete(_ op: Operation, reason: String) {
        guard owned(op), setLive(op.to, op: op), owned(op) else { cancel(); return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        bitmap.contents = nil
        guard owned(op) else { cancel(); return }
        mask.frame = clip.convert(op.to, from: nil)
        guard owned(op) else { cancel(); return }
        placement(op.to)
        guard owned(op) else { cancel(); return }
        published = op.to
        completionElapsed = op.animationAt.map { now() - $0 } ?? 0
        completionSource = reason
        fallback = reason != "display-link" && reason != "unchanged"
        operation = nil; stopDisplay()
    }

    private func fail(_ op: Operation, reason: String) {
        preparationMs = op.animationAt == nil ? (now() - op.requestedAt) * 1000 : preparationMs
        complete(op, reason: reason)
    }

    private func record(_ event: String, rect: CGRect, request: Request) {
        guard placements.count < 256 else { return }
        placements.append(["event": event, "time": now(), "request": request.id.uuidString,
            "requestedAt": request.began, "clip": NSStringFromRect(published), "requestedRect": NSStringFromRect(rect),
            "liveFrame": NSStringFromRect(web.frame), "liveBounds": NSStringFromRect(web.bounds),
            "visibleRect": NSStringFromRect(web.visibleRect), "windowRect": NSStringFromRect(web.convert(web.bounds, to: nil))])
    }

    private func stopDisplay() { link?.invalidate(); link = nil }

    func cancel(settle: Bool = true) {
        if let op = operation, owned(op), settle {
            // Stop pending-viewport input from hitting a different responsive layout.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if setLive(published, op: op), owned(op) { placement(published) }
            CATransaction.commit()
        }
        operation = nil; stopDisplay()
        CATransaction.begin(); CATransaction.setDisableActions(true); bitmap.contents = nil; CATransaction.commit()
        // Never clear physical here: late actual replies still hold that lease.
    }

    func handle(_ event: NSEvent) -> NSEvent {
        if event.window === root.window { cancel() }
        return event
    }
    private func installRevocation() {
        monitor = addInputMonitor([.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .keyDown, .keyUp, .flagsChanged,
            .scrollWheel, .magnify, .rotate, .swipe]) { [weak self] event in self?.handle(event) ?? event }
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
    func invalidate() {
        guard !invalidated else { return }
        cancel(); invalidated = true
        if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
    }
    deinit {
        let monitor = monitor, observers = observers, display = link
        Task { @MainActor in
            if let monitor { NSEvent.removeMonitor(monitor) }
            observers.forEach { NotificationCenter.default.removeObserver($0) }; display?.invalidate()
        }
    }
}
