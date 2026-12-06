import Foundation

@main struct BrowserPageCapturePayloadChecks {
    static func main() throws {
        var failures = 0, count = 0
        func check(_ condition: Bool, _ label: String) { count += 1; if !condition { failures += 1 }; print("\(condition ? "PASS" : "FAIL"): \(label)") }
        let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPQyAv4DwADjgHmDCzF+wAAAABJRU5ErkJggg=="
        let png = Data(base64Encoded: encoded)!
        let decoded = try? BrowserPageCapturePayload.decode(["data": encoded]).get()
        check(decoded == png, "A native CDP PNG reaches the image validator without altering bytes")
        for (label, result) in [("absent payload", nil), ("missing data", [:]), ("wrong data type", ["data": 42]),
                                ("empty base64", ["data": ""]), ("invalid base64", ["data": "!!"]),
                                ("MIME prefix", ["data": "data:image/png;base64," + encoded]),
                                ("base64 whitespace", ["data": encoded + "\n"]),
                                ("non PNG bytes", ["data": Data("pretend JPEG".utf8).base64EncodedString()])] as [(String, [AnyHashable: Any]?)] {
            if case .failure = BrowserPageCapturePayload.decode(result) { check(true, "Rejects \(label)") }
            else { check(false, "Rejects \(label)") }
        }
        func header(width: UInt32, height: UInt32) -> String {
            var data = png
            for (offset, number) in [(16, width), (20, height)] {
                data.replaceSubrange(offset..<(offset + 4), with: [UInt8(number >> 24), UInt8((number >> 16) & 255), UInt8((number >> 8) & 255), UInt8(number & 255)])
            }
            return data.base64EncodedString()
        }
        for (label, width, height) in [("zero dimension", 0, 1), ("overlong dimension", 16385, 1), ("pixel budget", 10000, 4001), ("overflow-sized header", UInt32.max, UInt32.max)] as [(String, UInt32, UInt32)] {
            if case .failure = BrowserPageCapturePayload.decode(["data": header(width: width, height: height)]) { check(true, "Rejects \(label) before raster decode") }
            else { check(false, "Rejects \(label) before raster decode") }
        }
        let huge = String(repeating: "A", count: 44_739_248)
        if case .failure = BrowserPageCapturePayload.decode(["data": huge]) { check(true, "Rejects encoded data over the asset byte budget") }
        else { check(false, "Rejects encoded data over the asset byte budget") }
        for (address, permitted) in [
            ("https://example.com/article", true), ("http://example.com/article", true),
            ("file:///tmp/selected-document.pdf#page=2", true), ("file://localhost/tmp/selected-page.html", true),
            ("file://remote.example.com/shared.pdf", false), ("file:relative.txt", false),
            ("file://name:password@localhost/tmp/selected.html", false),
            ("about:blank", false), ("chrome://settings", false), ("javascript:alert(1)", false)] {
            check(BrowserPageCaptureURLPolicy.permitsCommitted(URL(string: address)!) == permitted,
                  "Committed capture URL policy: \(address)")
        }
        print("\(count - failures)/\(count) native capture payload checks passed")
        if failures > 0 { exit(1) }
    }
}
