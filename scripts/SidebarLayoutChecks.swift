import AppKit
import SwiftUI
import WebKit
import Combine
import BrowserCore
import CryptoKit

@MainActor final class SidebarViewportApplication: NSApplication {
    var fixtureModalWindow: NSWindow?
    override var modalWindow: NSWindow? { fixtureModalWindow ?? super.modalWindow }
}
@MainActor final class SidebarViewportWindow: NSWindow {
    var fixtureKey = true
    var pointer = NSPoint(x: -1000, y: -1000)
    override var isKeyWindow: Bool { fixtureKey }
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    var fixtureSheet: NSWindow?
    override var attachedSheet: NSWindow? { fixtureSheet ?? super.attachedSheet }
}

/// Exercise the actual horizontal scroll view, including its first layout.
/// No browser page or screen capture is required.
@MainActor enum SpaceDockChecks {
    static func run(_ check: (Bool, String) -> Void) async {
        let store = BrowserStore(isPrivate: true, pageEngine: .chromium)
        let spaces = (1...15).map { Space(name: "Space \($0)") }
        var session = store.session
        session.spaces = spaces
        session.activateSpace(spaces.last!.id)
        store.session = session
        store.sidebarVisible = true
        let chrome = NativeWindowChrome(), reveal = SidebarRevealController()
        let content = NSHostingView(rootView: GeometryReader { geometry in
            BrowserSidebar(store: store, chrome: chrome, reveal: reveal,
                           width: geometry.size.width, windowHeight: geometry.size.height,
                           motion: nil, interactionBlocked: false, resizing: false)
        }.environmentObject(UpdateController(installedTag: "test")))
        content.safeAreaRegions = []
        content.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        defer { window.contentView = nil; window.close(); store.shutdown() }
        func settle() async {
            for _ in 0..<12 {
                content.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        func horizontalScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.frame.width > scroll.contentSize.width + 50, scroll.frame.height < 50 { return scroll }
            for child in view.subviews {
                if let match = horizontalScroll(child) { return match }
            }
            return nil
        }
        await settle()
        guard let scroll = horizontalScroll(content), let document = scroll.documentView else {
            check(false, "An overflowing Space dock is present in the mounted sidebar")
            return
        }
        func visible(_ index: Int) -> Bool {
            // Space icons are 24 points wide, with a fixed five-point gap.
            let leading = CGFloat(index) * 29
            let rect = scroll.documentVisibleRect
            return document === scroll.documentView && rect.minX <= leading + 0.5 && rect.maxX >= leading + 23.5
        }
        check(abs(document.frame.width - CGFloat(spaces.count * 29 - 5)) < 0.5,
              "The measured footer width matches the mounted Space icon grid")
        check(visible(14), "Restoring a crowded sidebar reveals its last active Space before switching")
        store.session.activateSpace(spaces[8].id)
        await settle()
        check(visible(8), "A selection change reveals the chosen Space")
        let wide = scroll.contentSize.width
        let originalOffset = scroll.documentVisibleRect.minX
        window.setContentSize(NSSize(width: 330, height: 640))
        await settle()
        check(visible(8) && abs(scroll.documentVisibleRect.minX - originalOffset) < 0.5,
              "A small resize leaves an already visible selection at rest")
        var stayedVisible = true
        for width: CGFloat in [312, 286, 260, 236, 208, 196] {
            window.setContentSize(NSSize(width: width, height: 640))
            await settle()
            if !visible(8) { stayedVisible = false }
        }
        check(scroll.contentSize.width < wide && stayedVisible, "Narrowing the sidebar keeps the active Space fully visible")
        let beforeDownload = scroll.contentSize.width
        store.downloads = [DownloadItem(destination: URL(fileURLWithPath: "/unused/space-dock.txt"),
                                        profileID: store.activeProfileID, state: .canceled)]
        await settle()
        check(scroll.contentSize.width < beforeDownload && visible(8),
              "Showing Downloads in the footer keeps the active Space visible at minimum width")
        store.downloads.removeAll()
        await settle()
        check(abs(scroll.contentSize.width - beforeDownload) < 0.5 && visible(8),
              "Removing Downloads returns the available width without losing the active icon")
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        store.session.spaces[3].name = "Renamed"
        await settle()
        check(visible(0) && !visible(8), "Manual scrolling survives unrelated Space edits")
        store.session.activateSpace(spaces[13].id)
        await settle()
        check(visible(13), "Switching after a manual scroll brings the selection back into view")
        store.session.spaces.swapAt(13, 1)
        await settle()
        check(visible(1), "Reordering Spaces brings the active icon to its new position")
        check(store.views.isEmpty && store.privateDataStore == nil && !window.isVisible,
              "Space dock checks require neither a website nor a visible window")
    }
}

/// WebKit briefly has the old document while the window adds or removes
/// title bar clearance. Exercise the real cover with owned pixel markers.
@MainActor enum SidebarCoverChecks {
    static func run(_ check: (Bool, String) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for (width, height, extra, header) in [(434, 366, 156, 20), (505, 340, 236, 32), (640, 600, 312, 32)] {
            let pinned = NSSize(width: width, height: height)
            let hidden = NSSize(width: width + extra, height: height - header)
            for (from, to, action) in [(pinned, hidden, "hide"), (hidden, pinned, "pin")] {
                let image = NSImage(size: from, flipped: false) { bounds in
                    NSColor.black.setFill(); bounds.fill()
                    NSColor.green.setFill()
                    NSRect(x: bounds.maxX - 166, y: bounds.height - 16, width: 58, height: 12).fill()
                    NSColor.red.setFill()
                    NSRect(x: bounds.maxX - 20, y: 80, width: 8, height: 90).fill()
                    NSColor.blue.setFill()
                    NSRect(x: bounds.maxX - 160, y: 12, width: 120, height: 8).fill()
                    return true
                }
                let host = NSView(frame: NSRect(origin: .zero, size: from))
                window.contentView?.addSubview(host)
                defer { host.removeFromSuperview() }
                let cover = SidebarViewportTransition.FrameView(snapshot: image, paper: .black)
                host.addSubview(cover)
                host.setFrameSize(to)
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    check(false, "Sidebar cover provides an offscreen bitmap")
                    continue
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                func pixel(right: Int, top: Int) -> NSColor {
                    let x = bitmap.pixelsWide - 1 - Int(CGFloat(right) * CGFloat(bitmap.pixelsWide) / to.width)
                    let y = Int(CGFloat(top) * CGFloat(bitmap.pixelsHigh) / to.height)
                    return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) ?? .black
                }
                let name = "\(action) at \(width) pt"
                check([5, 10, 14].allSatisfy { pixel(right: 130, top: $0).greenComponent > 0.7 },
                      "The full first row stays below the toolbar on \(name)")
                check(pixel(right: 16, top: Int(to.height) - 110).redComponent > 0.7 &&
                      pixel(right: 130, top: Int(to.height) - 16).blueComponent > 0.7 &&
                      cover.frame == host.bounds && cover.hitTest(.zero) == nil,
                      "Right and bottom markers stay aligned without blocking input on \(name)")
            }
        }
    }
}

