#if canImport(ArdiaCore)
import AppKit
import BrowserCore

/// One compact host in a real engine window, with a separate physical owner
/// in the normal metadata writer's existing page-source family.
@MainActor final class ChromiumQuickWindow: NSObject {
    enum EndReason { case nativeClosed, engineStopped }
    private enum Phase { case preparing, publishing, visible, abandoning, retired }

    let runtime: ChromiumWindowRuntime
    let profileID: UUID
    let pageID: UUID
    private let source: ChromiumStoredPages
    private let profileIsPresentable: @MainActor () -> Bool
    private let profileIsCurrent: @MainActor () -> Bool
    private let didRetire: @MainActor (ChromiumQuickWindow) -> Void
    private let attachmentID = UUID()
    private let pageHost = NativePageHost()
    private let address = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private var chrome: NSView?
    private var presentation: BrowserPagePresentation?
    private var binding: StoredPageBinding?
    private var sourceObservation: UUID?
    private var sessionObservation: UUID?
    private var phase = Phase.preparing
    var published: Bool { phase == .visible }
    var documentChanged: (@MainActor (BrowserPageMetadata) -> Void)?
    var addressAccepted: (@MainActor (URL) -> Void)?
    var ended: (@MainActor (ChromiumQuickWindow, EndReason) -> Void)?

    var window: NSWindow { runtime.window }
    var ownerID: UUID { runtime.session.pageBackendOwnerID }

    init(runtime:ChromiumWindowRuntime,source:ChromiumStoredPages,profileID:UUID,pageID:UUID,
         profileIsPresentable:@escaping @MainActor () -> Bool,
         profileIsCurrent:@escaping @MainActor () -> Bool,
         didRetire:@escaping @MainActor (ChromiumQuickWindow) -> Void) {
        self.runtime = runtime
        self.source = source
        self.profileID = profileID
        self.pageID = pageID
        self.profileIsPresentable = profileIsPresentable
        self.profileIsCurrent = profileIsCurrent
        self.didRetire = didRetire
        super.init()
    }

    private var mayPresentPage: Bool {
        guard phase == .preparing || phase == .publishing || phase == .visible else { return false }
        let native = runtime.session
        return (native.phase == .open || (phase == .visible && native.phase == .closing)) &&
            !native.isPrivate && !native.surface.isClosed && profileIsPresentable()
    }

    private var ownerIsCurrent: Bool {
        !EngineNativeEvents.isDelivering && runtime.session.phase == .open && mayPresentPage &&
            profileIsCurrent() && source.hasOwner(ownerID) && runtime.session.phase == .open && mayPresentPage
    }

