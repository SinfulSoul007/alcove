#if canImport(ArdiaCore)
import ArdiaCore
import BrowserCore
import Foundation

/// Imports native tab-strip changes for a single registered primary window.
@MainActor final class ChromiumNativeTabAdoption {
    private struct Scope {
        let source: ChromiumStoredPages
        let attachment: UUID
        let writer: BrowserStore
    }
    private struct Insertion {
        let page: ArdiaCoreTab
        let opener: StoredPageBinding?
        let disposition: String
        let selection: UUID
        let scope: Scope
    }
    private struct Removal {
        let page: ArdiaCoreTab
        let binding: StoredPageBinding
        let scope: Scope
    }

    private let store: BrowserStore
    private let native: ChromiumWindowRuntime
    private let ownsWindow: @MainActor () -> Bool
    private let controlsPending: @MainActor () -> Bool
    private let detachedFromOtherOwner: @MainActor (ArdiaCoreTab) -> Bool
    private var insertions: [Insertion] = []
    private var removals: [Removal] = []
    private var lastActivation: (page: ArdiaCoreTab, selection: UUID)?
    private var scheduled = false
    private var removalRetry: Task<Void, Never>?
    private var stopped = false

    init(store: BrowserStore, native: ChromiumWindowRuntime, ownsWindow: @escaping @MainActor () -> Bool,
         controlsPending: @escaping @MainActor () -> Bool,
         detachedFromOtherOwner: @escaping @MainActor (ArdiaCoreTab) -> Bool) {
        self.store = store
        self.native = native
        self.ownsWindow = ownsWindow
        self.controlsPending = controlsPending
        self.detachedFromOtherOwner = detachedFromOtherOwner
    }

    private var ownerID: UUID { native.session.pageBackendOwnerID }

    /// Called by the SDK adapter. Capture only Swift-owned records here.
    func receive(_ change: ChromiumNativeTabChange) {
        guard !stopped, let source = store.pageSource as? ChromiumStoredPages,
              let attachment = store.pageSourceAttachmentID, store.pageSourceOwnerID == ownerID else { return }
        let scope = Scope(source: source, attachment: attachment, writer: store.metadataWriter)
        switch change {
        case .inserted(let page, let opener, let disposition, let hostPrepared):
            guard !hostPrepared, source.knownTabID(for: page) == nil, !detachedFromOtherOwner(page),
                  !insertions.contains(where: { $0.page === page }) else { return }
            insertions.append(Insertion(page: page,
                opener: opener.flatMap { source.cachedNativeTabBinding(for: $0, ownerID: ownerID) },
                disposition: disposition, selection: store.tabSelectionGeneration, scope: scope))
        case .activated(let page):
            lastActivation = (page, store.tabSelectionGeneration)
        case .removed(let page):
            insertions.removeAll { $0.page === page }
            if lastActivation?.page === page { lastActivation = nil }
            guard let binding = source.cachedNativeTabBinding(for: page, ownerID: ownerID),
                  store.nativeTabCloseRequests[binding.tabID] == nil,
                  !removals.contains(where: { $0.binding == binding }) else { return }
            removals.append(Removal(page: page, binding: binding, scope: scope))
        }
        resume()
    }

    func resume() {
        guard !stopped, !scheduled, !insertions.isEmpty || !removals.isEmpty else { return }
        scheduled = true
        EngineNativeEvents.scheduleAfterDelivery { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.drain()
        }
    }

    private func current(_ scope: Scope) -> Bool {
        !stopped && !EngineNativeEvents.isDelivering && ownsWindow() &&
            native.session.phase == .open && native.session.isPrivate == store.isPrivate &&
            store.acceptsNewRuntimeWork && store.nativeProfileAuthorityValid && store.nativeProfileBindingReady &&
            !store.awaitingInitialMetadata && !store.profileInUse && store.extensionPopupProfileID == nil &&
            store.pageSource === scope.source && store.pageSourceAttachmentID == scope.attachment &&
            store.pageSourceOwnerID == ownerID && scope.source.isPrivate == store.isPrivate &&
            store.metadataWriter === scope.writer &&
            (store.isPrivate || (store.savingEnabled && scope.writer.savingEnabled &&
                !scope.writer.awaitingInitialMetadata && scope.writer.acceptsNewRuntimeWork))
    }

    private func drain() {
        guard !stopped, !controlsPending() else { return }
        let pending = insertions
        insertions.removeAll()
        for insertion in pending { adopt(insertion) }
        let closed = removals
        removals.removeAll()
        for removal in closed where !finishRemoval(removal) { removals.append(removal) }
        if !removals.isEmpty { retryRemovals() }
    }

