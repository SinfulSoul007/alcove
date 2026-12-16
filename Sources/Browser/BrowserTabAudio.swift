import Foundation
import BrowserCore

/// Presentation data from a native state notification, scoped to one stored page.
struct BrowserTabAudioSnapshot {
    let sourceID: ObjectIdentifier
    let attachmentID: UUID
    let binding: StoredPageBinding
    let audible: Bool
    let muted: Bool
}

extension BrowserStore {
    /// Sidebar rendering must use this cache, never resolve a native backend.
    func cachedTabAudio(for tabID: UUID) -> BrowserTabAudioSnapshot? {
        guard pageEngine == .chromium, acceptsNewRuntimeWork, nativeProfileAuthorityValid,
              !awaitingInitialMetadata, !profileInUse,
              let snapshot = nativeTabAudio[tabID], let source = pageSource,
              ObjectIdentifier(source) == snapshot.sourceID, pageSourceAttachmentID == snapshot.attachmentID,
              pageSourceOwnerID == snapshot.binding.context.ownerID,
              snapshot.binding.context.isPrivate == isPrivate,
              snapshot.binding.context.profileID == activeProfileID,
              profileID(for:tabID) == snapshot.binding.context.profileID,
              !profileUnavailable(snapshot.binding.context.profileID), tab(tabID) != nil,
              (windowGroup?.presentation(tabID:tabID,in:self) ?? .owned) == .owned else { return nil }
        return snapshot
    }

    /// Resolve once at the explicit command boundary; this is also the native
    /// sidebar action entry used by the application controller fixture.
    @objc @discardableResult func toggleTabMuted(_ tabID: UUID) -> Bool {
        toggleTabMuted(tabID, expecting:nil)
    }

    @discardableResult func toggleTabMuted(_ tabID: UUID, expecting snapshot: BrowserTabAudioSnapshot?) -> Bool {
        let profile = activeProfileID
        func model() -> Bool {
            guard !EngineNativeEvents.isDelivering, pageEngine == .chromium, acceptsNewRuntimeWork,
                  nativeProfileAuthorityValid, !awaitingInitialMetadata, !profileInUse,
                  activeProfileID == profile, profileID(for:tabID) == profile,
                  !profileUnavailable(profile), tab(tabID) != nil,
                  (windowGroup?.presentation(tabID:tabID,in:self) ?? .owned) == .owned else { return false }
            return true
        }
        func current() -> Bool {
            guard model() else { return false }
            if let snapshot {
                guard let source = pageSource, ObjectIdentifier(source) == snapshot.sourceID,
                      pageSourceAttachmentID == snapshot.attachmentID,
                      pageSourceOwnerID == snapshot.binding.context.ownerID,
                      source.pageLocation(tabID:tabID,profileID:profile) == .prepared(snapshot.binding) else { return false }
            }
            return model()
        }
        guard current(), let backend = pageBackend(forTabID:tabID),
              let context = backend.navigationSnapshot?.context,
              context.profileID == profile, context.isPrivate == isPrivate,
              let state = backend.tabAudioState, current() else { return false }
        return backend.setTabMuted(!state.muted, expectedContext:context, validating:current)
    }
}
