import AppKit
import BrowserCore

/// A display ticket, not a cached native view or a navigation capability.
struct BrowserPagePresentationIdentity: Equatable {
    let source: ObjectIdentifier
    let attachment: UUID
    let binding: StoredPageBinding
}
@MainActor final class BrowserPagePresentation {
    typealias Snapshot = (page: BrowserBoundPagePresentation, version: UInt64)
    let binding: StoredPageBinding
    let identity: BrowserPagePresentationIdentity
    private let snapshot: @MainActor () -> Snapshot?
    private let current: @MainActor (UInt64) -> Bool

    init(store:BrowserStore,source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding) {
        self.binding = binding
        identity = BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachmentID,binding:binding)
        snapshot = { [weak store, weak source] in
            guard let store,let source else { return nil }
            let version = source.presentationVersion
            guard let page = store.resolvePagePresentation(source,attachmentID:attachmentID,tabID:binding.tabID,binding:binding),
                  store.isPresentationCurrent(source,attachmentID:attachmentID,binding:binding,version:version) else { return nil }
            return (page,version)
        }
        current = { [weak store, weak source] version in
            guard let store,let source else { return false }
            return store.isPresentationCurrent(source,attachmentID:attachmentID,binding:binding,version:version)
        }
    }

    /// A compact page has its own physical owner and does not use a primary
    /// store's selection or attachment to prove where that page can mount.
    init(compactSource source:any BrowserPageSource,attachmentID:UUID,binding:StoredPageBinding,
         window:NSWindow,ownerIsCurrent:@escaping @MainActor () -> Bool) {
        self.binding = binding
        identity = BrowserPagePresentationIdentity(source:ObjectIdentifier(source),attachment:attachmentID,binding:binding)
        let isCurrent: @MainActor (UInt64) -> Bool = { [weak source,weak window] version in
            guard window != nil,let source,!EngineNativeEvents.isDelivering,source.engine == .chromium,
                  !source.isPrivate,!binding.context.isPrivate,ownerIsCurrent(),
                  source.presentationVersion == version,source.hasOwner(binding.context.ownerID),
                  ownerIsCurrent(),source.isPresentable(binding) else { return false }
            return source.presentationVersion == version && ownerIsCurrent()
        }
        current = isCurrent
        snapshot = { [weak source,weak window] in
            guard let source,let window else { return nil }
            let version = source.presentationVersion
            guard isCurrent(version),
                  let page = source.presentation(tabID:binding.tabID,profileID:binding.context.profileID,ownerID:binding.context.ownerID),
                  page.binding == binding,page.window === window,isCurrent(version) else { return nil }
            return (page,version)
        }
    }

    func resolveSnapshot() -> Snapshot? { snapshot() }
    func resolve() -> BrowserBoundPagePresentation? { resolveSnapshot()?.page }
    func isCurrent(version:UInt64) -> Bool { current(version) }
    var nativeView: NSView? { resolve()?.view }
}
