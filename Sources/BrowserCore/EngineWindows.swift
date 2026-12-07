import Foundation

public struct EngineWindowBinding: Equatable, Sendable {
    public let profileID: UUID
    public let key: EngineProfileKey
    public init(profileID: UUID, key: EngineProfileKey) { self.profileID = profileID; self.key = key }
}
public enum EngineWindowPhase: Sendable { case open, closing, closed, stopped }
public enum EngineWindowError: Error { case unavailable, closed, busy, wrongScope }
public enum EnginePageAdoption: Equatable, Sendable { case adopted, refused, busy }

/// Wrap native engine callbacks that may notify application UI. The engine's
/// tab-strip notification guard spans windows, so this scope must as well.
@MainActor public enum EngineNativeEvents {
    private static var depth = 0
    private static var deferred: [UUID: @MainActor () -> Void] = [:]
    public static var isDelivering: Bool { depth > 0 }
    public static func perform<T>(_ action: @MainActor () throws -> T) rethrows -> T {
        depth += 1
        defer {
            depth -= 1
            if depth == 0 {
                let actions = Array(deferred.values); deferred.removeAll()
                for action in actions { action() }
            }
        }
        return try action()
    }
    /// Leaves the native callback stack, and waits again if another delivery
    /// is active when the queued main-actor work gets a turn.
    public static func scheduleAfterDelivery(_ action: @escaping @MainActor () -> Void) {
        afterDelivery(owner: UUID()) {
            Task { @MainActor in
                if isDelivering { scheduleAfterDelivery(action) } else { action() }
            }
        }
    }
    static func afterDelivery(owner: UUID, action: @escaping @MainActor () -> Void) {
        if isDelivering { deferred[owner] = action } else { action() }
    }
    static func cancel(owner: UUID) { deferred.removeValue(forKey: owner) }
}

@MainActor public protocol EngineWindowAuthority: EngineProfileAuthority {
    /// Includes a pending, cancellable quit. Readiness for new profiles may be false.
    var engineIsAlive: Bool { get }
}
@MainActor public protocol EnginePageObject: AnyObject {
    associatedtype Profile: EngineProfileObject
    var enginePageProfile: Profile? { get }
    var enginePageIsClosed: Bool { get }
}
@MainActor public enum EngineWindowEvent<Page: EnginePageObject> {
    case inserted(Page, opener: Page?), removed(Page), activated(Page)
    case closeRequested, closeCancelled, closed, nativeOwnershipChanged
}
@MainActor public protocol EngineWindowSurface: AnyObject {
    associatedtype Profile: EngineProfileObject
    associatedtype Page: EnginePageObject where Page.Profile == Profile
    var isAvailable: Bool { get }
    var isClosed: Bool { get }
    var activeProfile: Profile? { get }
    var eventHandler: (@MainActor (EngineWindowEvent<Page>) -> Void)? { get set }
    func pages(for profile: Profile) -> [Page]
    func createBlank(profile: Profile, foreground: Bool) -> Page?
    func activate(_ page: Page)
    func close(_ page: Page)
    func requestClose()
    func canAdopt(_ page: Page) -> EnginePageAdoption
    func adopt(_ page: Page) -> EnginePageAdoption
}
extension EngineWindowSurface {
    public func canAdopt(_ page: Page) -> EnginePageAdoption { .refused }
    public func adopt(_ page: Page) -> EnginePageAdoption { .refused }
}

/// Owns profile leases until native close confirmation, not a close request.
/// Engine exit must first revoke its authority/shut down the shared profile pool.
@MainActor public final class EngineWindowSession<Provider: EngineProfileProvider, Surface: EngineWindowSurface>: PagePresentationOwner where Provider.Profile == Surface.Profile {
    public typealias Profile = Provider.Profile
    public typealias Page = Surface.Page
    private struct Binding {
        let value: EngineWindowBinding
        let lease: EngineProfileLease<Profile>
    }
    private struct OwnedPage { let page: Page; let profileID: UUID }
    private struct Pending {
        let ticket: UUID
        let task: Task<EngineProfileLease<Profile>, Error>
    }
    private struct Opening { let profileID: UUID; let selectionIntent: UInt64 }
    private struct Selection { let version: UInt64; let context: PageContext }
    public let pageBackendOwnerID = UUID()
    public let surface: Surface
    public let isPrivate: Bool
    public private(set) var phase = EngineWindowPhase.open {
        didSet { if phase != oldValue { phaseVersion &+= 1 } }
    }
    private var phaseVersion: UInt64 = 0
    public var onChange: (@MainActor () -> Void)?
    private var observers: [UUID: @MainActor () -> Void] = [:]
    public func observe(_ callback: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID(); observers[token] = callback; return token
    }
    public func removeObserver(_ token: UUID) { observers.removeValue(forKey: token) }
    private func notifyObservers() {
        for callback in Array(observers.values) { callback() }
        onChange?()
    }
    private let pool: EngineProfilePool<Provider>
    private var bindings: [UUID: Binding] = [:]
    private var pending: [UUID: Pending] = [:]
    private var owned: [ObjectIdentifier: OwnedPage] = [:]
    private var opening: [Opening] = []
    private var activeID: ObjectIdentifier?
    private var activeProfileID: UUID?
    private var selectionVersion: UInt64 = 0
    private var selectionIntentVersion: UInt64 = 0
    private var selectionIntentPageID: ObjectIdentifier?
    private weak var activationBeforeInsertion: Page?
    private var pendingSelection: Selection?
    private var selectionTask: Task<Void, Never>?
    private var selectionWorkVersion: UInt64?

