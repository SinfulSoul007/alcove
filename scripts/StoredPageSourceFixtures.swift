import AppKit
import CryptoKit
import BrowserCore

@MainActor final class SourceFixturePage: BrowserPageBackend {
    let engine = BrowserPageEngine.chromium
    var view = NSView()
    { didSet { onPresentationChange?() } }
    var onPresentationChange: (@MainActor () -> Void)?
    var context: PageContext?
    { didSet { onPresentationChange?() } }
    var state = PageNavigationState(canGoBack:true,canGoForward:false,isLoading:true)
    var calls: [PageNavigationOperation] = []
    init(_ context: PageContext) { self.context = context }
    var nativeView: NSView? { context == nil ? nil : view }
    var navigationSnapshot: PageNavigationSnapshot? { context.map { PageNavigationSnapshot(context:$0,state:state) } }
    func performNavigation(_ operation: PageNavigationOperation, expectedContext: PageContext) -> Bool {
        guard context == expectedContext else { return false }; calls.append(operation); return true
    }
}
@MainActor final class SourceFixture: BrowserPageSource {
    let engine = BrowserPageEngine.chromium
    var isPrivate: Bool { didSet { presentationVersion &+= 1 } }
    private(set) var presentationVersion: UInt64 = 0
    var documentEpoch: UInt64 = 0
    let ownerID: UUID
    let identity: NSObject
    var binding: StoredPageBinding
    { didSet { presentationVersion &+= 1 } }
    let page: SourceFixturePage
    var metadata = BrowserPageMetadata(title:"",committedURL:nil,favicon:nil,progress:0.5)
    var pendingHistoryVisit: BrowserPageHistoryVisit?
    var active = true { didSet { presentationVersion &+= 1 } }
    var presentable = true { didSet { presentationVersion &+= 1 } }
    var callbacks: [UUID:@MainActor (StoredPageBinding,BrowserPageFields) -> Void] = [:]
    var refreshes = 0
    var onResolve: (@MainActor () -> Void)?
    var onObserve: (@MainActor () -> Void)?
    var onIsCurrent: (@MainActor () -> Void)?
    var onPresentation: (@MainActor () -> Void)?
    var onHasOwner: (@MainActor () -> Void)?
    var onRemoveObserver: (@MainActor () -> Void)?
    var onPresentable: (@MainActor () -> Void)?
    var presentationWindow: NSWindow? { didSet { presentationVersion &+= 1 } }
    var authorizedParent: NSView? { didSet { presentationVersion &+= 1 } }
    var presentationQueries = 0
    init(tabID:UUID,profileID:UUID,isPrivate:Bool = false,ownerID:UUID = UUID()) {
        self.isPrivate = isPrivate; self.ownerID = ownerID
        let object = NSObject(); identity = object
        let context = PageContext(ownerID:ownerID,profileID:profileID,pageID:ObjectIdentifier(object),isPrivate:isPrivate)
        binding = StoredPageBinding(tabID:tabID,context:context); page = SourceFixturePage(context)
        page.onPresentationChange = { [weak self] in self?.presentationVersion &+= 1 }
    }
    func hasOwner(_ ownerID: UUID) -> Bool {
        let action = onHasOwner; onHasOwner = nil; action?()
        return active && self.ownerID == ownerID
    }
    func pageLocation(tabID:UUID,profileID:UUID) -> BrowserPageLocation {
        guard active, tabID == binding.tabID, profileID == binding.context.profileID else { return .unavailable }
        return .prepared(binding)
    }
    func documentGeneration(for binding: StoredPageBinding) -> UInt64? {
        guard active, self.binding == binding, page.context == binding.context else { return nil }
        return documentEpoch
    }
    func takeHistoryVisit(for binding: StoredPageBinding) -> BrowserPageHistoryVisit? {
        guard self.binding == binding else { return nil }
        defer { pendingHistoryVisit = nil }
        return pendingHistoryVisit
    }
    func resolve(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPage? {
        let action = onResolve; onResolve = nil; action?()
        guard active, tabID == binding.tabID else { return nil }
        return BrowserBoundPage(binding:binding,backend:page,metadata:metadata)
    }
    func isCurrent(_ binding:StoredPageBinding) -> Bool {
        let action = onIsCurrent; onIsCurrent = nil; action?()
        return active && self.binding == binding && page.context == binding.context
    }
    func presentation(tabID:UUID,profileID:UUID,ownerID:UUID) -> BrowserBoundPagePresentation? {
        presentationQueries += 1
        let action = onPresentation; onPresentation = nil; action?()
        guard tabID == binding.tabID, let view = page.nativeView, isPresentable(binding) else { return nil }
        return BrowserBoundPagePresentation(binding:binding,view:view,window:presentationWindow,initialParent:authorizedParent)
    }
    func isPresentable(_ binding:StoredPageBinding) -> Bool {
        let action = onPresentable; onPresentable = nil; action?()
        return presentable && self.binding == binding && page.context == binding.context
    }
    func observe(_ callback:@escaping @MainActor (StoredPageBinding,BrowserPageFields) -> Void) -> UUID {
        let token = UUID(); callbacks[token] = callback; let action = onObserve; onObserve = nil; action?(); return token
    }
    func removeObserver(_ token:UUID) {
        callbacks.removeValue(forKey:token); let action = onRemoveObserver; onRemoveObserver = nil; action?()
    }
    func refresh() { refreshes += 1; emit(.state) }
    func emit(_ fields:BrowserPageFields,binding:StoredPageBinding? = nil) {
        for callback in Array(callbacks.values) { callback(binding ?? self.binding,fields) }
    }
    func replaceContext(_ context:PageContext) { binding = StoredPageBinding(tabID:binding.tabID,context:context); page.context = context }
}

