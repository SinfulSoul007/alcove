import AppKit
import BrowserCore
import CryptoKit

/// Only the external engine boundary is controlled here. Claims, projections,
/// persistence, retained commands and window membership use production code.
@MainActor private final class TabAdoptionBoundary: BrowserPageSource {
    let engine = BrowserPageEngine.chromium, isPrivate = false
    var presentationVersion: UInt64 = 0
    var owners: Set<UUID>
    var binding: StoredPageBinding
    let identity = NSObject()
    let page: SourceFixturePage
    var permitted = true, transferCalls = 0
    var callbacks: [UUID: @MainActor (StoredPageBinding, BrowserPageFields) -> Void] = [:]
    init(tabID: UUID, profileID: UUID, ownerID: UUID, destinationID: UUID) {
        owners = [ownerID, destinationID]
        let context = PageContext(ownerID: ownerID, profileID: profileID, pageID: ObjectIdentifier(identity), isPrivate: false)
        binding = StoredPageBinding(tabID: tabID, context: context); page = SourceFixturePage(context)
    }
    func hasOwner(_ id: UUID) -> Bool { owners.contains(id) }
    func resolve(tabID: UUID, profileID: UUID, ownerID: UUID) -> BrowserBoundPage? {
        guard hasOwner(ownerID), binding.tabID == tabID, binding.context.profileID == profileID,
              binding.context.ownerID == ownerID else { return nil }
        return BrowserBoundPage(binding: binding, backend: page,
            metadata: BrowserPageMetadata(title: "Document", committedURL: nil, favicon: nil, progress: 0))
    }
    func isCurrent(_ binding: StoredPageBinding) -> Bool { self.binding == binding && page.context == binding.context && owners.contains(binding.context.ownerID) }
    func observe(_ callback: @escaping @MainActor (StoredPageBinding, BrowserPageFields) -> Void) -> UUID {
        let id = UUID(); callbacks[id] = callback; return id
    }
    func removeObserver(_ id: UUID) { callbacks.removeValue(forKey: id) }
    func refresh() {}
    func canTransferPage(_ binding: StoredPageBinding, to ownerID: UUID) -> Bool { permitted && isCurrent(binding) && owners.contains(ownerID) }
    func transferPage(_ binding: StoredPageBinding, to ownerID: UUID) throws -> StoredPageBinding {
        guard canTransferPage(binding, to: ownerID) else { throw StoredPageError.busy }
        transferCalls += 1
        let context = PageContext(ownerID: ownerID, profileID: binding.context.profileID, pageID: binding.context.pageID, isPrivate: false)
        self.binding = StoredPageBinding(tabID: binding.tabID, context: context); page.context = context; presentationVersion &+= 1
        return self.binding
    }
}

@MainActor func runBrowserTabAdoptionChecks(root: URL, key: SymmetricKey, check: (Bool,String) -> Void) async throws {
    let writer = BrowserStore(pageEngine: .chromium, dataRoot: root, keyProvider: { _ in key })
    defer { writer.shutdown() }
    let group = try BrowserWindowGroup(root: writer)
    let from = try group.openPrimary(copying: nil, claimSelection: false)
    let destination = try group.openPrimary(copying: from, claimSelection: false)
    defer { group.closePrimary(destination); group.closePrimary(from) }
    let tab = from.selectedID!, profile = from.profileID(for: tab)!, sourceOwner = UUID(), targetOwner = UUID()
    _ = group.claimPresentation(tabID: tab, in: from)
    let source = TabAdoptionBoundary(tabID: tab, profileID: profile, ownerID: sourceOwner, destinationID: targetOwner)
    try from.attachPageSource(source, ownerID: sourceOwner)
    try destination.attachPageSource(source, ownerID: targetOwner)
    let claimed = group.claimPresentation(tabID: tab, in: destination)
    check(!claimed || source.binding.context.ownerID == targetOwner,
          "A real window claim cannot assign a live tab while its physical page stays in the old owner")
    check(source.binding.context.ownerID != sourceOwner || group.presentation(tabID: tab, in: from) == .owned,
          "A failed physical move leaves the source window as the tab presenter")
}
