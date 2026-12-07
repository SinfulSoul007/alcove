#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
import AppKit
import BrowserCore
import CoreMedia
import WebKit

enum SidebarPersistentInsetGeometry {
    private static let roundoff: CGFloat = 0.000001

    static func fixedRect(pinned: CGRect, paddedWindow: CGRect) -> CGRect? {
        guard fits(pinned, in: paddedWindow), pinned.minX > paddedWindow.minX + roundoff else { return nil }
        return CGRect(x: paddedWindow.minX, y: pinned.minY, width: pinned.maxX - paddedWindow.minX, height: pinned.height)
    }

    static func fits(_ logical: CGRect, in fixed: CGRect) -> Bool {
        [logical.minX, logical.minY, logical.maxX, logical.maxY, fixed.minX, fixed.minY, fixed.maxX, fixed.maxY]
            .allSatisfy(\.isFinite) &&
            logical.width > 0 && logical.height > 0 &&
            abs(logical.maxX - fixed.maxX) < roundoff && abs(logical.minY - fixed.minY) < roundoff &&
            logical.minX >= fixed.minX && logical.maxY <= fixed.maxY
    }

    static func aperture(in bounds: CGRect, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat, flipped: Bool) -> CGRect {
        CGRect(x: bounds.minX + left, y: bounds.minY + (flipped ? top : bottom),
               width: bounds.width - left - right, height: bounds.height - top - bottom)
    }

    static func sameRect(_ first: CGRect, _ second: CGRect) -> Bool {
        zip([first.minX, first.minY, first.width, first.height],
            [second.minX, second.minY, second.width, second.height]).allSatisfy { abs($0 - $1) < roundoff }
    }
}

/// Owns one pre-paint mount in the disposable primary-window fixture.
@MainActor final class SidebarPersistentInsetExperiment {
    struct Insets: Encodable, Equatable {
        let top: CGFloat
        let left: CGFloat
        let bottom: CGFloat
        let right: CGFloat

        init(top: CGFloat, left: CGFloat, bottom: CGFloat = 0, right: CGFloat = 0) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }

        init(_ native: NSEdgeInsets) {
            self.init(top: native.top, left: native.left, bottom: native.bottom, right: native.right)
        }

        var transport: NSEdgeInsets {
            NSEdgeInsets(top: CGFloat(Float(top)), left: CGFloat(Float(left)), bottom: CGFloat(Float(bottom)), right: CGFloat(Float(right)))
        }

