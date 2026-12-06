import Foundation

@main struct PagePDFChecks {
    static func main() throws {
        var count = 0, failures = 0
        func check(_ value: Bool, _ label: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL"): \(label)")
        }
        let bytes = Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n".utf8)
        let candidate = PagePDFDocument.decode(["data": bytes.base64EncodedString()], error: nil)
        check((try? candidate.get().data) == bytes, "The bounded PDF envelope preserves the returned bytes")
        for (value, label) in [
            ([String: Any](), "A missing payload is rejected"),
            (["data": 4], "A nonstring payload is rejected"),
            (["data": "%%%%"], "Malformed base64 is rejected"),
            (["data": Data("<html>wrong response</html>".utf8).base64EncodedString()], "HTML cannot masquerade as a PDF"),
            (["data": Data("%PDF-1.7\ntruncated".utf8).base64EncodedString()], "A truncated PDF is rejected"),
            (["data": Data("%PDF-9.9\n%%EOF".utf8).base64EncodedString()], "An invalid PDF version is rejected"),
            (["data": Data("%PDF-1.7x\n%%EOF".utf8).base64EncodedString()], "A forged header is rejected"),
            (["data": Data("%PDF-1.7\n%%EOF\ntrailing executable".utf8).base64EncodedString()], "Nonwhitespace after the PDF terminator is rejected"),
            (["data": bytes.base64EncodedString(), "stream": "arbitrary-stream"], "An unexpected IO stream is rejected")
        ] {
            if case .failure = PagePDFDocument.decode(value, error: nil) { check(true, label) }
            else { check(false, label) }
        }
        if case .failure = PagePDFDocument.decode(["data": bytes.base64EncodedString()], error: "vendor failure") {
            check(true, "An engine error wins over a supplied payload")
        } else { check(false, "An engine error wins over a supplied payload") }
        let tooLarge = String(repeating: "A", count: 44_739_248)
        if case .failure(.tooLarge) = PagePDFDocument.decode(["data": tooLarge], error: nil) {
            check(true, "Oversize encoded input is rejected before decoding")
        } else { check(false, "Oversize encoded input is rejected before decoding") }
        guard let document = try? candidate.get() else {
            print("\(count - failures)/\(count) PDF model checks passed; preparation unavailable")
            exit(1)
        }
        var copy = document.data; copy[0] = 0
        check(document.data.first == 37, "Mutating a retrieved Data value cannot alter captured PDF bytes")
        let destination = URL(fileURLWithPath: "/tmp/explicit-user-choice.pdf")
        var first = PagePDFExportState()
        check(first.receive(document) && first.beginChoice(), "A prepared document can enter the destination choice once")
        check(!first.receive(document) && !first.beginChoice(), "Duplicate preparation and presentation callbacks cannot replace a choice")
        let accepted = first.accept(destination: destination, authorized: true)
        first.cancel()
        check(accepted == bytes && first.phase == .accepted && first.accept(destination: destination, authorized: true) == nil,
              "Acceptance returns one immutable snapshot and survives later source revocation")
        var revoked = PagePDFExportState()
        _ = revoked.receive(document); _ = revoked.beginChoice(); revoked.cancel()
        check(revoked.accept(destination: destination, authorized: true) == nil && !revoked.receive(document),
              "Revocation discards bytes and suppresses delayed capture and Save callbacks")
        var stale = PagePDFExportState()
        _ = stale.receive(document); _ = stale.beginChoice()
        check(stale.accept(destination: destination, authorized: false) == nil && stale.phase == .cancelled,
              "A stale original document cannot authorize a file write")
        var remote = PagePDFExportState()
        _ = remote.receive(document); _ = remote.beginChoice()
        check(remote.accept(destination: URL(string: "https://example.com/export.pdf")!, authorized: true) == nil,
              "A destination outside the explicit local file choice cannot be accepted")
        var cancelledBeforeReady = PagePDFExportState()
        cancelledBeforeReady.cancel()
        check(!cancelledBeforeReady.receive(document) && !cancelledBeforeReady.beginChoice(),
              "Cancellation during preparation prevents a future Save panel")
        print("\(count - failures)/\(count) PDF model checks passed")
        if failures != 0 { exit(1) }
    }
}
