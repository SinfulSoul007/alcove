import AppKit
import BrowserCore

@main struct NativeOriginalUBlockReviewChecks {
    @MainActor static func main() throws {
        guard CaptureRuntime.qualified() else {
            print("Requires qualified disposable macOS 26 / Xcode 26.5 CI.")
            exit(78)
        }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alcove-original-ublock-review-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = Data(#"{"manifest_version":2,"name":"uBlock Origin","version":"1.77.0","permissions":["webRequestBlocking","<all_urls>"]}"#.utf8)
        let package = try ExtensionPackage.prepareGeneratedResources(["manifest.json": manifest], stagingRoot: root)
        defer { try? package.discard() }

        var checked = 0
        var failures = 0
        func check(_ passed: Bool, _ name: String) {
            checked += 1
            if !passed { failures += 1 }
            print("\(passed ? "PASS" : "FAIL"): \(name)")
        }
        func details(_ alert: NSAlert) -> String {
            (((alert.accessoryView as? NSScrollView)?.documentView) as? NSTextView)?.string ?? ""
        }

        let normal = BrowserOriginalUBlockReview.alert(package: package, profileName: "Normal Profile")
        check(normal.messageText == "Install uBlock Origin?" &&
              normal.informativeText == "Install the original uBlock Origin 1.77.0 from gorhill/uBlock in Normal Profile. This enables developer mode. Private access stays off. Extension updates are manual.",
              "The existing normal-profile review and private access warning are preserved")
        check(normal.buttons.map(\.title) == ["Cancel", "Install uBlock Origin"],
              "Normal install keeps its existing actions")
        check(details(normal).contains("Profile: \u{2068}Normal Profile\u{2069}"),
              "Normal review identifies the original profile")

        let privateReview = BrowserOriginalUBlockReview.alert(
            package: package, profileName: "Private Window Group", privateSession: true
        )
        check(privateReview.informativeText.contains("private website data") &&
              privateReview.informativeText.contains("store data on disk") &&
              privateReview.informativeText.contains("developer mode"),
              "Private review discloses website access, durable data and developer mode")
        check(privateReview.buttons.map(\.title) == ["Cancel", "Install and Allow Private Access"] &&
              privateReview.buttons.first?.keyEquivalent == "\u{1b}" &&
              privateReview.buttons.last?.keyEquivalent.isEmpty == true,
              "Private access needs affirmative review and Escape cancels")
        check(details(privateReview).contains("Scope: \u{2068}Private Window Group\u{2069}") &&
              details(privateReview).contains("data on websites you visit in private windows") &&
              details(privateReview).contains("Store extension data on disk"),
              "Private details identify the private group and its data access")
        check([normal, privateReview].allSatisfy { alert in
            let disclosure = details(alert)
            return disclosure.contains("webRequestBlocking") && disclosure.contains("<all_urls>") &&
                disclosure.contains(EngineOriginalUBlockRelease.url.absoluteString) &&
                disclosure.contains(EngineOriginalUBlockRelease.sha256)
        }, "Both reviews expose the declared powers and pinned upstream release")
        print("Original uBlock review: \(checked) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
