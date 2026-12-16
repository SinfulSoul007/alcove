import AppKit
import SwiftUI
import BrowserCore
import CryptoKit
import Vision

/// Runs only in the disposable native runner. Captures the production views
/// through the own-process window compositor, never a desktop screenshot.
@main struct WelcomeCustomizationNativeChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing welcome UI checks outside the qualified disposable runner\n", stderr); exit(78)
        }
        setbuf(stdout, nil)
        let expectedMotion = ProcessInfo.processInfo.environment["ALCOVE_WELCOME_EXPECT_REDUCE_MOTION"]
        if let expectedMotion, !["true", "false"].contains(expectedMotion) {
            fputs("Expected Reduce Motion must be true or false\n", stderr); exit(64)
        }
        let actualMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let preflight: [String: Any] = ["qualified": true, "actualReduceMotion": actualMotion,
            "expectedReduceMotion": expectedMotion ?? "unspecified", "pid": ProcessInfo.processInfo.processIdentifier,
            "runID": ProcessInfo.processInfo.environment["GITHUB_RUN_ID"] ?? "",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "source": "NSWorkspace.accessibilityDisplayShouldReduceMotion"]
        guard let data = try? JSONSerialization.data(withJSONObject: preflight, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { exit(2) }
        print("WELCOME_MOTION_PREFLIGHT_JSON", json)
        if let expectedMotion, actualMotion != (expectedMotion == "true") {
            fputs("Requested runner motion preference is not the actual NSWorkspace preference; refusing to test the wrong case\n", stderr)
            exit(2)
        }
        if CommandLine.arguments.contains("--motion-preflight") { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Welcome customization fixture:", error); exit(2) }
        }
        NSApp.run()
    }

    @MainActor static func run() async throws -> Int32 {
        guard let output = ProcessInfo.processInfo.environment["ALCOVE_WELCOME_RENDER_DIR"] else { throw CocoaError(.fileNoSuchFile) }
        var checks = 0, failures = 0
        var measurements: [String: Double] = [:]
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

        func recognizedText(_ bitmap: NSBitmapImageRep) throws -> String {
            guard let cgImage = bitmap.cgImage else { throw CocoaError(.coderInvalidValue) }
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        func previewChanged(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, _ name: String, minimum: Double) -> Bool {
            let fraction = changedFraction(a, b); measurements[name] = fraction
            print("PREVIEW_CHANGED_FRACTION", name, fraction, "minimum", minimum)
            return fraction > minimum
        }

        var settings = AppearanceSettings()
        func preview(_ value: AppearanceSettings, palette: CustomTheme = SidebarTheme.lavender.palette) -> some View {
            AppearancePreview(theme: AppearanceTheme(palette: palette), settings: value).frame(width: 480, height: 260).padding(20)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        let host = mount(preview(settings), size: NSSize(width: 520, height: 300))
        let baseline = try await capture(host, "preview-default")
        settings.density = .spacious; host.rootView = preview(settings)
        let spacious = try await capture(host, "preview-spacious")
        check(previewChanged(baseline, spacious, "density", minimum: 0.001), "Changing tab density visibly changes the live preview row spacing")
        settings = AppearanceSettings(); settings.favoriteColumns = 2; host.rootView = preview(settings)
        let columns = try await capture(host, "preview-two-columns")
        check(previewChanged(baseline, columns, "columns", minimum: 0.001), "Changing Favorites columns visibly rearranges the live preview grid")
        settings = AppearanceSettings(); settings.showFavicons = false; host.rootView = preview(settings)
        let icons = try await capture(host, "preview-without-website-icons")
        check(previewChanged(baseline, icons, "website-icons", minimum: 0.0001), "Hiding website icons visibly updates the live preview")
        settings = AppearanceSettings(); settings.alwaysShowCloseButtons = true; host.rootView = preview(settings)
        let close = try await capture(host, "preview-close-buttons")
        check(previewChanged(baseline, close, "close-buttons", minimum: 0.0001), "Always showing close buttons visibly updates the live preview")
        var palette = CustomTheme(background: .init(0.12, 0.06, 0.24), secondary: .init(0.04, 0.28, 0.26), accent: .white)
        host.rootView = preview(settings, palette: palette)
        let diagonal = try await capture(host, "preview-diagonal")
        palette.gradientDirection = .upLeft
        host.rootView = preview(settings, palette: palette)
        let reversed = try await capture(host, "preview-reversed")
        check(previewChanged(diagonal, reversed, "gradient-direction", minimum: 0.04),
              "Reversing the gradient redistributes the same colors in the live preview")
        host.window?.orderOut(nil)

        let panel = mount(AppearancePanel(store: store, availableHeight: 400, onResetSidebarWidth: {}), size: NSSize(width: 720, height: 400))
        _ = try await capture(panel, "customization-compact")
        check(panel.fittingSize.height <= 400.5, "The customization panel fits the compact native viewport")
        let originalPalette = store.space.customTheme
        store.setCustomTheme(palette)
        try store.saveCurrentTheme(in: store.space.id, name: "Blue Hour")
        let savedImage = try await capture(panel, "customization-saved-theme")
        let savedText = try recognizedText(savedImage)
        check(savedText.localizedCaseInsensitiveContains("Blue Hour") && panel.fittingSize.width <= 720.5 &&
              panel.fittingSize.height <= 400.5, "A named theme is visible in compact Customize without widening its window")
        try store.removeTheme(store.savedThemes[0], in: store.space.id)
        store.session.spaces[store.spaceIndex].customTheme = originalPalette
        panel.window?.orderOut(nil)

        var appearance = store.appearance; appearance.animationsEnabled = false; store.appearance = appearance
        let quiet = mount(OnboardingView(store: store, updates: UpdateController(installedTag: "test")), size: NSSize(width: 760, height: 400))
        let quietImage = try await capture(quiet, "welcome-motion-disabled-compact")
        let quietText = try recognizedText(quietImage)
        check(quietText.contains("Skip setup") && quietText.contains("Continue") && !quietText.contains("Skip intro"),
              "Animation-off compact setup immediately shows its visible navigation controls")
        // Exercise the actual default button in the compact welcome window.
        func advance(_ view: NSView) async throws {
            guard let window = view.window, window.isKeyWindow else { throw CocoaError(.coderInvalidValue) }
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
                else { throw CocoaError(.coderInvalidValue) }
                NSApp.sendEvent(event)
            }
            await settle()
        }
        try await advance(quiet)
        let styles = try await capture(quiet, "welcome-theme-compact")
        let styleText = try recognizedText(styles)
        print("WELCOME_THEME_OCR", styleText)
        check(styleText.contains("Find your atmosphere"), "Return advances from the welcome to theme selection")
        check(styleText.contains("Lavender") && styleText.contains("Graphite"),
              "The first and last rows of theme choices are visible without scrolling")
        try await advance(quiet)
        let finalStep = try await capture(quiet, "welcome-space-compact")
        let finalText = try recognizedText(finalStep)
        print("WELCOME_SPACE_OCR", finalText)
        check(finalText.contains("Start browsing") && finalText.contains("Space name"),
              "The final step exposes both the Space editor and the finish button even at compact height")
        func showsBrowserChoices(_ text: String) -> Bool {
            text.localizedCaseInsensitiveContains("new versions") && text.localizedCaseInsensitiveContains("default browser")
        }
        check(showsBrowserChoices(finalText),
              "The update and default browser choices are visible without scrolling in the short window")
        quiet.window?.setContentSize(NSSize(width: 1060, height: 740))
        let regularText = try recognizedText(await capture(quiet, "welcome-space-regular"))
        check(showsBrowserChoices(regularText), "Both browser choices remain visible after expanding the Space editor")
        quiet.window?.setContentSize(NSSize(width: 800, height: 540))
        let resizedText = try recognizedText(await capture(quiet, "welcome-space-resized"))
        check(showsBrowserChoices(resizedText) && resizedText.contains("Space name") && resizedText.contains("Start browsing"),
              "Shrinking the window restores the compact setup with the editor, choices and finish action visible")
        quiet.window?.orderOut(nil)

        var draft = WelcomeSpaceDraft(store.space, index: store.spaceIndex)
        func editor(_ value: WelcomeSpaceDraft) -> some View {
            let theme = AppearanceTheme(palette: SidebarTheme.lavender.palette)
            return WelcomeSpaceEditor(draft: .constant(value), theme: theme, motion: nil)
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { theme.surface }.environment(\.colorScheme, .light)
        }
        let card = mount(editor(draft), size: NSSize(width: 440, height: 300))
        let beforeIcon = try await capture(card, "welcome-space-icon-default")
        draft.symbol = .travel
        card.rootView = editor(draft)
        let afterIcon = try await capture(card, "welcome-space-icon-travel")
        check(previewChanged(beforeIcon, afterIcon, "welcome-icon", minimum: 0.001),
              "Selecting a Space symbol visibly changes the editor without committing the draft")
        check(store.space.icon != SpaceSymbol.travel.rawValue, "Previewing the symbol leaves the sidebar selection unchanged")
        card.window?.orderOut(nil)

        appearance.animationsEnabled = true; store.appearance = appearance
        let welcomeStarted = ContinuousClock.now
        let welcome = mount(OnboardingView(store: store, updates: UpdateController(installedTag: "test")), size: NSSize(width: 1060, height: 700))
        let openingImage = try await capture(welcome, "welcome-opening")
        let openingElapsed = welcomeStarted.duration(to: .now) / .seconds(1)
        // Capture before running OCR so recognition cannot consume playback time.
        try? await Task.sleep(until: welcomeStarted + .seconds(1.30), clock: .continuous)
        let penImage = try await capture(welcome, "welcome-pen-path")
        let penElapsed = welcomeStarted.duration(to: .now) / .seconds(1)
        try? await Task.sleep(until: welcomeStarted + .seconds(3.50), clock: .continuous)
        let handoffImage = try await capture(welcome, "welcome-setup-handoff")
        let handoffElapsed = welcomeStarted.duration(to: .now) / .seconds(1)
        let captureElapsed = ["opening": openingElapsed, "pen": penElapsed, "handoff": handoffElapsed]
        print("WELCOME_CAPTURE_ELAPSED", captureElapsed)
        let openingText = try recognizedText(openingImage)
        let handoffText = try recognizedText(handoffImage)
        let systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        print("SYSTEM_REDUCE_MOTION", systemReduceMotion, "ALCOVE_ANIMATIONS", store.appearance.animationsEnabled, "OPENING_OCR", openingText)
        check(systemReduceMotion ? openingText.contains("Skip setup") : openingText.contains("Skip intro"),
              "The composed first opening exposes the correct immediate skip control for the system motion setting")
        let motionChangedFraction = changedFraction(openingImage, penImage)
        print("WELCOME_MOTION_CHANGED_FRACTION", motionChangedFraction)
        if !systemReduceMotion {
            check(motionChangedFraction > 0.001,
                  "With system Reduce Motion off the original greeting visibly changes between composed native frames")
        }
        check(handoffText.contains("Skip setup") && handoffText.contains("Continue") && !handoffText.contains("Skip intro"),
              "The original timed greeting hands off to visible setup navigation")
        check(keyReads == 0 && !FileManager.default.fileExists(atPath: root.path),
              "Private appearance and welcome rendering never read a normal metadata key or create saved data")
        check(store.views.isEmpty && store.privateDataStore == nil && store.namedDataStores.isEmpty,
              "Composed welcome and customization never materialize a WebKit page")

        let record: [String: Any] = ["checks": checks, "failures": failures, "previewChangedFractions": measurements,
            "systemReduceMotion": systemReduceMotion, "animationsEnabled": store.appearance.animationsEnabled, "openingOCR": openingText,
            "expectedReduceMotion": ProcessInfo.processInfo.environment["ALCOVE_WELCOME_EXPECT_REDUCE_MOTION"] ?? "unspecified",
            "captureElapsedSeconds": captureElapsed, "motionChangedFraction": motionChangedFraction,
            "scope": "Production welcome and appearance views with own-process compositor captures; private metadata and compact geometry; no claim about Chromium page rendering"]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("welcome-customization.json"), options: .atomic)
        print("Welcome customization: \(checks) checked, \(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
