import Foundation

/// A link list, never a rendered document. Reading an export does not load
/// pages, resolve images, or interpret HTML, scripts or reference definitions.
public struct SidebarMarkdownImport: Sendable {
    public struct Link: Sendable {
        public let title: String
        public let url: String
        public let folder: String?
        fileprivate let bare: Bool
    }

    public struct Collection: Sendable {
        public let name: String
        public fileprivate(set) var folders: [BookmarkHTMLImport.Folder] = []
        public fileprivate(set) var links: [Link] = []
    }

    public let spaces: [Collection]
    public let linkCount: Int
    public let skippedLinkCount: Int
    public let sharedFavoriteCount: Int
    private static let byteLimit = 8 * 1024 * 1024

    public static func read(from file: URL) throws -> Self {
        guard file.isFileURL else { throw ImportFailure.unreadable }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ImportFailure.unreadable }
        guard (values.fileSize ?? 0) <= byteLimit else { throw ImportFailure.tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(262_144, byteLimit - data.count + 1)), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= byteLimit - data.count else { throw ImportFailure.tooLarge }
            data.append(chunk)
        }
        return try Self(data: data)
    }

    public init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw ImportFailure.tooLarge }
        guard let source = String(data: data, encoding: .utf8), !source.utf8.contains(0) else {
            throw ImportFailure.unreadable
        }
        var parser = Parser()
        var text = source[...]
        if text.first == "\u{feff}" { text = text.dropFirst() }
        while !text.isEmpty {
            try Task.checkCancellation()
            let end = text.firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[..<end]
            guard line.utf8.count <= 32_768 else { throw ImportFailure.tooLarge }
            try parser.consume(line.trimmingCharacters(in: .whitespaces))
            text = text[end...].dropFirst()
        }
        guard parser.count > 0 else { throw ImportFailure.noLinks }
        spaces = parser.spaces.filter { !$0.links.isEmpty || !$0.folders.isEmpty }
        linkCount = parser.count
        skippedLinkCount = parser.skipped
        sharedFavoriteCount = Self.sharedPrefix(in: spaces)
    }

    public func spaceNames(avoiding existing: [String]) -> [String] {
        var names = Names(limit: 60, used: Set(existing.map(Names.key)))
        return spaces.map { names.allocate($0.name) }
    }

    // Arc exports may also put loose tabs under Favorites. Only offer the
    // identical prefix, and leave the choice to the person reviewing the file.
    private static func sharedPrefix(in spaces: [Collection]) -> Int {
        guard spaces.count > 1, let first = spaces.first else { return 0 }
        var seen: Set<String> = []
        var length = 0
        for (index, link) in first.links.enumerated() {
            guard seen.insert(link.url).inserted, spaces.allSatisfy({ space in
                guard space.links.indices.contains(index) else { return false }
                let row = space.links[index]
                return row.bare && row.url == link.url && row.folder == "Favorites"
            }) else { break }
            length += 1
        }
        return length
    }
}

private extension SidebarMarkdownImport {
    enum ImportFailure: LocalizedError {
        case unreadable, tooLarge, noLinks
        var errorDescription: String? {
            switch self {
            case .unreadable: "Choose a UTF-8 Markdown file from your Mac."
            case .tooLarge: "This sidebar is too large or deeply nested. Try importing a smaller section."
            case .noLinks: "No website links were found. Put each HTTP or HTTPS link on its own line."
            }
        }
    }

    struct Names {
        let limit: Int
        var used: Set<String> = []
        var nextSuffix: [String: Int] = [:]

        static func key(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }

        mutating func allocate(_ base: String) -> String {
            let normalized = Self.key(base)
            if used.insert(normalized).inserted { return base }
            var number = nextSuffix[normalized] ?? 2
            while true {
                let suffix = " (\(number))"
                let name = String(base.prefix(limit - suffix.count)) + suffix
                number += 1
                if used.insert(Self.key(name)).inserted { nextSuffix[normalized] = number; return name }
            }
        }
    }

