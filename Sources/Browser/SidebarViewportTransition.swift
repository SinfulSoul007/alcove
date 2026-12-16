import AppKit
import QuartzCore
import WebKit

/// WebKit can present its last document at the resized view's top left
/// for a frame or two. Keep that document anchored at its original trailing
/// and bottom edges until WebKit has painted at the new size. The real view
/// stays mounted and is resized only once.
@MainActor
final class SidebarViewportTransition {
    final class FrameView: NSView {
        init(snapshot: NSImage, paper: NSColor) {
            super.init(frame: NSRect(origin: .zero, size: snapshot.size))
            autoresizingMask = [.width, .height]
            clipsToBounds = true
            wantsLayer = true
            layer?.backgroundColor = paper.cgColor
            setAccessibilityElement(false)

            // The new title bar changes the viewport's height. Keep the top
            // and bottom rows intact, fitting only the middle until WebKit
            // paints. Preserve the document width and its trailing edge.
            let edge = min(56, floor(snapshot.size.height / 5))
            snapshot.capInsets = NSEdgeInsets(top: edge, left: 0, bottom: edge, right: 0)
            snapshot.resizingMode = .stretch
            let document = NSImageView(frame: bounds)
            document.autoresizingMask = [.minXMargin, .height]
            document.imageScaling = .scaleAxesIndependently
            document.image = snapshot
            document.setAccessibilityElement(false)
            addSubview(document)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var link: CADisplayLink?
        private var remainingIntervals = 0
        private var completion: (() -> Void)?

        func waitForPresentation(intervals: Int, _ completion: @escaping () -> Void) {
            stop()
            guard let window else { completion(); return }
            remainingIntervals = intervals
            self.completion = completion
            let link = window.displayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ sender: CADisplayLink) {
            guard sender === link else { return }
            remainingIntervals -= 1
            guard remainingIntervals <= 0 else { return }
            let action = completion
            stop()
            action?()
        }

        func stop() {
            link?.invalidate()
            link = nil
            completion = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { stop() }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    private var operation: UUID?
    private var cover: FrameView?
    private var timeout: Task<Void, Never>?
    private var observation: Task<Void, Never>?
    private var capturing = false
    private var pendingResize: (@MainActor () -> Void)?
    private var pendingSlide: (@MainActor () -> Void)?

    func cancel() {
        operation = nil
        pendingResize = nil
        pendingSlide = nil
        timeout?.cancel()
        observation?.cancel()
        timeout = nil
        observation = nil
        cover?.stop()
        cover?.removeFromSuperview()
        cover = nil
    }

    private func finish() {
        let completion = pendingSlide ?? pendingResize
        cancel()
        completion?()
    }

    func change(_ store: BrowserStore, pinned: Bool,
                resize: @escaping @MainActor () -> Void,
                slide: (@MainActor () -> Void)? = nil) {
        cancel()
        guard !capturing, store.pageEngine == .webKit, store.splitLayout == nil, let id = store.selectedID,
              let web = store.currentView, let host = web.superview as? EdgeToEdgeWebHost,
              let window = web.window, window.isVisible, !window.inLiveResize,
              host.subviews.first === web, host.subviews.dropFirst().allSatisfy(\.isHidden),
              web.frame == host.bounds, !web.isLoading,
              web.fullscreenState == .notInFullscreen, !web.isHiddenOrHasHiddenAncestor else {
            (slide ?? resize)()
            return
        }
        let size = web.bounds.size
        let scale = window.backingScaleFactor
        guard size.width >= 1, size.height >= 1, size.width * size.height * scale * scale <= 8_000_000 else {
            (slide ?? resize)()
            return
        }
        let document = store.documentIdentity(for: web)
        let presentation = store.presentationIdentity(for: web)
        let windowFrame = window.frame
        let token = UUID()
        operation = token
        pendingResize = resize
        pendingSlide = slide
        let current = { @MainActor [weak store, weak web, weak window, weak host] in
            guard let store, let web, let window, let host else { return false }
            return store.sidebarVisible == pinned && store.acceptsNewRuntimeWork && store.splitLayout == nil &&
                store.selectedID == id && store.currentView === web && web.navigationDelegate === store &&
                web.window === window && window.isVisible && window.frame == windowFrame &&
                window.backingScaleFactor == scale && web.superview === host && host.subviews.first === web &&
                host.subviews.dropFirst().allSatisfy { $0.isHidden || $0 is FrameView } &&
                !web.isLoading && web.fullscreenState == .notInFullscreen &&
                store.documentIdentity(for: web) === document && store.presentationIdentity(for: web) === presentation
        }
        // A stalled or busy WebContent process must never hold the sidebar open.
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(125))
            guard !Task.isCancelled, let self, self.operation == token else { return }
            self.finish()
        }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        capturing = true
        web.takeSnapshot(with: config) { [weak self, weak web, weak host] image, _ in
            guard let self else { return }
            self.capturing = false
            guard self.operation == token, self.pendingResize != nil else { return }
            guard let image, let web, let host, current(),
                  web.bounds.size == size, image.size == size else {
                self.finish()
                return
            }
            let view = FrameView(snapshot: image, paper: web.underPageBackgroundColor)
            view.frame = host.bounds
            host.addSubview(view, positioned: .above, relativeTo: web)
            self.cover = view
            // WebContent can present its new size inside the old host in
            // either direction. When pinning, that exposes a narrow document
            // at the left of the wide viewport for one frame. Present the
            // cover before resizing, within the original 125 ms deadline.
            let begin = { @MainActor [weak self, weak view, weak web] in
                guard let self, self.operation == token else { return }
                guard let view, self.cover === view, let web, current(),
                      view.superview === web.superview, web.bounds.size == size,
                      web.window?.inLiveResize == false else { self.finish(); return }
                self.beginResize(web: web, size: size, token: token, current: current)
            }
            view.waitForPresentation(intervals: 2, begin)
        }
    }

    private func beginResize(web: WKWebView, size: CGSize, token: UUID,
                             current: @escaping @MainActor () -> Bool) {
        guard let action = pendingResize else { return }
        timeout?.cancel()
        self.pendingResize = nil
        action()
        guard self.operation == token else { return }
        self.timeout = Task { [weak self] in
            // The normal path ends at the paint callback. Bound the
            // fallback even if the content process stops responding.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled, self?.operation == token { self?.finish() }
        }
        self.observation = Task { [weak self, weak web] in
            var requested = false
            while !Task.isCancelled, self?.operation == token {
                guard let web, current() else { self?.finish(); return }
                if !requested, web.bounds.width != size.width {
                    requested = true
                    // A tiny after-updates read orders the handoff after the
                    // resized document. No page pixels are written to disk.
                    let fence = WKSnapshotConfiguration()
                    fence.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
                    fence.afterScreenUpdates = true
                    self?.capturing = true
                    web.takeSnapshot(with: fence) { [weak self] _, _ in
                        self?.capturing = false
                        guard self?.operation == token else { return }
                        // The paint reply can precede an AppKit commit.
                        self?.cover?.waitForPresentation(intervals: 3) { [weak self] in
                            guard self?.operation == token else { return }
                            self?.finish()
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }
}
