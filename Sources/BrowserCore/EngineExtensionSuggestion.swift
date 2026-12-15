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
        Self("aapbdbdomjkkjkaonfhkkikfgjllcleb", "Google Translate",
             "Translates selected text.", .reading, "character.book.closed.fill"),
        Self("chphlpgkkbolifaimnlloiipkdnihall", "OneTab",
             "Collects open tabs into a list.", .productivity, "rectangle.stack.fill"),
        Self("jldhpllghnbhlbpcmnajkpdmadaolakh", "Todoist for Chrome",
             "Saves webpages as tasks.", .productivity, "checkmark.circle.fill")
    ].compactMap { $0 }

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
