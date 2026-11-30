import Foundation
import Combine
import WebKit

/// A rendered card can command only the playback session it was created for.
struct SidebarMiniPlayerTarget: Identifiable {
    let id: UUID
    let entry: SidebarPlaybackTab
    fileprivate init(entry: SidebarPlaybackTab) { id = UUID(); self.entry = entry }
}

/// Owns only a window's transient media controls; page lifetime stays with the
/// store. A browser pause is released before navigation, transfer or disposal.
@MainActor final class SidebarMiniPlayerController: ObservableObject {
    @Published private(set) var target: SidebarMiniPlayerTarget?
    var entry: SidebarPlaybackTab? { target?.entry }
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    private weak var store: BrowserStore?
    private weak var trackedWeb: WKWebView?
    private weak var suspendedWeb: WKWebView?
    private var pauseIntent = false
    private var generation = UUID()
    private var completionDeadline: Task<Void, Never>?
    private var resumePendingUntil: ContinuousClock.Instant?

    init(store: BrowserStore) { self.store = store }

    func refresh() async {
        guard let store else { invalidate(); return }
        guard !Task.isCancelled else { return }
        if let entry, store.sidebarPlaybackView(entry) == nil || store.visiblePaneIDs.contains(entry.owningTabID) {
            invalidate()
        }
        guard !busy, !paused else { return }
        // Keep an owned Play stable while cached audio evidence updates.
        if let deadline = resumePendingUntil, ContinuousClock.now < deadline { return }
        resumePendingUntil = nil
        let profile = store.activeProfileID, token = generation
        let players = await store.playingSidebarTabs(audibleOnly: true)
        guard !Task.isCancelled, token == generation, profile == store.activeProfileID else { return }
        let background = players.filter { !store.visiblePaneIDs.contains($0.owningTabID) }
        // Keep the selected player stable when another page starts audio.
        let next = entry.flatMap { current in background.first { $0.id == current.id } } ?? background.first
        guard next != entry else { return }
        invalidate()
        if let next, let web = store.sidebarPlaybackView(next) {
            trackedWeb = web
            target = SidebarMiniPlayerTarget(entry: next)
        }
    }

    func toggle(_ rendered: SidebarMiniPlayerTarget) {
        guard target?.id == rendered.id, !busy, let store else { return }
        let entry = rendered.entry
        guard let web = store.sidebarPlaybackView(entry), !store.visiblePaneIDs.contains(entry.owningTabID) else {
            invalidate(); return
        }
        let target = !paused, token = UUID()
        generation = token; busy = true; pauseIntent = target
        // Resume consumes our hold when it is issued, even if WebKit replies
        // later. Teardown must never resume the same suspension twice.
        suspendedWeb = target ? web : nil
        resumePendingUntil = target ? nil : ContinuousClock.now.advanced(by: .seconds(2))
        completionDeadline?.cancel()
        completionDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.generation == token, self.busy else { return }
            self.invalidate()
        }
        web.setAllMediaPlaybackSuspended(target) { [weak self, weak web] in
            guard let self, self.generation == token else { return }
            guard let web, let store = self.store, self.entry == entry,
                  store.sidebarPlaybackView(entry) === web, !store.visiblePaneIDs.contains(entry.owningTabID) else {
                self.invalidate(); return
            }
            self.completionDeadline?.cancel(); self.completionDeadline = nil
            self.paused = target; self.busy = false
        }
    }

    func show(_ rendered: SidebarMiniPlayerTarget) {
        guard target?.id == rendered.id else { return }
        let entry = rendered.entry
        guard let store, store.sidebarPlaybackView(entry) != nil,
              !store.visiblePaneIDs.contains(entry.owningTabID) else { invalidate(); return }
        invalidate()
        _ = store.showPlaybackTab(entry)
    }

    func close(_ rendered: SidebarMiniPlayerTarget) {
        guard target?.id == rendered.id else { return }
        guard let store, store.sidebarPlaybackView(rendered.entry) != nil,
              !store.visiblePaneIDs.contains(rendered.entry.owningTabID) else { invalidate(); return }
        release(stop: true)
    }

    func invalidate(for web: WKWebView? = nil) {
        if let web, trackedWeb !== web && suspendedWeb !== web { return }
        release(stop: false)
    }

    private func release(stop: Bool) {
        // Retire pending inventory even before a card has been adopted.
        generation = UUID()
        let previous = entry, held = suspendedWeb, keepPaused = stop || pauseIntent
        completionDeadline?.cancel(); completionDeadline = nil
        trackedWeb = nil; suspendedWeb = nil; pauseIntent = false
        resumePendingUntil = nil
        if target != nil { target = nil }
        if paused { paused = false }
        if busy { busy = false }
        if keepPaused, let previous {
            // An existing native hold must preserve pause even when profile
            // clearing disables ordinary commands. A stale Close without such
            // a hold still needs full current-profile/window authorization.
            let web = held.flatMap { store?.sidebarPlaybackHoldView(previous, held: $0) }
                ?? (held == nil ? store?.sidebarPlaybackView(previous) : nil)
            web?.pauseAllMediaPlayback(completionHandler: nil)
        }
        // Release the native hold we created even if its page was retired. Never
        // issue a stale Pause to a replacement document or a different owner.
        held?.setAllMediaPlaybackSuspended(false, completionHandler: nil)
    }

    deinit { completionDeadline?.cancel() }
}
