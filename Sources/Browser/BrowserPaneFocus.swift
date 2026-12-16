import AppKit
import WebKit

@MainActor private struct BrowserPaneFocusTarget {
    let viewID: UUID
    let paneID: UUID
    let web: WKWebView
    let host: EdgeToEdgeWebHost
    let document: NSUUID
    let presentation: NSUUID

    static func contains(_ point: NSPoint, window: NSWindow, content: NSView, web: WKWebView, host: EdgeToEdgeWebHost) -> Bool {
        guard web.superview === host, host.subviews.first === web, web.window === window, host.window === window,
              !web.isHiddenOrHasHiddenAncestor else { return false }
        let page = web.convert(web.bounds, to: nil)
        let aperture = host.convert(host.bounds.intersection(host.visibleRect), to: nil)
        let windowContent = content.convert(content.bounds.intersection(content.visibleRect), to: nil)
        return page.intersection(aperture).intersection(windowContent).contains(point)
    }
}

extension AppDelegate {
    func installPaneFocusMonitor() {
        guard paneFocusMonitor == nil, !terminalCleanupComplete else { return }
        paneFocusMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.focusPane(at: event)
            return event
        }
    }

    func removePaneFocusMonitor() {
        guard let monitor = paneFocusMonitor else { return }
        paneFocusMonitor = nil
        NSEvent.removeMonitor(monitor)
    }

    private func paneFocusStore(in window: NSWindow) -> BrowserStore? {
        guard paneFocusMonitor != nil, !terminalCleanupComplete, window.isVisible,
              let store = windows[window], store.acceptsNewRuntimeWork,
              store.primaryPeekView == nil, !store.commandVisible, store.visibleRecentTabSwitcher == nil else { return nil }
        return store
    }

    private func focusPane(at event: NSEvent) {
        guard let window = event.window, let store = paneFocusStore(in: window),
              let content = window.contentView else { return }
        let point = event.locationInWindow
        let visiblePanes = Set(store.visiblePaneIDs)
        let candidates = store.views.compactMap { id, web -> BrowserPaneFocusTarget? in
            let paneID = store.liveCapturePage(id)?.key.tabID ?? id
            guard visiblePanes.contains(paneID), web.navigationDelegate === store,
                  let host = web.superview as? EdgeToEdgeWebHost,
                  BrowserPaneFocusTarget.contains(point, window: window, content: content, web: web, host: host) else { return nil }
            return BrowserPaneFocusTarget(viewID: id, paneID: paneID, web: web, host: host,
                                          document: store.documentIdentity(for: web), presentation: store.presentationIdentity(for: web))
        }
        guard !candidates.isEmpty else { return }

        // A sibling chrome view can cover part of the aperture without changing visibleRect.
        let hitPoint = content.superview?.convert(point, from: nil) ?? point
        var hitView = content.hitTest(hitPoint)
        while let view = hitView, !(view is EdgeToEdgeWebHost) { hitView = view.superview }
        guard let host = hitView as? EdgeToEdgeWebHost, let target = candidates.first(where: { $0.host === host }) else { return }

        // A native hit test can change the mounted page or its routing authority.
        let web = target.web
        guard paneFocusStore(in: window) === store, window.contentView === content,
              store.views[target.viewID] === web, web.navigationDelegate === store,
              (store.liveCapturePage(target.viewID)?.key.tabID ?? target.viewID) == target.paneID,
              store.documentIdentity(for: web) === target.document, store.presentationIdentity(for: web) === target.presentation,
              BrowserPaneFocusTarget.contains(point, window: window, content: content, web: web, host: host) else { return }
        store.focusPane(target.paneID)
    }
}