    func prepare() throws {
        guard !EngineNativeEvents.isDelivering,sessionObservation == nil else { throw BrowserPrimaryWindowError.unavailable }
        sessionObservation = runtime.session.observe { [weak self] in
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.sessionChanged() }
        }
        guard ownerIsCurrent,!window.isVisible,let container = runtime.hostView,container.window === window else {
            throw BrowserPrimaryWindowError.unavailable
        }
        // The SDK keeps its original window delegate and beforeunload path.
        runtime.session.surface.shouldClose = { [weak self] window in
            guard let self else { return true }
            return self.window === window && self.published
        }
        installChrome(in:container)
        let pageBinding = try source.preparePage(tabID:pageID,profileID:profileID,ownerID:ownerID)
        guard ownerIsCurrent,pageBinding.tabID == pageID,pageBinding.context.profileID == profileID,
              pageBinding.context.ownerID == ownerID,!pageBinding.context.isPrivate,
              source.selectPage(pageBinding),ownerIsCurrent else { throw BrowserPrimaryWindowError.unavailable }
        binding = pageBinding
        let ticket = BrowserPagePresentation(compactSource:source,attachmentID:attachmentID,binding:pageBinding,
            window:window,ownerIsCurrent:{ [weak self] in self?.mayPresentPage == true })
        presentation = ticket
        guard pageHost.bind(ticket,ownerID:ownerID),hasPreparedPage() else { throw BrowserPrimaryWindowError.unavailable }
        sourceObservation = source.observe { [weak self] observed,fields in
            let updates = observed == pageBinding ? fields : fields.intersection(.presentation)
            guard !updates.isEmpty else { return }
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.pageChanged(updates) }
        }
        guard !window.isVisible,hasPreparedPage() else { throw BrowserPrimaryWindowError.unavailable }
    }

    /// This proof is checked immediately before the store publishes a record.
    func hasPreparedPage() -> Bool {
        guard !EngineNativeEvents.isDelivering,ownerIsCurrent,let presentation,
              let page = presentation.resolve(),let chrome,let container = runtime.hostView,
              container.window === window,chrome.superview === container,pageHost.window === window,
              page.view.superview === pageHost,page.view.window === window,
              pageHost.permitsNativeHandoff(page.view,binding:presentation.binding) else { return false }
        return ownerIsCurrent
    }

    /// The caller holds the durable Quick record and its model lease first.
    @discardableResult func publish() -> Bool {
        guard phase == .preparing else { return false }
        guard !window.isVisible,hasPreparedPage() else { abandon(); return false }
        phase = .publishing
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard phase == .publishing,window.isVisible,hasPreparedPage() else { abandon(); return false }
        phase = .visible
        focusAddress()
        return true
    }

    var pageBackend: (any BrowserPageBackend)? {
        guard published,hasPreparedPage(),let binding,
              let page = source.resolve(tabID:pageID,profileID:profileID,ownerID:ownerID),
              page.binding == binding,ownerIsCurrent else { return nil }
        return page.backend
    }

    func focusAddress() {
        guard !EngineNativeEvents.isDelivering,published,ownerIsCurrent,window.isKeyWindow,window.attachedSheet == nil else { return }
        window.makeFirstResponder(address)
    }

    func requestClose() {
        guard published,ownerIsCurrent,window.attachedSheet == nil else { return }
        window.performClose(nil)
    }

    /// Abandonment never creates or removes model records. The application
    /// retains the reservation until the native session reports retirement.
    func abandon() {
        guard phase == .preparing || phase == .publishing else { return }
        phase = .abandoning
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self,self.phase == .abandoning else { return }
            if self.runtime.session.surface.isAvailable,self.window.isVisible { self.window.orderOut(nil) }
            if self.runtime.session.phase == .open { _ = self.runtime.session.requestClose() }
            self.sessionChanged()
        }
    }

    func engineStopping() {
        EngineNativeEvents.scheduleAfterDelivery { [self] in finish(.engineStopped) }
    }

    private func sessionChanged() {
        switch runtime.session.phase {
        case .closed:
            if runtime.session.surface.isClosed { finish(.nativeClosed) }
        case .stopped: finish(.engineStopped)
        case .closing: address.isEnabled = false
        case .open: address.isEnabled = ownerIsCurrent
        }
    }

    private func finish(_ reason:EndReason) {
        guard phase != .retired else { return }
        phase = .retired
        if let sourceObservation { source.removeObserver(sourceObservation) }
        if let sessionObservation { runtime.session.removeObserver(sessionObservation) }
        sourceObservation = nil; sessionObservation = nil
        runtime.session.surface.shouldClose = nil
        pageHost.unbind(ownerID:ownerID)
        chrome?.removeFromSuperview(); chrome = nil
        presentation = nil
        let action = ended; ended = nil
        documentChanged = nil; addressAccepted = nil
        didRetire(self)
        action?(self,reason)
    }

    private func installChrome(in container:NSView) {
        let back = NSButton(title:"Back",target:self,action:#selector(goBack))
        let forward = NSButton(title:"Forward",target:self,action:#selector(goForward))
        let reload = NSButton(title:"Reload",target:self,action:#selector(reloadPage))
        address.placeholderString = "Search or enter address"
        address.setAccessibilityLabel("Quick Browse address")
        address.target = self; address.action = #selector(openAddress)
        address.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let toolbar = NSStackView(views:[back,forward,reload,address])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.textColor = .labelColor
        status.isHidden = true
        let stack = NSStackView(views:[toolbar,status,pageHost])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top:8,left:8,bottom:8,right:8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        pageHost.setContentHuggingPriority(.defaultLow,for:.vertical)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:container.trailingAnchor),
            stack.topAnchor.constraint(equalTo:container.topAnchor),
            stack.bottomAnchor.constraint(equalTo:container.bottomAnchor),
            toolbar.trailingAnchor.constraint(equalTo:stack.trailingAnchor,constant:-8),
            pageHost.trailingAnchor.constraint(equalTo:stack.trailingAnchor,constant:-8),
            pageHost.heightAnchor.constraint(greaterThanOrEqualToConstant:120)
        ])
        chrome = stack
        window.title = "Quick Browse"
        container.layoutSubtreeIfNeeded()
    }

    @objc private func goBack() { pageBackend?.navigate(.back) }
    @objc private func goForward() { pageBackend?.navigate(.forward) }
    @objc private func reloadPage() { pageBackend?.navigate(.reload) }

    @objc private func openAddress() {
        guard published,hasPreparedPage(),window.attachedSheet == nil,let binding else { return }
        guard let url = Address.resolve(address.stringValue),QuickBrowseRouting.host(for:url) != nil else {
            showStatus("Enter an HTTP or HTTPS address, or a search query.")
            return
        }
        let accepted = source.loadPageURL(binding,url:url,userInitiated:true,onlyIfInitial:false,validating:{ [weak self] in
            self?.ownerIsCurrent == true && self?.published == true
        })
        guard ownerIsCurrent,published else { return }
        if accepted {
            status.isHidden = true
            addressAccepted?(url)
            if let view = presentation?.nativeView,view.window === window { window.makeFirstResponder(view) }
        } else { showStatus("Couldn’t open this address.") }
    }

    private func showStatus(_ text:String) {
        status.stringValue = text
        status.isHidden = false
    }

    private func pageChanged(_ fields:BrowserPageFields) {
        if fields.contains(.presentation) { pageHost.needsLayout = true }
        guard !fields.intersection([.title,.address]).isEmpty,ownerIsCurrent,published,let binding,
              let page = source.resolve(tabID:pageID,profileID:profileID,ownerID:ownerID),page.binding == binding,
              ownerIsCurrent else { return }
        if !page.metadata.title.isEmpty { window.title = page.metadata.title + " — Quick Browse" }
        if let url = page.metadata.committedURL,address.currentEditor() == nil { address.stringValue = url }
        documentChanged?(page.metadata)
    }
}
#endif
