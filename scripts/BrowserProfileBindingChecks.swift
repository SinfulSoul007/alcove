import AppKit
import CryptoKit
import BrowserCore

@MainActor private final class ProfileBindingFixture: BrowserProfileBindingRuntime {
    typealias Application = EngineApplication<WindowProfiles, WindowSurface>
    private struct Model { weak var store: BrowserStore? }
    let application: Application, provider: WindowProfiles
    let transientDirectories: EngineTransientProfileDirectories
    var sessions: [UUID: Application.Session] = [:]
    private var models: [UUID: Model] = [:]
    var sources: [UUID: SourceFixture] = [:]
    var published: Set<UUID> = [], publications = 0, sourceCalls = 0, deliveryCalls = 0
    var binds: [(UUID, EngineWindowBinding)] = [], sourceModels: [ObjectIdentifier] = []
    var retired: Set<UUID> = [], released: [UUID] = [], stopped = false
    var reservedPrivateStorage: Set<UUID> = []
    var nextReservation: UUID?
    var onSource: (() -> Void)?
    var bindErrors: [String] = []
    var isReady: Bool { application.engineIsReady }
    var isAlive: Bool { application.engineIsAlive }
    init(root: URL) throws {
        let root = root.resolvingSymlinksInPath()
        application = try Application(root: root); provider = WindowProfiles(root)
        transientDirectories = try EngineTransientProfileDirectories(root: root)
        try application.begin(role: .browser)
        try application.engineDidStart { authority in
            self.provider.authority = authority
            return try EngineProfilePool(provider: self.provider, authority: authority, root: root)
        }
    }
    func add(_ store: BrowserStore) throws -> UUID {
        let session = try application.createStartupWindow(isPrivate: store.isPrivate) { WindowSurface() }
        let owner = session.pageBackendOwnerID
        sessions[owner] = session; models[owner] = Model(store: store); return owner
    }
    func observe(_ callback: @escaping @MainActor () -> Void) -> UUID { application.observe(callback) }
    func removeObserver(_ id: UUID) { application.removeObserver(id) }
    func publishStorage(_ ids: Set<UUID>) throws {
        published = ids; publications += 1; try application.setRegisteredStorage(ids)
    }
    func normalStorageIsPresentable(_ profileID: UUID) -> Bool {
        application.isStoragePresentable(EngineProfileKey(storageID: profileID, isPrivate: false))
    }
    func windowState(ownerID: UUID, isPrivate: Bool) -> BrowserProfileWindowState {
        guard let session = sessions[ownerID], session.isPrivate == isPrivate else { return .unavailable }
        switch session.phase { case .open: return .open; case .closing: return .closing; case .closed: return .closed; case .stopped: return .unavailable }
    }
    func bind(_ binding: EngineWindowBinding, ownerID: UUID) async throws {
        if EngineNativeEvents.isDelivering { deliveryCalls += 1 }
        binds.append((ownerID, binding))
        guard let session = sessions[ownerID] else { throw BrowserPageSourceError.unavailable }
        do { try await session.bind(binding) }
        catch { bindErrors.append(String(describing: error)); throw error }
    }
    func source(ownerID: UUID, modelID: ObjectIdentifier, isPrivate: Bool) throws -> any BrowserPageSource {
        if EngineNativeEvents.isDelivering { deliveryCalls += 1 }
        sourceCalls += 1; sourceModels.append(modelID)
        let action = onSource; onSource = nil; action?()
        if let source = sources[ownerID] { return source }
        guard let store = models[ownerID]?.store, let tab = store.selectedID else { throw BrowserPageSourceError.unavailable }
        let source = SourceFixture(tabID: tab, profileID: store.activeProfileID, isPrivate: isPrivate, ownerID: ownerID)
        sources[ownerID] = source; return source
    }
    func releaseSource(ownerID: UUID) { released.append(ownerID); sources.removeValue(forKey: ownerID)?.active = false }
    func reservePrivateStorage(excluding: Set<UUID>) throws -> UUID {
        if EngineNativeEvents.isDelivering { deliveryCalls += 1 }
        if let id = nextReservation {
            nextReservation = nil; _ = try application.evictStorage(id); retired.remove(id); return id
        }
        let id = try transientDirectories.claim(excluding: excluding.union(reservedPrivateStorage))
        reservedPrivateStorage.insert(id); return id
    }
    func retirePrivateStorage(_ id: UUID) { retired.insert(id) }
    func privateExtensionsNamespace(storageID: UUID, validating: @escaping @MainActor () -> Bool) -> EnginePrivateExtensionsNamespace? {
        transientDirectories.privateExtensionsNamespace(storageID, validating: { [weak self] in
            guard let self, self.isReady, !self.stopped, !self.retired.contains(storageID) else { return false }
            return validating()
        })
    }
    func stop() { stopped = true }
    func complete(_ index: Int) {
        let pending = provider.pending.remove(at: index)
        let profile = WindowProfile(provider.root.appendingPathComponent(pending.0))
        provider.regular[pending.0] = profile; pending.1(.success(profile))
    }
}

