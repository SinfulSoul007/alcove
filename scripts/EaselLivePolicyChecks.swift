import AppKit
import WebKit
import CryptoKit
import BrowserCore

@main struct EaselLivePolicyChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        guard #available(macOS 15.4, *) else { return }
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(), controllers = try OwnedExtensionControllers()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LivePolicy." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func eventually(_ condition: () async -> Bool) async -> Bool {
            for _ in 0..<1000 { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        func exercise() async throws {
            let key = SymmetricKey(size: .bits256), store = BrowserStore(dataRoot: root.appendingPathComponent("data"), keyProvider: { _ in key })
            store.onboardingVisible = false
            defer { store.shutdown() }
            let profile = try store.createProfile(name: "Owned capture policy")
            try websites.register(profile); try controllers.register(store.activeProfile.extensionControllerID!)
            let source = root.appendingPathComponent("extension")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data(#"{"manifest_version":3,"name":"Owned capture policy","version":"1","permissions":["tabs"],"host_permissions":["http://127.0.0.1/*"]}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
            let package = try ExtensionPackage.prepare(at: source, stagingRoot: root.appendingPathComponent("staging"))
            let approval = try store.extensionInstallApproval(for: package, profileID: profile, permissions: ["tabs"], hostPatterns: ["http://127.0.0.1/*"], enable: true)
            let extensionID = try await store.installExtension(package, approval: approval)
            let window = OutputFixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; store.registerExtensionWindow(window, kind: .primary)
            defer { store.unregisterExtensionWindow(kind: .primary); window.contentView = nil; window.close() }
            try await store.prepareExtensions(profileID: profile)
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 240, pageZoom: 1.25),
                crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(), item = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned page", liveGeometry: geometry)
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas
            let captureKey = EaselLivePageKey(tabID: tab, itemID: item.id), web = try store.playEaselCapture(captureKey)
            let loaded = await eventually { !web.isLoading && web.url == address }
            check(loaded, "The extension-configured capture loads its real owned website through the browser factory")
            let pageID = store.liveCaptureID(for: web)!, originalBoard = store.easelContext(for: tab)!.easel
            let origin = canvas.contentView.bounds.origin
            canvas.contentView.scroll(to: NSPoint(x: 0, y: 2000)); canvas.reflectScrolledClipView(canvas.contentView)
            check(!store.isCurrentLiveCapture(web, focused: false),
                  "A capture scrolled outside the native viewport cannot claim visible-page authority")
            canvas.contentView.scroll(to: origin); canvas.reflectScrolledClipView(canvas.contentView)
            let protection = WebsiteProtectionSource(store: store, web: web, profileID: profile)
            check(protection.currentWeb === web && WebsiteProtectionSource(store: store, web: web, profileID: UUID()).currentWeb == nil,
                  "The real website-protection source accepts only the capture's actual profile and data store")
            let host = store.extensionHosting as! NativeBrowserExtensionHost
            host.synchronizeBrowserState()
            let context = host.profiles[profile]!.contexts[extensionID]!
            guard let adapter = host.nativeTabs.values.first(where: { $0.key.id == pageID }) else {
                check(false, "The native extension inventory exposes the real child page instead of its native Easel parent")
                return
            }
            check(adapter.live(context) === store && adapter.webView(for: context) === web && !host.nativeTabs.values.contains(where: { $0.key.id == tab }),
                  "The native extension inventory exposes the real child page instead of its native Easel parent")
            var operationError: Error?
            var activationCompleted = false
            adapter.activate(for: context) { operationError = $0; activationCompleted = true }
            let activated = await eventually { activationCompleted }
            check(activated && operationError == nil && store.focusedID == tab,
                  "Extension activation selects the owning Easel while retaining the child's real tab binding")
            operationError = nil
            adapter.setPinned(true, for: context) { operationError = $0 }
            check(operationError != nil && store.easelContext(for: tab)?.easel == originalBoard && store.tab(pageID)?.pinned == false,
                  "Unsupported child pinning reports an error without changing its owner or sidebar")
            operationError = nil
            adapter.reload(fromOrigin: false, for: context) { operationError = $0 }
            let reloaded = await eventually { !web.isLoading && web.url == address }
            check(operationError == nil && reloaded && store.views[pageID] === web,
                  "Extension reload operates on the same real capture page")
            let destination = address.appendingPathComponent("navigated")
            operationError = nil
            adapter.loadURL(destination, for: context) { operationError = $0 }
            let navigated = await eventually { !web.isLoading && web.url == destination }
            check(operationError == nil && navigated && store.views[pageID] === web && store.easelContext(for: tab)?.easel == originalBoard,
                  "Extension navigation changes the actual child without rewriting its saved source definition")
            host.synchronizeBrowserState()
            check(adapter.url(for: context) == destination && adapter.key.id == pageID,
                  "The retained extension binding reports the child's actual current URL")
            store.update(pageID) { $0.id = UUID() }
            check(store.liveCapturePage(pageID)?.id == pageID && store.tab(pageID)?.id == pageID,
                  "Replacing runtime tab values cannot replace the registered page identity")
            store.update(pageID) { $0.id = pageID }
            let currentProtection = WebsiteProtectionSource(store: store, web: web, profileID: profile)
            operationError = nil
            adapter.close(for: context) { operationError = $0 }
            let closed = await eventually { store.liveCaptureID(for: web) == nil }
            check(operationError == nil && closed && store.easelContext(for: tab)?.easel == originalBoard,
                  "Extension close stops the child and preserves its saved native canvas")
            check(adapter.live(context) == nil && currentProtection.currentWeb == nil,
                  "Stopped child bindings and pending protection sources immediately lose authority")
        }
        try await exercise()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        print("Easel live policy checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
