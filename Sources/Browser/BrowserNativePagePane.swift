import AppKit
import BrowserCore
import SwiftUI

/// Owns only its presented page, never Chrome's window/content/delegate.
@MainActor final class NativePageHost: NSView, BrowserPageHandoffHost {
    static let permissionPresentationChanged = Notification.Name("Alcove.NativePermissionPresentationChanged")
    /// Verify the actual mount without refreshing it or repairing presentation.
    /// A selected tab is insufficient when SwiftUI shows a placeholder instead.
    static func isPresentedForPermission(_ view:NSView,identity:BrowserPagePresentationIdentity,window:NSWindow) -> Bool {
        guard !EngineNativeEvents.isDelivering, let mount = mounts[ObjectIdentifier(view)],
              let host = mount.host, mount.view === view, !host.updating,
              host.mountedView === view, view.superview === host, host.cachedIdentity == identity,
              host.presentation?.identity == identity, host.cachedWindow === window, host.requiresWindow,
              host.window === window, view.window === window, window.isVisible, !window.isMiniaturized,
              !host.isHiddenOrHasHiddenAncestor, !view.isHiddenOrHasHiddenAncestor,
              !host.visibleRect.intersection(host.bounds).isEmpty, !view.visibleRect.intersection(view.bounds).isEmpty else { return false }
        var ancestor: NSView? = view
        while let current = ancestor { if current.alphaValue <= 0 { return false }; ancestor = current.superview }
        return mounts[ObjectIdentifier(view)]?.host === host && host.mountedView === view &&
            view.superview === host && host.cachedIdentity == identity && host.window === window
    }
    /// Inspector controls remain usable when Chromium deliberately gives the
    /// inspected page an empty rectangle and displays only its developer UI.
    /// This is a UI command check, never a grant of website permission.
    static func isPresentedForDeveloperTools(_ view:NSView,identity:BrowserPagePresentationIdentity,window:NSWindow)->Bool {
        if isPresentedForPermission(view,identity:identity,window:window){return true}
        guard !EngineNativeEvents.isDelivering,let mount=mounts[ObjectIdentifier(view)],
              let host=mount.host,mount.view === view,!host.updating,host.mountedView === view,
              view.superview === host,host.cachedIdentity==identity,host.presentation?.identity==identity,
              host.cachedWindow === window,host.requiresWindow,host.window === window,view.window === window,
              window.isVisible,!window.isMiniaturized,!host.isHiddenOrHasHiddenAncestor,
              !host.visibleRect.intersection(host.bounds).isEmpty,
              let tools=host.developerTools,tools.view.superview === host,tools.view.window === window,
              !tools.view.isHiddenOrHasHiddenAncestor,!tools.view.visibleRect.intersection(tools.view.bounds).isEmpty else{return false}
        var ancestor:NSView?=host
        while let current=ancestor{if current.alphaValue<=0{return false};ancestor=current.superview}
        return mounts[ObjectIdentifier(view)]?.host === host && host.mountedView === view &&
            host.developerTools === tools && tools.view.superview === host && host.cachedIdentity==identity
    }
    @MainActor final class PermissionLease {
        let isCurrent:@MainActor()->Bool
        init(isCurrent:@escaping @MainActor()->Bool){self.isCurrent=isCurrent}
    }
    /// Safe during engine delivery: inspect only the Swift-owned mount registry.
    /// A deferred lookup must never replace the generation captured here.
    static func cachedPermissionLease(identity:BrowserPagePresentationIdentity,window:NSWindow)->PermissionLease? {
        var original:(NativePageHost,NSView)?
        for mount in mounts.values {
            guard let host=mount.host,let view=mount.view,!host.updating,
                  host.mountedView === view,host.cachedIdentity==identity,
                  host.presentation?.identity==identity,host.cachedWindow === window,
                  host.requiresWindow,host.ownerID != nil else{continue}
            guard case nil=original else{return nil}
            original=(host,view)
        }
        guard let(host,view)=original else{return nil}
        return permissionLease(view:view,host:host,identity:identity,window:window)
    }
    static func permissionLease(_ view:NSView,identity:BrowserPagePresentationIdentity,window:NSWindow)->PermissionLease? {
        guard isPresentedForPermission(view,identity:identity,window:window) else{return nil}
        guard let host=mounts[ObjectIdentifier(view)]?.host else{return nil}
        return permissionLease(view:view,host:host,identity:identity,window:window)
    }
    private static func permissionLease(view:NSView,host:NativePageHost,identity:BrowserPagePresentationIdentity,window:NSWindow)->PermissionLease {
        let generation=host.permissionGeneration
        return PermissionLease(isCurrent:{[weak host,weak view,weak window] in
            guard let host,let view,let window else{return false}
            // Pure stored identity: all reentrant native and UI checks must
            // precede this final original-mount capability check.
            return host.permissionGeneration==generation && !host.updating &&
                mounts[ObjectIdentifier(view)]?.host === host && mounts[ObjectIdentifier(view)]?.view === view &&
                host.mountedView === view && host.cachedIdentity==identity && host.cachedWindow === window && host.requiresWindow
        })
    }
    @MainActor private final class PermissionProbe:NSView {
        weak var host:NativePageHost?
        init(host:NativePageHost){self.host=host;super.init(frame:.zero);setAccessibilityElement(false)}
        required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
        private func changed(){guard let host else{return};host.permissionGeneration=UUID();host.permissionPresentationDidChange()}
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();changed()}
        override func viewDidMoveToSuperview(){super.viewDidMoveToSuperview();changed()}
        override func viewDidHide(){super.viewDidHide();changed()}
        override func viewDidUnhide(){super.viewDidUnhide();changed()}
        override func hitTest(_ point:NSPoint)->NSView?{nil}
    }
    private var permissionGeneration=UUID()
    private var permissionProbe:PermissionProbe?
    private func permissionPresentationDidChange() {
        NotificationCenter.default.post(name:Self.permissionPresentationChanged,object:self)
    }
    private struct Mount { weak var host: NativePageHost?; weak var view: NSView? }
    private static var mounts: [ObjectIdentifier:Mount] = [:]
    private weak var mountedView: NSView?
    private var developerTools:BrowserNativeDeveloperToolsPresentation?
    private var fittingDeveloperTools=false
    private var developerToolsLayoutScheduled=false
    private func scheduleDeveloperToolsLayout() {
        guard !developerToolsLayoutScheduled else{return}
        developerToolsLayoutScheduled=true
        EngineNativeEvents.scheduleAfterDelivery{[weak self] in
            guard let self else{return};self.developerToolsLayoutScheduled=false
            self.layout()
        }
    }
    private func detachDeveloperTools() {
        let previous=developerTools;developerTools=nil
        if previous?.view.superview === self{previous?.view.removeFromSuperview()}
    }
    private var presentation: BrowserPagePresentation?
    private var ownerID: UUID?
    private var intent: UInt64 = 0
    private var updating = false
    private var cachedIdentity: BrowserPagePresentationIdentity?
    private var cachedVersion: UInt64?
    private weak var cachedWindow: NSWindow?
    private var requiresWindow = false

    @discardableResult func bind(_ presentation:BrowserPagePresentation,ownerID:UUID) -> Bool {
        if self.ownerID != ownerID{permissionGeneration=UUID()}
        self.presentation = presentation; self.ownerID = ownerID; intent &+= 1
        return refresh()
    }
    func unbind(ownerID:UUID) {
        guard self.ownerID == ownerID else { return }
        intent &+= 1; self.ownerID = nil; presentation = nil; clearOwnedContent()
    }
    private func clearOwnedContent() {
        let changed = cachedIdentity != nil || mountedView != nil
        detachDeveloperTools()
        if changed{permissionGeneration=UUID()};permissionProbe?.removeFromSuperview();permissionProbe=nil
        defer { if changed { permissionPresentationDidChange() } }
        cachedIdentity = nil; cachedVersion = nil; cachedWindow = nil; requiresWindow = false
        guard let view = mountedView else { return }; mountedView = nil
        let key = ObjectIdentifier(view)
        if Self.mounts[key]?.host === self { Self.mounts.removeValue(forKey:key) }
        if view.superview === self { view.removeFromSuperview() }
    }
    private func releaseRevoked(_ view:NSView) -> Bool {
        let original = intent
        guard mountedView === view, presentation?.nativeView !== view, intent == original else { return false }
        clearOwnedContent(); return true
    }
    func permitsNativeHandoff(_ view:NSView,binding:StoredPageBinding) -> Bool {
        !updating && mountedView === view && view.superview === self &&
        cachedIdentity?.binding == binding && presentation?.binding == binding &&
        Self.mounts[ObjectIdentifier(view)]?.host === self
    }
    private func canMount(_ page:BrowserBoundPagePresentation) -> Bool {
        guard page.view !== self, !isDescendant(of:page.view) else { return false }
        if let expected = page.window, window !== expected { return false }
        if let parent = page.view.superview, parent !== self {
            if parent is NativePageHost { return false }
            guard let expected = page.window, page.view.window === expected, page.initialParent === parent else { return false }
        }
        return true
    }
    @discardableResult private func refresh() -> Bool {
        // A dock callback can advance the presentation version before AppKit
        // requests layout. Never resolve the native source on that stack.
        guard !EngineNativeEvents.isDelivering else{scheduleDeveloperToolsLayout();return false}
        guard !updating else { return false }
        updating = true
        let original = intent
        defer { updating = false; if intent != original { _ = refresh() } }
        if let presentation, let version = cachedVersion, cachedIdentity == presentation.identity,
           let view = mountedView, view.superview === self,
           !requiresWindow || (cachedWindow != nil && window === cachedWindow), presentation.isCurrent(version:version) {
            fitContent()
            if intent == original, presentation.isCurrent(version:version) { return true }
        }
        Self.mounts = Self.mounts.filter { $0.value.host != nil && $0.value.view != nil }
        guard let presentation, let snapshot = presentation.resolveSnapshot(), intent == original else {
            if intent == original { clearOwnedContent() }; return false
        }
        let page = snapshot.page
        let view = page.view, key = ObjectIdentifier(view)
        if let previous = Self.mounts[key]?.host, previous !== self {
            guard previous.releaseRevoked(view), intent == original, Self.mounts[key]?.host == nil else { clearOwnedContent(); return false }
        }
        guard canMount(page), intent == original else { clearOwnedContent(); return false }
        if mountedView === view, view.superview === self {
            cache(presentation,snapshot:snapshot); fitContent()
            return intent == original && presentation.isCurrent(version:snapshot.version)
        }
        clearOwnedContent()
        guard intent == original, let currentSnapshot = presentation.resolveSnapshot(), currentSnapshot.version == snapshot.version,
              case let current = currentSnapshot.page, current.binding == page.binding,
              current.view === view, canMount(current), intent == original,
              Self.mounts[key]?.host == nil || Self.mounts[key]?.host === self else { return false }
        Self.mounts[key] = Mount(host:self,view:view); mountedView = view
        view.translatesAutoresizingMaskIntoConstraints = true; view.autoresizingMask = [.width,.height]
        addSubview(view)
        let probe=PermissionProbe(host:self);view.addSubview(probe);permissionProbe=probe
        guard intent == original, mountedView === view, view.superview === self,
              presentation.isCurrent(version:snapshot.version), intent == original else {
            if intent == original { clearOwnedContent() }; return false
        }
        cache(presentation,snapshot:snapshot); fitContent()
        // A native frame setter can retire its page synchronously. Remove that
        // failed mount only while this request still owns it.
        let accepted = intent == original && presentation.isCurrent(version:snapshot.version) && intent == original
        if !accepted, intent == original { clearOwnedContent() }
        return accepted
    }
    private func cache(_ presentation:BrowserPagePresentation,snapshot:(page:BrowserBoundPagePresentation,version:UInt64)) {
        let changed = cachedIdentity != presentation.identity || cachedWindow !== snapshot.page.window || cachedVersion != snapshot.version
        if developerTools?.view !== snapshot.page.developerTools?.view{detachDeveloperTools()}
        developerTools=snapshot.page.developerTools
        cachedIdentity = presentation.identity; cachedVersion = snapshot.version
        cachedWindow = snapshot.page.window; requiresWindow = snapshot.page.window != nil
        if changed {permissionGeneration=UUID();permissionPresentationDidChange() }
    }
    private func fitContent() {
        guard !fittingDeveloperTools,let view=mountedView,view.superview === self else{return}
        guard !EngineNativeEvents.isDelivering else {
            scheduleDeveloperToolsLayout()
            return
        }
        fittingDeveloperTools=true;defer{fittingDeveloperTools=false}
        let original=intent
        if let tools=developerTools,
           tools.view !== view,tools.view !== self,!isDescendant(of:tools.view),
           tools.view.window == nil || tools.view.window === window,
           tools.view.superview == nil || tools.view.superview === self || tools.view.superview === tools.initialParent,
           let raw=tools.layout(bounds.size),
           let frames=BrowserDeveloperToolsGeometry.frames(page:raw.page,tools:raw.tools,in:bounds,flipped:isFlipped),
           original==intent,developerTools === tools,mountedView === view,view.superview === self,
           tools.view.window == nil || tools.view.window === window,
           tools.view.superview == nil || tools.view.superview === self || tools.view.superview === tools.initialParent,
           let version=cachedVersion,presentation?.isCurrent(version:version)==true {
            if tools.view.superview !== self {
                tools.view.translatesAutoresizingMaskIntoConstraints=true;tools.view.autoresizingMask=[]
                // Chromium's ContentsContainerView puts DevTools behind the
                // inspected page, with a full-container native viewport.
                addSubview(tools.view,positioned:.below,relativeTo:view)
            }
            guard original==intent,developerTools === tools,view.superview === self,tools.view.superview === self else{return}
            if view.frame != frames.page{view.frame=frames.page}
            guard original==intent,developerTools === tools,view.superview === self,tools.view.superview === self else{return}
            if tools.view.frame != frames.tools{tools.view.frame=frames.tools}
            return
        }
        if let tools=developerTools,tools.view.superview === self{tools.view.removeFromSuperview()}
        if original==intent,view.superview === self,view.frame != bounds{view.frame=bounds}
    }
    override func layout() { super.layout(); _ = refresh(); fitContent(); permissionPresentationDidChange() }
    override func viewDidMoveToWindow() { permissionGeneration=UUID();super.viewDidMoveToWindow(); _ = refresh(); permissionPresentationDidChange() }
    override func viewDidMoveToSuperview() { permissionGeneration=UUID();super.viewDidMoveToSuperview(); permissionPresentationDidChange() }
    override func viewDidHide() { permissionGeneration=UUID();super.viewDidHide(); permissionPresentationDidChange() }
    override func viewDidUnhide() { permissionGeneration=UUID();super.viewDidUnhide(); permissionPresentationDidChange() }
    override func hitTest(_ point:NSPoint) -> NSView? { guard refresh() else { return nil }; return super.hitTest(point) }
    override var safeAreaInsets: NSEdgeInsets { .init(top:0,left:0,bottom:0,right:0) }
}

@MainActor struct NativePagePane: NSViewRepresentable {
    let presentation: BrowserPagePresentation
    final class Coordinator { let id = UUID() }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> NativePageHost {
        let host = NativePageHost(); host.bind(presentation,ownerID:context.coordinator.id); return host
    }
    func updateNSView(_ host:NativePageHost,context:Context) { host.bind(presentation,ownerID:context.coordinator.id) }
    static func dismantleNSView(_ host:NativePageHost,coordinator:Coordinator) { host.unbind(ownerID:coordinator.id) }
}
