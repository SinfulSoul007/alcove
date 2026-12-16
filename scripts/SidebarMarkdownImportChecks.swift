import Foundation
import BrowserCore

@main struct SidebarMarkdownImportChecks {
    static func main() throws {
        var count = 0, failed = 0
        func check(_ value: Bool, _ label: String) {
            count += 1
            if !value { failed += 1 }
            print((value ? "PASS: " : "FAIL: ") + label)
        }
        func parse(_ source: String) throws -> SidebarMarkdownImport {
            try SidebarMarkdownImport(data: Data(source.utf8))
        }
        let source = """
        # Home
        ## Favorites
        - https://shared.example/
        - https://home.example/reading
        ## Café
        - https://example.org/first
        ### Deep
        - [Report](https://example.org/one_(two)?a=1&b=2#p)
        ## cafe
        ### Deep
        - <https://other.example/end>
        # Work
        ## Favorites
        - https://shared.example/
        - https://work.example/
        """
        let imported = try parse("\u{feff}" + source.replacingOccurrences(of: "\n", with: "\r\n"))
        check(imported.spaces.map(\.name) == ["Home", "Work"] && imported.linkCount == 7,
              "Each first-level heading starts a Space, including BOM and Windows line endings")
        check(imported.sharedFavoriteCount == 1, "Only a shared leading row is offered as a profile Favorite")
        check(imported.spaceNames(avoiding: ["Hôme", "home (2)", "WORK"]) == ["Home (3)", "Work (2)"],
              "Existing Spaces are protected from case and accent collisions")
        let repeated = try parse("# Home\n- https://a.example\n# Home\n- https://b.example")
        check(repeated.spaceNames(avoiding: []) == ["Home", "Home (2)"], "Duplicate Space headings stay separate")
        let angle = try parse("# One\n## Favorites\n- <https://one.example>\n# Two\n## Favorites\n- <https://one.example>")
        check(angle.sharedFavoriteCount == 0, "Only bare URLs are eligible for shared Favorites")
        let home = imported.spaces[0]
        check(home.folders.map(\.name) == ["Favorites", "Café", "Deep", "cafe (2)", "Deep (2)"] &&
              home.folders.last?.parent == "cafe (2)" && home.links.last?.folder == "Deep (2)",
              "Nested folders point to their own disambiguated parent")
        check(home.links[3].title == "Report" && home.links[3].url == "https://example.org/one_(two)?a=1&b=2#p",
              "Titled links preserve parentheses, query strings and fragments")
        check(home.links[1].title.contains("home.example") && home.links[1].title.contains("reading"),
              "Bare addresses yield recognizable titles")
        let single = try parse("# Solo\n## Favorites\n- https://example.org/")
        check(single.sharedFavoriteCount == 0, "A single Space cannot establish which links are shared Favorites")
        let labeled = try parse("# One\n## Favorites\n- [Mine](https://one.example)\n# Two\n## Favorites\n- [Yours](https://one.example)")
        check(labeled.sharedFavoriteCount == 0, "Named links never lose per-Space titles to Favorites inference")
        let own = try parse(#"[Escaped \[title\] \& \\](<https://example.com/item_(v2)?a=1&b=2>)"#)
        check(own.spaces[0].name == "Imported Links" && own.spaces[0].links.first?.title == #"Escaped [title] & \"#,
              "Alcove’s Copy All Links as Markdown output works without headings")
        let hostile = try parse("""
        # Filtered
        - javascript:alert(1)
        - [file](file:///tmp/a)
        - https://user:secret@example.com/
        - https://example.com:65536/
        - [local](alcove://settings)
        - https://safe.example/
        ![ignored image](https://images.example/)
        ~~~
        # Inside code
        - https://code.example/
        ~~~
        """)
        check(hostile.linkCount == 1 && hostile.spaces.count == 1 && hostile.skippedLinkCount == 5,
              "Only web links without credentials survive, excluding images and code blocks")
        check((try? parse("# Just text\n- hello\n- [oops](data:text/plain,x)")) == nil, "No empty result is imported")
        check((try? SidebarMarkdownImport(data: Data([0xff, 0xfe]))) == nil, "Malformed UTF-8 is rejected")
        check((try? SidebarMarkdownImport(data: Data(count: 8 * 1024 * 1024 + 1))) == nil, "File size is bounded")
        check((try? parse(String(repeating: "#", count: 34) + " Folder\n- https://one.example")) == nil,
              "Excessive nesting is rejected as a whole")
        check((try? parse(String(repeating: "- https://many.example/\n", count: 10_001))) == nil,
              "Oversized link sets fail without a partial result")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AlcoveMD-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Arc Data Export.md")
        try Data(source.utf8).write(to: file)
        check(try SidebarMarkdownImport.read(from: file).linkCount == 7, "The file reader preserves all links")
        check((try? SidebarMarkdownImport.read(from: directory)) == nil, "A directory is not an import file")
        print("Sidebar Markdown: \(count) checks, \(failed) failures")
        if failed > 0 { exit(1) }
    }
}
