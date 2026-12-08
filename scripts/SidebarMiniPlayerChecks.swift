import AppKit
import WebKit
import BrowserCore
import CryptoKit

/// Native API boundary spy; actual decoded playback is a separate required
/// WebKit-media test. These cases exercise real store/controller lifetimes.
@MainActor private class MiniPlayerWebView: WKWebView {
    var state: WKMediaPlaybackState = .playing
    var suspensions: [Bool] = []
    var pauses = 0
    var mediaStateQueries = 0
    var delaySuspension = false
    var audibleOverride: Bool?
    // Independent cached evidence; the public enum can describe an idle
    // element as playing or mixed HTML/Web Audio as paused.
    @objc(_isPlayingAudio) func testCachedAudioState() -> Bool { audibleOverride ?? (state == .playing) }
    var reply: (@MainActor @Sendable () -> Void)?
    var fixtureURL = URL(string: "about:blank")!
    override var url: URL? { fixtureURL }
    override func requestMediaPlaybackState(completionHandler: @escaping @MainActor (WKMediaPlaybackState) -> Void) { mediaStateQueries += 1; completionHandler(state) }
    override func setAllMediaPlaybackSuspended(_ suspended: Bool, completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        suspensions.append(suspended)
        state = suspended ? .suspended : (pauses == 0 ? .playing : .paused)
        if delaySuspension && suspended { reply = completionHandler } else { completionHandler?() }
    }
    override func pauseAllMediaPlayback(completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        pauses += 1; state = .paused; completionHandler?()
    }
}

@MainActor private final class UnavailableMiniPlayerWebView: MiniPlayerWebView {
    nonisolated override func responds(to selector: Selector!) -> Bool {
        if selector == NSSelectorFromString("_isPlayingAudio") { return false }
        return super.responds(to: selector)
    }
}

@MainActor private final class AudioStopsBeforeReplyWebView: MiniPlayerWebView {
    override func requestMediaPlaybackState(completionHandler: @escaping @MainActor (WKMediaPlaybackState) -> Void) {
        audibleOverride = false
        super.requestMediaPlaybackState(completionHandler: completionHandler)
    }
}

