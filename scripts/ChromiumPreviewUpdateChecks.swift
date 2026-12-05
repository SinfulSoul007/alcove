import Foundation
import BrowserCore

@main struct ChromiumPreviewUpdateChecks {
    @MainActor static func main() async {
        var checks = 0, failures = 0, requests = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }
        let api = UpdateCatalog.apiURL
        let bytes = Data("[{\"tag_name\":\"v9.0.0\",\"draft\":false,\"prerelease\":false,\"assets\":[{\"name\":\"Alcove-9.0.0-universal-unsigned-preview.zip\",\"browser_download_url\":\"https://github.com/SinfulSoul007/alcove/releases/download/v9.0.0/Alcove-9.0.0-universal-unsigned-preview.zip\",\"state\":\"uploaded\",\"size\":1234}]}]".utf8)
        let disabled = UpdateController(installedTag: "v0.25.0", updatesEnabled: false, transport: { _ in
            requests += 1
            return (bytes, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        check(!disabled.updatesEnabled, "Chromium preview exposes no eligible update channel")
        await disabled.check(channel: .stable)
        await disabled.check(channel: .preview)
        check(requests == 0, "Manual and automatic channel attempts cannot fetch the WebKit catalog")
        check(disabled.offer == nil && disabled.installerAsset == nil && disabled.authenticatedUpdate == nil,
              "Disabled preview cannot offer or download a WebKit installer")
        check(disabled.result == nil && disabled.lastChecked == nil && !disabled.checking,
              "Disabled updater publishes no misleading check result")
        let priorRequests = requests
        let ordinary = UpdateController(installedTag: "v0.25.0", transport: { _ in
            requests += 1
            return (bytes, HTTPURLResponse(url: api, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        await ordinary.check(channel: .stable)
        check(ordinary.offer?.tag == "v9.0.0" && requests == priorRequests + 1, "Existing WebKit catalog behavior stays available")
        print("\(checks) preview updater checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
