import Foundation

enum BrowserLocalFileURLPolicy {
    /// Shape validation only. The native Open panel supplies the user choice;
    /// this does not grant file-system or renderer access to any caller.
    static func permits(_ url: URL) -> Bool {
        guard url.baseURL == nil, url.isFileURL, !url.hasDirectoryPath,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "file", (parts.host ?? "").isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              let path = parts.percentEncodedPath.removingPercentEncoding,
              path.hasPrefix("/"), path != "/",
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        return true
    }
}
