import Foundation
import BrowserCore

enum BrowserProfileWindowState: Equatable { case open, closing, closed, unavailable }
enum BrowserPrivateExtensionsPreparationError: Error { case timedOut }

@MainActor protocol BrowserProfileBindingRuntime: AnyObject {
    var isReady: Bool { get }
    var isAlive: Bool { get }
    var reservedPrivateStorage: Set<UUID> { get }
    var pendingNativeStorage: Set<UUID> { get }
    func observe(_ callback: @escaping @MainActor () -> Void) -> UUID
    func removeObserver(_ id: UUID)
    /// Cache-only, including when called during native event delivery.
    func publishStorage(_ ids: Set<UUID>) throws
    func windowState(ownerID: UUID, isPrivate: Bool) -> BrowserProfileWindowState
    func bind(_ binding: EngineWindowBinding, ownerID: UUID) async throws
    func source(ownerID: UUID, modelID: ObjectIdentifier, isPrivate: Bool) throws -> any BrowserPageSource
    func releaseSource(ownerID: UUID)
    func reservePrivateStorage(excluding: Set<UUID>) throws -> UUID
    func retirePrivateStorage(_ id: UUID)
    func privateDownloadsNamespace(storageID:UUID,validating:@escaping @MainActor()->Bool)->EnginePrivateDownloadsNamespace?
    func privateExtensionsNamespace(storageID: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateExtensionsNamespace?
    func stop()
}
extension BrowserProfileBindingRuntime {
    var pendingNativeStorage: Set<UUID> { [] }
    func privateDownloadsNamespace(storageID:UUID,validating:@escaping @MainActor()->Bool)->EnginePrivateDownloadsNamespace? {nil}
    func privateExtensionsNamespace(storageID: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateExtensionsNamespace? { nil }
}

/// Converts durable metadata authority into exact native-window bindings. It
/// owns no engine, browser account database, physical page or default profile.
@MainActor final class BrowserProfileBindings {
    private struct Snapshot: Equatable {
        let authorized: Bool, ready: Bool
        let targets: [UUID]
        let privateParent: UUID?
    }
    @MainActor private final class Entry {
        weak var store: BrowserStore?
        weak var writer: BrowserStore?
        let ownerID: UUID, modelID: ObjectIdentifier, isPrivate: Bool
        var storeObservation: UUID?, writerObservation: UUID?
        var privateParent: UUID?, generation = UUID()
        var borrowsPrivateParent = false
        var privateExtensionsTarget: UUID?
        var privateExtensionsPreparations: [UUID: CheckedContinuation<UUID, Error>] = [:]
        var prepareSource: (@MainActor (any BrowserPageSource) throws -> Void)?
        var snapshot: Snapshot?, completed: Snapshot?, failed: Snapshot?
        var task: Task<Void, Never>?
        var draining: Task<Void, Never>?
        init(store: BrowserStore, ownerID: UUID) {
            self.store = store; self.ownerID = ownerID; isPrivate = store.isPrivate
            let writer = store.isPrivate ? store : store.metadataWriter
            self.writer = writer; modelID = ObjectIdentifier(writer)
        }
        func completePrivateExtensionsPreparations(_ result: Result<UUID, Error>) {
            let preparations = privateExtensionsPreparations.values
            privateExtensionsPreparations.removeAll()
            for preparation in preparations { preparation.resume(with: result) }
        }
    }
    private let runtime: any BrowserProfileBindingRuntime
    private var entries: [UUID: Entry] = [:]
    private var normalDomain: URL?
    private var runtimeObservation: UUID?, operationObservation: UUID?
    private var published: Set<UUID>?
    private var stopped = false, refreshing = false, refreshAgain = false
    private let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    init(runtime: any BrowserProfileBindingRuntime) {
        self.runtime = runtime
        runtimeObservation = runtime.observe { [weak self] in self?.reconcile() }
        operationObservation = ProfileDataOperations.shared.observe { [weak self] in self?.reconcile() }
    }
    func register(store: BrowserStore, ownerID: UUID, nativePrivateBinding: EngineWindowBinding? = nil,
                  prepareSource: (@MainActor (any BrowserPageSource) throws -> Void)? = nil) throws {
        guard !stopped, runtime.isAlive, store.pageEngine == .chromium, store.acceptsNewRuntimeWork,
              entries[ownerID] == nil, !entries.values.contains(where: { $0.store === store }),
              runtime.windowState(ownerID: ownerID, isPrivate: store.isPrivate) == .open,
              BrowserNativeWindowHost.currentOwner(for: store).map({ $0 == ownerID }) ?? true else { throw BrowserPageSourceError.wrongScope }
        if !store.isPrivate {
            let domain = store.metadataWriter.sessionURL.standardizedFileURL.resolvingSymlinksInPath()
            guard normalDomain == nil || normalDomain == domain else { throw BrowserPageSourceError.wrongScope }
            normalDomain = domain
        }
        let entry = Entry(store: store, ownerID: ownerID)
        if let binding = nativePrivateBinding {
            guard store.isPrivate, binding.key.isPrivate, binding.profileID == BrowserProfile.defaultID,
                  binding.key.storageID != zero else { throw BrowserPageSourceError.wrongScope }
            entry.privateParent = binding.key.storageID; entry.borrowsPrivateParent = true
        }
        entry.prepareSource = prepareSource
        store.nativeProfileBindingReady = false; store.nativeProfileAuthorityValid = false
        entries[ownerID] = entry
        entry.storeObservation = store.observeProfileState { [weak self] in self?.reconcile() }
        if let writer = entry.writer, writer !== store {
            entry.writerObservation = writer.observeProfileState { [weak self] in self?.reconcile() }
        }
        reconcile()
    }
    func retire(store: BrowserStore, ownerID: UUID) {
        guard let entry = entries[ownerID], entry.store === store else { return }
        entries.removeValue(forKey: ownerID); dispose(entry); reconcile()
    }
    func retry(ownerID: UUID) {
        guard !stopped, let entry = entries[ownerID], !EngineNativeEvents.isDelivering else { return }
        entry.failed = nil; entry.completed = nil; reconcile()
    }
    func refresh() { reconcile() }
    func stop() {
        guard !stopped else { return }; stopped = true
        if let runtimeObservation { runtime.removeObserver(runtimeObservation) }; runtimeObservation = nil
        if let operationObservation { ProfileDataOperations.shared.removeObserver(operationObservation) }; operationObservation = nil
        let old = Array(entries.values); entries.removeAll()
        old.forEach(dispose)
        if runtime.isAlive { try? runtime.publishStorage([]) }
        let runtime = runtime
        if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery { runtime.stop() } }
        else { runtime.stop() }
    }
    /// Only the exact private owner may attest its fresh reserved parent group.
    /// Borrowed native children must seed the same privateParent and keep that
    /// reservation active until the group's last owner retires.
    func privateDownloadsNamespace(ownerID:UUID,profileID:UUID)->EnginePrivateDownloadsNamespace? {
        guard let owner = privateNamespaceOwner(ownerID: ownerID, profileID: profileID) else { return nil }
        return runtime.privateDownloadsNamespace(storageID: owner.storageID, validating: owner.isCurrent)
    }
    func privateExtensionsNamespace(ownerID: UUID, profileID: UUID) -> EnginePrivateExtensionsNamespace? {
        guard let owner = privateNamespaceOwner(ownerID: ownerID, profileID: profileID) else { return nil }
        return runtime.privateExtensionsNamespace(storageID: owner.storageID, validating: owner.isCurrent)
    }
    /// A private installation can prepare its exact profile before navigation.
    /// The ordinary binder owns reservation, source attachment, and retirement.
    func preparePrivateExtensionsNamespace(ownerID: UUID, profileID: UUID,
                                           timeout: Duration = .seconds(30)) async throws -> EnginePrivateExtensionsNamespace {
        try Task.checkCancellation()
        guard !EngineNativeEvents.isDelivering, !stopped, runtime.isReady,
              let entry = entries[ownerID], entry.isPrivate, let store = entry.store,
              store.isPrivate, store.activeProfileID == profileID, store.acceptsNewRuntimeWork,
              runtime.windowState(ownerID: ownerID, isPrivate: true) == .open else { throw BrowserPageSourceError.unavailable }
        let ticket = UUID()
        let deadline = Task { @MainActor [weak entry] in
            do { try await Task.sleep(for: timeout) }
            catch { return }
            entry?.privateExtensionsPreparations.removeValue(forKey: ticket)?.resume(throwing: BrowserPrivateExtensionsPreparationError.timedOut)
        }
        defer { deadline.cancel() }
        let generation: UUID = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                entry.privateExtensionsPreparations[ticket] = continuation
                entry.privateExtensionsTarget = profileID
                entry.failed = nil
                reconcile()
            }
        } onCancel: {
            Task { @MainActor [weak entry] in
                entry?.privateExtensionsPreparations.removeValue(forKey: ticket)?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        guard entries[ownerID] === entry, entry.generation == generation,
              let namespace = privateExtensionsNamespace(ownerID: ownerID, profileID: profileID) else { throw BrowserPageSourceError.unavailable }
        return namespace
    }
    private func privateNamespaceOwner(ownerID: UUID, profileID: UUID) -> (storageID: UUID, isCurrent: @MainActor () -> Bool)? {
        guard !EngineNativeEvents.isDelivering,!stopped,let entry=entries[ownerID],entry.isPrivate,
              let store=entry.store,store.isPrivate,store.activeProfileID==profileID,
              let expected=entry.snapshot,entry.completed==expected,expected.ready,
              let parent=entry.privateParent,!knownNormalIDs.contains(parent) else{return nil}
        let generation=entry.generation
        let current:@MainActor()->Bool = {[weak self,weak entry,weak store] in
            guard let self,let entry,let store,!self.stopped,self.entries[ownerID] === entry,entry.store === store,
                  entry.isPrivate,store.isPrivate,store.activeProfileID==profileID,entry.privateParent==parent,
                  entry.completed==expected,entry.snapshot==expected,!self.knownNormalIDs.contains(parent) else{return false}
            // Callback-safe group authority: snapshot uses cached logical
            // models/window phases only. Do not use current(), whose command
            // fence deliberately rejects native event delivery.
            return entry.generation==generation && self.runtime.isReady &&
                store.nativeProfileAuthorityValid && store.nativeProfileBindingReady &&
                self.snapshot(entry,accounts:[])==expected
        }
        guard current() else{return nil}
        return (parent, current)
    }
    private func dispose(_ entry: Entry) {
        entry.generation = UUID(); entry.task?.cancel(); entry.task = nil
        entry.draining?.cancel(); entry.draining = nil
        entry.completePrivateExtensionsPreparations(.failure(BrowserPageSourceError.unavailable))
        entry.store?.nativeProfileAuthorityValid = false; entry.store?.nativeProfileBindingReady = false
        if let id = entry.storeObservation { entry.store?.removeProfileStateObserver(id) }
        if let id = entry.writerObservation { entry.writer?.removeProfileStateObserver(id) }
        let runtime = runtime, owner = entry.ownerID, parent = entry.borrowsPrivateParent ? nil : entry.privateParent
        let cleanup: @MainActor () -> Void = { [weak store = entry.store] in
            if store?.pageSourceOwnerID == owner { store?.detachPageSource() }
            runtime.releaseSource(ownerID: owner)
            if let parent { runtime.retirePrivateStorage(parent) }
        }
        if EngineNativeEvents.isDelivering { EngineNativeEvents.scheduleAfterDelivery(cleanup) } else { cleanup() }
    }
    private var knownNormalIDs: Set<UUID> {
        Set(entries.values.filter { !$0.isPrivate }.flatMap { $0.writer?.profiles.map(\.id) ?? [] })
    }
    private func normalAccounts(_ entry: Entry) -> Set<UUID> {
        guard !entry.isPrivate, let writer = entry.writer, let store = entry.store,
              store.metadataWriter === writer, ObjectIdentifier(writer) == entry.modelID,
              writer.sessionURL.standardizedFileURL.resolvingSymlinksInPath() == normalDomain,
              writer.acceptsNewRuntimeWork, writer.savingEnabled, !writer.awaitingInitialMetadata, !writer.profileInUse,
              writer.vault != nil, let ownership = writer.metadataOwnership else { return [] }
        do { try ownership.validate() } catch { return [] }
        return Set(writer.profiles.filter {
            $0.id != zero && writer.persistedProfileIDs.contains($0.id) && !writer.profileUnavailable($0.id) &&
            writer.deletingProfileID != $0.id && !runtime.reservedPrivateStorage.contains($0.id)
        }.map(\.id))
    }
    private func snapshot(_ entry: Entry, accounts: Set<UUID>) -> Snapshot {
        guard let store = entry.store, let writer = entry.writer else { return Snapshot(authorized: false, ready: false, targets: [], privateParent: entry.privateParent) }
        var targets = Set(store.visiblePaneIDs.compactMap { id -> UUID? in
            guard let tab = store.tab(id), !tab.url.isEmpty, !EaselRoute.isNative(tab.url),
                  store.windowGroup.map({ $0.presentation(tabID: id, in: store) == .owned }) ?? true else { return nil }
            return store.profileID(for: id)
        })
        if let target = entry.privateExtensionsTarget { targets.insert(target) }
        let state = runtime.windowState(ownerID: entry.ownerID, isPrivate: entry.isPrivate)
        let ownerMatches = BrowserNativeWindowHost.currentOwner(for: store).map({ $0 == entry.ownerID }) ?? true
        let modelMatches = ObjectIdentifier(entry.isPrivate ? store : store.metadataWriter) == entry.modelID
        let accountMatches = entry.isPrivate ? (entry.borrowsPrivateParent || (entry.privateParent.map { !knownNormalIDs.contains($0) } ?? true)) :
            accounts.contains(store.activeProfileID) && targets.allSatisfy(accounts.contains)
        let authorized = runtime.isAlive && store.acceptsNewRuntimeWork && writer.acceptsNewRuntimeWork &&
            ownerMatches && modelMatches && store.isPrivate == entry.isPrivate &&
            (state == .open || state == .closing) && accountMatches &&
            (entry.isPrivate || (store.savingEnabled && !store.awaitingInitialMetadata && !store.profileInUse))
        return Snapshot(authorized: authorized, ready: authorized && runtime.isReady && state == .open,
                        targets: targets.sorted { $0.uuidString < $1.uuidString }, privateParent: entry.privateParent)
    }
    private func reconcile() {
        guard !stopped else { return }
        guard !refreshing else {
            // A synchronous close or quit can cancel before this reconciliation
            // unwinds. Fail current requests at the observed loss of authority.
            for entry in entries.values where !entry.privateExtensionsPreparations.isEmpty {
                if !runtime.isReady || runtime.windowState(ownerID: entry.ownerID, isPrivate: true) != .open {
                    entry.completePrivateExtensionsPreparations(.failure(BrowserPageSourceError.unavailable))
                }
            }
            refreshAgain = true
            return
        }
        guard runtime.isAlive else { stop(); return }
        refreshing = true
        defer {
            refreshing = false
            for entry in entries.values { resolvePrivateExtensionsPreparation(entry) }
        }
        repeat {
            refreshAgain = false
            var available: Set<UUID> = []
            for entry in Array(entries.values) {
                let state = runtime.windowState(ownerID: entry.ownerID, isPrivate: entry.isPrivate)
                if entry.store == nil || state == .closed || state == .unavailable {
                    entries.removeValue(forKey: entry.ownerID); dispose(entry); continue
                }
                let accounts = normalAccounts(entry), next = snapshot(entry, accounts: accounts)
                available.formUnion(accounts)
                if entry.isPrivate, next.authorized, let parent = entry.privateParent { available.insert(parent) }
                entry.store?.nativeProfileAuthorityValid = next.authorized
                if entry.snapshot != next {
                    entry.generation = UUID(); pause(entry)
                    entry.snapshot = next; entry.completed = nil; entry.failed = nil
                    entry.store?.nativeProfileBindingReady = false
                }
                if !next.ready { entry.store?.nativeProfileBindingReady = false }
                else if entry.completed == next { entry.store?.nativeProfileBindingReady = true }
                else if entry.task == nil && entry.failed != next { schedule(entry, snapshot: next) }
            }
            available.formUnion(runtime.pendingNativeStorage)
            if published != available {
                published = available
                do { try runtime.publishStorage(available) }
                catch {
                    for entry in entries.values {
                        entry.store?.nativeProfileAuthorityValid = false; entry.store?.nativeProfileBindingReady = false
                        entry.failed = entry.snapshot; pause(entry)
                    }
                    // A failed cache publication is not a reason to retry from
                    // its own observation. A later authority change retries.
                    break
                }
            }
        } while refreshAgain && !stopped
    }
    private func resolvePrivateExtensionsPreparation(_ entry: Entry) {
        guard !entry.privateExtensionsPreparations.isEmpty else { return }
        guard let expected = entry.snapshot, expected.ready, entry.failed != expected else {
            entry.completePrivateExtensionsPreparations(.failure(BrowserPageSourceError.unavailable))
            return
        }
        if entry.completed == expected, expected.privateParent != nil {
            entry.completePrivateExtensionsPreparations(.success(entry.generation))
        }
    }
    private func current(_ owner: UUID, generation: UUID, expected: Snapshot) -> Bool {
        guard !stopped, !Task.isCancelled, let entry = entries[owner], entry.generation == generation,
              entry.snapshot == expected, !EngineNativeEvents.isDelivering else { return false }
        return snapshot(entry, accounts: normalAccounts(entry)) == expected && expected.ready
    }
    private func schedule(_ entry: Entry, snapshot: Snapshot) {
        let owner = entry.ownerID, generation = entry.generation, runtime = runtime, isPrivate = entry.isPrivate
        let draining = entry.draining; entry.draining = nil
        entry.task = Task { @MainActor [weak self] in
            // Cancellation resumes the old acquisition asynchronously. Its
            // session must remove that pending ticket before the next bind.
            // The predecessor retains values/runtime, never this model or UI.
            if let draining { await draining.value }
            if EngineNativeEvents.isDelivering {
                EngineNativeEvents.scheduleAfterDelivery { [weak self] in self?.reschedule(owner, generation: generation) }; return
            }
            guard self?.current(owner, generation: generation, expected: snapshot) == true else { return }
            if isPrivate && !snapshot.targets.isEmpty && snapshot.privateParent == nil {
                self?.reserveParent(owner, generation: generation, expected: snapshot); return
            }
            do {
                for profile in snapshot.targets {
                    let storage = isPrivate ? snapshot.privateParent! : profile
                    try await runtime.bind(EngineWindowBinding(profileID: profile, key: EngineProfileKey(storageID: storage, isPrivate: isPrivate)), ownerID: owner)
                    guard self?.current(owner, generation: generation, expected: snapshot) == true else { return }
                }
                self?.finish(owner, generation: generation, expected: snapshot)
            } catch { self?.failed(owner, generation: generation, expected: snapshot) }
        }
    }
    private func pause(_ entry: Entry) {
        if let task = entry.task { entry.draining = task; task.cancel() }
        entry.task = nil
    }
    private func reschedule(_ owner: UUID, generation: UUID) {
        guard let entry = entries[owner], entry.generation == generation else { return }
        entry.task = nil; reconcile()
    }
    private func reserveParent(_ owner: UUID, generation: UUID, expected: Snapshot) {
        let liveParents = Set(entries.values.compactMap(\.privateParent))
        let excluded = knownNormalIDs.union(liveParents).union([zero])
        do {
            let parent = try runtime.reservePrivateStorage(excluding: excluded)
            guard !excluded.contains(parent), current(owner, generation: generation, expected: expected), let entry = entries[owner] else {
                runtime.retirePrivateStorage(parent); return
            }
            entry.privateParent = parent; entry.task = nil; reconcile()
        } catch { failed(owner, generation: generation, expected: expected) }
    }
    private func finish(_ owner: UUID, generation: UUID, expected: Snapshot) {
        guard current(owner, generation: generation, expected: expected), let entry = entries[owner], let store = entry.store else { return }
        do {
            let source = try runtime.source(ownerID: owner, modelID: entry.modelID, isPrivate: entry.isPrivate)
            guard current(owner, generation: generation, expected: expected) else { return }
            try store.attachPageSource(source, ownerID: owner)
            guard current(owner, generation: generation, expected: expected) else { return }
            try entry.prepareSource?(source)
            guard current(owner, generation: generation, expected: expected) else { return }
            entry.completed = expected; entry.task = nil
            store.nativeProfileBindingReady = true; store.resumeNativeInitialClaim(); store.scheduleNativePages()
            resolvePrivateExtensionsPreparation(entry)
        } catch { failed(owner, generation: generation, expected: expected) }
    }
    private func failed(_ owner: UUID, generation: UUID, expected: Snapshot) {
        guard current(owner, generation: generation, expected: expected), let entry = entries[owner] else { return }
        entry.task = nil; entry.failed = expected; entry.store?.nativeProfileBindingReady = false
        entry.store?.message = "Couldn’t prepare this browser profile. Try another Space or reopen the window."
        resolvePrivateExtensionsPreparation(entry)
    }
}
