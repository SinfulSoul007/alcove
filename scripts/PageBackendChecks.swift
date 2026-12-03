import Foundation
import BrowserCore

@MainActor private final class RecordingPage: PageNavigationBackend {
    var context: PageContext?
    var state = PageNavigationState(canGoBack: true, canGoForward: true, isLoading: false)
    var onRead: ((Int) -> Void)?
    var reads = 0
    var calls: [(PageNavigationOperation, PageContext)] = []
    var accepts = true
    init(_ context: PageContext) { self.context = context }
    var navigationSnapshot: PageNavigationSnapshot? {
        reads += 1; onRead?(reads)
        return context.map { PageNavigationSnapshot(context: $0, state: state) }
    }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        calls.append((operation, expectedContext)); return accepts
    }
}

@main struct PageBackendChecks {
    @MainActor static func main() {
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1; if !value { failures += 1 }
            print(value ? "PASS: \(name)" : "FAIL: \(name)")
        }
        let first = NSObject(), second = NSObject()
        let owner = UUID(), profile = UUID()
        func context(ownerID: UUID? = nil, profileID: UUID? = nil, pageID: ObjectIdentifier? = nil, isPrivate: Bool = false) -> PageContext {
            PageContext(ownerID: ownerID ?? owner, profileID: profileID ?? profile, pageID: pageID ?? ObjectIdentifier(first), isPrivate: isPrivate)
        }
        let original = context()
        let back = RecordingPage(original)
        check(PageNavigation.perform(.back, on: back) && back.calls.count == 1 && back.calls.first?.0 == .back && back.calls.first?.1 == original,
              "Back dispatch carries the exact page owner and profile context")
        for (name, changed) in [("owner",context(ownerID: UUID())),("profile",context(profileID: UUID())),
                                ("page",context(pageID: ObjectIdentifier(second))),("private scope",context(isPrivate: true))] {
            let page = RecordingPage(original)
            page.onRead = { [weak page] read in if read == 2 { page?.context = changed } }
            check(!PageNavigation.perform(.reload, on: page) && page.calls.isEmpty,
                  "A changed \(name) cancels a command before backend invocation")
        }
        let closed = RecordingPage(original)
        closed.onRead = { [weak closed] read in if read == 2 { closed?.context = nil } }
        check(!PageNavigation.perform(.reload, on: closed) && closed.calls.isEmpty, "Closing between resolution and dispatch cancels navigation")
        let loading = RecordingPage(original)
        loading.onRead = { [weak loading] read in if read == 2 { loading?.state.isLoading = true } }
        check(PageNavigation.perform(.reloadOrStop, on: loading) && loading.calls.first?.0 == .stop,
              "Reload or Stop uses loading state at dispatch rather than menu render time")
        let finished = RecordingPage(original); finished.state.isLoading = true
        finished.onRead = { [weak finished] read in if read == 2 { finished?.state.isLoading = false } }
        check(PageNavigation.perform(.reloadOrStop, on: finished) && finished.calls.first?.0 == .reload,
              "A completed load makes Reload or Stop reload the current page")
        let noBack = RecordingPage(original)
        noBack.onRead = { [weak noBack] read in if read == 2 { noBack?.state.canGoBack = false } }
        check(!PageNavigation.perform(.back, on: noBack) && noBack.calls.isEmpty, "History becoming unavailable cancels Back")
        let noForward = RecordingPage(original); noForward.state.canGoForward = false
        check(!PageNavigation.perform(.forward, on: noForward) && noForward.calls.isEmpty, "Forward requires current forward history")
        let rejected = RecordingPage(original); rejected.accepts = false
        check(!PageNavigation.perform(.reload, on: rejected), "A backend rejection is not reported as accepted navigation")
        let unavailable = RecordingPage(original); unavailable.context = nil
        check(!PageNavigation.perform(.stop, on: unavailable) && unavailable.calls.isEmpty, "An unavailable page receives no command")
        let explicit = RecordingPage(original); explicit.state.isLoading = true
        check(PageNavigation.perform(.reload, on: explicit) && explicit.calls.first?.0 == .reload, "Explicit Reload retains its behavior during a load")
        let uncached = RecordingPage(original)
        check(PageNavigation.perform(.reloadIgnoringCache, on: uncached) && uncached.calls.first?.0 == .reloadIgnoringCache,
              "Reload ignoring cache remains distinct for either engine")
        print("\(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
