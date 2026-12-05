import AppKit
import SwiftUI
import BrowserCore
import CryptoKit

/// Runs only in the disposable native runner. Captures the production views
/// through the own-process window compositor, never a desktop screenshot.
@main struct WelcomeCustomizationNativeChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing welcome UI checks outside the qualified disposable runner\n", stderr); exit(78)
        }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Welcome customization fixture:", error); exit(2) }
        }
        NSApp.run()
    }

    @MainActor static func run() async throws -> Int32 {
        guard let output = ProcessInfo.processInfo.environment["ALCOVE_WELCOME_RENDER_DIR"] else { throw CocoaError(.fileNoSuchFile) }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 }
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(250)) }
        var windows: [NSWindow] = []
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.WelcomeUI." + UUID().uuidString)
        var keyReads = 0
        let store = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root,
                                 keyProvider: { _ in keyReads += 1; return SymmetricKey(size: .bits256) })
        store.onboardingVisible = false
        defer { windows.forEach { $0.contentView = nil; $0.close() }; store.shutdown(); try? FileManager.default.removeItem(at: root) }
        func mount<V: View>(_ view: V, size: NSSize) -> NSHostingView<V> {
            let hosting = NSHostingView(rootView: view); hosting.safeAreaRegions = []; hosting.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Alcove welcome and appearance"; window.isReleasedWhenClosed = false
            window.contentView = hosting; windows.append(window); window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true); return hosting
        }
        func capture(_ hosting: NSView, _ name: String) async throws -> NSBitmapImageRep {
            hosting.layoutSubtreeIfNeeded(); await settle()
            guard let window = hosting.window else { throw CocoaError(.coderInvalidValue) }
            try await MiniPlayerOwnedWindowCapture.capture(window, kind: name, directory: output)
            guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: output + "/" + name + "-window.png"))) else { throw CocoaError(.fileReadCorruptFile) }
            return bitmap
        }
        func changedFraction(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
            guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 1 }
            var changed = 0, sampled = 0
            // Ignore the title bar, compositor shadow and outer window edge.
            for y in stride(from: 60, to: a.pixelsHigh - 28, by: 2) {
                for x in stride(from: 28, to: a.pixelsWide - 28, by: 2) {
                    guard let first = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          let second = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    sampled += 1
                    if abs(first.redComponent - second.redComponent) + abs(first.greenComponent - second.greenComponent) + abs(first.blueComponent - second.blueComponent) > 0.08 { changed += 1 }
                }
            }
            return Double(changed) / Double(max(1, sampled))
        }

        let theme = AppearanceTheme(palette: SidebarTheme.lavender.palette)
        var settings = AppearanceSettings()
        func preview(_ value: AppearanceSettings) -> some View {
            AppearancePreview(theme: theme, settings: value).frame(width: 480, height: 260).padding(20)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        let host = mount(preview(settings), size: NSSize(width: 520, height: 300))
        let baseline = try await capture(host, "preview-default")
        settings.density = .spacious; host.rootView = preview(settings)
        let spacious = try await capture(host, "preview-spacious")
        check(changedFraction(baseline, spacious) > 0.001, "Changing tab density visibly changes the live preview row spacing")
        settings = AppearanceSettings(); settings.favoriteColumns = 2; host.rootView = preview(settings)
        let columns = try await capture(host, "preview-two-columns")
        check(changedFraction(baseline, columns) > 0.001, "Changing Favorites columns visibly rearranges the live preview grid")
        settings = AppearanceSettings(); settings.showFavicons = false; host.rootView = preview(settings)
        let icons = try await capture(host, "preview-without-website-icons")
        check(changedFraction(baseline, icons) > 0.001, "Hiding website icons visibly updates the live preview")
        settings = AppearanceSettings(); settings.alwaysShowCloseButtons = true; host.rootView = preview(settings)
        let close = try await capture(host, "preview-close-buttons")
        check(changedFraction(baseline, close) > 0.001, "Always showing close buttons visibly updates the live preview")
        host.window?.orderOut(nil)

        let panel = mount(AppearancePanel(store: store, availableHeight: 400, onResetSidebarWidth: {}), size: NSSize(width: 720, height: 400))
        _ = try await capture(panel, "customization-compact")
        check(panel.fittingSize.height <= 400.5, "The customization panel fits the compact native viewport")
        panel.window?.orderOut(nil)

        var appearance = store.appearance; appearance.animationsEnabled = false; store.appearance = appearance
        let quiet = mount(OnboardingView(store: store), size: NSSize(width: 760, height: 400))
        _ = try await capture(quiet, "welcome-motion-disabled-compact")
        quiet.window?.orderOut(nil)

        appearance.animationsEnabled = true; store.appearance = appearance
        let welcome = mount(OnboardingView(store: store), size: NSSize(width: 1060, height: 700))
        _ = try await capture(welcome, "welcome-opening")
        try? await Task.sleep(for: .milliseconds(1000))
        _ = try await capture(welcome, "welcome-pen-path")
        try? await Task.sleep(for: .milliseconds(1900))
        _ = try await capture(welcome, "welcome-setup-handoff")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath: root.path),
              "Private appearance and welcome rendering never read a normal metadata key or create saved data")
        check(store.views.isEmpty && store.privateDataStore == nil && store.namedDataStores.isEmpty,
              "Composed welcome and customization never materialize a WebKit page")

        let record: [String: Any] = ["checks": checks, "failures": failures,
            "scope": "Production welcome and appearance views with own-process compositor captures; private metadata and compact geometry; no claim about Chromium page rendering"]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("welcome-customization.json"), options: .atomic)
        print("Welcome customization: \(checks) checked, \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