@main struct SidebarMiniPlayerChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited); setbuf(stdout, nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; print("\(value ? "PASS" : "FAIL"): \(name)"); if !value { failures += 1 } }
        let owned = try OwnedWebsiteStores()
        guard await owned.cleanup() else { exit(1) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Alcove.MiniPlayer." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func fixture(sourceWeb: MiniPlayerWebView? = nil) -> (BrowserStore, UUID, MiniPlayerWebView, UUID, MiniPlayerWebView) {
            let store = BrowserStore(isPrivate: true, dataRoot: root, keyProvider: { _ in fatalError("Private player requested a key") })
            let first = store.newTab(), second = store.newTab()
            let firstWeb = sourceWeb ?? MiniPlayerWebView(), secondWeb = MiniPlayerWebView()
            store.registerView(firstWeb, for: first, profile: BrowserProfile.defaultID)
            store.registerView(secondWeb, for: second, profile: BrowserProfile.defaultID)
            secondWeb.state = .none
            return (store, first, firstWeb, second, secondWeb)
        }
        do {
            let (store, first, web, second, other) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh()
            check(player.entry?.id == first, "A background playing page appears in the window-local Mini Player")
            check(player.entry?.profileID == store.activeProfileID && !player.paused && !player.busy, "Discovery records the active profile and starts in playing state")
            player.toggle()
            check(web.suspensions == [true] && other.suspensions.isEmpty && player.paused && !player.busy, "Pause suspends only the captured native page and retains a Play action")
            await player.refresh()
            check(player.entry?.id == first && player.paused, "Refreshing the inventory retains the user-paused page")
            player.toggle()
            check(web.suspensions == [true, false] && web.pauses == 0 && !player.paused && web.state == .playing, "Play releases that page's suspension without pausing or replacing its document")
            store.select(first); await player.refresh()
            check(player.entry == nil && store.views[first] === web, "Selecting the media page removes its background card without replacing the live page")
            store.select(second); other.state = .playing
            await player.refresh(); player.toggle(); player.close()
            check(player.entry == nil && !player.busy && web.pauses == 1 && web.suspensions.suffix(2) == [true, false], "Closing a paused player preserves pause intent and releases the native suspension")
            await player.refresh()
            check(player.entry == nil && other.suspensions.isEmpty && other.pauses == 0, "The current page and unrelated player are never adopted or paused by Close")
            check(!FileManager.default.fileExists(atPath: root.path), "Private media discovery and actions create no normal metadata directory")
        }
        do {
            let (store, first, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            let document = store.documentIdentity(for: web)
            await player.refresh(); player.toggle(); player.show()
            check(store.focusedID == first && store.views[first] === web && store.documentIdentity(for: web) === document,
                  "Show Tab selects the original media document and preserves its form/runtime identity")
            check(player.entry == nil && web.pauses == 1 && web.suspensions == [true, false], "Show Tab returns a user-paused page with ordinary page controls unblocked")
        }
        do {
            let (store, _, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            store.invalidateDocumentIdentity(for: web)
            let calls = web.suspensions, pauses = web.pauses
            player.toggle(); player.show()
            check(player.entry == nil && calls == [true, false] && pauses == 1, "Navigation releases a paused session before replacing its document identity")
            check(web.suspensions == calls && web.pauses == pauses, "Retained player actions cannot control the replacement document")
        }
        do {
            let (store, first, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle(); store.discardView(first)
            check(player.entry == nil && web.suspensions == [true, false], "Disposing a tab revokes its Mini Player and releases its suspension")
        }
        do {
            let (store, first, web, _, _) = fixture(); defer { store.shutdown() }
            let destination = BrowserStore(isPrivate: true); defer { destination.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            let moved = store.takeRegisteredView(first, transferringTo: destination)
            check(moved?.web === web && player.entry == nil && web.suspensions == [true, false], "Registered-view transfer releases the old window's media hold before ownership moves")
            let calls = web.suspensions; player.toggle()
            check(web.suspensions == calls && web.pauses == 1, "The former window cannot resume or pause a transferred page")
        }
        do {
            let (store, _, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); web.delaySuspension = true; player.toggle()
            check(player.busy && !player.paused, "An unfinished native suspension cannot be displayed as a completed Pause")
            store.invalidateDocumentIdentity(for: web)
            web.reply?(); web.reply = nil
            check(player.entry == nil && !player.busy && !player.paused && web.suspensions == [true, false], "A late native completion cannot resurrect a retired document or issue another suspension")
        }
        do {
            let (store, _, web, _, _) = fixture()
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle(); store.shutdown()
            check(player.entry == nil && !player.busy && web.suspensions == [true, false], "Shutdown releases window-local playback holds and clears transient UI")
        }
        do {
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(dataRoot: root.appendingPathComponent("normal"), keyProvider: { _ in key })
            let profile = store.activeProfileID, first = store.newTab(); _ = store.newTab()
            let web = MiniPlayerWebView(); store.registerView(web, for: first, profile: profile)
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            let other = try store.createProfile(name: "Other player profile"); try owned.register(other)
            await player.refresh()
            check(store.activeProfileID == other && player.entry == nil && web.suspensions == [true, false] && web.pauses == 1,
                  "Changing the active profile hides its former title and preserves pause while releasing the old hold")
            let privateStore = BrowserStore(isPrivate: true)
            await privateStore.sidebarMiniPlayer.refresh()
            check(privateStore.sidebarMiniPlayer.entry == nil && privateStore.sidebarMiniPlayer !== player,
                  "Normal and independent private windows never share player state")
            privateStore.shutdown(); store.shutdown()
        }
        do {
            let (store, _, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            store.clearingProfileID = store.activeProfileID
            player.invalidate()
            check(player.entry == nil && web.pauses == 1 && web.state == .paused && web.suspensions == [true, false],
                  "A paused page stays paused when profile clearing makes ordinary playback controls unavailable")
            store.clearingProfileID = nil
        }
        do {
            let key = SymmetricKey(size: .bits256)
            let store = BrowserStore(dataRoot: root.appendingPathComponent("stale-close"), keyProvider: { _ in key })
            let profile = store.activeProfileID, first = store.newTab(); _ = store.newTab()
            let web = MiniPlayerWebView(); store.registerView(web, for: first, profile: profile)
            let player = store.sidebarMiniPlayer
            await player.refresh()
            let other = try store.createProfile(name: "Stale Close destination"); try owned.register(other)
            player.close()
            check(player.entry == nil && web.pauses == 0 && web.suspensions.isEmpty && web.state == .playing,
                  "A stale Close action without its own playback hold cannot pause the former profile's page")
            store.shutdown()
        }
        do {
            let (store, _, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            let original = store.documentIdentity(for: web)
            web.fixtureURL = URL(string: "about:blank#progress")!
            player.invalidate(for: web)
            check(player.entry == nil && web.pauses == 1 && web.state == .paused && web.suspensions == [true, false]
                  && store.documentIdentity(for: web) === original,
                  "A same-document address change releases the browser hold without restarting user-paused audio")
        }
        do {
            let (store, _, web, _, _) = fixture(); defer { store.shutdown() }
            web.state = .playing; web.audibleOverride = false
            await store.sidebarMiniPlayer.refresh()
            check(store.sidebarMiniPlayer.entry == nil,
                  "A native-playing enum without actual cached audio cannot publish an idle media card")
        }
        do {
            let (store, first, web, _, _) = fixture(); defer { store.shutdown() }
            web.state = .paused; web.audibleOverride = true
            await store.sidebarMiniPlayer.refresh()
            check(store.sidebarMiniPlayer.entry?.id == first,
                  "Actual cached audio discovers mixed running Web Audio even when the public enum says paused")
        }
        do {
            let unsupported = UnavailableMiniPlayerWebView()
            let (store, _, _, _, _) = fixture(sourceWeb: unsupported); defer { store.shutdown() }
            await store.sidebarMiniPlayer.refresh()
            check(store.sidebarMiniPlayer.entry == nil,
                  "An unavailable audio capability cannot be replaced with the ambiguous native-playing enum")
            check(unsupported.mediaStateQueries == 0,
                  "Unavailable cached audio discovery completes without native media-state requests")
        }
        do {
            let (store, first, web, _, _) = fixture(); defer { store.shutdown() }
            let player = store.sidebarMiniPlayer
            await player.refresh(); player.toggle()
            web.audibleOverride = false; player.toggle()
            await player.refresh()
            check(player.entry?.id == first && !player.paused && !player.busy && web.suspensions == [true, false],
                  "An owned Play retains its card while the asynchronous cached audio flag catches up")
            try await Task.sleep(for: .milliseconds(2100))
            await player.refresh()
            check(player.entry == nil && !player.busy,
                  "A missing audio flag after the bounded resume interval cannot retain a silent card indefinitely")
        }
        do {
            let (store, _, web, _, other) = fixture(); defer { store.shutdown() }
            web.audibleOverride = false; other.audibleOverride = false
            let entries = await store.playingSidebarTabs(audibleOnly: true)
            check(entries.isEmpty && web.mediaStateQueries == 0 && other.mediaStateQueries == 0,
                  "Silent audio-only discovery completes without native media-state requests")
        }
        do {
            let (store, first, web, _, other) = fixture(); defer { store.shutdown() }
            web.state = .paused; web.audibleOverride = true; other.audibleOverride = false
            let entries = await store.playingSidebarTabs(audibleOnly: true)
            check(entries.map(\.id) == [first] && web.mediaStateQueries == 1 && other.mediaStateQueries == 0,
                  "Mixed Web Audio queries only its actual candidate and preserves its original identity")
        }
        do {
            let (store, first, web, _, other) = fixture(); defer { store.shutdown() }
            web.audibleOverride = false; other.audibleOverride = false
            let entries = await store.playingSidebarTabs()
            check(entries.map(\.id) == [first] && web.mediaStateQueries == 1 && other.mediaStateQueries == 1,
                  "Generic media discovery still queries silent native-playing media")
        }
        do {
            let source = AudioStopsBeforeReplyWebView(); source.audibleOverride = true
            let (store, _, web, _, _) = fixture(sourceWeb: source); defer { store.shutdown() }
            let entries = await store.playingSidebarTabs(audibleOnly: true)
            check(entries.isEmpty && web.mediaStateQueries == 1,
                  "Audio evidence lost before the native reply cannot publish a stale player")
        }
        guard await owned.cleanup() else { exit(1) }
        print("Sidebar Mini Player checks: \(checks) checked, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
