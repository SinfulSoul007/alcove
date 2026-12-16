import Foundation

enum BrowserPageCaptureFailure: LocalizedError, Equatable {
    case failed, invalidData
    var errorDescription: String? {
        switch self {
        case .failed: return "The page could not provide a capture. Try again after it finishes loading."
        case .invalidData: return "The page capture is incomplete or exceeds the image size limit."
        }
    }
}

/// Bounds the native CDP envelope before allocating image bytes. EaselRaster
/// separately verifies complete PNG chunks, checksums and actual image decoding.
enum BrowserPageCapturePayload {
    static func decode(_ result: [AnyHashable: Any]?) -> Result<Data, BrowserPageCaptureFailure> {
        let maximumBytes = 33_554_432
        guard let encoded = result?["data"] as? String, !encoded.isEmpty,
              encoded.utf8.count <= ((maximumBytes + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maximumBytes,
              data.count >= 33,
              data.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]) else { return .failure(.invalidData) }
        let bytes = [UInt8](data.prefix(24))
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(bytes[offset + $1]) }
        }
        let width = word(16), height = word(20)
        guard word(8) == 13, bytes[12..<16].elementsEqual([73, 72, 68, 82]),
              width > 0, height > 0, width <= 16_384, height <= 16_384,
              width <= 40_000_000 / height else { return .failure(.invalidData) }
        return .success(data)
    }
}

/// Shape check for an already committed, exactly bound document. This grants
/// no authority to open a path, resolve another tab, or load a URL.
enum BrowserPageCaptureURLPolicy {
    static func permitsCommitted(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else { return false }
        if scheme == "http" || scheme == "https" { return parts.host?.isEmpty == false }
        return scheme == "file" && url.isFileURL && url.path.hasPrefix("/") &&
            (parts.host == nil || parts.host?.isEmpty == true || parts.host?.lowercased() == "localhost") &&
            parts.user == nil && parts.password == nil && parts.port == nil
    }
}
