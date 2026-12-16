import Foundation

enum ChromiumProfileControl {
    case history, clearBrowsingData

    var commandID: Int32 {
        switch self {
        case .history: return 40010
        case .clearBrowsingData: return 40013
        }
    }

    var path: String {
        switch self {
        case .history: return "chrome://history/"
        case .clearBrowsingData: return "chrome://settings/clearBrowserData"
        }
    }

    var title: String {
        switch self {
        case .history: return "Chromium History"
        case .clearBrowsingData: return "Chromium Browsing Data"
        }
    }

    func matches(origin: String?, entries: [[String: Any]]) -> Bool {
        let expectedOrigin = self == .history ? "chrome://history" : "chrome://settings"
        guard origin == expectedOrigin else { return false }
        let committed = entries.filter { $0["committed"] as? Bool == true }
        return committed.count == 1 && committed[0]["current"] as? Bool == true &&
            committed[0]["url"] as? String == path
    }
}

/// A saved location within the normal-profile Chromium controls.
struct ChromiumProfileControlRestore {
    let url: URL

    init?(_ address: String) {
        guard let parts = URLComponents(string: address), parts.scheme == "chrome",
              let host = parts.percentEncodedHost, host == "history" || host == "settings",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let url = parts.url, url.absoluteString == address else { return nil }
        let origin = "chrome://\(host)"
        guard address.hasPrefix(origin) else { return nil }
        if let separator = address.dropFirst(origin.count).first,
           separator != "/", separator != "?", separator != "#" { return nil }
        self.url = url
    }
}
