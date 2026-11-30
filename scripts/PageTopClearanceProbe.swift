import AppKit
import SwiftUI
import WebKit

@MainActor private final class ProbeState: ObservableObject {
    @Published var sidebarVisible = true
    @Published var omitPinnedClearance = false
}

@MainActor private final class PageHost: NSView {
    let web: WKWebView
    init(web: WKWebView) {
        self.web = web
        super.init(frame: .zero)
        web.autoresizingMask = [.width, .height]
        addSubview(web)
    }
    required init?(coder: NSCoder) { fatalError("Use init(web:)") }
    override var safeAreaInsets: NSEdgeInsets { .init(top: 0, left: 0, bottom: 0, right: 0) }
    override func layout() {
        super.layout()
        web.frame = bounds
        func removeInsets(_ view: NSView) {
            if let scroll = view as? NSScrollView {
                scroll.automaticallyAdjustsContentInsets = false
                scroll.contentInsets = .init(top: 0, left: 0, bottom: 0, right: 0)
            }
            view.subviews.forEach(removeInsets)
        }
        removeInsets(web)
    }
}

@MainActor private struct Page: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> PageHost { PageHost(web: web) }
    func updateNSView(_ view: PageHost, context: Context) {}
}

@MainActor private struct Root: View {
    @ObservedObject var chrome: NativeWindowChrome
    @ObservedObject var state: ProbeState
    let web: WKWebView
    var clearance: CGFloat {
        if state.sidebarVisible { return state.omitPinnedClearance ? 0 : max(0, chrome.pageTopInset - 8) }
        return max(0, max(chrome.height, chrome.pageTopInset) - 8)
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.24, green: 0.23, blue: 0.36)
            VStack(spacing: 0) {
                Color.clear.frame(height: clearance)
                Page(web: web)
            }
            .background(.white).clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(8).padding(.leading, state.sidebarVisible ? 260 : 0)
            if state.sidebarVisible {
                VStack {
                    Text("Native sidebar navigation").padding(.leading, chrome.leadingEdge)
                        .frame(height: chrome.height).background(NativeChromeReader(chrome: chrome))
                    Text("Pinned sidebar").foregroundStyle(.white)
                    Spacer()
                }.frame(width: 260)
            } else {
                HStack {
                    Text("Collapsed navigation").padding(.leading, chrome.leadingEdge)
                    Spacer()
                }.frame(height: chrome.height).background(NativeChromeReader(chrome: chrome))
            }
        }.ignoresSafeArea()
    }
}

@MainActor private final class Probe: NSObject, NSApplicationDelegate {
    var failures = 0
    var observations: [[String: Any]] = []
    var window: NSWindow?
    func check(_ ok: Bool, _ message: String) {
        print("\(ok ? "PASS" : "FAIL"): \(message)")
        if !ok { failures += 1 }
    }
    func settle() async { try? await Task.sleep(for: .milliseconds(250)) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        setbuf(stdout, nil)
        Task { @MainActor in
            do { try await run() } catch { check(false, "Probe error: \(error)") }
            window?.close()
            print("Page top diagnostic: \(failures) fixture failures")
            exit(failures == 0 ? 0 : 1)
        }
    }
    func run() async throws {
        let chrome = NativeWindowChrome(), state = ProbeState()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        let root = NSHostingView(rootView: Root(chrome: chrome, state: state, web: web))
        root.safeAreaRegions = []
        let w = NSWindow(contentRect: NSRect(x: 60, y: 80, width: 1000, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window = w; w.isReleasedWhenClosed = false
        w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.contentView = root; w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        web.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{margin:0;background:#fafafa;font:18px system-ui}button{display:block;margin:0;width:100%;height:26px;border:0;background:#f500ac;color:white}input{margin:24px}p{padding:24px}</style>
        <button id="top">TOP OF REAL PAGE — CLICK TARGET</button><input id="draft" value="Retained document">
        <p>The magenta page begins at the WebKit viewport. White above it is reserved native clearance.</p>
        <script>window.identity={};window.trustedClicks=0;document.getElementById('top').onclick=e=>{if(e.isTrusted)trustedClicks++};</script>
        """, baseURL: nil)
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("document.getElementById('draft')?.value") as? String) == "Retained document" { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        check((try? await web.evaluateJavaScript("document.getElementById('draft')?.value") as? String) == "Retained document", "Nonpersistent owned document is loaded")
        let destination = ProcessInfo.processInfo.environment["ALCOVE_CLEARANCE_OUTPUT"] ?? ".build/page-top-diagnostic"
        for (name, visible, omit) in [("pinned-current", true, false), ("pinned-zero-clearance", true, true), ("collapsed-current", false, false)] {
            state.sidebarVisible = visible; state.omitPinnedClearance = omit
            await settle(); root.layoutSubtreeIfNeeded(); await settle()
            let viewport = web.convert(web.bounds, to: root)
            let topInset = root.isFlipped ? viewport.minY - root.bounds.minY : root.bounds.maxY - viewport.maxY
            let point = web.convert(NSPoint(x: web.bounds.midX,
                y: web.isFlipped ? web.bounds.minY + 13 : web.bounds.maxY - 13), to: nil)
            let frameView = root.superview!
            let hit = frameView.hitTest(frameView.convert(point, from: nil))
            var chain: [String] = []; var ancestor = hit
            while let view = ancestor { chain.append(String(describing: type(of: view))); ancestor = view.superview }
            let before = (try await web.evaluateJavaScript("trustedClicks") as? Int) ?? -1
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1) else {
                    throw NSError(domain: "PageTopProbe", code: 1)
                }
                NSApp.postEvent(event, atStart: false)
            }
            for _ in 0..<60 {
                if ((try? await web.evaluateJavaScript("trustedClicks") as? Int) ?? -1) > before { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            let after = (try await web.evaluateJavaScript("trustedClicks") as? Int) ?? -1
            check((try await web.evaluateJavaScript("document.getElementById('draft').value") as? String) == "Retained document",
                  "\(name) preserves the same mounted page draft")
            let record: [String: Any] = ["case": name, "pageTopFromContent": topInset,
                "nativeHeight": chrome.height, "nativePageTopInset": chrome.pageTopInset,
                "toolbarVisible": w.toolbar?.isVisible == true, "nativeHitChain": chain,
                "topTargetTrustedClicksBefore": before, "topTargetTrustedClicksAfter": after,
                "topTargetReceivesNativeInput": after == before + 1,
                "pageViewportWidth": web.bounds.width, "pageViewportHeight": web.bounds.height]
            observations.append(record)
            print("OBSERVATION", String(data: try JSONSerialization.data(withJSONObject: record, options: .sortedKeys), encoding: .utf8)!)
            check(w.toolbar?.isVisible == true && web.bounds.width > 400 && web.bounds.height > 400,
                  "\(name) retains native normal-window toolbar and usable live viewport")
            try await MiniPlayerOwnedWindowCapture.capture(w, kind: name, directory: destination)
        }
        let output: [String: Any] = ["observations": observations, "productionChromeUnmodified": true,
            "scope": "Minimal shown normal-window titlebar boundary, not complete BrowserUI", "fixtureFailures": failures]
        try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: destination).appendingPathComponent("observations.json"), options: .atomic)
    }
}

@main struct PageTopClearanceProbe {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.regular)
        let probe = Probe(); app.delegate = probe; app.run()
    }
}
