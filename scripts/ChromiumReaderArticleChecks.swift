import Foundation
import Darwin

@main struct ChromiumReaderArticleChecks {
    static func main() throws {
        var failures = 0, count = 0
        func check(_ result: Bool, _ label: String) { count += 1; if !result { failures += 1 }; print("\(result ? "PASS" : "FAIL"): \(label)") }
        func decode(_ html: String) -> ReaderArticle? {
            let data = try! JSONSerialization.data(withJSONObject: ["html": html, "title": "An article", "byline": "Writer", "site": "Example", "direction": "rtl"])
            return try? ReaderArticle.decode(String(decoding: data, as: UTF8.self)).get()
        }
        let article = decode("<p>Hello &amp; welcome<br><a href=\"https://example.com/path?q=1&amp;x=2\">Read more</a></p>")
        check(article?.html == "<p>Hello &amp; welcome<br><a href=\"https://example.com/path?q=1&amp;x=2\">Read more</a></p>", "A bounded article keeps only safe serialized markup and links")
        check(article?.title == "An article" && article?.direction == "rtl", "Article metadata crosses the native boundary")
        for html in ["<script>alert(1)</script>", "<p onclick=\"alert(1)\">text</p>", "<img src=\"https://example.com/pixel\">", "<a href=\"javascript:alert(1)\">link</a>", "<a href=\"https://user:pass@example.com/\">link</a>", "<!DOCTYPE x [<!ENTITY a SYSTEM 'file:///tmp/no'>]><p>&a;</p>", "<p><iframe>frame</iframe></p>", "<p>unclosed", "<svg:p>wrong namespace</svg:p>"] {
            check(decode(html) == nil, "Untrusted markup is rejected before Reader loads HTML")
        }
        check(decode(String(repeating: "a", count: 2_000_001)) == nil, "Oversized output is rejected before parsing")
        check((try? ReaderArticle.decode("null").get()) == nil && (try? ReaderArticle.decode(nil).get()) == nil, "Missing engine replies fail without preparing a document")
        check((try? ReaderArticle.decode("{\"error\":\"unsupported\"}").get()) == nil, "Extractor failure cannot become an article")
        let injected = "<a href=\"https://example.com/\"\u{301} style=\"\u{301}position:fixed;inset:0\">Article</a>"
        check(decode(injected) == nil, "A combining mark cannot hide an attribute-closing quote from native validation")
        for delimiter in ["\"", "'", "&", "<", ">"] {
            check(decode("<p>before " + delimiter + "\u{301} after</p>") == nil,
                  "Raw ASCII markup delimiters remain forbidden when followed by a combining mark")
        }
        let unicode = "<p>Cafe\u{301} &quot;\u{301} &#39;\u{301} &amp;\u{301} &lt;\u{301} &gt;\u{301} 😀 中文</p>"
        check(decode(unicode)?.html == unicode, "Canonical escaped delimiters preserve combining marks and ordinary Unicode text")
        print("CHROMIUM_READER_ARTICLE_CHECKS", count, "FAILURES", failures)
        exit(failures == 0 ? 0 : 1)
    }
}
