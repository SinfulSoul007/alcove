import AppKit
import SwiftUI
import BrowserCore
import CryptoKit
import ApplicationServices

/// Real Downloads collection, with no vendor runtime. Execute only on the
/// qualified disposable runner. Synthetic data and keys stay under /tmp.
@main struct NativeDownloadsAvailabilityChecks {
    @MainActor static func main() {
        guard CaptureRuntime.qualified() else {
            fputs("Refusing native download checks outside the qualified disposable runner\n", stderr); exit(78)
        }
        NSApplication.shared.setActivationPolicy(.regular); setbuf(stdout, nil)
        Task { @MainActor in
            do { exit(try await run()) }
            catch { print("FAIL: Native Downloads fixture:", error); exit(2) }
        }
        NSApp.run()
    }

    @MainActor static func run() async throws -> Int32 {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(name)")
        }
        func attribute(_ node: AnyObject, _ name: NSAccessibility.Attribute) -> Any? {
            let selector = NSSelectorFromString("accessibilityAttributeValue:")
            guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector, with: name.rawValue)?.takeUnretainedValue()
        }
        func modern(_ node:AnyObject,_ property:String)->Any? {
            let selector=NSSelectorFromString(property)
            guard let object=node as? NSObject,object.responds(to:selector) else{return nil}
            return object.perform(selector)?.takeUnretainedValue()
        }
        func elements(_ root: Any) -> [AnyObject] {
            var result: [AnyObject] = [], visited: Set<ObjectIdentifier> = []
            func walk(_ value: Any) {
                let node = value as AnyObject
                guard result.count < 3000, visited.insert(ObjectIdentifier(node)).inserted else { return }
                result.append(node)
                ((attribute(node, .children) as? [Any] ?? []) + (node.accessibilityChildren?() ?? [])).forEach(walk)
            }
            walk(root); return result
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.DownloadAvailability." + UUID().uuidString)
        let key = SymmetricKey(size: .bits256)
        defer { try? FileManager.default.removeItem(at: root) }
        for (engine, isPrivate, label) in [(BrowserPageEngine.chromium, false, "normal native"), (.chromium, true, "private native"), (.webKit, true, "private WebKit")] {
            let store = BrowserStore(isPrivate: isPrivate, pageEngine: engine,
                dataRoot: root.appendingPathComponent(label), keyProvider: { _ in key })
            store.onboardingVisible = false; store.showDownloads()
            let hosting = NSHostingView(rootView: LibraryPanel(store: store)); hosting.safeAreaRegions = []; hosting.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 580),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = hosting; window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            defer { window.contentView = nil; window.close(); store.shutdown() }
            _ = await Task.detached {
                var value: CFTypeRef?
                return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &value) == .success
            }.value
            try await Task.sleep(for: .milliseconds(300)); hosting.layoutSubtreeIfNeeded()
            let nodes = elements(hosting)
            let nativeStatus = nodes.first { (attribute($0, .identifier) as? String ?? $0.accessibilityIdentifier?()) == "native-download-capability" }
            let legacyLabels = nodes.flatMap { node in
                [attribute(node, .value) as? String, attribute(node, .title) as? String,
                 attribute(node, .description) as? String, node.accessibilityLabel?()].compactMap { $0 }
            }.joined(separator: " ")
            // NSAccessibilityStaticText requires accessibilityValue, not Label.
            // SwiftUI elements may implement only the modern protocol and have
            // no legacy accessibilityAttributeValue: selector.
            let modernLabels = nodes.flatMap { node in
                [modern(node,"accessibilityValue") as? String, modern(node,"accessibilityTitle") as? String,
                 modern(node,"accessibilityLabel") as? String].compactMap { $0 }
            }.joined(separator: " ")
            let labels = legacyLabels + " " + modernLabels
            if engine == .webKit {
                let diagnostic:[String:Any] = ["section":store.librarySection.rawValue,
                    "visibleDownloads":store.downloadsForActiveProfile.count,"nodes":nodes.count,
                    "nativeStatus":nativeStatus != nil,"legacyText":String(legacyLabels.prefix(2000)),
                    "modernText":String(modernLabels.prefix(2000))]
                let data=try JSONSerialization.data(withJSONObject:diagnostic,options:[.sortedKeys])
                print("DOWNLOAD_AX_DIAGNOSTIC",String(decoding:data,as:UTF8.self))
            }
            if engine == .chromium {
                check(nativeStatus != nil, "\(label): Downloads explains the unavailable engine capability")
                check(!labels.contains("Downloads from this window will appear here."), "\(label): Downloads does not promise a WebKit list will populate")
                check(store.views.isEmpty && store.downloads.isEmpty, "\(label): Opening Downloads starts no fallback page or fake transfer")
            } else {
                check(nativeStatus == nil && labels.contains("Downloads from this window will appear here."), "WebKit retains its existing Downloads collection")
            }
        }
        print("\(checks - failures)/\(checks) native download availability checks passed")
        return failures == 0 ? 0 : 1
    }
}
