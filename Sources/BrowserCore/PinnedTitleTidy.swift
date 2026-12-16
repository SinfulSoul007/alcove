import Foundation

/// Saved-label policy only. A controller supplies an epoch and revokes it on
/// ownership/intent changes; this value type neither calls a model nor writes.
public enum PinnedTitleTidy {
    public struct Input: Codable, Equatable, Sendable {
        public let title: String
        public let host: String
    }
    public struct Request: Equatable, Sendable {
        public let input: Input
        fileprivate let tabID: UUID
        fileprivate let profileID: UUID
        fileprivate let spaceID: UUID
        fileprivate let epoch: UUID
        fileprivate let savedURL: String
        fileprivate let originalTitle: String
        fileprivate let favorite: Bool
    }

    public static func request(tab: Tab, profileID: UUID, spaceID: UUID, epoch: UUID) -> Request? {
        guard tab.pinned, tab.customTitle == nil, tab.originalPinnedTitle == nil else { return nil }
        let address = tab.homeURL ?? tab.url
        guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(),
              ["https", "http"].contains(scheme), parts.url != nil,
              let host = parts.host, !host.isEmpty, host.utf8.count <= 253 else { return nil }
        let original = tab.pinnedTitle ?? tab.title
        // Bound before normalization/serialization; never pass the saved URL's
        // path, query, fragment, credentials or port to the model.
        let bounded = boundedUTF8(original, bytes: 512)
        let words = bounded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let cleaned = String(words.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .precomposedStringWithCanonicalMapping
        let title = boundedUTF8(cleaned, bytes: 512).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return Request(input: Input(title: title, host: host), tabID: tab.id, profileID: profileID,
                       spaceID: spaceID, epoch: epoch, savedURL: address, originalTitle: original,
                       favorite: tab.favorite == true)
    }

    public static func applying(_ proposed: String, to tab: Tab, profileID: UUID, spaceID: UUID,
                                epoch: UUID, request original: Request) -> Tab? {
        guard request(tab: tab, profileID: profileID, spaceID: spaceID, epoch: epoch) == original,
              proposed.utf8.count <= 512 else { return nil }
        var name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count >= 2, let first = name.first, let last = name.last,
           (first == "\"" && last == "\"") || (first == "'" && last == "'") || (first == "“" && last == "”") {
            name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        name = name.precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name.count <= 40, name.utf8.count <= 512,
              name.count < original.originalTitle.count,
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ||
                  (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
              }) else { return nil }
        var changed = tab
        changed.originalPinnedTitle = original.originalTitle
        changed.pinnedTitle = name
        return changed
    }

    public static func restoring(_ tab: Tab) -> Tab? {
        guard tab.pinned, tab.customTitle == nil, let original = tab.originalPinnedTitle else { return nil }
        var changed = tab
        changed.pinnedTitle = original
        changed.originalPinnedTitle = nil
        return changed
    }

    private static func boundedUTF8(_ value: String, bytes limit: Int) -> String {
        var prefix = Array(value.utf8.prefix(limit))
        // A UTF-8 prefix may end inside a scalar. At most three trailing bytes
        // need removal; never create replacement characters or a partial scalar.
        while !prefix.isEmpty {
            if let text = String(bytes: prefix, encoding: .utf8) { return text }
            prefix.removeLast()
        }
        return ""
    }
}
