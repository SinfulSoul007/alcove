import AppKit
import WebKit
import CryptoKit
import BrowserCore

private enum LiveExtensionNavigationError: Error { case unavailable, timeout }

@main struct EaselLiveExtensionNavigationChecks {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Owned live extension navigation fixture:", error); exit(1) }
        }
        app.run(); print("FAIL: Native extension navigation loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard #available(macOS 15.4, *) else { throw LiveExtensionNavigationError.unavailable }
        guard let value = ProcessInfo.processInfo.environment["ALCOVE_LIVE_FIXTURE_URL"], let address = URL(string: value) else { throw CocoaError(.fileNoSuchFile) }
        let websites = try OwnedWebsiteStores(), controllers = try OwnedExtensionControllers()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(message)"); if !value { failures += 1 } }
        func wait(_ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw LiveExtensionNavigationError.timeout
        }
        func exercise() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.LiveExtensionNavigation." + UUID().uuidString)
            let key = SymmetricKey(size: .bits256), store = BrowserStore(dataRoot: root.appendingPathComponent("data"), keyProvider: { _ in key })
            store.onboardingVisible = false; store.preferences.onboardingCompleted = true
            store.preferences.archiveAfterDays = 0; store.preferences.suspendTabs = false; store.preferences.automaticUpdateChecks = false
            defer { store.shutdown(); try? FileManager.default.removeItem(at: root) }
            let profile = try store.createProfile(name: "Owned extension capture navigation")
            try websites.register(profile); try controllers.register(store.activeProfile.extensionControllerID!)
            let source = root.appendingPathComponent("extension")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data(#"{"manifest_version":3,"name":"Owned capture navigation","version":"1","permissions":["tabs"],"host_permissions":["http://127.0.0.1/*"]}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
            try Data("<html><body>Owned extension destination</body></html>".utf8).write(to: source.appendingPathComponent("owned.html"))
            let package = try ExtensionPackage.prepare(at: source, stagingRoot: root.appendingPathComponent("staging"))
            let approval = try store.extensionInstallApproval(for: package, profileID: profile, permissions: ["tabs"], hostPatterns: ["http://127.0.0.1/*"], enable: true)
            let extensionID = try await store.installExtension(package, approval: approval)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; store.registerExtensionWindow(window, kind: .primary)
            defer { store.unregisterExtensionWindow(kind: .primary); window.contentView = nil; window.close() }
            try await store.prepareExtensions(profileID: profile)
            let raster = try EaselRaster(data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg==")!)
            let geometry = EaselCaptureGeometry(viewport: try EaselCaptureViewport(width: 800, height: 600, scrollX: 0, scrollY: 0, pageZoom: 1), crop: try EaselCaptureCrop(x: 0, y: 0, width: 1, height: 1))
            let tab = try store.createEasel(), item = try store.addEaselImage(raster, to: store.easelImageDestination(for: tab), sourceURL: address.absoluteString, sourceTitle: "Owned capture navigation", liveGeometry: geometry)
            let canvas = EaselCanvasView(store: store, tabID: tab); canvas.frame = window.contentLayoutRect; window.contentView = canvas; window.orderFrontRegardless()
            let web = try store.playEaselCapture(EaselLivePageKey(tabID: tab, itemID: item.id), in: canvas)
            try await wait { !web.isLoading && web.url == address }
            _ = try await web.evaluateJavaScript("window.ownedExtensionDraft='kept form 🌲';true")
            let id = store.liveCaptureID(for: web)!, record = store.liveCapturePage(id)!, document = store.documentIdentity(for: web), presentation = store.presentationIdentity(for: web)
            let board = store.easelContext(for: tab)!.easel, host = store.extensionHosting as! NativeBrowserExtensionHost
            host.synchronizeBrowserState()
            let context = host.profiles[profile]!.contexts[extensionID]!
            guard let adapter = host.nativeTabs.values.first(where: { $0.key.id == id }) else { throw LiveExtensionNavigationError.unavailable }
            let destination = context.baseURL.appendingPathComponent("owned.html")
            check(adapter.live(context) === store && host.permitsNavigation(destination, context: context, profileID: profile), "The real capture adapter is authorized for its extension's own actual destination")
            var operationError: Error?
            adapter.loadURL(destination, for: context) { operationError = $0 }
            check(operationError != nil, "A configuration-changing extension navigation reports an explicit unsupported error for a live capture")
            check(store.views[id] === web && store.liveCapturePage(id) === record && record.web === web, "Rejected extension navigation preserves the complete original runtime owner and registered page")
            check(store.documentIdentity(for: web) === document && store.presentationIdentity(for: web) === presentation && web.navigationDelegate === store, "Rejected extension navigation preserves the original document, presenter and browser delegates")
            let draft = (try? await web.evaluateJavaScript("window.ownedExtensionDraft")) as? String
            check(draft == "kept form 🌲" && web.url == address, "Rejected extension navigation retains the actual unsaved form and website")
            check(store.easelContext(for: tab)?.easel == board && store.views.keys.filter { $0 == id }.count == 1, "Rejected navigation changes neither the saved capture nor its single registered child identity")
            check(adapter.live(context) === store && adapter.webView(for: context) === web, "The same authorized extension binding remains usable after rejection")
            let normalDestination = address.appendingPathComponent("allowed-navigation")
            operationError = nil; adapter.loadURL(normalDestination, for: context) { operationError = $0 }
            if operationError == nil { try await wait { !web.isLoading && web.url == normalDestination } }
            check(operationError == nil && store.views[id] === web && web.url == normalDestination, "Ordinary permitted website navigation still uses the same real capture page")
            check(store.easelContext(for: tab)?.easel == board && store.liveCapturePage(id) === record, "Permitted website navigation preserves the saved offline source and child owner")
            store.flush()
            check(try Data(contentsOf: store.sessionURL).range(of: Data(address.absoluteString.utf8)) == nil, "Rejected and accepted extension navigation keep normal metadata protected")
            withExtendedLifetime((canvas, adapter)) {}
        }
        try await exercise()
        guard await controllers.cleanup(), await websites.cleanup() else { exit(1) }
        print("Easel live extension navigation checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