    struct Parser {
        var spaces: [Collection] = []
        var count = 0, skipped = 0
        private var folderCount = 0
        private var ancestors: [(level: Int, name: String)] = []
        private var names = Names(limit: 80)
        private var fence: String?

        mutating func consume(_ line: String) throws {
            guard !line.isEmpty else { return }
            if let fence {
                if line.hasPrefix(fence), line.allSatisfy({ $0 == fence.first }) { self.fence = nil }
                return
            }
            if line.hasPrefix("~~~") || line.hasPrefix("\u{60}\u{60}\u{60}") {
                fence = String(line.prefix { $0 == line.first })
                return
            }
            let level = line.prefix { $0 == "#" }.count
            if level > 0 {
                let title = line.dropFirst(level)
                guard title.isEmpty || title.first?.isWhitespace == true else { return }
                guard level <= 33 else { throw ImportFailure.tooLarge }
                let name = Self.clean(title, limit: level == 1 ? 60 : 80)
                if level == 1 {
                    try beginSpace(name.isEmpty ? "Space \(spaces.count + 1)" : name)
                } else {
                    if spaces.isEmpty { try beginSpace("Imported Links") }
                    guard folderCount < 4_096 else { throw ImportFailure.tooLarge }
                    folderCount += 1
                    while let parent = ancestors.last, parent.level >= level { ancestors.removeLast() }
                    let unique = names.allocate(name.isEmpty ? "Untitled" : name)
                    spaces[spaces.count - 1].folders.append(.init(name: unique, parent: ancestors.last?.name))
                    ancestors.append((level, unique))
                }
                return
            }
            var item = line[...]
            let bullet = item.hasPrefix("- ") || item.hasPrefix("* ") || item.hasPrefix("+ ")
            if bullet { item = item.dropFirst(2).drop(while: \.isWhitespace) }
            guard !item.hasPrefix("!["), !item.isEmpty else { return }
            let candidate = Self.linkParts(item)
            guard let candidate, !candidate.url.contains(where: \.isWhitespace),
                  !candidate.url.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let url = URL(string: candidate.url), let origin = WebOrigin(url), url.user == nil, url.password == nil else {
                if bullet || item.hasPrefix("[") || item.contains("://") { skipped += 1 }
                return
            }
            guard count < 10_000 else { throw ImportFailure.tooLarge }
            if spaces.isEmpty { try beginSpace("Imported Links") }
            let path = url.lastPathComponent
            let fallback = path.isEmpty || path == "/" ? origin.host : origin.host + " · " + path
            let title = Self.clean(candidate.title.isEmpty ? fallback : candidate.title, limit: 512)
            spaces[spaces.count - 1].links.append(Link(title: title.isEmpty ? origin.host : title, url: url.absoluteString,
                                                      folder: ancestors.last?.name, bare: candidate.bare))
            count += 1
        }

        private mutating func beginSpace(_ name: String) throws {
            guard spaces.count < 512 else { throw ImportFailure.tooLarge }
            spaces.append(Collection(name: name))
            ancestors.removeAll()
            names = Names(limit: 80)
        }

        private static func clean<S: StringProtocol>(_ input: S, limit: Int) -> String {
            let text = input.split { $0.isWhitespace || $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
            return String(text.joined(separator: " ").prefix(limit)).precomposedStringWithCanonicalMapping
        }

        private static func linkParts(_ line: Substring) -> (title: String, url: String, bare: Bool)? {
            var label = "", address = line
            let titled = line.first == "["
            if titled {
                guard line.last == ")" else { return nil }
                var rest = line.dropFirst()
                while let character = rest.first, !rest.hasPrefix("](") {
                    rest = rest.dropFirst()
                    if character == "\\", let literal = rest.first {
                        label.append(literal); rest = rest.dropFirst()
                    } else { label.append(character) }
                }
                guard rest.hasPrefix("](") else { return nil }
                address = rest.dropFirst(2).dropLast()
            }
            let bracketed = address.first == "<" && address.last == ">"
            if bracketed { address = address.dropFirst().dropLast() }
            return (label, String(address), !titled && !bracketed)
        }
    }
}