    private func adopt(_ insertion: Insertion) {
        let scope = insertion.scope, source = scope.source, page = insertion.page
        guard current(scope), source.knownTabID(for: page) == nil, !detachedFromOtherOwner(page),
              !page.closed else { return }
        guard let context = native.session.context(for: page), context.ownerID == ownerID,
              context.isPrivate == store.isPrivate, current(scope) else {
            if let profile = page.profile, native.session.surface.pages(for: profile).contains(where: { $0 === page }),
               current(scope), source.knownTabID(for: page) == nil, !detachedFromOtherOwner(page) {
                store.message = "Alcove couldn’t verify the profile of the Chromium tab."
            }
            return
        }
        let profileID = context.profileID
        func samePage() -> Bool {
            current(scope) && !page.closed && !detachedFromOtherOwner(page) &&
                native.session.context(for: page) == context && current(scope) &&
                !store.profileUnavailable(profileID) &&
                (store.isPrivate || scope.writer.persistedProfileIDs.contains(profileID))
        }
        let document = page.committedDocumentCount
        guard let opening = ChromiumNativeTabOpening(disposition: insertion.disposition),
              page.delegate == nil,
              let address = ChromiumNativeTabOpening.savedAddress(initial: page.committedInitial, entries: page.navigationEntries)
              else {
            if samePage() { store.message = "Alcove couldn’t attach a tab opened by Chromium." }
            return
        }
        let rawTitle = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard samePage(), source.knownTabID(for: page) == nil else { return }
        guard page.committedDocumentCount == document else {
            store.message = "The Chromium tab changed before Alcove could attach it."
            return
        }

        func inProfile(_ space: Space) -> Bool { store.isPrivate || space.effectiveProfileID == profileID }
        let spaces = store.session.spaces.filter(inProfile)
        let openerSpace = insertion.opener.flatMap { opener in
            opener.context.profileID == profileID ? spaces.first(where: { $0.tabs.contains(where: { $0.id == opener.tabID }) }) : nil
        }
        let destination = openerSpace ?? spaces.first(where: { $0.id == store.space.id }) ??
            spaces.first(where: { $0.id == store.session.lastUsedSpaces?[profileID] }) ?? spaces.first
        guard let destination else {
            if samePage() { store.message = "Alcove couldn’t find a Space for the Chromium tab." }
            return
        }

        let value = BrowserCore.Tab(title: rawTitle.isEmpty ? "New Tab" : rawTitle, url: address)
        var staged: StoredPageBinding?
        do {
            let binding = try store.importNativeWindowPage(value, profileID: profileID, source: source,
                ownerID: ownerID, selected: false, destinationSpaceID: destination.id,
                validating: { current(scope) },
                bind: { id in
                    guard samePage(), page.committedDocumentCount == document,
                          source.knownTabID(for: page) == nil else { throw BrowserPageSourceError.unavailable }
                    let binding = try source.bind(tabID: id, page: page, in: native)
                    staged = binding
                    guard samePage() else { throw BrowserPageSourceError.unavailable }
                    return binding
                })
            let activated = lastActivation?.page === page && lastActivation?.selection == insertion.selection &&
                native.session.activePage === page
            guard samePage(), source.cachedNativeTabBinding(for: page, ownerID: ownerID) == binding,
                  opening.shouldSelect(activated: activated, selectionIsCurrent: store.tabSelectionGeneration == insertion.selection)
                  else { return }
            if store.space.id != destination.id {
                store.selectSpace(destination.id, recordingVisit: false)
                guard samePage(), native.session.activePage === page, store.space.id == destination.id else { return }
            }
            store.select(value.id)
        } catch {
            if let staged, store.tab(value.id) == nil, source.cachedNativeTabBinding(for: page, ownerID: ownerID) == staged {
                _ = source.unbind(staged)
            }
            if current(scope) { store.message = "Alcove couldn’t save the tab opened by Chromium." }
        }
    }

    /// False asks for another check. Native detach can precede destruction.
    private func finishRemoval(_ removal: Removal) -> Bool {
        let scope = removal.scope, binding = removal.binding, page = removal.page
        func sameBinding() -> Bool {
            current(scope) && store.nativeTabCloseRequests[binding.tabID] == nil &&
                store.profileID(for: binding.tabID) == binding.context.profileID &&
                !store.profileUnavailable(binding.context.profileID) &&
                scope.source.cachedNativeTabBinding(for: page, ownerID: ownerID) == binding
        }
        guard sameBinding() else { return true }
        guard page.closed else { return false }
        guard sameBinding(), scope.source.unbind(binding), current(scope),
              !scope.source.hasCachedNativeTab(binding.tabID), store.tab(binding.tabID) != nil else { return true }
        store.commitClosedTab(binding.tabID)
        store.scheduleNativePages()
        return true
    }

    private func retryRemovals() {
        guard removalRetry == nil else { return }
        removalRetry = Task { @MainActor [weak self] in
            defer { self?.removalRetry = nil }
            for delay in [20, 80, 240] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled, !self.stopped else { return }
                guard !EngineNativeEvents.isDelivering, !self.controlsPending() else { continue }
                let pending = self.removals
                self.removals.removeAll()
                for removal in pending where !self.finishRemoval(removal) { self.removals.append(removal) }
                if self.removals.isEmpty { return }
            }
            guard let self, !self.controlsPending(), !EngineNativeEvents.isDelivering else { return }
            // A live detach may be a transfer. Keep the user's saved row.
            self.removals.removeAll()
        }
    }

    func stop() {
        stopped = true
        removalRetry?.cancel()
        insertions.removeAll(); removals.removeAll(); lastActivation = nil
    }
}
#endif
