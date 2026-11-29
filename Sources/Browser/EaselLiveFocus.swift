import AppKit
import WebKit
import BrowserCore

@MainActor private final class EaselFocusIntent { var interrupted = false }

extension BrowserStore {
    /// Resolve the actual responder through the owned native mount. A canvas
    /// selection never implicitly grants page authority to its first card.
    func focusedEaselLivePage(in requestedWindow: NSWindow? = nil) -> WKWebView? {
        for record in easelLivePages.values {
            guard let web = record.web, isCurrentLiveCapture(web, focused: true),
                  let logical = requestedWindow ?? record.host?.window else { continue }
            let fullscreenPage = (Array(views.values) + peekPages.values.map(\.web)).first {
                let presentation = ($0 as? SplitDropWebView)?.websiteFullscreen
                return presentation?.logicalWindow === logical && presentation?.isBorrowed == true
            }
            if let fullscreenPage, fullscreenPage !== web { continue }
            if web.window !== logical {
                guard let presentation = (web as? SplitDropWebView)?.websiteFullscreen,
                      presentation.currentSource === web, presentation.logicalWindow === logical,
                      let physical = web.window, presentation.matches(physical) else { continue }
            }
            return web
        }
        return nil
    }

    /// Selection can mount a background canvas on the next native update.
    /// Freeze authority before yielding; newer input or activation cancels it.
    func activateEaselLivePage(_ id: UUID, in window: NSWindow,
                               whileAuthorized: @escaping @MainActor () -> Bool,
                               completion: @escaping @MainActor (Error?) -> Void) {
        guard let record = liveCapturePage(id), let web = record.web, ownsLiveCapture(record),
              !record.isRetiring, views[id] === web, whileAuthorized() else { completion(ExtensionHostError.stale); return }
        let request = UUID(), selection = tabSelectionGeneration
        let document = documentIdentity(for: web), presentation = presentationIdentity(for: web)
        let returning = (Array(views.values) + peekPages.values.map(\.web)).compactMap { source -> (WKWebView, NSUUID, NSUUID, WebsiteFullscreen)? in
            guard source !== web, let native = (source as? SplitDropWebView)?.websiteFullscreen,
                  native.currentSource === source, native.logicalWindow === window else { return nil }
            return (source, documentIdentity(for: source), presentationIdentity(for: source), native)
        }
        let intent = EaselFocusIntent()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            MainActor.assumeIsolated { intent.interrupted = true }; return event
        }
        easelLiveFocusRequestID = request
        Task { @MainActor [weak self, weak window] in
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            guard let self, let window else { completion(ExtensionHostError.stale); return }
            defer { if self.easelLiveFocusRequestID == request { self.easelLiveFocusRequestID = nil } }
            @MainActor func current(_ generation: UUID) -> Bool {
                !intent.interrupted && self.easelLiveFocusRequestID == request && whileAuthorized() &&
                    self.tabSelectionGeneration == generation && self.liveCapturePage(id) === record &&
                    self.views[id] === web && !record.isRetiring && self.ownsLiveCapture(record) &&
                    self.documentIdentity(for: web) === document && self.presentationIdentity(for: web) === presentation
            }
            do {
                guard current(selection) else { throw ExtensionHostError.stale }
                for (source, sourceDocument, sourcePresentation, native) in returning {
                    guard current(selection), source.navigationDelegate === self,
                          self.documentIdentity(for: source) === sourceDocument,
                          self.presentationIdentity(for: source) === sourcePresentation else { throw ExtensionHostError.stale }
                    let restored = await withCheckedContinuation { reply in native.exitForRetirement { reply.resume(returning: $0) } }
                    guard restored, current(selection), source.navigationDelegate === self,
                          self.documentIdentity(for: source) === sourceDocument,
                          self.presentationIdentity(for: source) === sourcePresentation else { throw ExtensionHostError.stale }
                }
                guard current(selection) else { throw ExtensionHostError.stale }
                try self.activateExtensionTab(record.key.tabID, profileID: record.profileID)
                let selected = self.tabSelectionGeneration
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while ContinuousClock.now < deadline {
                    guard current(selected), self.focusedID == record.key.tabID else { throw ExtensionHostError.stale }
                    let canvases = (self.isPrivate ? self : self.metadataWriter).easelCanvasViews.allObjects
                    if let canvas = canvases.first(where: { $0.store === self && $0.tabID == record.key.tabID && $0.isCurrentPresentation && $0.window === window }),
                       let card = canvas.cards[record.key.itemID], record.host === card.liveContent,
                       record.host?.isCurrentMount == true, let physical = web.window {
                        if canvas.drawingTool != .select, !canvas.setDrawingTool(.select) { throw ExtensionHostError.stale }
                        if physical === window { _ = canvas.canvas.scrollToVisible(card.frame) }
                        if physical.makeFirstResponder(web), self.focusedEaselLivePage(in: window) === web {
                            self.extensionBrowserStateChanged(); completion(nil); return
                        }
                    }
                    try await Task.sleep(for: .milliseconds(15))
                }
                throw ExtensionHostError.native("The live capture could not receive focus. Try activating it again.")
            } catch { completion(error) }
        }
    }
}
