import Foundation
import BrowserCore

@main struct EnginePrivateParentOwnershipChecks {
    @MainActor static func main() async throws {
        typealias Application = EngineApplication<WindowProfiles,WindowSurface>
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) { checks += 1; if !value { failures += 1 }; print((value ? "PASS: " : "FAIL: ") + name) }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("alcove-private-parent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Chromium"), directories = try EngineTransientProfileDirectories(root: root)
        let groups = EnginePrivateParentOwnership(), storage = try directories.claim(excluding: [])
        groups.registerFresh(storage)
        let app = try Application(root: root), provider = WindowProfiles(root), logical = UUID()
        try app.setRegisteredStorage([storage]); try app.begin(role: .browser)
        _ = try app.engineDidStart { authority in
            provider.authority = authority; return try EngineProfilePool(provider: provider, authority: authority, root: root)
        }
        let paths = try EngineProfileDirectories(root: root), regularKey = EngineProfileKey(storageID: storage, isPrivate: false)
        let regular = WindowProfile(try paths.url(for: regularKey)), normalSurface = WindowSurface()
        _ = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: regularKey), profile: regular) { normalSurface }
        let key = EngineProfileKey(storageID: storage, isPrivate: true), profile = WindowProfile(try paths.url(for: key), privateMode: true)
        let originalSurface = WindowSurface()
        _ = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: profile) { originalSurface }
        let pending = UUID()
        let hold = EngineNativeEvents.perform { app.retainNativeProfileIdentity(profile) }
        // Empty host construction can reenter native close before the group
        // bookkeeping resumes, while the callback's exact profile hold exists.
        originalSurface.confirmClose(); normalSurface.confirmClose(); groups.retireClaimant(storage)
        let reads = profile.engineProfileReadCount
        let captured = EngineNativeEvents.perform { groups.retainCaptured(storage, ownerID: pending) }
        check(captured && profile.engineProfileReadCount == reads,
              "Captured private child reserves its existing group without native profile getters")
        try app.setRegisteredStorage(groups.pendingStorage)
        check(groups.activeStorage.contains(storage) && groups.pendingStorage == [storage] && provider.released.isEmpty,
              "Claimant close before child registration preserves group authority and the exact held private profile")
        let childSurface = WindowSurface(); var child: Application.Session?
        do { child = try app.createNativeWindow(binding: EngineWindowBinding(profileID: logical, key: key), profile: profile) { childSurface } } catch {}
        let childID = child?.pageBackendOwnerID ?? UUID()
        let adopted = groups.adopt(storage, ownerID: childID); groups.release(ownerID: pending); hold?.close()
        if groups.activeStorage.contains(storage) { try app.setRegisteredStorage([storage]) }
        let namespace = directories.privateDownloadsNamespace(storage, validating: { groups.activeStorage.contains(storage) && app.isStorageAvailable(key) })
        check(adopted && child?.isPrivate == true && namespace?.isCurrent() == true,
              "Deferred child rejoins the same fresh namespace after its original claimant closes")
        groups.retireClaimant(storage)
        check(groups.activeStorage.contains(storage) && groups.retiredStorage.isEmpty && provider.released.isEmpty,
              "Repeated claimant retirement cannot invalidate an adopted private child")
        childSurface.confirmClose(); groups.release(ownerID: childID); groups.release(ownerID: childID)
        check(groups.activeStorage.isEmpty && groups.retiredStorage == [storage] && namespace?.isCurrent() == false && provider.released == [ObjectIdentifier(profile)],
              "Final confirmed borrower close retires the group and private profile exactly once")
        let fresh = try directories.claim(excluding: groups.reservedStorage)
        check(fresh != storage && !groups.retainCaptured(UUID(), ownerID: UUID()),
              "New groups use a fresh parent and an unknown group cannot be borrowed")
        groups.stop(); app.runReturned()
        print("\(checks) private-parent ownership checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
