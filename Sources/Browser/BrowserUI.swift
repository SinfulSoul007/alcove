import SwiftUI
import WebKit
import BrowserCore

class EdgeToEdgeWebHost: NSView {
#if ALCOVE_SIDEBAR_INSET_MOTION
    var sidebarInsetExperiment: SidebarInsetMotionExperiment?
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    var sidebarPersistentInsets: SidebarPersistentInsetExperiment?

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = frame.origin != newOrigin
        super.setFrameOrigin(newOrigin)
        if changed, sidebarPersistentInsets != nil { fitContent() }
    }
#endif
#if ALCOVE_SIDEBAR_INSET_MOTION || ALCOVE_SIDEBAR_PERSISTENT_INSETS
    private var hasDiagnosticFit: Bool {
#if ALCOVE_SIDEBAR_INSET_MOTION
        if sidebarInsetExperiment != nil { return true }
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if sidebarPersistentInsets != nil { return true }
#endif
        return false
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if hasDiagnosticFit { fitContent() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if hasDiagnosticFit, let superview, !bounds.contains(convert(point, from: superview)) { return nil }
        return super.hitTest(point)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
#if ALCOVE_SIDEBAR_INSET_MOTION
        sidebarInsetExperiment?.stop("window-changed", restoreFrame: false)
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        sidebarPersistentInsets?.hostMoved(in: self)
#endif
    }
#endif
    private let fullscreenRestorations = NSHashTable<WebsiteFullscreen>.weakObjects()
    func trackFullscreenRestoration(_ presentation: WebsiteFullscreen) { fullscreenRestorations.add(presentation) }
    func untrackFullscreenRestoration(_ presentation: WebsiteFullscreen) { fullscreenRestorations.remove(presentation) }
    override func willRemoveSubview(_ subview: NSView) {
#if ALCOVE_SIDEBAR_INSET_MOTION
        if sidebarInsetExperiment?.removes(subview) == true {
            sidebarInsetExperiment?.stop("view-departing", restoreFrame: false)
        }
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if sidebarPersistentInsets?.owns(subview) == true {
            sidebarPersistentInsets?.invalidate("view-departing", restoreFrame: false)
        }
#endif
        super.willRemoveSubview(subview)
        // WebKit removes its temporary placeholder after returning the real view.
        // Let the owner inspect completion after this native operation finishes.
        for presentation in fullscreenRestorations.allObjects { presentation.hostSubviewWillChange() }
    }
    private var recovery:ExtensionRecoveryBanner?
    private var protection:WebsiteProtectionOverlay?
    private var reader: ReaderOverlay?
    private var processRecovery: WebsiteProcessRecoveryOverlay?
    private weak var processRecoveryWebView: WKWebView?
    private weak var readerWebView: WKWebView?
    private weak var protectionWebView:WKWebView?
    private weak var recoveryWebView: WKWebView?
    func setRecovery(store:BrowserStore,webView:WKWebView) {
        let banner=recovery ?? ExtensionRecoveryBanner(container:self);recovery=banner
        recoveryWebView = webView
        if banner.superview !== self {addSubview(banner)}
        banner.bind(store:store,webView:webView);layoutRecovery()
    }
    func removeContent(_ webView: WKWebView) {
        removeReader(for: webView)
        if processRecoveryWebView === webView {
            processRecovery?.removeFromSuperview(); processRecovery = nil; processRecoveryWebView = nil
        }
        if protectionWebView === webView {protection?.removeFromSuperview();protection=nil;protectionWebView=nil}
        if webView.superview === self { webView.removeFromSuperview() }
        if recoveryWebView === webView {
            recovery?.removeFromSuperview()
            recovery = nil
            recoveryWebView = nil
        }
    }
    func setReader(store: BrowserStore, webView: WKWebView) {
        guard let session = store.readerSession(for: webView), session.isCurrent else { removeReader(for: webView); return }
        if readerWebView !== webView || reader?.rootView.session !== session {
            reader?.removeFromSuperview()
            reader = ReaderOverlay(session: session); readerWebView = webView
        }
        if let reader { reader.frame = bounds; reader.autoresizingMask = [.width, .height]; if reader.superview !== self { addSubview(reader) } }
        if let protection { addSubview(protection, positioned: .above, relativeTo: reader) }
    }
    func removeReader(for webView: WKWebView) {
        guard readerWebView === webView else { return }
        reader?.removeFromSuperview(); reader = nil; readerWebView = nil
    }
    func layoutRecovery() {
        reader?.frame = bounds
        processRecovery?.frame = bounds
        processRecovery?.layoutSubtreeIfNeeded()
        protection?.frame=bounds
        protection?.layoutSubtreeIfNeeded()
        guard let recovery,!recovery.isHidden else {return}
        let width=max(0,min(560,bounds.width-16)),height=recovery.measuredHeight(width:width,maximum:max(0,bounds.height-16))
        recovery.frame=NSRect(x:(bounds.width-width)/2,y:bounds.maxY-height-8,width:width,height:height)
        recovery.layoutSubtreeIfNeeded()
    }
    func setWebsiteProtection(store:BrowserStore,webView:WKWebView) {
        let overlay=protection ?? WebsiteProtectionOverlay(frame:bounds);protection=overlay;protectionWebView=webView
        if overlay.superview !== self {addSubview(overlay)}
        overlay.frame=bounds;overlay.autoresizingMask=[.width,.height];overlay.bind(store:store,web:webView)
    }
    func setProcessRecovery(store: BrowserStore, webView: WKWebView) {
        guard let recovery = store.websiteProcessRecovery(for: webView) else {
            processRecovery?.removeFromSuperview(); processRecovery = nil; processRecoveryWebView = nil
            return
        }
        let overlay = processRecovery ?? WebsiteProcessRecoveryOverlay(frame: bounds)
        processRecovery = overlay; processRecoveryWebView = webView
        overlay.frame = bounds; overlay.autoresizingMask = [.width, .height]
        overlay.bind(store: store, recovery: recovery)
        if overlay.superview !== self { addSubview(overlay) }
        if let protection { addSubview(protection, positioned: .above, relativeTo: overlay) }
    }
    func setContent(_ view: NSView) {
        if let web = view as? SplitDropWebView, web.websiteFullscreen?.deferMount(in: self) == true {
#if ALCOVE_SIDEBAR_INSET_MOTION
            if sidebarInsetExperiment?.removes(view) == true {
                sidebarInsetExperiment?.stop("fullscreen-borrow", restoreFrame: false)
            }
#endif
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            if sidebarPersistentInsets?.owns(view) == true {
                sidebarPersistentInsets?.invalidate("fullscreen-borrow", restoreFrame: false)
            }
#endif
            return
        }
        guard subviews.first !== view else { fitContent();return }
        reader?.rootView.session.dismiss()
        reader?.removeFromSuperview(); reader = nil; readerWebView = nil
        for old in subviews { old.removeFromSuperview() }
        // SwiftUI can replace a split pane between AppKit layout passes. Give WebKit
        // its actual viewport immediately so its remote drawing surface cannot stay zero-sized.
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.width,.height]
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        sidebarPersistentInsets?.prepareNativeMount(view, in: self)
#endif
        addSubview(view);fitContent()
        func removeTitlebarInset(_ view: NSView) {
            if let scroll = view as? NSScrollView { scroll.automaticallyAdjustsContentInsets = false; scroll.contentInsets = .init(top: 0, left: 0, bottom: 0, right: 0) }
            for child in view.subviews { removeTitlebarInset(child) }
        }
        removeTitlebarInset(view)
    }
    private func fitContent() {
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if sidebarPersistentInsets?.fit(in: self) == true { return }
#endif
#if ALCOVE_SIDEBAR_INSET_MOTION
        if sidebarInsetExperiment?.fit() == true { return }
#endif
#if ALCOVE_PANE_FOCUS_FIXTURE
        if let view = subviews.first {
            let targetFrame = paneFocusFixtureFrame(for: view)
            if view.frame != targetFrame { view.frame = targetFrame }
        }
#else
        if let view = subviews.first, view.frame != bounds { view.frame = bounds }
#endif
    }
