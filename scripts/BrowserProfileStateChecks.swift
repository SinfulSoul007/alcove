import AppKit
import CryptoKit
import BrowserCore

@MainActor func runBrowserProfileStateChecks(root: URL, key: SymmetricKey,
                                            check: (Bool, String) -> Void) throws {
    let store = BrowserStore(pageEngine: .chromium, dataRoot: root, keyProvider: { _ in key })
    defer { store.shutdown() }
    var snapshots: [(Bool, Bool, Bool, Set<UUID>)] = []
    let token = store.observeProfileState {
        snapshots.append((store.savingEnabled, store.awaitingInitialMetadata, store.profileInUse, store.persistedProfileIDs))
    }
    check(snapshots.isEmpty, "Profile state observers register without an eager model or engine callback")
    store.savingEnabled = false
    check(snapshots.last?.0 == false, "Profile state observers see the updated saving authority synchronously")
    store.awaitingInitialMetadata = true
    check(snapshots.last?.1 == true, "Metadata waiting state revokes profile authority before queued work")
    store.profileInUse = true
    check(snapshots.last?.2 == true, "A metadata ownership conflict reaches profile observers after its value changes")
    store.persistedProfileIDs = []
    check(snapshots.last?.3.isEmpty == true, "Persisted profile identifiers are published after mutation")
    store.removeProfileStateObserver(token)
    let count = snapshots.count; store.savingEnabled = true
    check(snapshots.count == count, "Removing a profile state observer prevents later delivery")
    store.awaitingInitialMetadata = false; store.profileInUse = false
    store.persistedProfileIDs = [BrowserProfile.defaultID]
    var vaultStates: [Bool] = []
    let vault = store.vault
    let vaultToken = store.observeProfileState { vaultStates.append(store.vault != nil) }
    store.vault = nil; store.vault = vault; store.removeProfileStateObserver(vaultToken)
    check(vaultStates == [false, true], "Vault loss and restoration produce post-value authority notifications")
    var sessionIDs: [UUID] = []
    let sessionToken = store.observeProfileState { sessionIDs.append(store.space.id) }
    var next = store.session; let space = Space(name: "Profile selection")
    next.spaces.append(space); next.activateSpace(space.id); store.session = next
    store.removeProfileStateObserver(sessionToken)
    check(sessionIDs.last == space.id, "Profile observers receive the current Space after a session change")
    var available: [Set<UUID>] = []
    let durableToken = store.observeProfileState {
        available.append(Set(store.profiles.filter { !store.profileUnavailable($0.id) && store.savingEnabled && !store.awaitingInitialMetadata && store.vault != nil }.map(\.id)))
    }
    let added = try store.createProfile(name: "Native account")
    let saved = try store.vault!.load(BrowserDocument.self)!
    check(available.last?.contains(added) == true && saved.profiles?.contains(where: { $0.id == added }) == true,
          "A newly available profile has already been persisted in encrypted metadata")
    let originalBytes = try Data(contentsOf: store.sessionURL), originalVault = store.vault
    let badDestination = root.appendingPathComponent("not-a-metadata-file")
    try FileManager.default.createDirectory(at: badDestination, withIntermediateDirectories: false)
    store.vault = MetadataStore(url: badDestination, key: key)
    let proposed = BrowserProfile(name: "Rejected account")
    var candidate = store.makeDocument(); candidate.profiles?.append(proposed)
    do { try store.commitProfileDocument(candidate); check(false, "Failed persistence never publishes a proposed profile identifier") }
    catch {
        check(!store.savingEnabled && !available.contains(where: { $0.contains(proposed.id) }) && (try? Data(contentsOf: store.sessionURL)) == originalBytes,
              "Failed persistence never publishes a proposed profile identifier")
    }
    store.removeProfileStateObserver(durableToken)
    store.vault = originalVault; store.savingEnabled = true
    let operations = ProfileDataOperations.shared, operationID = UUID()
    var operationStates: [Bool] = []
    let operationToken = operations.observe { operationStates.append(operations.activeIDs.contains(operationID)) }
    check(operations.begin(operationID), "A profile data operation can acquire its own publication exclusion")
    check(operationStates == [true], "Profile-operation observers run after the active identifier is installed")
    operations.finish(operationID)
    check(operationStates == [true, false], "Profile-operation completion is observable after exclusion removal")
    operations.removeObserver(operationToken)
    _ = operations.begin(operationID); operations.finish(operationID)
    check(operationStates == [true, false], "A removed operation observer cannot revive a stopped coordinator")
    let source = SourceFixture(tabID: store.selectedID!, profileID: store.activeProfileID)
    store.nativeProfileBindingReady = false
    try store.attachPageSource(source, ownerID: source.ownerID)
    check(store.nativePagePreparationTask == nil, "Page preparation remains paused while native profiles are binding")
    store.nativeProfileBindingReady = true; store.scheduleNativePages()
    let preparation = store.nativePagePreparationTask, requestID = UUID(), tabID = store.selectedID!
    store.nativeTabCloseRequests[tabID] = requestID; store.nativePreparingTabIDs.insert(tabID)
    store.suspendNativePagePreparation()
    check(preparation?.isCancelled == true && store.nativePagePreparationTask == nil && store.nativePreparingTabIDs.isEmpty,
          "Profile rebinding cancels only queued native preparation")
    check(store.nativeTabCloseRequests[tabID] == requestID,
          "Accepted tab-retirement requests survive native profile preparation suspension")
    let retained = store.pageBackend(forTabID: tabID)
    check(retained?.nativeView != nil, "Profile authority fixture begins with a current native page")
    var queries = 0
    source.onResolve = { queries += 1 }; source.onHasOwner = { queries += 1 }
    source.onIsCurrent = { queries += 1 }; source.onPresentation = { queries += 1 }
    source.onPresentable = { queries += 1 }
    store.nativeProfileAuthorityValid = false
    check(retained?.nativeView == nil && store.pageBackend(forTabID: tabID) == nil && store.pagePresentation(forTabID: tabID) == nil && queries == 0,
          "Cached owner/profile revocation rejects retained commands without another source query")
    do { try store.attachPageSource(source, ownerID: source.ownerID); check(false, "Revoked profile authority cannot reattach a page source") }
    catch { check(queries == 0, "Revoked profile authority cannot reattach a page source") }
    store.nativeProfileAuthorityValid = true
    var shutdownObserved = false
    let shutdownToken = store.observeProfileState { if !store.acceptsNewRuntimeWork { shutdownObserved = true } }
    store.shutdown()
    check(shutdownObserved, "Profile shutdown observers see work authority already revoked")
    store.removeProfileStateObserver(shutdownToken)
    let interrupted = BrowserStore(pageEngine: .chromium, dataRoot: root.appendingPathComponent("interrupted-attachment"), keyProvider: { _ in key })
    defer { interrupted.shutdown() }
    let interruptedSource = SourceFixture(tabID: interrupted.selectedID!, profileID: interrupted.activeProfileID)
    interruptedSource.onObserve = { interrupted.nativeProfileAuthorityValid = false }
    do { try interrupted.attachPageSource(interruptedSource, ownerID: interruptedSource.ownerID) }
    catch {}
    check(interrupted.pageSource == nil && interrupted.pageSourceObservation == nil && interruptedSource.callbacks.isEmpty,
          "Authority loss during observer registration rolls back its exact partial attachment")
    interrupted.nativeProfileAuthorityValid = true
    try interrupted.attachPageSource(interruptedSource, ownerID: interruptedSource.ownerID)
    interruptedSource.metadata.title = "Recovered observer"
    interruptedSource.emit(.title)
    check(interruptedSource.callbacks.count == 1 && interrupted.tab(interrupted.selectedID!)?.title == "Recovered observer",
          "A recovered source attachment observes later page changes exactly once")
}