@MainActor private func awaitProfileBinding(_ predicate: () -> Bool) async throws -> Bool {
    for _ in 0..<500 { if predicate() { return true }; try await Task.sleep(for: .milliseconds(2)) }
    return predicate()
}

@MainActor private func runPrivateExtensionsPreparationChecks(root: URL, key: SymmetricKey,
                                                              check: (Bool, String) -> Void) async throws {
    let runtime = try ProfileBindingFixture(root: root.appendingPathComponent("engine/Chromium"))
    let coordinator = BrowserProfileBindings(runtime: runtime)
    let blank = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("blank"), keyProvider: { _ in key })
    let waiting = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("waiting"), keyProvider: { _ in key })
    let closing = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("closing"), keyProvider: { _ in key })
    defer { coordinator.stop(); runtime.application.runReturned(); blank.shutdown(); waiting.shutdown(); closing.shutdown() }
    let profileID = blank.activeProfileID, ownerID = try runtime.add(blank)
    try coordinator.register(store: blank, ownerID: ownerID)
    check(try await awaitProfileBinding { blank.nativeProfileBindingReady } && runtime.binds.isEmpty &&
          coordinator.privateExtensionsNamespace(ownerID: ownerID, profileID: profileID) == nil,
          "A blank private window does not reserve or load a parent before extension preparation")
    let namespace = try await coordinator.preparePrivateExtensionsNamespace(ownerID: ownerID, profileID: profileID)
    let session = runtime.sessions[ownerID]!
    check(session.privateExtensionsScope(profileID: profileID, namespace: namespace)?.isCurrent() == true &&
          runtime.binds.count == 1 && runtime.binds.first?.1.key.isPrivate == true &&
          session.surface.nativePages.isEmpty && blank.session.spaces[0].tabs[0].url.isEmpty,
          "Explicit private extension preparation reserves and binds before the first website")

    let waitingOwner = try runtime.add(waiting)
    try coordinator.register(store: waiting, ownerID: waitingOwner)
    runtime.provider.delayed = true
    do {
        _ = try await coordinator.preparePrivateExtensionsNamespace(ownerID: waitingOwner, profileID: profileID, timeout: .seconds(1))
        check(false, "A withheld parent callback cannot hold private extension preparation indefinitely")
    } catch BrowserPrivateExtensionsPreparationError.timedOut {
        check(runtime.provider.pending.count == 1, "Preparation timeout leaves the issued native load under the profile binder's ownership")
    }
    let closingOwner = try runtime.add(closing), closingSession = runtime.sessions[closingOwner]!
    try coordinator.register(store: closing, ownerID: closingOwner)
    let interrupted = Task { try await coordinator.preparePrivateExtensionsNamespace(ownerID: closingOwner, profileID: profileID, timeout: .seconds(3)) }
    check(try await awaitProfileBinding { runtime.provider.pending.count == 2 },
          "Private extension preparation waits for its exact transient parent load")
    closingSession.surface.cancelsCloseSynchronously = true
    _ = closingSession.requestClose()
    do {
        _ = try await interrupted.value
        check(false, "A canceled close cannot revive the interrupted preparation")
    } catch BrowserPageSourceError.unavailable {
        check(closingSession.phase == .open, "A close request revokes the pending preparation even after immediate cancellation")
    }
    runtime.provider.delayed = false
    while !runtime.provider.pending.isEmpty { runtime.complete(0) }
    let retried = try await coordinator.preparePrivateExtensionsNamespace(ownerID: closingOwner, profileID: profileID)
    check(retried.storageID != namespace.storageID && closingSession.privateExtensionsScope(profileID: profileID, namespace: retried)?.isCurrent() == true,
          "A new request after close cancellation can prepare only the reopened owner's group")
}

