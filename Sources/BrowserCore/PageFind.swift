import Foundation

/// Transient result delivery for one physical document. Native engines must
/// discard obsolete query sessions before calling capture; this token fences
/// work captured before a new request, dismissal or document replacement.
@MainActor public final class PageFindSession {
    public private(set) var documentID = UUID()
    private var requestID: UUID?
    private var completion: (@MainActor (Int, Int, Bool) -> Void)?
    public var isSearching: Bool { requestID != nil }
    public init() {}

    @discardableResult public func begin(expectedDocument: UUID,
        completion: @escaping @MainActor (Int, Int, Bool) -> Void) -> Bool {
        guard expectedDocument == documentID else { return false }
        requestID = UUID(); self.completion = completion
        return true
    }
    /// Capture on the native callback stack; invoke after leaving that stack.
    public func capture(count: Int, active: Int, final: Bool) -> (@MainActor () -> Void)? {
        guard count >= 0, active >= 0, active <= count,
              let requestID, let completion else { return nil }
        let document = documentID
        return { [weak self] in
            guard let self, self.documentID == document, self.requestID == requestID else { return }
            completion(count, active, final)
        }
    }
    public func stop() { requestID = nil; completion = nil }
    public func replaceDocument() { stop(); documentID = UUID() }

    public static func label(count: Int, active: Int, final: Bool) -> String? {
        guard count >= 0, active >= 0, active <= count else { return nil }
        if count == 0 { return final ? "No matches" : "" }
        return active == 0 ? (count == 1 ? "1 match" : "\(count) matches") : "\(active) of \(count)"
    }
}
