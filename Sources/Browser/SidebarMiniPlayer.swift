import Foundation
import Combine
import WebKit

/// Owns only a window's transient media controls; page lifetime stays with the
/// store. A browser pause is released before navigation, transfer or disposal.
@MainActor final class SidebarMiniPlayerController: ObservableObject {
    @Published private(set) var entry: SidebarPlaybackTab?
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    private weak var store: BrowserStore?
    private weak var trackedWeb: WKWebView?
    private weak var suspendedWeb: WKWebView?
    private var pauseIntent = false
    private var generation = UUID()
    private var completionDeadline: Task<Void, Never>?

    init(store: BrowserStore) { self.store = store }

    func refresh() async {
        guard let store else { invalidate(); return }
        if let entry, store.sidebarPlaybackView(entry) == nil || store.focusedID == entry.owningTabID {
            invalidate()
        }
        guard !busy, !paused else { return }
        let profile = store.activeProfileID, token = generation
        let players = await store.playingSidebarTabs()
        guard !Task.isCancelled, token == generation, profile == store.activeProfileID else { return }
        let background = players.filter { $0.owningTabID != store.focusedID }
        // Keep the selected player stable when another page starts audio.
        let next = entry.flatMap { current in background.first { $0.id == current.id } } ?? background.first
        guard next != entry else { return }
        invalidate()
        if let next, let web = store.sidebarPlaybackView(next) {
            trackedWeb = web
            entry = next
        }
    }

    func toggle() {
        guard !busy, let entry, let store else { return }
        guard let web = store.sidebarPlaybackView(entry), store.focusedID != entry.owningTabID else {
            invalidate(); return
        }
        let target = !paused, token = UUID()
        generation = token; busy = true; pauseIntent = target
        if target { suspendedWeb = web }
        completionDeadline?.cancel()
        completionDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.generation == token, self.busy else { return }
            self.invalidate()
        }
        web.setAllMediaPlaybackSuspended(target) { [weak self, weak web] in
            guard let self, self.generation == token else { return }
            guard let web, let store = self.store, self.entry == entry,
                  store.sidebarPlaybackView(entry) === web, store.focusedID != entry.owningTabID else {
                self.invalidate(); return
            }
            self.completionDeadline?.cancel(); self.completionDeadline = nil
            self.paused = target; self.busy = false
            if !target { self.suspendedWeb = nil }
        }
    }

    func show() {
        guard let entry, let store, store.sidebarPlaybackView(entry) != nil else { invalidate(); return }
        invalidate()
        _ = store.showPlaybackTab(entry)
    }

    func close() { release(stop: true) }

    func invalidate(for web: WKWebView? = nil) {
        if let web, trackedWeb !== web && suspendedWeb !== web { return }
        release(stop: false)
    }

    private func release(stop: Bool) {
        guard entry != nil || suspendedWeb != nil || busy else { return }
        let previous = entry, held = suspendedWeb, keepPaused = stop || pauseIntent
        generation = UUID()
        completionDeadline?.cancel(); completionDeadline = nil
        trackedWeb = nil; suspendedWeb = nil; pauseIntent = false
        if entry != nil { entry = nil }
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
