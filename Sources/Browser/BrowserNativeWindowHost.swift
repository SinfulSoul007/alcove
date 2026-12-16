import AppKit
import SwiftUI
import Combine

 enum BrowserNativeRootError: Error { case wrongEngine, wrongOwner, unavailable, busy }

/// Owns one UI subtree inside the engine's host; never its window delegate/content.
@MainActor final class BrowserNativeWindowHost {
    private struct Entry { weak var root: BrowserNativeWindowHost? }
    private static var containers: [ObjectIdentifier:Entry] = [:]
    private static var stores: [ObjectIdentifier:Entry] = [:]
    let ownerID: UUID
    let store: BrowserStore
    let extensionSidePanel=BrowserNativeExtensionSidePanelModel()
    private weak var window: NSWindow?
    private weak var container: NSView?
    private var mountingView: NativeRootMountView?
    private(set) var extensionShortcutAnchor:NSView?
    private(set) var hostingView: NSHostingView<AnyView>?
    private var closeObservation: (any NSObjectProtocol)?
    private var subscription: AnyCancellable?
    private var invalidated = false
    private var layingOut = false
    private let chrome = NativeWindowChrome()

    private final class ExtensionShortcutAnchor:NSView {
        override func hitTest(_ point:NSPoint)->NSView?{nil}
    }
    private final class NativeRootMountView: NSView {
        var changed: (@MainActor () -> Void)?
        override func layout() { super.layout(); changed?() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); changed?() }
        override var safeAreaInsets: NSEdgeInsets { .init(top:0,left:0,bottom:0,right:0) }
    }
    private var reservationIsLive: Bool {
        !invalidated && window != nil && container != nil
    }
    static func currentOwner(for store:BrowserStore) -> UUID? {
        guard let root = stores[ObjectIdentifier(store)]?.root, root.store === store, root.reservationIsLive else { return nil }
        return root.ownerID
    }
    static func extensionSidePanel(for store:BrowserStore)->BrowserNativeExtensionSidePanelModel? {
        guard let root=stores[ObjectIdentifier(store)]?.root,root.store === store,root.isMounted else{return nil}
        return root.extensionSidePanel
    }
    var isMounted: Bool {
        guard reservationIsLive, store.acceptsNewRuntimeWork, let container, let window, container.window === window,
              let mountingView, mountingView.superview === container, hostingView?.superview === mountingView, extensionShortcutAnchor?.superview === mountingView else { return false }
        return Self.containers[ObjectIdentifier(container)]?.root === self && Self.stores[ObjectIdentifier(store)]?.root === self
    }
    init(window:NSWindow,container:NSView,ownerID:UUID,store:BrowserStore,updates:UpdateController) throws {
        guard store.pageEngine == .chromium else { throw BrowserNativeRootError.wrongEngine }
        guard store.acceptsNewRuntimeWork, container.window === window, store.views.isEmpty, store.peekPages.isEmpty,
              store.privateDataStore == nil, store.privateUserContentController == nil, store.namedDataStores.isEmpty,
              store.extensionHosting == nil else { throw BrowserNativeRootError.unavailable }
        guard store.pageSourceOwnerID.map({ $0 == ownerID }) ?? true else { throw BrowserNativeRootError.wrongOwner }
        Self.containers = Self.containers.filter { $0.value.root?.reservationIsLive == true }
        Self.stores = Self.stores.filter { $0.value.root?.reservationIsLive == true }
        guard Self.containers[ObjectIdentifier(container)]?.root == nil, Self.stores[ObjectIdentifier(store)]?.root == nil else { throw BrowserNativeRootError.busy }
        self.window = window; self.container = container; self.ownerID = ownerID; self.store = store
        Self.containers[ObjectIdentifier(container)] = Entry(root:self); Self.stores[ObjectIdentifier(store)] = Entry(root:self)
        closeObservation = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:window,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unmount() }
        }
        subscription = store.objectWillChange.sink { [weak self] _ in Task { @MainActor [weak self] in self?.layout() } }
        let mounting = NativeRootMountView(frame:container.bounds)
        let hosting = NSHostingView(rootView:AnyView(BrowserUI(store:store,windowChrome:chrome,nativeExtensionSidePanel:extensionSidePanel).environmentObject(updates)))
        let anchor=ExtensionShortcutAnchor(frame:NSRect(x:max(0,mounting.bounds.maxX-24),y:max(0,mounting.bounds.maxY-24),width:1,height:1))
        anchor.setAccessibilityElement(false);anchor.autoresizingMask=[.minXMargin,.minYMargin]
        mountingView = mounting; hostingView = hosting;extensionShortcutAnchor=anchor
        mounting.autoresizingMask = [.width,.height]; mounting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = mounting.bounds; hosting.autoresizingMask = [.width,.height]
        hosting.safeAreaRegions = []; hosting.sizingOptions = []
        mounting.addSubview(hosting)
        mounting.addSubview(anchor,positioned:.above,relativeTo:hosting)
        mounting.changed = { [weak self] in self?.layout() }
        guard store.acceptsNewRuntimeWork, !invalidated, container.window === window,
              store.pageSourceOwnerID.map({ $0 == ownerID }) ?? true else { unmount(); throw BrowserNativeRootError.unavailable }
        container.addSubview(mounting)
        guard isMounted else { unmount(); throw BrowserNativeRootError.unavailable }
        layout()
    }
    func layout() {
        guard !layingOut, !invalidated else { return }
        layingOut = true; defer { layingOut = false }
        guard isMounted, let container, let mountingView, let hostingView,
              store.pageSourceOwnerID.map({ $0 == ownerID }) ?? true else { unmount(); return }
        if mountingView.frame != container.bounds { mountingView.frame = container.bounds }
        if hostingView.frame != mountingView.bounds { hostingView.frame = mountingView.bounds }
        if let anchor=extensionShortcutAnchor {
            let frame=NSRect(x:max(0,mountingView.bounds.maxX-24),y:max(0,mountingView.bounds.maxY-24),width:1,height:1)
            if anchor.frame != frame{anchor.frame=frame}
        }
    }
    func unmount() {
        guard !invalidated else { return }; invalidated = true
        extensionSidePanel.close()
        let anchor=extensionShortcutAnchor;extensionShortcutAnchor=nil
        if let anchor{store.nativeExtensionControls?.cancel(from:anchor)}
        anchor?.removeFromSuperview()
        subscription?.cancel(); subscription = nil
        if let closeObservation { NotificationCenter.default.removeObserver(closeObservation) }; closeObservation = nil
        if let container, Self.containers[ObjectIdentifier(container)]?.root === self { Self.containers.removeValue(forKey:ObjectIdentifier(container)) }
        if Self.stores[ObjectIdentifier(store)]?.root === self { Self.stores.removeValue(forKey:ObjectIdentifier(store)) }
        let previous = mountingView, hosting = hostingView; previous?.changed = nil
        mountingView = nil; hostingView = nil
        hosting?.removeFromSuperview(); previous?.removeFromSuperview(); chrome.detach()
    }
    deinit {
        subscription?.cancel()
        if let closeObservation { NotificationCenter.default.removeObserver(closeObservation) }
        let view = mountingView, hosting = hostingView, chrome = chrome,anchor=extensionShortcutAnchor,store=store
        Task { @MainActor in if let anchor{store.nativeExtensionControls?.cancel(from:anchor);anchor.removeFromSuperview()};hosting?.removeFromSuperview(); view?.removeFromSuperview(); chrome.detach() }
    }
}
