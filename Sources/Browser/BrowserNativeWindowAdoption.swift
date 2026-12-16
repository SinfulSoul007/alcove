import AppKit
import BrowserCore

/// SDK-independent handoff to Alcove's real owner/writer/window controller.
/// The Chromium adapter supplies the exact already-created native window.
@MainActor struct BrowserNativeWindowAdoptionRequest {
    let window: NSWindow
    let key: EngineProfileKey
    let compact: Bool
    let isCurrent: @MainActor () -> Bool
    let prepare: @MainActor (BrowserStore, EngineWindowBinding) throws -> Void
}

@MainActor final class BrowserNativeWindowAdoption {
    private weak var host: AppDelegate?
    init(host: AppDelegate) { self.host = host }
    func adopt(_ request: BrowserNativeWindowAdoptionRequest) throws -> NSWindow {
        guard !EngineNativeEvents.isDelivering, let host, !host.terminalCleanupComplete,
              host.pageEngine == .chromium, request.isCurrent() else { throw BrowserPrimaryWindowError.unavailable }
        let owner: BrowserWindowOwner, store: BrowserStore, lease: UUID
        if request.key.isPrivate {
            store = host.makePrimaryStore(true, .chromium); owner = host.makeOwner(store)
            lease = try owner.acquirePrimary()
        } else {
            owner = host.ensureNormalOwner()
            guard !owner.isClosed, owner.store.savingEnabled, !owner.store.awaitingInitialMetadata,
                  owner.store.vault != nil, owner.store.persistedProfileIDs.contains(request.key.storageID),
                  !owner.store.profileUnavailable(request.key.storageID) else { throw BrowserPrimaryWindowError.unavailable }
            let member = try owner.acquirePrimaryStore(focus: false, claimSelection: false,
                popupProfileID: request.compact ? request.key.storageID : nil)
            store = member.store; lease = member.lease
        }
        var enteredWindowFactory = false
        do {
            let logical = store.isPrivate ? BrowserProfile.defaultID : request.key.storageID
            try store.focusProfileSpace(logical)
            guard request.isCurrent(), !host.terminalCleanupComplete, !owner.isClosed else { throw BrowserPrimaryWindowError.unavailable }
            try request.prepare(store, EngineWindowBinding(profileID: logical, key: request.key))
            guard request.isCurrent() else { throw BrowserPrimaryWindowError.unavailable }
            // makePrimaryWindow owns lease cleanup from this point, including a
            // registered native window whose close can still be cancelled.
            enteredWindowFactory = true
            let window = try host.makePrimaryWindow(store, owner: owner, lease: lease)
            guard window === request.window, host.windows[window] === store,
                  host.primaryOwners[window] === owner, request.isCurrent() else { throw BrowserPrimaryWindowError.registration }
            return window
        } catch {
            if !enteredWindowFactory { owner.release(lease) }
            throw error
        }
    }
}

extension BrowserStore {
    @discardableResult func importNativeWindowPage(_ value: BrowserCore.Tab, profileID: UUID,
        source: any BrowserPageSource, ownerID: UUID, selected: Bool,
        destinationSpaceID: UUID? = nil, validating: @MainActor () -> Bool = { true },
        bind: @MainActor (UUID) throws -> StoredPageBinding) throws -> StoredPageBinding {
        let writer = metadataWriter, attachment = pageSourceAttachmentID
        func current() -> Bool {
            !EngineNativeEvents.isDelivering && pageEngine == .chromium && acceptsNewRuntimeWork &&
                !awaitingInitialMetadata && !profileInUse && (isPrivate || savingEnabled) &&
                nativeProfileAuthorityValid && pageSource === source && pageSourceOwnerID == ownerID &&
                pageSourceAttachmentID == attachment && source.isPrivate == isPrivate &&
                source.engine == .chromium && metadataWriter === writer &&
                (isPrivate ? profileID == BrowserProfile.defaultID : writer.persistedProfileIDs.contains(profileID)) &&
                !profileUnavailable(profileID) &&
                (BrowserNativeWindowHost.currentOwner(for: self).map { $0 == ownerID } ?? true) && validating()
        }
        guard current(), source.hasOwner(ownerID), current() else { throw BrowserPageSourceError.wrongScope }
        // Bind the live object first. A failed save retains this exact native
        // identity for retry and never publishes a model that makes a new page.
        let binding = try bind(value.id)
        guard binding.tabID == value.id, binding.context.ownerID == ownerID,
              binding.context.profileID == profileID, binding.context.isPrivate == isPrivate,
              source.isCurrent(binding), current() else { throw BrowserPageSourceError.wrongScope }
        if let existing = tab(value.id) {
            guard self.profileID(for: value.id) == profileID else { throw BrowserPageSourceError.wrongScope }
            if selected { select(existing.id) }
            return binding
        }
        var candidate = makeDocument()
        guard let index = candidate.session.spaces.firstIndex(where: {
            (destinationSpaceID == nil || $0.id == destinationSpaceID) && (isPrivate || $0.effectiveProfileID == profileID)
        }) else { throw ProfileError.missing }
        var imported = value
        if imported.url.isEmpty { imported.url = "about:blank" }
        candidate.session.spaces[index].tabs.append(imported)
        if selected { candidate.session.spaces[index].selected = imported.id; candidate.session.activateSpace(candidate.session.spaces[index].id) }
        guard source.isCurrent(binding), current() else { throw BrowserPageSourceError.unavailable }
        try commitQuickDocument(candidate)
        guard source.isCurrent(binding), current(), tab(imported.id) != nil else { throw BrowserPageSourceError.unavailable }
        if selected { select(imported.id) }
        revision += 1
        return binding
    }
}
