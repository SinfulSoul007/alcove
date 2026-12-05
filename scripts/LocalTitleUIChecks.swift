import AppKit
import SwiftUI
import BrowserCore
import CryptoKit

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
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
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
            host.layoutSubtreeIfNeeded(); return host
        }
        func elements(_ root: Any) -> [AnyObject] {
            var result: [AnyObject] = [], visited: Set<ObjectIdentifier> = []
            func walk(_ value: Any) {
                let ax = value as AnyObject
                guard result.count < 3000, visited.insert(ObjectIdentifier(ax)).inserted else { return }
                result.append(ax); (ax.accessibilityChildren?() ?? []).forEach(walk)
            }
            walk(root); return result
        }
        func element(_ id: String, in host: NSView) -> AnyObject? {
            elements(host).first { $0.accessibilityIdentifier?() == id }
        }
        func snapshot(_ host: NSView, _ name: String) throws {
            guard let path = ProcessInfo.processInfo.environment["ALCOVE_TITLE_UI_RENDER_DIR"] else { return }
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderInvalidValue) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
            let folder = URL(fileURLWithPath: path); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        }
        func add(_ suffix: String) -> UUID {
            let id = store.newTab(activate: false)
            store.update(id) { $0.title = "A complete guide to Swift concurrency " + suffix; $0.url = "https://docs.example/" + suffix }
            return id
        }
        let settings = mount(SettingsPanel(store: store), size: NSSize(width: 600, height: 620))
        await settle()
        func traceAccessibility(_ phase: String) {
            let rows = elements(settings)
            print("NATIVE_HOST_GEOMETRY", settings.frame, settings.bounds, "subviews", settings.subviews.map { String(describing: type(of: $0)) })
            // Public legacy NSAccessibility getter, diagnostic only. Some hosts
            // expose their virtual children through this compatibility entry.
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            if settings.responds(to: selector) {
                let legacy = settings.perform(selector, with: NSAccessibility.Attribute.children.rawValue)?.takeUnretainedValue() as? [Any] ?? []
                print("AX_LEGACY_CHILDREN", legacy.map { String(describing: type(of: $0)) })
            }
            print("AX_RAW_CHILDREN", (settings.accessibilityChildren() ?? []).map { String(describing: type(of: $0)) })
            print("AX_DIAGNOSTIC", phase, "root", String(describing: type(of: settings)), "windowVisible", settings.window?.isVisible == true, "appRunning", NSApp.isRunning, "rows", rows.count)
            for row in rows.prefix(80) {
                print("AX_ROW", String(describing: type(of: row)), "role", row.accessibilityRole?()?.rawValue ?? "nil", "id", row.accessibilityIdentifier?() ?? "nil", "label", row.accessibilityLabel?() ?? "nil")
            }
        }
        traceAccessibility("offscreen-prohibited")
        try snapshot(settings, "diagnostic-offscreen")
        settings.window?.makeKeyAndOrderFront(nil)
        await settle()
        traceAccessibility("visible-prohibited")
        NSApp.setActivationPolicy(.regular); NSApp.activate()
        await settle()
        traceAccessibility("visible-regular")
        try snapshot(settings, "diagnostic-visible")
        guard element("link-routing-settings", in: settings) != nil else {
            print("FAIL: Local title UI fixture: existing Settings accessibility control is missing")
            return 2
        }
        let toggleID = "local-title-tidy-toggle"
        check(element(toggleID, in: settings) != nil && !store.localTitleTidyEnabled, "Settings exposes an initially off title-cleanup opt-in")
        check(element(toggleID, in: settings)?.isAccessibilityEnabled?() == true, "An available local model permits enabling the actual checkbox")
        _ = element(toggleID, in: settings)?.accessibilityPerformPress?(); await settle()
        check(store.localTitleTidyEnabled, "Pressing the Settings checkbox changes the real stored preference")
        try snapshot(settings, "available-enabled")
        let id = add("pin"); store.togglePin(id)
        check(await wait { store.tab(id)?.pinnedTitle == "Swift Guide" }, "A pin after the actual opt-in receives a shorter saved label")
        // Restore also applies to an already saved result with the feature off.
        // Seed that state independently so an absent opt-in cannot mask a no-op undo.
        store.update(id) { $0.pinnedTitle = "Swift Guide"; $0.originalPinnedTitle = "A complete guide to Swift concurrency pin" }
        let undo = mount(LocalTitleRestoreAction(store: store, tabID: id), size: NSSize(width: 320, height: 50))
        await settle()
        check(element("restore-original-pinned-title", in: undo) != nil, "A tidied pin exposes the same restore action used by sidebar menus")
        try snapshot(undo, "restore-action")
        _ = element("restore-original-pinned-title", in: undo)?.accessibilityPerformPress?(); await settle()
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
        let favoriteUndo = mount(LocalTitleRestoreAction(store: store, tabID: favorite), size: NSSize(width: 320, height: 50))
        await settle(); _ = element("restore-original-pinned-title", in: favoriteUndo)?.accessibilityPerformPress?(); await settle()
        check(store.tab(favorite)?.pinnedTitle == "A complete guide to Swift concurrency favorite" && store.favorites.first(where: { $0.id == favorite })?.originalPinnedTitle == nil, "The Favorite restore control updates the tab and its saved shelf together")
        model.ready = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp); await settle()
        check(element(toggleID, in: settings)?.isAccessibilityEnabled?() == true, "A previously enabled setting can still be disabled when the model becomes unavailable")
        _ = element(toggleID, in: settings)?.accessibilityPerformPress?(); await settle()
        check(!store.localTitleTidyEnabled, "The unavailable-state checkbox still switches an enabled preference off")
        check(element(toggleID, in: settings)?.isAccessibilityEnabled?() == false, "An unavailable model prevents new opt-in attempts")
        check(element("local-title-tidy-status", in: settings) != nil, "Settings exposes an availability explanation for assistive technology")
        try snapshot(settings, "unavailable-disabled")
        model.ready = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp); await settle()
        _ = element(toggleID, in: settings)?.accessibilityPerformPress?(); await settle()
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
        await settle(); _ = element(toggleID, in: failedSettings)?.accessibilityPerformPress?(); await settle()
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
