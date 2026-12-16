import Foundation
import BrowserCore

// The pinned SDK opens a made-ahead page by explicitly navigating about:blank.
// It can expose one committed, NONINITIAL history entry before returning it.
// These literals come from that SDK contract, rather than policy state flags.
private struct SDKPageSnapshot {
    let title: String
    let visibleURL: String
    let committedInitial: Bool
    let navigationEntries: [[String: Any]]

    @MainActor func metadata(_ policy: ChromiumInitialNavigation) -> ChromiumInitialNavigation.Metadata {
        policy.metadata(title: title, committedInitial: committedInitial, navigationEntries: navigationEntries)
    }
}

@main @MainActor struct ChromiumInitialNavigationChecks {
    private static var failures = 0
    private static var checks = 0
    private static func check(_ result: @autoclosure () -> Bool, _ name: String) {
        checks += 1
        if result() { print("PASS: \(name)") }
        else { failures += 1; print("FAIL: \(name)") }
    }
    static func main() {
        let savedURL = "https://saved.example/article"
        let committedBlank = SDKPageSnapshot(title: "about:blank", visibleURL: "about:blank", committedInitial: false,
            navigationEntries: [["url": "about:blank", "title": "", "current": true, "committed": true]])
        let initialBlank = SDKPageSnapshot(title: "New Tab", visibleURL: "about:blank", committedInitial: true,
            navigationEntries: [])
        let restored = SDKPageSnapshot(title: "Saved article", visibleURL: savedURL, committedInitial: false,
            navigationEntries: [["url": savedURL, "title": "Saved article", "current": true, "committed": true]])

        // Break caught: treating a noninitial placeholder commit as restoration.
        let ahead = ChromiumInitialNavigation(origin: .hostPlaceholder)
        let aheadMetadata = committedBlank.metadata(ahead)
        check(aheadMetadata.committedURL == nil && aheadMetadata.title.isEmpty,
              "committed noninitial made-ahead blank cannot erase saved address or title")
        var aheadLoads: [String] = []
        let aheadAccepted = ahead.load(onlyIfInitial: true, validating: { true }) { aheadLoads.append(savedURL) }
        check(aheadAccepted && aheadLoads == ["https://saved.example/article"],
              "saved destination is dispatched despite the SDK's noninitial blank entry")

        // Break caught: allowing a delayed placeholder commit to consume the load.
        let delayed = ChromiumInitialNavigation(origin: .hostPlaceholder)
        _ = initialBlank.metadata(delayed)
        _ = committedBlank.metadata(delayed)
        var delayedLoads: [String] = []
        let delayedAccepted = delayed.load(onlyIfInitial: true, validating: { true }) { delayedLoads.append(savedURL) }
        let delayedRepeated = delayed.load(onlyIfInitial: true, validating: { true }) { delayedLoads.append(savedURL) }
        check(delayedAccepted && delayedRepeated && delayedLoads == ["https://saved.example/article"],
              "delayed placeholder commit still admits exactly one saved destination")
        let whileLoading = committedBlank.metadata(delayed)
        check(whileLoading.committedURL == nil && whileLoading.title.isEmpty,
              "placeholder metadata remains suppressed after load issuance until destination commits")
        let restoredMetadata = restored.metadata(delayed)
        check(restoredMetadata.committedURL == "https://saved.example/article" && restoredMetadata.title == "Saved article",
              "real committed destination publishes its address and title")
        let laterBlank = committedBlank.metadata(delayed)
        check(laterBlank.committedURL == "about:blank",
              "a later real blank navigation can publish after restoration")

        // Break caught: restoring an adopted page or persisting GetVisibleURL.
        let adopted = ChromiumInitialNavigation(origin: .existingPage)
        let provisional = SDKPageSnapshot(title: "Existing document", visibleURL: "https://provisional.example/new",
            committedInitial: false, navigationEntries: [
                ["url": "https://existing.example/document", "title": "Existing document", "current": false, "committed": true],
                ["url": "https://provisional.example/new", "title": "", "current": true, "committed": false]
            ])
        let adoptedMetadata = provisional.metadata(adopted)
        check(adoptedMetadata.committedURL == "https://existing.example/document" && adoptedMetadata.title == "Existing document",
              "adopted page publishes the real committed entry instead of its provisional visible URL")
        var adoptedLoads: [String] = []
        let adoptedAccepted = adopted.load(onlyIfInitial: true, validating: { true }) { adoptedLoads.append(savedURL) }
        check(adoptedAccepted && adoptedLoads.isEmpty,
              "adopted provisional page keeps its navigation instead of replaying saved destination")

        let restoredBlank = ChromiumInitialNavigation(origin: .existingPage)
        _ = initialBlank.metadata(restoredBlank)
        let afterNativeNavigation = restored.metadata(restoredBlank)
        var replayedBlankNavigation = false
        let blankAccepted = restoredBlank.load(onlyIfInitial: true, validating: { true }) { replayedBlankNavigation = true }
        check(afterNativeNavigation.committedURL == savedURL && blankAccepted && !replayedBlankNavigation,
              "a restored blank publishes a later native navigation without replaying it")

        // Break caught: returning false or reopening restoration after SDK reentry.
        let revoked = ChromiumInitialNavigation(origin: .hostPlaceholder)
        var authority = true
        var revokedLoads: [String] = []
        let issued = revoked.load(onlyIfInitial: false, validating: { authority }) {
            revokedLoads.append("https://requested.example/new")
            authority = false
            _ = revoked.load(onlyIfInitial: true, validating: { authority }) { revokedLoads.append(savedURL) }
        }
        check(issued && !authority && revokedLoads == ["https://requested.example/new"],
              "SDK issuance remains successful when its callback revokes authority")
        authority = true
        let noReplay = revoked.load(onlyIfInitial: true, validating: { authority }) { revokedLoads.append(savedURL) }
        check(noReplay && revokedLoads == ["https://requested.example/new"],
              "returning authority cannot replay a saved URL after irrevocable issuance")

        let reentrant = ChromiumInitialNavigation(origin: .hostPlaceholder)
        var reentrantLoads: [String] = []
        let reentrantAccepted = reentrant.load(onlyIfInitial: true, validating: { true }) {
            reentrantLoads.append(savedURL)
            _ = reentrant.load(onlyIfInitial: true, validating: { true }) { reentrantLoads.append(savedURL) }
        }
        check(reentrantAccepted && reentrantLoads == ["https://saved.example/article"],
              "SDK callback cannot reenter and duplicate an initial request")

        // Break caught: consuming restoration before the caller's final fence.
        let retry = ChromiumInitialNavigation(origin: .hostPlaceholder)
        var retryLoads: [String] = []
        let refused = retry.load(onlyIfInitial: true, validating: { false }) { retryLoads.append(savedURL) }
        check(!refused && retryLoads.isEmpty, "false guarantees no SDK load was issued")
        let retried = retry.load(onlyIfInitial: true, validating: { true }) { retryLoads.append(savedURL) }
        check(retried && retryLoads == ["https://saved.example/article"],
              "refused request leaves restoration available for a valid retry")
        let explicit = retry.load(onlyIfInitial: false, validating: { true }) { retryLoads.append("https://next.example/") }
        check(explicit && retryLoads == ["https://saved.example/article", "https://next.example/"],
              "explicit later navigation remains available after restoration")

        // Break caught: exposing an initial entry as a real committed address.
        let uncommitted = SDKPageSnapshot(title: "New Tab", visibleURL: "https://pending.example/", committedInitial: true,
            navigationEntries: [["url": "about:blank", "title": "", "current": true, "committed": true]])
        check(uncommitted.metadata(ChromiumInitialNavigation(origin: .existingPage)).committedURL == nil,
              "an initial SDK entry is never published as a committed destination")

        print("\(checks - failures)/\(checks) Chromium initial-navigation checks passed")
        if failures != 0 { exit(1) }
    }
}
