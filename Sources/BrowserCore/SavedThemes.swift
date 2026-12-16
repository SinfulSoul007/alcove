import Foundation

public struct SavedTheme: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let palette: CustomTheme
}

/// Store the chosen colors, not the contrast-adjusted display colors. Spaces
/// take a value copy so a library edit never changes another Space's appearance.
public struct SavedThemes: Codable, Equatable, Sendable {
    public enum Failure: LocalizedError {
        case invalidName, duplicateName, duplicatePalette, full, changed

        public var errorDescription: String? {
            switch self {
            case .invalidName: "Use a theme name with 1 to 40 characters on one line."
            case .duplicateName: "You already have a theme with this name."
            case .duplicatePalette: "These colors are already saved in My Themes."
            case .full: "Remove a theme before saving more than \(SavedThemes.limit)."
            case .changed: "This theme changed in another window. Choose it again."
            }
        }
    }

    public static let limit = 24
    public private(set) var items: [SavedTheme] = []
    public init() {}

    private func clean(_ name: String, excluding id: UUID? = nil) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(trimmed.count), trimmed.utf8.count <= 512,
              trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw Failure.invalidName
        }
        guard !items.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw Failure.duplicateName
        }
        return trimmed
    }

    public mutating func save(_ palette: CustomTheme, name: String) throws {
        guard items.count < Self.limit else { throw Failure.full }
        guard !items.contains(where: { $0.palette == palette }) else { throw Failure.duplicatePalette }
        items.insert(SavedTheme(id: UUID(), name: try clean(name), palette: palette), at: 0)
    }

    public mutating func rename(_ theme: SavedTheme, to name: String) throws {
        guard let index = items.firstIndex(of: theme) else { throw Failure.changed }
        let title = try clean(name, excluding: theme.id)
        items[index] = SavedTheme(id: theme.id, name: title, palette: theme.palette)
    }

    public mutating func remove(_ theme: SavedTheme) throws {
        guard let index = items.firstIndex(of: theme) else { throw Failure.changed }
        items.remove(at: index)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for theme in items { try container.encode(theme) }
    }

    public init(from decoder: Decoder) throws {
        // An unreadable swatch must not make the entire tab library unreadable.
        guard var container = try? decoder.unkeyedContainer() else { return }
        while !container.isAtEnd, items.count < Self.limit {
            let row = try container.superDecoder()
            guard let theme = try? SavedTheme(from: row),
                  !items.contains(where: { $0.id == theme.id || $0.palette == theme.palette }),
                  let name = try? clean(theme.name) else { continue }
            items.append(SavedTheme(id: theme.id, name: name, palette: theme.palette))
        }
    }
}