@MainActor private func runNormalCompactProfileChecks(root: URL, key: SymmetricKey,
                                                        check: (Bool, String) -> Void) async throws {
    let writer = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("normal"), keyProvider: { _ in key })
    let runtime = try ProfileBindingFixture(root: root.appendingPathComponent("engine/Chromium"))
    let coordinator = BrowserProfileBindings(runtime: runtime), windowOwner = BrowserWindowOwner(store: writer)
    let primaryLease = try windowOwner.acquirePrimary()
    let primary = try runtime.add(writer), compact = try runtime.add(writer), sibling = try runtime.add(writer)
    let lease = try windowOwner.acquireAuxiliary(), siblingLease = try windowOwner.acquireAuxiliary()
    defer { coordinator.stop(); runtime.application.runReturned(); windowOwner.shutdown() }
    let profile = try writer.createProfile(name: "Compact account")
    try coordinator.register(store: writer, ownerID: primary)
    check(try await awaitProfileBinding { writer.nativeProfileBindingReady },
          "Primary is ready before the compact acquires its independent profile authority")

    do {
        try coordinator.retainNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: primaryLease,
                                            ownerID: compact, profileID: profile)
        check(false, "A primary lease cannot attest a normal compact registration")
    } catch BrowserPageSourceError.wrongScope {
        check(true, "A primary lease cannot attest a normal compact registration")
    }
    try coordinator.retainNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: lease,
                                        ownerID: compact, profileID: profile)
    do {
        try coordinator.retainNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: lease,
                                            ownerID: sibling, profileID: profile)
        check(false, "One auxiliary lease cannot attest two physical compact owners")
    } catch BrowserPageSourceError.wrongScope {
        check(true, "One auxiliary lease cannot attest two physical compact owners")
    }
    try coordinator.retainNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: siblingLease,
                                        ownerID: sibling, profileID: profile)
    coordinator.retire(store: writer, ownerID: primary)
    windowOwner.release(primaryLease)
    let current = { coordinator.isCurrentNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: lease,
                                                        ownerID: compact, profileID: profile) }
    let presentable = {
        coordinator.isPresentableNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: lease,
                                               ownerID: compact, profileID: profile)
    }
    let key = EngineProfileKey(storageID: profile, isPrivate: false)
    check(current() && presentable() && !windowOwner.isClosed && runtime.published == [profile] && runtime.application.isStorageAvailable(key) &&
          !writer.nativeProfileAuthorityValid && !writer.nativeProfileBindingReady && runtime.binds.isEmpty,
          "After the last primary retires only the exact compact profile is published, without primary flags or eager loads")
    check(!coordinator.isCurrentNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: siblingLease,
                                              ownerID: compact, profileID: profile) &&
          !coordinator.isPresentableNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: lease,
                                                  ownerID: compact, profileID: BrowserProfile.defaultID),
          "Compact presentation cannot claim a sibling lease or another profile")

    let operations = ProfileDataOperations.shared
    _ = operations.begin(profile)
    check(!current() && !presentable() && !runtime.application.isStoragePresentable(key) && runtime.published.isEmpty,
          "An active profile data operation revokes compact storage publication synchronously")
    operations.finish(profile)
    check(current() && runtime.published == [profile],
          "Finishing the operation republishes the same compact profile")
    writer.savingEnabled = false
    check(!current() && !presentable() && runtime.published.isEmpty,
          "Writer authority invalidation revokes a compact with no surviving primary")
    writer.savingEnabled = true
    check(current() && runtime.published == [profile],
          "Independent writer observation restores the still-leased compact authority")

    guard let compactSession = runtime.sessions[compact], let siblingSession = runtime.sessions[sibling] else {
        throw BrowserPageSourceError.unavailable
    }
    EngineNativeEvents.perform {
        check(!current() && presentable(), "Native callbacks can use cached compact presentation without strict command validation")
    }
    try runtime.application.setStorageSuspended(profile, true)
    check(!current() && !presentable() && runtime.published == [profile],
          "A native cache suspension blocks compact presentation despite a published profile")
    try runtime.application.setStorageSuspended(profile, false)
    _ = runtime.application.requestQuit()
    check(!current() && presentable(), "Cancellable engine quit pauses commands while preserving compact presentation")
    _ = runtime.application.quitCancelled()
    _ = compactSession.requestClose()
    check(!current() && presentable() && runtime.published == [profile],
          "Cancellable native close preserves compact presentation and refuses strict commands")
    compactSession.surface.eventHandler?(.closeCancelled)
    check(current() && presentable() && compactSession.phase == .open, "Close cancellation keeps the exact compact registration")
    compactSession.surface.confirmClose()
    check(!current() && !presentable() && runtime.published == [profile],
          "Confirmed close revokes only that compact and keeps its sibling's profile")
    coordinator.retireNormalCompact(ownerID: compact)
    windowOwner.release(lease)
    let proofOwner = try runtime.add(writer), proofLease = try windowOwner.acquireAuxiliary()
    siblingSession.surface.confirmClose()
    check(runtime.published.isEmpty && !runtime.application.isStoragePresentable(key),
          "Closing the last compact owner withdraws the profile from the native cache")
    coordinator.retireNormalCompact(ownerID: sibling)
    windowOwner.release(siblingLease)

    try coordinator.retainNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: proofLease,
                                        ownerID: proofOwner, profileID: profile)
    let proofPresentable = {
        coordinator.isPresentableNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: proofLease,
                                               ownerID: proofOwner, profileID: profile)
    }
    guard let ownership = writer.metadataOwnership else { throw BrowserPageSourceError.unavailable }
    check(proofPresentable(), "A fresh compact reuses the approved metadata lease after the other compacts close")
    // Release the owned filesystem lease without changing the writer property.
    // The cache has no notification yet, while a strict transaction must stop.
    ownership.release()
    check(writer.metadataOwnership === ownership && proofPresentable() &&
          !coordinator.isCurrentNormalCompact(writer: writer, windowOwner: windowOwner, leaseID: proofLease,
                                              ownerID: proofOwner, profileID: profile),
          "Compact read-only presentation uses its validated cache and strict commands verify current filesystem ownership")
    coordinator.refresh()
    check(!proofPresentable() && runtime.published.isEmpty && !runtime.application.isStoragePresentable(key),
          "The next reconciliation detects the released metadata lease and withdraws compact presentation")
    writer.savingEnabled = false
    runtime.sessions[proofOwner]?.surface.confirmClose()
    coordinator.retireNormalCompact(ownerID: proofOwner)
    windowOwner.release(proofLease)
    check(windowOwner.isClosed, "Retiring compact profile authority never replaces the writer lease shutdown")
}

