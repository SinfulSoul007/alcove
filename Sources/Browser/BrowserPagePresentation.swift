import AppKit
import BrowserCore

/// A display ticket, not a cached native view or a navigation capability.
@MainActor final class BrowserPagePresentation {
    let binding: StoredPageBinding
    private weak var store: BrowserStore?
    private weak var source: (any BrowserPageSource)?
    private let attachmentID: UUID
    init(store:BrowserStore,source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) {
        self.store = store; self.source = source; self.attachmentID = attachmentID; self.binding = binding
    }
    func resolve() -> BrowserBoundPagePresentation? {
        guard let store, let source else { return nil }
        return store.resolvePagePresentation(source,attachmentID:attachmentID,tabID:binding.tabID,binding:binding)
    }
    var nativeView: NSView? { resolve()?.view }
}
