import AppKit
import SwiftUI
import WebKit
import BrowserCore

@MainActor private final class ReviewPlayerWebView: WKWebView {
    var state: WKMediaPlaybackState = .playing
    @objc(_isPlayingAudio) func testCachedAudioState() -> Bool { state == .playing }
    var suspensions: [Bool] = []
    var pauses = 0
    var delayResume = false
    var resumeReply: (@MainActor @Sendable () -> Void)?
    var delayState = false
    var stateReply: (@MainActor (WKMediaPlaybackState) -> Void)?
    override var url: URL? { URL(string: "about:blank") }
    override func requestMediaPlaybackState(completionHandler: @escaping @MainActor (WKMediaPlaybackState) -> Void) {
        if delayState { stateReply = completionHandler } else { completionHandler(state) }
    }
    override func setAllMediaPlaybackSuspended(_ suspended: Bool, completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        suspensions.append(suspended); state = suspended ? .suspended : (pauses == 0 ? .playing : .paused)
        if !suspended && delayResume { resumeReply = completionHandler } else { completionHandler?() }
    }
    override func pauseAllMediaPlayback(completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        pauses += 1; state = .paused; completionHandler?()
    }
}

@main struct SidebarMiniPlayerReviewChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func effect(milliseconds: Int = 1200, _ predicate: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
            while ContinuousClock.now < deadline { if predicate() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        func fixture() -> (BrowserStore, UUID, ReviewPlayerWebView, UUID, ReviewPlayerWebView, UUID) {
            let store = BrowserStore(isPrivate: true)
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            let a = store.newTab(), b = store.newTab(), foreground = store.newTab()
            store.update(a) { $0.title = "Review Player A" }; store.update(b) { $0.title = "Review Player B" }
            let first = ReviewPlayerWebView(), second = ReviewPlayerWebView()
            store.registerView(first, for: a, profile: store.activeProfileID)
            store.registerView(second, for: b, profile: store.activeProfileID)
            return (store, a, first, b, second, foreground)
        }
        func controls(_ root: NSView) -> [SidebarMiniPlayerControls.Controls] {
            if let found = root as? SidebarMiniPlayerControls.Controls { return [found] }
            return root.subviews.flatMap(controls)
        }
        func title(_ view: SidebarMiniPlayerControls.Controls) -> String {
            view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.first ?? ""
        }
        func host(_ store: BrowserStore) -> (NSWindow, NSView) {
            let window = NSWindow(contentRect: NSRect(x: 20, y: 30, width: 260, height: 700), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let sidebar = BrowserSidebar(store: store, chrome: NativeWindowChrome(), reveal: SidebarRevealController(), width: 260, windowHeight: 700, motion: nil, interactionBlocked: false, resizing: false)
            let content = NSHostingView(rootView: sidebar.environmentObject(UpdateController(installedTag: "v0.24.0-preview.1")))
            window.contentView = content; window.orderFrontRegardless(); content.layoutSubtreeIfNeeded()
            return (window, content)
        }
        for action in 0..<3 {
            let (store, a, first, b, second, foreground) = fixture()
            let player = store.sidebarMiniPlayer
            let (window, content) = host(store)
            defer { window.contentView = nil; window.close(); store.shutdown() }
            let ready = await effect { content.layoutSubtreeIfNeeded(); return controls(content).contains { title($0) == "Review Player A" } }
            guard ready, let old = controls(content).first(where: { title($0) == "Review Player A" }) else {
                check(false, "Actual native Player A actions are available for retained-action regression"); continue
            }
            let retained = [old.toggle, old.show, old.close][action]
            first.state = .none; store.invalidateDocumentIdentity(for: first)
            await player.refresh()
            check(player.entry?.id == b, "The next background player B is adopted while the third tab stays in front")
            retained?()
            check(player.entry?.id == b && second.suspensions.isEmpty && second.pauses == 0 && store.focusedID == foreground,
                  "Retained Player A \(["Pause", "Show", "Close"][action]) cannot alter newly adopted Player B")
            if action == 0 {
                let newReady = await effect { content.layoutSubtreeIfNeeded(); return controls(content).contains { title($0) == "Review Player B" } }
                let next = controls(content).first { title($0) == "Review Player B" }
                check(newReady && next !== old, "A newly adopted player gets a new native control identity instead of retargeting held buttons")
            }
            _ = a
        }
        do {
            let (store, a, _, _, second, foreground) = fixture(); defer { store.shutdown() }
            second.state = .none
            store.splitGroups = [BrowserSplitLayout(spaceID: store.space.id, axis: .columns, tabIDs: [a, foreground], focusedTabID: foreground)]
            let player = store.sidebarMiniPlayer; await player.refresh()
            check(store.visiblePaneIDs.contains(a) && store.focusedID == foreground && player.entry == nil,
                  "A visibly mounted but unfocused split pane is excluded from background Mini Player discovery")
        }
        do {
            let (store, a, first, _, second, foreground) = fixture(); defer { store.shutdown() }
            second.state = .none
            let player = store.sidebarMiniPlayer; await player.refresh(); player.toggle()
            store.splitGroups = [BrowserSplitLayout(spaceID: store.space.id, axis: .columns, tabIDs: [a, foreground], focusedTabID: foreground)]
            await player.refresh()
            check(player.entry == nil && first.pauses == 1 && first.suspensions == [true, false] && first.state == .paused && store.focusedID == foreground,
                  "Showing a held media page in an unfocused split pane releases its hold and preserves pause")
        }
        do {
            let (store, a, first, _, second, foreground) = fixture()
            second.state = .none
            let player = store.sidebarMiniPlayer
            let (window, content) = host(store)
            defer { window.contentView = nil; window.close(); store.shutdown() }
            let ready = await effect { content.layoutSubtreeIfNeeded(); return player.entry?.id == a }
            check(ready, "The actual sidebar owns the background player before a split membership change")
            player.toggle()
            store.splitGroups = [BrowserSplitLayout(spaceID: store.space.id, axis: .columns, tabIDs: [a, foreground], focusedTabID: foreground)]
            let released = await effect(milliseconds: 600) { player.entry == nil && first.suspensions == [true, false] }
            check(released && store.focusedID == foreground, "Changing visible split membership without moving focus promptly revokes the sidebar hold")
        }
        do {
            let reveal = SidebarRevealController(enabled: true)
            reveal.edgeEntered()
            guard await effect({ reveal.revealed }) else { check(false, "Reveal timer presents the owned focus fixture"); throw CocoaError(.coderInvalidValue) }
            reveal.setKeyboardFocus(true); reveal.edgeExited()
            let view = SidebarMiniPlayerControls.Controls(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
            view.focusChanged = { reveal.setKeyboardFocus($0, source: $1) }
            SidebarMiniPlayerControls.dismantleNSView(view, coordinator: ())
            try await Task.sleep(for: .milliseconds(320))
            check(reveal.revealed, "Retiring a Mini Player that never owned focus cannot release the resize handle's floating-sidebar focus hold")
            reveal.reset()
        }
        do {
            let (store, _, first, _, second, _) = fixture(); defer { store.shutdown() }
            second.state = .none
            let player = store.sidebarMiniPlayer; await player.refresh(); player.toggle()
            first.delayResume = true; player.toggle(); player.invalidate(for: first)
            first.resumeReply?(); first.resumeReply = nil
            check(first.suspensions == [true, false] && player.entry == nil && !player.busy,
                  "Retiring an in-flight Play sends exactly one native resume for its single pause")
        }
        do {
            let (store, _, first, _, second, _) = fixture(); defer { store.shutdown() }
            second.state = .none; first.delayState = true
            let player = store.sidebarMiniPlayer
            let pending = Task { await player.refresh() }
            guard await effect({ first.stateReply != nil }) else { check(false, "A pending inventory request exists for teardown regression"); throw CocoaError(.coderInvalidValue) }
            player.invalidate(); first.stateReply?(.playing); first.stateReply = nil
            await pending.value
            check(player.entry == nil, "Disappearing with no current card retires an in-flight inventory result")
        }
        print("Sidebar Mini Player review checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
