import Foundation

/// Local discovery metadata only. A suggestion identifies a store page, never a
/// trusted package, an approval, or a guarantee of compatibility.
public struct EngineExtensionSuggestion: Identifiable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case privacy = "Privacy"
        case reading = "Reading"
        case productivity = "Productivity"
    }

    public let listing: ExtensionStoreLocation
    public var id: String { listing.id }
    public let name: String
    public let summary: String
    public let category: Category
    public let symbol: String

    private init?(_ id: String, _ name: String, _ summary: String, _ category: Category, _ symbol: String) {
        guard let listing = try? ExtensionStoreLocation(id), EngineExtensionStoreListing.permitsPackage(listing) else { return nil }
        self.listing = listing
        self.name = name
        self.summary = summary
        self.category = category
        self.symbol = symbol
    }

    private static let suggestions: [Self] = [
        Self("pkehgijcmpdhfbdbbnkijodmdjhbjlgp", "Privacy Badger",
             "Blocks third-party trackers.", .privacy, "hand.raised.fill"),
        Self("ddkjiahejlhfcafbddmgiahcphecmpfh", "uBlock Origin Lite",
             "Ad blocking with the separate Lite extension.", .privacy, "shield.fill"),
        Self("eimadpbcbfnmbkopoojfekhnkhdbieeh", "Dark Reader",
             "Adjusts website colors for dark mode.", .reading, "moon.fill"),
        Self("dgmanlpmmkibanfdgjocnabmcaclkmod", "Just Read",
             "Removes distractions from articles.", .reading, "book.fill"),
        Self("iaiomicjabeggjcfkbimgmglanimpnae", "Tab Session Manager",
             "Saves and restores groups of tabs.", .productivity, "rectangle.stack.fill"),
        Self("knheggckgoiihginacbkhaalnibhilkk", "Notion Web Clipper",
             "Saves pages to your Notion workspace.", .productivity, "bookmark.fill")
    ].compactMap { $0 }

    /// An exact ID or store URL takes precedence over suggestion categories.
    /// Keep the original uBlock release on its separate review path.
    public static func directListing(_ input: String) -> ExtensionStoreLocation? {
        guard case let .listing(listing) = EngineExtensionInstallationDestination(storeInput: input),
              EngineExtensionStoreListing.permitsPackage(listing) else { return nil }
        return listing
    }

    /// An explicit match can surface the original installer alongside store
    /// results. This never produces a store package or starts a download.
    public static func matchesOriginalUBlock(_ input: String, category: Category? = nil) -> Bool {
        guard let destination = EngineExtensionInstallationDestination(storeInput: input) else { return false }
        switch destination {
        case .listing(let listing):
            return EngineExtensionStoreListing.isOriginalUBlock(listing)
        case .search:
            guard category == nil || category == .privacy else { return false }
            let terms = input.split(whereSeparator: \.isWhitespace)
            let keywords = "uBlock Origin original full uBO ad blocker adblocker gorhill privacy"
            return terms.allSatisfy { keywords.localizedStandardContains(String($0)) }
        case .webStore:
            return category == .privacy
        case .originalUBlockReleases:
            return true
        }
    }

    /// No search terms leave the device until the user explicitly opens the store.
    public static func matching(_ input: String, category: Category? = nil) -> [Self] {
        let terms = input.split(whereSeparator: \.isWhitespace)
        let exact = EngineExtensionInstallationDestination(storeInput: input)
        return suggestions.filter { item in
            guard category == nil || item.category == category else { return false }
            if case let .listing(listing) = exact { return item.listing == listing }
            let text = [item.name, item.summary, item.category.rawValue].joined(separator: " ")
            return terms.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }
}
