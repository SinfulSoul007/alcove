import AppKit
import SwiftUI
import WebKit
import Vision
import ImageIO
import CryptoKit
import BrowserCore

private enum MiniTransitionError: Error { case timeout(String), image, baselineText }
@MainActor private final class TransitionPlayerWebView: WKWebView {
    @objc(_isPlayingAudio) func testCachedAudioState() -> Bool { true }
    override var url: URL? { URL(string: "about:blank") }
    override func requestMediaPlaybackState(completionHandler: @escaping @MainActor (WKMediaPlaybackState) -> Void) { completionHandler(.playing) }
}

/// Actual owned compositor pixels from the production sidebar. Controlled
/// playback metadata isolates UI animation; decoded audio has a separate test.
@main struct SidebarMiniPlayerTransitionChecks {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() }
            catch { print("FAIL: Mini Player profile transition fixture:", error); exit(1) }
        }
        NSApplication.shared.run(); print("FAIL: Profile transition loop ended before its summary"); exit(1)
    }
    @MainActor static func run() async throws {
        guard let directory = ProcessInfo.processInfo.environment["ALCOVE_MINI_CAPTURE_ROOT"] else { throw CocoaError(.fileNoSuchFile) }
        let owned = try OwnedWebsiteStores(); guard await owned.cleanup() else { exit(1) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.MiniTransition." + UUID().uuidString)
        let key = SymmetricKey(size: .bits256), store = BrowserStore(dataRoot: root, keyProvider: { _ in key })
        store.preferences.onboardingCompleted = true; store.onboardingVisible = false
        var appearance = store.appearance; appearance.textScale = 1.35; appearance.animationsEnabled = true; store.appearance = appearance
        let beta = try store.createProfile(name: "Beta Empty"); try owned.register(beta)
        let alpha = try store.createProfile(name: "Alpha Account"); try owned.register(alpha)
        let source = store.newTab(); _ = store.newTab()
        let web = TransitionPlayerWebView(); store.registerView(web, for: source, profile: alpha)
        store.update(source) { $0.title = "ALPHA MEDIA SECRET" }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 700), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sidebar = BrowserSidebar(store: store, chrome: NativeWindowChrome(), reveal: SidebarRevealController(), width: 360, windowHeight: 700, motion: .linear(duration: 1), interactionBlocked: false, resizing: false)
        let content = NSHostingView(rootView: HStack(spacing: 0) { sidebar.frame(width: 360).background(store.activeTheme.surface); Color.gray.opacity(0.15) }.environmentObject(UpdateController(installedTag: "v0.24.0-preview.1")))
        window.contentView = content; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        func require(_ name: String, _ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(12))
            while ContinuousClock.now < deadline { if predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
            throw MiniTransitionError.timeout(name)
        }
        func text(in name: String) throws -> String {
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name + "-window.png")
            guard let data = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(data, 0, nil) else { throw MiniTransitionError.image }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = ["en-US"]; request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined().lowercased().filter(\.isLetter)
        }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        try await require("foreground owned transition window") { NSApp.isActive && window.isKeyWindow }
        try await require("Alpha Mini Player visible") { content.layoutSubtreeIfNeeded(); return store.sidebarMiniPlayer.entry?.id == source }
        try await Task.sleep(for: .milliseconds(80))
        try await MiniPlayerOwnedWindowCapture.capture(window, kind: "transition-alpha", directory: directory)
        let before = try text(in: "transition-alpha")
        guard before.contains("alphamediasecret") else { throw MiniTransitionError.baselineText }
        check(true, "Owned compositor and OCR positively identify Alpha's media title before switching profiles")
        try store.focusProfileSpace(beta)
        for index in 0..<3 {
            try await Task.sleep(for: .milliseconds(index == 0 ? 20 : 40)); content.layoutSubtreeIfNeeded()
            let name = "transition-beta-\(index)"
            try await MiniPlayerOwnedWindowCapture.capture(window, kind: name, directory: directory)
            let output = try text(in: name)
            check(store.activeProfileID == beta && !output.contains("alphamediasecret"),
                  "Beta's actual early compositor frame \(index) contains no retiring Alpha media title")
        }
        window.contentView = nil; window.close(); store.shutdown()
        guard await owned.cleanup() else { exit(1) }
        try? FileManager.default.removeItem(at: root)
        print("Sidebar Mini Player transition checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
