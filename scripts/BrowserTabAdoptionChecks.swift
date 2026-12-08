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
    var locationAvailable = true, prepared = true
    var onCanTransfer: (() -> Void)?, onTransfer: (() -> Void)?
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
    func pageLocation(tabID: UUID, profileID: UUID) -> BrowserPageLocation {
        guard locationAvailable, profileID == binding.context.profileID else { return .unavailable }
        return prepared && tabID == binding.tabID ? .prepared(binding) : .unprepared
    }
    func canTransferPage(_ binding: StoredPageBinding, to ownerID: UUID) -> Bool {
        let action = onCanTransfer; onCanTransfer = nil; action?()
        return permitted && isCurrent(binding) && owners.contains(ownerID)
    }
    func transferPage(_ binding: StoredPageBinding, to ownerID: UUID) throws -> StoredPageBinding {
        guard canTransferPage(binding, to: ownerID) else { throw StoredPageError.busy }
        transferCalls += 1
        let context = PageContext(ownerID: ownerID, profileID: binding.context.profileID, pageID: binding.context.pageID, isPrivate: false)
        self.binding = StoredPageBinding(tabID: binding.tabID, context: context); page.context = context; presentationVersion &+= 1
        let action = onTransfer; onTransfer = nil; action?()
        return self.binding
    }
}