        func viewport(in bounds: CGRect, flipped: Bool) -> CGRect {
            SidebarPersistentInsetGeometry.aperture(in: bounds, top: top, left: left, bottom: bottom, right: right, flipped: flipped)
        }
    }

    struct Placement: Encodable {
        let hostTime: Double
        let hostWindowRect: CGRect
        let hostVisibleWindowRect: CGRect
        let webFrame: CGRect
        let webBounds: CGRect
        let webWindowRect: CGRect
        let publicViewportWindowRect: CGRect
        let logicalInsets: Insets
        let transportInsets: Insets
        let observedInsets: Insets
        let autoresizingMask: UInt
        let clipsToBounds: Bool
    }

    struct Event: Encodable {
        let hostTime: Double
        let reason: String
        let hostWindowRect: CGRect?
        let webFrame: CGRect?
        let observedInsets: Insets?
    }

    struct Receipt: Encodable {
        let ownedProcessID: Int32
        let ownedWindowID: Int?
        let tabID: UUID
        let documentID: String?
        let mountedHostTime: Double?
        let fixedWindowRect: CGRect?
        let paddedWindowRect: CGRect?
        let placements: [Placement]
        let events: [Event]
        let droppedPlacements: Int
        let droppedEvents: Int
        let nativeSizeChanges: Int
        let invalidated: String?
    }

    private weak var store: BrowserStore?
    private weak var window: NSWindow?
    private weak var web: WKWebView?
    private weak var host: EdgeToEdgeWebHost?
    private let tabID: UUID
    private let profileID: UUID?
    private let presentationID: NSUUID
    private var documentID: NSUUID?
    private var windowID: Int?
    private var paddedWindowRect: CGRect?
    private var fixedWindowRect: CGRect?
    private var mountedHostTime: Double?
    private var placements: [Placement] = []
    private var events: [Event] = []
    private var droppedPlacements = 0
    private var droppedEvents = 0
    private var nativeSizeChanges = 0
    private var invalidated: String?
    private var pagePadding: CGFloat = 0
    private var sidebarWidth: Double = 0
    private var contentSize: NSSize?
    private var observedInitialAperture: CGRect?
    private var preparingInitialMount = false
    private var originalClipping: Bool?
    private var originalMask: NSView.AutoresizingMask?
    private var backingScale: CGFloat?
    private var screen: NSScreen?
    private var wasVisible = false
    private var fitting = false
    private var geometryWaitReason: String?

    init(store: BrowserStore, tabID: UUID, web: WKWebView) {
        self.store = store; self.tabID = tabID; self.web = web
        profileID = store.profileID(for: web)
        presentationID = store.presentationIdentity(for: web)
    }

    private static func hostTime() -> Double {
        CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
    }

    func canCreate(in store: BrowserStore) -> Bool {
        guard let web else { return false }
        return window == nil && host == nil && invalidated == nil && web.superview == nil && web.window == nil &&
            store.sidebarVisible && matches(store: store, tabID: tabID, web: web)
    }

    func bind(window: NSWindow, contentSize: NSSize) {
        precondition(self.window == nil)
        self.window = window
        self.contentSize = contentSize
        note("window-created")
    }

    func matches(store: BrowserStore, tabID: UUID, web: WKWebView) -> Bool {
        guard self.store === store, self.tabID == tabID, self.web === web,
              let profileID, store.isPrivate, store.pageEngine == .webKit, store.extensionPopupProfileID == nil,
              store.acceptsNewRuntimeWork, store.selectedID == tabID, store.views[tabID] === web,
              store.profileID(for: web) == profileID, !store.profileUnavailable(profileID),
              web.navigationDelegate === store, store.presentationIdentity(for: web) === presentationID,
              store.splitLayout == nil, store.primaryPeekView == nil else { return false }
        return true
    }

    func stage(in host: EdgeToEdgeWebHost, pagePadding: CGFloat, sidebarWidth: Double) {
        guard invalidated == nil else { return }
        if self.host === host { return }
        guard self.host == nil, host.sidebarPersistentInsets == nil,
              let window, host.window == nil || host.window === window, let web,
              web.superview == nil || web.superview === host else {
            invalidate("mount-conflict", restoreFrame: false); return
        }
        self.host = host
        self.pagePadding = pagePadding
        self.sidebarWidth = sidebarWidth
        originalClipping = host.clipsToBounds
        host.sidebarPersistentInsets = self
        note("host-staged")
    }

    func owns(_ view: NSView) -> Bool { view === web }

    func prepareNativeMount(_ view: NSView, in host: EdgeToEdgeWebHost) {
        guard owns(view), host.sidebarPersistentInsets === self, invalidated == nil, originalMask == nil else { return }
        originalMask = view.autoresizingMask
        view.autoresizingMask = []
        note("native-mount-prepared")
    }

    /// Called after the fixture lets the hidden production window lay out normally.
    func prepareInitialMount(in window: NSWindow) -> Bool {
        if isInstalled(in: window) { return true }
        guard window === self.window, !window.isVisible, let host, let web,
              isCurrent(host, web, window), !web.isLoading, let padded = paddedRect(in: window) else {
            observedInitialAperture = nil
            return false
        }
        let logical = host.convert(host.bounds, to: nil)
        note("initial-aperture-observed")
        let alreadyObserved = observedInitialAperture == logical
        observedInitialAperture = logical
        guard alreadyObserved, initialFixedRect(logical: logical, padded: padded) != nil else { return false }
        preparingInitialMount = true
        defer { preparingInitialMount = false }
        return fit(in: host) && isInstalled(in: window)
    }

    func bindDocument(_ identity: NSUUID, in window: NSWindow) -> Bool {
        guard isInstalled(in: window), window.isVisible, let store, let web, documentID == nil,
              store.documentIdentity(for: web) === identity,
              !wasVisible || (window.backingScaleFactor == backingScale && window.screen === screen) else { return false }
        documentID = identity
        recordVisibility(in: window)
        note("document-bound")
        return true
    }

    func hostMoved(in host: EdgeToEdgeWebHost) {
        guard self.host === host else { return }
        if host.window === window, window != nil { _ = fit(in: host) }
        else if host.window != nil || mountedHostTime != nil { invalidate("host-window-changed", restoreFrame: false) }
    }

    private func ownsMount(_ host: EdgeToEdgeWebHost, _ web: WKWebView, _ window: NSWindow) -> Bool {
        host.sidebarPersistentInsets === self && web.superview === host && host.subviews.first === web &&
            host.window === window && web.window === window &&
            web.fullscreenState == .notInFullscreen && (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true
    }

    private func isCurrent(_ host: EdgeToEdgeWebHost, _ web: WKWebView, _ window: NSWindow) -> Bool {
        guard invalidated == nil, let store, matches(store: store, tabID: tabID, web: web),
              !store.commandVisible, store.presentedPanel == nil, window.attachedSheet == nil,
              !window.styleMask.contains(.fullScreen), ownsMount(host, web, window),
              documentID.map({ store.documentIdentity(for: web) === $0 }) ?? true else { return false }
        return true
    }

    private func paddedRect(in window: NSWindow) -> CGRect? {
        guard let content = window.contentView, content.bounds.size == contentSize else { return nil }
        return content.convert(content.bounds.insetBy(dx: pagePadding, dy: pagePadding), to: nil)
    }

    private func initialFixedRect(logical: CGRect, padded: CGRect) -> CGRect? {
        guard store?.sidebarVisible == true, let contentSize,
              let fixed = SidebarPersistentInsetGeometry.fixedRect(pinned: logical, paddedWindow: padded) else { return nil }
        let width = CGFloat(SidebarSizing.width(saved: sidebarWidth, windowWidth: Double(contentSize.width)))
        return abs(logical.minX - (padded.minX + width)) < 0.000001 ? fixed : nil
    }

    private func recordVisibility(in window: NSWindow) {
        guard window.isVisible, !wasVisible else { return }
        wasVisible = true
        windowID = window.windowNumber
        backingScale = window.backingScaleFactor
        screen = window.screen
        note("window-visible")
    }

    func fit(in host: EdgeToEdgeWebHost) -> Bool {
        guard invalidated == nil, host.sidebarPersistentInsets === self, let web, let window else { return false }
        // Preserve the zero-sized child until the exact owned host has its real initial layout.
        guard web.superview === host, host.window != nil else {
            if mountedHostTime != nil { invalidate("mounted-view-detached", restoreFrame: false); return false }
            return true
        }
        guard !fitting else { return true }
        guard isCurrent(host, web, window), !wasVisible || window.isVisible else {
            invalidate("placement-revoked"); return false
        }
        recordVisibility(in: window)
        guard fixedWindowRect != nil || preparingInitialMount else { return true }
        guard let padded = paddedRect(in: window) else {
            if fixedWindowRect != nil { invalidate("window-content-size-changed"); return false }
            waitForGeometry("awaiting-final-window-content-size"); return true
        }
        let logical = host.convert(host.bounds, to: nil)
        let installing = fixedWindowRect == nil
        let fixed: CGRect
        if let existing = fixedWindowRect {
            guard paddedWindowRect.map({ SidebarPersistentInsetGeometry.sameRect($0, padded) }) == true,
                  !wasVisible || (window.backingScaleFactor == backingScale && window.screen === screen) else {
                invalidate("window-geometry-changed"); return false
            }
            fixed = existing
        } else {
            guard !web.isLoading, let initial = initialFixedRect(logical: logical, padded: padded) else {
                waitForGeometry("awaiting-final-pinned-aperture"); return true
            }
            guard originalMask != nil, web.autoresizingMask.isEmpty, web.frame.size == .zero, web.bounds.size == .zero,
                  NSEdgeInsetsEqual(web.obscuredContentInsets, .init()) else {
                invalidate("initial-native-geometry-already-set"); return false
            }
            fixed = initial
        }

        guard SidebarPersistentInsetGeometry.fits(logical, in: fixed) else {
            waitForGeometry("logical-aperture-outside-union")
            return true
        }
        if geometryWaitReason != nil { note("aperture-geometry-ready"); geometryWaitReason = nil }
        guard !host.isFlipped else { invalidate("unsupported-host-coordinates"); return false }
        let frame = CGRect(origin: host.convert(fixed.origin, from: nil), size: fixed.size)
        let insets = Insets(top: fixed.maxY - logical.maxY, left: logical.minX - fixed.minX)
        fitting = true
        defer { fitting = false }
        if installing {
            host.clipsToBounds = true
            guard isCurrent(host, web, window) else { invalidate("mount-revoked"); return false }
            web.frame = frame
        } else {
            guard web.frame.size == frame.size else {
                nativeSizeChanges += 1
                invalidate("native-size-overwritten"); return false
            }
            guard web.autoresizingMask.isEmpty, host.clipsToBounds else {
                invalidate("mask-or-clipping-overwritten"); return false
            }
            if placements.last?.hostWindowRect == logical,
               (web.frame.origin != frame.origin || !NSEdgeInsetsEqual(web.obscuredContentInsets, insets.transport)) {
                invalidate("unchanged-aperture-overwritten"); return false
            }
            if web.frame.origin != frame.origin { web.setFrameOrigin(frame.origin) }
        }
        guard isCurrent(host, web, window) else { invalidate("placement-revoked"); return false }
        let transport = insets.transport
        if !NSEdgeInsetsEqual(web.obscuredContentInsets, transport) { web.obscuredContentInsets = transport }
        guard isCurrent(host, web, window) else { invalidate("placement-revoked"); return false }
        if !installing, host.convert(host.bounds, to: nil) != logical {
            waitForGeometry("aperture-changed-during-placement")
            host.needsLayout = true
            return true
        }
        guard let placement = snapshot(host: host, web: web, fixed: fixed),
              SidebarPersistentInsetGeometry.sameRect(placement.webWindowRect, fixed),
              placement.transportInsets == placement.observedInsets else {
            invalidate("fixed-placement-readback-mismatch"); return false
        }
        if installing {
            fixedWindowRect = fixed
            paddedWindowRect = padded
            mountedHostTime = placement.hostTime
            note("fixed-mount-installed")
        }
        if placements.last?.hostWindowRect != placement.hostWindowRect {
            if placements.count < 512 { placements.append(placement) }
            else { droppedPlacements += 1 }
        }
        return true
    }

    private func waitForGeometry(_ reason: String) {
        guard geometryWaitReason != reason else { return }
        geometryWaitReason = reason
        note(reason)
    }

    private func snapshot(host: EdgeToEdgeWebHost, web: WKWebView, fixed: CGRect) -> Placement? {
        let logical = host.convert(host.bounds, to: nil)
        guard SidebarPersistentInsetGeometry.fits(logical, in: fixed) else { return nil }
        let nativeBounds = web.bounds
        let observed = Insets(web.obscuredContentInsets)
        let target = Insets(top: fixed.maxY - logical.maxY, left: logical.minX - fixed.minX)
        return Placement(hostTime: Self.hostTime(), hostWindowRect: logical,
                         hostVisibleWindowRect: host.convert(host.visibleRect, to: nil), webFrame: web.frame, webBounds: nativeBounds,
                         webWindowRect: web.convert(nativeBounds, to: nil),
                         publicViewportWindowRect: web.convert(observed.viewport(in: nativeBounds, flipped: web.isFlipped), to: nil),
                         logicalInsets: target, transportInsets: Insets(target.transport), observedInsets: observed,
                         autoresizingMask: web.autoresizingMask.rawValue, clipsToBounds: host.clipsToBounds)
    }

    func viewport(in window: NSWindow) -> Placement? {
        guard window === self.window, let host, let web, let fixedWindowRect, isCurrent(host, web, window),
              let padded = paddedRect(in: window),
              paddedWindowRect.map({ SidebarPersistentInsetGeometry.sameRect($0, padded) }) == true,
              !wasVisible || (window.isVisible && window.backingScaleFactor == backingScale && window.screen === screen) else { return nil }
        return snapshot(host: host, web: web, fixed: fixedWindowRect)
    }

    func isInstalled(in window: NSWindow) -> Bool {
        guard let placement = viewport(in: window), let fixedWindowRect else { return false }
        return mountedHostTime != nil && placement.autoresizingMask == 0 && placement.clipsToBounds &&
            placement.transportInsets == placement.observedInsets &&
            SidebarPersistentInsetGeometry.sameRect(placement.webWindowRect, fixedWindowRect)
    }

    func invalidate(_ reason: String, restoreFrame: Bool = true) {
        guard invalidated == nil else { return }
        invalidated = reason
        note(reason)
        guard let host, host.sidebarPersistentInsets === self else { return }
        host.sidebarPersistentInsets = nil
        defer {
            if host.sidebarPersistentInsets == nil, let originalClipping { host.clipsToBounds = originalClipping }
        }
        guard let web, let window, let originalMask, web.superview === host,
              web.window === window, host.window === window, web.fullscreenState == .notInFullscreen,
              (web as? SplitDropWebView)?.websiteFullscreen?.isBorrowed != true else { return }
        // This clears the measurement inset while the view is still owned. WebKit's
        // public setter cannot restore its automatic-adjustment mode for reuse.
        if !NSEdgeInsetsEqual(web.obscuredContentInsets, .init()) { web.obscuredContentInsets = .init() }
        guard web.superview === host, web.window === window, host.sidebarPersistentInsets == nil else { return }
        web.autoresizingMask = originalMask
        if restoreFrame, web.superview === host, web.window === window { web.frame = host.bounds }
    }

    private func note(_ reason: String) {
        guard events.count < 1024 else { droppedEvents += 1; return }
        events.append(Event(hostTime: Self.hostTime(), reason: reason,
                            hostWindowRect: host.map { $0.convert($0.bounds, to: nil) },
                            webFrame: web?.frame, observedInsets: web.map { Insets($0.obscuredContentInsets) }))
    }

    func receipt() -> Receipt {
        Receipt(ownedProcessID: ProcessInfo.processInfo.processIdentifier, ownedWindowID: windowID ?? window?.windowNumber,
                tabID: tabID, documentID: documentID?.uuidString, mountedHostTime: mountedHostTime, fixedWindowRect: fixedWindowRect, paddedWindowRect: paddedWindowRect,
                placements: placements, events: events, droppedPlacements: droppedPlacements, droppedEvents: droppedEvents,
                nativeSizeChanges: nativeSizeChanges, invalidated: invalidated)
    }
}
#endif
