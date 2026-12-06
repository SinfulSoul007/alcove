import Foundation
import BrowserCore

@main struct PageFindSessionChecks {
    @MainActor static func main() {
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print((value ? "PASS: " : "FAIL: ") + name)
        }
        let state = PageFindSession(), document = state.documentID
        var values: [(Int, Int, Bool)] = []
        check(!state.begin(expectedDocument: UUID()) { values.append(($0, $1, $2)) }, "A request for an old physical document cannot begin")
        check(state.capture(count: 3, active: 1, final: true) == nil, "No native result gains a completion before an authorized search")
        check(state.begin(expectedDocument: document) { values.append(($0, $1, $2)) }, "An authorized document begins a transient result session")
        state.capture(count: 3, active: 1, final: false)?()
        check(values.count == 1 && values[0].0 == 3 && values[0].1 == 1 && !values[0].2, "Progressive native count and active ordinal are preserved")
        let old = state.capture(count: 8, active: 2, final: true)
        _ = state.begin(expectedDocument: document) { values.append(($0, $1, $2)) }
        old?()
        check(values.count == 1, "A reply captured before a subsequent query or match request is fenced")
        state.capture(count: 3, active: 2, final: true)?()
        check(values.count == 2 && values.last?.1 == 2, "The current native request delivers its active match")
        let dismissed = state.capture(count: 9, active: 5, final: true)
        state.stop(); dismissed?()
        check(values.count == 2 && !state.isSearching, "Dismissal drops pending completions and queued delivery")
        _ = state.begin(expectedDocument: document) { values.append(($0, $1, $2)) }
        let navigated = state.capture(count: 1, active: 1, final: true)
        state.replaceDocument(); navigated?()
        check(values.count == 2 && state.documentID != document && !state.isSearching, "Document replacement fences captured replies and rotates document identity")
        check(!state.begin(expectedDocument: document) { values.append(($0, $1, $2)) }, "The replaced document cannot restart a search")
        _ = state.begin(expectedDocument: state.documentID) { values.append(($0, $1, $2)) }
        check(state.capture(count: -1, active: 0, final: false) == nil && state.capture(count: 2, active: 3, final: true) == nil, "Malformed native counts cannot reach display state")
        let labels = [(0, 0, false, ""), (0, 0, true, "No matches"), (1, 0, false, "1 match"), (3, 0, false, "3 matches"), (3, 2, true, "2 of 3")]
        for (count, active, final, label) in labels {
            check(PageFindSession.label(count: count, active: active, final: final) == label, "Count \(count), active \(active), final \(final) displays \(label.debugDescription)")
        }
        check(PageFindSession.label(count: -1, active: 0, final: true) == nil, "Invalid result formatting cannot manufacture a match count")
        print("\(checks) Find session checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
