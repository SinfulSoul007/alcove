import Foundation
import CoreFoundation

enum ChromiumPreviewConfigurationError: LocalizedError {
    case unavailableApplicationSupport, invalidLaunchArguments, malformedNativeDialog
    var errorDescription: String? {
        switch self {
        case .unavailableApplicationSupport: return "The Chromium preview could not locate its application support directory."
        case .invalidLaunchArguments: return "This preview accepts up to 64 HTTP or HTTPS links as launch arguments. Engine switches and other URL schemes are unavailable."
        case .malformedNativeDialog: return "The native engine supplied a dialog this preview could not identify safely."
        }
    }
}

/// The preview isolates metadata and engine directories; MetadataKey's service
/// uses its bundle identifier. The pinned engine uses the fixed "Ardia Safe
/// Storage" / "Ardia" item across normal profiles, not a bundle-specific item.
/// Public Alcove profiles are never imported implicitly.
struct ChromiumPreviewConfiguration {
    let metadataRoot: URL
    let engineRoot: URL
    init(applicationSupport: URL) throws {
        if !applicationSupport.isFileURL { throw ChromiumPreviewConfigurationError.unavailableApplicationSupport }
        metadataRoot = applicationSupport.appendingPathComponent("Alcove Chromium Preview/Metadata", isDirectory: true).standardizedFileURL
        engineRoot = applicationSupport.appendingPathComponent("Alcove Chromium Preview/Chromium", isDirectory: true).standardizedFileURL
    }
    static func launchURLs(_ arguments: [String]) throws -> [URL] {
        var result: [URL] = []
        for argument in arguments {
            if argument.hasPrefix("-psn_") { continue }
            guard result.count < 64, argument.utf8.count <= 16384,
                  let parts = URLComponents(string: argument),
                  ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.host?.isEmpty == false, let url = parts.url else {
                throw ChromiumPreviewConfigurationError.invalidLaunchArguments
            }
            result.append(url)
        }
        return result
    }
    static func openDialogID(_ payload: [String: Any]) throws -> Int32? {
        guard let isOpen = payload["open"] as? Bool else { throw ChromiumPreviewConfigurationError.malformedNativeDialog }
        if !isOpen { return nil }
        guard let number = payload["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let identifier = Int32(number.stringValue), identifier >= 0 else {
            throw ChromiumPreviewConfigurationError.malformedNativeDialog
        }
        return identifier
    }
}
