import Foundation

@main struct PreviewConfigurationChecks {
    static func main() throws {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1
            if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + message)
        }
        let configuration = try ChromiumPreviewConfiguration(applicationSupport: URL(fileURLWithPath: "/tmp/alcove-preview-configuration", isDirectory: true))
        check(configuration.metadataRoot.path == "/tmp/alcove-preview-configuration/Alcove Chromium Preview/Metadata", "Preview metadata has a distinct application directory")
        check(configuration.engineRoot.path == "/tmp/alcove-preview-configuration/Alcove Chromium Preview/Chromium", "Engine storage is the preview-only Chromium sibling")
        check(configuration.metadataRoot != configuration.engineRoot, "Metadata and native engine storage cannot share a directory")
        let urls = try ChromiumPreviewConfiguration.launchURLs(["-psn_0_12", "https://example.test/path", "http://localhost:8000/"])
        check(urls.map(\.absoluteString) == ["https://example.test/path", "http://localhost:8000/"], "Only accepted web URLs leave the deferred argument parser")
        for invalid in [["file:///tmp/private"], ["javascript:alert(1)"], ["--user-data-dir=/tmp/public"], ["https:///missing-host"], Array(repeating: "https://example.test/", count: 65)] {
            do { _ = try ChromiumPreviewConfiguration.launchURLs(invalid); check(false, "Invalid launch input was accepted") }
            catch { check(true, "Invalid launch input is reported without forwarding engine switches") }
        }
        check(try ChromiumPreviewConfiguration.openDialogID(["id": 27, "open": true]) == 27, "Open native dialogs preserve the exact SDK cancellation ID")
        check(try ChromiumPreviewConfiguration.openDialogID(["id": 27, "open": false]) == nil, "Closed native dialogs do not issue cancellation calls")
        for invalid: [String: Any] in [["id": true, "open": true], ["id": 1.5, "open": true], ["id": Int64.max, "open": true], ["open": true]] {
            do { _ = try ChromiumPreviewConfiguration.openDialogID(invalid); check(false, "Malformed native dialog accepted") }
            catch { check(true, "Malformed native dialog cannot target another request") }
        }
        print("\(checks) preview configuration checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