/// Actual production root in an owned, never-shown window. No user profile or desktop control.
@main struct SidebarLayoutChecks {
    @MainActor static func main() async throws {
        let application = SidebarViewportApplication.shared as! SidebarViewportApplication
        application.setActivationPolicy(.prohibited)
        setbuf(stdout, nil)
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print("\(ok ? "PASS" : "FAIL"): \(name)")
            if !ok { failures += 1 }
        }
        func settle() async { for _ in 0..<12 { try? await Task.sleep(for: .milliseconds(10)) } }
        func descendants<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
            (root as? T).map { [$0] } ?? root.subviews.flatMap { descendants($0, type) }
        }
        SidebarCoverChecks.run(check)
        await SpaceDockChecks.run(check)
        let store = BrowserStore(isPrivate: true)
        store.onboardingVisible = false
        var appearance = store.appearance; appearance.animationsEnabled = false; store.appearance = appearance
        let suite = "Alcove.SidebarLayoutChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(236.0, forKey: "sidebarWidth")
        let pageID = store.selectedID!
        store.update(pageID) { $0.url = "about:blank" }
        let web = store.view(for: pageID)
        let hosting = NSHostingView(rootView: BrowserUI(store: store, sidebarDefaults: defaults)
            .environmentObject(UpdateController(installedTag: "test")))
        hosting.safeAreaRegions = []; hosting.sizingOptions = []
        let window = SidebarViewportWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.contentView = hosting
        await settle()
        // Exercise an initially idle web view whose owned document arrives later.
        let ownedLoad = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            web.loadHTMLString("<input id='owned' value='before'><div style='height:6000px'></div>", baseURL: nil)
        }
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        var ownedReady = false
        while !ownedReady && ContinuousClock.now < readyDeadline {
            ownedReady = (try? await web.evaluateJavaScript("document.readyState !== 'loading' && document.getElementById('owned') !== null")) as? Bool == true
            if !ownedReady { try? await Task.sleep(for: .milliseconds(20)) }
        }
        check(ownedReady, "Owned form is ready before layout and page-state assertions")
        guard ownedReady else { ownedLoad.cancel(); window.contentView = nil; window.close(); store.shutdown(); exit(1) }
        await ownedLoad.value
        _ = try await web.evaluateJavaScript("document.getElementById('owned').value='kept'; window.scrollTo(0,600)")
        await settle()
        for crowded in [false, true] {
            var library = store.library
            library.favoriteTabs = crowded ? (0..<24).map { index in
                var tab = BrowserCore.Tab(title: "Favorite \(index)", url: "about:blank", pinned: true)
                tab.favorite = true; return tab
            } : []
            store.library = library
            if crowded {
                store.session.spaces[store.spaceIndex].tabs += (0..<40).map {
                    BrowserCore.Tab(title: "Owned row \($0)", url: "about:blank", pinned: $0 < 10)
                }
            }
            for scale in [1.0, 1.35] {
                appearance.textScale = scale; store.appearance = appearance
                for size in [NSSize(width: 1260, height: 820), NSSize(width: 960, height: 494), NSSize(width: 760, height: 400)] {
                    var publications = 0
                    let subscription = store.objectWillChange.sink { publications += 1 }
                    window.setContentSize(size); hosting.layoutSubtreeIfNeeded(); await settle()
                    let bounds = hosting.convert(hosting.bounds, to: nil)
                    let menus = descendants(hosting, NSPopUpButton.self)
                    let rects = menus.map { $0.convert($0.bounds, to: nil) }
                    let inside = rects.count >= 2 && rects.allSatisfy {
                        $0.width > 0 && $0.height > 0 && $0.minX >= bounds.minX - 0.5 && $0.maxX <= bounds.maxX + 0.5 &&
                        $0.minY >= bounds.minY - 0.5 && $0.maxY <= bounds.maxY + 0.5
                    }
                    if !inside { print("VIEWPORT", bounds, "MENUS", rects) }
                    let name = "\(Int(size.width))×\(Int(size.height)) text\(scale) \(crowded ? "crowded" : "empty")"
                    check(inside, "Sidebar Space and footer menus fit actual viewport at \(name)")
                    check(publications == 0 && store.views[pageID] === web && web.window === window && defaults.double(forKey: "sidebarWidth") == 236,
                          "Resizing \(name) retains website/default width without publishing store state")
                    subscription.cancel()
                }
            }
        }
        let pageState = try await web.evaluateJavaScript("document.getElementById('owned').value+'|'+window.scrollY") as? String
        check(pageState == "kept|600", "Short-window layout preserves the actual page form and scroll position")

        window.setContentSize(NSSize(width: 1260, height: 820)); await settle()
        guard let grip = descendants(hosting, SidebarResizeHandle.Handle.self).first else { fatalError("Missing production divider") }
        func hit(atX x: CGFloat) -> NSView? {
            let point = NSPoint(x: x, y: window.contentView!.bounds.midY)
            return hosting.hitTest(hosting.superview?.convert(point, from: nil) ?? point)
        }
        let pageStart = web.convert(web.bounds, to: nil).minX
        check((1...13).allSatisfy { hit(atX: pageStart - CGFloat($0)) === grip },
              "The pinned divider can be dragged throughout the gap right up to the page")
        let pageHit = hit(atX: pageStart + 2)
        check(pageHit === web || pageHit?.isDescendant(of: web) == true,
              "The page receives clicks just inside its leading edge")
        func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
        func saved() -> Double { defaults.double(forKey: "sidebarWidth") }
        check(grip.isAccessibilityElement() && grip.accessibilityRole() == .splitter && grip.accessibilityOrientation() == .vertical,
              "Actual divider is an exposed vertical accessibility splitter")
        check(number(grip.accessibilityValue()) == 236 && number(grip.accessibilityMinValue()) == 196 && number(grip.accessibilityMaxValue()) == 360,
              "Accessible width and bounds match the actual sidebar")
        check(grip.accessibilityPerformIncrement() && saved() == 248, "AX increment persists a 12-point width change")
        check(grip.accessibilityPerformIncrement() && saved() == 260, "Synchronous AX increments accumulate before SwiftUI redraw")
        check(grip.accessibilityPerformDecrement() && saved() == 248, "AX decrement persists a 12-point width change")
        grip.setAccessibilityValue(999 as NSNumber)
        check(saved() == 360 && number(grip.accessibilityValue()) == 360, "AX numeric width clamps to maximum")
        grip.setAccessibilityValue(-100 as NSNumber)
        check(saved() == 196, "AX numeric width clamps to minimum")
        grip.setAccessibilityValue(280 as NSNumber)
        let beforeInvalid = saved()
        for invalid: Any in ["300", true, Double.nan, Double.infinity] { grip.setAccessibilityValue(invalid) }
        check(saved() == beforeInvalid, "AX setter rejects text, boolean and nonfinite widths")
        let reset = grip.accessibilityCustomActions()?.first { $0.name == "Reset Sidebar Width" }
        check(reset?.handler?() == true && saved() == 236, "Accessible reset restores the default width")
        window.setContentSize(NSSize(width: 500, height: 400))
        check(number(grip.accessibilityMaxValue()) == 225, "AX bounds read the native viewport before SwiftUI catches up")
        grip.setAccessibilityValue(999 as NSNumber)
        check(saved() == 225 && number(grip.accessibilityValue()) == 225, "AX setting clamps to the current native viewport")
        window.setContentSize(NSSize(width: 1260, height: 820)); await settle()
        grip.setAccessibilityValue(236 as NSNumber); await settle()
        grip.setAccessibilityFocused(true)
        check(window.firstResponder === grip && grip.isAccessibilityFocused(), "AX focus takes actual divider keyboard focus")
        check(grip.focusRingType == .exterior && !grip.focusRingMaskBounds.isEmpty, "Focused divider provides a native focus-ring mask")
        let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)!
        grip.keyDown(with: right); grip.keyDown(with: right)
        check(saved() == 260, "Repeated idle arrow-key steps accumulate without redraw")
        store.commandVisible = true
        let beforeBlocked = saved()
        let blockedResult = grip.accessibilityPerformIncrement()
        grip.setAccessibilityValue(340 as NSNumber)
        check(!blockedResult && saved() == beforeBlocked, "Presented overlay immediately rejects stale AX actions")
        await settle()
        check(window.firstResponder !== grip && !grip.isAccessibilityFocused(), "Blocking an interaction releases divider focus")
        store.commandVisible = false; store.sidebarVisible = false; await settle()
        check(!grip.accessibilityPerformIncrement() && !grip.isAccessibilityEnabled(), "Hidden divider cannot resize through accessibility")

        window.pointer = NSPoint(x: 4, y: 100)
        descendants(hosting, SidebarTracking.Host.self).forEach { $0.updateTrackingAreas() }
        await settle(); await settle()
        check(grip.convert(grip.bounds, to: nil).midX > 0, "Owned root reveals its floating sidebar for focus checks")
        let floatingEdge = grip.convert(grip.bounds, to: nil).maxX
        check(grip.bounds.width == 6 && hit(atX: floatingEdge - 2) === grip && hit(atX: floatingEdge + 2) !== grip,
              "A floating divider keeps its six-point strip and leaves the exposed web page clickable")
        window.makeFirstResponder(grip)
        window.pointer = NSPoint(x: 600, y: 100)
        descendants(hosting, SidebarTracking.Host.self).forEach { $0.updateTrackingAreas() }
        await settle(); await settle(); await settle()
        check(window.firstResponder === grip && grip.convert(grip.bounds, to: nil).midX > 0,
              "Actual keyboard focus holds the floating sidebar open outside its bounds")
        for size in [NSSize(width: 960, height: 494), NSSize(width: 760, height: 400)] {
            window.setContentSize(size); await settle()
            let bounds = hosting.convert(hosting.bounds, to: nil)
            let menus = descendants(hosting, NSPopUpButton.self)
            check(menus.count >= 2 && menus.allSatisfy { bounds.contains($0.convert($0.bounds, to: nil)) },
                  "Focused floating sidebar retains footer in \(Int(size.width))×\(Int(size.height)) viewport")
        }
        grip.setAccessibilityFocused(false)
        await settle(); await settle(); await settle()
        check(window.firstResponder !== grip && grip.convert(grip.bounds, to: nil).midX < 0,
              "Releasing accessibility focus permits the floating sidebar to hide")
        func updatePointer(_ x: CGFloat) async {
            window.pointer = NSPoint(x: x, y: 100)
            descendants(hosting, SidebarTracking.Host.self).forEach { $0.updateTrackingAreas() }
            await settle(); await settle(); await settle()
        }
        func extensionButtonPositions() -> [CGFloat] {
            descendants(hosting, NSButton.self).filter { $0.accessibilityLabel() == "Extensions" }
                .map { $0.convert($0.bounds, to: nil).midX }
        }
        await updatePointer(4)
        let floatingExtensions = extensionButtonPositions()
        guard let pinButton = descendants(hosting, NSButton.self).first(where: { $0.accessibilityLabel() == "Pin Sidebar" }) else {
            check(false, "The revealed sidebar has a Pin Sidebar button")
            window.contentView = nil; window.close(); store.shutdown(); exit(1)
        }
        check(pinButton.isEnabled && pinButton.toolTip == "Pin Sidebar" && pinButton.bounds.width >= 20,
              "The floating sidebar exposes a full-width Pin Sidebar button")
        let keyboardFocus = window.makeFirstResponder(pinButton)
        await updatePointer(600)
        check(keyboardFocus && window.firstResponder === pinButton && !store.sidebarVisible &&
              grip.convert(grip.bounds, to: nil).midX > 0,
              "Keyboard focus keeps the floating pin button reachable after leaving the edge")
        pinButton.performClick(nil)
        await updatePointer(600)
        let pinnedExtensions = extensionButtonPositions()
        check(store.sidebarVisible && grip.convert(grip.bounds, to: nil).midX > 0,
              "Pin Sidebar keeps the edge-revealed panel docked after the pointer leaves")
        check(floatingExtensions.count == 1 && floatingExtensions[0] > saved() &&
              pinnedExtensions.count == 1 && pinnedExtensions[0] < saved(),
              "Pinning moves the single Extensions button from the title bar to the sidebar")
        check(pinButton.window === window && pinButton.accessibilityLabel() == "Hide Sidebar" && pinButton.isEnabled,
              "The pin control remains mounted and becomes Hide Sidebar")
        pinButton.performClick(nil)
        await settle()
        check(!store.sidebarVisible && grip.convert(grip.bounds, to: nil).midX < 0 &&
              !pinButton.isEnabled && window.firstResponder !== pinButton,
              "The same docked button hides the sidebar again and retires its action")
        store.sidebarVisible = true; await settle()
        let focusedWhenPinned = window.makeFirstResponder(pinButton)
        store.sidebarVisible = false; await settle()
        check(focusedWhenPinned && window.firstResponder !== pinButton && !pinButton.isEnabled,
              "Hiding from outside the focused toolbar releases its keyboard focus")
        let retained = try await web.evaluateJavaScript("document.getElementById('owned').value+'|'+window.scrollY") as? String
        check(store.views[pageID] === web && retained == "kept|600",
              "Pinning and hiding preserve the form and scroll position of the mounted page")
        store.sidebarVisible = true; await settle()
        grip.setAccessibilityValue(236 as NSNumber); await settle()
        let modal = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: false)
        modal.isReleasedWhenClosed = false
        func mouse(_ type: NSEvent.EventType, x: CGFloat, in owner: NSWindow? = nil) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 100), modifierFlags: [], timestamp: 0,
                windowNumber: (owner ?? window).windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        }
        // Override native modality attributes only; never present a sheet or enter a modal loop.
        grip.mouseDown(with: mouse(.leftMouseDown, x: 200)); grip.mouseDragged(with: mouse(.leftMouseDragged, x: 220))
        window.fixtureSheet = modal
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
        check(window.firstResponder !== grip && !grip.isAccessibilityEnabled(), "Entering native sheet modality releases divider focus and disables actions")
        grip.mouseUp(with: mouse(.leftMouseUp, x: 220))
        check(saved() == 236, "Native sheet entry cancels a held resize before late release")
        check(!grip.accessibilityPerformIncrement() && saved() == 236, "A retained AX increment cannot resize behind a native sheet")
        check(!grip.accessibilityPerformDecrement() && saved() == 236, "A retained AX decrement cannot resize behind a native sheet")
        check(reset?.handler?() == false && saved() == 236, "A retained reset action cannot resize behind a native sheet")
        grip.setAccessibilityValue(340 as NSNumber)
        check(saved() == 236, "A retained AX value setter cannot resize behind a native sheet")
        window.makeFirstResponder(nil); grip.setAccessibilityFocused(true)
        check(window.firstResponder !== grip && !grip.isAccessibilityFocused(), "AX focus cannot reacquire a native sheet's blocked parent")
        window.fixtureSheet = nil
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        grip.mouseUp(with: mouse(.leftMouseUp, x: 220))
        check(saved() == 236, "Ending native modality never revives an abandoned gesture")
        grip.setAccessibilityValue(236 as NSNumber)
        check(grip.accessibilityPerformIncrement() && saved() == 248, "Normal divider actions recover after native sheet completion")
        grip.setAccessibilityValue(236 as NSNumber); await settle()
        application.fixtureModalWindow = modal; window.fixtureKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        check(!grip.isAccessibilityEnabled() && !grip.accessibilityPerformIncrement() && saved() == 236,
              "A different application-modal window blocks retained divider actions")
        grip.setAccessibilityValue(340 as NSNumber)
        check(reset?.handler?() == false && saved() == 236, "App-modal state blocks retained setter and reset commands")
        grip.setAccessibilityFocused(true)
        check(window.firstResponder !== grip && !grip.isAccessibilityFocused(), "AX focus cannot reacquire an application-modal dialog's parent")
        application.fixtureModalWindow = nil; window.fixtureKey = true
        check(grip.accessibilityPerformIncrement() && saved() == 248, "Divider actions recover after application modality ends")
        modal.close()
        let beforeClose = saved()
        window.close()
        check(!grip.accessibilityPerformIncrement() && saved() == beforeClose, "Closed-window divider rejects retained AX actions")
        grip.removeFromSuperview()
        check(!grip.accessibilityPerformIncrement() && saved() == beforeClose, "Detached divider rejects retained AX actions")
        window.contentView = nil; window.close(); store.shutdown()

        defaults.set(236.0, forKey: "sidebarWidth")
        let dataRoot = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-sidebar-windows-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dataRoot) }
        let key = SymmetricKey(size: .bits256)
        let root = BrowserStore(dataRoot: dataRoot, keyProvider: { _ in key })
        root.finishOnboarding()
        let owner = BrowserWindowOwner(store: root)
        let left = try owner.acquirePrimaryStore()
        let rightMember = try owner.acquirePrimaryStore(copying: root)
        defer { owner.release(left.lease); owner.release(rightMember.lease) }
        func mount(_ store: BrowserStore) -> SidebarViewportWindow {
            let host = NSHostingView(rootView: BrowserUI(store: store, sidebarDefaults: defaults)
                .environmentObject(UpdateController(installedTag: "test")))
            host.safeAreaRegions = []; host.sizingOptions = []
            let window = SidebarViewportWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 820),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
            window.contentView = host
            return window
        }
        let leftWindow = mount(left.store)
        let rightWindow = mount(rightMember.store)
        defer {
            leftWindow.contentView = nil; leftWindow.close()
            rightWindow.contentView = nil; rightWindow.close()
        }
        await settle()
        guard let leftGrip = descendants(leftWindow.contentView!, SidebarResizeHandle.Handle.self).first,
              let rightGrip = descendants(rightWindow.contentView!, SidebarResizeHandle.Handle.self).first else {
            fatalError("Missing grouped window dividers")
        }
        check(number(leftGrip.accessibilityValue()) == 236 && number(rightGrip.accessibilityValue()) == 236,
              "Two existing normal windows start at the saved default width")
        leftGrip.setAccessibilityValue(320 as NSNumber)
        await settle()
        check(number(leftGrip.accessibilityValue()) == 320 && saved() == 320,
              "Resizing one normal window updates its width and the default for future windows")
        check(number(rightGrip.accessibilityValue()) == 236,
              "Resizing one normal window leaves the other open window's sidebar in place")
        rightGrip.mouseDown(with: mouse(.leftMouseDown, x: 236, in: rightWindow))
        rightGrip.mouseUp(with: mouse(.leftMouseUp, x: 236, in: rightWindow))
        await settle()
        check(rightWindow.firstResponder === rightGrip && number(rightGrip.accessibilityValue()) == 236 && saved() == 320,
              "Clicking the other divider focuses it without replacing the default width")
        rightGrip.mouseDown(with: mouse(.leftMouseDown, x: 236, in: rightWindow))
        rightGrip.mouseDragged(with: mouse(.leftMouseDragged, x: 268, in: rightWindow))
        await settle()
        check(number(rightGrip.accessibilityValue()) == 268 && rightMember.store.windowSidebarWidth == 236,
              "The second window follows a drag without committing its temporary width")
        rightGrip.mouseUp(with: mouse(.leftMouseUp, x: 236, in: rightWindow))
        await settle()
        check(number(rightGrip.accessibilityValue()) == 236 && number(leftGrip.accessibilityValue()) == 320 && saved() == 320,
              "Returning the divider to its starting position keeps both widths and the default")
        let next = try owner.acquirePrimaryStore(copying: root)
        let nextWindow = mount(next.store)
        defer { nextWindow.contentView = nil; nextWindow.close(); owner.release(next.lease) }
        await settle()
        guard let nextGrip = descendants(nextWindow.contentView!, SidebarResizeHandle.Handle.self).first else {
            fatalError("Missing new window divider")
        }
        check(number(nextGrip.accessibilityValue()) == 320, "A new normal window uses the latest saved default width")
        let localReset = leftGrip.accessibilityCustomActions()?.first { $0.name == "Reset Sidebar Width" }
        let didReset = localReset?.handler?() == true
        await settle()
        check(didReset && saved() == 236 && number(leftGrip.accessibilityValue()) == 236 &&
              number(nextGrip.accessibilityValue()) == 320, "Reset resizes the invoking sidebar without resizing other open windows")

        leftGrip.setAccessibilityValue(268 as NSNumber)
        rightMember.store.sidebarVisible = false
        let originalIDs = [left.store, rightMember.store, next.store].compactMap(\.windowGroupID)
        root.shutdown()
        defaults.set(296.0, forKey: "sidebarWidth")
        let reopenedRoot = BrowserStore(dataRoot: dataRoot, keyProvider: { _ in key })
        let reopenedOwner = BrowserWindowOwner(store: reopenedRoot)
        let restored = try reopenedOwner.restorePrimaryStores()
        let reopenedWindows = restored.map { mount($0.store) }
        defer {
            for window in reopenedWindows { window.contentView = nil; window.close() }
            for entry in restored { reopenedOwner.release(entry.lease) }
        }
        await settle()
        let restoredWidths = reopenedWindows.map { window in
            number(descendants(window.contentView!, SidebarResizeHandle.Handle.self).first?.accessibilityValue())
        }
        check(originalIDs.count == 3 && restored.map(\.store.windowGroupID) == originalIDs.map(Optional.some),
              "The same three normal windows come back from the encrypted workspace")
        check(restoredWidths == [268, 236, 320] && saved() == 296,
              "Relaunch restores both resized and untouched sidebar widths without changing the default")
        check(restored.map(\.store.sidebarVisible) == [true, false, true],
              "Relaunch keeps a collapsed sidebar local to its original window")
        if failures > 0 { exit(1) }
    }
}
