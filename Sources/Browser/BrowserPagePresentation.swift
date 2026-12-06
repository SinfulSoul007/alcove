import AppKit
import BrowserCore

/// A display ticket, not a cached native view or a navigation capability.
struct BrowserPagePresentationIdentity: Equatable {
    let source: ObjectIdentifier
    let attachment: UUID
    let binding: StoredPageBinding
}
@MainActor final class BrowserPagePresentation {
    let binding: StoredPageBinding
    let identity: BrowserPagePresentationIdentity
    private weak var store: BrowserStore?
    private weak var source: (any BrowserPageSource)?
    private let attachmentID: UUID
    init(store:BrowserStore,source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) {
        self.store = store; self.source = source; self.attachmentID = attachmentID; self.binding = binding
        identity = BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachmentID,binding:binding)
    }
    func resolveSnapshot() -> (page:BrowserBoundPagePresentation,version:UInt64)? {
        guard let store, let source else { return nil }
        let version = source.presentationVersion
        guard let page = store.resolvePagePresentation(source,attachmentID:attachmentID,tabID:binding.tabID,binding:binding),
              store.isPresentationCurrent(source,attachmentID:attachmentID,binding:binding,version:version) else { return nil }
        return (page,version)
    }
    func resolve() -> BrowserBoundPagePresentation? { resolveSnapshot()?.page }
    func isCurrent(version:UInt64) -> Bool {
        guard let store, let source else { return false }
        return store.isPresentationCurrent(source,attachmentID:attachmentID,binding:binding,version:version)
    }
    var nativeView: NSView? { resolve()?.view }
}