#if ALCOVE_PANE_FOCUS_FIXTURE
    func paneFocusFixtureFrame(for view: NSView) -> NSRect { bounds }
#endif
    override func layout() {super.layout();fitContent();layoutRecovery()}
    override var safeAreaInsets: NSEdgeInsets { .init(top: 0, left: 0, bottom: 0, right: 0) }
}
struct WebPane: NSViewRepresentable {
    let webView: WKWebView
    var store:BrowserStore?=nil
    var expectedPeekContext: PeekContext? = nil
    var splitDestination: BrowserSplitDropTarget?
    var splitAccent: NSColor = .controlAccentColor
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    var sidebarPersistentInsets: (experiment: SidebarPersistentInsetExperiment, padding: CGFloat, sidebarWidth: Double)?
#endif

    func makeNSView(context: Context) -> EdgeToEdgeWebHost {
        let host = SplitDropWebHost()
        mount(in: host)
        return host
    }
    func updateNSView(_ nsView: EdgeToEdgeWebHost, context: Context) { mount(in: nsView) }

    func mount(in host: EdgeToEdgeWebHost) {
        let splitHost = host as? SplitDropWebHost
        if let store {
            // A retiring Peek subtree can update after its page has become a tab.
            let matchesPeek = expectedPeekContext.map { store.peekContext(for: webView) == $0 } ?? true
            guard matchesPeek, !store.isShuttingDown, webView.navigationDelegate === store, store.profileID(for: webView) != nil else {
                host.removeContent(webView)
                splitHost?.bindDrop(store: nil, destination: nil, color: splitAccent)
                return
            }
            (webView as? SplitDropWebView)?.websiteFullscreen?.bind(store: store, host: host)
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
            if let sidebarPersistentInsets {
                sidebarPersistentInsets.experiment.stage(in: host, pagePadding: sidebarPersistentInsets.padding,
                                                        sidebarWidth: sidebarPersistentInsets.sidebarWidth)
            }
#endif
            host.setContent(webView)
            host.setRecovery(store: store, webView: webView)
            host.setReader(store: store, webView: webView)
            host.setProcessRecovery(store: store, webView: webView)
            host.setWebsiteProtection(store:store,webView:webView)
        } else { host.setContent(webView) }
        splitHost?.bindDrop(store: store, destination: splitDestination, color: splitAccent)
    }
}

/// The page recedes underneath the moving panel and returns to native size
/// at either end. Keep the bottom and trailing edges fixed and scale both
/// axes equally so the live document, its overlays and controls move together.
private struct SidebarPageMotion: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let progress = animatableData
        guard progress > 0, progress < 1, size.width > 0, size.height > 0 else {
            return ProjectionTransform(CGAffineTransform.identity)
        }
        let depth = min(0.025, 16 / max(size.width, size.height))
        let inset = depth * 4 * progress * (1 - progress)
        return ProjectionTransform(CGAffineTransform(a: 1 - inset, b: 0, c: 0, d: 1 - inset,
                                                      tx: size.width * inset, ty: size.height * inset))
    }
}

struct BrowserUI: View {
    @ObservedObject var store: BrowserStore
    @EnvironmentObject private var updates: UpdateController
    @AppStorage("sidebarWidth") private var savedSidebarWidth = SidebarSizing.defaultWidth
    private let initialSidebarWidth: Double
    private let nativeExtensionSidePanel:BrowserNativeExtensionSidePanelModel?
    private let pagePadding: CGFloat = 8
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
    var sidebarPersistentInsets: SidebarPersistentInsetExperiment?
#endif
    @StateObject private var reveal = SidebarRevealController()
    @StateObject private var chrome: NativeWindowChrome
    @State private var resize = SidebarResizeState()
    @StateObject private var resizeReadiness = SidebarResizeReadiness()
    @StateObject private var hideReadiness = SidebarResizeReadiness()
    private enum SidebarDock: Equatable {
        case hidden, opening(UUID), pinned, expanding

