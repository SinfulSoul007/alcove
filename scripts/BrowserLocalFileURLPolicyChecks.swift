import Foundation

@main struct BrowserLocalFileURLPolicyChecks {
    static func main() {
        let examples: [(String, Bool)] = [
            ("file:///tmp/chosen.html", true), ("file:///tmp/chosen.pdf", true),
            ("file:///tmp/chosen.txt", true), ("file:///tmp/My%20Document.html", true),
            ("file:///tmp/README", true), ("FILE:///tmp/chosen.txt", true),
            ("https://example.test/chosen.html", false), ("http://example.test/chosen.txt", false),
            ("file://remote.test/chosen.html", false), ("file://localhost/tmp/chosen.html", false),
            ("file://user@remote.test/chosen.html", false), ("file://remote.test:80/chosen.html", false),
            ("file:relative.html", false), ("file:///tmp/folder/", false), ("file:///", false),
            ("file:///tmp/chosen.html?query", false), ("file:///tmp/chosen.html#fragment", false),
            ("file:///tmp/name%00.html", false), ("file:///tmp/name%0A.html", false),
            ("data:text/html,hello", false), ("javascript:alert(1)", false), ("about:blank", false)
        ]
        var failures = 0
        for (text, expected) in examples {
            let permitted = URL(string: text).map(BrowserLocalFileURLPolicy.permits) ?? false
            if permitted != expected { failures += 1 }
            print((permitted == expected ? "PASS: " : "FAIL: ") + text)
        }
        let relative = URL(string: "chosen.html", relativeTo: URL(fileURLWithPath: "/tmp/"))!
        if BrowserLocalFileURLPolicy.permits(relative) { failures += 1; print("FAIL: relative-base URL") }
        else { print("PASS: relative-base URL") }
        print("\(examples.count + 1) selected local URL checks; \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
