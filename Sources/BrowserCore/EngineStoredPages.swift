import Foundation

/// A runtime mapping only. Saved models persist tabID, never native identities.
public struct StoredPageBinding: Equatable, Sendable {
    public let id: UUID
    public let tabID: UUID
    public let context: PageContext
    public init(id: UUID = UUID(), tabID: UUID, context: PageContext) {
        self.id = id; self.tabID = tabID; self.context = context
    }
}
public enum StoredPageError: Error { case invalidTab, unavailable, wrongScope, busy }

/// One table per logical tab model. Normal windows can share a model; separate
/// private models must have separate tables even when they share native cookies.
@MainActor public final class EngineStoredPages<Provider: EngineProfileProvider, Surface: EngineWindowSurface> where Provider.Profile == Surface.Profile {
    public typealias Application = EngineApplication<Provider,Surface>
    public typealias Session = EngineWindowSession<Provider,Surface>
    public typealias Page = Surface.Page
    private final class Record {
        let binding: StoredPageBinding
        weak var page: Page?
        weak var owner: Session?
        init(_ binding: StoredPageBinding, page: Page, owner: Session) {
            self.binding = binding; self.page = page; self.owner = owner
        }
    }
    public let isPrivate: Bool
    private weak var application: Application?
    private var slots: [UUID: Record] = [:]
    private var identities: [ObjectIdentifier: UUID] = [:]
    private var version: UInt64 = 0
    private var modelGeneration = UUID()
    private var transfers: Set<UUID> = []
    public init(application: Application, isPrivate: Bool) {
        self.application = application; self.isPrivate = isPrivate
    }
    private func owns(_ owner: Session, presentation: Bool = false) -> Bool {
        (presentation ? application?.engineIsAlive == true : application?.engineIsReady == true) && application?.windows.contains(where: { $0 === owner }) == true
    }
    private func current(_ record: Record, presentation: Bool = false) -> (Page,Session)? {
        guard let application, presentation ? application.engineIsAlive : application.engineIsReady else { return nil }
        let authority = application.authorityVersion
        guard slots[record.binding.tabID] === record, let owner = record.owner, owns(owner,presentation:presentation), let page = record.page,
              ObjectIdentifier(page) == record.binding.context.pageID,
              (presentation ? owner.presentationContext(for:page) : owner.context(for:page)) == record.binding.context,
              slots[record.binding.tabID] === record, application.authorityVersion == authority,
              owns(owner,presentation:presentation),
              (presentation ? owner.presentationContext(for:page) : owner.context(for:page)) == record.binding.context,
              slots[record.binding.tabID] === record, application.authorityVersion == authority,
              owns(owner,presentation:presentation) else { return nil }
        return (page,owner)
    }
    public func bind(tabID: UUID, page: Page, in owner: Session) throws -> StoredPageBinding {
        guard tabID != UUID(uuidString:"00000000-0000-0000-0000-000000000000") else { throw StoredPageError.invalidTab }
        guard let application else { throw StoredPageError.unavailable }
        let originalVersion = version, authority = application.authorityVersion
        guard owns(owner), owner.phase == .open, let context = owner.context(for: page) else { throw StoredPageError.unavailable }
        guard version == originalVersion, application.authorityVersion == authority, owns(owner), owner.phase == .open else { throw StoredPageError.unavailable }
        guard context.isPrivate == isPrivate else { throw StoredPageError.wrongScope }
        let identity = ObjectIdentifier(page)
        if let oldID = identities[identity], let old = slots[oldID], old.page === page, oldID != tabID { throw StoredPageError.busy }
        if let old = slots[tabID], let oldPage = old.page {
            if oldPage === page {
                guard old.binding.context.profileID == context.profileID, old.binding.context.isPrivate == context.isPrivate else { throw StoredPageError.wrongScope }
                if old.binding.context == context, current(old) != nil { return old.binding }
                if current(old) != nil { throw StoredPageError.busy }
            } else if !oldPage.enginePageIsClosed { throw StoredPageError.busy }
        }
        guard version == originalVersion, application.authorityVersion == authority, owns(owner), owner.phase == .open,
              owner.context(for: page) == context,
              version == originalVersion, application.authorityVersion == authority,
              owns(owner), owner.phase == .open else { throw StoredPageError.unavailable }
        if let old = slots[tabID] { remove(old) }
        if let oldID = identities[identity], let old = slots[oldID], old.page == nil { remove(old) }
        let binding = StoredPageBinding(tabID: tabID, context: context)
        slots[tabID] = Record(binding, page: page, owner: owner); identities[identity] = tabID; version &+= 1
        return binding
    }
    public func resolve(tabID: UUID) -> (binding: StoredPageBinding, page: Page, owner: Session)? {
        guard let record = slots[tabID], let (page,owner) = current(record) else { return nil }
        return (record.binding,page,owner)
    }
    public func canTransfer(_ binding: StoredPageBinding, to destination: Session) -> Bool {
        let generation = modelGeneration
        guard !EngineNativeEvents.isDelivering, !transfers.contains(binding.tabID),
              let record = slots[binding.tabID], record.binding == binding,
              let (page, source) = current(record), owns(destination), destination.phase == .open else { return false }
        if source === destination { return true }
        guard destination.canAdopt(page, from: source, expected: binding.context, validating: {
                  self.modelGeneration == generation && self.slots[binding.tabID] === record
              }),
              slots[binding.tabID] === record, current(record)?.0 === page else { return false }
        return true
    }
    public func transfer(_ binding: StoredPageBinding, to destination: Session) throws -> StoredPageBinding {
        let generation = modelGeneration
        guard !EngineNativeEvents.isDelivering, !transfers.contains(binding.tabID),
              let record = slots[binding.tabID], record.binding == binding,
              let (page, source) = current(record), slots[binding.tabID] === record,
              owns(destination), destination.phase == .open else { throw StoredPageError.unavailable }
        if source === destination { return binding }
        transfers.insert(binding.tabID); defer { transfers.remove(binding.tabID) }
        switch destination.adopt(page, from: source, expected: binding.context, validating: {
            self.modelGeneration == generation && self.slots[binding.tabID] === record
        }) {
        case .busy: throw StoredPageError.busy
        case .refused: throw StoredPageError.unavailable
        case .adopted: break
        }
        guard modelGeneration == generation, let application, application.engineIsAlive, destination.phase == .open,
              application.windows.contains(where: { $0 === destination }),
              let context = destination.adoptedContext(for: page, profileID: binding.context.profileID) else { throw StoredPageError.unavailable }
        // Closing the original window may legitimately retire its old slot
        // during adoption. A competing replacement generation must survive.
        if let existing = slots[binding.tabID], existing !== record { throw StoredPageError.busy }
        if let id = identities[ObjectIdentifier(page)], id != binding.tabID { throw StoredPageError.busy }
        if let existing = slots[binding.tabID] { remove(existing) }
        let moved = StoredPageBinding(tabID: binding.tabID, context: context)
        slots[binding.tabID] = Record(moved, page: page, owner: destination)
        identities[ObjectIdentifier(page)] = binding.tabID; version &+= 1
        return moved
    }
    public func binding(for tabID: UUID) -> StoredPageBinding? {
        guard let record = slots[tabID], current(record) != nil else { return nil }; return record.binding
    }
    public func resolvePresentation(tabID: UUID) -> (binding: StoredPageBinding, page: Page, owner: Session)? {
        guard let record = slots[tabID], let (page,owner) = current(record,presentation:true) else { return nil }
        return (record.binding,page,owner)
    }
    public func presentationBinding(for tabID: UUID) -> StoredPageBinding? {
        guard let record = slots[tabID], current(record,presentation:true) != nil else { return nil }; return record.binding
    }
    public func page(for binding: StoredPageBinding) -> Page? {
        guard let record = slots[binding.tabID], record.binding == binding else { return nil }; return current(record)?.0
    }
    public func owner(for binding: StoredPageBinding) -> Session? {
        guard let record = slots[binding.tabID], record.binding == binding else { return nil }; return current(record)?.1
    }
    /// Identity only, including while a native move has no current presenter.
    /// This grants no page access and deliberately calls no native getters.
    public func knownTabID(for page: Page) -> UUID? {
        guard let tabID = identities[ObjectIdentifier(page)], slots[tabID]?.page === page else { return nil }; return tabID
    }
    @discardableResult public func unbind(_ binding: StoredPageBinding) -> Bool {
        guard let record = slots[binding.tabID], record.binding == binding else { return false }; remove(record); return true
    }
    /// Confirmed physical-owner retirement, including after engine stop. This
    /// removes only cached identities and never queries the closed native page.
    @discardableResult public func retireOwner(_ ownerID: UUID) -> [StoredPageBinding] {
        let records = Array(slots.values).filter { $0.binding.context.ownerID == ownerID }
        for record in records { remove(record) }
        return records.map(\.binding)
    }
    private func remove(_ record: Record) {
        guard slots[record.binding.tabID] === record else { return }
        slots.removeValue(forKey: record.binding.tabID)
        if identities[record.binding.context.pageID] == record.binding.tabID { identities.removeValue(forKey: record.binding.context.pageID) }
        version &+= 1
    }
    public func invalidate() { modelGeneration = UUID(); slots.removeAll(); identities.removeAll(); version &+= 1 }
}
