import AppKit
import SwiftUI
import BrowserCore
import CryptoKit
import ApplicationServices

@MainActor private final class UITitleModel: LocalTitleGenerating {
    var ready = true
    var fails = false
    var availability: LocalTitleAvailability { ready ? .available : .unavailable("The local model is not ready on this Mac.") }
    func title(for input: PinnedTitleTidy.Input) async throws -> String {
        if fails { throw CancellationError() }
        return "Swift Guide"
    }
}

@main struct LocalTitleUIChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else { fputs("Refusing native UI checks outside the qualified disposable runner\n", stderr); exit(78) }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { let result = try await run(); exit(result) }
            catch { print("FAIL: Local title UI fixture:", error); exit(2) }
        }
        NSApp.run()
    }
    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.TitleUI." + UUID().uuidString)
        let model = UITitleModel(), key = SymmetricKey(size: .bits256)
        let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in key }, localTitleGenerator: model, localTitleScheduler: LocalTitleTidyScheduler())
        store.onboardingVisible = false
        var windows: [NSWindow] = []
        defer { windows.forEach { $0.contentView = nil; $0.close() }; store.shutdown(); try? FileManager.default.removeItem(at: root) }
        func mount<V: View>(_ view: V, size: NSSize) -> NSHostingView<V> {
            let host = NSHostingView(rootView: view); host.safeAreaRegions = []; host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; windows.append(window)
            window.title = "Alcove title controls"
            window.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded(); return host
        }
        // NSHostingView exposes its virtual SwiftUI children through the
        // documented NSAccessibility compatibility getter on this SDK. Its
        // modern accessibilityChildren() is empty even with a visible window.
        func attribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector, with: name.rawValue)?.takeUnretainedValue()
        }
        func elements(_ root: Any) -> [AnyObject] {
            var result: [AnyObject] = [], visited: Set<ObjectIdentifier> = []
            func walk(_ value: Any) {
                let node = value as AnyObject
                guard result.count < 3000, visited.insert(ObjectIdentifier(node)).inserted else { return }
                result.append(node)
                let children = (attribute(node, .children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])
                children.forEach(walk)
            }
            walk(root); return result
        }
        func element(_ id: String, in host: NSView) -> AnyObject? {
            elements(host).first { (attribute($0, .identifier) as? String ?? $0.accessibilityIdentifier?()) == id }
        }
        func enabled(_ node: AnyObject?) -> Bool? {
            guard let node else { return nil }
            return (attribute(node, .enabled) as? NSNumber)?.boolValue ?? node.isAccessibilityEnabled?()
        }
        func press(_ node: AnyObject?) {
            guard let node else { return }
            let names = NSSelectorFromString("accessibilityActionNames")
            let perform = NSSelectorFromString("accessibilityPerformAction:")
            if let object = node as? NSObject, object.responds(to: names), object.responds(to: perform),
               let actions = object.perform(names)?.takeUnretainedValue() as? [String],
               actions.contains(NSAccessibility.Action.press.rawValue) {
                _ = object.perform(perform, with: NSAccessibility.Action.press.rawValue)
            } else { _ = node.accessibilityPerformPress?() }
        }
        func snapshot(_ host: NSView, _ name: String) async throws {
            guard let path = ProcessInfo.processInfo.environment["ALCOVE_TITLE_UI_RENDER_DIR"] else { return }
            host.layoutSubtreeIfNeeded()
            guard let window = host.window else { throw CocoaError(.coderInvalidValue) }
            try await MiniPlayerOwnedWindowCapture.capture(window, kind: name, directory: path)
        }
        func add(_ suffix: String) -> UUID {
            let id = store.newTab(activate: false)
            store.update(id) { $0.title = "A complete guide to Swift concurrency " + suffix; $0.url = "https://docs.example/" + suffix }
            return id
        }
        let settings = mount(SettingsPanel(store: store), size: NSSize(width: 600, height: 620))
        await settle()
        print("NATIVE_HOST", settings.frame, "modernChildren", settings.accessibilityChildren()?.count ?? 0,
              "compatibilityChildren", (attribute(settings, .children) as? [Any])?.count ?? 0,
              "traversedElements", elements(settings).count)
        for node in elements(settings).prefix(60) {
            let names = NSSelectorFromString("accessibilityAttributeNames")
            let published = (node as? NSObject).flatMap { $0.responds(to: names) ? $0.perform(names)?.takeUnretainedValue() as? [String] : nil } ?? []
            print("AX_BOUNDARY", String(describing: type(of: node)), "role", attribute(node, .role) ?? "nil",
                  "identifier", attribute(node, .identifier) ?? "nil", "title", attribute(node, .title) ?? "nil", "attributes", published)
            for name in ["AXContents", "AXVisibleChildren", "AXChildrenInNavigationOrder"] where published.contains(name) {
                let value = attribute(node, NSAccessibility.Attribute(rawValue: name))
                print("AX_PUBLISHED_CONTENT", name, (value as? [Any])?.map { String(describing: type(of: $0)) } ?? [])
            }
        }
        // Read only our own process through the standard AX client. Never ask
        // for TCC access or create an element for another application.
        struct OwnAXResult: Sendable { let trusted: Bool, status: Int32; let windows: Int }
        let ownAX = await Task.detached {
            let app = AXUIElementCreateApplication(getpid())
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
            return OwnAXResult(trusted: AXIsProcessTrusted(), status: status.rawValue, windows: (value as? [AXUIElement])?.count ?? 0)
        }.value
        print("AX_OWN_CLIENT", ownAX.trusted, ownAX.status, ownAX.windows, "elementsAfter", elements(settings).count)
        try await snapshot(settings, "diagnostic-existing-settings")
        guard element("link-routing-settings", in: settings) != nil else {
            print("FAIL: Local title UI fixture: existing Settings accessibility control is missing")
            return 2
        }
        press(element("link-routing-settings", in: settings))
        guard await wait({ store.presentedPanel == .links }) else {
            print("FAIL: Local title UI fixture: existing Settings action did not open Links")
            return 2
        }
        store.presentedPanel = .settings
        let toggleID = "local-title-tidy-toggle"
        check(element(toggleID, in: settings) != nil && !store.localTitleTidyEnabled, "Settings exposes an initially off title-cleanup opt-in")
        check(enabled(element(toggleID, in: settings)) == true, "An available local model permits enabling the actual checkbox")
        press(element(toggleID, in: settings)); await settle()
        check(store.localTitleTidyEnabled, "Pressing the Settings checkbox changes the real stored preference")
        try await snapshot(settings, "available-enabled")
        let id = add("pin"); store.togglePin(id)
        check(await wait { store.tab(id)?.pinnedTitle == "Swift Guide" }, "A pin after the actual opt-in receives a shorter saved label")
        // Restore also applies to an already saved result with the feature off.
        // Seed that state independently so an absent opt-in cannot mask a no-op undo.
        store.update(id) { $0.pinnedTitle = "Swift Guide"; $0.originalPinnedTitle = "A complete guide to Swift concurrency pin" }
        let undo = mount(LocalTitleRestoreAction(store: store, tabID: id), size: NSSize(width: 600, height: 340))
        await settle()
        check(element("restore-original-pinned-title", in: undo) != nil, "A tidied pin exposes the same restore action used by sidebar menus")
        try await snapshot(undo, "restore-action")
        press(element("restore-original-pinned-title", in: undo)); await settle()
        check(store.tab(id)?.pinnedTitle == "A complete guide to Swift concurrency pin" && store.tab(id)?.originalPinnedTitle == nil, "Pressing Restore Original Tab Title restores and consumes the saved name")
        check(element("restore-original-pinned-title", in: undo) == nil, "The restore action disappears once its saved name is consumed")
        store.update(id) { $0.pinnedTitle = "Swift Guide"; $0.originalPinnedTitle = "Original saved name"; $0.customTitle = "My work" }
        await settle()
        check(element("restore-original-pinned-title", in: undo) == nil && store.tab(id)?.sidebarTitle == "My work", "A manual custom name hides model undo without changing the user's name")
        store.update(id) { $0.customTitle = nil; $0.pinned = false }; await settle()
        check(element("restore-original-pinned-title", in: undo) == nil, "An ordinary unpinned tab never offers model undo")
        try store.setLocalTitleTidyEnabled(true)
        let favorite = add("favorite"); store.toggleFavorite(favorite)
        _ = await wait { store.tab(favorite)?.pinnedTitle == "Swift Guide" }
        let favoriteUndo = mount(LocalTitleRestoreAction(store: store, tabID: favorite), size: NSSize(width: 600, height: 340))
        await settle(); press(element("restore-original-pinned-title", in: favoriteUndo)); await settle()
        check(store.tab(favorite)?.pinnedTitle == "A complete guide to Swift concurrency favorite" && store.favorites.first(where: { $0.id == favorite })?.originalPinnedTitle == nil, "The Favorite restore control updates the tab and its saved shelf together")
        model.ready = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp); await settle()
        check(enabled(element(toggleID, in: settings)) == true, "A previously enabled setting can still be disabled when the model becomes unavailable")
        press(element(toggleID, in: settings)); await settle()
        check(!store.localTitleTidyEnabled, "The unavailable-state checkbox still switches an enabled preference off")
        check(enabled(element(toggleID, in: settings)) == false, "An unavailable model prevents new opt-in attempts")
        check(element("local-title-tidy-status", in: settings) != nil, "Settings exposes an availability explanation for assistive technology")
        try await snapshot(settings, "unavailable-disabled")
        model.ready = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp); await settle()
        press(element(toggleID, in: settings)); await settle()
        check(store.localTitleTidyEnabled, "Returning to Settings refreshes model availability and permits opting in")
        model.fails = true
        let failed = add("error"); store.togglePin(failed); await settle()
        check(store.tab(failed)?.pinnedTitle == "A complete guide to Swift concurrency error" && store.tab(failed)?.originalPinnedTitle == nil, "A provider error preserves the original pin without an invalid restore action")
        check(!FileManager.default.fileExists(atPath: root.path), "The actual private Settings and restore flows never create a metadata directory")
        let normal = BrowserStore(dataRoot: root.appendingPathComponent("failed-setting"), keyProvider: { _ in key }, localTitleGenerator: model, localTitleScheduler: LocalTitleTidyScheduler())
        defer { normal.shutdown() }
        normal.flush()
        let saved = normal.sessionURL.deletingLastPathComponent().appendingPathComponent("original.sealed")
        try FileManager.default.moveItem(at: normal.sessionURL, to: saved)
        let original = try Data(contentsOf: saved)
        try FileManager.default.createDirectory(at: normal.sessionURL, withIntermediateDirectories: false)
        let failedSettings = mount(SettingsPanel(store: normal), size: NSSize(width: 600, height: 620))
        await settle(); press(element(toggleID, in: failedSettings)); await settle()
        check(!normal.localTitleTidyEnabled && normal.message != nil, "A Settings write error leaves opt-in off and reports the failure")
        check(try Data(contentsOf: saved) == original, "A failed Settings save preserves the existing encrypted document")
        print("Local title UI checks: \(checks) checked, \(failures) failed")
        if failures == 0, ProcessInfo.processInfo.environment["ALCOVE_PROBE_REAL_LOCAL_MODEL"] == "1" {
            let real = BrowserStore(isPrivate: true)
            defer { real.shutdown() }
            var record: [String: Any] = ["controlledProvider": false, "realModelAttempted": false]
            switch real.localTitleGenerator.availability {
            case .unavailable(let reason):
                record["availability"] = "unavailable"; record["reason"] = reason
            case .available:
                record["availability"] = "available"; record["realModelAttempted"] = true
                try real.setLocalTitleTidyEnabled(true)
                let id = real.newTab(activate: false)
                real.update(id) { $0.title = "A complete guide to Swift concurrency and structured tasks"; $0.url = "https://docs.example/swift?ignored=query" }
                real.togglePin(id)
                let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                while real.tab(id)?.originalPinnedTitle == nil, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                record["acceptedShorterLabel"] = real.tab(id)?.originalPinnedTitle != nil
                record["scope"] = "One synthetic pin; not broad model quality or performance qualification"
            }
            let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            print("REAL_LOCAL_MODEL_OBSERVATION", String(data: data, encoding: .utf8)!)
            if let path = ProcessInfo.processInfo.environment["ALCOVE_TITLE_UI_RENDER_DIR"] {
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("real-model.json"), options: .atomic)
            }
        }
        return failures == 0 ? 0 : 1
    }
}