@MainActor func runBrowserTabAdoptionChecks(root: URL, key: SymmetricKey, check: (Bool,String) -> Void) async throws {
    func setup(_ name: String) throws -> (BrowserStore,BrowserWindowGroup,BrowserStore,BrowserStore,TabAdoptionBoundary,UUID) {
        let writer = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent(name), keyProvider: { _ in key })
        let group = try BrowserWindowGroup(root: writer)
        let from = try group.openPrimary(copying: nil, claimSelection: false)
        let destination = try group.openPrimary(copying: from, claimSelection: false)
        let tab = from.selectedID!, profile = from.profileID(for: tab)!, sourceOwner = UUID(), targetOwner = UUID()
        _ = group.claimPresentation(tabID: tab, in: from)
        let source = TabAdoptionBoundary(tabID: tab, profileID: profile, ownerID: sourceOwner, destinationID: targetOwner)
        try from.attachPageSource(source, ownerID: sourceOwner)
        try destination.attachPageSource(source, ownerID: targetOwner)
        return (writer,group,from,destination,source,tab)
    }
    func close(_ writer:BrowserStore,_ group:BrowserWindowGroup) {
        for store in group.stores where store !== writer { group.closePrimary(store) }
        group.closePrimary(writer); writer.shutdown()
    }
    func settle() async { for _ in 0..<8 { try? await Task.sleep(for:.milliseconds(2)) } }
    do {
        let (writer,group,from,destination,source,tab) = try setup("live")
        defer { close(writer,group) }
        let old = from.pageBackend(forTabID: tab), view = source.page.view, original = source.binding
        let claimed = group.claimPresentation(tabID: tab, in: destination)
        check(!claimed || source.binding.context.ownerID == destination.pageSourceOwnerID,
              "A real window claim cannot assign a live tab while its physical page stays in the old owner")
        check(source.binding.context.ownerID != from.pageSourceOwnerID || group.presentation(tabID: tab, in: from) == .owned,
              "A failed physical move leaves the source window as the tab presenter")
        check(claimed && destination.pageBackend(forTabID:tab)?.nativeView === view && source.transferCalls == 1 && source.binding.tabID == original.tabID,
              "A successful native window claim presents the same live page and saved tab UUID")
        check(old?.navigationSnapshot == nil && from.pageBackend(forTabID:tab) == nil && group.presentation(tabID:tab,in:destination) == .owned,
              "Moving a live native page revokes retained commands in its former window")
        check(group.claimPresentation(tabID:tab,in:destination) && source.transferCalls == 1,
              "Repeating a native claim in its physical owner does not move the page again")
    }
    for state in ["busy","unknown","preparing","retiring","destination-preparing"] {
        let (writer,group,from,destination,source,tab) = try setup(state)
        defer { close(writer,group) }
        if state == "busy" { source.permitted = false }
        if state == "unknown" { source.locationAvailable = false }
        if state == "preparing" { from.nativePreparingTabIDs.insert(tab) }
        if state == "retiring" { from.nativeTabCloseRequests[tab] = UUID() }
        // Native pages cannot acquire a WK capture; use the model's existing
        // native-page close/preparation barriers for the covered denial cases.
        if state == "destination-preparing" { destination.nativePreparingTabIDs.insert(tab) }
        let previous = source.binding
        check(!group.canClaimPresentation(tabID:tab,in:destination) && !group.claimPresentation(tabID:tab,in:destination),
              "A \(state) native page cannot be claimed through metadata alone")
        check(source.binding == previous && source.transferCalls == 0,
              "A rejected \(state) claim preserves its physical page and saved generation")
    }
    do {
        let (writer,group,from,destination,source,tab) = try setup("sleeping")
        defer { close(writer,group) }; source.prepared = false
        check(group.claimPresentation(tabID:tab,in:destination) && source.transferCalls == 0 && group.presentation(tabID:tab,in:from) != .owned,
              "A proven unprepared native tab changes assignment without allocating a renderer")
    }
    do {
        let (writer,group,from,destination,source,tab) = try setup("source-family")
        defer { close(writer,group) }
        destination.detachPageSource()
        let stranger = TabAdoptionBoundary(tabID:tab,profileID:from.profileID(for:tab)!,ownerID:UUID(),destinationID:UUID())
        try destination.attachPageSource(stranger,ownerID:stranger.binding.context.ownerID)
        check(!group.claimPresentation(tabID:tab,in:destination) && source.transferCalls == 0 && stranger.transferCalls == 0,
              "Different native sources cannot claim each other's saved tab by matching UUIDs")
    }
    do {
        let (writer,group,from,destination,source,tab) = try setup("reentrant-preflight")
        defer { close(writer,group) }
        source.onCanTransfer = { destination.nativeProfileAuthorityValid = false }
        check(!group.claimPresentation(tabID:tab,in:destination) && source.transferCalls == 0 && source.binding.context.ownerID == from.pageSourceOwnerID,
              "Authority revoked during native preflight cancels the real window claim")
    }
    do {
        let (writer,group,from,destination,source,tab) = try setup("newer-selection")
        defer { close(writer,group) }
        let other = destination.newTab()
        source.onTransfer = { destination.select(other) }
        destination.select(tab)
        check(destination.selectedID == other && source.binding.context.ownerID == destination.pageSourceOwnerID,
              "A newer destination selection during physical adoption wins over the older select action")
        check(group.presentation(tabID:tab,in:from) != .owned,
              "A newer selection still reconciles the successfully moved physical page's assignment")
    }
    do {
        let (writer,group,from,_,source,tab) = try setup("initial")
        defer { close(writer,group) }
        let copy = try group.openPrimary(copying:from)
        check(source.transferCalls == 0 && group.presentation(tabID:tab,in:from) == .owned,
              "A copied native window waits for its physical source before claiming a live tab")
        let owner = UUID(); source.owners.insert(owner)
        try copy.attachPageSource(source,ownerID:owner); copy.resumeNativeInitialClaim(); await settle()
        check(source.binding.context.ownerID == owner && copy.pendingNativeInitialClaim == nil && copy.selectedID == tab,
              "A ready copied native window completes exactly its pending live-page claim")
    }
    do {
        let (writer,group,from,_,source,_) = try setup("late-initial")
        defer { close(writer,group) }
        let copy = try group.openPrimary(copying:from), other = copy.newTab()
        let owner = UUID(); source.owners.insert(owner)
        try copy.attachPageSource(source,ownerID:owner); copy.resumeNativeInitialClaim(); await settle()
        check(copy.pendingNativeInitialClaim == nil && source.transferCalls == 0 && copy.selectedID == other,
              "A newer selection cancels a copied window's deferred initial claim")
    }
}
