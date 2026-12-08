import Foundation

enum PagePDFFailure: Error, Equatable, Sendable {
    case failed, invalid, tooLarge
    var message: String {
        switch self {
        case .failed: return "Could not prepare a PDF of this page. Try exporting again."
        case .invalid: return "This page did not produce a readable PDF. Try exporting again."
        case .tooLarge: return "This page is too large to export as a PDF."
        }
    }
}

/// A bounded immutable PDF envelope. The native chooser additionally requires
/// PDFKit to parse an unlocked document containing at least one page.
struct PagePDFDocument: Sendable {
    static let maximumBytes = 32 * 1_024 * 1_024
    let data: Data
    private init(data: Data) { self.data = data }

    static func decode(_ result: [String: Any]?, error: String?) -> Result<Self, PagePDFFailure> {
        guard error == nil else { return .failure(.failed) }
        guard let result, result["stream"] == nil, let encoded = result["data"] as? String else { return .failure(.invalid) }
        guard encoded.utf8.count <= ((maximumBytes + 2) / 3) * 4 else { return .failure(.tooLarge) }
        guard let data = Data(base64Encoded: encoded), data.count >= 15 else { return .failure(.invalid) }
        guard data.count <= maximumBytes else { return .failure(.tooLarge) }
        let header = Array(data.prefix(9))
        guard header.count == 9, Array(header.prefix(5)) == Array("%PDF-".utf8),
              (header[5] == 49 && (48...55).contains(header[7]) || header[5] == 50 && header[7] == 48),
              header[6] == 46, header[8] == 10 || header[8] == 13 else { return .failure(.invalid) }
        let whitespace: Set<UInt8> = [0, 9, 10, 12, 13, 32]
        let trailer = Data(data.suffix(1_024))
        guard let end = trailer.range(of: Data("%%EOF".utf8), options: .backwards),
              trailer[end.upperBound...].allSatisfy({ whitespace.contains($0) }) else { return .failure(.invalid) }
        return .success(Self(data: data))
    }
}

struct PagePDFExportState {
    enum Phase { case preparing, ready, choosing, accepted, cancelled }
    private(set) var phase = Phase.preparing
    private var document: PagePDFDocument?
    mutating func receive(_ document: PagePDFDocument) -> Bool {
        guard phase == .preparing else { return false }
        self.document = document; phase = .ready; return true
    }
    mutating func beginChoice() -> Bool {
        guard phase == .ready else { return false }
        phase = .choosing; return true
    }
    mutating func accept(destination: URL, authorized: Bool) -> Data? {
        guard phase == .choosing else { return nil }
        guard authorized, destination.isFileURL, let document else { cancel(); return nil }
        self.document = nil; phase = .accepted; return document.data
    }
    mutating func cancel() {
        guard phase != .accepted else { return }
        document = nil; phase = .cancelled
    }
}
