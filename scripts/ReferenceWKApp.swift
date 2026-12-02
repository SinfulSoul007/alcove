import AppKit
import WebKit

@MainActor private final class ReferenceWKDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    var web: WKWebView?
    var observation: NSKeyValueObservation?
    var reportURL: URL?
    var states: [[String: Any]] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let arguments = CommandLine.arguments
            guard arguments.count == 3, arguments[1] == "--owned-config" else { throw CocoaError(.fileReadInvalidFileName) }
            let configURL = URL(fileURLWithPath: arguments[2]).standardizedFileURL
            let data = try Data(contentsOf: configURL)
            guard data.count <= 4096, let config = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  Set(config.keys) == ["url", "report"], let url = config["url"].flatMap(URL.init(string:)),
                  url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
                  let report = config["report"].map({ URL(fileURLWithPath: $0).standardizedFileURL }),
                  report.deletingLastPathComponent() == configURL.deletingLastPathComponent(),
                  report.lastPathComponent == "reference-app-state.json" else { throw CocoaError(.fileReadCorruptFile) }
            reportURL = report
            let configuration = WKWebViewConfiguration()
            configuration.preferences.isElementFullscreenEnabled = true
            configuration.websiteDataStore = .nonPersistent()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 678, height: 579),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Owned WebKit reference"
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 678, height: 579))
            let web = WKWebView(frame: host.bounds, configuration: configuration)
            web.translatesAutoresizingMaskIntoConstraints = true
            web.autoresizingMask = [.width, .height]
            host.addSubview(web)
            window.contentView = host
            self.window = window; self.web = web
            observation = web.observe(\.fullscreenState, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.record() }
            }
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            record()
            web.load(URLRequest(url: url))
        } catch { print("REFERENCE_APP_FAIL", error); NSApp.terminate(nil) }
    }

    func record() {
        guard let web, let reportURL else { return }
        let state: String
        switch web.fullscreenState {
        case .notInFullscreen: state = "notInFullscreen"
        case .enteringFullscreen: state = "enteringFullscreen"
        case .inFullscreen: state = "inFullscreen"
        case .exitingFullscreen: state = "exitingFullscreen"
        @unknown default: state = "unknown"
        }
        if states.count < 64 {
            states.append(["state": state, "uptime": ProcessInfo.processInfo.systemUptime,
                "webWindowNumber": web.window?.windowNumber ?? -1, "originWindowNumber": window?.windowNumber ?? -1,
                "webWidth": web.bounds.width, "webHeight": web.bounds.height])
        }
        let value: [String: Any] = ["states": states, "currentState": state,
            "elementFullscreenEnabled": web.configuration.preferences.isElementFullscreenEnabled,
            "dataPersistent": web.configuration.websiteDataStore.isPersistent,
            "host": "plain-AppKit-frame-autoresizing", "customFullscreenHandler": false,
            "pageScriptsInjected": false, "consumerSourceImported": false]
        try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            .write(to: reportURL, options: .atomic)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main private struct ReferenceWKApp {
    @MainActor static func main() {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { print("Hosted-only reference app"); exit(2) }
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        let delegate = ReferenceWKDelegate()
        NSApp.delegate = delegate
        withExtendedLifetime(delegate) { NSApp.run() }
    }
}