        var pageProgress: CGFloat {
            switch self {
            case .hidden: return 0
            case .expanding: return 0.86
            case .opening, .pinned: return 1
            }
        }
    }
    @State private var sidebarDock: SidebarDock
    @State private var viewportTransition = SidebarViewportTransition()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(store: BrowserStore, sidebarDefaults: UserDefaults? = nil, windowChrome: NativeWindowChrome? = nil, nativeExtensionSidePanel:BrowserNativeExtensionSidePanelModel? = nil) {
        self.store = store
        self.nativeExtensionSidePanel=nativeExtensionSidePanel
        _sidebarDock = State(initialValue: store.sidebarVisible ? .pinned : .hidden)
        _chrome = StateObject(wrappedValue:windowChrome ?? NativeWindowChrome())
        _savedSidebarWidth = AppStorage(wrappedValue: SidebarSizing.defaultWidth, "sidebarWidth", store: sidebarDefaults)
        let savedWidth = (sidebarDefaults ?? .standard).object(forKey: "sidebarWidth") as? Double
        initialSidebarWidth = SidebarSizing.validSavedWidth(savedWidth) ?? SidebarSizing.defaultWidth
    }
    private var sidebarWidth: Double {
        if store.windowGroupID == nil { return savedSidebarWidth }
        return store.windowSidebarWidth ?? initialSidebarWidth
    }
    private func setSidebarWidth(_ width: Double) {
        if store.sidebarVisible { sidebarDock = .pinned }
        if store.windowGroupID != nil { store.windowSidebarWidth = width }
        savedSidebarWidth = width
    }
    private func resetSidebarWidth() {
        resizeReadiness.cancel()
        resize.cancel()
        setSidebarWidth(SidebarSizing.defaultWidth)
        reveal.endResize()
    }
    var sidebarInteractionBlocked: Bool {
        store.commandVisible || store.onboardingVisible || store.primaryPeekView != nil ||
            store.presentedPanel != nil || store.visibleRecentTabSwitcher != nil
    }
    var sheetPanel: Binding<BrowserPanel?> {
        Binding(get:{ store.presentedPanel == .spaces ? nil : store.presentedPanel },set:{ next in
            if next != nil || store.presentedPanel != .spaces { store.presentedPanel = next }
        })
    }
    var theme: AppearanceTheme { store.activeTheme }
    var appearance: AppearanceSettings { store.appearance }
    private var motionEnabled: Bool { !reduceMotion && appearance.animationsEnabled }
    var motion: Animation? { motionEnabled ? .spring(response: 0.28, dampingFraction: 0.88) : nil }
    private var sidebarSlide: Animation? {
        motionEnabled ? .timingCurve(0.25, 0.08, 0.25, 1, duration: 0.24) : nil
    }
    private var reservesSidebar: Bool {
        // Commit the viewport change with the slide. Reading the requested
        // visibility first can resize WebKit a layout pass before the panel
        // starts moving, exposing the wide document inside the old frame.
        sidebarDock == .pinned
    }
    private func requestSidebarMove(pinned: Bool, animated: Bool, width: Double) {
        hideReadiness.cancel()
        // An undo can arrive during loading or while WebKit prepares the
        // first frame. In either case the page is still at its pinned width.
        if pinned && reservesSidebar {
            viewportTransition.cancel()
            return
        }
        if !pinned && sidebarDock == .pinned {
            // Keep the original viewport and the undo control together until
            // the newly exposed area can be drawn. Never block the UI thread.
            let waiting = hideReadiness.waitForLoadingPanes(at: width, in: store) {
                guard !store.sidebarVisible, sidebarDock == .pinned else { return }
                moveSidebar(pinned: false, animated: animated)
            }
            if waiting { return }
        }
        moveSidebar(pinned: pinned, animated: animated)
    }
    private func moveSidebar(pinned: Bool, animated: Bool) {
        viewportTransition.cancel()
        guard animated, let slide = sidebarSlide else {
            sidebarDock = pinned ? .pinned : .hidden
            return
        }
        guard pinned else {
            let hide = {
                guard !store.sidebarVisible else { return }
                withAnimation(slide) { sidebarDock = .hidden }
            }
            if sidebarDock == .pinned && store.pageEngine == .webKit {
                // Make a short initial move while the new viewport paints.
                // Continue the full slide once the wider live page can fill it.
                viewportTransition.change(store, pinned: false, resize: {
                    guard !store.sidebarVisible else { return }
                    withAnimation(.easeOut(duration: 0.10)) { sidebarDock = .expanding }
                }, slide: hide)
            } else {
                hide()
            }
            return
        }
        let opening = SidebarDock.opening(UUID())
        withAnimation(slide, completionCriteria: .logicallyComplete) {
            sidebarDock = opening
        } completion: {
            // A second toggle may already have reversed or restarted this slide.
            guard store.sidebarVisible, sidebarDock == opening else { return }
            viewportTransition.change(store, pinned: true, resize: {
                guard store.sidebarVisible, sidebarDock == opening else { return }
                sidebarDock = .pinned
            })
        }
    }
    @ViewBuilder var body: some View {
        if store.awaitingInitialMetadata { MetadataStartupView(store: store) }
        else { browserBody }
    }
    @ViewBuilder private var nativeContent:some View {
        if let panel=nativeExtensionSidePanel{BrowserNativeExtensionSidePanelLayout(model:panel){content}}else{content}
    }
    private var browserBody: some View {
        GeometryReader { geometry in
            let compact = store.extensionPopupProfileID != nil
            let requestedWidth = SidebarSizing.width(saved: resize.temporaryWidth ?? sidebarWidth, windowWidth: geometry.size.width)
            let width = SidebarSizing.width(saved: hideReadiness.heldWidth ?? resizeReadiness.heldWidth ?? requestedWidth, windowWidth: geometry.size.width)
            let managerShown = store.presentedPanel == .spaces
            let managerWidth = max(0,min(geometry.size.width - 16,min(900,max(520,geometry.size.width * 0.62))))
            let pendingHide = !store.sidebarVisible && reservesSidebar
            // The pinned page leaves a gutter. Keep the floating panel's
            // hit area inside its edge so clicks beside it reach the site.
            let resizeGutter = reservesSidebar ? pagePadding : 0
            let shown = store.sidebarVisible || reveal.revealed || pendingHide
            let panelOnScreen = sidebarDock != .hidden || reveal.revealed
            let floatingAllowed = !compact && !store.sidebarVisible && !sidebarInteractionBlocked && !pendingHide
            ZStack(alignment: .leading) {
                // Slide the opaque sidebar over the expanded live page. Reserve its
                // final width and titlebar clearance together, once per toggle.
                // Resizing the document on every tick can outrun WebKit's paint.
                nativeContent.padding(.leading, managerShown ? managerWidth : (!compact && reservesSidebar ? width : 0))
                    .animation(nil, value: reservesSidebar)
                    .animation(motion,value:managerShown)
                    .modifier(SidebarPageMotion(animatableData: sidebarDock.pageProgress))
                    .padding(pagePadding)
                if !compact {
                    // Move the toolbar and its one native extension anchor
                    // together when the page actually gains or loses space.
                    BrowserNavigationBar(store: store, width: geometry.size.width, leadingEdge: chrome.leadingEdge,
                                         visible: !reservesSidebar)
                        .frame(height: reservesSidebar ? 0 : chrome.height).clipped()
                        .background { theme.surface }
                        .background(NativeChromeReader(chrome: chrome))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .opacity(reservesSidebar ? 0 : 1)
                        .allowsHitTesting(!reservesSidebar && !store.sidebarVisible)
                        .accessibilityHidden(reservesSidebar || store.sidebarVisible)
                        .animation(nil, value: reservesSidebar)
                    BrowserSidebar(store: store, chrome: chrome, reveal: reveal, width: width, windowHeight: geometry.size.height,
                                   motion: motion, interactionBlocked: sidebarInteractionBlocked, resizing: resize.temporaryWidth != nil,
                                   pendingHide: pendingHide, showsExtensionControls: reservesSidebar)
                        .frame(width: width, alignment: .leading)
                        .background { theme.surface }
                        .background(SidebarTracking(controller: reveal, region: .panel, enabled: floatingAllowed && shown))
                        .clipShape(RoundedRectangle(cornerRadius: store.sidebarVisible || pendingHide ? 0 : appearance.cornerRadius + 4))
                        .shadow(color: .black.opacity(!store.sidebarVisible && reveal.revealed ? 0.25 : 0), radius: 20, x: 8, y: 0)
                        .padding(.trailing, resizeGutter)
                        .overlay(alignment: .trailing) {
                            SidebarResizeHandle(interactionEnabled: !sidebarInteractionBlocked && shown && !pendingHide, width: requestedWidth,
                                                canInteract: { !sidebarInteractionBlocked && (store.sidebarVisible || reveal.revealed) }, onBegin: {
                                if store.sidebarVisible { sidebarDock = .pinned }
                                reveal.beginResize()
                                resizeReadiness.arm()
                                resize.begin(at: requestedWidth)
                            }, onDrag: { delta in
                                if resizeReadiness.awaitingMovement {
                                    // A second drag starts at the actual handle, even if a previous
                                    // width is still pending. A click alone keeps the pending width.
                                    resize.begin(at: width)
                                    resizeReadiness.firstMovement(at: width, in: store)
                                }
                                resize.drag(by: delta, windowWidth: geometry.size.width)
                            }, onEnd: {
                                // Only a change to this window's width should update the default for new windows.
                                if let value = resize.finish(),
                                   value != SidebarSizing.width(saved: sidebarWidth, windowWidth: geometry.size.width) {
                                    setSidebarWidth(value)
                                }
                                reveal.endResize()
                            }, onCancel: {
                                resizeReadiness.cancel()
                                resize.cancel(); reveal.endResize()
                            }, onReset: resetSidebarWidth, onSetWidth: { value in
                                resizeReadiness.cancel()
                                resize.cancel(); setSidebarWidth(value); reveal.endResize()
                            }, onFocusChange: { reveal.setKeyboardFocus($0) }).frame(width: 6 + resizeGutter)
                        }
                        .offset(x: panelOnScreen ? (sidebarDock == .expanding && !reveal.revealed ? -12 : 0) : -width - 16)
                        .allowsHitTesting(shown).accessibilityHidden(!shown)
                        .animation(sidebarSlide, value: reveal.revealed)
                    SidebarTracking(controller: reveal, region: .edge, enabled: floatingAllowed).frame(width: 8)
                    if store.sidebarVisible && abs(width - requestedWidth) >= 1 {
                        Capsule().fill(theme.accent)
                            .overlay { Capsule().strokeBorder(.white.opacity(0.72), lineWidth: 0.75) }
                            .frame(width: 4).padding(.vertical, pagePadding)
                            .shadow(color: .black.opacity(0.28), radius: 2)
                            .offset(x: requestedWidth - 4)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                if store.primaryPeekView != nil {
                    Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { store.closePrimaryPeek() }
                    PeekPanel(store: store).frame(width: min(1000, geometry.size.width - 96), height: geometry.size.height - 96).frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.98)))
                }
                if store.commandVisible {
                    Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { store.commandVisible = false }
                    CommandPanel(store: store, availableHeight: geometry.size.height - min(140, geometry.size.height * 0.18) - 40).frame(width: min(600, geometry.size.width - 64)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, min(140, geometry.size.height * 0.18)).transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -8)))
                }
                if let picker = store.boostPicker, case .primary = picker.source.inputContext {
                    BoostPickerBanner(store: store, session: picker).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.top, chrome.height + 10).padding(.trailing, 18)
                }
                if managerShown {
                    SpacesPanel(store:store,topInset:chrome.height).frame(width:managerWidth).frame(maxHeight:.infinity)
                        .transition(reduceMotion ? .opacity : .move(edge:.leading).combined(with:.opacity))
                }
                if !managerShown {
                    EaselDraftRecovery(store: store, sidebarInset: !compact && reservesSidebar ? width : 0)
                }
                if let switcher = store.visibleRecentTabSwitcher {
                    Color.black.opacity(0.24).ignoresSafeArea().onTapGesture { store.cancelRecentTabSwitcher() }
                        .accessibilityHidden(true)
                    RecentTabPanel(store: store, switcher: switcher, theme: theme)
                        .frame(width: min(418, geometry.size.width - 32))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                }
                if store.onboardingVisible { OnboardingView(store: store, updates: updates).transition(.opacity).zIndex(10) }
            }
            .background { theme.surface }.foregroundStyle(theme.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            .preferredColorScheme(theme.isDark ? .dark : .light)
            .animation(motion, value: store.visibleRecentTabSwitcher != nil)
            .animation(motion, value: store.commandVisible)
            .animation(motion, value: store.primaryPeekView != nil)
            .onAppear {
                sidebarDock = store.sidebarVisible ? .pinned : .hidden
                reveal.setEnabled(floatingAllowed)
            }
            .onChange(of: store.windowGroupID, initial: true) { _, windowID in
                if !compact, windowID != nil, store.windowSidebarWidth == nil { store.windowSidebarWidth = initialSidebarWidth }
            }
            .onChange(of: floatingAllowed) { _, value in reveal.setEnabled(value) }
            .onChange(of: store.visiblePaneIDs) { _, _ in resizeReadiness.cancel(); hideReadiness.finish() }
            .onChange(of: geometry.size.width) { _, _ in resizeReadiness.cancel(); hideReadiness.finish() }
            .onChange(of: sidebarInteractionBlocked) { _, blocked in
                if blocked { resizeReadiness.cancel(); hideReadiness.finish() }
            }
            .onChange(of: store.appearance.showFavicons) { _, enabled in
                guard enabled else { return }
                for id in store.visiblePaneIDs where store.siteIcons[id] == nil {
                    if let web = store.views[id], !web.isLoading { store.loadSiteIcon(web) }
                }
            }
            .onChange(of: store.sidebarVisible) { _, pinned in
                let animated = !compact && !managerShown && !sidebarInteractionBlocked && resize.temporaryWidth == nil
                resizeReadiness.cancel()
                resize.cancel()
                reveal.endResize()
                requestSidebarMove(pinned: pinned, animated: animated, width: width)
            }
            .onChange(of: motionEnabled) { _, enabled in
                if !enabled {
                    hideReadiness.cancel()
                    viewportTransition.cancel()
                    sidebarDock = store.sidebarVisible ? .pinned : .hidden
                }
            }
            .onDisappear { viewportTransition.cancel(); resizeReadiness.cancel(); hideReadiness.cancel() }
            .sheet(item: sheetPanel) { panel in
                Group {
                    switch panel {
                    case .library: LibraryPanel(store: store, availableHeight: geometry.size.height - 40)
                    case .settings: SettingsPanel(store: store, updates: updates, availableHeight: geometry.size.height - 40)
                    case .siteSearch: SiteSearchPanel(store: store, availableHeight: geometry.size.height - 40)
                    case .links: LinkRoutingPanel(store: store, availableHeight: geometry.size.height - 40)
                    case .boosts: BoostPanel(store: store, availableHeight: geometry.size.height - 40)
                    case .appearance:
                        if store.canModifyLocalMetadata {
                            AppearancePanel(store: store, availableHeight: geometry.size.height - 40, onResetSidebarWidth: resetSidebarWidth)
                        }
                        else { lockedAppearancePanel }
                    case .spaces: EmptyView()
                    case .profiles: ProfilesPanel(store: store, availableHeight: geometry.size.height - 40)
                    case .updates: UpdatesPanel(controller: updates, channel: Binding(get: { UpdateChannel(rawValue: store.preferences.updateChannel ?? "preview") ?? .preview }, set: { guard store.canModifyLocalMetadata else { return }; store.preferences.updateChannel = $0.rawValue; store.save() }), availableHeight: geometry.size.height - 40, canModifyChannel: store.canModifyLocalMetadata, onClose: { store.presentedPanel = nil })
                    }
                }.background(BrowserSheetQuitPolicy(preventsTermination: panel.preventsApplicationTerminationWhenModal))
            }
        }
    }
    private var lockedAppearancePanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text("Appearance").font(.title2.bold()); Spacer(); Button("Done") { store.appearanceVisible = false }.keyboardShortcut(.cancelAction) }
            Text("Unlock local data to save changes to your Space and appearance.").foregroundStyle(.secondary)
            Button(store.unlocking ? "Unlocking…" : "Unlock Local Data…") { store.unlockLocalData() }.disabled(store.unlocking)
        }.padding(24).frame(width: 560)
    }
    private var content: some View {
        VStack(spacing: 0) {
            if store.extensionPopupProfileID != nil { popupControls }
            else {
                let clearance = reservesSidebar ? 0 : max(chrome.height, chrome.pageTopInset)
                Color.clear.frame(height: max(0, clearance - 8)).accessibilityHidden(true)
            }
            if !store.savingEnabled && !store.isPrivate {
                HStack { Text("Local saving is paused. Your existing data is preserved."); Spacer(); Button(store.metadataWriter.vault != nil ? (store.unlocking ? "Retrying…" : "Retry Saving") : (store.unlocking ? "Unlocking…" : "Unlock")) { store.unlockLocalData() }.disabled(store.unlocking) }.font(.system(size: 11)).padding(9).background(Color.orange.opacity(0.18))
            }
            if store.isPrivate { Text("PRIVATE WINDOW · History is not saved. Downloads stay on disk.").font(.system(size: 10)).foregroundStyle(.white).frame(maxWidth: .infinity).padding(6).background(.indigo) }
            if let web = store.currentView, let listing = store.extensionMarketplaceListing(for: web),
               let profile = store.profileID(for: web) {
                let action = ExtensionMarketplaceAction(listing: listing, records: store.extensionRecords(profileID: profile))
                marketplaceBar(action.title) { store.requestExtensionMarketplaceReview(listing, from: web) }
            } else if let listing = store.chromiumMarketplaceListing {
                marketplaceBar("View in Alcove…") { store.requestChromiumMarketplaceReview(listing) }
            }
            if store.findVisible { FindBar(store: store) }
            if let progress = store.primaryLoadingProgress { ProgressView(value: progress).progressViewStyle(.linear).tint(.purple).frame(height: 2) }
            if let layout = store.splitLayout {
                splitControls(layout)
                splitContent(layout)
            } else { pane(store.selectedID) }
        }.background(theme.isDark ? Color(red: 0.095, green: 0.09, blue: 0.12) : .white)
            .clipShape(RoundedRectangle(cornerRadius: appearance.cornerRadius))
    }
    private func marketplaceBar(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Label("Chrome Web Store", systemImage: "storefront").font(.system(size: 11, weight: .medium))
            Spacer(minLength: 8)
            Button(title, action: action).controlSize(.small).buttonStyle(.borderedProminent)
                .accessibilityIdentifier("AlcoveMarketplaceAction")
        }.padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(theme.ink).background { theme.surface }
    }
    private func splitControls(_ layout: BrowserSplitLayout) -> some View {
        let candidates = store.availableSplitTabs
        return HStack {
            Spacer()
            Menu {
                Menu("Add Pane") {
                    ForEach(candidates, id: \.self) { id in
                        if let tab = store.tab(id) { Button(tab.title) { store.openInSplit(id) } }
                    }
                }.disabled(layout.tabIDs.count >= BrowserSplitLayout.maximumPanes || candidates.isEmpty)
                Button(layout.axis == .columns ? "Stack Panes" : "Arrange Side by Side") { store.flipSplit() }
                if let focused = store.focusedID { Button("Remove Focused Pane") { store.removeFromSplit(focused) } }
                Button("Separate Split View") { store.separateSplit() }
            } label: {
                Label("Split Controls", systemImage: layout.axis == .columns ? "rectangle.split.2x1" : "rectangle.split.1x2")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Split Controls")
        }
        .padding(.horizontal, 9).frame(height: 28)
        .foregroundStyle(theme.ink).background { theme.surface }
    }

    private func splitContent(_ layout: BrowserSplitLayout) -> some View {
        GeometryReader { geometry in
            NativeBrowserSplit(layout: layout, size: geometry.size, onResize: store.rememberSplitPaneSizes) { id in
                pane(id).foregroundStyle(theme.ink)
            }
        }
    }
    private var popupControls: some View {
        let address = store.currentView?.url?.absoluteString ?? store.selectedTab?.url ?? ""
        let tabs = store.extensionPopupTabs
        return HStack(spacing: 8) {
            Color.clear.frame(width: max(0, chrome.leadingEdge - 14)).allowsHitTesting(false)
            Button { store.showCommand() } label: {
                Text(address.isEmpty ? "Search or Enter URL" : address)
                    .font(.system(size: 12 * appearance.textScale)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).accessibilityLabel("Website Address").accessibilityValue(address)
            if tabs.count > 1 || (!tabs.isEmpty && store.focusedID == nil) {
                Menu {
                    ForEach(tabs) { tab in
                        Button(tab.title) { store.selectExtensionPopupTab(tab.id) }
                    }
                } label: { Label("Tabs", systemImage: "square.on.square").labelStyle(.iconOnly) }
                    .fixedSize().accessibilityLabel("Switch Tabs")
            }
        }.padding(.horizontal, 8).frame(height: max(34, chrome.height))
            .background { theme.surface }.background(NativeChromeReader(chrome: chrome))
    }
    @ViewBuilder private func pane(_ id: UUID?) -> some View {
        let presentation = id.flatMap { store.windowGroup?.presentation(tabID: $0, in: store) }
        if let id, let profile = store.profileID(for: id), store.profileUnavailable(profile) {
            VStack(spacing: 12) { if store.metadataWriter.clearingProfileID == profile { ProgressView(); Text("Clearing this profile’s website data…") } else { Text("This profile is unavailable. Unlock local data or finish its pending operation.") } }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else if let id, let group = store.windowGroup,
                let presentation, presentation.canBringHere {
            VStack(spacing: 14) {
                Text(presentation == .pooled ? "This tab is open in the background" : "This tab is open in another window").font(.headline)
                HStack {
                    Button("Bring Tab Here") { store.select(id) }
                    if case .elsewhere = presentation {
                        Button("Go to Window") { group.revealPresenter(tabID: id, from: store) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else if let id, let tab = store.tab(id), EaselRoute.isNative(tab.url) {
            EaselPane(store: store, tabID: id).id(EaselPaneIdentity(tabID: id, profileID: store.profileID(for: id), easelID: EaselRoute.parse(tab.url)?.id))
        }
        else if let id, let tab = store.tab(id), !tab.url.isEmpty, store.pageEngine == .chromium {
            if let page = store.pagePresentation(forTabID:id) { NativePagePane(presentation:page).id(id) }
            else { Text("This page is unavailable.").foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity) }
        }
        else if let id, let tab = store.tab(id), !tab.url.isEmpty,
                let webView = store.primaryPageView(for: id) {
            primaryWebPane(webView, tabID: id).id(id)
        }
        else {
            BrowserStartView(theme: theme, textScale: appearance.textScale, isPrivate: store.isPrivate) {
                if let id { store.focusPane(id) }
                store.showCommand()
            }
        }
    }

    private func primaryWebPane(_ web: WKWebView, tabID: UUID) -> WebPane {
        let pane = WebPane(webView: web, store: store, splitDestination: store.splitDropTarget(tabID),
                           splitAccent: NSColor(theme.accent))
#if ALCOVE_SIDEBAR_PERSISTENT_INSETS
        if let sidebarPersistentInsets, sidebarPersistentInsets.matches(store: store, tabID: tabID, web: web) {
            var configured = pane
            configured.sidebarPersistentInsets = (sidebarPersistentInsets, pagePadding, sidebarWidth)
            return configured
        }
#endif
        return pane
    }
}

struct PinnedAddressButton: View {
    let store: BrowserStore
    let tabID: UUID
    let accent: Color

    var body: some View {
        Button {
            let keeping = NSApp.currentEvent?.modifierFlags.contains(.command) == true
            store.requestReturnToPinnedAddress(tabID, keepingCurrentPage: keeping)
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent)
        .accessibilityLabel("Back to Pinned URL")
        .help("Back to Pinned URL. Command-click to keep the current page.")
    }
}

struct PinnedAddressMenu: View {
    let store: BrowserStore
    let tabID: UUID
    let actions: BrowserStore.PinnedAddressActions

    var body: some View {
        if actions.canEdit {
            Menu("Pinned URL") {
                Button("Edit Pinned URL…") { store.requestPinnedAddressEdit(tabID) }
                Button("Use Current URL as Pinned URL") { store.requestUseCurrentAddressAsPinned(tabID) }
                    .disabled(!actions.canUseCurrent)
            }
        }
        if actions.canReturn {
            Button("Back to Pinned URL") { store.requestReturnToPinnedAddress(tabID) }
            Button("Back to Pinned URL and Keep Current Page") {
                store.requestReturnToPinnedAddress(tabID, keepingCurrentPage: true)
            }.disabled(!actions.canKeepCurrent)
        }
    }
}

struct SidebarTabRow: View {
    let tab: BrowserCore.Tab
    let spaceID: UUID
    @ObservedObject var store: BrowserStore
    let theme: AppearanceTheme
    let appearance: AppearanceSettings
    let motion: Animation?
    @State private var hovered = false
    @State private var rowWidth: CGFloat = 0
    @State private var splitHover: SidebarSplitHover?
    @State private var rename: SidebarTabRename?
    @State private var renameText = ""
    @StateObject private var extensionMenuAnchor=ExtensionTabMenuAnchor()

    // Keep the title and close target in their usual positions. At minimum
    // width a separate trailing split symbol used 20 points of the title.
    @ViewBuilder private func splitMark(_ split: BrowserSplitLayout?) -> some View {
        if let split {
            Image(systemName: split.axis == .columns ? "rectangle.split.2x1" : "rectangle.split.1x2")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(theme.ink)
                .frame(width: 12, height: 10)
                .background(theme.background, in: RoundedRectangle(cornerRadius: 3))
                .offset(x: 5, y: 4)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    var body: some View {
        let split = store.splitGroup(containing: tab.id)
        let hasSplitPane = store.splitLayout?.tabIDs.contains(tab.id) == true
        let fullSplit = store.visiblePaneIDs.count >= BrowserSplitLayout.maximumPanes
        let actions = store.pinnedAddressActions(forLocalTab: tab, in: spaceID)
        let canReturn = tab.homeURL != tab.url && actions.canReturn
        return HStack(spacing: 7) {
            if let rename {
                HStack(spacing: 7) {
                    SiteBadge(url: tab.homeURL ?? tab.url, image: appearance.showFavicons ? store.siteIcons[tab.id] : nil)
                    FocusedInput(text: $renameText, placeholder: "Tab name", size: 12 * appearance.textScale,
                                 selectAll: true, onSubmit: { saveRename(rename) }, onCancel: { self.rename = nil },
                                 onEndEditing: { if self.rename?.id == rename.id { self.rename = nil } })
                        .frame(height: max(18, appearance.rowHeight - 8))
                }.padding(.trailing, 6)
            } else {
                HStack(spacing: 7) {
                    if canReturn {
                        PinnedAddressButton(store: store, tabID: tab.id, accent: theme.accent)
                            .overlay(alignment: .bottomTrailing) { splitMark(split) }
                            .onDrag { store.beginSidebarTabDrag(tab.id) }
                    }
                    Button { store.select(tab.id) } label: {
                        HStack(spacing: 7) {
                            if !canReturn {
                                SiteBadge(url: tab.homeURL ?? tab.url, image: appearance.showFavicons ? store.siteIcons[tab.id] : nil)
                                    .overlay(alignment: .bottomTrailing) { splitMark(split) }
                            }
                            Text(tab.sidebarTitle)
                                .font(.system(size: 12 * appearance.textScale, weight: store.focusedID == tab.id ? .semibold : .medium)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help(tab.sidebarTitle)
                        .accessibilityHint(split == nil ? "" : "Opens this page in its split group")
                        .simultaneousGesture(TapGesture(count: 2).onEnded { startRename() })
                        .onDrag { store.beginSidebarTabDrag(tab.id) }
                }
            }
            SidebarTabAudioButton(store:store,tabID:tab.id)
            Button { store.close(tab.id) } label: { Image(systemName: "xmark").font(.system(size: 9)).frame(width: 18, height: 22) }.buttonStyle(.plain).opacity(hovered || appearance.alwaysShowCloseButtons ? 0.65 : 0).help(tab.pinned ? "Close page and keep pin" : "Close tab").accessibilityLabel(tab.pinned ? "Close pinned page" : "Close tab")
        }.padding(.horizontal, 10).frame(height: appearance.rowHeight)
        .background(store.focusedID == tab.id ? theme.selected : (hovered || hasSplitPane ? theme.tile : .clear),
                    in: RoundedRectangle(cornerRadius: appearance.cornerRadius))
        .onHover { hovered = $0 }.animation(motion, value: hovered)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .overlay(alignment: splitHover?.edge == .left ? .leading : .trailing) {
            if splitHover?.valid == true {
                Capsule().fill(theme.accent).frame(width: 3).padding(.vertical, 4)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onDrop(of: SidebarTabDrag.dropTypes, delegate: TabDrop(store: store, section: tab.pinned ? .pinned : .today,
                                                               before: tab.id, folder: tab.folder, rowWidth: rowWidth, hover: $splitHover))
        .background(ExtensionTabAnchorReader(anchor:extensionMenuAnchor))
        .contextMenu {
            PinnedAddressMenu(store: store, tabID: tab.id, actions: actions)
            Button("Rename Tab") { startRename() }.disabled(!store.canModifyLocalMetadata || tab.url.isEmpty)
            LocalTitleRestoreAction(store: store, tabID: tab.id)
            if tab.customTitle != nil {
                Button("Restore Tab Name") { store.restoreSidebarTabName(tab.id) }.disabled(!store.canModifyLocalMetadata)
            }
            SidebarTabAudioMenu(store:store,tabID:tab.id)
            Button("Duplicate Tab") { store.duplicateSidebarTab(tab.id) }.disabled(!store.canDuplicateSidebarTab(tab.id))
            Button(tab.pinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab.id) }.disabled(!store.canModifyLocalMetadata)
            Button("Add to Favorites") { store.toggleFavorite(tab.id) }.disabled(!store.canModifyLocalMetadata)
            TabFolderDestinations(store: store, tabID: tab.id, spaceID: store.space.id)
            if split != nil {
                Button("Remove from Split View") { store.removeFromSplit(tab.id) }
            }
            if !hasSplitPane && tab.id != store.selectedID && !tab.url.isEmpty {
                Button("Open in Split View") { store.openInSplit(tab.id) }.disabled(fullSplit)
                Menu("Place in Split View") {
                    ForEach(BrowserSplitEdge.allCases) { edge in
                        Button(edge.title) { store.openInSplit(tab.id, at: edge) }
                    }
                }.disabled(fullSplit)
            }
            Menu("Move to Space") {
                ForEach(store.session.spaces.filter { $0.id != store.space.id }) { s in
                    Button(store.isPrivate ? s.name : "\(s.name) · \(store.profiles.first(where: { $0.id == s.effectiveProfileID })?.name ?? "Profile")") { store.requestMoveTab(tab.id, to: s.id) }
                        .disabled(!store.canModifyLocalMetadata || store.profileDataOperationInProgress || (!store.isPrivate && store.profileUnavailable(s.effectiveProfileID)))
                }
            }.disabled(!store.canModifyLocalMetadata || store.profileDataOperationInProgress)
            if store.extensionHosting != nil {Button("Extension Actions…") {extensionMenuAnchor.show(store:store,tabID:tab.id)}}
            Divider()
            Button(tab.pinned ? "Remove from Sidebar" : "Close Tab") { if tab.pinned { store.removeFromSidebar(tab.id) } else { store.close(tab.id) } }.disabled(tab.pinned && !store.canModifyLocalMetadata)
        }
    }

    private func startRename() {
        guard let snapshot = try? store.beginSidebarRename(tab.id) else { return }
        renameText = snapshot.displayedName
        rename = snapshot
    }

    private func saveRename(_ snapshot: SidebarTabRename) {
        do {
            try store.renameSidebarTab(snapshot, to: renameText)
            rename = nil
        } catch { store.message = error.localizedDescription }
    }
}

@MainActor struct CommandResult: Identifiable {
    let id: String
    let title: String
    let icon: String
    let run: @MainActor () -> Void
}

@MainActor struct CommandPanel: View {
    @ObservedObject var store: BrowserStore
    var availableHeight: CGFloat = 480
    @State private var resultIndex = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static func options(for store: BrowserStore) -> [CommandResult] {
        let query = store.command.trimmingCharacters(in: .whitespacesAndNewlines)
        if let site = store.commandSiteSearch {
            return [CommandResult(id: "search", title: query.isEmpty ? "Enter a query to search \(site.name)" : "Search \(site.name) for “\(query)”", icon: "magnifyingglass", run: { store.submitCommandInput() })]
        }
        var results: [CommandResult] = []
        if query.count > 1 {
            for command in store.availableCommands where command.matches(query) {
                results.append(CommandResult(id: command.rawValue, title: command.title, icon: "command", run: { store.runCommand(command) }))
            }
            if store.commandOpensNewTab || !query.contains("://") {
                for tab in store.profileTabs.filter({ !$0.url.isEmpty && ($0.sidebarTitle.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)) }).prefix(5) {
                    let quick = store.quickPage(tab.id) != nil
                    results.append(CommandResult(id: tab.id.uuidString, title: "\(quick ? "Quick Browse" : "Switch to") \(tab.sidebarTitle)", icon: quick ? "arrow.up.forward.square" : "rectangle.on.rectangle", run: { store.selectAny(tab.id); store.dismissCommand() }))
                }
            }
        }
        results.append(CommandResult(id: "search", title: query.isEmpty ? "Search the web or enter a URL" : query, icon: "magnifyingglass", run: { store.submitCommandInput() }))
        for site in store.siteSearchCatalog.matches(query).prefix(5) {
            results.append(CommandResult(id: "site-search-" + site.id.uuidString, title: "Search \(site.name) · \(site.keyword)", icon: "globe", run: { _ = store.activateCommandSiteSearch(site) }))
        }
        return results
    }
    private var results: [CommandResult] { Self.options(for: store) }
    private var scale: Double { store.appearance.textScale }
    private var rowHeight: CGFloat { max(38, 42 * scale) }
    private var scrollHeight: CGFloat { min(CGFloat(results.count) * rowHeight, max(80, min(320, availableHeight - max(130, 140 * scale)))) }
    private var motion: Animation? { reduceMotion || !store.appearance.animationsEnabled ? nil : .easeInOut(duration: 0.14) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let site = store.commandSiteSearch {
                    SiteSearchPill(site: site, scale: scale, fill: store.activeTheme.selected) { store.leaveCommandSiteSearch(restoreKeyword: false) }
                } else { Image(systemName: "magnifyingglass").opacity(0.4) }
                FocusedInput(text: $store.command, placeholder: store.commandSiteSearch.map { "Search \($0.name)" } ?? "Search or Enter URL…", size: 20 * scale, selectAll: true, focusRequest: store.commandFocusRequest,
                             onSubmit: submit, onCancel: { store.dismissCommand() },
                             onMove: { delta in resultIndex = min(results.count - 1, max(0, resultIndex + delta)) },
                             onTab: { store.activatePreferredCommandSiteSearch() }, onEmptyDelete: { store.deleteEmptyCommandSiteSearch() })
                    .frame(minWidth: 80, maxWidth: .infinity).frame(height: max(30, 32 * scale))
                if store.commandSiteSearch == nil, let site = store.siteSearchCatalog.preferredMatch(store.command) {
                    Text("⇥").font(.system(size: 12 * scale)).opacity(0.5).help("Press Tab to search \(site.name)").accessibilityLabel("Press Tab to search \(site.name)")
                }
            }.padding(20)
            Divider().opacity(0.4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                            Button(action: result.run) { HStack(spacing: 12) {
                                Image(systemName: result.icon).opacity(0.6).frame(width: 16)
                                Text(result.title).lineLimit(1); Spacer()
                                if index == resultIndex { Text("↵").opacity(0.4) }
                            }.font(.system(size: 13 * scale)).padding(.horizontal, 18).frame(height: rowHeight).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).background(resultIndex == index ? store.activeTheme.selected : .clear) }
                                .buttonStyle(.plain).id(result.id)
                        }
                    }
                }.frame(height: scrollHeight)
                .onChange(of: resultIndex) { _, index in
                    guard results.indices.contains(index) else { return }
                    withAnimation(motion) { proxy.scrollTo(results[index].id, anchor: .center) }
                }
            }
            if let error = store.commandError {
                Text(error).font(.system(size: 11 * scale)).foregroundStyle(.red).lineLimit(2).padding(.horizontal, 18).padding(.vertical, 10)
            }
        }.foregroundStyle(store.activeTheme.ink)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: store.appearance.cornerRadius + 4))
            .overlay(RoundedRectangle(cornerRadius: store.appearance.cornerRadius + 4).stroke(.white.opacity(0.08)))
            .shadow(color: .black.opacity(0.3), radius: 35, y: 15)
            .preferredColorScheme(store.activeTheme.isDark ? .dark : .light)
            .onChange(of: store.command) { _, _ in
                resultIndex = 0
                if store.commandError != nil { store.commandError = nil }
            }
            .onChange(of: store.commandSiteSearch?.id) { _, _ in resultIndex = 0 }
            .animation(motion, value: store.commandSiteSearch?.id)
    }
    private func submit() { let options = results; options[min(resultIndex, options.count - 1)].run() }
}
