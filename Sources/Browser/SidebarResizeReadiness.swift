import SwiftUI
import WebKit

/// A loading document can be too busy to redraw a larger viewport. In that
/// case track the drag with a guide and leave the real page at its last size.
/// This object never owns a tab or commits a preference.
@MainActor
final class SidebarResizeReadiness: ObservableObject {
    @Published private(set) var heldWidth: Double?
    private(set) var awaitingMovement = false
    private var pending = Set<ObjectIdentifier>()
    private var operation: UUID?
    private var timeout: Task<Void, Never>?

    func arm() { awaitingMovement = true }

    func firstMovement(at width: Double, in store: BrowserStore) {
        guard awaitingMovement else { return }
        awaitingMovement = false
        guard store.sidebarVisible, store.pageEngine == .webKit, store.acceptsNewRuntimeWork else {
            cancel()
            return
        }
        let loading = store.visiblePaneIDs.compactMap { store.views[$0] }.filter {
            $0.isLoading && $0.window?.isVisible == true && !$0.isHiddenOrHasHiddenAncestor &&
            $0.superview is EdgeToEdgeWebHost && $0.fullscreenState == .notInFullscreen
        }
        wait(at: width, for: loading) { web, ready in
            // One round trip per loading pane, in WebKit's isolated client world.
            // No page script, DOM data, snapshots or per-mouse-event requests.
            web.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in ready() }
        }
    }

    func wait(at width: Double, for pages: [WKWebView], limit: Duration = .seconds(2),
              probe: (WKWebView, @escaping @MainActor () -> Void) -> Void) {
        cancel()
        guard !pages.isEmpty else { return }
        let token = UUID()
        operation = token
        heldWidth = width
        pending = Set(pages.map(ObjectIdentifier.init))
        timeout = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, self?.operation == token else { return }
            self?.releaseWidth()
        }
        for page in pages {
            let id = ObjectIdentifier(page)
            probe(page) { [weak self] in
                guard let self, self.operation == token else { return }
                self.pending.remove(id)
                if self.pending.isEmpty { self.releaseWidth() }
            }
        }
    }

    func cancel() {
        awaitingMovement = false
        releaseWidth()
    }

    private func releaseWidth() {
        operation = nil
        pending.removeAll()
        timeout?.cancel()
        timeout = nil
        if heldWidth != nil { heldWidth = nil }
    }
}