    private init(surface: Surface, pool: EngineProfilePool<Provider>, isPrivate: Bool, binding: Binding? = nil) {
        self.surface = surface; self.pool = pool; self.isPrivate = isPrivate
        if let binding {
            bindings[binding.value.profileID] = binding; activeProfileID = binding.value.profileID
        }
        // Keep leases alive with the actual window even if a UI caller drops
        // its reference. Confirmed close/engine-stop clears this lifetime link.
        surface.eventHandler = { event in self.receive(event) }
    }
    /// Mount startup UI without loading a guessed profile or creating a page.
    /// Bind exact metadata-backed profiles later on this same physical owner.
    public static func createStartup(isPrivate: Bool, pool: EngineProfilePool<Provider>,
                                     onCreated: (@MainActor (EngineWindowSession) -> Void)? = nil,
                                     makeSurface: @MainActor () throws -> Surface) throws -> EngineWindowSession {
        try Task.checkCancellation()
        guard !EngineNativeEvents.isDelivering, pool.isReadyForWindowCreation else { throw EngineWindowError.unavailable }
        let surface = try makeSurface()
        guard surface.eventHandler == nil else { throw EngineWindowError.busy }
        // Even an interrupted factory result needs a tracked close handler.
        let session = EngineWindowSession(surface:surface,pool:pool,isPrivate:isPrivate)
        onCreated?(session)
        do {
            try Task.checkCancellation()
            guard session.phase == .open, surface.isAvailable, !surface.isClosed,
                  pool.isReadyForWindowCreation else { throw EngineWindowError.unavailable }
            return session
        } catch { session.retireFailedCreation(); throw error }
    }
    public static func create(initialBinding: EngineWindowBinding, pool: EngineProfilePool<Provider>,
                              onCreated: (@MainActor (EngineWindowSession) -> Void)? = nil,
                              makeSurface: @MainActor () throws -> Surface) async throws -> EngineWindowSession {
        guard initialBinding.profileID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { throw EngineWindowError.wrongScope }
        let lease = try await pool.acquire(initialBinding.key)
        return try finishCreation(initialBinding: initialBinding, pool: pool, lease: lease,
                                  onCreated: onCreated, makeSurface: makeSurface)
    }
    public static func createNative(initialBinding: EngineWindowBinding, pool: EngineProfilePool<Provider>, profile: Profile,
                                    onCreated: (@MainActor (EngineWindowSession) -> Void)? = nil,
                                    makeSurface: @MainActor () throws -> Surface) throws -> EngineWindowSession {
        guard initialBinding.profileID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { throw EngineWindowError.wrongScope }
        let lease = try pool.acquireNative(initialBinding.key, profile: profile)
        return try finishCreation(initialBinding: initialBinding, pool: pool, lease: lease,
                                  onCreated: onCreated, captureExisting: true, makeSurface: makeSurface)
    }
    private static func finishCreation(initialBinding: EngineWindowBinding, pool: EngineProfilePool<Provider>,
                                       lease: EngineProfileLease<Profile>, onCreated: (@MainActor (EngineWindowSession) -> Void)?,
                                       captureExisting: Bool = false,
                                       makeSurface: @MainActor () throws -> Surface) throws -> EngineWindowSession {
        var created: EngineWindowSession?
        do {
            try Task.checkCancellation()
            guard lease.profile != nil else { throw EngineWindowError.unavailable }
            let surface = try makeSurface()
            guard surface.eventHandler == nil else { throw EngineWindowError.busy }
            let session = EngineWindowSession(surface: surface, pool: pool, isPrivate: initialBinding.key.isPrivate,
                                              binding: Binding(value: initialBinding, lease: lease))
            created = session; onCreated?(session)
            try Task.checkCancellation()
            guard session.phase == .open, surface.isAvailable, !surface.isClosed, lease.profile != nil else { throw EngineWindowError.unavailable }
            if captureExisting, !EngineNativeEvents.isDelivering {
                try session.captureExistingPages(profileID: initialBinding.profileID)
            }
            return session
        } catch {
            if let created { created.retireFailedCreation() }
            else if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery { lease.close() } }
            else { lease.close() }
            throw error
        }
    }
    /// An engine-created Browser may insert pages after returning its empty
    /// host but before deferred Alcove registration. Recover those exact pages;
    /// never create replacements or query the tab strip on its callback stack.
    private func captureExistingPages(profileID: UUID) throws {
        guard !EngineNativeEvents.isDelivering, phase == .open,
              let binding = bindings[profileID], let profile = binding.lease.profile,
              let version = pool.presentationAuthorityVersion,
              surface.isAvailable, !surface.isClosed else { throw EngineWindowError.unavailable }
        let pages = surface.pages(for: profile)
        for page in pages {
            guard phase == .open, bindings[profileID]?.lease === binding.lease,
                  pool.presentationAuthorityVersion == version, binding.lease.profile === profile,
                  surface.isAvailable, !surface.isClosed,
                  phase == .open, bindings[profileID]?.lease === binding.lease,
                  pool.presentationAuthorityVersion == version else { throw EngineWindowError.unavailable }
            _ = register(page, profileID: profileID)
        }
        guard phase == .open, bindings[profileID]?.lease === binding.lease,
              pool.presentationAuthorityVersion == version, binding.lease.profile === profile,
              surface.isAvailable, !surface.isClosed,
              phase == .open, bindings[profileID]?.lease === binding.lease,
              pool.presentationAuthorityVersion == version else { throw EngineWindowError.unavailable }
    }
    /// Retry on the same physical owner after a cancellable interrupted setup.
    public func recoverNativePages(profileID: UUID) throws { try captureExistingPages(profileID: profileID) }
    private func retireFailedCreation() {
        guard phase == .open || phase == .closing else { return }
        if EngineNativeEvents.isDelivering {
            EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.retireFailedCreation() }
            return
        }
        guard pool.hasLiveEngineAuthority else { engineStopped(); return }
        if surface.isClosed { finish(.closed); return }
        guard surface.isAvailable else {
            // Unavailability does not confirm physical destruction. Keep the
            // native handler/owner until close confirmation or engine shutdown,
            // and reject metadata attaching to this failed construction.
            if phase == .open { phase = .closing; cancelPending(); notifyObservers() }
            return
        }
        _ = requestClose()
    }
    public func bind(_ binding: EngineWindowBinding) async throws {
        try Task.checkCancellation()
        guard phase == .open, surface.isAvailable, !surface.isClosed else { throw EngineWindowError.closed }
        guard binding.key.isPrivate == isPrivate,
              binding.profileID != UUID(uuidString: "00000000-0000-0000-0000-000000000000") else { throw EngineWindowError.wrongScope }
        if let current = bindings[binding.profileID] {
            guard current.value == binding else { throw EngineWindowError.wrongScope }
            guard current.lease.profile != nil else { throw EngineWindowError.unavailable }
            return
        }
        guard pending[binding.profileID] == nil else { throw EngineWindowError.busy }
        let ticket = UUID(), pool = pool
        let task = Task { @MainActor in try await pool.acquire(binding.key) }
        pending[binding.profileID] = Pending(ticket: ticket, task: task)
        defer { if pending[binding.profileID]?.ticket == ticket { pending.removeValue(forKey: binding.profileID) } }
        let lease = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        do {
            try Task.checkCancellation()
            guard phase == .open, surface.isAvailable, !surface.isClosed,
                  pending[binding.profileID]?.ticket == ticket, lease.profile != nil else { throw EngineWindowError.closed }
            bindings[binding.profileID] = Binding(value: binding, lease: lease)
            notifyObservers()
        } catch { lease.close(); throw error }
    }
    /// An adoption uses the source's exact loaded account and the same pool.
    /// A profile-wide manager uses the original held normal binding, including
    /// when this window has no page. Selection/document changes do not retarget it.
    public func extensionManagementScope(profileID:UUID)->EngineExtensionCatalogScope<Profile>? {
        guard !EngineNativeEvents.isDelivering,!isPrivate,phase == .open,
              let binding=bindings[profileID],!binding.value.key.isPrivate,
              let profile=binding.lease.profile else{return nil}
        let directory=profile.engineProfileState.storageURL.path
        let current:@MainActor()->Bool = {[weak self,weak profile] in
            guard let self,let profile,!EngineNativeEvents.isDelivering,!self.isPrivate,self.phase == .open,
                  let version=self.pool.presentationAuthorityVersion,
                  self.bindings[profileID]?.lease === binding.lease,
                  binding.lease.profile === profile else{return false}
            let state=profile.engineProfileState
            guard !state.isDestroyed,!state.isPrivate,state.storageURL.path==directory,
                  self.pool.presentationAuthorityVersion==version else{return false}
            return self.phase == .open && self.bindings[profileID]?.lease === binding.lease &&
                self.bindings[profileID]?.value==binding.value && self.pool.presentationAuthorityVersion==version
        }
        guard current() else{return nil}
        return EngineExtensionCatalogScope(profile:profile,directory:directory,isCurrent:current)
    }

    /// The extension service accepts the loaded regular parent. Keep it tied
    /// to this window's exact OTR lease and the transient owner's reservation.
    public func privateExtensionsScope(profileID: UUID, namespace: EnginePrivateExtensionsNamespace) -> EnginePrivateExtensionsScope<Profile>? {
        let windowVersion = phaseVersion
        guard !EngineNativeEvents.isDelivering, isPrivate, phase == .open,
              let binding = bindings[profileID], binding.value.key.isPrivate,
              binding.value.key.storageID == namespace.storageID else { return nil }
        let key = binding.value.key
        let parentKey = EngineProfileKey(storageID: key.storageID, isPrivate: false)
        guard let privateVersion = pool.storageAuthorityVersion(for: key),
              let parentVersion = pool.storageAuthorityVersion(for: parentKey) else { return nil }
        let authorityMatches: @MainActor () -> Bool = { [weak pool] in
            pool?.storageAuthorityVersion(for: key) == privateVersion && pool?.storageAuthorityVersion(for: parentKey) == parentVersion
        }
        guard namespace.isOwnerCurrent(), phaseVersion == windowVersion, authorityMatches(),
              let profile = binding.lease.profile, let parent = pool.cachedRegularParent(forPrivate: key, matching: profile) else { return nil }
        let directory = namespace.directory
        var revoked = false
        let identitiesMatch: @MainActor () -> Bool = { [weak self, weak profile, weak parent] in
            guard let self, let profile, let parent else { return false }
            return self.phaseVersion == windowVersion && authorityMatches() &&
                self.bindings[profileID]?.lease === binding.lease && self.pool.cachedRegularParent(forPrivate: key, matching: profile) === parent
        }
        let ownerCurrent: @MainActor () -> Bool = {
            guard !revoked, identitiesMatch(), namespace.isOwnerCurrent(), identitiesMatch() else { revoked = true; return false }
            return !revoked
        }
        let current: @MainActor () -> Bool = { [weak self, weak profile, weak parent] in
            guard !EngineNativeEvents.isDelivering, let self, let profile, let parent else { return false }
            guard ownerCurrent(), namespace.isCurrent(), ownerCurrent(),
                  self.surface.isAvailable, !self.surface.isClosed, ownerCurrent(),
                  binding.lease.profile === profile, ownerCurrent(),
                  self.pool.loadedRegularParent(for: key, directory: directory) === parent,
                  ownerCurrent(), namespace.isCurrent(), ownerCurrent() else { revoked = true; return false }
            return true
        }
        guard current(), let parentScope = EngineExtensionCatalogScope(profile: parent, directory: directory, isCurrent: current) else { return nil }
        return EnginePrivateExtensionsScope(profile: profile, parent: parent, namespace: namespace, parentScope: parentScope,
                                           isOwnerCurrent: ownerCurrent, isCurrent: current)
    }

    /// The C download service resolves the loaded regular parent by path and
    /// lists that parent plus its OTR contexts. A private caller must supply the
    /// fresh reserved namespace for this exact held private binding.
    public func downloadsScope(profileID:UUID,privateNamespace:EnginePrivateDownloadsNamespace?=nil)->EngineDownloadsScope<Profile>? {
        guard !EngineNativeEvents.isDelivering,phase == .open,
              let binding=bindings[profileID],binding.value.key.isPrivate==isPrivate,
              let profile=binding.lease.profile,let parent=pool.loadedRegularParent(for:binding.value.key) else{return nil}
        let storage=binding.value.key.storageID,directory=parent.engineProfileState.storageURL.path
        if isPrivate {
            guard let privateNamespace,privateNamespace.storageID==storage,privateNamespace.directory==directory,
                  privateNamespace.isCurrent() else{return nil}
        } else if privateNamespace != nil {return nil}
        let current:@MainActor()->Bool = {[weak self,weak profile,weak parent] in
            guard let self,let profile,let parent,!EngineNativeEvents.isDelivering,self.phase == .open,
                  let version=self.pool.presentationAuthorityVersion,self.bindings[profileID]?.lease === binding.lease,
                  binding.lease.profile === profile,self.pool.loadedRegularParent(for:binding.value.key) === parent else{return false}
            let selected=profile.engineProfileState,original=parent.engineProfileState
            guard !selected.isDestroyed,selected.isPrivate==self.isPrivate,selected.storageURL.path==directory,
                  !original.isDestroyed,!original.isPrivate,original.storageURL.path==directory,
                  self.pool.presentationAuthorityVersion==version else{return false}
            if self.isPrivate {
                guard let privateNamespace,privateNamespace.storageID==storage,privateNamespace.directory==directory,
                      privateNamespace.isCurrent() else{return false}
            }
            return self.phase == .open && self.bindings[profileID]?.lease === binding.lease &&
                self.bindings[profileID]?.value==binding.value && self.pool.presentationAuthorityVersion==version
        }
        guard current() else{return nil}
        return EngineDownloadsScope(profile:profile,parent:parent,storageID:storage,directory:directory,isPrivate:isPrivate,
                                    privateNamespace:privateNamespace,isCurrent:current)
    }

    /// This preflight installs no profile binding and creates no native page.
    private func adoptionScope(_ page: Page, from source: EngineWindowSession<Provider,Surface>, expected: PageContext,
                               validating: @MainActor () -> Bool) -> (EngineWindowBinding,Profile)? {
        guard !EngineNativeEvents.isDelivering, validating(), !isPrivate, !source.isPrivate,
              phase == .open, source.phase == .open, pool === source.pool,
              pool.isReadyForWindowCreation, expected.ownerID == source.pageBackendOwnerID,
              !expected.isPrivate, expected.pageID == ObjectIdentifier(page),
              let version = pool.presentationAuthorityVersion,
              let original = source.bindings[expected.profileID], !original.value.key.isPrivate,
              let profile = original.lease.profile,
              source.isPageContextAvailable(expected), source.context(for: page) == expected,
              phase == .open, source.phase == .open, pool.isReadyForWindowCreation,
              pool.presentationAuthorityVersion == version, validating() else { return nil }
        if let existing = bindings[expected.profileID] {
            guard existing.value == original.value, existing.lease.profile === profile else { return nil }
        }
        guard phase == .open, source.phase == .open, pool.isReadyForWindowCreation,
              pool.presentationAuthorityVersion == version,
              source.bindings[expected.profileID]?.lease === original.lease,
              source.isPageContextAvailable(expected), pool.presentationAuthorityVersion == version,
              validating() else { return nil }
        return (original.value,profile)
    }
    public func canAdopt(_ page: Page, from source: EngineWindowSession<Provider,Surface>, expected: PageContext) -> Bool {
        canAdopt(page, from: source, expected: expected, validating: { true })
    }
    func canAdopt(_ page: Page, from source: EngineWindowSession<Provider,Surface>, expected: PageContext,
                  validating: @MainActor () -> Bool) -> Bool {
        if source === self {
            return !EngineNativeEvents.isDelivering && validating() && phase == .open &&
                expected.pageID == ObjectIdentifier(page) && isPageContextAvailable(expected) && validating()
        }
        guard let before = adoptionScope(page, from: source, expected: expected, validating: validating) else { return false }
        guard surface.canAdopt(page) == .adopted,
              let after = adoptionScope(page, from: source, expected: expected, validating: validating) else { return false }
        return before.0 == after.0 && before.1 === after.1
    }
    public func adopt(_ page: Page, from source: EngineWindowSession<Provider,Surface>, expected: PageContext) -> EnginePageAdoption {
        adopt(page, from: source, expected: expected, validating: { true })
    }
    func adopt(_ page: Page, from source: EngineWindowSession<Provider,Surface>, expected: PageContext,
               validating: @MainActor () -> Bool) -> EnginePageAdoption {
        if source === self { return canAdopt(page, from: source, expected: expected, validating: validating) ? .adopted : .refused }
        guard let before = adoptionScope(page, from: source, expected: expected, validating: validating) else { return .refused }
        let permitted = surface.canAdopt(page)
        guard permitted == .adopted else { return permitted }
        guard let checked = adoptionScope(page, from: source, expected: expected, validating: validating),
              checked.0 == before.0, checked.1 === before.1 else { return .refused }
        if bindings[expected.profileID] == nil {
            do {
                let lease = try pool.acquireNative(before.0.key, profile: before.1)
                guard let current = adoptionScope(page, from: source, expected: expected, validating: validating),
                      current.0 == before.0, current.1 === before.1 else { lease.close(); return .refused }
                if let existing = bindings[expected.profileID] {
                    lease.close()
                    guard existing.value == before.0, existing.lease.profile === before.1 else { return .refused }
                } else {
                    bindings[expected.profileID] = Binding(value: before.0, lease: lease)
                    notifyObservers()
                }
            } catch { return .refused }
        }
        guard let current = adoptionScope(page, from: source, expected: expected, validating: validating),
              current.0 == before.0, current.1 === before.1 else { return .refused }
        opening.append(Opening(profileID: expected.profileID, selectionIntent: selectionIntentVersion))
        defer { opening.removeLast() }
        let result = surface.adopt(page)
        guard result == .adopted else { return result }
        // Keep identity after native mutation even if availability was revoked
        // by a callback. Ordinary context queries still validate actual native
        // membership and the live profile lease before granting any access.
        guard phase == .open, pool.hasLiveEngineAuthority,
              bindings[expected.profileID]?.value == before.0 else { return .refused }
        let identity = ObjectIdentifier(page)
        if let old = owned[identity], old.page !== page || old.profileID != expected.profileID { return .refused }
        owned[identity] = OwnedPage(page: page, profileID: expected.profileID)
        notifyObservers()
        return .adopted
    }
    /// Cache identity only; never a page-command/presentation capability.
    func adoptedContext(for page: Page, profileID: UUID) -> PageContext? {
        guard phase == .open, pool.hasLiveEngineAuthority, !isPrivate,
              let record = owned[ObjectIdentifier(page)], record.page === page,
              record.profileID == profileID else { return nil }
        return PageContext(ownerID: pageBackendOwnerID, profileID: profileID,
                           pageID: ObjectIdentifier(page), isPrivate: false)
    }
    private func actualMember(_ page: Page, profile: Profile) -> Bool {
        surface.isAvailable && !surface.isClosed && !page.enginePageIsClosed &&
            !profile.engineProfileState.isDestroyed && page.enginePageProfile === profile &&
            surface.pages(for: profile).contains(where: { $0 === page })
    }
    public func context(for page: Page) -> PageContext? {
        guard phase == .open || phase == .closing, let record = owned[ObjectIdentifier(page)], record.page === page,
              let binding = bindings[record.profileID], let profile = binding.lease.profile,
              actualMember(page, profile: profile) else { return nil }
        return PageContext(ownerID: pageBackendOwnerID, profileID: record.profileID,
                           pageID: ObjectIdentifier(page), isPrivate: isPrivate)
    }
    public func isPageContextAvailable(_ context: PageContext) -> Bool {
        guard phase == .open, let version = pool.presentationAuthorityVersion, let record = owned[context.pageID] else { return false }
        return self.context(for:record.page) == context && phase == .open && pool.presentationAuthorityVersion == version
    }
    public func presentationContext(for page: Page) -> PageContext? {
        guard phase == .open || phase == .closing, let version = pool.presentationAuthorityVersion,
              let record = owned[ObjectIdentifier(page)], record.page === page,
              let binding = bindings[record.profileID], let profile = binding.lease.presentationProfile,
              actualMember(page,profile:profile), phase == .open || phase == .closing,
              pool.presentationAuthorityVersion == version, owned[ObjectIdentifier(page)]?.page === page,
              bindings[record.profileID]?.lease === binding.lease, binding.lease.presentationProfile === profile,
              actualMember(page,profile:profile), phase == .open || phase == .closing,
              pool.presentationAuthorityVersion == version, owned[ObjectIdentifier(page)]?.page === page,
              bindings[record.profileID]?.lease === binding.lease else { return nil }
        return PageContext(ownerID:pageBackendOwnerID,profileID:record.profileID,pageID:ObjectIdentifier(page),isPrivate:isPrivate)
    }
    public func isPageContextPresentable(_ context: PageContext) -> Bool {
        guard let record = owned[context.pageID] else { return false }
        return presentationContext(for:record.page) == context
    }
    public var activePage: Page? {
        guard pendingSelection == nil, let activeID, let page = owned[activeID]?.page, context(for: page) != nil,
              let profile = page.enginePageProfile, surface.activeProfile === profile else { return nil }
        return page
    }
    @discardableResult private func register(_ page: Page, profileID: UUID) -> Bool {
        guard phase == .open, let binding = bindings[profileID], let profile = binding.lease.profile,
              actualMember(page, profile: profile) else { return false }
        let identity = ObjectIdentifier(page)
        if let existing = owned[identity] { return existing.page === page && existing.profileID == profileID }
        owned[identity] = OwnedPage(page: page, profileID: profileID); notifyObservers(); return true
    }
    private func attribution(for page: Page, opener: Page?) -> UUID? {
        if let existing = owned[ObjectIdentifier(page)] { return existing.profileID }
        if let intent = opening.last { return intent.profileID }
        if let opener { return context(for: opener)?.profileID }
        guard let profile = page.enginePageProfile else { return nil }
        if let activeProfileID, bindings[activeProfileID]?.lease.profile === profile { return activeProfileID }
        let matches = bindings.filter { $0.value.lease.profile === profile }.map(\.key)
        return matches.count == 1 ? matches[0] : nil
    }
    public func createBlank(profileID: UUID, foreground: Bool) -> Page? {
        guard !EngineNativeEvents.isDelivering, phase == .open, let binding = bindings[profileID], let profile = binding.lease.profile,
              surface.isAvailable, !surface.isClosed else { return nil }
        let intent = Opening(profileID: profileID, selectionIntent: selectionIntentVersion)
        opening.append(intent); defer { opening.removeLast() }
        guard let page = surface.createBlank(profile: profile, foreground: foreground) else { return nil }
        guard register(page, profileID: profileID), context(for: page) != nil else {
            if owned[ObjectIdentifier(page)] == nil, actualMember(page, profile: profile) { surface.close(page) }
            return nil
        }
        if foreground, selectionIntentVersion == intent.selectionIntent { _ = select(page) }
        return context(for: page) == nil ? nil : page
    }
    @discardableResult public func select(_ page: Page) -> Bool {
        guard phase == .open, let before = context(for: page) else { return false }
        cancelSelection(); selectionIntentPageID = ObjectIdentifier(page)
        let intent = selectionIntentVersion
        if EngineNativeEvents.isDelivering {
            pendingSelection = Selection(version: intent, context: before)
            EngineNativeEvents.afterDelivery(owner: pageBackendOwnerID) { [weak self] in self?.scheduleSelection() }
            return true
        }
        return activate(page, context: before, intent: intent)
    }
    private func activate(_ page: Page, context before: PageContext, intent: UInt64) -> Bool {
        guard phase == .open, selectionIntentVersion == intent, context(for: page) == before else { return false }
        let version = selectionVersion
        surface.activate(page)
        guard phase == .open, selectionIntentVersion == intent, context(for: page) == before, let profile = page.enginePageProfile,
              surface.activeProfile === profile else { return false }
        let identity = ObjectIdentifier(page)
        if selectionVersion != version { return activeID == identity && activeProfileID == before.profileID }
        setActive(page, context: before); return true
    }
    private func cancelSelection() {
        selectionIntentVersion &+= 1; selectionIntentPageID = nil; pendingSelection = nil
        activationBeforeInsertion = nil
        selectionTask?.cancel(); EngineNativeEvents.cancel(owner: pageBackendOwnerID)
    }
    private func scheduleSelection() {
        guard phase == .open, let request = pendingSelection, selectionWorkVersion != request.version else { return }
        selectionTask?.cancel(); selectionWorkVersion = request.version
        selectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.selectionWorkVersion == request.version { self.selectionWorkVersion = nil; self.selectionTask = nil }
            }
            guard !Task.isCancelled, self.phase == .open, self.selectionIntentVersion == request.version,
                  self.pendingSelection?.version == request.version else { return }
            if EngineNativeEvents.isDelivering {
                EngineNativeEvents.afterDelivery(owner: self.pageBackendOwnerID) { [weak self] in self?.scheduleSelection() }
                return
            }
            self.pendingSelection = nil
            guard let page = self.owned[request.context.pageID]?.page, self.context(for: page) == request.context else {
                self.notifyObservers(); return
            }
            let version = self.selectionVersion
            _ = self.activate(page, context: request.context, intent: request.version)
            if self.selectionIntentVersion == request.version, self.selectionVersion == version { self.notifyObservers() }
        }
    }
    private func setActive(_ page: Page, context: PageContext) {
        let identity = ObjectIdentifier(page)
        guard activeID != identity || activeProfileID != context.profileID else { return }
        activeID = identity; activeProfileID = context.profileID; selectionVersion &+= 1; notifyObservers()
    }
    @discardableResult public func closeCurrentOrWindow() -> Bool {
        guard phase == .open, !EngineNativeEvents.isDelivering else { return false }
        guard let activeID else { return requestClose() }
        guard let page = activePage, ObjectIdentifier(page) == activeID else { return false }
        surface.close(page); return true
    }
    @discardableResult public func requestClose() -> Bool {
        guard !EngineNativeEvents.isDelivering, phase == .open, surface.isAvailable, !surface.isClosed else { return false }
        phase = .closing; cancelPending(); notifyObservers()
        guard phase == .closing, surface.isAvailable, !surface.isClosed else { return false }
        surface.requestClose(); return true
    }
    private func cancelPending() {
        cancelSelection()
        let requests = Array(pending.values); pending.removeAll()
        for request in requests { request.task.cancel() }
    }
    private func finish(_ finalPhase: EngineWindowPhase) {
        guard phase != .closed, phase != .stopped else { return }
        phase = finalPhase; surface.eventHandler = nil; cancelPending()
        owned.removeAll(); activeID = nil; activeProfileID = nil
        let leases = bindings.values.map(\.lease); bindings.removeAll()
        for lease in leases { lease.close() }
        pool.reconcileRetiredProfiles(); notifyObservers(); observers.removeAll(); onChange = nil
    }
    /// The coordinator must mark engine authority unavailable before this call.
    public func engineStopped() { finish(.stopped) }
    private func receive(_ event: EngineWindowEvent<Page>) {
        guard phase != .closed, phase != .stopped else { return }
        EngineNativeEvents.perform { handle(event) }
    }
    private func handle(_ event: EngineWindowEvent<Page>) {
        switch event {
        case .inserted(let page, let opener):
            if let profileID = attribution(for: page, opener: opener), register(page, profileID: profileID),
               activationBeforeInsertion === page {
                activationBeforeInsertion = nil
                handle(.activated(page))
            }
        case .removed(let page):
            if activationBeforeInsertion === page { activationBeforeInsertion = nil }
            guard let record = owned[ObjectIdentifier(page)] else { return }
            if let profile = page.enginePageProfile, actualMember(page, profile: profile) { return }
            owned.removeValue(forKey: ObjectIdentifier(record.page))
            if activeID == ObjectIdentifier(page) { activeID = nil }
            notifyObservers()
        case .activated(let page):
            // Chromium's Browser observer may report its active tab before
            // the later tab-strip observer reports insertion to the host.
            if owned[ObjectIdentifier(page)] == nil {
                let previous = activationBeforeInsertion, selection = selectionVersion, intent = selectionIntentVersion
                guard phase == .open, !page.enginePageIsClosed, let profile = page.enginePageProfile,
                      surface.activeProfile === profile, phase == .open, selectionVersion == selection,
                      selectionIntentVersion == intent, activationBeforeInsertion === previous,
                      owned[ObjectIdentifier(page)] == nil else { return }
                activationBeforeInsertion = page
                return
            }
            guard let context = context(for: page), let profile = page.enginePageProfile,
                  surface.activeProfile === profile else { return }
            if let intent = opening.last, selectionIntentVersion != intent.selectionIntent,
               let selected = selectionIntentPageID, selected != ObjectIdentifier(page),
               let intended = owned[selected]?.page, self.context(for: intended) != nil { return }
            activationBeforeInsertion = nil
            let hadPending = pendingSelection != nil
            if let pendingSelection {
                if pendingSelection.context.pageID != ObjectIdentifier(page) { cancelSelection() }
                else {
                    self.pendingSelection = nil; selectionTask?.cancel(); EngineNativeEvents.cancel(owner: pageBackendOwnerID)
                }
            }
            let version = selectionVersion
            setActive(page, context: context)
            if hadPending, selectionVersion == version { notifyObservers() }
        case .closeRequested:
            if phase == .open { phase = .closing; cancelPending(); notifyObservers() }
        case .closeCancelled:
            if phase == .closing { phase = .open; notifyObservers() }
        case .closed: finish(.closed)
        case .nativeOwnershipChanged: pool.reconcileRetiredProfiles()
        }
    }
}
