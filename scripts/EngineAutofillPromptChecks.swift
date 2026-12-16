import Foundation
import BrowserCore

@MainActor private final class Surface {
    var valid = true, available = true
    var observers: [UUID: @MainActor () -> Void] = [:]
    func changed() { for f in Array(observers.values) { f() } }
}
@MainActor private final class Fixture {
    var ready = true, alive = true
    var jobs: [@MainActor () -> Void] = []
    var shown: [(Int, @MainActor (EngineAutofillChoice) -> Void)] = []
    var replies: [(Int, EngineAutofillChoice)] = []
    var cancelled: [Int] = []
    var onCancel: (@MainActor () -> Void)?
    lazy var service = EngineAutofillPrompts<Surface>(isReady: { self.ready }, isAlive: { self.alive },
        schedule: { self.jobs.append($0) }, present: { prompt, _, answer in
            self.shown.append((prompt.id, answer))
            return { self.cancelled.append(prompt.id); self.onCancel?(); answer(.accept) }
        })
    func receive(_ payload: [String: Any], surface: Surface, isPrivate: Bool = false) {
        service.receive(payload, locate: {
            EnginePermissionTarget(surface: surface, isPrivate: isPrivate, isCurrent: { surface.valid },
                canPresent: { surface.available }, observe: { callback in
                    let id = UUID(); surface.observers[id] = callback
                    return { surface.observers.removeValue(forKey: id) }
                })
        }, resolve: { choice in self.replies.append((EngineAutofillPrompt.requestID(in: payload)!, choice)) })
    }
    func drain() {
        var count = 0
        while !jobs.isEmpty && count < 1000 { count += 1; jobs.removeFirst()() }
        precondition(jobs.isEmpty, "Unbounded scheduling")
    }
}
private func payload(_ id: Int, kind: String = "saveAddress") -> [String: Any] {
    var result: [String: Any] = ["id": id, "origin": "https://synthetic.example.invalid", "kind": kind,
     "title": "Save address?", "message": "Save this address in this profile?",
     "accept": "Save", "decline": "No thanks", "footer": "", "lines": ["Synthetic Person", "1 Example Way"]]
    if kind == "updateAddress" { result["changes"] = [[String: String]](); result["newLabel"] = ""; result["oldLabel"] = "" }
    return result
}
@main struct EngineAutofillPromptChecks {
    @MainActor static func main() {
        var checked = 0, failed = 0
        func check(_ ok: Bool, _ name: String) {
            checked += 1; if !ok { failed += 1 }
            print("\(ok ? "PASS" : "FAIL"): \(name)")
        }
        for kind in ["saveAddress", "updateAddress", "saveCard"] {
            check(EngineAutofillPrompt(payload(1, kind: kind))?.kind.rawValue == kind,
                  "Decode the pinned engine's \(kind) summary")
        }
        var update = payload(2, kind: "updateAddress")
        update["lines"] = [String]()
        update["changes"] = [["field": "address", "from": "1 Old Example Way", "to": "2 New Example Way"]]
        update["newLabel"] = "New address"; update["oldLabel"] = "Old address"
        check(EngineAutofillPrompt(update)?.changes.first?.oldValue == "1 Old Example Way" &&
              EngineAutofillPrompt(update)?.changes.first?.newValue == "2 New Example Way", "Retain both sides of the update for informed consent")
        for id: Any in [0, -1, Int64(Int32.max) + 1, true, 1.0, "1"] {
            var bad = payload(1); bad["id"] = id
            check(EngineAutofillPrompt.requestID(in: bad) == nil, "Reject non-engine integer identity")
        }
        for origin in ["null", "https://name:secret@example.invalid", "https://example.invalid/path", "https://example.invalid?x=1", "https://example.invalid#x", "file:///tmp/example", "https://example.invalid\n"] {
            var bad = payload(1); bad["origin"] = origin
            check(EngineAutofillPrompt(bad) == nil, "Reject ambiguous or non-web origin")
        }
        var bad = payload(1, kind: "futureKind")
        check(EngineAutofillPrompt(bad) == nil, "Unknown prompt kinds never authorize a partial UI")
        check(EngineAutofillPrompt(payload(51)) != EngineAutofillPrompt(payload(52)),
              "Identical visible summaries with different original engine IDs are distinct requests")
        var changedSummary = payload(51); changedSummary["lines"] = ["2 Replaced Example Way"]
        check(EngineAutofillPrompt(payload(51)) != EngineAutofillPrompt(changedSummary),
              "A changed summary cannot reuse the previously displayed consent")
        bad = payload(1); bad["lines"] = [String(repeating: "a", count: 16385)]
        check(EngineAutofillPrompt(bad) == nil, "Bound displayed engine summary fields")
        bad = update; bad["changes"] = [["field": "address", "to": "New only"]]
        check(EngineAutofillPrompt(bad) == nil, "Malformed updates cannot omit the prior value")
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(1), surface: s)
            check(f.shown.isEmpty && f.replies.isEmpty, "Receive never enters native UI synchronously")
            f.drain(); f.shown[0].1(.accept); f.shown[0].1(.decline)
            check(f.replies.isEmpty, "User replies leave the native completion stack")
            f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .accept && s.observers.isEmpty,
                  "Explicit acceptance resolves only once and releases observations")
            f.receive(payload(1), surface: s); f.drain()
            check(f.shown.count == 1 && f.replies.count == 1, "Completed prompt IDs cannot replay consent")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(2), surface: s); f.drain()
            f.service.receive(["id": 2, "closed": true], locate: { nil }, resolve: { _ in preconditionFailure("Closed prompts cannot reply") })
            f.shown[0].1(.accept); f.drain()
            check(f.replies.isEmpty && f.cancelled == [2], "Engine closure revokes queued acceptance and closes only its own sheet")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(3), surface: s); f.drain()
            s.valid = false; s.changed(); f.shown[0].1(.accept); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss, "Changed document, profile, owner or original prompt cannot save")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(4), surface: s); f.drain()
            f.onCancel = { s.valid = false }; f.shown[0].1(.accept); f.drain()
            check(f.replies.count == 1 && f.replies[0].1 == .dismiss, "Sheet teardown cannot bypass the final original-request fence")
        }
        do {
            let f = Fixture(), a = Surface(), b = Surface()
            f.receive(payload(5), surface: a); f.receive(payload(6), surface: a); f.receive(payload(7), surface: b); f.drain()
            check(f.shown.map(\.0) == [5, 7], "Serialize same-window prompts while another window proceeds")
            f.shown[0].1(.decline); f.drain()
            check(f.shown.map(\.0) == [5, 7, 6] && f.replies.first?.1 == .decline, "Decline is an explicit engine action and releases the queue")
        }
        do {
            let f = Fixture(), s = Surface(); s.available = false
            f.receive(payload(8), surface: s); f.drain()
            check(f.shown.isEmpty, "An unrelated native sheet keeps the prompt queued")
            s.available = true; s.changed(); f.drain()
            check(f.shown.map(\.0) == [8], "Sheet end resumes the original queued request")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(9), surface: s, isPrivate: true); f.drain()
            check(f.shown.isEmpty && f.replies.first?.1 == .dismiss, "Private browsing never offers to write autofill storage")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(10), surface: s); f.drain()
            f.alive = false; f.service.stop(); f.drain()
            check(f.replies.isEmpty && f.cancelled == [10] && s.observers.isEmpty, "Engine shutdown removes UI without entering a stopped engine")
        }
        do {
            let f = Fixture(), s = Surface(); f.receive(payload(11, kind: "futureKind"), surface: s); f.drain()
            check(f.shown.isEmpty && f.replies.first?.1 == .dismiss, "Unknown public schema safely dismisses the exact ID")
        }
        print("\(checked - failed)/\(checked) autofill prompt checks passed")
        if failed != 0 { exit(1) }
    }
}
