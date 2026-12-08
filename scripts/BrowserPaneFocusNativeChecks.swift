import AppKit
import CryptoKit
import SwiftUI
import WebKit

@main struct BrowserPaneFocusNativeChecks {
    private final class ClickSurface: NSView {
        var presses = 0
        var revokeOnHit: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            if let revokeOnHit {
                self.revokeOnHit = nil
                revokeOnHit()
            }
            return hit
        }
        override func mouseDown(with event: NSEvent) { presses += 1 }
    }

    @MainActor private final class ControlledClippedHost: EdgeToEdgeWebHost {
        private weak var controlledWeb: WKWebView?
        private weak var controlledWindow: NSWindow?
        private var previousMask: NSView.AutoresizingMask?
        private var previousClipping = false
        private let extendedFrame = NSRect(x: -70, y: 0, width: 390, height: 520)
        private(set) var controlledFitCount = 0

        private func owns(_ web: WKWebView, in window: NSWindow) -> Bool {
            self.window === window && superview === window.contentView &&
                web.window === window && web.superview === self && subviews.first === web
        }

        func arm(_ web: WKWebView, in window: NSWindow) throws {
            guard controlledWeb == nil, controlledWindow == nil, owns(web, in: window) else {
                throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "Cannot arm the clipped frame on a foreign WebKit view"])
            }
            controlledWeb = web
            controlledWindow = window
            previousMask = web.autoresizingMask
            previousClipping = clipsToBounds
            controlledFitCount = 0
            clipsToBounds = true
            web.autoresizingMask = []
            if web.frame != extendedFrame { web.frame = extendedFrame }
        }

        override func paneFocusFixtureFrame(for view: NSView) -> NSRect {
            guard let web = controlledWeb, let window = controlledWindow,
                  view === web, owns(web, in: window) else { return super.paneFocusFixtureFrame(for: view) }
            controlledFitCount += 1
            return extendedFrame
        }

        func disarm(restoreChild: Bool = true) {
            guard let window = controlledWindow else { return }
            let web = controlledWeb
            let restoreMask = previousMask
            controlledWeb = nil
            controlledWindow = nil
            previousMask = nil
            clipsToBounds = previousClipping
            if restoreChild, let web, let restoreMask, owns(web, in: window) {
                web.autoresizingMask = restoreMask
                if web.frame != bounds { web.frame = bounds }
            }
        }

        override func willRemoveSubview(_ subview: NSView) {
            if subview === controlledWeb { disarm(restoreChild: false) }
            super.willRemoveSubview(subview)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== controlledWindow { disarm(restoreChild: false) }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    private struct OverhangObservation: Encodable {
        let phase: String
        let point: [CGFloat]
        let expectedFocusedID: UUID
        let actualFocusedID: UUID?
        let expectedChromePresses: Int
        let actualChromePresses: Int
        let rawWebFrame: CGRect
        let rawWebBounds: CGRect
        let rawWebWindowRect: CGRect
        let hostWindowRect: CGRect
        let hostVisibleWindowRect: CGRect
        let rawWebContainsPoint: Bool
        let hostContainsPoint: Bool
        let controlledFitCount: Int
        let hitPath: [String]
        let hitIsChrome: Bool
        let windowRegisteredToStore: Bool
        let rightPageIsCurrent: Bool
        let webMountedInExpectedHost: Bool
    }

    private struct EventSnapshot: Encodable {
        let type: UInt
        let eventNumber: Int?
        let windowNumber: Int
        let eventWindowIdentity: String?
        let eventWindowIsOwned: Bool
        let timestamp: TimeInterval
        let locationInWindow: [CGFloat]?

        @MainActor init(_ event: NSEvent, ownedWindow: NSWindow) {
            type = event.type.rawValue
            let isObservedMouseType = event.type == .leftMouseDown || event.type == .leftMouseUp
            eventNumber = isObservedMouseType ? event.eventNumber : nil
            windowNumber = event.windowNumber
            let eventWindow = event.window
            eventWindowIdentity = eventWindow.map { String(describing: ObjectIdentifier($0)) }
            eventWindowIsOwned = eventWindow === ownedWindow
            timestamp = event.timestamp
            locationInWindow = isObservedMouseType ? [event.locationInWindow.x, event.locationInWindow.y] : nil
        }
    }

    private struct EventObservation: Encodable {
        let source: String
        let observedAt: TimeInterval
        let pendingSequence: Int?
        let event: EventSnapshot
    }

    private struct ClickFailure: Encodable {
        let name: String
        let reason: String
        let pendingSequence: Int
        let requestedLocation: [CGFloat]
        let requestedTimestamp: TimeInterval
        let acceptedMouseDowns: Int
        let applicationIsActive: Bool
        let keyWindowIsOwned: Bool
        let windowIsKey: Bool
        let windowIsVisible: Bool
        let focusedID: UUID?
        let currentEvent: EventSnapshot?
    }

    private struct EventReport: Encodable {
        let schema = 1
        let limit = 96
        let ownedWindowNumber: Int
        let ownedWindowIdentity: String
        var observations: [EventObservation] = []
        var omitted = 0
        var failure: ClickFailure?

        @MainActor mutating func append(_ source: String, event: NSEvent, window: NSWindow, pendingSequence: Int?) {
            guard observations.count < limit else { omitted += 1; return }
            observations.append(EventObservation(source: source, observedAt: ProcessInfo.processInfo.systemUptime,
                pendingSequence: pendingSequence, event: EventSnapshot(event, ownedWindow: window)))
        }
    }

    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            print("Refusing native pane focus checks outside the qualified disposable runner")
            exit(78)
        }
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run(app)) }
            catch { print("FAIL: Native pane focus fixture: \(error)"); exit(2) }
        }
        app.run()
    }

    @MainActor private static func run(_ app: NSApplication) async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        func eventually(_ description: String, _ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < deadline {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for \(description)"])
        }

        let data = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.PaneFocus.\(UUID())")
        var keyReads = 0
        let store = BrowserStore(isPrivate: true, dataRoot: data, keyProvider: { _ in
            keyReads += 1
            return SymmetricKey(size: .bits256)
        })
        let delegate = AppDelegate()
        store.preferences.onboardingCompleted = true
        store.preferences.automaticUpdateChecks = false
        store.preferences.suspendTabs = false
        store.onboardingVisible = false
        let leftID = store.newTab(url: URL(string: "about:blank#left")!)
        let rightID = store.newTab(url: URL(string: "about:blank#right")!)
        store.select(leftID)
        guard store.openInSplit(rightID, at: .right) else {
            throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 2)
        }
        let left = store.view(for: leftID), right = store.view(for: rightID)
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 650)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        delegate.windows[window] = store
        defer {
            delegate.removePaneFocusMonitor()
            delegate.windows.removeAll()
            window.contentView = nil
            window.close()
            store.shutdown()
            try? FileManager.default.removeItem(at: data)
        }

        var pending: Int?
        var deliveries: [Int: Int] = [:]
        var number = 12_000
        var observations = EventReport(ownedWindowNumber: window.windowNumber,
                                       ownedWindowIdentity: String(describing: ObjectIdentifier(window)))
        observations.observations.reserveCapacity(observations.limit)
        defer {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(observations) {
                print("PANE_FOCUS_EVENT_OBSERVATIONS", String(decoding: data, as: UTF8.self))
            } else {
                print("PANE_FOCUS_EVENT_OBSERVATIONS_ERROR")
            }
        }
        guard let observer = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp], handler: { event in
            observations.append("localMonitor", event: event, window: window, pendingSequence: pending)
            if event.type == .leftMouseDown, event.window === window, event.eventNumber == pending {
                deliveries[event.eventNumber, default: 0] += 1
            }
            return event
        }) else { throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 3) }
        defer { NSEvent.removeMonitor(observer) }
        delegate.installPaneFocusMonitor()
        delegate.installPaneFocusMonitor()

        func click(_ point: NSPoint, _ name: String) async throws {
            number += 1
            let current = number
            pending = current
            defer { pending = nil }
            let time = ProcessInfo.processInfo.systemUptime
            do {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time,
                                                         windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: current, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                        throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 4)
                    }
                    observations.append("createdBeforePost", event: event, window: window, pendingSequence: pending)
                    app.postEvent(event, atStart: false)
                }
                try await eventually("application event \(current) for \(name)") { deliveries[current, default: 0] > 0 }
                try await Task.sleep(for: .milliseconds(35))
            } catch {
                observations.failure = ClickFailure(name: name, reason: error.localizedDescription, pendingSequence: current,
                    requestedLocation: [point.x, point.y], requestedTimestamp: time,
                    acceptedMouseDowns: deliveries[current, default: 0], applicationIsActive: app.isActive,
                    keyWindowIsOwned: app.keyWindow === window, windowIsKey: window.isKeyWindow,
                    windowIsVisible: window.isVisible, focusedID: store.focusedID,
                    currentEvent: app.currentEvent.map { EventSnapshot($0, ownedWindow: window) })
                throw error
            }
            check(deliveries[current] == 1, "AppKit observed exactly one owned-window mouse-down for \(name)")
        }
        func center(_ host: NSView) -> NSPoint {
            host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
        }

        do {
            let production = NSHostingView(rootView: BrowserUI(store: store).environmentObject(delegate.updates))
            production.safeAreaRegions = []
            window.contentView = production
            window.center()
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            try await eventually("both actual BrowserUI split hosts in an active window") {
                window.isKeyWindow && store.visiblePaneIDs == [leftID, rightID] &&
                    [left, right].allSatisfy { web in
                        guard let host = web.superview as? EdgeToEdgeWebHost else { return false }
                        return host.window === window && host.bounds.width > 100 && host.bounds.height > 100
                    }
            }
            guard let productionLeft = left.superview, let productionRight = right.superview else {
                throw NSError(domain: "Alcove.NativePaneFocusChecks", code: 5)
            }
            store.focusPane(leftID)
            try await click(center(productionRight), "actual right BrowserUI pane")
            check(store.focusedID == rightID, "An ordinary visible click focuses the actual right BrowserUI pane")
            try await click(center(productionLeft), "actual left BrowserUI pane")
            check(store.focusedID == leftID, "An ordinary visible click returns focus to the actual left BrowserUI pane")
        }

        // Mount the same real pages with a controlled AppKit clip and chrome sibling.
        // Static native geometry lets us distinguish a raw WebKit hit from a pane hit.
        let surface = ClickSurface(frame: frame)
        window.contentView = surface
        let leftHost = SplitDropWebHost(frame: NSRect(x: 24, y: 30, width: 310, height: 520))
        let rightHost = ControlledClippedHost(frame: NSRect(x: 420, y: 30, width: 320, height: 520))
        surface.addSubview(leftHost)
        surface.addSubview(rightHost)
        WebPane(webView: left, store: store).mount(in: leftHost)
        WebPane(webView: right, store: store).mount(in: rightHost)
        surface.layoutSubtreeIfNeeded()
        let rightPoint = center(rightHost)
        let outside = surface.convert(NSPoint(x: 392, y: 280), to: nil)
        let coverPoint = surface.convert(NSPoint(x: 456, y: 280), to: nil)
        let chrome = ClickSurface(frame: NSRect(x: 376, y: 242, width: 96, height: 75))
        surface.addSubview(chrome, positioned: .above, relativeTo: rightHost)
        try rightHost.arm(right, in: window)
        defer { rightHost.disarm() }
        rightHost.needsLayout = true
        surface.layoutSubtreeIfNeeded()
        var overhangObservations: [OverhangObservation] = []
        defer {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(overhangObservations) {
                print("PANE_FOCUS_OVERHANG_OBSERVATIONS", String(decoding: data, as: UTF8.self))
            } else {
                print("PANE_FOCUS_OVERHANG_OBSERVATIONS_ERROR")
            }
        }
        func observeOverhang(_ phase: String, at point: NSPoint, expectedFocus: UUID, expectedChromePresses: Int) {
            let focused = store.focusedID, presses = chrome.presses
            let webFrame = right.frame, webBounds = right.bounds
            let webRect = right.convert(webBounds, to: nil), hostRect = rightHost.convert(rightHost.bounds, to: nil)
            let hit = surface.hitTest(surface.superview?.convert(point, from: nil) ?? point)
            var hitPath: [String] = [], ancestor = hit
            while let view = ancestor, hitPath.count < 12 {
                hitPath.append(String(describing: type(of: view)))
                ancestor = view.superview
            }
            overhangObservations.append(OverhangObservation(phase: phase, point: [point.x, point.y],
                expectedFocusedID: expectedFocus, actualFocusedID: focused,
                expectedChromePresses: expectedChromePresses, actualChromePresses: presses,
                rawWebFrame: webFrame, rawWebBounds: webBounds, rawWebWindowRect: webRect, hostWindowRect: hostRect,
                hostVisibleWindowRect: rightHost.convert(rightHost.visibleRect, to: nil),
                rawWebContainsPoint: webRect.contains(point), hostContainsPoint: hostRect.contains(point),
                controlledFitCount: rightHost.controlledFitCount, hitPath: hitPath,
                hitIsChrome: hit.map { $0 === chrome || $0.isDescendant(of: chrome) } ?? false,
                windowRegisteredToStore: delegate.windows[window] === store && window.contentView === surface,
                rightPageIsCurrent: store.views[rightID] === right && right.navigationDelegate === store,
                webMountedInExpectedHost: rightHost.window === window && right.window === window &&
                    right.superview === rightHost && rightHost.subviews.first === right))
        }
        check(right.convert(right.bounds, to: nil).contains(outside) &&
              !rightHost.convert(rightHost.bounds, to: nil).contains(outside),
              "The fixture places the chrome point inside raw WebKit geometry and outside the mounted host")
        store.focusPane(leftID)
        observeOverhang("before-outside-chrome", at: outside, expectedFocus: leftID, expectedChromePresses: 0)
        try await click(outside, "clipped page behind chrome")
        check(store.focusedID == leftID && chrome.presses == 1 && right.convert(right.bounds, to: nil).contains(outside),
              "Clipped WebKit behind chrome leaves the other pane focused while retaining the raw overhang")
        observeOverhang("after-outside-chrome", at: outside, expectedFocus: leftID, expectedChromePresses: 1)
        observeOverhang("before-sibling-chrome", at: coverPoint, expectedFocus: leftID, expectedChromePresses: 1)
        try await click(coverPoint, "sibling chrome covering the host")
        check(store.focusedID == leftID && chrome.presses == 2, "A real sibling cover inside the pane aperture receives the click without changing pane focus")
        observeOverhang("after-sibling-chrome", at: coverPoint, expectedFocus: leftID, expectedChromePresses: 2)
        chrome.removeFromSuperview()
        observeOverhang("before-exposed-host", at: rightPoint, expectedFocus: leftID, expectedChromePresses: 2)
        try await click(rightPoint, "exposed clipped host")
        check(store.focusedID == rightID, "A visible point in the extended WebKit host still focuses its pane")
        observeOverhang("after-exposed-host", at: rightPoint, expectedFocus: rightID, expectedChromePresses: 2)

        let paneOverlay = ClickSurface(frame: NSRect(x: 82, y: 70, width: 120, height: 120))
        leftHost.addSubview(paneOverlay, positioned: .above, relativeTo: left)
        try await click(center(paneOverlay), "overlay owned by the left pane")
        check(paneOverlay.presses == 1 && store.focusedID == leftID,
              "A host-owned overlay receives the click and focuses its pane while the right pane was active")
        paneOverlay.removeFromSuperview()

        store.focusPane(leftID)
        rightHost.disarm()
        right.removeFromSuperview()
        right.frame = rightHost.frame
        surface.addSubview(right)
        check(right.window === window && right.superview === surface, "The raw page is still in the same window without a pane mount")
        try await click(rightPoint, "raw page without a pane mount")
        check(store.focusedID == leftID, "A page without a current pane mount cannot take focus")
        WebPane(webView: right, store: store).mount(in: rightHost)

        store.commandVisible = true
        try await click(rightPoint, "command palette guard")
        check(store.focusedID == leftID && store.commandVisible, "Command palette state blocks monitor pane routing")
        store.dismissCommand()
        store.openPeek(URL(string: "about:blank#peek")!)
        let peekPresented = store.primaryPeekView != nil
        try await click(rightPoint, "primary Peek guard")
        check(peekPresented && store.primaryPeekView != nil && store.focusedID == leftID, "Primary Peek state blocks monitor pane routing")
        store.closePrimaryPeek()
        let switcherPresented = store.advanceRecentTab(1)
        try await click(rightPoint, "recent-tab guard")
        check(switcherPresented && store.visibleRecentTabSwitcher != nil && store.focusedID == leftID,
              "The visible recent-tab switcher blocks monitor pane routing")
        store.cancelRecentTabSwitcher()

        var revocations = 0
        surface.revokeOnHit = {
            revocations += 1
            delegate.windows.removeValue(forKey: window)
        }
        try await click(rightPoint, "registration revocation during hit testing")
        check(revocations == 1 && delegate.windows[window] == nil && store.focusedID == leftID,
              "Window ownership revoked during AppKit hit testing cannot focus the stale pane")
        try await click(rightPoint, "unregistered window")
        check(store.focusedID == leftID, "A delivered event in an unregistered window cannot change pane focus")

        delegate.windows[window] = store
        delegate.removePaneFocusMonitor()
        delegate.removePaneFocusMonitor()
        try await click(rightPoint, "removed production monitor")
        check(store.focusedID == leftID, "Removing the production monitor leaves ordinary event delivery intact")
        delegate.installPaneFocusMonitor()
        try await click(rightPoint, "reinstalled production monitor")
        check(store.focusedID == rightID, "One reinstalled monitor restores the intended native focus route")
        check(deliveries.count == 14 && deliveries.values.allSatisfy { $0 == 1 },
              "Every expected AppKit mouse-down was observed exactly once")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath: data.path),
              "The owned private fixture requested no saved-data key and created no metadata root")
        print("Native pane focus checks: \(checks) checked, \(failures) failed; \(deliveries.count) delivered mouse-down events")
        return failures == 0 ? 0 : 1
    }
}
