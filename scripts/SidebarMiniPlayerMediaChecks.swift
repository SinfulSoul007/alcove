import AppKit
import SwiftUI
import WebKit
import CryptoKit
import BrowserCore

private enum MiniMediaError: Error { case timeout(String) }

/// Real decoded loopback audio in the actual browser root. No playback API is
/// overridden. Physical input and sound-output quality remain separate gates.
@main struct SidebarMiniPlayerMediaChecks {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Native Mini Player media fixture:", error); exit(1) }
        }
        NSApplication.shared.run()
        print("FAIL: Mini Player event loop ended before its summary"); exit(1)
    }

    @MainActor static func run() async throws {
        guard let raw = ProcessInfo.processInfo.environment["ALCOVE_LIVE_MEDIA_URL"], let baseAddress = URL(string: raw) else { throw CocoaError(.fileNoSuchFile) }
        let address = baseAddress.appendingPathComponent("mini-player")
        let owned = try OwnedWebsiteStores()
        guard await owned.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func eventually(_ name: String, _ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if await condition() { return }; try await Task.sleep(for: .milliseconds(20)) }
            throw MiniMediaError.timeout(name)
        }
        func state(_ web: WKWebView) async -> WKMediaPlaybackState {
            await withCheckedContinuation { reply in web.requestMediaPlaybackState { reply.resume(returning: $0) } }
        }
        func time(_ web: WKWebView) async throws -> Double {
            (try await web.evaluateJavaScript("document.getElementById('player').currentTime") as? NSNumber)?.doubleValue ?? -1
        }
        func advances(_ web: WKWebView) async throws -> Bool {
            let first = try await time(web)
            try await Task.sleep(for: .milliseconds(220))
            let last = try await time(web)
            let observed = first >= 0 && last >= 0 && abs(last - first) > 0.025
            if !observed {
                let dom = try await web.evaluateJavaScript("JSON.stringify({paused:document.getElementById('player').paused,time:document.getElementById('player').currentTime,readyState:document.getElementById('player').readyState,audioSession:navigator.audioSession?.state??'unsupported'})")
                print("MINI_CLOCK_TRACE_AT_220", web.url?.path ?? "none", first, last, dom ?? "unknown")
                if try await web.evaluateJavaScript("document.getElementById('player').paused") as? Bool == false {
                    for sample in 0..<8 {
                        try await Task.sleep(for: .milliseconds(250)); let later = try await time(web)
                        print("MINI_CLOCK_TRACE_LATER", sample, first, later)
                        if abs(later - first) > 0.025 { break }
                    }
                }
            }
            return observed
        }
        func buttons(_ root: NSView) -> [NSButton] {
            (root as? NSButton).map { [$0] } ?? root.subviews.flatMap(buttons)
        }
        func exercise(isPrivate: Bool) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.MiniMedia." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in
                precondition(!isPrivate, "Private Mini Player requested a normal key"); return key
            })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.suspendTabs = false; store.preferences.archiveAfterDays = 0
            if !isPrivate { let profile = try store.createProfile(name: "Owned Mini Player"); try owned.register(profile) }
            let suite = "dev.alcove.owned-mini-media." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            let window = NSWindow(contentRect: NSRect(x: 70, y: 90, width: 1000, height: 700), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = NSHostingView(rootView: BrowserUI(store: store, sidebarDefaults: defaults).environmentObject(UpdateController(installedTag: "v0.24.0-preview.1")))
            window.contentView = content; window.orderFrontRegardless()
            if ProcessInfo.processInfo.environment["ALCOVE_MINI_CAPTURE_ROOT"] != nil {
                window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
                try await eventually("foreground owned Mini Player capture window") { NSApp.isActive && window.isKeyWindow }
            }
            defer {
                window.contentView = nil; window.close(); store.shutdown()
                defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root)
            }
            let scope = isPrivate ? "Private" : "Protected normal"
            let source = store.newTab(url: address)
            let web = store.view(for: source)
            try await eventually("real Mini Player audio webpage") { !web.isLoading && web.url == address && web.window === window }
            // WebKit itself pauses zero-volume audio when detached on both
            // hosted OS versions. Exercise audible audio at a quiet volume;
            // plain-WebKit zero-volume observations are retained separately.
            _ = try await web.callAsyncJavaScript("document.getElementById('draft').value='retained audio form'; const a=document.getElementById('player');a.volume=0.001;await a.play();return true;", contentWorld: .page)
            try await eventually("real decoded player starts") { await state(web) == .playing }
            check(try await advances(web), "\(scope) the actual media clock advances before switching tabs")
            let document = store.documentIdentity(for: web)
            let foreground = store.newTab(url: address.appendingPathComponent("foreground"))
            let current = store.view(for: foreground)
            try await eventually("different foreground webpage") { !current.isLoading && current.window === window && store.focusedID == foreground }
            check(try await advances(web), "\(scope) switching tabs preserves the real background media clock")
            let player = store.sidebarMiniPlayer
            await player.refresh()
            let native = await state(web)
            let domPaused = try await web.evaluateJavaScript("document.getElementById('player').paused") as? Bool
            print("OWNED_MINI_MEDIA_BACKGROUND", scope, "native", native.rawValue, "DOMpaused", domPaused.map(String.init(describing:)) ?? "unknown", "mounted", web.window != nil)
            check(player.entry?.id == source, "\(scope) actual background audio is discovered under its original tab")
            let pause = buttons(content).first { $0.accessibilityLabel() == "Pause Audio" }
            check(pause != nil, "\(scope) the actual sidebar exposes an accessible Pause Audio control")
            guard player.entry?.id == source else { return }
            if let pause { pause.performClick(nil) } else { player.toggle() }
            try await eventually("native Mini Player Pause completes") { !player.busy }
            let suspendedState = await state(web)
            check(player.paused && suspendedState == .suspended, "\(scope) Mini Player Pause actually suspends the background webpage")
            let advancesWhilePaused = try await advances(web)
            check(!advancesWhilePaused, "\(scope) the decoded media clock stops while the Mini Player holds Pause")
            // Crowded organization uses unloaded models; the two original live
            // webpages remain the only runtimes throughout the layout changes.
            var library = store.library
            library.favoriteTabs = (0..<12).map { index in
                var tab = BrowserCore.Tab(title: "Favorite \(index + 1)", url: "about:blank#favorite-\(index)", pinned: true)
                tab.favorite = true; tab.homeURL = tab.url
                return tab
            }
            store.library = library
            let saved = (0..<24).map { BrowserCore.Tab(title: "Saved page \($0 + 1)", url: "about:blank#saved-\($0)", pinned: true) }
            let today = (0..<48).map { BrowserCore.Tab(title: "Today page \($0 + 1)", url: "about:blank#today-\($0)") }
            store.session.spaces[store.spaceIndex].tabs += saved + today
            for (width, scale, theme, size) in [(196.0, 1.35, SidebarTheme.cloud, NSSize(width: 740, height: 500)), (360.0, 1.0, SidebarTheme.midnight, NSSize(width: 1180, height: 800))] {
                defaults.set(width, forKey: "sidebarWidth")
                var appearance = store.appearance; appearance.textScale = scale; store.appearance = appearance
                store.setTheme(theme); window.setContentSize(size)
                try await Task.sleep(for: .milliseconds(180)); content.layoutSubtreeIfNeeded()
                let controls = buttons(content).filter { ["Play Audio", "Show Audio Tab", "Close Audio Player"].contains($0.accessibilityLabel() ?? "") }
                let frames = controls.map { content.convert($0.bounds, from: $0) }
                let bounded = frames.count == 3 && frames.allSatisfy { $0.width >= 16 && $0.height >= 16 && $0.minX >= 0 && $0.maxX <= width + 1 && $0.minY >= 0 && $0.maxY <= content.bounds.height }
                let separate = frames.indices.allSatisfy { a in frames.indices.allSatisfy { b in a == b || !frames[a].intersects(frames[b]) } }
                check(bounded && separate, "\(scope) all three Mini Player controls remain separate and inside the \(Int(width))-point sidebar at text scale \(scale)")
                if let directory = ProcessInfo.processInfo.environment["ALCOVE_MINI_CAPTURE_ROOT"] {
                    try await MiniPlayerOwnedWindowCapture.capture(window, kind: "\(isPrivate ? "private" : "normal")-sidebar-\(Int(width))", directory: directory)
                }
            }
            let play = buttons(content).first { $0.accessibilityLabel() == "Play Audio" }
            check(play != nil, "\(scope) the paused sidebar exposes an accessible Play Audio control")
            if let play { play.performClick(nil) } else { player.toggle() }
            try await eventually("native Mini Player Play completes") { !player.busy }
            let resumedState = await state(web), resumedClock = try await advances(web)
            check(!player.paused && resumedState == .playing && resumedClock, "\(scope) Play releases the hold and the original media clock advances again")
            if let pause = buttons(content).first(where: { $0.accessibilityLabel() == "Pause Audio" }) { pause.performClick(nil) } else { player.toggle() }
            try await eventually("second native Pause completes") { !player.busy }
            let show = buttons(content).first { $0.accessibilityLabel() == "Show Audio Tab" }
            check(show != nil, "\(scope) the sidebar exposes an accessible Show Audio Tab control")
            if let show { show.performClick(nil) } else { player.show() }
            try await eventually("Show Tab returns the original native view") { store.focusedID == source && web.window === window }
            let paused = try await web.evaluateJavaScript("document.getElementById('player').paused") as? Bool
            let returnedState = await state(web)
            check(paused == true && returnedState != .suspended, "\(scope) Show Tab preserves pause intent and leaves page controls unblocked")
            let retained = try await web.evaluateJavaScript("document.getElementById('draft').value==='retained audio form'") as? Bool
            check(retained == true && store.documentIdentity(for: web) === document && store.views[source] === web,
                  "\(scope) Mini Player actions preserve the actual document and unsaved form")
            _ = try await web.callAsyncJavaScript("await document.getElementById('player').play();return true;", contentWorld: .page)
            check(try await advances(web), "\(scope) the original page can resume its own media after Show Tab")
            store.select(foreground)
            try await eventually("original media page is in the background again") { current.window === window }
            await player.refresh()
            try await Task.sleep(for: .milliseconds(100)); content.layoutSubtreeIfNeeded()
            let close = buttons(content).first { $0.accessibilityLabel() == "Close Audio Player" }
            check(close != nil, "\(scope) the sidebar exposes an accessible Close Audio Player control")
            let closeCandidates = buttons(content).filter { $0.accessibilityLabel() == "Close Audio Player" }
            print("OWNED_MINI_CLOSE_BEFORE", scope, "player", player.entry?.id.uuidString ?? "none", "focused", store.focusedID?.uuidString ?? "none", "target", player.target?.id.uuidString ?? "none", "candidates", closeCandidates.map { "enabled=\($0.isEnabled),live=\(($0.superview as? SidebarMiniPlayerControls.Controls)?.close != nil),window=\($0.window === window)" })
            if let close { close.performClick(nil) } else { player.close() }
            print("OWNED_MINI_CLOSE_AFTER", scope, "player", player.entry?.id.uuidString ?? "none", "paused", (try? await web.evaluateJavaScript("document.getElementById('player').paused")) ?? "unknown")
            try await eventually("Close stops actual background media") {
                let paused = try? await web.evaluateJavaScript("document.getElementById('player').paused") as? Bool
                return paused == true
            }
            let stoppedState = await state(web)
            check(player.entry == nil && stoppedState != .suspended && store.views[source] === web && store.tab(source) != nil,
                  "\(scope) Close stops the real player without blocking its page controls or closing its tab")
            // Two decoded players, one genuinely cross-origin iframe. Native
            // WebKit controls must affect only the selected containing view.
            let frameAddress = baseAddress.appendingPathComponent("mini-frame")
            let frameTab = store.newTab(url: frameAddress), frameWeb = store.view(for: frameTab)
            // This next case owns two deliberate players. Retire the previous
            // never-played foreground runtime; its native false-positive state
            // is investigated by a separate plain-WebKit inventory control.
            store.discardView(foreground)
            try await eventually("owned cross-origin iframe loads") { !frameWeb.isLoading && frameWeb.window === window }
            func frame(_ action: String = "snapshot") async throws -> [String: Any] {
                try await frameWeb.callAsyncJavaScript("return await window.frameCommand(action);", arguments: ["action": action], contentWorld: .page) as? [String: Any] ?? [:]
            }
            let firstFrame = try await frame("play")
            let crossOrigin = try await frameWeb.evaluateJavaScript("(() => {try {void document.getElementById('audio-frame').contentWindow.document;return false;}catch(e){return e.name==='SecurityError';}})()") as? Bool
            check(crossOrigin == true && firstFrame["origin"] as? String == "http://localhost:\(baseAddress.port!)" && firstFrame["document"] as? String != nil,
                  "\(scope) the decoded frame is genuinely cross-origin and cannot be read through the parent DOM")
            let frameDocument = store.documentIdentity(for: frameWeb)
            let secondTab = store.newTab(url: address), secondWeb = store.view(for: secondTab)
            try await eventually("independent second decoded audio page") { !secondWeb.isLoading && secondWeb.window === window }
            print("OWNED_MINI_FRAME_DISCOVERY", scope, "expected", frameTab, "current", player.entry?.id.uuidString ?? "none", "oldSourceNative", await state(web).rawValue, "frameNative", await state(frameWeb).rawValue)
            // Establish the selected-player precondition before the second
            // audio element starts; native state arrives asynchronously.
            try await eventually("the first background frame is selected before starting another player") {
                await player.refresh(); return player.entry?.id == frameTab
            }
            _ = try await secondWeb.callAsyncJavaScript("const a=document.getElementById('player');a.volume=0.001;await a.play();return true;", contentWorld: .page)
            let third = store.newTab(url: address.appendingPathComponent("third")), thirdWeb = store.view(for: third)
            try await eventually("third foreground leaves two audio pages in background") { !thirdWeb.isLoading && thirdWeb.window === window }
            func frameAdvances() async throws -> Bool {
                let first = try await frame()["time"] as? Double ?? -1
                try await Task.sleep(for: .milliseconds(220))
                let last = try await frame()["time"] as? Double ?? -1
                let observed = first >= 0 && last - first > 0.025
                if !observed {
                    let snapshot = try await frame()
                    print("MINI_FRAME_TRACE_AT_220", first, last, snapshot, "native", await state(frameWeb).rawValue)
                    if snapshot["paused"] as? Bool == false {
                        for sample in 0..<8 {
                            try await Task.sleep(for: .milliseconds(250)); let later = try await frame()["time"] as? Double ?? -1
                            print("MINI_FRAME_TRACE_LATER", sample, first, later)
                            if later - first > 0.025 { break }
                        }
                    }
                }
                return observed
            }
            let bothAdvance = try await frameAdvances(), secondAdvances = try await advances(secondWeb)
            check(bothAdvance && secondAdvances, "\(scope) both the cross-origin frame and unrelated background page advance simultaneously")
            await player.refresh()
            check(player.entry?.id == frameTab, "\(scope) the Mini Player keeps the original frame's containing tab selected when another player starts")
            player.toggle()
            try await eventually("native frame Pause completes") { !player.busy }
            let heldFrameAdvances = try await frameAdvances(), unrelatedAdvances = try await advances(secondWeb)
            check(player.paused && !heldFrameAdvances && unrelatedAdvances,
                  "\(scope) pausing the selected cross-origin frame leaves the other decoded player running")
            player.toggle()
            try await eventually("native frame Play completes") { !player.busy }
            let resumedFrameAdvances = try await frameAdvances(), otherStillAdvances = try await advances(secondWeb)
            check(!player.paused && resumedFrameAdvances && otherStillAdvances,
                  "\(scope) resuming the selected frame preserves both original decoded playback clocks")
            player.toggle()
            try await eventually("frame Pause before Show completes") { !player.busy }
            player.show()
            try await eventually("Show returns the exact frame-containing document") { store.focusedID == frameTab && frameWeb.window === window }
            let returnedFrame = try await frame(), frameState = await state(frameWeb)
            check(returnedFrame["paused"] as? Bool == true && frameState != .suspended && returnedFrame["document"] as? String == firstFrame["document"] as? String && store.documentIdentity(for: frameWeb) === frameDocument,
                  "\(scope) Show preserves the paused cross-origin document and releases its native hold")
            _ = try await frame("play")
            let ownFrameAdvances = try await frameAdvances(), independentStillAdvances = try await advances(secondWeb)
            check(ownFrameAdvances && independentStillAdvances,
                  "\(scope) the original cross-origin page can resume itself without disturbing the second player")
            if isPrivate { check(!FileManager.default.fileExists(atPath: root.path), "Private real-media controls create no normal metadata directory") }
        }
        try await exercise(isPrivate: true)
        try await exercise(isPrivate: false)
        guard await owned.cleanup() else { exit(1) }
        print("Sidebar Mini Player media checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