@MainActor func runBrowserProfileBindingChecks(root: URL, key: SymmetricKey,
                                               check: (Bool, String) -> Void) async throws {
    try await runPrivateExtensionsPreparationChecks(root: root.appendingPathComponent("private-extensions"), key: key, check: check)
    try await runNormalCompactProfileChecks(root: root.appendingPathComponent("normal-compact"), key: key, check: check)
    let store = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("normal"), keyProvider: { _ in key })
    let runtime = try ProfileBindingFixture(root: root.appendingPathComponent("engine/Chromium"))
    let coordinator = BrowserProfileBindings(runtime: runtime)
    defer { coordinator.stop(); runtime.application.runReturned(); store.shutdown() }
    check(runtime.publications == 0 && runtime.binds.isEmpty, "Constructing profile coordination performs no engine or metadata publication")
    let owner = try runtime.add(store)
    try coordinator.register(store: store, ownerID: owner)
    check(try await awaitProfileBinding { store.nativeProfileBindingReady }, "An unlocked blank native window becomes ready without eagerly loading a profile")
    check(runtime.binds.isEmpty && runtime.published == [BrowserProfile.defaultID], "Blank chrome publishes only durable accounts and loads no default engine profile")
    do { try coordinator.register(store: store, ownerID: owner); check(false, "An exact physical owner cannot be registered twice") }
    catch { check(true, "An exact physical owner cannot be registered twice") }
    store.session.spaces[store.spaceIndex].tabs[0].url = "https://example.com"
    check(try await awaitProfileBinding { !runtime.binds.isEmpty && store.nativeProfileBindingReady }, "A visible website binds its exact persisted account before page preparation")
    check(runtime.binds.first?.1.key == EngineProfileKey(storageID: BrowserProfile.defaultID, isPrivate: false), "Normal profile binding never substitutes the engine's last-used profile")
    let attached = store.pageSource, retained = store.pageBackend(forTabID: store.selectedID!)
    store.savingEnabled = false
    check(!store.nativeProfileAuthorityValid && !runtime.published.contains(BrowserProfile.defaultID) && retained?.nativeView == nil,
          "A failed metadata save revokes cached page access and account publication synchronously")
    store.savingEnabled = true
    check(try await awaitProfileBinding { store.nativeProfileBindingReady }, "Restored metadata authority can resume the same native owner")
    let operations = ProfileDataOperations.shared
    _ = operations.begin(BrowserProfile.defaultID)
    check(!runtime.published.contains(BrowserProfile.defaultID) && !store.nativeProfileAuthorityValid,
          "A pending account operation never has a registered-before-suspended authority gap")
    operations.finish(BrowserProfile.defaultID)
    check(try await awaitProfileBinding { store.nativeProfileBindingReady }, "An account operation's completion restores availability after its exclusion is removed")
    let binds = runtime.binds.count, sourceCalls = runtime.sourceCalls, publications = runtime.publications
    store.session.spaces[store.spaceIndex].tabs[0].title = "Updated title"
    try await Task.sleep(for: .milliseconds(20))
    check(runtime.binds.count == binds && runtime.sourceCalls == sourceCalls && runtime.publications == publications,
          "Page title updates do not reload profiles, recreate sources or republish unchanged authority")
    _ = runtime.sessions[owner]?.requestClose()
    check(!store.nativeProfileBindingReady && store.nativeProfileAuthorityValid && store.pageSource === attached,
          "A cancellable physical-window close preserves its source and presentation authority")
    runtime.sessions[owner]?.surface.eventHandler?(.closeCancelled)
    check(try await awaitProfileBinding { store.nativeProfileBindingReady }, "Window close cancellation resumes its original profile binding")
    _ = runtime.application.requestQuit()
    check(!store.nativeProfileBindingReady && store.nativeProfileAuthorityValid && store.pageSource === attached,
          "A cancellable engine quit pauses preparation without detaching the visible page source")
    _ = runtime.application.quitCancelled()
    check(try await awaitProfileBinding { store.nativeProfileBindingReady }, "Quit cancellation resumes native profile preparation without a second source")
    EngineNativeEvents.perform {
        store.savingEnabled = false
        check(!store.nativeProfileAuthorityValid && runtime.published.isEmpty, "Native delivery revokes account authority immediately through cache-only publication")
        store.savingEnabled = true
    }
    check(try await awaitProfileBinding { store.nativeProfileBindingReady } && runtime.deliveryCalls == 0,
          "Profile loading and source attachment leave native callback delivery")
    let alien = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("alien"), keyProvider: { _ in key })
    defer { alien.shutdown() }
    let alienOwner = try runtime.add(alien)
    do { try coordinator.register(store: alien, ownerID: alienOwner); check(false, "A second metadata directory cannot authorize accounts in the same runtime") }
    catch { check(!runtime.sourceModels.contains(ObjectIdentifier(alien)), "A second metadata directory cannot authorize accounts in the same runtime") }
    var privateKeyReads = 0
    let firstPrivate = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("private-a"), keyProvider: { _ in privateKeyReads += 1; return key })
    let secondPrivate = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("private-b"), keyProvider: { _ in privateKeyReads += 1; return key })
    defer { firstPrivate.shutdown(); secondPrivate.shutdown() }
    for value in [firstPrivate, secondPrivate] { value.session.spaces[0].tabs[0].url = "https://example.org" }
    let privateA = try runtime.add(firstPrivate), privateB = try runtime.add(secondPrivate)
    try coordinator.register(store: firstPrivate, ownerID: privateA); try coordinator.register(store: secondPrivate, ownerID: privateB)
    check(try await awaitProfileBinding { firstPrivate.nativeProfileBindingReady && secondPrivate.nativeProfileBindingReady }, "Independent private windows bind without unlocking normal metadata")
    let privateBindings = runtime.binds.filter { $0.0 == privateA || $0.0 == privateB }.map(\.1)
    check(privateKeyReads == 0 && privateBindings.count == 2 && Set(privateBindings.map(\.key.storageID)).count == 2 && privateBindings.allSatisfy { $0.key.isPrivate && $0.key.storageID != BrowserProfile.defaultID },
          "Private windows have distinct transient physical parents and never read a normal metadata key")
    runtime.sessions[privateA]?.surface.confirmClose()
    check(try await awaitProfileBinding { runtime.released.contains(privateA) }, "Confirmed closure retires only the exact physical source registration")
    check(runtime.retired.count == 1 && secondPrivate.nativeProfileBindingReady && !firstPrivate.nativeProfileAuthorityValid,
          "Retiring one private parent leaves the other private owner ready")

    let reusable = runtime.retired.first!
    let thirdPrivate = BrowserStore(isPrivate: true, pageEngine: .chromium, dataRoot: root.appendingPathComponent("private-c"), keyProvider: { _ in key })
    defer { thirdPrivate.shutdown() }
    thirdPrivate.session.spaces[0].tabs[0].url = "https://example.org"
    runtime.nextReservation = reusable
    let privateC = try runtime.add(thirdPrivate)
    try coordinator.register(store: thirdPrivate, ownerID: privateC)
    check(try await awaitProfileBinding { thirdPrivate.nativeProfileBindingReady } && runtime.binds.contains(where: { $0.0 == privateC && $0.1.key.storageID == reusable }),
          "A proven retired private parent may be reused without being confused with a live private owner")

    let delayed = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("delayed"), keyProvider: { _ in key })
    let delayedRuntime = try ProfileBindingFixture(root: root.appendingPathComponent("delayed-engine/Chromium"))
    let delayedCoordinator = BrowserProfileBindings(runtime: delayedRuntime), delayedOwner = try delayedRuntime.add(delayed)
    defer { delayedCoordinator.stop(); delayedRuntime.application.runReturned(); delayed.shutdown() }
    delayedRuntime.provider.delayed = true; delayed.session.spaces[0].tabs[0].url = "https://example.net"
    try delayedCoordinator.register(store: delayed, ownerID: delayedOwner)
    check(try await awaitProfileBinding { delayedRuntime.provider.pending.count == 1 }, "A profile load can remain pending without attaching a source")
    let second = try delayed.createProfile(name: "Second account")
    delayed.session.spaces[delayed.spaceIndex].tabs[0].url = "https://second.example.net"
    check(try await awaitProfileBinding { delayedRuntime.provider.pending.count == 2 }, "A newer Space account can supersede an unresolved profile load")
    if delayedRuntime.provider.pending.count == 2 {
    delayedRuntime.complete(1)
    check(try await awaitProfileBinding { delayed.nativeProfileBindingReady }, "The newest account completion enables its exact owner")
    let completedCalls = delayedRuntime.sourceCalls
    delayedRuntime.complete(0); try await Task.sleep(for: .milliseconds(20))
    check(delayed.nativeProfileBindingReady && delayedRuntime.sourceCalls == completedCalls && delayedRuntime.binds.last?.1.profileID == second,
          "An out-of-order old profile result cannot attach or revive the superseded account")
    delayedRuntime.onSource = { delayed.savingEnabled = false }
    delayed.savingEnabled = false; delayed.savingEnabled = true
    check(try await awaitProfileBinding { !delayed.savingEnabled } && !delayed.nativeProfileAuthorityValid && !delayed.nativeProfileBindingReady,
          "Reentrant authority loss during source resolution prevents attachment and preparation")
    }
    let writer = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("projections"), keyProvider: { _ in key })
    let group = try BrowserWindowGroup(root: writer)
    let firstProjection = try group.openPrimary(copying: nil), secondProjection = try group.openPrimary(copying: firstProjection)
    let sharedRuntime = try ProfileBindingFixture(root: root.appendingPathComponent("shared-engine/Chromium"))
    let shared = BrowserProfileBindings(runtime: sharedRuntime)
    let firstOwner = try sharedRuntime.add(firstProjection), secondOwner = try sharedRuntime.add(secondProjection)
    defer { shared.stop(); sharedRuntime.application.runReturned(); firstProjection.shutdown(); secondProjection.shutdown(); writer.shutdown() }
    try shared.register(store: firstProjection, ownerID: firstOwner); try shared.register(store: secondProjection, ownerID: secondOwner)
    check(try await awaitProfileBinding { firstProjection.nativeProfileBindingReady && secondProjection.nativeProfileBindingReady } && sharedRuntime.sourceModels.allSatisfy { $0 == ObjectIdentifier(writer) },
          "Normal window projections request sources for the exact shared metadata writer model")
    shared.retire(store: firstProjection, ownerID: firstOwner)
    check(secondProjection.nativeProfileAuthorityValid && sharedRuntime.published.contains(BrowserProfile.defaultID),
          "Closing a writer's physical window does not revoke its surviving normal projection")
    writer.awaitingInitialMetadata = true
    check(!secondProjection.nativeProfileAuthorityValid && sharedRuntime.published.isEmpty,
          "A surviving projection still observes its writer's metadata lock after the first owner retires")
    writer.awaitingInitialMetadata = false
    check(try await awaitProfileBinding { secondProjection.nativeProfileBindingReady }, "Unlocking the shared writer restores its surviving window")
    let replacement = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("projections"), keyProvider: { _ in key })
    let replacementGroup = try BrowserWindowGroup(root: replacement)
    defer { replacement.shutdown(); withExtendedLifetime(replacementGroup) {} }
    secondProjection.windowGroup = replacementGroup
    check(!secondProjection.nativeProfileAuthorityValid && sharedRuntime.published.isEmpty,
          "Replacing a writer with the same metadata path and tab identifiers cannot reuse old page authority")

    let wrongStore = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("wrong-source"), keyProvider: { _ in key })
    let wrongRuntime = try ProfileBindingFixture(root: root.appendingPathComponent("wrong-engine/Chromium"))
    let wrong = BrowserProfileBindings(runtime: wrongRuntime), wrongOwner = try wrongRuntime.add(wrongStore)
    defer { wrong.stop(); wrongRuntime.application.runReturned(); wrongStore.shutdown() }
    wrongRuntime.sources[wrongOwner] = SourceFixture(tabID: wrongStore.selectedID!, profileID: wrongStore.activeProfileID)
    try wrong.register(store: wrongStore, ownerID: wrongOwner)
    check(try await awaitProfileBinding { wrongStore.message != nil } && wrongStore.pageSource == nil && !wrongStore.nativeProfileBindingReady,
          "A runtime source for another physical owner cannot be attached after a valid profile bind")
    let failedCalls = wrongRuntime.sourceCalls
    wrongStore.session.spaces[0].tabs[0].title = "No retry storm"
    try await Task.sleep(for: .milliseconds(20))
    check(wrongRuntime.sourceCalls == failedCalls, "A failed binding does not retry itself on unrelated model or runtime observations")

    let rapidStore = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("rapid-metadata"), keyProvider: { _ in key })
    let rapidRuntime = try ProfileBindingFixture(root: root.appendingPathComponent("rapid-engine/Chromium"))
    let rapid = BrowserProfileBindings(runtime: rapidRuntime), rapidOwner = try rapidRuntime.add(rapidStore)
    defer { rapid.stop(); rapidRuntime.application.runReturned(); rapidStore.shutdown() }
    rapidRuntime.provider.delayed = true; rapidStore.session.spaces[0].tabs[0].url = "https://example.com"
    try rapid.register(store: rapidStore, ownerID: rapidOwner)
    check(try await awaitProfileBinding { rapidRuntime.provider.pending.count == 1 }, "Rapid authority fixture starts an unresolved native account bind")
    rapidStore.awaitingInitialMetadata = true; rapidStore.awaitingInitialMetadata = false
    try await Task.sleep(for: .milliseconds(20))
    rapidRuntime.provider.delayed = false
    while !rapidRuntime.provider.pending.isEmpty { rapidRuntime.complete(0) }
    check(try await awaitProfileBinding { rapidStore.nativeProfileBindingReady },
          "Rapid metadata lock and unlock drains a cancelled bind before retrying the same physical account")
    print("TRACE rapid bind errors: \(rapidRuntime.bindErrors); remaining native loads: \(rapidRuntime.provider.pending.count); ready: \(rapidStore.nativeProfileBindingReady)")
    let stoppedStore = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("stop-pending"), keyProvider: { _ in key })
    let stoppedRuntime = try ProfileBindingFixture(root: root.appendingPathComponent("stop-engine/Chromium"))
    let stoppedCoordinator = BrowserProfileBindings(runtime: stoppedRuntime), stoppedOwner = try stoppedRuntime.add(stoppedStore)
    defer { stoppedCoordinator.stop(); stoppedRuntime.application.runReturned(); stoppedStore.shutdown() }
    stoppedRuntime.provider.delayed = true; stoppedStore.session.spaces[0].tabs[0].url = "https://example.com"
    try stoppedCoordinator.register(store: stoppedStore, ownerID: stoppedOwner)
    check(try await awaitProfileBinding { stoppedRuntime.provider.pending.count == 1 }, "Terminal profile fixture reaches an unresolved real pool acquisition")
    stoppedRuntime.application.runReturned()
    stoppedRuntime.complete(0); try await Task.sleep(for: .milliseconds(20))
    check(stoppedRuntime.sourceCalls == 0 && stoppedStore.pageSource == nil && !stoppedStore.nativeProfileAuthorityValid && stoppedRuntime.provider.regular.values.allSatisfy { $0.engineProfileReadCount == 0 },
          "A profile completion after run-loop return performs no source attachment or native profile query")
    coordinator.stop()
    let stoppedPublications = runtime.publications, stoppedCalls = runtime.sourceCalls
    store.savingEnabled = false; store.savingEnabled = true; _ = runtime.application.requestQuit(); _ = runtime.application.quitCancelled()
    try await Task.sleep(for: .milliseconds(20))
    check(runtime.stopped && runtime.publications == stoppedPublications && runtime.sourceCalls == stoppedCalls && store.pageSource == nil,
          "Stopped profile coordination removes observers and cannot revive a page source")
}
