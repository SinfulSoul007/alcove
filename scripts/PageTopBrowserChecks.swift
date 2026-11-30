import AppKit
import SwiftUI
import WebKit
import CryptoKit
import BrowserCore

private enum PageTopFailure: Error { case timeout(String), missingWindow }

/// Full production primary-window layout with a retained local page. The
/// injected metadata key belongs only to this randomly owned fixture profile.
@main struct PageTopBrowserChecks {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Page top browser fixture:", error); exit(2) }
        }
        NSApplication.shared.run(); exit(2)
    }

    @MainActor static func run() async throws {
        guard #available(macOS 15.4, *) else { throw PageTopFailure.missingWindow }
        let owned = try OwnedWebsiteStores(), controllers = try OwnedExtensionControllers()
        guard await owned.cleanup(), await controllers.cleanup() else { exit(2) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1; print("\(ok ? "PASS" : "FAIL"): \(name)"); if !ok { failures += 1 }
        }
        func eventually(_ name: String, _ test: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline {
                if await test() { return }; try await Task.sleep(for: .milliseconds(25))
            }
            throw PageTopFailure.timeout(name)
        }
        func settle(_ window: NSWindow) async throws {
            try await Task.sleep(for: .milliseconds(350)); window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
        }
        func exercise(isPrivate: Bool) async throws {
            let scope = isPrivate ? "private" : "normal"
            let savedWidth = UserDefaults.standard.object(forKey: "sidebarWidth")
            defer {
                if let savedWidth { UserDefaults.standard.set(savedWidth, forKey: "sidebarWidth") }
                else { UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
            }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.PageTop." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256)
            var keyReads = 0
            let store = BrowserStore(isPrivate: isPrivate, dataRoot: root, keyProvider: { _ in keyReads += 1; return key })
            store.preferences.onboardingCompleted = true; store.onboardingVisible = false
            store.preferences.automaticUpdateChecks = false
            store.preferences.suspendTabs = false; store.preferences.archiveAfterDays = 0
            var appearance = store.appearance; appearance.animationsEnabled = false; store.appearance = appearance
            if !isPrivate {
                let profile = try store.createProfile(name: "Owned Page Top")
                try owned.register(profile)
                if let controller = store.profiles.first(where: { $0.id == profile })?.extensionControllerID { try controllers.register(controller) }
            }
            let id = store.newTab(url: URL(string: "about:blank")!), web = store.view(for: id)
            let app = AppDelegate(), owner = app.makeOwner(store)
            app.openPrimary(owner)
            guard let window = app.primaryOwners.first(where: { $0.value === owner })?.key,
                  let content = window.contentView else { throw PageTopFailure.missingWindow }
            defer {
                window.performClose(nil); window.contentView = nil; window.close()
                owner.shutdown(); store.shutdown(); try? FileManager.default.removeItem(at: root)
            }
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            func click(_ point: NSPoint) {
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
                    NSApp.postEvent(event, atStart: false)
                }
            }
            web.loadHTMLString("""
            <!doctype html><title>Owned page top</title>
            <style>html,body{margin:0;font:18px system-ui;background:#fafafa}button{display:block;height:26px;width:100%;margin:0;border:0;background:#f500ac;color:white}input{margin:24px}p{padding:24px}</style>
            <button id="top">FIRST PAGE CONTROL</button><input id="draft" value="Initial page draft"><p>Owned normal/private production browser window.</p>
            <script>window.ownedPageToken=73;window.trustedClicks=0;document.getElementById('top').onclick=e=>{if(e.isTrusted)trustedClicks++};</script>
            """, baseURL: nil)
            try await eventually("ready production page") {
                guard !web.isLoading, web.window === window else { return false }
                return (try? await web.evaluateJavaScript("document.getElementById('draft')?.value")) as? String == "Initial page draft"
            }
            _ = try await web.evaluateJavaScript("document.getElementById('draft').value='Unsaved page draft';true")
            check((try await web.evaluateJavaScript("document.getElementById('draft').value==='Unsaved page draft'&&document.getElementById('draft').value!==document.getElementById('draft').defaultValue") as? Bool) == true,
                  "\(scope) starts layout checks with an edited value distinct from the HTML default")
            let identity = store.documentIdentity(for: web)
            check(web.configuration.websiteDataStore.isPersistent != isPrivate, "\(scope) owns the intended normal/private WebKit storage")
            check(window.isVisible && window.isKeyWindow, "\(scope) uses the actual shown primary browser window")
            var lastPinnedTop = 0.0
            for (name, pinned, width, size) in [
                ("pinned", true, 260.0, NSSize(width: 1000, height: 650)),
                ("collapsed", false, 260.0, NSSize(width: 800, height: 600)),
                ("repinned-narrow", true, 196.0, NSSize(width: 800, height: 600)),
                ("collapsed-again", false, 196.0, NSSize(width: 800, height: 600)),
                ("repinned-wide", true, 360.0, NSSize(width: 1180, height: 750))
            ] {
                store.windowSidebarWidth = width; store.sidebarVisible = pinned
                // Private single windows retain the public saved-width path;
                // normal grouped windows use their per-window width above.
                UserDefaults.standard.set(width, forKey: "sidebarWidth")
                window.setContentSize(size); try await settle(window)
                // Only this disposable QA executable supports the negative
                // control. The ordinary run must detect an erased dirty form
                // specifically after the second collapse, not just a reload.
                if name == "collapsed-again",
                   ProcessInfo.processInfo.environment["ALCOVE_CLEARANCE_TEST_MUTATION"] == "reset-draft-on-second-collapse" {
                    _ = try await web.evaluateJavaScript("document.getElementById('draft').value=document.getElementById('draft').defaultValue;true")
                }
                let rect = content.convert(web.bounds, from: web)
                let top = content.isFlipped ? rect.minY - content.bounds.minY : content.bounds.maxY - rect.maxY
                let expectedX = pinned ? width + 8 : 8
                let close = window.standardWindowButton(.closeButton)!
                let button = content.convert(close.bounds, from: close)
                let nativeHeight = 2 * (content.isFlipped ? button.midY - content.bounds.minY : content.bounds.maxY - button.midY)
                print("PAGE_TOP_METRICS", scope, name, "top", top, "left", rect.minX, "nativeHeight", nativeHeight, "viewport", rect.size)
                check(abs(rect.minX - expectedX) <= 1 && rect.width >= 400 && rect.height >= 400,
                      "\(scope) \(name) retains a usable viewport at the intended sidebar edge")
                let correctTop = pinned ? (isPrivate ? (20...36).contains(top) : abs(top - 8) <= 0.5)
                    : top >= nativeHeight + (isPrivate ? 20 : 0) - 0.5
                check(correctTop, "\(scope) \(name) \(pinned ? "removes redundant pinned page clearance" : "keeps collapsed navigation clearance")")
                if pinned { lastPinnedTop = top }
                check(window.toolbar?.isVisible == true && (32...44).contains(nativeHeight),
                      "\(scope) \(name) retains the native toolbar and traffic-light row")
                let before = (try await web.evaluateJavaScript("trustedClicks") as? Int) ?? -1
                let point = web.convert(NSPoint(x: web.bounds.midX,
                    y: web.isFlipped ? web.bounds.minY + 13 : web.bounds.maxY - 13), to: nil)
                click(point)
                for _ in 0..<60 {
                    if ((try? await web.evaluateJavaScript("trustedClicks") as? Int) ?? -1) == before + 1 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                check((try await web.evaluateJavaScript("trustedClicks") as? Int) == before + 1,
                      "\(scope) \(name) the first page control receives trusted native mouse input")
                let preserved = try await web.evaluateJavaScript("ownedPageToken===73&&document.getElementById('draft').value==='Unsaved page draft'&&document.getElementById('draft').value!==document.getElementById('draft').defaultValue") as? Bool
                check(store.documentIdentity(for: web) === identity && preserved == true,
                      "\(scope) \(name) preserves the document and its unsaved draft")
                if let directory = ProcessInfo.processInfo.environment["ALCOVE_CLEARANCE_OUTPUT"] {
                    try await MiniPlayerOwnedWindowCapture.capture(window, kind: "\(scope)-\(name)", directory: directory)
                }
            }
            store.findVisible = true; try await settle(window)
            func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
            let find = fields(content).first { $0.placeholderString == "Find in page" }
            let findTop = find.map { view -> Double in
                let rect = content.convert(view.bounds, from: view)
                return content.isFlipped ? rect.minY - content.bounds.minY : content.bounds.maxY - rect.maxY
            } ?? -1
            check(find != nil && findTop >= 8 && findTop <= (isPrivate ? 60 : 30),
                  "\(scope) Find is visible immediately below the intended content top")
            let findRect = content.convert(web.bounds, from: web)
            let pageTopWithFind = content.isFlipped ? findRect.minY - content.bounds.minY : content.bounds.maxY - findRect.maxY
            check(abs(pageTopWithFind - lastPinnedTop - 44) <= 1,
                  "\(scope) Find reserves exactly its own row above the existing page")
            if let find {
                click(find.convert(NSPoint(x: find.bounds.midX, y: find.bounds.midY), to: nil))
                try await Task.sleep(for: .milliseconds(100))
                for kind in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
                    NSApp.postEvent(event, atStart: false)
                }
                for _ in 0..<60 {
                    if store.findText == "a" { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            print("PAGE_TOP_FIND_INPUT", scope, "fieldPresent", find != nil, "top", findTop,
                  "text", store.findText, "firstResponder", window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
            check(store.findText == "a", "\(scope) Find accepts actual native click and keyboard input")
            if let directory = ProcessInfo.processInfo.environment["ALCOVE_CLEARANCE_OUTPUT"] {
                try await MiniPlayerOwnedWindowCapture.capture(window, kind: "\(scope)-find", directory: directory)
            }
            store.findVisible = false; try await settle(window)
            let retainedDraft = try await web.evaluateJavaScript("document.getElementById('draft').value") as? String
            check(store.documentIdentity(for: web) === identity && retainedDraft == "Unsaved page draft",
                  "\(scope) dismissing Find preserves the original page draft")
            check(isPrivate ? keyReads == 0 && !FileManager.default.fileExists(atPath: root.path) : keyReads > 0 && store.savingEnabled,
                  "\(scope) retains its existing metadata privacy and persistence policy")
        }
        try await exercise(isPrivate: false); try await exercise(isPrivate: true)
        check(await owned.cleanup(), "All randomly owned website stores are removed")
        check(await controllers.cleanup(), "All randomly owned extension-controller data is removed")
        print("Page top browser checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
