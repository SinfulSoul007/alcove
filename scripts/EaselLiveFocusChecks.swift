import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveFocusError: Error { case unavailable, timeout(String) }

@main struct EaselLiveFocusChecks {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned live focus fixture:", error); exit(1) }
        }
        NSApplication.shared.run(); print("FAIL: Native live focus loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard #available(macOS 15.4, *) else { throw LiveFocusError.unavailable }
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(), controllers = try OwnedExtensionControllers()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func eventually(seconds: Int = 12, _ condition: () async -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < deadline { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(15)) }
            return false
        }
        func require(_ label: String, _ condition: () async -> Bool) async throws {
            guard await eventually(condition) else { throw LiveFocusError.timeout(label) }
        }
        func exercise() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveFocus." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256), writer = BrowserStore(dataRoot: root.appendingPathComponent("data"), keyProvider: { _ in key })
            writer.onboardingVisible = false; writer.preferences.onboardingCompleted = true
            writer.preferences.archiveAfterDays = 0; writer.preferences.suspendTabs = false; writer.preferences.automaticUpdateChecks = false
            let profile = try writer.createProfile(name: "Owned live focus")
            try websites.register(profile); try controllers.register(writer.activeProfile.extensionControllerID!)
            let source = root.appendingPathComponent("extension")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data(#"{"manifest_version":3,"name":"Owned capture focus","version":"1","permissions":["tabs"],"host_permissions":["http://127.0.0.1/*"]}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
            let package = try ExtensionPackage.prepare(at: source, stagingRoot: root.appendingPathComponent("staging"))
            let approval = try writer.extensionInstallApproval(for: package, profileID: profile, permissions: ["tabs"], hostPatterns: ["http://127.0.0.1/*"], enable: true)
            let extensionID = try await writer.installExtension(package, approval: approval)
            let delegate = AppDelegate(), owner = delegate.makeOwner(writer)
            delegate.normalOwner = owner; delegate.buildMenu(); delegate.openPrimary(owner)
            guard let window = delegate.primaryOwners.first(where: { $0.value === owner })?.key as? ExtensionCommandWindow,
                  let store = delegate.windows[window] else { throw LiveFocusError.unavailable }
            defer {
                window.delegate = nil; window.contentView = nil; window.close(); owner.shutdown(); writer.shutdown()
                try? FileManager.default.removeItem(at: root)
            }
            store.onboardingVisible = false; store.preferences.onboardingCompleted = true
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            try await require("actual foreground browser window") { NSApp.isActive && window.isKeyWindow }
            let ordinary = store.newTab(url: address.appendingPathComponent("ordinary"))
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(title: "Focused live cards"); store.togglePin(tab)
            let urls = [address.appendingPathComponent("first"), address.appendingPathComponent("second")]
            let items = try urls.map { try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: $0.absoluteString, sourceTitle: "Owned focused webpage", liveGeometry: geometry) }
            try await require("actual native canvas") { delegate.easelCanvas(in: window)?.tabID == tab }
            guard let canvas = delegate.easelCanvas(in: window) else { throw LiveFocusError.unavailable }
            let pages = try items.map { try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: $0.id), in: canvas) }
            try await require("actual independent card documents") { pages.enumerated().allSatisfy { !$0.element.isLoading && $0.element.url == urls[$0.offset] } }
            for (index, web) in pages.enumerated() { _ = try await web.callAsyncJavaScript("window.ownedFocusDraft=value;return true;", arguments: ["value": "focused form \(index) 🌲"], contentWorld: .page) }
            let ids = pages.map { store.liveCaptureID(for: $0)! }, board = store.easelContext(for: tab)!.easel
            try await store.prepareExtensions(profileID: profile)
            let host = store.extensionHosting as! NativeBrowserExtensionHost
            host.synchronizeBrowserState()
            let context = host.profiles[profile]!.contexts[extensionID]!
            guard let first = host.nativeTabs.values.first(where: { $0.key.id == ids[0] }),
                  let second = host.nativeTabs.values.first(where: { $0.key.id == ids[1] }),
                  let unrelated = host.nativeTabs.values.first(where: { $0.key.id == ordinary }), let extensionWindow = second.browserWindow else { throw LiveFocusError.unavailable }
            check(ids[0] != ids[1] && first.live(context) === store && second.live(context) === store, "Two actual native extension children retain independent owners beside an ordinary tab")
            guard window.makeFirstResponder(pages[1]) else { throw LiveFocusError.unavailable }
            try await require("actual second-card first responder") { store.isCurrentLiveCapture(pages[1], focused: true) }
            // Native browser-state publication is deliberately queued to avoid
            // re-entering WebKit while AppKit changes its first responder.
            let published = await eventually(seconds: 3) { second.isSelected(for: context) && !first.isSelected(for: context) && !unrelated.isSelected(for: context) }
            check(published, "Native first-responder changes publish the second card as the sole selected extension page")
            check((extensionWindow.activeTab(for: context) as? NativeExtensionTab) === second, "The actual extension activeTab query returns the focused second card")
            check(delegate.activeWebView === pages[1] && delegate.outputTarget(in: window)?.web === pages[1], "Native page commands and output resolve the verified focused live child")
            check(window.extensionCommandSource?() === pages[1], "The primary window's extension command source follows the actual focused child")
            delegate.find()
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            func findField() -> NSTextField? { window.contentView.flatMap { descendants($0).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Find in page" } } }
            try await require("actual native Find field") { findField() != nil }
            guard let field = findField(), window.makeFirstResponder(field) else { throw LiveFocusError.unavailable }
            try await require("actual Find chrome first responder") { field.currentEditor().map { window.firstResponder === $0 } == true }
            store.findText = "owned-missing-" + UUID().uuidString; store.findResult = "waiting"; store.findNext()
            check(await eventually(seconds: 3) { store.findResult == "No matches" }, "Find retains the exact live page while its actual native search field owns focus")
            store.findVisible = false
            guard window.makeFirstResponder(pages[1]) else { throw LiveFocusError.unavailable }
            let reload = NSMenuItem(title: "Reload", action: #selector(AppDelegate.reload), keyEquivalent: "r")
            check(delegate.validateMenuItem(reload), "Reload is available while the real live webpage has focus")
            delegate.reload()
            let reloaded = await eventually(seconds: 3) {
                guard !pages[1].isLoading else { return false }
                return (try? await pages[1].evaluateJavaScript("window.ownedFocusDraft === undefined")) as? Bool == true
            }
            check(reloaded, "Native Reload reloads the focused child document")
            let firstDraft = try await pages[0].evaluateJavaScript("window.ownedFocusDraft") as? String
            check(firstDraft == "focused form 0 🌲" && store.views[ids[0]] === pages[0] && store.easelContext(for: tab)?.easel == board, "Reload leaves the other card's actual unsaved form and saved canvas unchanged")
            let next = address.appendingPathComponent("second-next")
            store.loadWebsite(pages[1], to: next)
            try await require("actual second-card next page") { !pages[1].isLoading && pages[1].url == next }
            delegate.back()
            check(await eventually(seconds: 3) { !pages[1].isLoading && pages[1].url == urls[1] }, "Native Back navigates the focused child's real website history")
            let couldGoForward = pages[1].canGoForward
            delegate.forward()
            check(await eventually(seconds: 3) { couldGoForward && !pages[1].isLoading && pages[1].url == next }, "Native Forward navigates the same focused child's website history")
            var activationDone = false, activationError: Error?
            first.activate(for: context) { activationDone = true; activationError = $0 }
            try await require("actual extension activation callback") { activationDone }
            check(activationError == nil && store.isCurrentLiveCapture(pages[0], focused: true) && first.isSelected(for: context) && !second.isSelected(for: context), "Extension activation focuses its exact live card and publishes the correct active page")
            guard window.makeFirstResponder(canvas.canvas) else { throw LiveFocusError.unavailable }
            let canvasPublished = await eventually(seconds: 3) { extensionWindow.activeTab(for: context) == nil && delegate.activeWebView == nil && window.extensionCommandSource?() == nil }
            check(canvasPublished, "Focusing the native canvas grants no active website authority to an unrelated tab or card")
            store.select(ordinary)
            let ordinaryWeb = store.view(for: ordinary)
            try await require("ordinary native pane after live focus") { ordinaryWeb.window === window && !ordinaryWeb.isLoading }
            guard window.makeFirstResponder(ordinaryWeb) else { throw LiveFocusError.unavailable }
            check(delegate.activeWebView === ordinaryWeb && unrelated.isSelected(for: context), "Selecting an ordinary tab restores its existing browser and extension command behavior")
            store.select(tab)
            try await require("restored native canvas") { delegate.easelCanvas(in: window)?.tabID == tab && pages[0].window === window }
            guard window.makeFirstResponder(pages[0]) else { throw LiveFocusError.unavailable }
            delegate.closeTab()
            let closed = await eventually { store.tab(tab) == nil && ids.allSatisfy { store.views[$0] == nil && store.liveCapturePage($0) == nil } }
            check(closed && window.isVisible && store.tab(ordinary) != nil, "Close Tab still closes the owning Easel and both children while retaining the window's ordinary tab")
            check(store.library(for: profile).closedTabs.filter { $0.id == tab }.count == 1 && store.library(for: profile).easels?.first { $0.id == board.id } == board, "Focused-child close records its saved parent exactly once and retains the offline board")
            withExtendedLifetime((delegate, owner, canvas, host)) {}
        }
        try await exercise()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        print("Easel live focus checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
