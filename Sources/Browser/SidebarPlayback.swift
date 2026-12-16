import Foundation
import WebKit

struct SidebarPlaybackTab: Identifiable, Equatable {
    let id: UUID
    let profileID: UUID
    let title: String
    let owningTabID: UUID
    fileprivate let view: ObjectIdentifier
    fileprivate let document: UUID
    fileprivate let presentation: UUID
    fileprivate let url: URL?
}

extension BrowserStore {
    func playingSidebarTabs(audibleOnly: Bool = false) async -> [SidebarPlaybackTab] {
        let profile = activeProfileID
        guard canShowSidebarPlayback(for: profile) else { return [] }
        let captureTabs = easelLivePages.values.sorted { $0.id.uuidString < $1.id.uuidString }.map(\.tab)
        let requests = (profileTabs + captureTabs).compactMap { tab -> (SidebarPlaybackTab, WKWebView)? in
            let id = tab.id
            let capture = liveCapturePage(id)
            if let capture, capture.isRetiring || !ownsLiveCapture(capture) { return nil }
            let owningTabID = capture?.key.tabID ?? id
            guard let web = views[id], viewProfileIDs[id] == profile, quickProfileID(id) == nil,
                  (windowGroup?.presentation(tabID: owningTabID, in: self) ?? .owned) == .owned else { return nil }
            // Audio-only callers can skip silent pages before a native query.
            // The callback still rechecks evidence after an active-page reply.
            if audibleOnly, SidebarAudioState.playing(in: web) != true { return nil }
            let title = tab.title.isEmpty ? (web.url?.host ?? tab.sidebarTitle) : tab.title
            let entry = SidebarPlaybackTab(
                id: id, profileID: profile, title: title, owningTabID: owningTabID, view: ObjectIdentifier(web),
                document: documentIdentity(for: web) as UUID,
                presentation: presentationIdentity(for: web) as UUID, url: web.url
            )
            return (entry, web)
        }
        guard !requests.isEmpty else { return [] }
        let entries = requests.map { $0.0 }
        return await withCheckedContinuation { continuation in
            var pending = Set(entries.map(\.id))
            var playing = Set<UUID>()
            var finished = false
            let finish = { [weak self] in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: entries.filter {
                    playing.contains($0.id) && self?.sidebarPlaybackView($0) != nil
                })
            }
            for (entry, web) in requests {
                web.requestMediaPlaybackState { [weak web] state in
                    guard !finished, pending.remove(entry.id) != nil else { return }
                    let active = audibleOnly ? web.flatMap { SidebarAudioState.playing(in: $0) } == true : state == .playing
                    if active { playing.insert(entry.id) }
                    if pending.isEmpty { finish() }
                }
            }
            if !finished {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    finish()
                }
            }
        }
    }

    func showPlaybackTab(_ entry: SidebarPlaybackTab) -> Bool {
        guard sidebarPlaybackView(entry) != nil else { return false }
        selectAny(entry.owningTabID)
        return true
    }

    func pausePlaybackTab(_ entry: SidebarPlaybackTab) -> Bool {
        guard let web = sidebarPlaybackView(entry) else { return false }
        web.pauseAllMediaPlayback(completionHandler: nil)
        return true
    }

    private func canShowSidebarPlayback(for profile: UUID) -> Bool {
        !isShuttingDown && !awaitingInitialMetadata
            && activeProfileID == profile && !profileUnavailable(profile)
    }

    func sidebarPlaybackView(_ entry: SidebarPlaybackTab) -> WKWebView? {
        let id = entry.id
        if let capture = liveCapturePage(id) {
            guard !capture.isRetiring, ownsLiveCapture(capture), capture.key.tabID == entry.owningTabID else { return nil }
        } else if entry.owningTabID != id { return nil }
        guard canShowSidebarPlayback(for: entry.profileID), quickProfileID(id) == nil,
              profileID(for: id) == entry.profileID,
              (windowGroup?.presentation(tabID: entry.owningTabID, in: self) ?? .owned) == .owned else { return nil }
        return registeredSidebarPlaybackView(entry)
    }

    /// Cleanup may run after a profile is blocked or its tab is removed. It can
    /// preserve an existing pause only on the exact registered hold we created;
    /// this is never an authorization path for a new UI playback command.
    func sidebarPlaybackHoldView(_ entry: SidebarPlaybackTab, held: WKWebView) -> WKWebView? {
        guard let web = registeredSidebarPlaybackView(entry, requireMatchingURL: false), web === held else { return nil }
        return web
    }

    private func registeredSidebarPlaybackView(_ entry: SidebarPlaybackTab, requireMatchingURL: Bool = true) -> WKWebView? {
        guard let web = views[entry.id], viewProfileIDs[entry.id] == entry.profileID,
              ObjectIdentifier(web) == entry.view,
              documentIdentity(for: web) as UUID == entry.document,
              presentationIdentity(for: web) as UUID == entry.presentation,
              !requireMatchingURL || web.url == entry.url else { return nil }
        return web
    }
}
