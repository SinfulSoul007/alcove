import Foundation

/// The SDK evaluates in the webpage's main world. Treat every reply as hostile,
/// and accept only the existing Extract.js serializer's small inert grammar.
struct ReaderArticle {
    let html: String, title: String, byline: String, site: String, direction: String
    static func decode(_ json: String?) -> Result<Self, ReaderFailure> {
        guard let json, json.utf8.count <= 4_000_000, let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.failed) }
        guard let html = value["html"] as? String, !html.isEmpty else {
            switch value["error"] as? String {
            case "unsupported": return .failure(.unsupported)
            case "tooLarge": return .failure(.tooLarge)
            case "unavailable": return .failure(.unavailable)
            default: return .failure(.failed)
            }
        }
        guard html.utf8.count <= 2_000_000, canonicalHTML(html) else { return .failure(.tooLarge) }
        return .success(Self(html: html, title: String((value["title"] as? String ?? "Article").prefix(1000)),
            byline: String((value["byline"] as? String ?? "").prefix(500)),
            site: String((value["site"] as? String ?? "").prefix(300)), direction: value["direction"] as? String == "rtl" ? "rtl" : "ltr"))
    }
    private static let tags: Set<String> = ["p","h1","h2","h3","h4","h5","h6","ul","ol","li","blockquote","pre","code","strong","b","em","i","u","s","del","small","sub","sup","br","hr","figure","figcaption","table","thead","tbody","tfoot","tr","th","td","caption","dl","dt","dd","div","span","a"]
    private static let entities: [([UInt8], UInt8)] = [
        (Array("&amp;".utf8), 38), (Array("&lt;".utf8), 60), (Array("&gt;".utf8), 62),
        (Array("&quot;".utf8), 34), (Array("&#39;".utf8), 39)
    ]
    private static let linkPrefix = Array("a href=\"".utf8)

    /// HTML syntax uses ASCII bytes. Swift Characters may combine an ASCII
    /// delimiter with a following mark, so never use graphemes for this grammar.
    private static func text(_ source: ArraySlice<UInt8>) -> String? {
        var result: [UInt8] = []
        result.reserveCapacity(source.count)
        var cursor = source.startIndex
        while cursor < source.endIndex {
            switch source[cursor] {
            case 38:
                guard let entity = entities.first(where: { source[cursor...].starts(with: $0.0) }) else { return nil }
                result.append(entity.1); cursor += entity.0.count
            case 60, 62, 34, 39: return nil
            default: result.append(source[cursor]); cursor += 1
            }
        }
        return String(decoding: result, as: UTF8.self)
    }
    private static func canonicalHTML(_ html: String) -> Bool {
        let bytes = Array(html.utf8)
        var stack: [String] = [], count = 0, tokens = 0, cursor = 0, textStart = 0
        while cursor < bytes.count {
            guard bytes[cursor] == 60 else { cursor += 1; continue }
            guard text(bytes[textStart..<cursor]) != nil else { return false }
            let start = cursor + 1
            cursor = start
            while cursor < bytes.count && bytes[cursor] != 62 { cursor += 1 }
            guard cursor < bytes.count else { return false }
            tokens += 1; guard tokens <= 100_000 else { return false }
            let token = bytes[start..<cursor]
            if token.first == 47 {
                guard stack.popLast() == String(decoding: token.dropFirst(), as: UTF8.self) else { return false }
            } else {
                count += 1; guard count <= 50_000, stack.count < 128 else { return false }
                let tag: String
                if token.starts(with: linkPrefix), token.last == 34 {
                    let encoded = token.dropFirst(linkPrefix.count).dropLast()
                    guard let href = text(encoded), !href.unicodeScalars.contains(where: { $0.value < 32 }),
                          let parts = URLComponents(string: href), ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
                          let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return false }
                    tag = "a"
                } else {
                    let name = String(decoding: token, as: UTF8.self)
                    guard name != "a", tags.contains(name) else { return false }; tag = name
                }
                if tag != "br" && tag != "hr" { stack.append(tag) }
            }
            cursor += 1; textStart = cursor
        }
        return stack.isEmpty && text(bytes[textStart...]) != nil
    }
}
